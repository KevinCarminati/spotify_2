import 'dart:io';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../app.dart';
import '../core/models.dart';
import '../core/text.dart';
import '../core/tint.dart';
import 'edit_lists.dart';
import 'nav.dart';

/// Logo do app: disco violeta com equalizador (o mesmo desenho do PC).
class Logo extends StatelessWidget {
  final double size;
  const Logo({super.key, this.size = 64});

  @override
  Widget build(BuildContext context) => CustomPaint(size: Size.square(size), painter: _LogoPainter());
}

class _LogoPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final r = size.width / 2;
    canvas.drawCircle(Offset(r, r), r, Paint()..color = C.accent);
    final bar = Paint()..color = C.ink;
    const heights = [0.34, 0.62, 0.86, 0.5, 0.7];
    final w = size.width * 0.085;
    final gap = size.width * 0.055;
    final total = heights.length * w + (heights.length - 1) * gap;
    var x = r - total / 2;
    for (final h in heights) {
      final bh = size.height * 0.5 * h;
      canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH(x, r - bh / 2, w, bh), Radius.circular(w / 2)), bar);
      x += w + gap;
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

// ---------------------------------------------------------------- capas
// Tons e desenho das músicas sem capa: os mesmos do PC (`Art.tsx`), a partir do ID.
const _tones = [
  Color(0xFFC47820), Color(0xFFB24A30), Color(0xFF963A4A), Color(0xFF7A486E), Color(0xFF545480),
  Color(0xFF346874), Color(0xFF3A7054), Color(0xFF767430), Color(0xFFA0603C),
];

int _hash(String id) {
  var h = 2166136261;
  for (final c in id.codeUnits) {
    h = ((h ^ c) * 16777619) & 0xFFFFFFFF;
  }
  return h;
}

Color toneOf(String id) => _tones[_hash(id) % _tones.length];

class _ArtPainter extends CustomPainter {
  final int hash;
  const _ArtPainter(this.hash);

  @override
  void paint(Canvas canvas, Size size) {
    final u = size.width / 40;
    final bar = Paint()..color = Colors.white.withValues(alpha: 0.82);
    for (var i = 0; i < 5; i++) {
      final len = 7 + ((hash >> (i * 5)) & 31) * 0.5;
      canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH((9 + i * 4.8) * u, (20 - len / 2) * u, 2.8 * u, len * u), Radius.circular(1.4 * u)),
          bar);
    }
  }

  @override
  bool shouldRepaint(_ArtPainter old) => old.hash != hash;
}

/// Capa da música (guardada no celular depois da primeira vez).
class CoverImage extends StatefulWidget {
  final Track? track;
  final double size;
  final double radius;
  const CoverImage({super.key, required this.track, this.size = 48, this.radius = 6});

  @override
  State<CoverImage> createState() => _CoverImageState();
}

class _CoverImageState extends State<CoverImage> {
  static final Map<String, File?> _mem = {}; // capas já procuradas nesta execução
  File? _file;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(CoverImage old) {
    super.didUpdateWidget(old);
    if (old.track?.id != widget.track?.id) _load();
  }

  void _load() {
    final t = widget.track;
    _file = null;
    if (t == null || !t.cover) return;
    if (_mem.containsKey(t.id)) {
      _file = _mem[t.id];
      if (_file != null || !repo.online) return;
    }
    repo.cache.cover(repo.online ? repo.api : null, t).then((f) {
      if (f != null) _mem[t.id] = f;
      if (mounted && widget.track?.id == t.id) setState(() => _file = f);
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.size;
    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.radius),
      child: _file == null
          ? _fallback(s)
          : Image.file(_file!, width: s, height: s, fit: BoxFit.cover, gaplessPlayback: true,
              cacheWidth: (s * MediaQuery.devicePixelRatioOf(context)).round(),
              errorBuilder: (_, _, _) => _fallback(s)),
    );
  }

  Widget _fallback(double s) {
    final id = widget.track?.id;
    return Container(
      width: s,
      height: s,
      color: id == null ? C.card : toneOf(id),
      child: CustomPaint(painter: _ArtPainter(_hash(id ?? ''))),
    );
  }
}

