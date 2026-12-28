import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import '../app.dart';
import '../core/history.dart';
import '../core/month.dart';
import '../core/year.dart';
import 'edit_lists.dart';
import 'nav.dart';
import 'retro.dart';
import 'widgets.dart';

void openSound(BuildContext context) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SoundScreen()));

/// "Seu som": o que foi ouvido em cada mês, no PC e no celular.
class SoundScreen extends StatefulWidget {
  const SoundScreen({super.key});
  @override
  State<SoundScreen> createState() => _SoundScreenState();
}

class _SoundScreenState extends State<SoundScreen> {
  static const _top = 5, _list = 25;
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);
  List<Play>? _plays;
  MonthSound? _s;
  int? _day;
  Timer? _wait;

  @override
  void initState() {
    super.initState();
    _load();
    player.current.addListener(_later);
    repo.addListener(_later);
  }

  @override
  void dispose() {
    _wait?.cancel();
    player.current.removeListener(_later);
    repo.removeListener(_later);
    super.dispose();
  }

  /// A música que acabou ainda está sendo gravada, e uma sincronização avisa várias vezes seguidas.
  void _later() {
    _wait?.cancel();
    _wait = Timer(const Duration(milliseconds: 800), _load);
  }

  Future<void> _load() async {
    final all = await repo.history.all(), now = player.meter.now;
    if (!mounted) return;
    setState(() {
      _plays = [...all, if (now != null && !all.any((p) => p.id == now.id)) now];
      _count();
    });
  }

  void _count() => _s = MonthSound(_month, _plays!, repo.tracks);

  void _go(int n) => setState(() {
        _month = DateTime(_month.year, _month.month + n);
        _day = null;
        if (_plays != null) _count();
      });

  bool get _hasBefore => _plays?.any((p) => p.at * 1000 < _month.millisecondsSinceEpoch) ?? false;
  bool get _isNow => _month.year == DateTime.now().year && _month.month == DateTime.now().month;
  /// Em janeiro, a do ano que acabou; nos meses de um ano que já passou, a dele.
  int? get _year => _isNow ? freshYear() : _month.year < DateTime.now().year ? _month.year : null;
  Widget _retro() => _year == null || _plays == null ? const SizedBox.shrink() : YearCard(year: _year!, plays: _plays!);

  String get _lastMonth => monthNames[(_month.month + 10) % 12];

  @override
  Widget build(BuildContext context) {
    final s = _s;
    return Scaffold(
      appBar: AppBar(title: const Text('Seu som', style: TextStyle(fontSize: 18))),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 28), children: [
        Row(children: [
          Expanded(child: Text(monthTitle(_month), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700))),
          IconButton(tooltip: 'Mês anterior', icon: const Icon(Icons.chevron_left), onPressed: _hasBefore ? () => _go(-1) : null),
          IconButton(tooltip: 'Próximo mês', icon: const Icon(Icons.chevron_right), onPressed: _isNow ? null : () => _go(1)),
        ]),
        const SizedBox(height: 8),
        if (s != null && (_isNow || s.songs.isEmpty)) _retro(),
        if (s != null && s.songs.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Text(
                _isNow
                    ? 'Ainda não há nada deste mês. Ouça uma música por mais de 30 segundos e ela aparece aqui.'
                    : 'Nenhuma música tocada neste mês.',
                style: const TextStyle(color: C.sub, fontSize: 15, height: 1.5)),
          ),
        if (s != null && s.songs.isNotEmpty) ...[
          if (s.artists.isNotEmpty) _hero(s),
          const SizedBox(height: 26),
          _days(s),
          const SizedBox(height: 26),
          _heading('Artistas'),
          for (final (i, a) in s.artists.take(_top).indexed)
            _Rank(
              n: i + 1,
              cover: _cover(a.song, 46, round: true),
              title: a.name,
              move: s.artistMove(i),
              value: listened(a.secs),
              onTap: () => openArtist(a.name),
            ),
          const SizedBox(height: 22),
          _heading('Músicas'),
          for (final (i, x) in s.songs.take(_top).indexed)
            _Rank(
              n: i + 1,
              cover: _cover(x, 46),
              title: x.title,
              subtitle: x.artist,
              move: s.songMove(i),
              value: plural(x.count, 'vez', 'vezes'),
              onTap: () => _play(s, x),
              onLongPress: x.track == null ? null : () => showTrackMenu(context, x.track!),
            ),
          const Padding(padding: EdgeInsets.symmetric(vertical: 20), child: Divider(height: 1)),
          _fact('Dia ${s.best + 1} foi o mais musical', '${listened(s.days[s.best])} em um dia só.'),
          s.streak > 1
              ? _fact('${s.streak} dias seguidos', 'Sua maior sequência ouvindo música no mês.')
              : _fact(plural(s.songs.length, 'música diferente', 'músicas diferentes'), 'Tocadas neste mês.'),
          s.met != null
              ? _fact('Você conheceu “${s.met!.title}”', 'Tocou pela primeira vez neste mês.')
              : _fact('${s.hour}h é a sua hora', 'Foi quando você mais ouviu música.'),
          if (s.songs.any((x) => x.track != null))
            Align(
              alignment: Alignment.centerLeft,
              child: Pill('Criar playlist com as mais tocadas', onTap: () => _playlist(s)),
            ),
          if (!_isNow) Padding(padding: const EdgeInsets.only(top: 22), child: _retro()),
        ],
      ]),
    );
  }

  Widget _heading(String text) =>
      Padding(padding: const EdgeInsets.only(bottom: 6), child: Text(text, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)));

  Widget _fact(String title, String text) => Padding(
        padding: const EdgeInsets.only(bottom: 18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w600)),
          const SizedBox(height: 2),
          Text(text, style: const TextStyle(color: C.sub)),
        ]),
      );

  Widget _cover(SongCount s, double size, {bool round = false}) =>
      CoverImage(track: s.track, size: size, radius: round ? size / 2 : 6);

  Widget _hero(MonthSound s) {
    final a = s.artists.first, t = a.song.track;
    Widget box(Color c) => Material(
          color: darkTint(c),
          borderRadius: BorderRadius.circular(14),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => openArtist(a.name),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Align(alignment: Alignment.centerLeft, child: _cover(a.song, 84, round: true)),
                const SizedBox(height: 18),
                Text(s.stays ? 'Continua sendo o seu artista número 1' : 'Seu artista número 1 do mês', style: const TextStyle(fontSize: 15)),
                // letra estreita do próprio Android
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(a.name,
                      style: const TextStyle(
                          fontFamily: 'sans-serif-condensed', fontSize: 56, height: 0.98, letterSpacing: -1, fontWeight: FontWeight.w700)),
                ),
                Text('${listened(a.secs)} juntos. Você tocou mais “${a.song.title}”.', style: const TextStyle(fontSize: 15, height: 1.4)),
              ]),
            ),
          ),
        );
    return t == null ? box(C.cardHi) : Tint(track: t, builder: (_, c) => box(c));
  }

  Widget _days(MonthSound s) {
    final d = _day, before = s.previous, most = s.days.reduce(max);
    final diff = before == null ? 0.0 : s.total - before;
    final note = d != null
        ? 'Dia ${d + 1}: ${s.days[d] > 0 ? listened(s.days[d]) : 'nada'}'
        : before == null
            ? ''
            : diff.abs() < 60
                ? 'Igual a $_lastMonth'
                : '${listened(diff.abs())} a ${diff < 0 ? 'menos' : 'mais'} que em $_lastMonth';
    const axis = TextStyle(color: C.dim, fontSize: 12);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('${listened(s.total)} de música', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
      SizedBox(height: 22, child: Text(note, style: const TextStyle(color: C.sub, fontSize: 13))),
      const SizedBox(height: 10),
      LayoutBuilder(builder: (context, box) {
        void pick(double x) => setState(() => _day = (x / box.maxWidth * s.days.length).floor().clamp(0, s.days.length - 1));
        return Semantics(
          label: 'Tempo ouvido em cada dia. O maior foi o dia ${s.best + 1}, com ${listened(most)}.',
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (e) => pick(e.localPosition.dx),
            onHorizontalDragUpdate: (e) => pick(e.localPosition.dx),
            child: SizedBox(
              height: 96,
              child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                for (final (i, v) in s.days.indexed)
                  Expanded(
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 350),
                      curve: Curves.easeOutCubic,
                      margin: const EdgeInsets.symmetric(horizontal: 1),
                      height: v > 0 ? max(9, 96 * v / most) : 3,
                      decoration: BoxDecoration(
                          color: i == d || (d == null && i == s.best) ? C.accent : const Color(0xFF3A4A57), borderRadius: BorderRadius.circular(9)),
                    ),
                  ),
              ]),
            ),
          ),
        );
      }),
      const SizedBox(height: 6),
      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        const Text('1', style: axis),
        Text('${(s.days.length / 2).ceil()}', style: axis),
        Text('${s.days.length}', style: axis),
      ]),
    ]);
  }

  void _play(MonthSound s, SongCount x) {
    final t = x.track;
    if (t == null) return toast(context, 'Esta música não está mais na biblioteca.');
    if (!repo.playable(t)) return toast(context, 'Esta música ainda não foi copiada para o celular.');
    final list = [for (final y in s.songs) if (y.track != null && repo.playable(y.track!)) y.track!];
    player.playList(list, list.indexOf(t), source: 'Seu som');
  }

  Future<void> _playlist(MonthSound s) async {
    final name = monthTitle(_month);
    final ids = [for (final x in s.songs) if (x.track != null) x.track!.id].take(_list).toList();
    if (repo.playlists.any((p) => p.label == name)) return toast(context, 'Já existe uma playlist “$name”.');
    final id = await repo.createPlaylist(name);
    await repo.addToPlaylist(id, ids);
    if (!mounted) return;
    toast(context, 'Playlist “$name” criada com ${plural(ids.length, 'música', 'músicas')}.');
    openPlaylist(context, repo.playlist(id)!);
  }
}

