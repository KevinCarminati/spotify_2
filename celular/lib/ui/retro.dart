import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../app.dart';
import '../core/history.dart';
import '../core/log.dart';
import '../core/models.dart';
import '../core/month.dart';
import '../core/screen.dart';
import '../core/tint.dart';
import '../core/year.dart';
import 'sync_sheet.dart';
import 'widgets.dart';

const _condensed = 'sans-serif-condensed'; // letra estreita do próprio Android

String _cap(String s) => s[0].toUpperCase() + s.substring(1);
String _mins(double secs) => _number((secs / 60).round());

/// 12345 → "12.345"
String _number(int n) => '$n'.replaceAllMapped(RegExp(r'\B(?=(\d{3})+$)'), (_) => '.');
String _times(int n) => '${_number(n)} ${n == 1 ? 'vez' : 'vezes'}';
String _day(double at) {
  final d = DateTime.fromMillisecondsSinceEpoch((at * 1000).round());
  return '${d.day} de ${monthNames[d.month - 1]}';
}

// ---------------------------------------------------------------- entrada
/// Faixa que abre a retrospectiva. Não aparece se aquele ano tem pouco histórico.
class YearCard extends StatelessWidget {
  final int year;
  final List<Play> plays;
  const YearCard({super.key, required this.year, required this.plays});

  @override
  Widget build(BuildContext context) {
    final s = YearSound.of(year, plays, repo.tracks), fresh = year == freshYear();
    if (s == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Material(
        color: const Color(0xFF0D2B45),
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _open(context, s),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 16, 12, 16),
            child: Row(children: [
              Text('$year', style: const TextStyle(fontFamily: _condensed, fontSize: 34, height: 1, fontWeight: FontWeight.w700, color: C.accent)),
              const SizedBox(width: 16),
              Expanded(
                child: Text.rich(
                  TextSpan(children: [
                    TextSpan(text: fresh ? 'Sua retrospectiva chegou.\n' : 'Sua retrospectiva.\n', style: const TextStyle(fontWeight: FontWeight.w700)),
                    TextSpan(text: '${fresh ? 'Veja' : 'Reveja'} tudo o que você ouviu no ano.'),
                  ]),
                  style: const TextStyle(color: C.accent, fontSize: 14, height: 1.4),
                ),
              ),
              const Icon(Icons.chevron_right, color: C.accent),
            ]),
          ),
        ),
      ),
    );
  }
}

Future<void> _open(BuildContext context, YearSound s) async {
  final end = DateTime(s.year + 1).millisecondsSinceEpoch ~/ 1000;
  if (!repo.phoneOnly && (repo.syncedAt ?? 0) < end) {
    final sync = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Falta o que você ouviu no PC'),
        content: Text('O celular e o PC não sincronizam desde antes do fim de ${s.year}. Sincronize para a retrospectiva contar o ano inteiro.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Ver agora')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Sincronizar')),
        ],
      ),
    );
    if (sync == null || !context.mounted) return;
    if (sync) return startSync(context);
  }
  // a música muda aqui, e não na tela: ela avisa o app inteiro, que não pode ser redesenhado no meio
  final music = _musicOf(s);
  if (music != null) unawaited(player.playGuest(music));
  await Navigator.of(context, rootNavigator: true).push(PageRouteBuilder<void>(
    transitionDuration: const Duration(milliseconds: 300),
    pageBuilder: (_, _, _) => RetroScreen(s),
    transitionsBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: child),
  ));
  if (music != null) await player.endGuest();
}

/// A mais tocada que dá para tocar agora.
Track? _musicOf(YearSound s) => s.songs.map((x) => x.track).nonNulls.where(repo.playable).firstOrNull;

// ---------------------------------------------------------------- telas
enum _Kind {
  intro(0xFF071C30, 0xFF8ECBFF, 6), total(0xFF04231F, 0xFF7FE3CF, 8), clock(0xFF17112F, 0xFFD5CBFF, 8), quiz(0xFF2A1E02, 0xFFFFD75E, 0),
  artist(0xFF300E07, 0xFFFF9B80, 8), race(0xFF121214, 0xFFF3EFE6, 11), song(0xFF172108, 0xFFC8F05A, 8), top(0xFF0A2A20, 0xFFD6FFE6, 9),
  back(0xFF2B1029, 0xFFF3BDF0, 9), end(0xFF0B0B0D, 0xFFF5F5F5, 0);