/// Capa de uma lista: a da primeira música que tiver uma, ou um ícone.
class ListCover extends StatelessWidget {
  final List<String> trackIds;
  final double size;
  final bool favorites;
  final bool library;
  final bool round; // artista
  const ListCover(
      {super.key, required this.trackIds, this.size = 50, this.favorites = false, this.library = false, this.round = false});

  @override
  Widget build(BuildContext context) {
    final radius = round ? size / 2 : (size > 70 ? 10.0 : 6.0);
    if (favorites || library) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(color: favorites ? C.red : C.accent, borderRadius: BorderRadius.circular(radius)),
        child: Icon(favorites ? Icons.favorite : Icons.library_music,
            color: favorites ? Colors.white : C.ink, size: size * 0.46),
      );
    }
    final list = repo.resolve(trackIds.take(60));
    return CoverImage(
        track: list.where((t) => t.cover).firstOrNull ?? list.firstOrNull, size: size, radius: radius);
  }
}

/// Pinta com a cor da capa (ou o tom da música, se não tiver capa). [builder] recebe a cor viva.
class Tint extends StatefulWidget {
  final Track track;
  final Widget Function(BuildContext context, Color color) builder;
  const Tint({super.key, required this.track, required this.builder});

  @override
  State<Tint> createState() => _TintState();
}

class _TintState extends State<Tint> {
  static final Map<String, Color> _mem = {};
  late Color _color;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(Tint old) {
    super.didUpdateWidget(old);
    if (old.track.id != widget.track.id) _load();
  }

  void _load() {
    final t = widget.track;
    _color = _mem[t.id] ?? toneOf(t.id);
    if (_mem.containsKey(t.id) || !t.cover) return;
    repo.cache.cover(repo.online ? repo.api : null, t).then((f) async {
      final c = f == null ? null : await coverTint(f);
      if (c == null) return;
      _mem[t.id] = c;
      if (mounted && widget.track.id == t.id) setState(() => _color = c);
    });
  }

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<Color?>(
        tween: ColorTween(end: _color),
        duration: const Duration(milliseconds: 500),
        builder: (context, c, _) => widget.builder(context, c ?? _color),
      );
}

/// A cor da capa em tom escuro, para o fundo do player e da letra.
Color darkTint(Color c, [double amount = 0.42]) => Color.lerp(const Color(0xFF0E0E0E), c, amount)!;

// ---------------------------------------------------------------- textos
/// Destaca em violeta o trecho procurado.
class Hit extends StatelessWidget {
  final String text;
  final List<String> words; // já sem acento e em minúsculas
  final TextStyle? style;
  const Hit(this.text, {super.key, this.words = const [], this.style});

  @override
  Widget build(BuildContext context) {
    final flat = fold(text);
    for (final w in words) {
      final i = flat.length == text.length ? flat.indexOf(w) : -1;
      if (i < 0) continue;
      return Text.rich(
        TextSpan(children: [
          TextSpan(text: text.substring(0, i)),
          TextSpan(text: text.substring(i, i + w.length), style: const TextStyle(color: C.accent)),
          TextSpan(text: text.substring(i + w.length)),
        ]),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    }
    return Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);
  }
}

/// Nomes dos artistas; tocar em um abre a página dele.
class ArtistLinks extends StatefulWidget {
  final Track track;
  final TextStyle style;
  const ArtistLinks({super.key, required this.track, required this.style});

  @override
  State<ArtistLinks> createState() => _ArtistLinksState();
}

class _ArtistLinksState extends State<ArtistLinks> {
  final List<TapGestureRecognizer> _taps = [];

  void _clear() {
    for (final t in _taps) {
      t.dispose();
    }
    _taps.clear();
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _clear();
    if (widget.track.artist.isEmpty) return Text(widget.track.artistLabel, style: widget.style);
    return Text.rich(
      TextSpan(children: [
        for (final (name, after) in splitArtists(widget.track.artist)) ...[
          TextSpan(
            text: name,
            style: const TextStyle(decoration: TextDecoration.underline, decorationColor: Colors.white38),
            recognizer: (_taps..add(TapGestureRecognizer()..onTap = () => openArtist(name))).last,
          ),
          TextSpan(text: after),
        ],
      ]),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: widget.style,
    );
  }
}

