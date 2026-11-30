import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'cache.dart';
import 'local.dart';
import 'log.dart';
import 'models.dart';

/// Dados do app: conexão com o PC, biblioteca, playlists e sessão.
///
/// Dois modos:
/// - **com o PC**: a biblioteca e as playlists vêm do PC (a última cópia fica em
///   biblioteca.json, para abrir sem conexão), mais as músicas do celular e as mudanças
///   feitas no celular ([LocalData]).
/// - **só celular** ([phoneOnly]): tudo vem de [LocalData].
///
/// [tracks], [library] e [playlists] são sempre o resultado final (o que a tela mostra).
class Repo extends ChangeNotifier {
  final SharedPreferences prefs;
  final Cache cache;
  final File _snapshot;
  final LocalData local;

  Api? api;
  bool phoneOnly;

  // o que veio do PC (sem as mudanças do celular)
  Map<String, Track> _pcTracks = {};
  List<String> _pcLibrary = [];
  List<Playlist> _pcPlaylists = [];

  // resultado final
  Map<String, Track> tracks = {};
  List<String> library = [];
  List<Playlist> playlists = [];
  Session? pcSession;

  bool loading = false;
  bool online = false;
  String? error;
  int? syncedAt; // última atualização com o PC (segundos desde 1970)

  Repo._(this.prefs, this.cache, this._snapshot, this.local, this.phoneOnly);

  static Future<Repo> open() async {
    final prefs = await SharedPreferences.getInstance();
    final cache = await Cache.open(prefs);
    final dir = await getApplicationSupportDirectory();
    final local = await LocalData.open(File('${dir.path}/celular.json'));
    final repo = Repo._(prefs, cache, File('${dir.path}/biblioteca.json'), local,
        prefs.getString('modo') == 'celular');
    final url = prefs.getString('pc.url');
    final token = prefs.getString('pc.token');
    if (!repo.phoneOnly && url != null && token != null) repo.api = Api(url, token);
    if (!repo.phoneOnly) await repo._loadSnapshot();
    repo._rebuild();
    return repo;
  }

  bool get connected => api != null;

  /// Já dá para usar o app (conectado a um PC ou no modo só celular).
  bool get ready => connected || phoneOnly;
  String? get serverUrl => api?.base;
  bool get hasData => tracks.isNotEmpty;

  Playlist? get favorites {
    for (final p in playlists) {
      if (p.isFavorites) return p;
    }
    return null;
  }

  List<Playlist> get userPlaylists => [for (final p in playlists) if (!p.isFavorites) p];

  Playlist? playlist(String id) {
    for (final p in playlists) {
      if (p.id == id) return p;
    }
    return null;
  }

  /// IDs → músicas conhecidas (ignora IDs que não existem mais).
  List<Track> resolve(Iterable<String> ids) => [for (final id in ids) if (tracks[id] != null) tracks[id]!];

  /// Dá para tocar agora: a música está no celular, ou é do PC e há conexão.
  bool playable(Track t) => cache.has(t) || (online && !t.own && t.path == null && !t.missing);

  /// Junta o que veio do PC com o que é do celular.
  void _rebuild() {
    if (phoneOnly) {
      tracks = Map.of(local.tracks);
      library = [...local.library];
      playlists = [...local.playlists];
      return;
    }
    tracks = {..._pcTracks, ...local.tracks};
    final seen = <String>{};
    library = [for (final id in [..._pcLibrary, ...local.library]) if (seen.add(id)) id];
    playlists = applyChanges(_pcPlaylists, local.changes);
  }

  // -------------------------------------------------------------- conexão
  /// Testa a conexão e guarda endereço + senha. Devolve a mensagem de erro, ou null.
  Future<String?> connect(Connection c) async {
    final test = Api(c.url, c.token);
    try {
      final info = await test.getJson('/api/info');
      if (info is! Map || info['api'] == null) return 'Esse endereço não é do servidor do PC.';
    } on ApiError catch (e) {
      test.close();
      return e.message;
    }
    api?.close();
    api = test;
    await prefs.setString('pc.url', test.base);
    await prefs.setString('pc.token', c.token);
    await refresh();
    return null;
  }

