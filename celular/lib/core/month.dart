/// Contas de "Seu som", a partir do histórico (mesmas regras de `desktop/src/month.ts`).
library;

import 'dart:math';

import 'history.dart';
import 'models.dart';
import 'text.dart';

const monthNames = [
  'janeiro', 'fevereiro', 'março', 'abril', 'maio', 'junho', 'julho', 'agosto', 'setembro', 'outubro', 'novembro', 'dezembro',
];

String monthTitle(DateTime m) {
  final n = monthNames[m.month - 1];
  return '${n[0].toUpperCase()}${n.substring(1)} de ${m.year}';
}

/// "1 h 05", "45 min"
String listened(double secs) {
  final m = (secs / 60).round();
  if (m < 60) return '$m min';
  return '${m ~/ 60} h${m % 60 == 0 ? '' : ' ${(m % 60).toString().padLeft(2, '0')}'}';
}

class SongCount {
  final String key;
  final Track? track; // null: não está mais na biblioteca
  final String title, artist;
  int count = 0;
  double secs = 0;
  SongCount(this.key, this.track, this.title, this.artist);
}

class ArtistCount {
  final String key, name;
  double secs = 0;
  final Map<SongCount, int> _songs = {};
  ArtistCount(this.key, this.name);

  /// A música dele que mais tocou.
  SongCount get song => _songs.entries.reduce((a, b) => b.value > a.value ? b : a).key;
}

/// Junta as músicas que mudaram de ID mas têm o mesmo nome.
String playKey(String artist, String title) => fold('$artist|$title');

/// As músicas e os artistas mais ouvidos.
(List<SongCount>, List<ArtistCount>) rankPlays(List<Play> plays, Map<String, Track> tracks, Map<String, Track> names) {
  final songs = <String, SongCount>{}, artists = <String, ArtistCount>{};
  for (final p in plays) {
    // o nome certo é o de agora; o guardado só serve para as que não existem mais
    final t = tracks[p.track] ?? names[playKey(p.artist, p.title)];
    final key = t?.id ?? playKey(p.artist, p.title), artist = t?.artist ?? p.artist;
    final s = songs.putIfAbsent(key, () => SongCount(key, t, t?.label ?? p.title, artist))
      ..count += 1
      ..secs += p.secs;
    for (final name in artistsOf(artist)) {
      // numa parceria, conta inteiro para cada um
      artists.putIfAbsent(fold(name), () => ArtistCount(fold(name), name))
        ..secs += p.secs
        .._songs.update(s, (n) => n + 1, ifAbsent: () => 1);
    }
  }
  int then(int a, int b) => a != 0 ? a : b;
  return (
    songs.values.toList()..sort((a, b) => then(then(b.count - a.count, b.secs.compareTo(a.secs)), a.key.compareTo(b.key))),
    artists.values.toList()..sort((a, b) => then(b.secs.compareTo(a.secs), a.key.compareTo(b.key))),
  );
}

/// Um mês do que foi ouvido, nos dois aparelhos.
class MonthSound {
  final DateTime month;
  double total = 0;
  double? previous; // null: não há nada do mês anterior
  late final List<double> days;
  final List<double> _hours = List.filled(24, 0);
  late final List<SongCount> songs;
  late final List<ArtistCount> artists;
  late final List<String> _oldSongs, _oldArtists;
  int streak = 0;

  /// Tocada pela primeira vez neste mês.
  SongCount? met;

  static double _start(DateTime d) => d.millisecondsSinceEpoch / 1000;

  MonthSound(DateTime m, List<Play> all, Map<String, Track> tracks) : month = DateTime(m.year, m.month) {
    final from = _start(month), to = _start(DateTime(m.year, m.month + 1)), before = _start(DateTime(m.year, m.month - 1));
    final names = {for (final t in tracks.values) playKey(t.artist, t.title): t};
    final now = [for (final p in all) if (p.at >= from && p.at < to) p];
    final old = [for (final p in all) if (p.at >= before && p.at < from) p];
    double sum(List<Play> l) => l.fold(0, (n, p) => n + p.secs);
    total = sum(now);
    previous = old.isEmpty ? null : sum(old);
    final top = rankPlays(now, tracks, names);
    songs = top.$1;
    artists = top.$2;
    final (s, a) = rankPlays(old, tracks, names);
    _oldSongs = [for (final x in s) x.key];
    _oldArtists = [for (final x in a) x.key];
    days = List.filled(DateTime(m.year, m.month + 1, 0).day, 0);
    for (final p in now) {
      final d = DateTime.fromMillisecondsSinceEpoch((p.at * 1000).round());
      days[d.day - 1] += p.secs;
      _hours[d.hour] += p.secs;
    }
    var run = 0;
    for (final d in days) {
      run = d > 0 ? run + 1 : 0;
      streak = max(streak, run);
    }
    // nos primeiros meses de histórico, tudo parece novidade
    final oldest = all.fold<double>(double.infinity, (n, p) => min(n, p.at));
    if (oldest < from - 60 * 86400) {
      final known = {for (final p in all) if (p.at < from) p.track};
      met = songs.where((x) => x.track != null && !known.contains(x.track!.id)).firstOrNull;
    }
  }

  static int _top(List<double> l) => l.indexOf(l.reduce(max));
  int get best => _top(days);
  int get hour => _top(_hours);

  /// O número 1 é o mesmo do mês anterior.
  bool get stays => _oldArtists.isNotEmpty && artists.isNotEmpty && _oldArtists.first == artists.first.key;

  /// "subiu 2", "novo no mês" ou null (sem mudança, ou sem mês anterior para comparar).
  (String, int)? _move(List<String> old, String key, int i) {
    if (previous == null) return null;
    final j = old.indexOf(key);
    if (j < 0) return ('novo no mês', 0);
    return j == i ? null : j > i ? ('subiu ${j - i}', 1) : ('caiu ${i - j}', -1);
  }

  (String, int)? artistMove(int i) => _move(_oldArtists, artists[i].key, i);
  (String, int)? songMove(int i) => _move(_oldSongs, songs[i].key, i);
}