  final int _back, _ink;
  final int secs; // quanto dura; 0 = espera o usuário
  const _Kind(this._back, this._ink, this.secs);
  Color get paper => Color(_back);
  Color get ink => Color(_ink);

  /// Barras apoiadas embaixo.
  bool get based => this == total || this == artist || this == back;
  bool get byMonth => based || this == song;
}

const _rain = [
  Color(0xFF8ECBFF), Color(0xFF7FD6E6), Color(0xFF7FE3CF), Color(0xFF9FE8A0), Color(0xFFC8F05A), Color(0xFFFFD75E),
  Color(0xFFFFB96B), Color(0xFFFF9B80), Color(0xFFFF9FB8), Color(0xFFF3BDF0), Color(0xFFD5CBFF), Color(0xFFB0CBFF),
];
const _raceTime = 8.2; // segundos da disputa

/// Onde as barras ficam: esquerda, largura, meio e altura. Numa tela baixa, elas descem para caber o texto.
(double, double, double, double) _area(Size z) {
  final low = z.height < 640;
  return (z.width * 0.08, z.width * 0.84, z.height * (low ? 0.765 : 0.7), z.height * (low ? 0.24 : 0.34));
}

/// Uma barra: centro, tamanho, giro, cor, opacidade e quanto pulsa.
class _Bar {
  double x = 0, y = 0, w = 0, h = 0, r = 0, o = 0, p = 0;
  Color c;
  _Bar(this.c);
  _Bar.at(this.x, this.y, this.w, this.h, this.c, this.o, this.p, [this.r = 0]);
}

/// As 52 barras, que andam de uma tela para a outra.
class _Bars {
  static const count = yearWeeks;
  final YearSound s;
  final List<_Bar> bars = List.generate(count, (_) => _Bar(C.accent));
  Color paper = _Kind.intro.paper;
  _Kind kind = _Kind.intro;
  double age = 0; // segundos nesta tela
  _Bars(this.s);

  _Bar _place(int i, Size z) {
    final (ax, aw, cy, ah) = _area(z);
    final ink = kind.ink;
    final hide = _Bar.at(ax + aw / 2, cy, 4, 0, ink, 0, 0);
    _Bar row(List<double> v, bool base, [int hot = -1, Color? color]) {
      if (i >= v.length) return hide;
      final g = aw / v.length, h = max(g * 0.62, ah * v[i] / max(v.reduce(max), 1e-9)), on = i == hot;
      return _Bar.at(ax + g * (i + 0.5), base ? cy + ah / 2 - h / 2 : cy, g * 0.62, h, on ? color! : ink, hot < 0 || on ? 1 : 0.55, 0.05);
    }

    _Bar floor(double low, double high, double turn, double o) {
      final g = z.width / count;
      return _Bar.at(g * (i + 0.5), z.height, g * 0.5, z.height * (low + high * (1 + sin(i * turn))), ink, o, 0.5);
    }

    switch (kind) {
      case _Kind.intro:
        const v = [0.42, 0.74, 1.0, 0.7, 0.38];
        final g = aw / 5;
        return i > 4 ? hide : _Bar.at(ax + g * (i + 0.5), cy, g * 0.52, ah * v[i], ink, 1, 0.24);
      case _Kind.total:
        return row(s.months, true, s.peak, const Color(0xFFFF8F70));
      case _Kind.clock:
        if (i > 23) return hide;
        final size = min(aw, ah), turn = i / 24 * pi * 2 - pi / 2, on = i == s.hour;
        final h = 8 + size * 0.36 * s.hours[i] / s.hours[s.hour], far = size * 0.2 + h / 2;
        return _Bar.at(ax + aw / 2 + cos(turn) * far, cy + sin(turn) * far, size * 0.036, h, on ? const Color(0xFFFFD75E) : ink, on ? 1 : 0.6, 0.05, turn + pi / 2);
      case _Kind.quiz:
        return floor(0.05, 0.06, 1.7, 0.16);
      case _Kind.artist:
        return row(s.artistMonths.first, true, topOf(s.artistMonths.first), Colors.white);
      case _Kind.song:
        return row(s.weeks, false);
      case _Kind.back:
        return row(s.back!.weeks, true);
      case _Kind.end:
        return floor(0.04, 0.05, 0.9, 0.14);
      case _Kind.race || _Kind.top:
        return hide
          ..x = z.width * (i + 0.5) / count
          ..y = z.height;
    }
  }

