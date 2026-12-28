import 'dart:async';

import 'package:flutter/material.dart';

import '../app.dart';
import '../core/models.dart';
import '../core/player.dart';
import 'edit_lists.dart';
import 'lyrics.dart';
import 'nav.dart';
import 'queue.dart';
import 'widgets.dart';

/// Abre uma tela que sobe por cima de tudo (player, letra e fila).
void openOver(BuildContext context, Widget screen) {
  Navigator.of(context, rootNavigator: true).push(
    PageRouteBuilder(
      transitionDuration: const Duration(milliseconds: 280),
      reverseTransitionDuration: const Duration(milliseconds: 220),
      pageBuilder: (_, _, _) => screen,
      transitionsBuilder: (_, anim, _, child) => SlideTransition(
        position: Tween(begin: const Offset(0, 1), end: Offset.zero).animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic)),
        child: child,
      ),
    ),
  );
}

void openPlayer(BuildContext context) => openOver(context, const PlayerScreen());

/// Posição da música atual (atualizada várias vezes por segundo).
/// Usa a posição do handler (que, com a sessão restaurada e ainda não carregada, é o tempo
/// salvo) a cada aviso do player. Com o app fora da tela, para: o relógio gastaria bateria à toa.
Stream<Duration> positionStream() {
  late final StreamController<Duration> out;
  StreamSubscription<Duration>? clock;
  AppLifecycleListener? life;
  void start() {
    out.add(player.position); // ao voltar para a tela, já no lugar certo
    clock ??= player.player
        .createPositionStream(minPeriod: const Duration(milliseconds: 200), maxPeriod: const Duration(milliseconds: 200))
        .listen((_) => out.add(player.position));
  }

  void stop() {
    clock?.cancel();
    clock = null;
  }

  out = StreamController(
    onListen: () {
      life = AppLifecycleListener(onShow: start, onHide: stop);
      start();
    },
    onCancel: () {
      life?.dispose();
      stop();
    },
  );
  return out.stream;
}

Duration trackDuration(Track t) =>
    player.player.duration ?? (t.duration != null ? Duration(milliseconds: (t.duration! * 1000).round()) : Duration.zero);

/// A música atual com os dados mais novos (nome, letra), ou null.
class CurrentTrack extends StatelessWidget {
  final Widget Function(BuildContext context, Track? track) builder;
  const CurrentTrack({super.key, required this.builder});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([player.current, repo]),
    builder: (context, _) {
      final t = player.current.value;
      return builder(context, t == null ? null : repo.tracks[t.id] ?? t);
    },
  );
}

class PlayButton extends StatelessWidget {
  final double? circle; // tamanho do botão redondo; null = só o ícone
  const PlayButton({super.key, this.circle});
  @override
  Widget build(BuildContext context) => StreamBuilder<bool>(
    stream: player.player.playingStream,
    builder: (context, snap) {
      final on = snap.data ?? false;
      if (circle != null) return PlayCircle(playing: on, onTap: player.toggle, size: circle!);
      return IconButton(
        tooltip: on ? 'Pausar' : 'Tocar',
        icon: Icon(on ? Icons.pause : Icons.play_arrow, size: 30),
        onPressed: player.toggle,
      );
    },
  );
}

class HeartButton extends StatelessWidget {
  final Track track;
  final double size;
  const HeartButton({super.key, required this.track, this.size = 24});
  @override
  Widget build(BuildContext context) {
    if (repo.favorites == null) return const SizedBox.shrink();
    final on = repo.isFavorite(track.id);
    return IconButton(
      tooltip: on ? 'Tirar das favoritas' : 'Favoritar',
      icon: Icon(on ? Icons.favorite : Icons.favorite_border, size: size, color: on ? C.accent : null),
      onPressed: () => repo.toggleFavorite(track.id),
    );
  }
}

