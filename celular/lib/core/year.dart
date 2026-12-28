/// Contas da retrospectiva, a partir do histórico do ano (mesmas regras de `desktop/src/year.ts`).
library;

import 'dart:math';

import 'history.dart';
import 'models.dart';
import 'month.dart';
import 'text.dart';

/// Cópia de demonstração: `--dart-define=ANO=2026` inventa um ano com as músicas do celular, só na
/// memória. No app normal é 0, e nada disto entra nele.
const _demo = int.fromEnvironment('ANO');

/// O ano em destaque: o que acabou, durante janeiro. Trocado nos testes.
int? Function() freshYear = () {
  if (_demo > 0) return _demo;
  final now = DateTime.now();
  return now.month == 1 ? now.year - 1 : null;
};

const _latest = 10; // precisa de histórico começado até 1º de outubro
const _forgotten = 30; // dias sem tocar para a música contar como esquecida
const yearWeeks = 52;

int topOf(List<double> l) => l.indexOf(l.reduce(max));
double _start(int y, [int m = 1]) => DateTime(y, m).millisecondsSinceEpoch / 1000;

/// A música que mais tempo ficou sem tocar e voltou.
class Comeback {
  final SongCount song;
  final double days, at;
  final int after; // quantas vezes tocou depois de voltar
  final List<double> weeks;
  const Comeback(this.song, this.days, this.at, this.after, this.weeks);
}

class YearSound {
  final int year;
  final double total, night;
  final List<double> months, hours;
  final List<SongCount> songs;
  final List<ArtistCount> artists; // no máximo 5
  final List<List<double>> artistMonths; // segundos de cada um deles, por mês
  final double first; // quando a número 1 tocou pela primeira vez
  final List<double> weeks; // e quantas vezes em cada semana
  final Comeback? back;
  const YearSound._(this.year, this.total, this.night, this.months, this.hours, this.songs, this.artists, this.artistMonths,
      this.first, this.weeks, this.back);

  int get peak => topOf(months);
  int get hour => topOf(hours);

  static (int, List<Play>, Map<String, Track>, YearSound?)? _last;

  /// null: aquele ano não tem retrospectiva.
  static YearSound? of(int year, List<Play> plays, Map<String, Track> tracks) {
    if (_last case (final y, final p, final t, final r) when y == year && identical(p, plays) && identical(t, tracks)) return r;
    final r = _of(year, _demo > 0 ? _invent(year, tracks.values.toList()) : plays, tracks);
    _last = (year, plays, tracks, r);
    return r;
  }

  static YearSound? _of(int year, List<Play> all, Map<String, Track> tracks) {
    final from = _start(year), to = _start(year + 1), oldest = all.fold<double>(double.infinity, (n, p) => min(n, p.at));
    if (oldest >= _start(year, _latest)) return null;
    final plays = [for (final p in all) if (p.at >= from && p.at < to) p]..sort((a, b) => a.at.compareTo(b.at));
    final names = {for (final t in tracks.values) playKey(t.artist, t.title): t};
    final (songs, ranked) = rankPlays(plays, tracks, names);
    if (songs.isEmpty || ranked.isEmpty) return null;
    final artists = ranked.take(5).toList(), place = {for (final (i, a) in artists.indexed) a.key: i};
    final months = List.filled(12, 0.0), hours = List.filled(24, 0.0);
    final each = [for (final _ in artists) List.filled(12, 0.0)];
    final times = <String, List<double>>{}; // quando cada música tocou, em ordem
    for (final p in plays) {
      final t = tracks[p.track] ?? names[playKey(p.artist, p.title)], d = DateTime.fromMillisecondsSinceEpoch((p.at * 1000).round());
      months[d.month - 1] += p.secs;
      hours[d.hour] += p.secs;
      for (final a in artistsOf(t?.artist ?? p.artist)) {
        final i = place[fold(a)];
        if (i != null) each[i][d.month - 1] += p.secs;
      }
      (times[t?.id ?? playKey(p.artist, p.title)] ??= []).add(p.at);
    }
    List<double> weeks(SongCount s) {
      final w = List.filled(yearWeeks, 0.0);
      for (final at in times[s.key]!) {
        w[min(yearWeeks - 1, (at - from) ~/ 604800)]++;
      }
      return w;
    }

    (SongCount, double, double, int)? back;
    for (final s in songs) {
      final t = times[s.key]!;
      for (var i = 1; i < t.length; i++) {
        final days = (t[i] - t[i - 1]) / 86400;
        if (days >= _forgotten && days > (back?.$2 ?? 0)) back = (s, days, t[i], t.length - i - 1);
      }
    }
    final total = months.fold(0.0, (a, b) => a + b);
    var night = 0.0;
    for (final (h, v) in hours.indexed) {
      if (h >= 21 || h < 5) night += v;
    }
    return YearSound._(year, total, night / total, months, hours, songs, artists, each, times[songs.first.key]!.first, weeks(songs.first),
        back == null ? null : Comeback(back.$1, back.$2, back.$3, back.$4, weeks(back.$1)));
  }

  static List<Play> _invent(int year, List<Track> all) {
    final r = Random(year), songs = (all..sort((a, b) => a.id.compareTo(b.id))).take(40).toList(), out = <Play>[];
    if (songs.isEmpty) return out;
    double weight(int i, int m) => i == 0 ? 6 + 9 * sin(m / 11 * pi) : i == 9 && m > 1 && m < 9 ? 0 : max(0.3, 5 - i * 0.2) * (0.5 + ((i * 7 + m * 3) % 11) / 8);
    const day = [5, 2, 1, 0, 0, 0, 1, 4, 6, 4, 3, 3, 5, 5, 4, 4, 5, 6, 8, 8, 9, 12, 15, 13];
    int pick(int n, double Function(int) w) {
      var x = r.nextDouble() * [for (var i = 0; i < n; i++) w(i)].reduce((a, b) => a + b);
      for (var i = 0; i < n; i++) {
        if ((x -= w(i)) < 0) return i;
      }
      return n - 1;
    }

    for (var d = DateTime(year); d.year == year; d = DateTime(d.year, d.month, d.day + 1)) {
      for (var n = 3 + r.nextInt(14); n > 0; n--) {
        final t = songs[pick(songs.length, (i) => weight(i, d.month - 1))], h = pick(24, (i) => day[i].toDouble());
        out.add(Play(id: '${out.length}', track: t.id, at: DateTime(d.year, d.month, d.day, h, r.nextInt(60)).millisecondsSinceEpoch / 1000,
            secs: 90 + r.nextInt(130).toDouble(), title: t.title, artist: t.artist, duration: 230));
      }
    }
    return out;
  }
}
