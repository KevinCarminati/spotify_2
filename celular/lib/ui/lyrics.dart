import 'package:flutter/material.dart';

import '../app.dart';
import '../core/models.dart';
import 'player_screen.dart';

/// Mostrar a tradução junto da letra (lembrado entre execuções).
final ValueNotifier<bool> showTranslation = ValueNotifier(repo.prefs.getBool('letra.traducao') ?? true);

void _setShowTranslation(bool v) {
  showTranslation.value = v;
  repo.prefs.setBool('letra.traducao', v);
}

/// Tradução escolhida: português se houver, senão a primeira.
LyricTranslation? pickTranslation(Lyrics l) {
  if (l.translations.isEmpty) return null;
  return l.translations['pt'] ?? l.translations.values.first;
}

/// Letra acompanhando a música: a linha atual em destaque e centralizada.
class LyricsView extends StatefulWidget {
  final Lyrics lyrics;
  final bool compact; // dentro do cartão do player (sem tocar nas linhas)
  const LyricsView({super.key, required this.lyrics, this.compact = false});

  @override
  State<LyricsView> createState() => _LyricsViewState();
}

class _LyricsViewState extends State<LyricsView> {
  final _scroll = ScrollController();
  late List<GlobalKey> _keys;
  int _cur = -2;

  @override
  void initState() {
    super.initState();
    _keys = List.generate(widget.lyrics.lines.length, (_) => GlobalKey());
  }

  @override
  void didUpdateWidget(LyricsView old) {
    super.didUpdateWidget(old);
    if (old.lyrics != widget.lyrics) {
      _keys = List.generate(widget.lyrics.lines.length, (_) => GlobalKey());
      _cur = -2;
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _follow(int i) {
    if (i == _cur) return;
    _cur = i;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final target = i < 0 ? null : _keys[i].currentContext?.findRenderObject();
      if (target == null) {
        _scroll.animateTo(0, duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
        return;
      }
      // só esta área rola (não a tela do player em volta)
      _scroll.position.ensureVisible(target,
          alignment: widget.compact ? 0.3 : 0.4,
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOutCubic);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = widget.lyrics;
    final big = widget.compact ? 19.0 : 24.0;
    return ValueListenableBuilder<bool>(
      valueListenable: showTranslation,
      builder: (context, withTr, _) {
        final tr = withTr ? pickTranslation(l) : null;
        return StreamBuilder<Duration>(
          stream: positionStream(),
          builder: (context, snap) {
            final pos = (snap.data ?? Duration.zero).inMilliseconds / 1000;
            final cur = l.lineAt(pos);
            if (l.synced) _follow(cur);
            return SingleChildScrollView(
              controller: _scroll,
              physics: widget.compact ? const NeverScrollableScrollPhysics() : null,
              padding: EdgeInsets.symmetric(vertical: widget.compact ? 0 : 24),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                for (var i = 0; i < l.lines.length; i++)
                  _line(i, l, tr, cur, big),
                SizedBox(height: widget.compact ? 120 : 240),
              ]),
            );
          },
        );
      },
    );
  }

  Widget _line(int i, Lyrics l, LyricTranslation? tr, int cur, double big) {
    final ln = l.lines[i];
    final text = ln.text.isEmpty ? (l.synced ? '♪' : '') : ln.text;
    final color = !l.synced
        ? Colors.white
        : i == cur
            ? Colors.white
            : i < cur
                ? Colors.white.withValues(alpha: 0.75)
                : Colors.black.withValues(alpha: 0.55);
    final trText = tr != null && i < tr.lines.length ? tr.lines[i] : null;
    final child = Padding(
      key: _keys[i],
      padding: EdgeInsets.symmetric(vertical: widget.compact ? 4 : 7),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(text, style: TextStyle(fontSize: big, fontWeight: FontWeight.bold, color: color, height: 1.25)),
        if (trText != null && trText.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(trText,
                style: TextStyle(fontSize: big * 0.66, fontWeight: FontWeight.w500, color: color.withValues(alpha: color.a * 0.85))),
          ),
      ]),
    );
    if (widget.compact || !l.synced) return SizedBox(width: double.infinity, child: child);
    return InkWell(
      onTap: () => player.seek(Duration(milliseconds: ((ln.t - l.offset) * 1000).round().clamp(0, 1 << 31))),
      child: SizedBox(width: double.infinity, child: child),
    );
  }
}

/// Letra em tela cheia.
class LyricsScreen extends StatelessWidget {
  final Track track;
  final Lyrics lyrics;
  final Color color;
  const LyricsScreen({super.key, required this.track, required this.lyrics, required this.color});

  @override
  Widget build(BuildContext context) {
    final tr = pickTranslation(lyrics);
    return Scaffold(
      backgroundColor: color,
      appBar: AppBar(
        backgroundColor: color,
        leading: IconButton(icon: const Icon(Icons.keyboard_arrow_down, size: 30), onPressed: () => Navigator.pop(context)),
        title: Column(children: [
          Text(track.label, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
          Text(track.artistLabel, style: const TextStyle(fontSize: 12.5, color: Colors.white70)),
        ]),
        centerTitle: true,
        actions: [
          if (tr != null)
            ValueListenableBuilder<bool>(
              valueListenable: showTranslation,
              builder: (context, on, _) => IconButton(
                tooltip: on ? 'Esconder a tradução' : 'Mostrar a tradução (${tr.name})',
                icon: Icon(Icons.translate, color: on ? Colors.white : Colors.white54),
                onPressed: () => _setShowTranslation(!on),
              ),
            )
          else
            const SizedBox(width: 48),
        ],
      ),
      body: ValueListenableBuilder<Track?>(
        valueListenable: player.current,
        builder: (context, cur, _) {
          if (cur?.id != track.id) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (context.mounted) Navigator.of(context).maybePop();
            });
          }
          return Column(children: [
            if (!lyrics.synced)
              const Padding(
                padding: EdgeInsets.fromLTRB(24, 0, 24, 4),
                child: Text('Letra sem tempos: não acompanha a música.',
                    style: TextStyle(color: Colors.white70, fontSize: 12.5)),
              ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: LyricsView(lyrics: lyrics),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Row(children: [
                Expanded(child: _MiniProgress(track: track)),
                StreamBuilder<bool>(
                  stream: player.player.playingStream,
                  builder: (context, snap) => IconButton(
                    iconSize: 40,
                    icon: Icon((snap.data ?? false) ? Icons.pause_circle_filled : Icons.play_circle_fill),
                    onPressed: player.toggle,
                  ),
                ),
              ]),
            ),
          ]);
        },
      ),
    );
  }
}

class _MiniProgress extends StatelessWidget {
  final Track track;
  const _MiniProgress({required this.track});

  @override
  Widget build(BuildContext context) => StreamBuilder<Duration>(
        stream: positionStream(),
        builder: (context, snap) {
          final total = trackDuration(track);
          final p = snap.data ?? Duration.zero;
          final v = total.inMilliseconds > 0 ? (p.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0) : 0.0;
          return Column(mainAxisSize: MainAxisSize.min, children: [
            LinearProgressIndicator(
              value: v,
              minHeight: 3,
              backgroundColor: Colors.white24,
              valueColor: const AlwaysStoppedAnimation(Colors.white),
              borderRadius: BorderRadius.circular(2),
            ),
            const SizedBox(height: 4),
            Row(children: [
              Text(fmtTime(p), style: const TextStyle(fontSize: 11.5, color: Colors.white70)),
              const Spacer(),
              Text(fmtTime(total), style: const TextStyle(fontSize: 11.5, color: Colors.white70)),
            ]),
          ]);
        },
      );
}
