import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'models.dart';

// Busca de letras no LRCLIB (https://lrclib.net) pelo próprio celular, como o app do PC faz
// (spotify2/lrclib.py) e no mesmo formato de arquivo (.lrc com cabeçalho).
//
// Segurança: só HTTPS (redirecionamento é recusado), tempo limite, resposta com tamanho
// máximo, campos conferidos e limpos; só o texto da busca é enviado.

const _api = 'https://lrclib.net/api/search';
const _userAgent = 'Spotify2/1.0 (player de musica local)';
const _timeout = Duration(seconds: 10);
const _maxResponse = 4 * 1024 * 1024;
const _maxLyrics = 200000;
const _maxResults = 30;
const durTolerance = 2.0;

class LyricsSearchError implements Exception {
  final String message;
  const LyricsSearchError(this.message);
  @override
  String toString() => message;
}

class LrcResult {
  final String track;
  final String artist;
  final String album;
  final double duration; // 0 = desconhecida
  final bool instrumental;
  final String? synced;
  final String? plain;

  const LrcResult({
    required this.track,
    required this.artist,
    required this.album,
    required this.duration,
    required this.instrumental,
    this.synced,
    this.plain,
  });

  bool get hasLyrics => synced != null || plain != null;

  String get kind => synced != null
      ? 'sincronizada'
      : plain != null
          ? 'só texto'
          : instrumental
              ? 'instrumental'
              : 'sem letra';
}

final _ctrl = RegExp(r'[\x00-\x08\x0b-\x1f\x7f]');

String _line(Object? v, [int limit = 300]) {
  if (v is! String) return '';
  final s = v.replaceAll(RegExp(r'[\r\n\t]'), ' ').replaceAll(_ctrl, '');
  final out = s.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).join(' ');
  return out.length > limit ? out.substring(0, limit) : out;
}

String? _lyrics(Object? v) {
  if (v is! String || v.length > _maxLyrics) return null;
  final s = v.replaceAll('\r\n', '\n').replaceAll('\r', '\n').replaceAll(_ctrl, '').trim();
  return s.isEmpty ? null : s;
}

double _duration(Object? v) {
  if (v is! num) return 0;
  return v > 0 && v < 24 * 3600 ? v.toDouble() : 0;
}

/// Lê a resposta da busca (separado da rede para os testes).
List<LrcResult> parseResults(Object? items) {
  if (items is! List) throw const LyricsSearchError('resposta inválida do site de letras');
  final out = <LrcResult>[];
  for (final it in items.take(_maxResults)) {
    if (it is! Map) continue;
    final r = LrcResult(
      track: _line(it['trackName'] ?? it['name']),
      artist: _line(it['artistName']),
      album: _line(it['albumName']),
      duration: _duration(it['duration']),
      instrumental: it['instrumental'] == true,
      synced: _lyrics(it['syncedLyrics']),
      plain: _lyrics(it['plainLyrics']),
    );
    if (r.track.isNotEmpty) out.add(r);
  }
  return out;
}

String _cut(String s) => s.trim().length > 200 ? s.trim().substring(0, 200) : s.trim();

/// Busca por texto livre ([query]) ou por título/artista.
Future<List<LrcResult>> searchLyrics({String? query, String? track, String? artist, http.Client? client}) async {
  final params = {
    if (query != null && query.trim().isNotEmpty) 'q': _cut(query),
    if (track != null && track.trim().isNotEmpty) 'track_name': _cut(track),
    if (artist != null && artist.trim().isNotEmpty) 'artist_name': _cut(artist),
  };
  if (params.isEmpty) throw const LyricsSearchError('Digite o nome da música para buscar.');
  final c = client ?? http.Client();
  try {
    final req = http.Request('GET', Uri.parse(_api).replace(queryParameters: params))
      ..followRedirects = false
      ..headers.addAll({'User-Agent': _userAgent, 'Accept': 'application/json'});
    final resp = await c.send(req).timeout(_timeout);
    if (resp.statusCode != 200) {
      await resp.stream.drain<void>();
      throw LyricsSearchError('O site de letras respondeu com erro ${resp.statusCode}.');
    }
    final bytes = <int>[];
    await for (final chunk in resp.stream.timeout(_timeout)) {
      bytes.addAll(chunk);
      if (bytes.length > _maxResponse) throw const LyricsSearchError('Resposta grande demais do site de letras.');
    }
    Object? data;
    try {
      data = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      throw const LyricsSearchError('Resposta inválida do site de letras.');
    }
    return parseResults(data);
  } on LyricsSearchError {
    rethrow;
  } on TimeoutException {
    throw const LyricsSearchError('O site de letras demorou demais para responder.');
  } on SocketException {
    throw const LyricsSearchError('Sem internet (ou o site de letras está fora do ar).');
  } catch (e) {
    throw LyricsSearchError('Falha ao buscar a letra: $e');
  } finally {
    if (client == null) c.close();
  }
}

// ------------------------------------------------------------------ escolha
const _accents = {
  'á': 'a', 'à': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a', 'é': 'e', 'è': 'e', 'ê': 'e', 'ë': 'e',
  'í': 'i', 'ì': 'i', 'î': 'i', 'ï': 'i', 'ó': 'o', 'ò': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o',
  'ú': 'u', 'ù': 'u', 'û': 'u', 'ü': 'u', 'ç': 'c', 'ñ': 'n', 'ý': 'y', 'ÿ': 'y',
};
final _alnum = RegExp(r'[\p{L}\p{N}]', unicode: true);

/// Texto para comparação: sem acentos, minúsculo, só letras e números.
String simplify(String text) {
  final b = StringBuffer();
  for (final ch in text.toLowerCase().split('')) {
    final c = _accents[ch] ?? ch;
    if (_alnum.hasMatch(c)) b.write(c);
  }
  return b.toString();
}

