import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import 'local.dart';
import 'log.dart';
import 'models.dart';

/// Formatos aceitos (os mesmos do PC: desktop/src-tauri/src/track.rs AUDIO_EXTS).
const audioExts = {'mp3', 'wav', 'ogg', 'flac', 'm4a'};

/// Trecho lido para a impressão digital (igual ao FP_BYTES do PC).
const fpBytes = 16384;

/// Impressão digital igual à do PC (biblioteca.py `fingerprint`): tamanho + sha1 de 16 KB do
/// meio do arquivo. Reconhece o arquivo depois de renomeado ou movido.
Future<(int, String)> fingerprint(File f) async {
  final size = await f.length();
  final raf = await f.open();
  try {
    await raf.setPosition(size ~/ 2 - fpBytes ~/ 2 < 0 ? 0 : size ~/ 2 - fpBytes ~/ 2);
    final data = await raf.read(fpBytes);
    return (size, sha1.convert(data).toString());
  } finally {
    await raf.close();
  }
}

/// Número, título e artista a partir do nome do arquivo, como no PC (track.py):
/// "0001 - Artista - Música.mp3" → ("0001", "Música", "Artista").
(String?, String, String) parseName(String fileName) {
  var stem = fileName;
  final dot = stem.lastIndexOf('.');
  if (dot > 0) stem = stem.substring(0, dot);
  String? number;
  var title = stem.trim();
  final m = RegExp(r'^\s*(\d+)\s*-\s*(.*)$').firstMatch(stem);
  if (m != null) {
    number = m.group(1);
    title = m.group(2)!.trim();
  }
  var artist = '';
  final sep = title.indexOf(' - ');
  if (sep >= 0) {
    artist = title.substring(0, sep).trim();
    title = title.substring(sep + 3).trim();
  }
  return (number, title, artist);
}

/// O arquivo começa com a assinatura do formato da extensão? (MP3: "ID3" ou cabeçalho de
/// quadro; WAV: "RIFF....WAVE"; OGG: "OggS"; FLAC: "fLaC"; M4A: "ftyp" depois do tamanho). Recusa arquivos que só têm o
/// nome de música. O PC confere de novo ao receber (e também lê a duração).
Future<bool> looksLikeAudio(File f, String ext) async {
  List<int> h;
  try {
    final raf = await f.open();
    try {
      h = await raf.read(12);
    } finally {
      await raf.close();
    }
  } catch (_) {
    return false;
  }
  bool starts(String s) => h.length >= s.length && String.fromCharCodes(h.take(s.length)) == s;
  switch (ext) {
    case 'mp3':
      return starts('ID3') || (h.length > 1 && h[0] == 0xFF && (h[1] & 0xE0) == 0xE0);
    case 'wav':
      return starts('RIFF') && h.length >= 12 && String.fromCharCodes(h.sublist(8, 12)) == 'WAVE';
    case 'ogg':
      return starts('OggS');
    case 'flac':
      return starts('fLaC') || starts('ID3');
    case 'm4a':
      return h.length >= 8 && String.fromCharCodes(h.sublist(4, 8)) == 'ftyp';
  }
  return false;
}

String extOf(String name) {
  final dot = name.lastIndexOf('.');
  return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
}

/// Duração lida pelo próprio player (null se não der: a música entra mesmo assim, e a
/// duração aparece quando ela tocar).
Future<double?> probeDuration(String path) async {
  AudioPlayer? p;
  try {
    p = AudioPlayer();
    final d = await p.setFilePath(path).timeout(const Duration(seconds: 10));
    return d == null ? null : d.inMilliseconds / 1000;
  } catch (_) {
    return null;
  } finally {
    try {
      await p?.dispose();
    } catch (_) {}
  }
}

/// Como a duração é lida (os testes trocam por uma simulada: no PC não há player do Android).
Future<double?> Function(String path) durationOf = probeDuration;

/// Monta a música do celular para um arquivo.
Future<Track> makeTrack(File f, String fileName, {String? id, String? path}) async {
  final (size, hash) = await fingerprint(f);
  final (number, title, artist) = parseName(fileName);
  return Track(
    id: id ?? newId(),
    title: title,
    artist: artist,
    number: number,
    ext: extOf(fileName),
    size: size,
    duration: await durationOf(f.path),
    own: path == null,
    path: path,
    fpSize: size,
    fpHash: hash,
  );
}

/// Andamento de uma importação (para mostrar na tela).
class ImportProgress extends ChangeNotifier {
  bool busy = false;
  String text = '';
  int done = 0;
  int total = 0;

  void start(String t, int n) {
    busy = true;
    text = t;
    done = 0;
    total = n;
    notifyListeners();
  }

  void step() {
    done++;
    notifyListeners();
  }

  void finish() {
    busy = false;
    notifyListeners();
  }
}

/// Resultado de uma importação ou procura na pasta.
class ImportResult {
  int added = 0;
  int repeated = 0; // já estavam no celular (mesma impressão digital)
  int failed = 0;
  int moved = 0; // pasta vigiada: arquivo renomeado/movido reconhecido
  int gone = 0; // pasta vigiada: arquivo que sumiu

  String summary() {
    String n(int v, String one, String many) => '$v ${v == 1 ? one : many}';
    final parts = [
      if (added > 0) n(added, 'música adicionada', 'músicas adicionadas'),
      if (repeated > 0) n(repeated, 'já estava no celular', 'já estavam no celular'),
      if (moved > 0) n(moved, 'renomeada ou movida', 'renomeadas ou movidas'),
      if (gone > 0) n(gone, 'saiu da pasta', 'saíram da pasta'),
      if (failed > 0) n(failed, 'não deu para adicionar', 'não deram para adicionar'),
    ];
    return parts.isEmpty ? 'Nenhuma música nova.' : '${parts.join(', ')}.';
  }
}

/// Lista os arquivos de áudio de uma pasta (com as subpastas).
Future<List<File>> listAudio(Directory dir) async {
  final out = <File>[];
  try {
    await for (final e in dir.list(recursive: true, followLinks: false)) {
      if (e is File && audioExts.contains(extOf(e.path))) out.add(e);
    }
  } catch (e) {
    Log.write('falha ao listar ${dir.path}', e);
  }
  out.sort((a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()));
  return out;
}