  void step(double dt, Size z, bool still) {
    paper = Color.lerp(paper, kind.paper, still ? 1 : 1 - exp(-dt / 0.14))!;
    for (final (i, b) in bars.indexed) {
      final t = _place(i, z), lag = still ? 1.0 : 1 - exp(-dt / (0.13 + (i % 13) * 0.014));
      b.r += atan2(sin(t.r - b.r), cos(t.r - b.r)) * lag;
      b.x += (t.x - b.x) * lag;
      b.y += (t.y - b.y) * lag;
      b.w += (t.w - b.w) * lag;
      b.h += (t.h - b.h) * lag;
      b.o += (t.o - b.o) * lag;
      b.p += (t.p - b.p) * lag;
      b.c = Color.lerp(b.c, t.c, lag)!;
    }
  }
}

class _BarsPainter extends CustomPainter {
  final _Bars m;
  final bool still;
  _BarsPainter(this.m, this.still, Listenable frame) : super(repaint: frame);

  @override
  void paint(Canvas canvas, Size z) {
    canvas.drawColor(m.paper, BlendMode.src);
    final ms = m.age * 1000;
    for (final (i, b) in m.bars.indexed) {
      if (b.o < 0.01 || b.h < 1) continue;
      final wave = still ? 0.0 : sin(ms / 190 + i * 1.3) * sin(ms / 430 + i * 0.7), h = max(b.w, b.h * (1 + wave * b.p));
      canvas
        ..save()
        ..translate(b.x, b.y + (m.kind.based ? (b.h - h) / 2 : 0))
        ..rotate(b.r)
        ..drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: Offset.zero, width: b.w, height: h), Radius.circular(b.w / 2)),
            Paint()..color = b.c.withValues(alpha: min(1, b.o)))
        ..restore();
    }
    final a = still ? 1.0 : ((ms - 700) / 500).clamp(0.0, 1.0);
    if (a == 0) return;
    final (ax, aw, cy, ah) = _area(z);
    void label(String t, double x, double y) {
      final p = TextPainter(
          text: TextSpan(text: t, style: TextStyle(fontFamily: 'Roboto', fontSize: 11, fontWeight: FontWeight.w600, color: m.kind.ink.withValues(alpha: a * 0.85))),
          textDirection: TextDirection.ltr)
        ..layout();
      p.paint(canvas, Offset(x - p.width / 2, y - p.height / 2));
      p.dispose();
    }

    if (m.kind.byMonth) {
      for (final (i, n) in monthNames.indexed) {
        label(n[0].toUpperCase(), ax + aw / 12 * (i + 0.5), cy + ah / 2 + 18);
      }
    }
    if (m.kind == _Kind.clock) {
      for (final h in const [0, 6, 12, 18]) {
        final turn = h / 24 * pi * 2 - pi / 2, far = min(aw, ah) * 0.2 - 15;
        label('${h}h', ax + aw / 2 + cos(turn) * far, cy + sin(turn) * far);
      }
    }
  }

  @override
  bool shouldRepaint(_BarsPainter old) => old.m != m;
}

/// Cor da barra de cada artista: a da capa, ou um tom, sempre diferente e escuro o bastante para o nome branco.
Future<List<Color>> _artistColors(YearSound s) async {
  final used = <Color>{}, seen = <String>{}, out = <Color>[];
  for (final a in s.artists) {
    final t = a.song.track, file = t == null || !t.hasCover || !seen.add(t.id) ? null : repo.cache.cover(t);
    var c = file == null ? null : await coverTint(file);
    if (c == null || used.contains(c)) {
      var n = 0;
      c = toneOf(t?.id ?? a.key);
      while (used.contains(c)) {
        c = toneOf('${a.key}${n++}');
      }
    }
    used.add(c!);
    out.add(_dim(c));
  }
  return out;
}

