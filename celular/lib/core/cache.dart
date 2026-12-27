import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'log.dart';
import 'lrclib.dart';
import 'models.dart';

/// Como as músicas ficam guardadas no celular (sempre na qualidade original, sem conversão).
enum CacheMode {
  /// Guarda o que você ouve, até o limite de espaço; sai o que foi ouvido há mais tempo.
  auto,

  /// Baixa só as playlists escolhidas (e as curtidas, se escolhidas).
  playlists,

  /// Baixa a biblioteca inteira.
  all,
}

/// Músicas, capas e letras guardadas no celular, para tocar sem o PC.
///
/// Arquivos (na pasta de dados do app):
/// - `musicas/<id>.<ext>`: o áudio, igual ao arquivo do PC. Enquanto baixa: ".dl" (download) ou
///   ".part" (guardado enquanto toca, no modo automático). Só o nome final conta como baixado.
/// - `minhas/<id>.<ext>`: músicas do celular (adicionadas nele ou que ficaram ao esquecer o PC).
///   O cache nunca mexe nesta pasta.
/// - `capas/<id>`: capa embutida no arquivo.
/// - `letras/<id>.json`: letra (com traduções), como o servidor entrega.
/// - `letras_celular/<id>.lrc`: letra achada pelo celular no LRCLIB (o cache nunca apaga;
///   depois de enviada ao PC, vira um `letras/<id>.json` comum).
class Cache extends ChangeNotifier {
  final SharedPreferences prefs;
  final Directory audioDir;
  final Directory ownDir;
  final Directory coverDir;
  final Directory lyricsDir;
  final Directory phoneLyricsDir;

  CacheMode mode;
  int limitMb;
  Set<String> chosen; // IDs das playlists escolhidas (modo playlists)
  bool wifiOnly;
  final Map<String, int> _lastPlayed; // id -> segundos desde 1970

  // andamento dos downloads (para a tela de Configurações)
  bool downloading = false;
  int done = 0;
  int total = 0;
  int failed = 0;
  String? status;
  int _gen = 0; // muda a cada sync: os downloads de um sync antigo param
  Timer? _saveTimer;
  final Map<String, Future<File?>> _coverJobs = {};

  Cache._(this.prefs, this.audioDir, this.ownDir, this.coverDir, this.lyricsDir, this.phoneLyricsDir, this.mode, this.limitMb,
      this.chosen, this.wifiOnly, this._lastPlayed);

  static Future<Cache> open(SharedPreferences prefs) async {
    final base = await getApplicationSupportDirectory();
    Future<Directory> sub(String name) => Directory('${base.path}/$name').create(recursive: true);
    final last = <String, int>{};
    try {
      final raw = jsonDecode(prefs.getString('cache.ouvidas') ?? '{}');
      if (raw is Map) raw.forEach((k, v) => last[k.toString()] = (v as num).toInt());
    } catch (_) {}
    return Cache._(
      prefs,
      await sub('musicas'),
      await sub('minhas'),
      await sub('capas'),
      await sub('letras'),
      await sub('letras_celular'),
      CacheMode.values.firstWhere((m) => m.name == prefs.getString('cache.modo'),
          orElse: () => CacheMode.auto),
      prefs.getInt('cache.limite') ?? 2048,
      (prefs.getStringList('cache.playlists') ?? const []).toSet(),
      prefs.getBool('cache.wifi') ?? true,
      last,
    );
  }

  // ------------------------------------------------------------- arquivos
  /// Arquivo de áudio da música no celular: na pasta vigiada ([Track.path]), em `minhas/`
  /// (músicas do celular) ou no cache (`musicas/`, músicas do PC).
  File audioFile(Track t) {
    if (t.path != null) return File(t.path!);
    return t.own ? ownFile(t) : cacheFile(t);
  }

  File cacheFile(Track t) => File('${audioDir.path}/${t.id}.${t.ext}');
  File ownFile(Track t) => File('${ownDir.path}/${t.id}.${t.ext}');
  bool has(Track t) => audioFile(t).existsSync();

