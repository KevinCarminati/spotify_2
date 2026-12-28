/// Listas que se montam sozinhas a partir do histórico (mesmas regras de `desktop/src/autos.ts`).
library;

import 'dart:math';

import 'history.dart';
import 'models.dart';
import 'month.dart';
import 'text.dart';

enum AutoKind {
  top('Mais ouvidas', 'As 50 que você mais tocou nos últimos 30 dias, no PC e no celular.'),
  fresh('Nunca tocadas', 'As que ainda não tocaram desde que o histórico começou. As mais antigas na biblioteca vêm primeiro.'),
  old('Esquecidas', 'As que você já ouviu bastante e não tocam há mais de 3 meses.');

  final String title, rule;
  const AutoKind(this.title, this.rule);
}

class _Heard {
  int recent = 0, total = 0;
  double secs = 0, last = 0;
}

class AutoLists {
  static const _day = 86400, _days = 30, _max = 50, _forgot = 90, _often = 3;

  final Map<AutoKind, List<String>> ids = {};
  final Map<AutoKind, Map<String, String>> notes = {}; // no lugar da duração
  double? _oldest;

  /// [songs]: todas as músicas, na ordem da biblioteca.
  AutoLists(List<Play> plays, List<Track> songs, {DateTime? now}) {
    final at = (now ?? DateTime.now()).millisecondsSinceEpoch / 1000;
    String name(String artist, String title) => fold('$artist|$title');
    final known = {for (final t in songs) t.id}, names = {for (final t in songs) name(t.artist, t.title): t.id};
    final heard = <String, _Heard>{};
    for (final p in plays) {
      _oldest = min(_oldest ?? p.at, p.at);
      // a música que mudou de ID é a mesma: junta pelo nome
      final id = known.contains(p.track) ? p.track : names[name(p.artist, p.title)];
      if (id == null) continue;
      final h = heard.putIfAbsent(id, _Heard.new)
        ..total += 1
        ..last = max(heard[id]!.last, p.at);
      if (p.at < at - _days * _day) continue;
      h.recent++;
      h.secs += p.secs;
    }
    final here = [for (final t in songs) if (!t.missing) t.id], some = here.where(heard.containsKey).toList();
    final top = [for (final id in some) if (heard[id]!.recent > 0) id]
      ..sort((a, b) {
        final n = heard[b]!.recent - heard[a]!.recent;
        return n != 0 ? n : heard[b]!.secs.compareTo(heard[a]!.secs);
      });
    final old = [for (final id in some) if (heard[id]!.total >= _often && heard[id]!.last < at - _forgot * _day) id]
      ..sort((a, b) => heard[a]!.last.compareTo(heard[b]!.last));
    ids[AutoKind.top] = top.take(_max).toList();
    ids[AutoKind.fresh] = [for (final id in here) if (!heard.containsKey(id)) id].reversed.toList();
    ids[AutoKind.old] = old;
    notes[AutoKind.top] = {for (final id in ids[AutoKind.top]!) id: '${heard[id]!.recent} ${heard[id]!.recent == 1 ? 'vez' : 'vezes'}'};
    notes[AutoKind.old] = {for (final id in old) id: 'há ${(at - heard[id]!.last) ~/ _day ~/ 30} meses'};
  }

  /// Por que a lista está vazia.
  String empty(AutoKind k, {DateTime? now}) {
    final t = now ?? DateTime.now();
    switch (k) {
      case AutoKind.top:
        return 'Ouça uma música por mais de 30 segundos e ela aparece aqui.';
      case AutoKind.fresh:
        return 'Você já tocou tudo. Hora de adicionar músicas.';
      case AutoKind.old:
        final start = _oldest == null ? t : DateTime.fromMillisecondsSinceEpoch((_oldest! * 1000).round());
        final from = start.add(const Duration(days: _forgot));
        return 'Nada esquecido por enquanto.${from.isAfter(t) ? ' A lista precisa de 3 meses de histórico: pode começar a encher em ${monthNames[from.month - 1]} de ${from.year}.' : ''}';
    }
  }
}
