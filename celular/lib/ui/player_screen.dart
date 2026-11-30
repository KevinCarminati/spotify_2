import 'package:flutter/material.dart';

import '../app.dart';
import '../core/models.dart';
import 'lyrics.dart';
import 'lyrics_search.dart';
import 'widgets.dart';

void openPlayer(BuildContext context) {
  Navigator.of(context, rootNavigator: true).push(PageRouteBuilder(
    opaque: true,
    transitionDuration: const Duration(milliseconds: 280),
    reverseTransitionDuration: const Duration(milliseconds: 220),
    pageBuilder: (_, _, _) => const PlayerScreen(),
    transitionsBuilder: (_, anim, _, child) => SlideTransition(
      position: Tween(begin: const Offset(0, 1), end: Offset.zero)
          .animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic)),
      child: child,
    ),
  ));
}

/// Posição da música atual (atualizada várias vezes por segundo).
/// Usa a posição do handler (que, com a sessão restaurada e ainda não carregada, é o tempo
/// salvo) a cada aviso do player.
Stream<Duration> positionStream() async* {
  yield player.position;
  yield* player.player
      .createPositionStream(minPeriod: const Duration(milliseconds: 200), maxPeriod: const Duration(milliseconds: 200))
      .map((_) => player.position);
}

Duration trackDuration(Track t) =>
    player.player.duration ?? (t.duration != null ? Duration(milliseconds: (t.duration! * 1000).round()) : Duration.zero);

// --------------------------------------------------------------- mini player
class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Track?>(
      valueListenable: player.current,
      builder: (context, t, _) {
        if (t == null) return const SizedBox.shrink();
        final base = seedColor(t.id);
        return Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
          child: Material(
            color: Color.lerp(base, Colors.black, 0.25),
            borderRadius: BorderRadius.circular(8),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => openPlayer(context),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 4, 6),
                  child: Row(children: [
                    CoverImage(track: t, size: 40),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(t.label, maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
                        Text(t.artistLabel, maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12.5, color: C.sub)),
                      ]),
                    ),
                    StreamBuilder<bool>(
                      stream: player.player.playingStream,
                      builder: (context, snap) => IconButton(
                        icon: Icon((snap.data ?? false) ? Icons.pause : Icons.play_arrow, size: 30),
                        onPressed: player.toggle,
                      ),
                    ),
                  ]),
                ),
                StreamBuilder<Duration>(
                  stream: positionStream(),
                  builder: (context, snap) {
                    final total = trackDuration(t).inMilliseconds;
                    final v = total > 0 ? ((snap.data ?? Duration.zero).inMilliseconds / total).clamp(0.0, 1.0) : 0.0;
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: LinearProgressIndicator(
                        value: v,
                        minHeight: 2,
                        backgroundColor: Colors.white24,
                        valueColor: const AlwaysStoppedAnimation(Colors.white),
                      ),
                    );
                  },
                ),
              ]),
            ),
          ),
        );
      },
    );
  }
}

// ------------------------------------------------------------ tela cheia
class PlayerScreen extends StatelessWidget {
  const PlayerScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Track?>(
      valueListenable: player.current,
      builder: (context, t, _) {
        if (t == null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (context.mounted) Navigator.of(context).maybePop();
          });
          return const Scaffold();
        }
        final base = seedColor(t.id);
        return Scaffold(
          body: Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color.lerp(base, Colors.white, 0.08)!, Color.lerp(base, C.bg, 0.65)!, C.bg],
                stops: const [0, 0.55, 1],
              ),
            ),
            child: SafeArea(
              child: ListView(padding: const EdgeInsets.symmetric(horizontal: 22), children: [
                _TopBar(),
                const SizedBox(height: 18),
                LayoutBuilder(builder: (context, c) {
                  final s = c.maxWidth;
                  return Center(
                    child: Container(
                      decoration: const BoxDecoration(
                          boxShadow: [BoxShadow(color: Colors.black54, blurRadius: 30, offset: Offset(0, 12))]),
                      child: CoverImage(track: t, size: s, radius: 8),
                    ),
                  );
                }),
                const SizedBox(height: 28),
                Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(t.label, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 4),
                      Row(children: [
                        if (repo.cache.has(t)) const DownloadedBadge(),
                        Expanded(
                          child: Text(t.artistLabel, maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 15.5, color: C.sub)),
                        ),
                      ]),
                    ]),
                  ),
                ]),
                const SizedBox(height: 14),
                _Progress(track: t),
                const _Controls(),
                const SizedBox(height: 18),
                // a letra pode ter acabado de ser guardada: usa a versão atual da música
                ListenableBuilder(
                  listenable: repo,
                  builder: (context, _) {
                    final cur = repo.tracks[t.id] ?? t;
                    return cur.lyrics ? LyricsCard(track: cur) : _NoLyricsCard(track: cur);
                  },
                ),
                const SizedBox(height: 24),
              ]),
            ),
          ),
        );
      },
    );
  }
}

class _TopBar extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final src = player.source;
    return Row(children: [
      IconButton(
        icon: const Icon(Icons.keyboard_arrow_down, size: 32),
        onPressed: () => Navigator.of(context).maybePop(),
      ),
      Expanded(
        child: Column(children: [
          const Text('TOCANDO DE', style: TextStyle(fontSize: 10.5, letterSpacing: 1, color: C.sub)),
          const SizedBox(height: 2),
          Text(src ?? 'Spotify 2', maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
        ]),
      ),
      const SizedBox(width: 48),
    ]);
  }
}

