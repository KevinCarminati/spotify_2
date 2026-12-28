import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'autos.dart';
import 'cache.dart';
import 'history.dart';
import 'importer.dart';
import 'link.dart';
import 'local.dart';
import 'log.dart';
import 'lrclib.dart';
import 'models.dart';
import 'text.dart';

part 'sync.dart';

/// Dados do app: conexão com o PC, biblioteca, playlists e sessão.
///
/// Dois modos:
/// - **com o PC**: a biblioteca e as playlists do PC, como estavam na última sincronização
///   (biblioteca.json), mais as músicas do celular e as mudanças feitas aqui ([LocalData]). Os dois só
///   conversam quando o usuário toca em Sincronizar (`sync.dart`).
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
  final History history;

  PcLink? link; // PC pareado
  bool phoneOnly;

  /// Músicas que a sincronização vai apagar: o player precisa soltá-las.
  void Function(Set<String> ids)? onErased;

  /// Os dados mudaram numa sincronização: o player atualiza os nomes.
  void Function()? onSynced;

  // o que veio do PC (sem as mudanças do celular)
  Map<String, Track> _pcTracks = {};
  List<String> _pcLibrary = [];
  List<Playlist> _pcPlaylists = [];
  List<Album> _pcAlbums = [];

  // resultado final
  Map<String, Track> tracks = {};
  List<String> library = [];
  List<Playlist> playlists = [];

  /// Álbuns, só com as músicas que estão em alguma lista.
  List<Album> albums = [];
  Session? pcSession;

  int? syncedAt; // última atualização com o PC (segundos desde 1970)

  Repo._(this.prefs, this.cache, this._snapshot, this.local, this.history, this.phoneOnly);

  static Future<Repo> open() async {
    final prefs = await SharedPreferences.getInstance();
    final cache = await Cache.open(prefs);
    final dir = await getApplicationSupportDirectory();
    final local = await LocalData.open(File('${dir.path}/celular.json'));
    final repo = Repo._(prefs, cache, File('${dir.path}/biblioteca.json'), local, await History.open(dir, prefs),
        prefs.getString('modo') == 'celular');
    await repo._leaveOldServer();
    if (!repo.phoneOnly) repo.link = PcLink.decode(await repo._readLink());
    if (!repo.phoneOnly) await repo._loadSnapshot();
    await repo._loadSession();
    repo._rebuild();
    repo.history.seen.addListener(repo.notifyListeners);
    unawaited(repo.history.refresh()); // sem atrasar a abertura
    return repo;
  }

  bool get connected => link != null;

  /// O PC e a identidade deste celular ficam no cofre de chaves do Android.
  static const _secrets = FlutterSecureStorage();
  static const _linkKey = 'pc.ligacao';

  Future<String?> _readLink() async {
    try {
      return await _secrets.read(key: _linkKey);
    } catch (e) {
      Log.write('não foi possível ler a ligação guardada', e);
      return null; // pede o QR code de novo
    }
  }

  /// Antes, o celular conversava com o servidor do app antigo do PC, com endereço e senha.
  Future<void> _leaveOldServer() async {
    if (prefs.getString('pc.url') == null) return;
    await _secrets.delete(key: 'pc.token');
    for (final k in ['pc.url', 'pc.token', 'cache.limite', 'cache.wifi', 'sync.wifi']) {
      await prefs.remove(k);
    }
    await prefs.setBool('pc.antigo', true);
  }

  /// Já usou com um PC pela conexão antiga: falta ler o QR code novo.
  bool get needsPairing => !phoneOnly && link == null;

  /// Já dá para usar o app (conectado a um PC ou no modo só celular).
  bool get ready => connected || phoneOnly || _pcTracks.isNotEmpty || prefs.getBool('pc.antigo') == true;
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

  /// Dá para tocar: a música está no celular.
  bool playable(Track t) => cache.has(t);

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
    _rebuildAlbums();
  }

  /// Os álbuns do PC (e os que ficaram de um PC esquecido), e a capa deles nas músicas sem capa própria.
  void _rebuildAlbums() {
    final shown = {for (final t in everySong) t.id};
    final placed = <String>{};
    albums = [
      for (final a in [..._pcAlbums, ...local.albums])
        if (a.only((id) => shown.contains(id) && placed.add(id)) case final mine when mine.songs.isNotEmpty) mine
    ];
    for (final a in albums) {
      if (a.art == null) continue;
      for (final id in a.ids) {
        if (!tracks[id]!.cover) tracks[id] = tracks[id]!.copyWith(art: a.art);
      }
    }
  }

  /// Músicas sem álbum.
  List<Track> get loose {
    final inside = {for (final a in albums) ...a.ids};
    return [for (final t in everySong) if (!inside.contains(t.id)) t];
  }

  Album? album(String id) => albums.where((a) => a.id == id).firstOrNull;

  /// Capas de álbum que o celular precisa: as dos que têm alguma música aqui.
  Set<String> get wantedArts => {
        for (final a in albums)
          if (a.art != null && a.ids.any((id) => playable(tracks[id]!))) a.art!
      };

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

  (AutoLists, Object, Object, Object, DateTime)? _autos;

  /// Listas automáticas. Refeitas quando o histórico ou a biblioteca mudam, e de hora em hora.
  AutoLists get autos {
    final a = _autos, now = DateTime.now(), plays = history.seen.value;
    if (a != null && a.$2 == plays && a.$3 == tracks && a.$4 == library && now.difference(a.$5).inMinutes < 60) return a.$1;
    final made = AutoLists(plays, everySong);
    _autos = (made, plays, tracks, library, now);
    return made;
  }

  /// Músicas que o artista fez ou de que participou.
  List<String> songsOf(String artist) {
    final key = fold(artist);
    return [for (final t in everySong) if (Folded.of(t).artists.any((a) => a.$2 == key)) t.id];
  }

  // -------------------------------------------------------------- conexão
  /// Pareia com o PC do QR code. Devolve a mensagem de erro, ou null.
  Future<String?> pair(PairCode code, String name) async {
    final PcLink made;
    try {
      made = await PcClient.pair(code, name);
    } on LinkError catch (e) {
      return e.message;
    }
    await _secrets.write(key: _linkKey, value: made.encode());
    link = made;
    await prefs.remove('pc.antigo');
    if (phoneOnly) await _leavePhoneOnly();
    // o PC pode ser outro: confere tudo de novo (o que ele já tiver não é enviado)
    local.uploaded = {};
    local.stamps = {};
    await _saved();
    Log.write('pareado com ${made.name}');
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
    cancelSync();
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
    final all = {
      ...kept,
      for (final t in local.tracks.values) t.id: t.copyWith(lufs: _pcTracks[t.id]?.lufs), // o volume medido fica
    };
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
    local.albums = [for (final a in albums) a.only(all.containsKey)]..removeWhere((a) => a.songs.isEmpty);
    local.changes = [];
    local.order = {}; // já aplicada acima
    local.replaced = {}; // sem PC, é só a letra da música
    local.uploaded = {}; // num PC novo, tudo é conferido de novo
    await local.save();
    // o que sobrou no cache (músicas do PC que não ficaram) não serve mais
    await cache.clearAll(keep: all.keys.toSet());

    link = null;
    syncedAt = null;
    pcSession = null;
    _pcTracks = {};
    _pcLibrary = [];
    _pcPlaylists = [];
    _pcAlbums = [];
    phoneOnly = true;
    await prefs.setString('modo', 'celular');
    await prefs.remove('pc.antigo');
    await _secrets.delete(key: _linkKey);
    try {
      if (await _snapshot.exists()) await _snapshot.delete();
    } catch (_) {}
    _rebuild();
    await cache.cleanArts(wantedArts);
    Log.write('PC esquecido: ${kept.length} músicas ficaram no celular');
    notifyListeners();
  }

  // -------------------------------------------------------- sincronização
  final SyncState syncing = SyncState();
  PcClient? _client;

  /// Quanto esperar pelo clique no PC.
  static Duration patience = const Duration(minutes: 2);

  /// Procura o PC até ele aceitar: o usuário pode tocar aqui antes de clicar lá.
  Future<PcClient> _findPc() async {
    final sw = Stopwatch()..start();
    while (true) {
      try {
        return await PcClient.find(link!);
      } on LinkError {
        if (_stop) throw _Cancelled();
        if (sw.elapsed >= patience) rethrow;
      }
      await Future<void>.delayed(const Duration(seconds: 1));
      if (_stop) throw _Cancelled();
    }
  }

  /// Sincroniza com o PC, nos dois sentidos. Só roda quando o usuário pede, nos dois aparelhos. [playing]: música
  /// tocando agora (não é apagada do celular no meio).
  Future<void> sync({String? playing}) async {
    if (syncing.busy || link == null) return;
    syncing
      ..error = null
      ..unknown = false
      ..summary = const []
      ..deletions = const []
      ..conflicts = const []
      ..step = 'lists'
      ..done = 0
      ..total = 0
      ..show(SyncPhase.finding);
    final sw = Stopwatch()..start();
    PcClient? c;
    try {
      _stop = false;
      c = _client = await _findPc();
      if (_stop) throw _Cancelled();
      if (link!.hosts.first != c.host) {
        link = link!.at(c.host);
        await _secrets.write(key: _linkKey, value: link!.encode());
      }
      syncing.show(SyncPhase.running);
      await _SyncJob(this, c, playing).run();
      syncing.show(SyncPhase.done);
      Log.write('sincronizado em ${sw.elapsed.inSeconds} s: ${syncing.summary.join(', ')}');
    } on _Cancelled {
      syncing.show(SyncPhase.idle);
    } on LinkError catch (e) {
      Log.write('sincronização parou', e);
      final stopped = c?.closed ?? false;
      syncing
        ..error = e.message
        ..unknown = e.unknown
        ..show(stopped ? SyncPhase.idle : SyncPhase.failed);
    } catch (e, st) {
      Log.write('sincronização parou', e, st);
      syncing
        ..error = 'Algo deu errado. Tente de novo; se continuar, copie o registro em Configurações.'
        ..show(SyncPhase.failed);
    } finally {
      c?.close();
      _client = null;
      _changed();
      onSynced?.call();
    }
  }

  bool _stop = false;

  /// Para a sincronização. A próxima continua de onde esta parou.
  void cancelSync() {
    _stop = true;
    _client?.close();
    syncing.answer(null);
  }

  void _changed() {
    _rebuild();
    notifyListeners();
  }

  /// O que falta enviar ao PC.
  int get pending =>
      toUpload.length + local.changes.length + local.pendingLyrics.length + local.pendingErase.length + local.names.length +
      local.shift.keys.where((id) => _pcTracks.containsKey(id) && !local.pendingLyrics.contains(id)).length;

  Future<void> _adoptLibrary(_Remote r) async {
    _pcTracks = r.tracks;
    _pcLibrary = r.library;
    _pcPlaylists = r.playlists;
    if (r.albums != null) {
      _pcAlbums = r.albums!;
      if (_pcAlbums.isNotEmpty && local.albums.isNotEmpty) {
        local.albums = []; // daqui em diante, valem os do PC
        await local.save();
      }
    }
    pcSession = r.session;
    _changed();
    await _saveSnapshot();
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
      _pcAlbums = [for (final a in (j['albums'] as List? ?? const [])) Album.fromJson(a as Map<String, dynamic>)];
      syncedAt = (j['synced'] as num?)?.toInt();
      if (j['session'] is Map<String, dynamic>) pcSession = Session.fromJson(j['session'] as Map<String, dynamic>);
    } catch (_) {}
  }

  Future<void> _saveSnapshot() async {
    final tmp = File('${_snapshot.path}.tmp');
    await tmp.writeAsString(jsonEncode({
      'tracks': [for (final t in _pcTracks.values) t.toJson()],
      'library': _pcLibrary,
      'playlists': [for (final p in _pcPlaylists) p.toJson()],
      'albums': [for (final a in _pcAlbums) a.toJson()],
      'synced': syncedAt,
      'session': pcSession?.toJson(),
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
    return res;
  }

  // ------------------------------------------------- playlists e favoritas
  /// A ordem desta playlist foi feita no celular (não segue a do PC).
  bool hasOwnOrder(String id) => local.order.containsKey(id);

  /// A ordem daqui é diferente da do PC. Só contam as músicas que estão nos dois.
  bool orderDiffers(String id) {
    if (!hasOwnOrder(id)) return false;
    final here = playlist(id)?.tracks ?? const <String>[];
    final pc = [for (final p in applyChanges(_pcPlaylists, local.changes)) if (p.id == id) ...p.tracks.where(here.contains)];
    return pc.join(',') != here.join(',');
  }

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

  /// Corrige o nome da música no celular. No PC, o arquivo muda ao sincronizar.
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
      } else if (syncing.busy || !local.changes.remove(c)) {
        if (c.op == 'delete') local.changes.add(Change('create', c.list, name: before.name, at: nowSec()));
        final back = c.op == 'delete' ? before.tracks : [for (final id in before.tracks) if (c.tracks.contains(id)) id];
        if (back.isNotEmpty) local.changes.add(Change('add', c.list, tracks: back, at: nowSec()));
      }
      await _saved();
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

  // ------------------------------------------------- enviar ao PC
  /// Músicas do celular que o PC ainda não tem (e que ainda estão no celular).
  List<Track> get toUpload => [
        for (final t in local.tracks.values)
          if (!local.uploaded.contains(t.id) && !local.refused.contains(t.id) && cache.has(t)) t
      ];
  /// Nome do arquivo no PC: "Artista - Título.mp3" (sem número: o PC numera depois).
  static String uploadName(Track t) {
    final base = [if (t.artist.isNotEmpty) t.artist, if (t.title.isNotEmpty) t.title].join(' - ');
    return '${base.isEmpty ? 'Música do celular' : base}.${t.ext}';
  }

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
    local.albums = [
      for (final a in local.albums)
        Album(id: a.id, name: a.name, artist: a.artist, year: a.year, art: a.art, songs: [for (final (id, n) in a.songs) (m(id), n)])
    ];
    local.order = {for (final e in local.order.entries) e.key: dedup(e.value)};
    final name = local.names.remove(from), shift = local.shift.remove(from);
    if (name != null) local.names[to] = name;
    if (shift != null) local.shift[to] = shift;
    await cache.renameId(from, to);
    await history.remap(from, to);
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

  // ------------------------------------------------ apagar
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
    local.stamps.remove(id);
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
    Log.write('apagada dos dois lados: ${t.id}${onPc ? ' (falta no PC)' : ''}');
    return ok;
  }

  // ------------------------------------------------------------- letras
  /// Guarda a letra achada no LRCLIB. Ela vai para o PC ao sincronizar (gravada como .lrc ao
  /// lado da música).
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

  /// Segundos que a letra foi adiantada neste celular, além do que já está gravado nela.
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

  /// "Nivelar o volume": as músicas altas são abaixadas para o volume das outras (opção; desligada por padrão).
  bool get leveling => prefs.getBool('volume.nivelar') ?? false;

  Future<void> setLeveling(bool v) async {
    await prefs.setBool('volume.nivelar', v);
    notifyListeners();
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
  // A posição é guardada a cada 5 s, e a fila pode ter milhares de músicas: por isso ela fica num
  // arquivo próprio, gravado só quando muda. 'sessao', nas preferências, leva o resto e diz de qual
  // gravação da fila é ('fila').
  Session? _session;
  List<String>? _savedQueue; // a fila que está no arquivo
  int _queueStamp = 0;
  Future<void> _savingSession = Future.value();
  File get _queueFile => File('${_snapshot.parent.path}/fila.json');

  Session? get phoneSession => _session;

  Future<void> _loadSession() async {
    Map<String, dynamic>? read(String? raw) {
      try {
        return raw == null ? null : jsonDecode(raw) as Map<String, dynamic>;
      } catch (_) {
        return null;
      }
    }

    final small = read(prefs.getString('sessao'));
    if (small == null) return;
    if (small['queue'] != null) {
      _session = Session.fromJson(small); // de antes de a fila ter um arquivo
      return;
    }
    final file = read(await _queueFile.readAsString().then<String?>((s) => s, onError: (_) => null));
    if (file == null) return;
    // o app foi encerrado entre as duas gravações: vale o arquivo, que está completo
    final same = small['fila'] == file['fila'];
    _session = Session.fromJson(same ? {...small, 'queue': file['queue']} : file);
    _savedQueue = _session!.queue;
    _queueStamp = file['fila'] as int? ?? 0;
  }

  Future<void> _afterSession(Future<void> Function() f) => _savingSession =
      _savingSession.then((_) => f()).catchError((Object e) => Log.write('não foi possível guardar a sessão', e));

  Future<void> saveSession(Session s) {
    _session = s;
    return _afterSession(() async {
      final small = s.toJson()..remove('queue');
      if (!listEquals(s.queue, _savedQueue)) {
        final stamp = max(_queueStamp + 1, DateTime.now().millisecondsSinceEpoch);
        final tmp = File('${_queueFile.path}.tmp');
        await tmp.writeAsString(jsonEncode({...s.toJson(), 'fila': stamp}), flush: true);
        await tmp.rename(_queueFile.path);
        _savedQueue = s.queue;
        _queueStamp = stamp;
      }
      await prefs.setString('sessao', jsonEncode({...small, 'fila': _queueStamp}));
    });
  }

  Future<void> clearSession() {
    _session = null;
    return _afterSession(() => prefs.remove('sessao'));
  }

  /// A sessão do PC é mais nova que a do celular e está numa música que dá para tocar.
  bool get pcSessionIsNewer {
    final pc = pcSession;
    if (pc == null || pc.isEmpty || tracks[pc.current] == null) return false;
    final phone = phoneSession;
    return phone == null || phone.isEmpty || pc.updated > phone.updated;
  }
}
