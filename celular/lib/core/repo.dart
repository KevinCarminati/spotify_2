import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'cache.dart';
import 'models.dart';

/// Dados do app: conexão com o PC, biblioteca, playlists e sessão.
///
/// A última lista recebida do PC fica guardada (biblioteca.json), para o app abrir e tocar
/// as músicas baixadas mesmo sem conexão.
class Repo extends ChangeNotifier {
  final SharedPreferences prefs;
  final Cache cache;
  final File _snapshot;

  Api? api;
  Map<String, Track> tracks = {};
  List<String> library = [];
  List<Playlist> playlists = [];
  Session? pcSession;

  bool loading = false;
  bool online = false;
  String? error;
  int? syncedAt; // última atualização com o PC (segundos desde 1970)

  Repo._(this.prefs, this.cache, this._snapshot);

  static Future<Repo> open() async {
    final prefs = await SharedPreferences.getInstance();
    final cache = await Cache.open(prefs);
    final dir = await getApplicationSupportDirectory();
    final repo = Repo._(prefs, cache, File('${dir.path}/biblioteca.json'));
    final url = prefs.getString('pc.url');
    final token = prefs.getString('pc.token');
    if (url != null && token != null) repo.api = Api(url, token);
    await repo._loadSnapshot();
    return repo;
  }

  bool get connected => api != null;
  String? get serverUrl => api?.base;
  bool get hasData => tracks.isNotEmpty;

  Playlist? get favorites {
    for (final p in playlists) {
      if (p.isFavorites) return p;
    }
    return null;
  }

  List<Playlist> get userPlaylists => [for (final p in playlists) if (!p.isFavorites) p];

  /// IDs → músicas conhecidas (ignora IDs que o PC não mandou).
  List<Track> resolve(Iterable<String> ids) => [for (final id in ids) if (tracks[id] != null) tracks[id]!];

  /// Dá para tocar agora: o arquivo existe no PC e há conexão, ou a música está no celular.
  bool playable(Track t) => cache.has(t) || (online && !t.missing);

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

  Future<void> disconnect() async {
    cache.cancel();
    api?.close();
    api = null;
    online = false;
    await prefs.remove('pc.url');
    await prefs.remove('pc.token');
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
      tracks = {
        for (final t in (res[0]['tracks'] as List)) (t['id'] as String): Track.fromJson(t as Map<String, dynamic>)
      };
      library = [for (final id in (res[1]['tracks'] as List)) id.toString()];
      playlists = [for (final p in (res[2]['playlists'] as List)) Playlist.fromJson(p as Map<String, dynamic>)];
      final s = res[3];
      pcSession = s is Map<String, dynamic> && s.isNotEmpty ? Session.fromJson(s) : null;
      online = true;
      error = null;
      syncedAt = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      await _saveSnapshot();
      unawaited(cache.sync(a, tracks, library, playlists, keep: playing));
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

  /// Reaplica o modo de cache (depois de mudar as opções).
  Future<void> syncCache({String? playing}) async {
    final a = api;
    if (a == null || !online) return;
    await cache.sync(a, tracks, library, playlists, keep: playing);
  }

  Future<void> _loadSnapshot() async {
    try {
      if (!await _snapshot.exists()) return;
      final j = jsonDecode(await _snapshot.readAsString()) as Map<String, dynamic>;
      tracks = {
        for (final t in (j['tracks'] as List)) (t['id'] as String): Track.fromJson(t as Map<String, dynamic>)
      };
      library = [for (final id in (j['library'] as List)) id.toString()];
      playlists = [for (final p in (j['playlists'] as List)) Playlist.fromJson(p as Map<String, dynamic>)];
      syncedAt = (j['synced'] as num?)?.toInt();
    } catch (_) {}
  }

  Future<void> _saveSnapshot() async {
    final tmp = File('${_snapshot.path}.tmp');
    await tmp.writeAsString(jsonEncode({
      'tracks': [for (final t in tracks.values) t.toJson()],
      'library': library,
      'playlists': [for (final p in playlists) p.toJson()],
      'synced': syncedAt,
    }));
    await tmp.rename(_snapshot.path);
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
