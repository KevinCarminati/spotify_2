import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'lrclib.dart';
import 'models.dart';

/// Como as músicas ficam guardadas no celular (sempre na qualidade original, sem conversão).
enum CacheMode {
  /// Baixa só as playlists escolhidas (e as curtidas, se escolhidas).
  playlists,

  /// Baixa a biblioteca inteira.
  all,
}

/// Músicas, capas e letras guardadas no celular, para tocar sem o PC.
///
/// Arquivos (na pasta de dados do app):
/// - `musicas/<id>.<ext>`: o áudio, igual ao arquivo do PC. Enquanto copia: ".dl". Só o nome final
///   conta como copiada.
/// - `minhas/<id>.<ext>`: músicas do celular (adicionadas nele ou que ficaram ao esquecer o PC).
///   O cache nunca mexe nesta pasta.
/// - `capas/<id>`: capa embutida no arquivo.
/// - `capas_albuns/<capa>.jpg`: capa de um álbum, uma só para todas as músicas dele.
/// - `letras/<id>.json`: letra (com traduções), como o servidor entrega.
/// - `letras_celular/<id>.lrc`: letra achada pelo celular no LRCLIB (o cache nunca apaga;
///   depois de enviada ao PC, vira um `letras/<id>.json` comum).
class Cache extends ChangeNotifier {
  final SharedPreferences prefs;
  final Directory audioDir;
  final Directory ownDir;
  final Directory coverDir;
  final Directory artDir;
  final Directory lyricsDir;
  final Directory phoneLyricsDir;

  CacheMode mode;
  Set<String> chosen; // IDs das playlists escolhidas (modo playlists)
  final Map<String, int> _lastPlayed; // id -> segundos desde 1970

  Timer? _saveTimer;

  Cache._(this.prefs, this.audioDir, this.ownDir, this.coverDir, this.artDir, this.lyricsDir, this.phoneLyricsDir, this.mode,
      this.chosen, this._lastPlayed);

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
      await sub('capas_albuns'),
      await sub('letras'),
      await sub('letras_celular'),
      CacheMode.values.firstWhere((m) => m.name == prefs.getString('cache.modo'),
          orElse: () => CacheMode.all),
      (prefs.getStringList('cache.playlists') ?? const []).toSet(),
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

  /// Marca a música como ouvida agora ("Ouvidas recentemente").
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
    for (final d in [audioDir, coverDir, artDir, lyricsDir]) {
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
  Future<void> setOptions({CacheMode? mode, Set<String>? chosen}) async {
    if (mode != null) {
      this.mode = mode;
      await prefs.setString('cache.modo', mode.name);
    }
    if (chosen != null) {
      this.chosen = chosen;
      await prefs.setStringList('cache.playlists', chosen.toList());
    }
    notifyListeners();
  }

  /// Apaga o cache (músicas do PC guardadas). Capas e letras das músicas do celular
  /// ([keep]) ficam, porque sem o PC não dá para buscar de novo.
  Future<void> clearAll({Set<String> keep = const {}}) async {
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

  /// Músicas que o modo atual quer no celular.
  Set<String> wanted(Map<String, Track> tracks, List<String> library, List<Playlist> playlists) {
    switch (mode) {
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

  /// Apaga as cópias do PC que o modo escolhido não quer mais. [keep]: música tocando agora.
  Future<void> dropUnwanted(Set<String> want, {String? keep}) async {
    await for (final f in audioDir.list()) {
      final id = _idOf(f);
      if (id == keep || want.contains(id)) continue;
      try {
        await f.delete();
      } catch (_) {}
    }
    notifyListeners();
  }

  // ------------------------------------------------------------- capas
  File coverFile(String id) => File('${coverDir.path}/$id');

  File artFile(String art) => File('${artDir.path}/$art.jpg');

  /// Capa guardada no celular (a da música ou, sem ela, a do álbum), ou null.
  File? cover(Track t) {
    final own = coverFile(t.id);
    if (t.cover && own.existsSync()) return own;
    if (t.art == null) return null;
    final album = artFile(t.art!);
    return album.existsSync() ? album : null;
  }

  Future<void> saveArt(String art, List<int> data) => _save(artFile(art), (f) => f.writeAsBytes(data, flush: true));

  /// Apaga as capas de álbum que não estão em [used].
  Future<void> cleanArts(Set<String> used) async {
    await for (final f in artDir.list()) {
      if (used.contains(_idOf(f)) && f.path.endsWith('.jpg')) continue;
      try {
        await f.delete();
      } catch (_) {}
    }
  }

  Future<void> saveCover(String id, List<int> data) => _save(coverFile(id), (f) => f.writeAsBytes(data, flush: true));

  static Future<void> _save(File to, Future<void> Function(File tmp) write) async {
    final tmp = File('${to.path}.tmp');
    await write(tmp);
    await tmp.rename(to.path);
  }

  // ------------------------------------------------------------- letras
  File lyricsFile(String id) => File('${lyricsDir.path}/$id.json');

  final Map<String, Lyrics> _lyrMem = {}; // letras já lidas nesta execução

  /// Letra guardada no celular, ou null.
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

  /// A cópia da letra do PC, mesmo que o celular tenha outra no lugar dela.
  Lyrics? pcLyrics(String id) {
    try {
      return Lyrics.fromJson(jsonDecode(lyricsFile(id).readAsStringSync()) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  /// Letra vinda do PC, no formato dele.
  Future<void> saveLyrics(String id, Object? json) async {
    await _save(lyricsFile(id), (f) => f.writeAsString(jsonEncode(json), flush: true));
    _lyrMem.remove(id);
  }

  Future<void> dropLyrics(String id) async {
    final f = lyricsFile(id);
    if (await f.exists()) await f.delete();
    _lyrMem.remove(id);
  }

  // ------------------------------------------------- letras achadas no celular
  File phoneLyricsFile(String id) => File('${phoneLyricsDir.path}/$id.lrc');

  /// Guarda a letra achada no LRCLIB (texto .lrc).
  Future<void> savePhoneLyrics(String id, String lrc) async {
    await _save(phoneLyricsFile(id), (f) => f.writeAsString(lrc, flush: true));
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
  /// que o PC atualiza.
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