// --------------------------------------------------------------- mini player
class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key});

  @override
  Widget build(BuildContext context) {
    return CurrentTrack(
      builder: (context, t) {
        if (t == null) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
          child: Tint(
            track: t,
            builder: (context, color) => Material(
              color: darkTint(color, 0.55),
              borderRadius: BorderRadius.circular(10),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => openPlayer(context),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 7, 2, 5),
                      child: Row(
                        children: [
                          CoverImage(track: t, size: 40),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  t.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                                ),
                                Text(
                                  t.artistLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 12.5, color: Colors.white70),
                                ),
                              ],
                            ),
                          ),
                          HeartButton(track: t, size: 22),
                          const PlayButton(),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: ProgressLine(track: t),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Linha fina com o andamento da música.
class ProgressLine extends StatelessWidget {
  final Track track;
  const ProgressLine({super.key, required this.track});
  @override
  Widget build(BuildContext context) => StreamBuilder<Duration>(
    stream: positionStream(),
    builder: (context, snap) {
      final total = trackDuration(track).inMilliseconds;
      return LinearProgressIndicator(
        value: total > 0 ? ((snap.data ?? Duration.zero).inMilliseconds / total).clamp(0.0, 1.0) : 0.0,
        minHeight: 2,
        backgroundColor: Colors.white24,
        valueColor: const AlwaysStoppedAnimation(Colors.white),
      );
    },
  );
}

// ------------------------------------------------------------ tela cheia
/// Fundo na cor da capa, com o botão de fechar. Fecha sozinha se não há música.
class OverScreen extends StatelessWidget {
  final Widget Function(BuildContext context, Track track) body;
  final Widget Function(BuildContext context, Track track) title;
  final Widget Function(BuildContext context, Track track)? action;
  final bool tinted;
  const OverScreen({super.key, required this.body, required this.title, this.action, this.tinted = true});

  @override
  Widget build(BuildContext context) => CurrentTrack(
    builder: (context, t) {
      if (t == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted) Navigator.of(context).maybePop();
        });
        return const Scaffold();
      }
      return Tint(
        track: t,
        builder: (context, color) => Scaffold(
          backgroundColor: tinted ? darkTint(color) : C.bg,
          body: SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Row(
                    children: [
                      IconButton(
                        tooltip: 'Fechar',
                        icon: const Icon(Icons.keyboard_arrow_down, size: 32),
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                      Expanded(child: Center(child: title(context, t))),
                      action?.call(context, t) ?? const SizedBox(width: 48),
                    ],
                  ),
                ),
                Expanded(child: body(context, t)),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class PlayerScreen extends StatelessWidget {
  const PlayerScreen({super.key});

  @override
  Widget build(BuildContext context) => OverScreen(
    title: (context, _) => Column(
      children: [
        const Text('Tocando de', style: TextStyle(fontSize: 12, color: Colors.white70)),
        Text(
          player.source ?? 'Sua biblioteca',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
        ),
      ],
    ),
    action: (context, t) =>
        IconButton(tooltip: 'Mais opções', icon: const Icon(Icons.more_vert), onPressed: () => showTrackMenu(context, t, inPlayer: true)),
    body: (context, t) => LayoutBuilder(
      builder: (context, box) {
        // em telas baixas a capa encolhe para os botões caberem; deitada, fica ao lado
        final wide = box.maxWidth > box.maxHeight * 1.2;
        final cover = wide ? box.maxHeight - 24 : (box.maxHeight - 330).clamp(120.0, box.maxWidth - 48);
        final art = SwipeCover(track: t, size: cover);
        if (wide) {
          return Row(
            children: [
              SizedBox(
                width: cover + 40,
                child: ClipRect(child: art),
              ),
              Expanded(child: SingleChildScrollView(child: _controls(context, t))),
            ],
          );
        }
        return SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: box.maxHeight),
            child: Column(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [art, _controls(context, t)]),
          ),
        );
      },
    ),
  );

  Widget _controls(BuildContext context, Track t) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 24),
    child: Column(
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    t.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 3),
                  ArtistLinks(
                    track: t,
                    style: const TextStyle(fontSize: 15.5, color: Colors.white70),
                  ),
                ],
              ),
            ),
            HeartButton(track: t, size: 27),
          ],
        ),
        const SizedBox(height: 14),
        _Progress(track: t),
        const _Controls(),
        const SizedBox(height: 12),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          alignment: WrapAlignment.center,
          children: [
            Pill('Letra', onTap: () => openOver(context, const LyricsScreen())),
            Pill('Fila', onTap: () => openOver(context, const QueueScreen())),
            const _SleepPill(),
          ],
        ),
      ],
    ),
  );
}

/// Capa grande: deslizar para o lado troca de música.
class SwipeCover extends StatefulWidget {
  final Track track;
  final double size;
  const SwipeCover({super.key, required this.track, required this.size});
  @override
  State<SwipeCover> createState() => _SwipeCoverState();
}

class _SwipeCoverState extends State<SwipeCover> {
  double _dx = 0;
  bool _held = false;

  void _end(DragEndDetails d) {
    final v = d.primaryVelocity ?? 0;
    final go = _dx.abs() > widget.size * 0.25 || (v.abs() > 500 && v.sign == _dx.sign);
    if (go) _dx < 0 ? player.skipToNext() : player.previousTrack();
    setState(() {
      _held = false;
      _dx = 0;
    });
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onHorizontalDragUpdate: (d) => setState(() {
      _held = true;
      _dx += d.delta.dx;
    }),
    onHorizontalDragEnd: _end,
    onHorizontalDragCancel: () => setState(() {
      _held = false;
      _dx = 0;
    }),
    child: AnimatedContainer(
      duration: _held ? Duration.zero : const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      width: double.infinity,
      alignment: Alignment.center,
      transform: Matrix4.translationValues(_dx, 0, 0),
      child: CoverImage(track: widget.track, size: widget.size, radius: 12),
    ),
  );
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
        return Column(
          children: [
            SliderTheme(
              data: SliderTheme.of(context).copyWith(padding: EdgeInsets.zero),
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
            Row(
              children: [
                Text(
                  fmtTime(Duration(milliseconds: pos.round())),
                  style: const TextStyle(fontSize: 12, color: Colors.white70),
                ),
                const Spacer(),
                Text(fmtTime(total), style: const TextStyle(fontSize: 12, color: Colors.white70)),
              ],
            ),
          ],
        );
      },
    );
  }
}