/// Marca de "guardada no celular".
class DownloadedBadge extends StatelessWidget {
  final double size;
  const DownloadedBadge({super.key, this.size = 14});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(right: 5),
        child: Icon(Icons.download_done, size: size, color: C.accent, semanticLabel: 'No celular'),
      );
}

/// Equalizador da música que está tocando.
class PlayingBars extends StatelessWidget {
  const PlayingBars({super.key});
  @override
  Widget build(BuildContext context) => const Icon(Icons.graphic_eq, color: C.accent, size: 18);
}

/// Linha de uma música numa lista. Segurar começa a escolher várias.
class TrackTile extends StatelessWidget {
  final Track track;
  final VoidCallback onTap;
  final String? inList; // playlist aberta (o menu mostra "Tirar desta playlist")
  final List<String> words;
  final Widget? trailing; // no lugar do ⋮
  final bool selectable;
  const TrackTile(
      {super.key, required this.track, required this.onTap, this.inList, this.words = const [], this.trailing, this.selectable = true});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([player.current, selection]),
      builder: (context, _) {
        final playing = player.current.value?.id == track.id;
        final ok = repo.playable(track);
        final sel = selectable ? selection.value : null;
        final picked = sel?.ids.contains(track.id) ?? false;
        return Material(
          color: picked ? C.accent.withValues(alpha: 0.16) : Colors.transparent,
          child: InkWell(
            onTap: sel != null
                ? () => select(track.id)
                : ok
                    ? onTap
                    : () => toast(context, track.path != null || track.own
                        ? 'O arquivo desta música não está mais no celular (saiu da pasta de músicas?).'
                        : track.missing
                            ? 'O arquivo desta música não foi encontrado no PC.'
                            : 'Sem conexão com o PC e esta música não está baixada.'),
            onLongPress: selectable && trailing == null ? () => select(track.id, inList: inList) : null,
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 7, trailing == null && sel == null ? 4 : 12, 7),
              child: Row(children: [
                if (sel != null) ...[
                  Icon(picked ? Icons.check_circle : Icons.circle_outlined, color: picked ? C.accent : C.sub, size: 22),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Opacity(
                    opacity: ok ? 1 : 0.4,
                    child: Row(children: [
                      CoverImage(track: track, size: 46),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Hit(track.label,
                              words: words,
                              style: TextStyle(fontSize: 15, color: playing ? C.accent : C.fg, fontWeight: FontWeight.w500)),
                          const SizedBox(height: 2),
                          Row(children: [
                            if (repo.cache.has(track)) const DownloadedBadge(),
                            Expanded(child: Hit(track.artistLabel, words: words, style: const TextStyle(color: C.sub, fontSize: 13))),
                          ]),
                        ]),
                      ),
                      if (playing) const Padding(padding: EdgeInsets.only(left: 8), child: PlayingBars()),
                      if (track.duration != null)
                        Padding(
                          padding: const EdgeInsets.only(left: 10),
                          child: Text(fmtTime(Duration(seconds: track.duration!.floor())),
                              style: const TextStyle(color: C.sub, fontSize: 12.5)),
                        ),
                    ]),
                  ),
                ),
                if (trailing != null)
                  trailing!
                else if (sel == null)
                  IconButton(
                    tooltip: 'Mais opções',
                    icon: const Icon(Icons.more_vert, color: C.sub, size: 20),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => showTrackMenu(context, track, inList: inList),
                  ),
              ]),
            ),
          ),
        );
      },
    );
  }
}

/// Título de uma parte da tela.
class SectionTitle extends StatelessWidget {
  final String text;
  const SectionTitle(this.text, {super.key});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
        child: Text(text, style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w600)),
      );
}