  /// "Usar só no celular" na primeira tela (sem nunca ter conectado a um PC).
  Future<void> startPhoneOnly() async {
    phoneOnly = true;
    await prefs.setString('modo', 'celular');
    if (!local.playlists.any((p) => p.isFavorites)) {
      local.playlists.insert(0, Playlist(id: newId(), name: 'Músicas curtidas', kind: 'favorites', tracks: const []));
    }
    await local.save();
    _rebuild();
    notifyListeners();
  }

  /// Quantas músicas do PC não estão baixadas (saem da biblioteca ao esquecer o PC).
  int get notDownloaded => _pcTracks.values.where((t) => !cache.cacheFile(t).existsSync()).length;

  /// Esquece o PC: as músicas baixadas passam a ser do celular (vão para `minhas/`) e as
  /// que não estão no celular saem da biblioteca e das playlists. [playing]: música tocando.
  Future<void> forgetPc() async {
    cache.cancel();
    final kept = <String, Track>{};
    for (final t in _pcTracks.values) {
      final from = cache.cacheFile(t);
      if (!from.existsSync()) continue;
      final own = t.copyWith(own: true);
      try {
        await from.rename(cache.ownFile(own).path);
        kept[t.id] = own;
      } catch (e) {
        Log.write('falha ao guardar ${t.id} ao esquecer o PC', e);
      }
    }
    final all = {...kept, ...local.tracks};
    local.tracks = all;
    final seen = <String>{};
    local.library = [for (final id in [..._pcLibrary, ...local.library]) if (all.containsKey(id) && seen.add(id)) id];
    local.playlists = [
      for (final p in applyChanges(_pcPlaylists, local.changes))
        p.copyWith(tracks: [for (final id in p.tracks) if (all.containsKey(id)) id])
    ];
    if (!local.playlists.any((p) => p.isFavorites)) {
      local.playlists.insert(0, Playlist(id: newId(), name: 'Músicas curtidas', kind: 'favorites', tracks: const []));
    }
    local.changes = [];
    await local.save();
    // o que sobrou no cache (músicas do PC que não ficaram) não serve mais
    await cache.clearAll(keep: all.keys.toSet());

    api?.close();
    api = null;
    online = false;
    error = null;
    pcSession = null;
    _pcTracks = {};
    _pcLibrary = [];
    _pcPlaylists = [];
    phoneOnly = true;
    await prefs.setString('modo', 'celular');
    await prefs.remove('pc.url');
    await prefs.remove('pc.token');
    try {
      if (await _snapshot.exists()) await _snapshot.delete();
    } catch (_) {}
    _rebuild();
    Log.write('PC esquecido: ${kept.length} músicas ficaram no celular');
    notifyListeners();
  }