Color _dim(Color c) {
  final light = 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b, by = light > 0.36 ? 0.36 / light : 1.0;
  final (r, g, b) = (c.r * by, c.g * by, c.b * by);
  final up = max(r, max(g, b)) < 0.24 ? 0.18 : 0.0; // capa quase preta: sumiria no fundo
  return Color.from(alpha: 1, red: r + up, green: g + up, blue: b + up);
}

class RetroScreen extends StatefulWidget {
  final YearSound s;
  const RetroScreen(this.s, {super.key});
  @override
  State<RetroScreen> createState() => _RetroScreenState();
}

class _RetroScreenState extends State<RetroScreen> with SingleTickerProviderStateMixin {
  late final YearSound s = widget.s;
  late final _bars = _Bars(s);
  late final List<_Kind> _kinds = [
    for (final k in _Kind.values)
      if (switch (k) {
        _Kind.quiz => s.artists.length > 2,
        _Kind.race => s.artists.length > 1,
        _Kind.top => s.songs.length > 1,
        _Kind.back => s.back != null,
        _ => true,
      }) k,
  ];
  late final List<ArtistCount> _options = s.artists.take(4).toList()..shuffle();
  late final Track? _music = _musicOf(s);
  late final Ticker _ticker = createTicker(_tick);
  final _frame = ValueNotifier(0);
  final List<double> _rows = [];
  List<Color>? _colors;
  Duration _last = Duration.zero;
  Size _size = Size.zero;
  int _at = 0;
  bool _paused = false, _still = false, _saving = false;
  String? _answer, _told; // _told: como foi salvar a imagem
  Timer? _answered;
  ui.Image? _card;

  _Kind get _kind => _kinds[_at];