  /// Marca a música como ouvida agora (ordem de saída do modo automático).
  void touch(String id) {
    _lastPlayed[id] = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 3),
        () => prefs.setString('cache.ouvidas', jsonEncode(_lastPlayed)));
  }

  /// IDs das músicas ouvidas por último, da mais nova para a mais antiga.
  List<String> get recent => (_lastPlayed.keys.toList()..sort((a, b) => _lastPlayed[b]!.compareTo(_lastPlayed[a]!)));

  /// ID da música a partir do nome do arquivo ("abc123.mp3", "abc123.mp3.part" → "abc123").
  static String _idOf(FileSystemEntity f) => f.uri.pathSegments.last.split('.').first;

  /// Espaço do cache (músicas do PC guardadas), capas e letras.
  Future<int> usedBytes() async {
    var total = 0;
    for (final d in [audioDir, coverDir, lyricsDir]) {
      await for (final f in d.list()) {
        if (f is File) total += await f.length();
      }
    }
    return total;
  }

  /// (quantidade, bytes) das músicas do celular guardadas em `minhas/`.
  Future<(int, int)> ownUsage() async {
    var n = 0, total = 0;
    await for (final f in ownDir.list()) {
      if (f is File && !f.path.endsWith('.tmp')) {
        n++;
        total += await f.length();
      }
    }
    return (n, total);
  }

  Future<int> countAudio() async {
    var n = 0;
    await for (final f in audioDir.list()) {
      final name = f.uri.pathSegments.last;
      if (f is File && !name.endsWith('.part') && !name.endsWith('.dl') && !name.endsWith('.mime')) n++;
    }
    return n;
  }

  // ------------------------------------------------------------ opções
  Future<void> setOptions({CacheMode? mode, int? limitMb, Set<String>? chosen, bool? wifiOnly}) async {
    if (mode != null) {
      this.mode = mode;
      await prefs.setString('cache.modo', mode.name);
    }
    if (limitMb != null) {
      this.limitMb = limitMb;
      await prefs.setInt('cache.limite', limitMb);
    }
    if (chosen != null) {
      this.chosen = chosen;
      await prefs.setStringList('cache.playlists', chosen.toList());
    }
    if (wifiOnly != null) {
      this.wifiOnly = wifiOnly;
      await prefs.setBool('cache.wifi', wifiOnly);
    }
    notifyListeners();
  }

  /// Para os downloads em andamento.
  void cancel() {
    _gen++;
    if (downloading) {
      downloading = false;
      status = null;
      notifyListeners();
    }
  }

  /// Apaga o cache (músicas do PC guardadas). Capas e letras das músicas do celular
  /// ([keep]) ficam, porque sem o PC não dá para buscar de novo.
  Future<void> clearAll({Set<String> keep = const {}}) async {
    cancel();
    for (final d in [audioDir, coverDir, lyricsDir]) {
      await for (final f in d.list()) {
        if (d != audioDir && keep.contains(_idOf(f))) continue;
        try {
          await f.delete(recursive: true);
        } catch (_) {}
      }
    }
    _lyrMem.clear();
    _lastPlayed.clear();
    await prefs.remove('cache.ouvidas');
    notifyListeners();
  }

  Future<bool> onWifi() async {
    final r = await Connectivity().checkConnectivity();
    return r.contains(ConnectivityResult.wifi) || r.contains(ConnectivityResult.ethernet);
  }

  /// Músicas que o modo atual quer no celular.
  Set<String> wanted(Map<String, Track> tracks, List<String> library, List<Playlist> playlists) {
    switch (mode) {
      case CacheMode.auto:
        return {};
      case CacheMode.all:
        final all = <String>{...library};
        for (final p in playlists) {
          all.addAll(p.tracks);
        }
        return all.where((id) => tracks[id] != null && !tracks[id]!.missing).toSet();
      case CacheMode.playlists:
        final ids = <String>{};
        for (final p in playlists) {
          if (chosen.contains(p.id)) ids.addAll(p.tracks);
        }
        return ids.where((id) => tracks[id] != null && !tracks[id]!.missing).toSet();
    }
  }

  /// Ajusta o que está no celular ao modo escolhido: apaga o que sobrou e baixa o que falta.
  /// [keep]: música tocando agora (nunca apagada).
  Future<void> sync(Api api, Map<String, Track> tracks, List<String> library,
      List<Playlist> playlists, {String? keep}) async {
    final gen = ++_gen;
    final want = wanted(tracks, library, playlists);
    failed = 0;

    // 1) limpeza
    if (mode == CacheMode.auto) {
      await enforceLimit(keep: keep);
    } else {
      await for (final f in audioDir.list()) {
        final id = _idOf(f);
        if (id != keep && !want.contains(id)) {
          try {
            await f.delete();
          } catch (_) {}
        }
      }
    }
    // músicas que saíram do PC
    await for (final f in audioDir.list()) {
      final id = _idOf(f);
      if (id != keep && !tracks.containsKey(id)) {
        try {
          await f.delete();
        } catch (_) {}
      }
    }

    // 2) downloads
    final todo = [for (final id in want) if (!has(tracks[id]!)) tracks[id]!];
    if (gen != _gen) return;
    if (todo.isEmpty) {
      downloading = false;
      status = null;
      notifyListeners();
      return;
    }
    downloading = true;
    done = 0;
    total = todo.length;
    status = null;
    notifyListeners();
    for (final t in todo) {
      if (gen != _gen) return;
      if (wifiOnly && !await onWifi()) {
        status = 'Esperando Wi-Fi para baixar (faltam ${total - done}).';
        downloading = false;
        notifyListeners();
        return;
      }
      try {
        await api.download(api.audioUri(t.id), audioFile(t), cancelled: () => gen != _gen);
        await cover(api, t);
        if (t.lyrics) await lyrics(api, t);
      } on ApiError catch (e) {
        if (gen != _gen) return;
        failed++;
        if (e.auth) {
          status = e.message;
          break;
        }
      } catch (_) {
        if (gen != _gen) return;
        failed++;
      }
      done++;
      notifyListeners();
    }
    if (gen != _gen) return;
    downloading = false;
    if (failed > 0 && status == null) {
      status = '$failed música(s) não foram baixadas (o PC estava ligado?). Tentar de novo.';
    }
    notifyListeners();
  }

  // ---------------------------------------------- modo automático
  final List<(Api, Track)> _played = []; // músicas tocadas esperando para serem guardadas
  bool _keeping = false;

  /// Modo automático: guarda no celular a música que começou a tocar (baixando à parte,
  /// uma de cada vez). Respeita "Baixar só no Wi-Fi".
  void keepPlayed(Api api, Track t) {
    if (_played.any((e) => e.$2.id == t.id)) return;
    _played.add((api, t));
    if (!_keeping) unawaited(_keepLoop());
  }

  Future<void> _keepLoop() async {
    _keeping = true;
    try {
      while (_played.isNotEmpty) {
        final (api, t) = _played.removeAt(0);
        if (mode != CacheMode.auto || has(t)) continue;
        if (wifiOnly && !await onWifi()) {
          _played.clear(); // sem Wi-Fi: fica para a próxima vez que tocar
          break;
        }
        final gen = _gen;
        try {
          await api.download(api.audioUri(t.id), audioFile(t), cancelled: () => gen != _gen);
          if (t.lyrics) await lyrics(api, t);
          Log.write('guardada no celular: ${t.id}');
        } catch (e) {
          Log.write('falha ao guardar ${t.id}', e);
        }
        await enforceLimit(keep: t.id);
        notifyListeners();
      }
    } finally {
      _keeping = false;
    }
  }

  /// Modo automático: apaga as músicas ouvidas há mais tempo até caber no limite.
  Future<void> enforceLimit({String? keep}) async {
    final files = <File>[];
    var used = 0;
    await for (final f in audioDir.list()) {
      if (f is File) {
        files.add(f);
        used += await f.length();
      }
    }
    final limit = limitMb * 1024 * 1024;
    if (used <= limit) return;
    files.sort((a, b) => (_lastPlayed[_idOf(a)] ?? 0).compareTo(_lastPlayed[_idOf(b)] ?? 0));
    for (final f in files) {
      if (used <= limit) break;
      if (_idOf(f) == keep) continue;
      try {
        final n = await f.length();
        await f.delete();
        used -= n;
      } catch (_) {}
    }
    notifyListeners();
  }

  // ------------------------------------------------------------- capas
  File coverFile(String id) => File('${coverDir.path}/$id');

  /// Capa da música: do celular, ou baixada do PC (e guardada). null se não tiver.
  Future<File?> cover(Api? api, Track t) {
    if (!t.cover) return Future.value(null);
    final f = coverFile(t.id);
    if (f.existsSync()) return Future.value(f);
    if (api == null) return Future.value(null);
    return _coverJobs.putIfAbsent(t.id, () async {
      try {
        final bytes = await api.getBytes(api.coverUri(t.id));
        final tmp = File('${f.path}.dl');
        await tmp.writeAsBytes(bytes, flush: true);
        await tmp.rename(f.path);
        return f;
      } catch (_) {
        return null;
      } finally {
        _coverJobs.remove(t.id);
      }
    });
  }

  // ------------------------------------------------------------- letras
  File lyricsFile(String id) => File('${lyricsDir.path}/$id.json');

  final Map<String, Lyrics> _lyrMem = {}; // letras já lidas nesta execução
  final Map<String, Future<Lyrics?>> _lyrJobs = {};

  /// Letra que já está no celular (memória ou arquivo), sem esperar a rede. null se não tiver.
  Lyrics? lyricsNow(Track t) {
    if (!t.lyrics) return null;
    final mem = _lyrMem[t.id];
    if (mem != null) return mem;
    final own = phoneLyricsFile(t.id);
    if (own.existsSync()) {
      try {
        final l = parseLrc(own.readAsStringSync());
        if (l != null) return _lyrMem[t.id] = l;
      } catch (_) {}
    }
    final f = lyricsFile(t.id);
    if (!f.existsSync()) return null;
    try {
      final l = Lyrics.fromJson(jsonDecode(f.readAsStringSync()) as Map<String, dynamic>);
      _lyrMem[t.id] = l;
      return l;
    } catch (_) {
      return null;
    }
  }

  /// Letra da música: busca no PC quando conectado (e guarda), senão a guardada no celular.
  /// Chamadas repetidas para a mesma música enquanto a busca anda esperam a mesma busca.
  Future<Lyrics?> lyrics(Api? api, Track t) {
    if (!t.lyrics) return Future.value(null);
    // letra achada no celular e ainda não enviada: o PC ainda não tem
    if (api == null || phoneLyricsFile(t.id).existsSync()) return Future.value(lyricsNow(t));
    return _lyrJobs.putIfAbsent(t.id, () async {
      final f = lyricsFile(t.id);
      final sw = Stopwatch()..start();
      try {
        final data = await api.getJson('/api/tracks/${Uri.encodeComponent(t.id)}/lyrics');
        Log.write('letra ${t.id}: ${sw.elapsedMilliseconds} ms');
        await f.writeAsString(jsonEncode(data), flush: true);
        final l = Lyrics.fromJson(data as Map<String, dynamic>);
        _lyrMem[t.id] = l;
        return l;
      } catch (e) {
        Log.write('letra ${t.id}: falhou depois de ${sw.elapsedMilliseconds} ms', e);
        return lyricsNow(t);
      } finally {
        _lyrJobs.remove(t.id);
      }
    });
  }

  // ------------------------------------------------- letras achadas no celular
  File phoneLyricsFile(String id) => File('${phoneLyricsDir.path}/$id.lrc');

  /// Guarda a letra achada no LRCLIB (texto .lrc).
  Future<void> savePhoneLyrics(String id, String lrc) async {
    final f = phoneLyricsFile(id);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(lrc, flush: true);
    await tmp.rename(f.path);
    _lyrMem.remove(id);
  }

  /// Texto da letra do celular, ou null.
  Future<String?> phoneLyricsText(String id) async {
    final f = phoneLyricsFile(id);
    return await f.exists() ? await f.readAsString() : null;
  }

  /// Tira a letra do celular (volta a valer a do PC, se houver).
  Future<void> dropPhoneLyrics(String id) async {
    final f = phoneLyricsFile(id);
    if (await f.exists()) await f.delete();
    _lyrMem.remove(id);
  }

  /// A letra foi enviada ao PC: passa a ser uma letra comum do cache (`letras/<id>.json`),
  /// que o PC atualiza (se ele já tinha outra, a dele vale).
  Future<void> adoptPhoneLyrics(String id) async {
    final f = phoneLyricsFile(id);
    if (!await f.exists()) return;
    final l = parseLrc(await f.readAsString());
    if (l != null) await lyricsFile(id).writeAsString(jsonEncode(l.toJson()), flush: true);
    await f.delete();
    _lyrMem.remove(id);
  }

  /// Apaga tudo o que o celular guarda de uma música (áudio do app, capa, letras). O arquivo
  /// de uma pasta vigiada ([Track.path]) não é tocado aqui.
  Future<void> deleteAll(Track t) async {
    for (final f in [ownFile(t), cacheFile(t), coverFile(t.id), lyricsFile(t.id), phoneLyricsFile(t.id)]) {
      try {
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    _lyrMem.remove(t.id);
    _lastPlayed.remove(t.id);
  }

  /// Uma música mudou de ID (o PC já tinha a mesma música com outro ID).
  Future<void> renameId(String from, String to) async {
    for (final (a, b) in [
      (phoneLyricsFile(from), phoneLyricsFile(to)),
      (lyricsFile(from), lyricsFile(to)),
      (coverFile(from), coverFile(to)),
    ]) {
      try {
        if (await a.exists() && !await b.exists()) await a.rename(b.path);
      } catch (_) {}
    }
    _lyrMem.remove(from);
  }
}
