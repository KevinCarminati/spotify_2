import 'dart:io';

import 'package:flutter/material.dart';

import '../app.dart';
import '../core/models.dart';
import 'edit_lists.dart';

/// Logo do app: disco verde com equalizador (o mesmo desenho do PC).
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
    final bar = Paint()..color = Colors.black;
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

/// Cor de fundo estável para uma música/playlist sem capa (derivada do ID).
Color seedColor(String id) {
  const colors = [
    Color(0xFF1F4D34), Color(0xFF3D2B56), Color(0xFF5A2E2E), Color(0xFF2B4A5E),
    Color(0xFF5E4A1F), Color(0xFF2E5A55), Color(0xFF4A2B4F), Color(0xFF3A3F52),
  ];
  var h = 0;
  for (final c in id.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return colors[h % colors.length];
}

/// Capa da música (guardada no celular depois da primeira vez).
class CoverImage extends StatefulWidget {
  final Track? track;
  final double size;
  final double radius;
  final IconData fallbackIcon;
  const CoverImage({super.key, required this.track, this.size = 48, this.radius = 4, this.fallbackIcon = Icons.music_note});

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
    Widget child;
    if (_file != null) {
      child = Image.file(_file!, width: s, height: s, fit: BoxFit.cover, gaplessPlayback: true,
          cacheWidth: (s * MediaQuery.devicePixelRatioOf(context)).round(),
          errorBuilder: (_, _, _) => _fallback(s));
    } else {
      child = _fallback(s);
    }
    return ClipRRect(borderRadius: BorderRadius.circular(widget.radius), child: child);
  }

  Widget _fallback(double s) {
    final c = widget.track != null ? seedColor(widget.track!.id) : C.card;
    return Container(
      width: s,
      height: s,
      decoration: BoxDecoration(
        gradient: LinearGradient(
            colors: [Color.lerp(c, Colors.white, 0.12)!, c], begin: Alignment.topLeft, end: Alignment.bottomRight),
      ),
      child: Icon(widget.fallbackIcon, color: Colors.white54, size: s * 0.42),
    );
  }
}

/// Capa de uma lista: a capa da primeira música que tiver uma, ou um ícone.
class ListCover extends StatelessWidget {
  final String id;
  final List<String> trackIds;
  final double size;
  final bool favorites;
  final bool library;
  final double radius;
  const ListCover({super.key, required this.id, required this.trackIds, this.size = 56, this.favorites = false, this.library = false, this.radius = 4});

  @override
  Widget build(BuildContext context) {
    if (favorites || library) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: favorites ? const [Color(0xFF1ED760), Color(0xFF0D5C2B)] : const [Color(0xFF2B4A5E), Color(0xFF14232D)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          child: Icon(favorites ? Icons.favorite : Icons.library_music, color: Colors.white, size: size * 0.42),
        ),
      );
    }
    Track? first;
    for (final tid in trackIds.take(20)) {
      final t = repo.tracks[tid];
      if (t != null && t.cover) {
        first = t;
        break;
      }
    }
    if (first == null) {
      final c = seedColor(id);
      return ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Container(
          width: size,
          height: size,
          color: c,
          child: Icon(Icons.queue_music, color: Colors.white60, size: size * 0.42),
        ),
      );
    }
    return CoverImage(track: first, size: size, radius: radius);
  }
}

/// Ícone verde de "baixada no celular".
class DownloadedBadge extends StatelessWidget {
  final double size;
  const DownloadedBadge({super.key, this.size = 14});

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        margin: const EdgeInsets.only(right: 6),
        decoration: const BoxDecoration(color: C.accent, shape: BoxShape.circle),
        child: Icon(Icons.arrow_downward, size: size * 0.72, color: Colors.black),
      );
}

/// Linha de uma música numa lista.
class TrackTile extends StatelessWidget {
  final Track track;
  final VoidCallback onTap;
  final bool showCover;
  final int? number;
  final String? inList; // playlist aberta (o menu mostra "Remover")
  const TrackTile(
      {super.key, required this.track, required this.onTap, this.showCover = true, this.number, this.inList});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Track?>(
      valueListenable: player.current,
      builder: (context, cur, _) {
        final playing = cur?.id == track.id;
        final ok = repo.playable(track);
        final cached = repo.cache.has(track);
        return InkWell(
          onTap: ok ? onTap : () => toast(context, track.path != null || track.own
              ? 'O arquivo desta música não está mais no celular (saiu da pasta de músicas?).'
              : track.missing
                  ? 'O arquivo desta música não foi encontrado no PC.'
                  : 'Sem conexão com o PC e esta música não está baixada.'),
          onLongPress: () => showTrackMenu(context, track, inList: inList),
          child: Opacity(
            opacity: ok ? 1 : 0.4,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 7, 4, 7),
              child: Row(children: [
                if (showCover) CoverImage(track: track, size: 48),
                if (!showCover && number != null)
                  SizedBox(
                    width: 28,
                    child: Text('$number', style: TextStyle(color: playing ? C.accent : C.sub, fontSize: 14)),
                  ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(track.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 15.5, color: playing ? C.accent : C.fg, fontWeight: FontWeight.w500)),
                    const SizedBox(height: 3),
                    Row(children: [
                      if (cached) const DownloadedBadge(),
                      Expanded(
                        child: Text(track.artistLabel,
                            maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.sub, fontSize: 13)),
                      ),
                    ]),
                  ]),
                ),
                if (playing) const Padding(padding: EdgeInsets.only(left: 8), child: Icon(Icons.graphic_eq, color: C.accent, size: 18)),
                if (track.duration != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 10),
                    child: Text(fmtTime(Duration(seconds: track.duration!.round())),
                        style: const TextStyle(color: C.sub, fontSize: 12.5)),
                  ),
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
          color: const Color(0xFF3A2A12),
          child: InkWell(
            onTap: repo.loading ? null : () => repo.refresh(playing: player.current.value?.id),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Row(children: [
                const Icon(Icons.cloud_off, size: 18, color: Color(0xFFF5C542)),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text('Sem conexão com o PC: só as músicas baixadas tocam.',
                      style: TextStyle(fontSize: 13, color: Color(0xFFF5E3B0))),
                ),
                if (repo.loading)
                  const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                else
                  const Text('Tentar', style: TextStyle(fontWeight: FontWeight.bold, color: Color(0xFFF5C542))),
                const SizedBox(width: 4),
                IconButton(
                  icon: const Icon(Icons.close, size: 18, color: Color(0xFFF5E3B0)),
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

/// Botão verde redondo de tocar.
class PlayCircle extends StatelessWidget {
  final bool playing;
  final VoidCallback onTap;
  final double size;
  final Color color;
  const PlayCircle({super.key, required this.playing, required this.onTap, this.size = 56, this.color = C.accent});

  @override
  Widget build(BuildContext context) => Material(
        color: color,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: size,
            height: size,
            child: Icon(playing ? Icons.pause : Icons.play_arrow, color: Colors.black, size: size * 0.55),
          ),
        ),
      );
}