  /// Busca a biblioteca no PC. Sem conexão, continua com a última cópia guardada.
  Future<void> refresh({String? playing}) async {
    final a = api;
    if (a == null || loading) return;
    loading = true;
    notifyListeners();
    try {
      // /api/tracks primeiro: ele registra no banco as músicas novas da pasta
      final first = await a.getJson('/api/tracks', timeout: const Duration(seconds: 60));
      final res = [first, ...await Future.wait([
        a.getJson('/api/library', timeout: const Duration(seconds: 30)),
        a.getJson('/api/playlists'),
        a.getJson('/api/session'),
      ])];
      _pcTracks = {
        for (final t in (res[0]['tracks'] as List)) (t['id'] as String): Track.fromJson(t as Map<String, dynamic>)
      };
      _pcLibrary = [for (final id in (res[1]['tracks'] as List)) id.toString()];
      _pcPlaylists = [for (final p in (res[2]['playlists'] as List)) Playlist.fromJson(p as Map<String, dynamic>)];
      final s = res[3];
      pcSession = s is Map<String, dynamic> && s.isNotEmpty ? Session.fromJson(s) : null;
      online = true;
      error = null;
      syncedAt = nowSec();
      _rebuild();
      await _saveSnapshot();
      unawaited(syncCache(playing: playing));
    } on ApiError catch (e) {
      online = false;
      error = e.message;
    } catch (e) {
      online = false;
      error = 'Erro ao ler os dados do PC: $e';
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  /// Reaplica o modo de cache (depois de mudar as opções). Só as músicas do PC entram.
  Future<void> syncCache({String? playing}) async {
    final a = api;
    if (a == null || !online) return;
    await cache.sync(a, _pcTracks, _pcLibrary, playlists, keep: playing);
  }

  Future<void> _loadSnapshot() async {
    try {
      if (!await _snapshot.exists()) return;
      final j = jsonDecode(await _snapshot.readAsString()) as Map<String, dynamic>;
      _pcTracks = {
        for (final t in (j['tracks'] as List)) (t['id'] as String): Track.fromJson(t as Map<String, dynamic>)
      };
      _pcLibrary = [for (final id in (j['library'] as List)) id.toString()];
      _pcPlaylists = [for (final p in (j['playlists'] as List)) Playlist.fromJson(p as Map<String, dynamic>)];
      syncedAt = (j['synced'] as num?)?.toInt();
    } catch (_) {}
  }

  Future<void> _saveSnapshot() async {
    final tmp = File('${_snapshot.path}.tmp');
    await tmp.writeAsString(jsonEncode({
      'tracks': [for (final t in _pcTracks.values) t.toJson()],
      'library': _pcLibrary,
      'playlists': [for (final p in _pcPlaylists) p.toJson()],
      'synced': syncedAt,
    }));
    await tmp.rename(_snapshot.path);
  }

  // ------------------------------------------------- playlists e favoritas
  /// Registra uma mudança: no modo só celular vai direto para as playlists; com o PC fica
  /// guardada em [LocalData.changes] (aplicada por cima do PC e enviada na sincronização).
  Future<void> _change(Change c) async {
    if (phoneOnly) {
      local.playlists = applyChanges(local.playlists, [c]);
    } else {
      local.changes.add(c);
    }
    await local.save();
    _rebuild();
    notifyListeners();
  }

  Future<String> createPlaylist(String name) async {
    final id = newId();
    await _change(Change('create', id, name: name.trim(), at: nowSec()));
    return id;
  }

  Future<void> renamePlaylist(String id, String name) =>
      _change(Change('rename', id, name: name.trim(), at: nowSec()));

  Future<void> deletePlaylist(String id) => _change(Change('delete', id, at: nowSec()));

  Future<void> addToPlaylist(String id, List<String> ids) =>
      _change(Change('add', id, tracks: ids, at: nowSec()));

  Future<void> removeFromPlaylist(String id, List<String> ids) =>
      _change(Change('remove', id, tracks: ids, at: nowSec()));

  bool isFavorite(String trackId) => favorites?.tracks.contains(trackId) ?? false;

  Future<void> toggleFavorite(String trackId) async {
    final fav = favorites;
    if (fav == null) return;
    if (fav.tracks.contains(trackId)) {
      await removeFromPlaylist(fav.id, [trackId]);
    } else {
      await addToPlaylist(fav.id, [trackId]);
    }
  }

  // -------------------------------------------------------------- sessão
  Session? get phoneSession {
    final raw = prefs.getString('sessao');
    if (raw == null) return null;
    try {
      return Session.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  Future<void> saveSession(Session s) => prefs.setString('sessao', jsonEncode(s.toJson()));

  /// A sessão do PC é mais nova que a do celular e está numa música que dá para tocar.
  bool get pcSessionIsNewer {
    final pc = pcSession;
    if (pc == null || pc.isEmpty || tracks[pc.current] == null) return false;
    final phone = phoneSession;
    return phone == null || phone.isEmpty || pc.updated > phone.updated;
  }
}