  @override
  void initState() {
    super.initState();
    unawaited(SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]));
    unawaited(keepScreenOn(true));
    unawaited(_artistColors(s).then((c) => mounted ? setState(() => _colors = c) : null));
    unawaited(_drawCard(s).then((i) => mounted ? setState(() => _card = i) : i.dispose()));
    _ticker.start();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MediaQuery.disableAnimationsOf(context);
  }

  @override
  void dispose() {
    _answered?.cancel();
    _ticker.dispose();
    _frame.dispose();
    _card?.dispose();
    unawaited(keepScreenOn(false));
    unawaited(SystemChrome.setPreferredOrientations([]));
    super.dispose();
  }

  void _tick(Duration now) {
    final dt = min(0.6, (now - _last).inMicroseconds / 1e6);
    _last = now;
    if (!_paused) _bars.age += dt;
    _bars.step(dt, _size, _still);
    _frame.value++;
    if (_kind.secs > 0 && _bars.age >= _kind.secs && !_still && !_paused) _go(_at + 1);
  }

  void _go(int n) {
    if (n < 0 || n >= _kinds.length) return;
    _answered?.cancel();
    if (_paused) _pause(false);
    setState(() {
      _at = n;
      _bars.kind = _kind;
      _bars.age = 0;
      _rows.clear();
      if (_kind == _Kind.quiz) _answer = null;
    });
  }

  void _pause(bool on) {
    setState(() => _paused = on);
    if (_music != null) unawaited(on ? player.pause() : player.play());
  }

  void _guess(String key) {
    setState(() => _answer = key);
    _answered = Timer(const Duration(milliseconds: 1300), () => _go(_at + 1));
  }

  Future<void> _save() async {
    if (_saving || _card == null) return;
    setState(() => _saving = true);
    var told = _told;
    try {
      final png = await _card!.toByteData(format: ui.ImageByteFormat.png);
      if (await saveImage('Retrospectiva ${s.year}.png', png!.buffer.asUint8List())) told = 'Imagem salva na galeria.';
    } catch (e, st) {
      Log.write('salvar a retrospectiva', e, st);
      told = 'Não deu para salvar a imagem.';
    }
    if (!mounted) return;
    setState(() {
      _saving = false;
      _told = told;
    });
  }

  // ------------------------------------------------ textos
  TextStyle _show(double size, {Color? color}) =>
      TextStyle(fontFamily: _condensed, fontSize: size, height: 0.94, letterSpacing: -size * 0.02, fontWeight: FontWeight.w700, color: color ?? _kind.ink);

  Widget _p(String t) => Text(t, style: TextStyle(fontSize: 18, height: 1.35, fontWeight: FontWeight.w500, color: _kind.ink));

  /// Letras grandes, no tamanho em que cabem em três linhas sem cortar palavras.
  Widget _big(String text, double most) {
    final width = _size.width - 48, height = _size.height * (_size.height < 640 ? 0.19 : 0.27);
    var size = most;
    for (; size > 24; size -= 2) {
      final p = TextPainter(text: TextSpan(text: text, style: _show(size)), textDirection: TextDirection.ltr, maxLines: 3)..layout(maxWidth: width);
      final words = TextPainter(text: TextSpan(text: text.replaceAll(' ', '\n'), style: _show(size)), textDirection: TextDirection.ltr)..layout();
      final fits = !p.didExceedMaxLines && p.height <= height && words.width <= width;
      p.dispose();
      words.dispose();
      if (fits) break;
    }
    return Padding(padding: const EdgeInsets.symmetric(vertical: 10), child: Text(text, style: _show(size), maxLines: 3, overflow: TextOverflow.ellipsis));
  }

  List<Widget> _content() {
    final wide = _size.width;
    switch (_kind) {
      case _Kind.intro:
        return [_p('Sua retrospectiva'), _big('${s.year}', wide * 0.27), _p('Tudo o que você ouviu, contado pelas barras do Gambify.')];
      case _Kind.total:
        final days = (s.total / 86400).toStringAsFixed(1).replaceAll('.', ',').replaceAll(',0', '');
        return [
          _p('Você deu play e deixou tocar por'),
          AnimatedBuilder(
            animation: _frame,
            builder: (_, _) => _count((s.total / 60).round(), _still ? 1 : 1 - pow(1 - min(1, _bars.age / 1.9), 4).toDouble(), wide),
          ),
          _p('minutos. ${s.total >= 86400 ? 'São $days dias inteiros de música. ' : ''}${_cap(monthNames[s.peak])} foi o mês mais barulhento.'),
        ];
      case _Kind.clock:
        final night = (s.night * 100).round();
        return [
          _p('Seu relógio musical marca'),
          _big('${s.hour}h', wide * 0.27),
          _p('$night% do que você ouviu tocou entre 21h e 5h.${night >= 30 ? ' Os vizinhos agradecem o fone.' : ''}'),
        ];
      case _Kind.quiz:
        return [
          _p('Antes de contar, um palpite:'),
          _big('Quem foi o seu artista do ano?', wide * 0.145),
          const SizedBox(height: 10),
          for (final o in _options) Padding(padding: const EdgeInsets.only(bottom: 12), child: _option(o)),
        ];
      case _Kind.artist:
        final a = s.artists.first, m = s.artistMonths.first, best = topOf(m);
        return [
          _p('${_answer == null ? '' : _answer == a.key ? 'Acertou! ' : 'Quase! '}Seu artista do ano'),
          _big(a.name, wide * 0.21),
          _p('${_mins(a.secs)} minutos juntos. ${_cap(monthNames[best])} foi o auge: ${listened(m[best]).replaceAll(' ', '\u00A0')} em um mês só.'),
        ];
      case _Kind.race:
        return [
          _p('A disputa pelo topo, mês a mês'),
          const SizedBox(height: 28),
          SizedBox(height: _size.height * 0.46, child: AnimatedBuilder(animation: _frame, builder: (_, _) => _race())),
        ];
      case _Kind.song:
        final x = s.songs.first;
        return [
          _p('A música do seu ano'),
          _big(x.title, wide * 0.21),
          _p('${x.artist}. Tocou ${_times(x.count)}. A primeira foi em ${_day(s.first)}. Cada barra é uma semana.'),
        ];
      case _Kind.top:
        return [
          _p('As que mais tocaram'),
          const SizedBox(height: 24),
          for (final (i, x) in s.songs.take(5).indexed)
            Padding(
              padding: const EdgeInsets.only(bottom: 18),
              child: Row(children: [
                SizedBox(width: 26, child: Text('${i + 1}', style: _show(26))),
                CoverImage(track: x.track, size: 48),
                const SizedBox(width: 12),
                Expanded(child: Text(x.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: _show(26).copyWith(height: 1.15))),
                const SizedBox(width: 10),
                Text(_number(x.count), style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: _kind.ink)),
              ]),
            ),
        ];
      case _Kind.back:
        final b = s.back!;
        return [
          _p('Você tinha esquecido dela'),
          _big(b.song.title, wide * 0.21),
          _p('Ficou ${b.days.round()} dias sem tocar. Voltou em ${_day(b.at)}${b.after > 0 ? ' e já tocou mais ${_times(b.after)}' : ''}.'),
        ];
      case _Kind.end:
        return [
          Expanded(
            child: Center(
              child: _card == null
                  ? const SizedBox.shrink()
                  : Semantics(
                      image: true,
                      label: 'Resumo de ${s.year}: ${_mins(s.total)} minutos de música',
                      child: ClipRRect(borderRadius: BorderRadius.circular(16), child: RawImage(image: _card, filterQuality: FilterQuality.medium)),
                    ),
            ),
          ),
          const SizedBox(height: 16),
          Text(_told ?? 'Seu ano em uma imagem, para guardar ou mandar para alguém.',
              textAlign: TextAlign.center, style: TextStyle(fontSize: 16, height: 1.35, fontWeight: FontWeight.w500, color: _kind.ink)),
          const SizedBox(height: 14),
          Wrap(alignment: WrapAlignment.center, spacing: 10, runSpacing: 10, children: [
            _action('Salvar imagem', _kind.ink, _kind.paper, _save),
            _action('Ver de novo', null, _kind.ink, () => _go(0)),
          ]),
        ];
    }
  }

  /// O número sobe, mas o tamanho da letra é o do número final.
  Widget _count(int n, double part, double wide) {
    var size = wide * 0.27;
    final p = TextPainter(text: TextSpan(text: _number(n), style: _show(size)), textDirection: TextDirection.ltr)..layout();
    if (p.width > wide - 48) size *= (wide - 48) / p.width;
    p.dispose();
    return Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Text(_number((n * part).round()), semanticsLabel: '$n', style: _show(size).copyWith(fontFeatures: const [ui.FontFeature.tabularFigures()])));
  }

  Widget _option(ArtistCount o) {
    final open = _answer == null, right = o.key == s.artists.first.key;
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 200),
      opacity: open || right ? 1 : 0.35,
      child: Material(
        color: !open && right ? const Color(0xFF0F6B3F) : Color.lerp(_kind.paper, _kind.ink, 0.15),
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: open ? () => _guess(o.key) : null,
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 17),
            child: Text(o.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: _show(28, color: !open && right ? Colors.white : null).copyWith(height: 1.1)),
          ),
        ),
      ),
    );
  }

  Widget _action(String text, Color? fill, Color ink, VoidCallback onTap) => Material(
        color: fill ?? Colors.transparent,
        shape: StadiumBorder(side: fill == null ? BorderSide(color: ink, width: 2) : BorderSide.none),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 13),
              child: Text(text, style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700, color: ink))),
        ),
      );

  Widget _race() => LayoutBuilder(builder: (context, box) {
        final f = _still ? 11.0 : (_bars.age / _raceTime * 11.6).clamp(0.0, 11.0), m = f.floor();
        final value = [
          for (final a in s.artistMonths) a.take(m + 1).fold(0.0, (x, y) => x + y) + (m < 11 ? (f - m) * a[m + 1] : 0),
        ];
        final most = max(1.0, value.reduce(max)), order = [for (var i = 0; i < value.length; i++) i]..sort((a, b) => value[b].compareTo(value[a]));
        final step = box.maxHeight / 5;
        for (final (i, _) in value.indexed) {
          final y = order.indexOf(i) * step;
          if (_rows.length <= i) _rows.add(y);
          _rows[i] = _bars.age < 0.06 ? y : _rows[i] + (y - _rows[i]) * 0.16;
        }
        return Stack(clipBehavior: Clip.none, children: [
          Positioned(
            right: 0,
            bottom: -70,
            child: ExcludeSemantics(
                child: Text(_cap(monthNames[f.round()]).substring(0, 3), style: _show(_size.width * 0.26, color: _kind.ink.withValues(alpha: 0.13)))),
          ),
          for (final (i, a) in s.artists.indexed)
            Positioned(
              top: _rows[i],
              left: 0,
              height: step * 0.85,
              child: Row(children: [
                Container(
                  width: max(146, box.maxWidth * 0.76 * value[i] / most),
                  height: double.infinity,
                  alignment: Alignment.centerLeft,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  decoration: BoxDecoration(color: _colors?[i] ?? _dim(toneOf(a.key)), borderRadius: BorderRadius.circular(99)),
                  child: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: _show(21, color: Colors.white).copyWith(height: 1.15)),
                ),
                const SizedBox(width: 10),
                Text('${_mins(value[i])} min',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: _kind.ink, fontFeatures: const [ui.FontFeature.tabularFigures()])),
              ]),
            ),
        ]);
      });

  // ------------------------------------------------ montagem
  @override
  Widget build(BuildContext context) {
    final safe = MediaQuery.paddingOf(context), ink = _kind.ink;
    return AnnotatedRegion(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: _kind.paper,
        body: MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.1, // as letras já são grandes, e a tela não rola
          child: LayoutBuilder(builder: (context, box) {
            _size = box.biggest;
            return Stack(fit: StackFit.expand, children: [
              CustomPaint(painter: _BarsPainter(_bars, _still, _frame)),
              // toque: à esquerda volta, no resto avança
              Row(children: [
                for (final (label, part, to) in [('Tela anterior', 3, -1), ('Próxima tela', 7, 1)])
                  Expanded(
                    flex: part,
                    child: Semantics(
                      button: true,
                      label: label,
                      child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => _go(_at + to)),
                    ),
                  ),
              ]),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 420),
                reverseDuration: const Duration(milliseconds: 100),
                switchInCurve: Curves.easeOutCubic,
                transitionBuilder: (child, a) => FadeTransition(
                    opacity: a, child: AnimatedBuilder(animation: a, child: child, builder: (_, c) => Transform.translate(offset: Offset(0, 18 * (1 - a.value)), child: c))),
                child: Padding(
                  key: ValueKey(_at),
                  padding: EdgeInsets.fromLTRB(24, safe.top + 78, 24, safe.bottom + 24),
                  child: _touchable(Column(
                    crossAxisAlignment: _kind == _Kind.end ? CrossAxisAlignment.center : CrossAxisAlignment.start,
                    mainAxisAlignment: _kind == _Kind.quiz || _kind == _Kind.race || _kind == _Kind.top ? MainAxisAlignment.center : MainAxisAlignment.start,
                    children: _content(),
                  )),
                ),
              ),
              Positioned(
                top: safe.top + 10,
                left: 16,
                right: 16,
                child: AnimatedBuilder(
                  animation: _frame,
                  builder: (_, _) => Row(children: [
                    for (final (i, k) in _kinds.indexed)
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: LinearProgressIndicator(
                            value: i < _at ? 1 : i > _at ? 0 : k.secs == 0 ? 1 : (_bars.age / k.secs).clamp(0, 1),
                            minHeight: 3,
                            borderRadius: BorderRadius.circular(2),
                            color: ink,
                            backgroundColor: ink.withValues(alpha: 0.28),
                          ),
                        ),
                      ),
                  ]),
                ),
              ),
              Positioned(
                top: safe.top + 20,
                left: 20,
                right: 6,
                child: Row(children: [
                  if (_music != null) ...[
                    Icon(Icons.graphic_eq, size: 18, color: ink),
                    const SizedBox(width: 8),
                    Expanded(child: Text(_music.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: ink))),
                  ] else
                    const Spacer(),
                  IconButton(tooltip: _paused ? 'Continuar' : 'Pausar', color: ink, icon: Icon(_paused ? Icons.play_arrow : Icons.pause), onPressed: () => _pause(!_paused)),
                  IconButton(tooltip: 'Fechar', color: ink, icon: const Icon(Icons.close), onPressed: () => Navigator.of(context).pop()),
                ]),
              ),
            ]);
          }),
        ),
      ),
    );
  }

  /// Os textos deixam o toque passar para a tela de trás; os botões, não.
  Widget _touchable(Widget child) => _kind == _Kind.quiz || _kind == _Kind.end ? child : IgnorePointer(child: child);
}

