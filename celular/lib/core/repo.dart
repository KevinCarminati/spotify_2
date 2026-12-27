import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'cache.dart';
import 'importer.dart';
import 'local.dart';
import 'log.dart';
import 'lrclib.dart';
import 'models.dart';
import 'text.dart';

/// Dados do app: conexão com o PC, biblioteca, playlists e sessão.
///
/// Dois modos:
/// - **com o PC**: a biblioteca e as playlists vêm do PC (a última cópia fica em
///   biblioteca.json, para abrir sem conexão), mais as músicas do celular e as mudanças
///   feitas no celular ([LocalData]). Conectado, o celular sincroniza com o PC ([_sync]):
///   envia as músicas, as letras e as mudanças nas playlists feitas no celular (o PC vira o
///   backup) e recebe o que é novo no PC.
/// - **só celular** ([phoneOnly]): tudo vem de [LocalData].
///
/// [tracks], [library] e [playlists] são sempre o resultado final (o que a tela mostra).
/// ID das favoritas no PC (biblioteca.py FAVORITES_ID).
const pcFavoritesId = 'favoritas';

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
    final token = await repo._readToken();
    if (!repo.phoneOnly && url != null && token != null) repo.api = Api(url, token);
    if (!repo.phoneOnly) await repo._loadSnapshot();
    repo._rebuild();
    return repo;
  }

  bool get connected => api != null;

  /// Senha de acesso ao PC: no cofre de chaves do Android (criptografada), não nas
  /// preferências. A de versões antigas (nas preferências, em texto) é movida para lá.
  static const _secrets = FlutterSecureStorage();
  static const _tokenKey = 'pc.token';

  Future<String?> _readToken() async {
    final old = prefs.getString(_tokenKey);
    if (old != null) {
      await _secrets.write(key: _tokenKey, value: old);
      await prefs.remove(_tokenKey);
      return old;
    }
    try {
      return await _secrets.read(key: _tokenKey);
    } catch (e) {
      Log.write('não foi possível ler a senha guardada', e);
      return null; // pede o QR code de novo
    }
  }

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
    } else {
      // música do celular que o PC também tem: os dados do PC (capa, letra...) com o
      // arquivo do celular
      tracks = {..._pcTracks};
      local.tracks.forEach((id, t) {
        final pc = _pcTracks[id];
        tracks[id] = pc == null
            ? t
            : pc.copyWith(own: t.own, path: t.path, fpSize: t.fpSize, fpHash: t.fpHash, missing: t.missing);
      });
    }
    // apagadas no celular, esperando para apagar no PC: somem já
    for (final id in local.pendingErase) {
      tracks.remove(id);
    }
    for (final id in local.phoneLyrics) {
      final t = tracks[id];
      if (t != null && !t.lyrics) tracks[id] = t.copyWith(lyrics: true);
    }
    if (phoneOnly) {
      library = [...local.library];
      playlists = [...local.playlists];
    } else {
      final seen = <String>{};
      library = [for (final id in [..._pcLibrary, ...local.library]) if (seen.add(id)) id];
      playlists = applyChanges(_pcPlaylists, local.changes);
    }
    local.names.removeWhere((id, n) => tracks[id] != null && tracks[id]!.artist == n.$1 && tracks[id]!.title == n.$2);
    local.names.forEach((id, n) {
      final t = tracks[id];
      if (t != null) tracks[id] = t.copyWith(artist: n.$1, title: n.$2);
    });
    playlists = [for (final p in playlists) _ordered(p)];
    final drop = local.pendingErase;
    if (drop.isNotEmpty) {
      library = [for (final id in library) if (!drop.contains(id)) id];
      playlists = [
        for (final p in playlists) p.copyWith(tracks: [for (final id in p.tracks) if (!drop.contains(id)) id])
      ];
    }
  }

  /// A playlist na ordem feita no celular. As músicas que entraram depois ficam no fim.
  Playlist _ordered(Playlist p) {
    final order = local.order[p.id];
    if (order == null) return p;
    final have = p.tracks.toSet();
    final mine = [for (final id in order) if (have.contains(id)) id];
    final placed = mine.toSet();
    return p.copyWith(tracks: [...mine, for (final id in p.tracks) if (!placed.contains(id)) id]);
  }

  /// Todas as músicas que estão em alguma lista.
  List<Track> get everySong {
    final seen = <String>{};
    return resolve([...library, for (final p in playlists) ...p.tracks].where(seen.add));
  }

  /// Músicas que o artista fez ou de que participou.
  List<String> songsOf(String artist) {
    final key = fold(artist);
    return [for (final t in everySong) if (artistsOf(t.artist).any((a) => fold(a) == key)) t.id];
  }

  // -------------------------------------------------------------- conexão
  /// Testa a conexão e guarda endereço + senha. Devolve a mensagem de erro, ou null.
  Future<String?> connect(Connection c) async {
    if (!await Api.isTailscaleAddress(c.url)) {
      return 'Esse endereço não é do Tailscale (100.x.x.x). Use o QR code das Configurações do PC.';
    }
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
    await _secrets.write(key: _tokenKey, value: c.token);
    if (phoneOnly) await _leavePhoneOnly();
    await refresh();
    return null;
  }

  /// Estava só no celular e conectou a um PC (para backup): as playlists do celular viram
  /// mudanças a enviar (criar + adicionar; as curtidas entram nas favoritas do PC) e todas as
  /// músicas do celular são conferidas/enviadas na sincronização.
  Future<void> _leavePhoneOnly() async {
    final at = nowSec();
    final changes = <Change>[];
    for (final p in local.playlists) {
      if (p.isFavorites) {
        if (p.tracks.isNotEmpty) changes.add(Change('add', pcFavoritesId, tracks: p.tracks, at: at));
      } else {
        changes.add(Change('create', p.id, name: p.name, at: at));
        if (p.tracks.isNotEmpty) changes.add(Change('add', p.id, tracks: p.tracks, at: at));
      }
    }
    local.changes = [...changes, ...local.changes];
    local.playlists = [];
    local.uploaded = {};
    await local.save();
    phoneOnly = false;
    await prefs.remove('modo');
    _rebuild();
    Log.write('saiu do modo só celular: ${changes.length} mudanças de playlists a enviar');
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
      for (final p in applyChanges(_pcPlaylists, local.changes).map(_ordered))
        p.copyWith(tracks: [for (final id in p.tracks) if (all.containsKey(id)) id])
    ];
    if (!local.playlists.any((p) => p.isFavorites)) {
      local.playlists.insert(0, Playlist(id: newId(), name: 'Músicas curtidas', kind: 'favorites', tracks: const []));
    }
    local.changes = [];
    local.order = {}; // já aplicada acima
    local.replaced = {}; // sem PC, é só a letra da música
    local.uploaded = {}; // num PC novo, tudo é conferido de novo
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
    await _secrets.delete(key: _tokenKey);
    try {
      if (await _snapshot.exists()) await _snapshot.delete();
    } catch (_) {}
    _rebuild();
    Log.write('PC esquecido: ${kept.length} músicas ficaram no celular');
    notifyListeners();
  }

  /// Busca a biblioteca no PC (e depois sincroniza, por trás). Sem conexão, continua com a
  /// última cópia guardada.
  Future<void> refresh({String? playing}) async {
    final a = api;
    if (a == null || loading) return;
    loading = true;
    notifyListeners();
    try {
      await _pull(a);
      online = true;
      error = null;
      unawaited(syncCache(playing: playing));
      unawaited(sync());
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

  /// Lê tudo do PC.
  Future<void> _pull(Api a) async {
    // /api/tracks primeiro: ele registra no banco as músicas novas da pasta
    final first = await a.getJson('/api/tracks', timeout: const Duration(seconds: 60));
    final res = [first, ...await Future.wait([
      a.getJson('/api/library', timeout: const Duration(seconds: 30)),
      a.getJson('/api/playlists'),
      a.getJson('/api/session'),
      a.getJson('/api/info'),
    ])];
    _pcTracks = {
      for (final t in (res[0]['tracks'] as List)) (t['id'] as String): Track.fromJson(t as Map<String, dynamic>)
    };
    _pcLibrary = [for (final id in (res[1]['tracks'] as List)) id.toString()];
    _pcPlaylists = [for (final p in (res[2]['playlists'] as List)) Playlist.fromJson(p as Map<String, dynamic>)];
    final s = res[3];
    pcSession = s is Map<String, dynamic> && s.isNotEmpty ? Session.fromJson(s) : null;
    final info = res[4];
    apiVersion = info is Map ? ((info['api'] as num?)?.toInt() ?? 1) : 1;
    syncedAt = nowSec();
    final erased = res[0] is Map ? (res[0]['erased'] as List? ?? const []) : const [];
    await _reconcile({for (final id in erased) id.toString()});
    _rebuild();
    await _saveSnapshot();
  }

  /// Reaplica o modo de cache (depois de mudar as opções). Só as músicas do PC entram.
  Future<void> syncCache({String? playing}) async {
    final a = api;
    if (a == null || !online) return;
    // com os dados juntados: uma música do celular que o PC também tem não é baixada de novo
    await cache.sync(a, {for (final id in _pcTracks.keys) id: tracks[id]!}, _pcLibrary, playlists, keep: playing);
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

  // ------------------------------------------------- adicionar músicas
  /// Andamento de "Adicionar músicas" e da procura na pasta (para a tela).
  final ImportProgress importing = ImportProgress();

  /// Já existe uma música do celular com esta impressão digital (devolve ela).
  Track? _sameFile(int size, String hash) {
    for (final t in local.tracks.values) {
      if (t.fpSize == size && t.fpHash == hash) return t;
    }
    return null;
  }

  /// Copia para o celular (`minhas/`) os arquivos escolhidos no seletor. [files]: nome do
  /// arquivo e como ler o conteúdo. Músicas que já estão no celular não entram de novo.
  /// Devolve o resultado e os IDs adicionados (na ordem).
  Future<(ImportResult, List<String>)> addFiles(List<(String, Stream<List<int>> Function())> files) async {
    final res = ImportResult();
    final ids = <String>[];
    importing.start('Copiando músicas', files.length);
    try {
      for (final (name, open) in files) {
        final ext = extOf(name);
        if (!audioExts.contains(ext)) {
          res.failed++;
          Log.write('formato não aceito: $name');
          importing.step();
          continue;
        }
        final id = newId();
        final dest = File('${cache.ownDir.path}/$id.$ext');
        final tmp = File('${dest.path}.tmp');
        try {
          final sink = tmp.openWrite();
          try {
            await sink.addStream(open());
          } finally {
            await sink.close();
          }
          if (!await looksLikeAudio(tmp, ext)) {
            await tmp.delete();
            res.failed++;
            Log.write('não é música (assinatura do arquivo): $name');
            importing.step();
            continue;
          }
          final (size, hash) = await fingerprint(tmp);
          if (_sameFile(size, hash) != null) {
            await tmp.delete();
            res.repeated++;
          } else {
            await tmp.rename(dest.path);
            final t = await makeTrack(dest, name, id: id);
            local.tracks[id] = t;
            local.library.add(id);
            ids.add(id);
            res.added++;
          }
        } catch (e) {
          res.failed++;
          Log.write('falha ao copiar $name', e);
          try {
            if (await tmp.exists()) await tmp.delete();
          } catch (_) {}
        }
        importing.step();
        if (importing.done % 10 == 0) await local.save();
      }
    } finally {
      await local.save();
      _rebuild();
      importing.finish();
      notifyListeners();
    }
    Log.write('adicionar músicas: ${res.summary()}');
    if (res.added > 0) _scheduleSync();
    return (res, ids);
  }

  /// Pasta vigiada (caminho), ou null.
  String? get watchedFolder => prefs.getString('pasta');

  Future<void> setWatchedFolder(String? path) async {
    if (path == null) {
      await prefs.remove('pasta');
    } else {
      await prefs.setString('pasta', path);
    }
    notifyListeners();
  }

  /// Procura músicas novas na pasta vigiada. As músicas ficam onde estão ([Track.path]).
  /// Arquivo renomeado/movido dentro da pasta é reconhecido pela impressão digital (continua
  /// nas playlists); arquivo que sumiu sai da biblioteca, mas fica nas playlists.
  Future<ImportResult?> scanFolder() async {
    final folder = watchedFolder;
    if (folder == null || importing.busy) return null;
    final dir = Directory(folder);
    final res = ImportResult();
    if (!await dir.exists()) {
      Log.write('pasta vigiada não encontrada: $folder');
      return res;
    }
    importing.start('Procurando músicas na pasta', 0);
    try {
      final files = await listAudio(dir);
      importing.total = files.length;
      final byPath = {for (final t in local.tracks.values) if (t.path != null) t.path!: t};
      final present = {for (final f in files) f.path};
      // músicas da pasta cujo arquivo sumiu (podem ter sido renomeadas)
      final lost = [
        for (final t in byPath.values)
          if (t.path!.startsWith(folder) && !present.contains(t.path)) t
      ];
      final inLibrary = local.library.toSet();
      for (final f in files) {
        final known = byPath[f.path];
        if (known != null) {
          if (!inLibrary.contains(known.id)) local.library.add(known.id); // voltou
          importing.step();
          continue;
        }
        try {
          final (size, hash) = await fingerprint(f);
          Track? moved;
          for (final t in lost) {
            if (t.fpSize == size && t.fpHash == hash) moved = t;
          }
          if (moved != null) {
            lost.remove(moved);
            local.tracks[moved.id] = moved.copyWith(path: f.path);
            if (!inLibrary.contains(moved.id)) local.library.add(moved.id);
            res.moved++;
          } else if (_sameFile(size, hash) != null) {
            res.repeated++;
          } else if (local.hidden.contains('$size:$hash')) {
            // apagada com "Apagar dos dois lados", mas o Android não deixou apagar o arquivo
          } else if (!await looksLikeAudio(f, extOf(f.path))) {
            res.failed++;
            Log.write('não é música (assinatura do arquivo): ${f.path}');
          } else {
            final t = await makeTrack(f, f.uri.pathSegments.last, path: f.path);
            local.tracks[t.id] = t;
            local.library.add(t.id);
            res.added++;
          }
        } catch (e) {
          res.failed++;
          Log.write('falha ao ler ${f.path}', e);
        }
        importing.step();
      }
      if (lost.isNotEmpty) {
        final drop = {for (final t in lost) t.id};
        final before = local.library.length;
        local.library = [for (final id in local.library) if (!drop.contains(id)) id];
        res.gone = before - local.library.length;
      }
    } finally {
      await local.save();
      _rebuild();
      importing.finish();
      notifyListeners();
    }
    Log.write('pasta vigiada: ${res.summary()}');
    if (res.added > 0) _scheduleSync();
    return res;
  }

  // ------------------------------------------------- playlists e favoritas
  /// A ordem desta playlist foi feita no celular (não segue a do PC).
  bool hasOwnOrder(String id) => local.order.containsKey(id);

  /// Muda a ordem só neste celular: não é uma mudança para o PC.
  Future<void> setOrder(String id, List<String> ids) async {
    if (phoneOnly) {
      local.playlists = [for (final p in local.playlists) p.id == id ? p.copyWith(tracks: ids) : p];
    } else {
      local.order[id] = ids;
    }
    await _saved();
  }

  Future<void> usePcOrder(String id) async {
    local.order.remove(id);
    await _saved();
  }

  Future<void> _saved() async {
    await local.save();
    _rebuild();
    notifyListeners();
  }

  /// Corrige o nome da música no celular. No PC, muda na sincronização nova.
  Future<void> renameTrack(String id, String artist, String title) async {
    final own = local.tracks[id];
    if (own != null && !_pcTracks.containsKey(id)) {
      local.tracks[id] = own.copyWith(artist: artist, title: title);
      local.names.remove(id);
    } else {
      local.names[id] = (artist, title);
    }
    await _saved();
  }

  /// Nomes e letras trocadas que o servidor atual do PC ainda não aceita.
  int get waitingNewSync => phoneOnly ? 0 : local.names.length + local.replaced.length;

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
    _scheduleSync();
  }

  Future<String> createPlaylist(String name) async {
    final id = newId();
    await _change(Change('create', id, name: name.trim(), at: nowSec()));
    return id;
  }

  Future<void> renamePlaylist(String id, String name) =>
      _change(Change('rename', id, name: name.trim(), at: nowSec()));

  /// Devolve como desfazer.
  Future<Future<void> Function()> deletePlaylist(String id) => _undoable(Change('delete', id, at: nowSec()));

  /// Faz a mudança e devolve como voltar atrás: se ela ainda não foi para o PC, é só esquecê-la;
  /// se já foi, manda a contrária.
  Future<Future<void> Function()> _undoable(Change c) async {
    final before = playlist(c.list);
    final at = local.playlists.indexWhere((p) => p.id == c.list);
    await _change(c);
    return () async {
      if (before == null) return;
      if (phoneOnly) {
        final now = local.playlists.indexWhere((p) => p.id == c.list);
        if (now >= 0) {
          local.playlists[now] = before;
        } else {
          local.playlists.insert(at.clamp(0, local.playlists.length), before);
        }
      } else if (_syncing || !local.changes.remove(c)) {
        if (c.op == 'delete') local.changes.add(Change('create', c.list, name: before.name, at: nowSec()));
        final back = c.op == 'delete' ? before.tracks : [for (final id in before.tracks) if (c.tracks.contains(id)) id];
        if (back.isNotEmpty) local.changes.add(Change('add', c.list, tracks: back, at: nowSec()));
      }
      await _saved();
      _scheduleSync();
    };
  }

  Future<void> addToPlaylist(String id, List<String> ids) =>
      _change(Change('add', id, tracks: ids, at: nowSec()));

  /// Devolve como desfazer.
  Future<Future<void> Function()> removeFromPlaylist(String id, List<String> ids) =>
      _undoable(Change('remove', id, tracks: ids, at: nowSec()));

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

  // ---------------------------------------------- sincronização com o PC
  /// Versão da API do servidor (2 = aceita o que vem do celular).
  int apiVersion = 0;

  /// Andamento do envio de músicas ao PC (para a tela).
  final ImportProgress syncing = ImportProgress();

  /// Aviso da última sincronização (ex.: esperando Wi-Fi), ou null.
  String? syncNote;
  bool _syncing = false;
  bool _syncAgain = false;
  Timer? _syncTimer;

  /// Enviar músicas ao PC só no Wi-Fi (padrão: sim). Letras e playlists vão sempre.
  bool get syncWifiOnly => prefs.getBool('sync.wifi') ?? true;

  Future<void> setSyncWifiOnly(bool v) async {
    await prefs.setBool('sync.wifi', v);
    notifyListeners();
    if (!v) _scheduleSync();
  }

  /// Músicas do celular que o PC ainda não tem (e que ainda estão no celular).
  List<Track> get toUpload => [
        for (final t in local.tracks.values)
          if (!local.uploaded.contains(t.id) && !local.refused.contains(t.id) && cache.has(t)) t
      ];
  int get pendingChanges => local.changes.length;
  int get pendingLyrics => local.pendingLyrics.difference(local.replaced).length;
  bool get hasPending =>
      toUpload.isNotEmpty || local.changes.isNotEmpty || pendingLyrics > 0 || local.pendingErase.isNotEmpty;
  bool get syncBusy => _syncing || (_syncTimer?.isActive ?? false);

  /// Sincroniza daqui a pouco (depois de uma mudança; várias seguidas viram uma só). Espera o
  /// tempo do aviso "Desfazer".
  void _scheduleSync() {
    if (phoneOnly || api == null || !online) return;
    _syncTimer?.cancel();
    _syncTimer = Timer(const Duration(seconds: 6), () => unawaited(sync()));
  }

  /// Envia ao PC o que é novo no celular e, se mandou algo, lê tudo do PC de novo.
  Future<void> sync() async {
    final a = api;
    if (a == null || phoneOnly || !online) return;
    if (apiVersion < 2) {
      syncNote = hasPending ? 'Atualize o app do PC para enviar o que é novo no celular.' : null;
      notifyListeners();
      return;
    }
    if (_syncing) {
      _syncAgain = true;
      return;
    }
    _syncing = true;
    try {
      do {
        _syncAgain = false;
        syncNote = null;
        var sent = false;
        try {
          sent = await _push(a);
        } on ApiError catch (e) {
          syncNote = e.message;
          Log.write('sincronização falhou', e);
        } catch (e) {
          syncNote = 'Erro ao sincronizar: $e';
          Log.write('sincronização falhou', e);
        }
        if (sent && api == a) {
          try {
            await _pull(a);
          } catch (e) {
            Log.write('sincronização: falha ao ler de novo', e);
          }
        }
        notifyListeners();
      } while (_syncAgain && api == a);
    } finally {
      _syncing = false;
    }
  }

  /// Músicas, depois letras, depois playlists (que podem citar as músicas recém-enviadas).
  /// Devolve true se mudou algo no PC.
  Future<bool> _push(Api a) async {
    var sent = false;
    if (apiVersion >= 3) sent |= await _pushErase(a);
    final todo = toUpload;
    if (todo.isNotEmpty) sent |= await _uploadTracks(a, todo);
    sent |= await _pushLyrics(a);
    sent |= await _pushChanges(a);
    return sent;
  }

  /// Nome do arquivo no PC: "Artista - Título.mp3" (sem número: o PC numera depois).
  static String uploadName(Track t) {
    final base = [if (t.artist.isNotEmpty) t.artist, if (t.title.isNotEmpty) t.title].join(' - ');
    return '${base.isEmpty ? 'Música do celular' : base}.${t.ext}';
  }

  Future<bool> _uploadTracks(Api a, List<Track> todo) async {
    var sent = false;
    syncing.start('Enviando músicas ao PC', todo.length);
    try {
      // 1) o PC já tem alguma? (mesmo ID, ou a mesma música com outro ID)
      final items = <Map<String, dynamic>>[];
      for (final t in todo) {
        var size = t.fpSize, hash = t.fpHash;
        if (size == null || hash == null) (size, hash) = await fingerprint(cache.audioFile(t));
        items.add({'id': t.id, 'size': size, 'hash': hash});
      }
      final m = await a.sendJson('POST', '/api/tracks/match', {'tracks': items});
      final known = (m is Map && m['ids'] is Map) ? (m['ids'] as Map) : const {};
      for (final t in todo) {
        final pc = known[t.id];
        if (pc is! String) continue;
        await _adopt(t.id, pc);
        syncing.step();
      }
      await local.save();
      // 2) envia as outras, uma por vez
      for (final t in todo) {
        if (known.containsKey(t.id)) continue;
        if (syncWifiOnly && !await cache.onWifi()) {
          syncNote = 'Esperando Wi-Fi para enviar ${plural(syncing.total - syncing.done)} ao PC.';
          break;
        }
        try {
          final r = await a.upload(
              '/api/tracks/${t.id}/upload?name=${Uri.encodeQueryComponent(uploadName(tracks[t.id] ?? t))}', cache.audioFile(t));
          final pc = r is Map ? r['id'] : null;
          await _adopt(t.id, pc is String ? pc : t.id);
          await local.save();
          sent = true;
          Log.write('enviada ao PC: ${t.id}');
        } on ApiError catch (e) {
          Log.write('falha ao enviar ${t.id}', e);
          if (e.status == 415) {
            local.refused.add(t.id); // o PC não aceitou o arquivo: não tenta de novo
            await local.save();
          } else if (e.auth || e.status == 409 || e.status == 507 || e.status == null) {
            // senha, pasta não escolhida no PC, PC sem espaço ou sem conexão: para
            syncNote = e.message;
            break;
          }
        }
        syncing.step();
      }
    } finally {
      syncing.finish();
    }
    return sent;
  }

  static String plural(int n) => '$n ${n == 1 ? 'música' : 'músicas'}';

  /// A música [from] do celular está no PC como [to] (normalmente o mesmo ID).
  Future<void> _adopt(String from, String to) async {
    if (from != to) await _remap(from, to);
    local.uploaded.add(to);
  }

  /// Troca o ID de uma música do celular (o PC já tinha a mesma música com outro ID).
  Future<void> _remap(String from, String to) async {
    final t = local.tracks.remove(from);
    if (t == null) return;
    final nt = t.copyWith(id: to);
    if (t.own && t.path == null) {
      final a = cache.ownFile(t), b = cache.ownFile(nt);
      try {
        if (await b.exists()) {
          await a.delete();
        } else if (await a.exists()) {
          await a.rename(b.path);
        }
      } catch (e) {
        Log.write('falha ao renomear $from → $to', e);
      }
    }
    local.tracks[to] = nt;
    String m(String id) => id == from ? to : id;
    List<String> dedup(Iterable<String> ids) {
      final seen = <String>{};
      return [for (final id in ids) if (seen.add(m(id))) m(id)];
    }

    local.library = dedup(local.library);
    local.playlists = [for (final p in local.playlists) p.copyWith(tracks: dedup(p.tracks))];
    local.changes = [
      for (final c in local.changes) Change(c.op, c.list, name: c.name, tracks: [for (final id in c.tracks) m(id)], at: c.at)
    ];
    for (final set in [local.phoneLyrics, local.pendingLyrics, local.replaced]) {
      if (set.remove(from)) set.add(to);
    }
    local.order = {for (final e in local.order.entries) e.key: dedup(e.value)};
    final name = local.names.remove(from), shift = local.shift.remove(from);
    if (name != null) local.names[to] = name;
    if (shift != null) local.shift[to] = shift;
    await cache.renameId(from, to);
    final s = phoneSession;
    if (s != null && (s.current == from || s.queue.contains(from))) {
      await saveSession(Session(
          queue: [for (final id in s.queue) m(id)],
          current: s.current == null ? null : m(s.current!),
          pos: s.pos,
          shuffle: s.shuffle,
          repeat: s.repeat,
          source: s.source,
          updated: s.updated));
    }
    Log.write('música $from já estava no PC como $to');
  }

  Future<bool> _pushLyrics(Api a) async {
    var sent = false;
    for (final id in [...local.pendingLyrics]) {
      if (local.replaced.contains(id)) continue; // este servidor não troca a letra do PC
      // a música precisa estar no PC (as do celular vão antes, em _uploadTracks)
      if (!_pcTracks.containsKey(id) && !local.uploaded.contains(id)) continue;
      final f = cache.phoneLyricsFile(id);
      if (!await f.exists()) {
        local.pendingLyrics.remove(id);
        local.phoneLyrics.remove(id);
        continue;
      }
      try {
        final r = await a.sendJson('PUT', '/api/tracks/${Uri.encodeComponent(id)}/lyrics', {'lrc': await f.readAsString()});
        Log.write('letra $id enviada ao PC (${r is Map && r['saved'] == true ? 'gravada' : 'o PC já tinha uma'})');
      } on ApiError catch (e) {
        if (e.status != 404 && e.status != 400 && e.status != 422) rethrow;
        Log.write('letra $id não foi para o PC', e); // música sumiu no PC ou letra inválida
      }
      local.pendingLyrics.remove(id);
      local.phoneLyrics.remove(id);
      await cache.adoptPhoneLyrics(id);
      await local.save();
      sent = true;
    }
    return sent;
  }

  Future<bool> _pushChanges(Api a) async {
    if (local.changes.isEmpty) return false;
    // mudanças que citam músicas do celular ainda não enviadas esperam (o PC ignoraria)
    final waiting = {for (final t in toUpload) t.id};
    if (local.changes.any((c) => c.tracks.any(waiting.contains))) return false;
    final batch = [...local.changes];
    await a.sendJson('POST', '/api/playlists/changes', {'changes': [for (final c in batch) c.toJson()]});
    // tira só as enviadas (outras podem ter chegado enquanto isso) e já aplica sobre a cópia
    // do PC, para nada sumir da tela se a leitura seguinte falhar
    local.changes = [for (final c in local.changes) if (!batch.contains(c)) c];
    _pcPlaylists = applyChanges(_pcPlaylists, batch);
    await local.save();
    await _saveSnapshot();
    _rebuild();
    Log.write('${batch.length} mudanças de playlists enviadas ao PC');
    return true;
  }

  // ------------------------------------------------ apagar e devolver
  /// Confere o que mudou no PC (a cada leitura):
  /// - [erased]: apagadas no PC com "Apagar dos dois lados" -> apaga no celular também;
  /// - músicas que sumiram do PC ([Track.gone]): se o celular tem o arquivo, ela volta para o
  ///   PC na sincronização (as do celular são reenviadas; as do PC guardadas no celular
  ///   passam a ser do celular). Para uma música sumir de vez, só "Apagar dos dois lados".
  Future<void> _reconcile(Set<String> erased) async {
    var changed = false;
    for (final id in erased) {
      local.pendingErase.remove(id);
      final t = local.tracks[id] ?? _pcTracks[id];
      if (local.tracks.containsKey(id) || (t != null && cache.has(t))) {
        await _eraseLocal(t!);
        changed = true;
      }
    }
    if (apiVersion >= 3) {
      for (final t in _pcTracks.values) {
        if (!t.gone || local.pendingErase.contains(t.id)) continue;
        if (local.tracks.containsKey(t.id)) {
          if (local.uploaded.remove(t.id)) changed = true; // (b) manda de novo
          continue;
        }
        final f = cache.cacheFile(t);
        if (!await f.exists()) continue;
        // (a) a cópia guardada vira música do celular (e volta para o PC)
        try {
          final own = t.copyWith(own: true, missing: false);
          await f.rename(cache.ownFile(own).path);
          final (size, hash) = await fingerprint(cache.ownFile(own));
          local.tracks[t.id] = own.copyWith(fpSize: size, fpHash: hash);
          if (!local.library.contains(t.id)) local.library.add(t.id);
          changed = true;
          Log.write('música ${t.id} sumiu do PC: fica no celular e volta para o PC');
        } catch (e) {
          Log.write('falha ao guardar ${t.id}, que sumiu do PC', e);
        }
      }
    }
    if (changed) await local.save();
  }

  /// Tira a música do celular: arquivos, biblioteca, playlists do celular e pendências.
  /// Devolve false se o arquivo da pasta vigiada não pôde ser apagado (aí ele fica
  /// escondido: a pasta vigiada não o traz de volta).
  Future<bool> _eraseLocal(Track t) async {
    final id = t.id;
    var fileGone = true;
    final mine = local.tracks.remove(id);
    final path = mine?.path ?? t.path;
    if (path != null) {
      final f = File(path);
      if (await f.exists()) {
        final (size, hash) = await fingerprint(f);
        try {
          await f.delete();
        } catch (_) {
          fileGone = false;
          local.hidden.add('$size:$hash');
        }
      }
    }
    await cache.deleteAll(mine ?? t);
    local.library.remove(id);
    local.playlists = [
      for (final p in local.playlists) p.copyWith(tracks: [for (final x in p.tracks) if (x != id) x])
    ];
    for (final set in [local.uploaded, local.refused, local.phoneLyrics, local.pendingLyrics, local.replaced]) {
      set.remove(id);
    }
    local.names.remove(id);
    local.shift.remove(id);
    return fileGone;
  }

  /// "Apagar dos dois lados": apaga no celular agora e no PC na sincronização (lá, a música
  /// e a letra vão para a Lixeira). Devolve false se o arquivo da pasta vigiada não pôde ser
  /// apagado (o Android pode não deixar).
  Future<bool> eraseEverywhere(Track t) async {
    final onPc = _pcTracks.containsKey(t.id) || local.uploaded.contains(t.id);
    final ok = await _eraseLocal(t);
    if (onPc) local.pendingErase.add(t.id);
    await local.save();
    _rebuild();
    notifyListeners();
    _scheduleSync();
    Log.write('apagada dos dois lados: ${t.id}${onPc ? ' (falta no PC)' : ''}');
    return ok;
  }

  Future<bool> _pushErase(Api a) async {
    var sent = false;
    for (final id in [...local.pendingErase]) {
      try {
        await a.sendJson('DELETE', '/api/tracks/${Uri.encodeComponent(id)}', const {});
      } on ApiError catch (e) {
        if (e.status != 404 && e.status != 400) rethrow; // 409: o PC não conseguiu (tenta depois)
      }
      local.pendingErase.remove(id);
      await local.save();
      sent = true;
    }
    return sent;
  }

  // ------------------------------------------------------------- letras
  /// Guarda a letra achada no LRCLIB. Conectado, ela vai para o PC na sincronização
  /// (gravada como .lrc ao lado da música); sem PC, fica pendente.
  /// Se a música já tinha letra, esta toma o lugar dela no celular. Devolve como desfazer.
  Future<Future<void> Function()> saveFoundLyrics(Track t, String lrcText) async {
    final id = t.id;
    final before = await cache.phoneLyricsText(id);
    final sets = [local.phoneLyrics, local.pendingLyrics, local.replaced];
    final had = [for (final s in sets) s.contains(id)];
    final shift = local.shift.remove(id); // era o ajuste da letra antiga
    await cache.savePhoneLyrics(id, lrcText);
    if (!phoneOnly && (_pcTracks[id]?.lyrics ?? false)) local.replaced.add(id);
    local.phoneLyrics.add(id);
    local.pendingLyrics.add(id);
    await _saved();
    _scheduleSync();
    return () async {
      if (before != null) {
        await cache.savePhoneLyrics(id, before);
      } else {
        await cache.dropPhoneLyrics(id);
      }
      for (final (i, s) in sets.indexed) {
        had[i] ? s.add(id) : s.remove(id);
      }
      if (shift != null) local.shift[id] = shift;
      await _saved();
    };
  }

  /// A letra do PC foi trocada neste celular.
  bool lyricsReplaced(String id) => local.replaced.contains(id);

  /// Volta para a letra que veio do PC.
  Future<void> usePcLyrics(String id) async {
    await cache.dropPhoneLyrics(id);
    for (final s in [local.phoneLyrics, local.pendingLyrics, local.replaced]) {
      s.remove(id);
    }
    local.shift.remove(id);
    await _saved();
  }

  /// Segundos que a letra foi adiantada neste celular.
  double lyricsShift(String id) => local.shift[id] ?? 0;

  Future<void> setLyricsShift(String id, double seconds) async {
    final v = (seconds * 10).round() / 10;
    if (v == 0) {
      local.shift.remove(id);
    } else {
      local.shift[id] = v;
    }
    await _saved();
  }

  /// Busca a letra sozinho ao tocar (opção nas Configurações; desligada por padrão).
  bool get autoLyrics => prefs.getBool('letra.auto') ?? false;

  Future<void> setAutoLyrics(bool v) async {
    await prefs.setBool('letra.auto', v);
    notifyListeners();
  }

  final Set<String> _autoTried = {};

  /// Modo automático: só guarda se não houver dúvida (título, artista e duração batendo).
  Future<void> autoFindLyrics(Track t) async {
    if (!autoLyrics || _autoTried.contains(t.id)) return;
    final cur = tracks[t.id] ?? t;
    if (cur.lyrics || (cur.duration ?? 0) <= 0 || cur.title.isEmpty) return;
    _autoTried.add(t.id);
    try {
      final found = confidentMatch(
          await searchLyrics(track: cur.title, artist: cur.artist), cur.artist, cur.title, cur.duration!);
      if (found == null) {
        Log.write('letra automática: nada seguro para ${t.id}');
        return;
      }
      if (tracks[t.id]?.lyrics == true) return;
      await saveFoundLyrics(cur, toLrc(found));
      Log.write('letra automática guardada para ${t.id}');
    } catch (e) {
      Log.write('letra automática falhou para ${t.id}', e);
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

  Future<void> clearSession() => prefs.remove('sessao');

  /// A sessão do PC é mais nova que a do celular e está numa música que dá para tocar.
  bool get pcSessionIsNewer {
    final pc = pcSession;
    if (pc == null || pc.isEmpty || tracks[pc.current] == null) return false;
    final phone = phoneSession;
    return phone == null || phone.isEmpty || pc.updated > phone.updated;
  }
}
