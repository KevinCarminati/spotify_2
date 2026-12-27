import 'package:flutter/material.dart';

import '../app.dart';
import 'player_screen.dart';
import 'track_list.dart';
import 'widgets.dart';

/// Fila: o que está tocando e o que vem depois. Arrastar muda a ordem; o X tira.
class QueueScreen extends StatelessWidget {
  const QueueScreen({super.key});

  @override
  Widget build(BuildContext context) => OverScreen(
        tinted: false,
        title: (_, _) => const Text('Fila', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
        body: (context, now) => ValueListenableBuilder<int>(
          valueListenable: player.changes,
          builder: (context, _, _) {
            final next = player.upcoming;
            // a mesma música pode estar duas vezes na fila
            final seen = <String, int>{};
            final keys = [for (final (_, t) in next) '${t.id}#${seen[t.id] = (seen[t.id] ?? 0) + 1}'];
            return CustomScrollView(slivers: [
              SliverList.list(children: [
                const SectionTitle('Tocando'),
                TrackTile(track: now, onTap: player.toggle, selectable: false, trailing: const SizedBox.shrink()),
                SectionTitle(next.isEmpty ? 'Nada na fila' : 'A seguir · ${plural(next.length, 'música', 'músicas')}'),
              ]),
              SliverReorderableList(
                itemCount: next.length,
                onReorderItem: (from, to) => player.moveInQueue(next[from].$1, next[to].$1),
                proxyDecorator: (child, _, _) => Material(color: C.card, elevation: 8, child: child),
                itemBuilder: (context, i) {
                  final (p, t) = next[i];
                  return TrackTile(
                    key: ValueKey(keys[i]),
                    track: repo.tracks[t.id] ?? t,
                    selectable: false,
                    onTap: () => player.skipToQueueItem(player.order[p]),
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      IconButton(
                        tooltip: 'Tirar da fila',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.close, size: 20, color: C.sub),
                        onPressed: () {
                          final undo = player.removeFromQueue(p);
                          toast(context, 'Fora da fila.', undo: () async => undo());
                        },
                      ),
                      DragHandle(index: i),
                    ]),
                  );
                },
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 24)),
            ]);
          },
        ),
      );
}