// ---------------------------------------------------------------- imagem para guardar
/// O resumo do ano, em 1080 x 1920 (a mesma do PC).
Future<ui.Image> _drawCard(YearSound s) async {
  final rec = ui.PictureRecorder(), g = Canvas(rec);
  const text = Color(0xFFF5F5F5), soft = Color(0xFFA6A6AD);
  TextPainter make(String t, double size, Color c, bool show, [double? width]) => TextPainter(
      text: TextSpan(text: t, style: TextStyle(fontFamily: show ? _condensed : 'Roboto', fontSize: size, height: 1, fontWeight: show ? FontWeight.w700 : FontWeight.w500, color: c)),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…')
    ..layout(maxWidth: width ?? double.infinity);
  // [y] é a linha de base; [side]: -1 à esquerda de x, 0 no meio, 1 à direita
  void put(String t, double x, double y, double size, Color c, {bool show = true, int side = 1, double? width}) {
    final p = make(t, size, c, show, width);
    p.paint(g, Offset(x - (side < 0 ? p.width : side == 0 ? p.width / 2 : 0), y - p.computeDistanceToActualBaseline(TextBaseline.alphabetic)));
    p.dispose();
  }

  void bar(double x, double y, double w, double h, Color c) =>
      g.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, y, w, h), Radius.circular(w / 2)), Paint()..color = c);

  g.drawRect(const Rect.fromLTWH(0, 0, 1080, 1920), Paint()..color = const Color(0xFF18181B));
  final most = s.months.reduce(max);
  for (final (i, v) in s.months.indexed) {
    final h = max(56.0, 430 * v / most), x = 80 + i * 78.7;
    bar(x, 540 - h, 56, h, _rain[i]);
    put(monthNames[i][0].toUpperCase(), x + 28, 586, 26, soft, show: false, side: 0);
  }
  put('${s.year}', 70, 830, 240, text);
  put(_mins(s.total), 1000, 775, 92, text, side: -1);
  put('minutos de música', 1000, 826, 34, soft, show: false, side: -1);
  final lists = [
    ('Artistas', [for (final a in s.artists) a.name], 80.0, 330.0),
    ('Músicas', [for (final x in s.songs.take(5)) x.title], 490.0, 460.0),
  ];
  var size = 56.0;
  bool fits() => lists.every((l) => l.$2.every((t) {
        final p = make(t, size, text, true), ok = p.width <= l.$4;
        p.dispose();
        return ok;
      }));
  while (size > 40 && !fits()) {
    size--;
  }
  for (final (name, list, x, w) in lists) {
    put(name, x, 960, 34, soft, show: false);
    for (final (i, t) in list.indexed) {
      put('${i + 1}', x, 1050 + i * 88, size, soft);
      put(t, x + 50, 1050 + i * 88, size, text, width: w);
    }
  }
  g.drawRect(const Rect.fromLTWH(80, 1500, 920, 3), Paint()..color = soft.withValues(alpha: 0.35));
  put('Minha hora', 80, 1580, 34, soft, show: false);
  put('Mês mais musical', 490, 1580, 34, soft, show: false);
  put('${s.hour}h', 80, 1662, 76, text);
  put(_cap(monthNames[s.peak]), 490, 1662, 76, text);
  for (final (i, h) in const [10.0, 18.0, 26.0, 18.0, 10.0].indexed) {
    bar(80 + i * 16, 1812 - h, 9, h * 2, _rain[i * 2]);
  }
  put('Gambify', 178, 1833, 60, text);
  final pic = rec.endRecording(), image = await pic.toImage(1080, 1920);
  pic.dispose();
  return image;
}
