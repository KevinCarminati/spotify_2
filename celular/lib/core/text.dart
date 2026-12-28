/// Texto para comparar e para separar os artistas (mesmas regras de `desktop/src/Artists.tsx`).
library;

import 'models.dart';

const _groups = {
  'a': 'áàâãäåā', 'e': 'éèêëē', 'i': 'íìîïī', 'o': 'óòôõöøō', 'u': 'úùûüū', 'c': 'çć', 'n': 'ñń', 'y': 'ýÿ', 's': 'šś', 'z': 'žźż',
};
final Map<String, String> _plain = {
  for (final e in _groups.entries)
    for (final ch in e.value.split('')) ch: e.key
};

/// Minúsculas e sem acentos. Mantém o tamanho do texto (serve para destacar o trecho achado).
String fold(String s) {
  final low = s.toLowerCase();
  final b = StringBuffer();
  for (final ch in low.split('')) {
    b.write(_plain[ch] ?? ch);
  }
  return b.toString();
}

// Duplas com "&" são um artista só; estes têm vírgula no próprio nome.
final _whole = RegExp(r'^(tyler, the creator|earth, wind & fire)', caseSensitive: false);
final _name = RegExp(r'^.+?(?=\s*[,;]|\s+(?:feat|ft)\.?\s|$)', caseSensitive: false);
final _between = RegExp(r'^(?:[\s,;]+|(?:feat|ft)\.?\s)+', caseSensitive: false);

/// "Future, Juice WRLD" → cada nome e o que vem depois dele.
List<(String, String)> splitArtists(String text) {
  final out = <(String, String)>[];
  var rest = text.trim();
  while (rest.isNotEmpty) {
    final name = _whole.firstMatch(rest)?.group(0) ?? _name.firstMatch(rest)?.group(0) ?? rest;
    final after = _between.firstMatch(rest.substring(name.length))?.group(0) ?? '';
    out.add((name, after));
    rest = rest.substring(name.length + after.length);
  }
  return out;
}

/// Nomes dos artistas de uma música.
List<String> artistsOf(String text) => [
      for (final (name, _) in splitArtists(text))
        if (name.replaceAll(RegExp(r'[\s,;]'), '').isNotEmpty) name
    ];

/// Os textos de uma música já prontos para comparar. Ficam guardados com ela: quando o nome muda, a
/// [Track] é outra, e eles são feitos de novo.
class Folded {
  final String title, artist;
  final List<(String, String)> artists; // nome e nome para comparar
  Folded._(Track t)
      : title = fold(t.title),
        artist = fold(t.artist),
        artists = [for (final a in artistsOf(t.artist)) (a, fold(a))];

  static final _made = Expando<Folded>();
  static Folded of(Track t) => _made[t] ??= Folded._(t);
}

/// Artista e título limpos para virar nome de arquivo no PC, ou o motivo da recusa. Mesmas
/// regras de `file_name` em `desktop/src-tauri/src/track.rs`.
({String artist, String title, String? error}) cleanName(String artist, String title) {
  String clean(String s) =>
      s.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '').split(RegExp(r'\s+')).where((w) => w.isNotEmpty).join(' ');
  final a = clean(artist), t = clean(title);
  String? error;
  if (t.isEmpty) {
    error = 'Digite o título da música.';
  } else if (a.contains(' - ') || (a.isEmpty && (t.contains(' - ') || RegExp(r'^\d+\s*-').hasMatch(t)))) {
    error = 'O traço entre espaços separa o artista do título; use só o que o app coloca.';
  } else if (a.length + t.length > 180) {
    error = 'O nome ficou comprido demais.';
  }
  return (artist: a, title: t, error: error);
}