/// Uma linha da classificação.
class _Rank extends StatelessWidget {
  final int n;
  final Widget cover;
  final String title;
  final String? subtitle;
  final (String, int)? move;
  final String value;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  const _Rank(
      {required this.n, required this.cover, required this.title, this.subtitle, this.move, required this.value, required this.onTap, this.onLongPress});

  @override
  Widget build(BuildContext context) {
    final m = move, dir = m?.$2 ?? 0;
    final color = dir > 0 ? const Color(0xFF8FE0A8) : dir < 0 ? const Color(0xFFD99A8F) : C.accent;
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(children: [
          SizedBox(width: 24, child: Text('$n', style: const TextStyle(color: C.sub))),
          cover,
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
              if (subtitle != null || m != null)
                Text.rich(
                  TextSpan(children: [
                    if (subtitle != null) TextSpan(text: subtitle),
                    if (m != null) ...[
                      if (subtitle != null) const TextSpan(text: '  '),
                      if (m.$2 != 0)
                        WidgetSpan(
                            alignment: PlaceholderAlignment.middle,
                            child: Icon(m.$2 > 0 ? Icons.arrow_drop_up : Icons.arrow_drop_down, size: 18, color: color)),
                      TextSpan(text: m.$1, style: TextStyle(fontSize: 12, color: color)),
                    ],
                  ]),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: C.sub, fontSize: 13),
                ),
            ]),
          ),
          const SizedBox(width: 10),
          Text(value, style: const TextStyle(color: C.sub, fontSize: 13.5)),
        ]),
      ),
    );
  }
}