bool durationMatch(LrcResult r, double length) =>
    length > 0 && r.duration > 0 && (r.duration - length).abs() <= durTolerance;

/// Duração igual à do arquivo primeiro, depois sincronizadas, depois só texto.
List<LrcResult> rank(List<LrcResult> results, double length) {
  int key(LrcResult r) => (durationMatch(r, length) ? 0 : 4) + (r.hasLyrics ? 0 : 2) + (r.synced != null ? 0 : 1);
  final out = [...results];
  out.sort((a, b) {
    final k = key(a).compareTo(key(b));
    if (k != 0) return k;
    if (length <= 0) return 0;
    double d(LrcResult r) => r.duration > 0 ? (r.duration - length).abs() : 0;
    return d(a).compareTo(d(b));
  });
  return out;
}

/// Para a busca automática: só devolve um resultado se não houver dúvida (mesmo título,
/// mesmo artista, duração batendo e um único artista possível).
LrcResult? confidentMatch(List<LrcResult> results, String artist, String song, double length) {
  final wantT = simplify(song), wantA = simplify(artist);
  final cands = [
    for (final r in results)
      if (r.hasLyrics &&
          !r.instrumental &&
          durationMatch(r, length) &&
          simplify(r.track) == wantT &&
          (wantA.isEmpty || simplify(r.artist) == wantA))
        r
  ];
  if (cands.isEmpty || cands.map((r) => simplify(r.artist)).toSet().length != 1) return null;
  cands.sort((a, b) {
    final s = (a.synced == null ? 1 : 0).compareTo(b.synced == null ? 1 : 0);
    return s != 0 ? s : (a.duration - length).abs().compareTo((b.duration - length).abs());
  });
  return cands.first;
}

String _tag(String v) => v.replaceAll('[', '(').replaceAll(']', ')');

/// Texto do .lrc (mesmo cabeçalho que o PC grava).
String toLrc(LrcResult r) {
  final head = ['[ar:${_tag(r.artist)}]', '[ti:${_tag(r.track)}]'];
  if (r.album.isNotEmpty) head.add('[al:${_tag(r.album)}]');
  if (r.duration > 0) {
    final s = r.duration.round();
    head.add('[length:${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}]');
  }
  head.add('[re:Spotify 2 - LRCLIB]');
  return '${head.join('\n')}\n\n${r.synced ?? r.plain ?? ''}\n';
}

// ------------------------------------------------------------- formato LRC
/// A letra guardada do PC de volta em texto .lrc (sem as traduções).
String lrcOf(Lyrics l) {
  if (!l.synced) return '${[for (final x in l.lines) x.text].join('\n')}\n';
  String two(int n) => n.toString().padLeft(2, '0');
  String time(double t) {
    final cs = (t * 100).round();
    return '[${two(cs ~/ 6000)}:${two(cs ~/ 100 % 60)}.${two(cs % 100)}]';
  }

  final ms = (l.offset * 1000).round();
  return [
    if (ms != 0) '[offset:${ms > 0 ? '+' : ''}$ms]',
    for (final x in l.lines) '${time(x.t)}${x.text}',
    '',
  ].join('\n');
}

final _timeRe = RegExp(r'\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]');
final _metaRe = RegExp(r'^\[(ar|ti|al|au|by|re|ve|tool|lang|length|offset|#)\s*:(.*)\]$', caseSensitive: false);
final _wordRe = RegExp(r'<\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?>');

/// Interpreta um .lrc como o PC (lrc.py `parse`). null se não houver letra.
Lyrics? parseLrc(String text) {
  final timed = <LyricLine>[];
  final plain = <String>[];
  var offset = 0.0;
  for (final raw in text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n')) {
    final line = raw.trim();
    if (line.isEmpty) {
      plain.add('');
      continue;
    }
    final times = <double>[];
    var pos = 0;
    while (true) {
      final m = _timeRe.matchAsPrefix(line, pos);
      if (m == null) break;
      final frac = m.group(3);
      times.add(int.parse(m.group(1)!) * 60 +
          int.parse(m.group(2)!) +
          (frac == null ? 0.0 : int.parse(frac) / pow10(frac.length)));
      pos = m.end;
    }
    if (times.isNotEmpty) {
      final txt = line.substring(pos).replaceAll(_wordRe, '').trim();
      for (final t in times) {
        timed.add(LyricLine(t, txt));
      }
      continue;
    }
    final meta = _metaRe.firstMatch(line);
    if (meta != null) {
      if (meta.group(1)!.toLowerCase() == 'offset') {
        final v = int.tryParse(meta.group(2)!.trim());
        if (v != null) offset = v / 1000;
      }
      continue;
    }
    plain.add(line.replaceAll(_wordRe, '').trim());
  }
  if (timed.isNotEmpty) {
    // ordenação estável: frases no mesmo tempo mantêm a ordem
    final idx = List.generate(timed.length, (i) => i)
      ..sort((a, b) {
        final c = timed[a].t.compareTo(timed[b].t);
        return c != 0 ? c : a.compareTo(b);
      });
    return Lyrics(synced: true, offset: offset, lines: [for (final i in idx) timed[i]], translations: const {});
  }
  while (plain.isNotEmpty && plain.first.isEmpty) {
    plain.removeAt(0);
  }
  while (plain.isNotEmpty && plain.last.isEmpty) {
    plain.removeLast();
  }
  if (plain.isEmpty) return null;
  return Lyrics(synced: false, offset: 0, lines: [for (final p in plain) LyricLine(0, p)], translations: const {});
}

int pow10(int n) {
  var v = 1;
  for (var i = 0; i < n; i++) {
    v *= 10;
  }
  return v;
}