class _Controls extends StatelessWidget {
  const _Controls();

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) => _row(box.maxWidth < 300 ? 32 : 40));

  Widget _row(double skip) {
    return ValueListenableBuilder<int>(
      valueListenable: player.changes,
      builder: (context, _, _) => Row(
        key: ValueKey(skip), // ao girar a tela, os botões não encolhem aos poucos
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          IconButton(
            tooltip: player.shuffle ? 'Aleatório: ligado' : 'Aleatório: desligado',
            iconSize: 25,
            icon: Icon(Icons.shuffle, color: player.shuffle ? C.accent : C.fg),
            onPressed: player.toggleShuffle,
          ),
          IconButton(tooltip: 'Anterior', iconSize: skip, icon: const Icon(Icons.skip_previous_rounded), onPressed: player.skipToPrevious),
          const PlayButton(circle: 66),
          IconButton(tooltip: 'Próxima', iconSize: skip, icon: const Icon(Icons.skip_next_rounded), onPressed: player.skipToNext),
          IconButton(
            tooltip: const ['Repetir: desligado', 'Repetir a fila', 'Repetir esta música'][player.repeat],
            iconSize: 25,
            icon: Icon(player.repeat == 2 ? Icons.repeat_one : Icons.repeat, color: player.repeat == 0 ? C.fg : C.accent),
            onPressed: player.cycleRepeat,
          ),
        ],
      ),
    );
  }
}

/// Timer para dormir: para a música depois de um tempo.
class _SleepPill extends StatelessWidget {
  const _SleepPill();

  static String _name(DateTime? when) {
    if (when == null) return 'Timer';
    if (when == PlayerHandler.sleepAtEnd) return 'Até o fim desta';
    return 'Até ${when.hour}:${when.minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<DateTime?>(
    valueListenable: player.sleep,
    builder: (context, when, _) => Pill(
      _name(when),
      on: when != null,
      onTap: () async {
        final v = await sheet<int>(
          context,
          (c) => [
            const SheetTitle('Parar de tocar'),
            for (final m in const [15, 30, 60])
              ListTile(leading: const Icon(Icons.timer_outlined), title: Text('Em $m minutos'), onTap: () => Navigator.pop(c, m)),
            ListTile(leading: const Icon(Icons.last_page), title: const Text('No fim desta música'), onTap: () => Navigator.pop(c, -1)),
            if (when != null)
              ListTile(
                leading: const Icon(Icons.timer_off_outlined),
                title: const Text('Desligar o timer'),
                onTap: () => Navigator.pop(c, 0),
              ),
          ],
        );
        if (v == null) return;
        player.setSleep(
          v == 0
              ? null
              : v < 0
              ? PlayerHandler.sleepAtEnd
              : DateTime.now().add(Duration(minutes: v)),
        );
      },
    ),
  );
}

/// Barra que aparece no lugar do mini player enquanto se escolhem músicas.
class SelectionBar extends StatelessWidget {
  final Selection sel;
  const SelectionBar({super.key, required this.sel});

  @override
  Widget build(BuildContext context) {
    final ids = sel.ids.toList();
    void done() => selection.value = null;
    IconButton button(IconData icon, String name, VoidCallback onTap, {Color? color}) => IconButton(
      tooltip: name,
      icon: Icon(icon, color: color),
      visualDensity: VisualDensity.compact,
      onPressed: onTap,
    );
    final liked = ids.every(repo.isFavorite);
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
      child: Material(
        color: C.card,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 6, 4, 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  plural(ids.length, 'escolhida', 'escolhidas'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              button(Icons.queue_play_next, 'Tocar a seguir', () {
                playNext(context, repo.resolve(ids));
                done();
              }),
              if (repo.favorites != null)
                button(liked ? Icons.favorite : Icons.favorite_border, liked ? 'Tirar das favoritas' : 'Favoritar', () {
                  final fav = repo.favorites!;
                  liked ? repo.removeFromPlaylist(fav.id, ids) : repo.addToPlaylist(fav.id, ids);
                  done();
                }, color: liked ? C.accent : null),
              button(Icons.playlist_add, 'Adicionar à playlist', () async {
                await addToPlaylistSheet(context, ids);
                done();
              }),
              if (sel.inList != null && !(repo.playlist(sel.inList!)?.isFavorites ?? true))
                button(Icons.playlist_remove, 'Tirar desta playlist', () {
                  removeFrom(context, repo.playlist(sel.inList!)!, ids);
                  done();
                }),
              button(Icons.delete_outline, 'Apagar', () async {
                if (await eraseTracks(context, repo.resolve(ids))) done();
              }, color: C.danger),
              button(Icons.close, 'Cancelar', done),
            ],
          ),
        ),
      ),
    );
  }
}