/// Linha de uma lista (playlist ou artista).
class ListRow extends StatelessWidget {
  final Widget cover;
  final String title;
  final String? subtitle;
  final List<String> words;
  final VoidCallback onTap;
  const ListRow({super.key, required this.cover, required this.title, this.subtitle, this.words = const [], required this.onTap});

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(children: [
            cover,
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Hit(title, words: words, style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w500)),
                if (subtitle != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.sub, fontSize: 13)),
                  ),
              ]),
            ),
          ]),
        ),
      );
}

/// Botão em forma de pílula; [on] = ligado (violeta).
class Pill extends StatelessWidget {
  final String text;
  final Widget? leading;
  final bool on;
  final VoidCallback? onTap;
  const Pill(this.text, {super.key, this.leading, this.on = false, this.onTap});

  @override
  Widget build(BuildContext context) => Material(
        color: on ? C.accent : Colors.white.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.fromLTRB(leading == null ? 15 : 5, 0, 15, 0),
            child: SizedBox(
              height: 38,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (leading != null) ...[leading!, const SizedBox(width: 8)],
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: max(80, MediaQuery.sizeOf(context).width - 120)),
                  child: Text(text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13.5, fontWeight: on ? FontWeight.w600 : FontWeight.w400, color: on ? C.ink : C.fg)),
                ),
              ]),
            ),
          ),
        ),
      );
}

/// Janela que sobe de baixo, com as linhas de [children].
Future<T?> sheet<T>(BuildContext context, List<Widget> Function(BuildContext) children) => showModalBottomSheet<T>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      backgroundColor: C.card,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (c) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.85),
          child: ListView(shrinkWrap: true, padding: const EdgeInsets.symmetric(vertical: 10), children: children(c)),
        ),
      ),
    );

class SheetTitle extends StatelessWidget {
  final String text;
  const SheetTitle(this.text, {super.key});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
        child: Text(text, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
      );
}

/// Escolher uma entre várias opções. Devolve a escolhida.
Future<T?> choose<T>(BuildContext context, String title, List<(T, String)> options, T current) => sheet<T>(
    context,
    (c) => [
          SheetTitle(title),
          for (final (v, name) in options)
            ListTile(
              leading: Icon(v == current ? Icons.check_circle : Icons.circle_outlined, color: v == current ? C.accent : C.sub),
              title: Text(name),
              onTap: () => Navigator.pop(c, v),
            ),
        ]);

/// Faixa fechada pelo X: fica escondida até o app ser aberto de novo (só na memória).
final ValueNotifier<bool> offlineBannerClosed = ValueNotifier(false);

/// Faixa avisando que o app está sem conexão com o PC.
class OfflineBanner extends StatelessWidget {
  const OfflineBanner({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([repo, offlineBannerClosed]),
      builder: (context, _) {
        if (repo.online || !repo.connected || offlineBannerClosed.value) {
          return const SizedBox.shrink();
        }
        return Material(
          color: const Color(0xFF241C3D),
          child: InkWell(
            onTap: repo.loading ? null : () => repo.refresh(playing: player.current.value?.id),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Row(children: [
                const Icon(Icons.cloud_off, size: 18, color: C.accent),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text('Sem conexão com o PC: só as músicas baixadas tocam.',
                      style: TextStyle(fontSize: 13, color: Color(0xFFDDD0FF))),
                ),
                if (repo.loading)
                  const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                else
                  const Text('Tentar', style: TextStyle(fontWeight: FontWeight.w600, color: C.accent)),
                const SizedBox(width: 4),
                IconButton(
                  icon: const Icon(Icons.close, size: 18, color: Color(0xFFDDD0FF)),
                  tooltip: 'Fechar o aviso',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                  onPressed: () => offlineBannerClosed.value = true,
                ),
              ]),
            ),
          ),
        );
      },
    );
  }
}

/// Botão redondo de tocar.
class PlayCircle extends StatelessWidget {
  final bool playing;
  final VoidCallback onTap;
  final double size;
  const PlayCircle({super.key, required this.playing, required this.onTap, this.size = 52});

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: playing ? 'Pausar' : 'Tocar',
        child: Material(
          color: C.accent,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: size,
              height: size,
              child: Icon(playing ? Icons.pause : Icons.play_arrow, color: C.ink, size: size * 0.55),
            ),
          ),
        ),
      );
}