class _Progress extends StatefulWidget {
  final Track track;
  const _Progress({required this.track});
  @override
  State<_Progress> createState() => _ProgressState();
}

class _ProgressState extends State<_Progress> {
  double? _drag; // posição sendo arrastada (ms)
  late final Stream<Duration> _pos = positionStream(); // criado uma vez (não a cada arrasto)

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<Duration>(
      stream: _pos,
      builder: (context, snap) {
        final total = trackDuration(widget.track);
        final max = total.inMilliseconds.toDouble();
        final pos = (_drag ?? (snap.data ?? Duration.zero).inMilliseconds.toDouble()).clamp(0.0, max > 0 ? max : 0.0);
        return Column(children: [
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              padding: EdgeInsets.zero,
            ),
            child: SizedBox(
              height: 28,
              child: Slider(
                value: max > 0 ? pos : 0,
                max: max > 0 ? max : 1,
                onChanged: max > 0 ? (v) => setState(() => _drag = v) : null,
                onChangeEnd: (v) {
                  player.seek(Duration(milliseconds: v.round()));
                  setState(() => _drag = null);
                },
              ),
            ),
          ),
          Row(children: [
            Text(fmtTime(Duration(milliseconds: pos.round())), style: const TextStyle(fontSize: 12, color: C.sub)),
            const Spacer(),
            Text(fmtTime(total), style: const TextStyle(fontSize: 12, color: C.sub)),
          ]),
        ]);
      },
    );
  }
}

class _Controls extends StatelessWidget {
  const _Controls();

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: player.changes,
      builder: (context, _, _) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          IconButton(
            tooltip: 'Aleatório',
            iconSize: 26,
            icon: Icon(Icons.shuffle, color: player.shuffle ? C.accent : C.fg),
            onPressed: player.toggleShuffle,
          ),
          IconButton(
            tooltip: 'Anterior',
            iconSize: 42,
            icon: const Icon(Icons.skip_previous_rounded),
            onPressed: player.skipToPrevious,
          ),
          StreamBuilder<bool>(
            stream: player.player.playingStream,
            builder: (context, snap) => PlayCircle(
              playing: snap.data ?? false,
              onTap: player.toggle,
              size: 68,
              color: Colors.white,
            ),
          ),
          IconButton(
            tooltip: 'Próxima',
            iconSize: 42,
            icon: const Icon(Icons.skip_next_rounded),
            onPressed: player.skipToNext,
          ),
          IconButton(
            tooltip: const ['Repetir: desligado', 'Repetir a fila', 'Repetir esta música'][player.repeat],
            iconSize: 26,
            icon: Icon(player.repeat == 2 ? Icons.repeat_one : Icons.repeat,
                color: player.repeat == 0 ? C.fg : C.accent),
            onPressed: player.cycleRepeat,
          ),
        ]),
      ),
    );
  }
}

/// Música sem letra: buscar no LRCLIB pelo celular.
class _NoLyricsCard extends StatelessWidget {
  final Track track;
  const _NoLyricsCard({required this.track});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
        decoration: BoxDecoration(color: C.surface, borderRadius: BorderRadius.circular(10)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Letra', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          const Text('Esta música ainda não tem letra.', style: TextStyle(color: C.sub, height: 1.35)),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: C.fg,
              side: const BorderSide(color: C.dim),
              shape: const StadiumBorder(),
            ),
            icon: const Icon(Icons.search, size: 20),
            label: const Text('Buscar letra'),
            onPressed: () => openLyricsSearch(context, track),
          ),
        ]),
      );
}

/// Cartão "Letra" embaixo do player (toque para abrir em tela cheia).
class LyricsCard extends StatefulWidget {
  final Track track;
  const LyricsCard({super.key, required this.track});
  @override
  State<LyricsCard> createState() => _LyricsCardState();
}

class _LyricsCardState extends State<LyricsCard> {
  Lyrics? _lyr;
  bool _loading = true;
  String? _for;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(LyricsCard old) {
    super.didUpdateWidget(old);
    if (old.track.id != widget.track.id) _load();
  }

  Future<void> _load() async {
    final id = widget.track.id;
    _for = id;
    // a guardada no celular aparece na hora; a do PC atualiza por trás
    final now = repo.cache.lyricsNow(widget.track);
    setState(() {
      _lyr = now;
      _loading = now == null;
    });
    final l = await repo.cache.lyrics(repo.online ? repo.api : null, widget.track);
    if (!mounted || _for != id) return;
    setState(() {
      _lyr = l ?? _lyr;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final color = Color.lerp(seedColor(widget.track.id), Colors.white, 0.1)!;
    return Material(
      color: color,
      borderRadius: BorderRadius.circular(10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _lyr == null
            ? null
            : () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => LyricsScreen(track: widget.track, lyrics: _lyr!, color: color))),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Text('Letra', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              const Spacer(),
              if (_lyr != null) const Icon(Icons.open_in_full, size: 18),
            ]),
            const SizedBox(height: 10),
            if (_loading)
              const Text('Carregando…', style: TextStyle(color: Colors.white70))
            else if (_lyr == null)
              const Text('Não foi possível carregar a letra.', style: TextStyle(color: Colors.white70))
            else
              SizedBox(height: 210, child: LyricsView(lyrics: _lyr!, compact: true)),
          ]),
        ),
      ),
    );
  }
}
