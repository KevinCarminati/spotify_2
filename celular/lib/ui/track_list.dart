import 'package:flutter/material.dart';

import '../app.dart';
import '../core/cache.dart';
import '../core/models.dart';
import 'edit_lists.dart';
import 'widgets.dart';

/// Uma lista de músicas (playlist, curtidas ou a biblioteca inteira).
class TrackListScreen extends StatefulWidget {
  final String id; // ID da playlist, "favoritas" ou "biblioteca"
  final String title;
  final bool favorites;
  final bool library;
  const TrackListScreen({super.key, required this.id, required this.title, this.favorites = false, this.library = false});

  @override
  State<TrackListScreen> createState() => _TrackListScreenState();
}

class _TrackListScreenState extends State<TrackListScreen> {
  String _filter = '';
  bool _filtering = false;

  List<String> get _ids {
    if (widget.library) return repo.library;
    for (final p in repo.playlists) {
      if (p.id == widget.id) return p.tracks;
    }
    return const [];
  }

  void _play(List<Track> list, int i) {
    player.playList(list, i, source: widget.title);
  }

  void _playAll(List<Track> list, {bool shuffled = false}) {
    final ok = [for (final t in list) if (repo.playable(t)) t];
    if (ok.isEmpty) {
      toast(context, 'Nenhuma música desta lista pode tocar agora.');
      return;
    }
    if (shuffled != player.shuffle) player.toggleShuffle();
    final start = shuffled ? DateTime.now().microsecond % ok.length : 0;
    player.playList(ok, start, source: widget.title);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([repo, repo.cache]),
      builder: (context, _) {
        final ids = _ids;
        final all = repo.resolve(ids);
        final q = _filter.trim().toLowerCase();
        final shown = q.isEmpty
            ? all
            : [for (final t in all) if ('${t.title} ${t.artist}'.toLowerCase().contains(q)) t];
        final total = all.fold<double>(0, (s, t) => s + (t.duration ?? 0));
        final cached = all.where(repo.cache.has).length;
        final cover = ListCover(
            id: widget.id, trackIds: ids, size: 200, favorites: widget.favorites, library: widget.library, radius: 6);
        final pinned = repo.cache.mode == CacheMode.all ||
            (repo.cache.mode == CacheMode.playlists && repo.cache.chosen.contains(widget.id));
        final isCurrentList = player.source == widget.title;

        return Scaffold(
          body: CustomScrollView(slivers: [
            SliverAppBar(
              pinned: true,
              expandedHeight: 0,
              backgroundColor: C.bg,
              title: _filtering
                  ? TextField(
                      autofocus: true,
                      style: const TextStyle(fontSize: 16),
                      decoration: const InputDecoration(hintText: 'Buscar nesta lista', border: InputBorder.none),
                      onChanged: (v) => setState(() => _filter = v),
                    )
                  : null,
              actions: [
                IconButton(
                  icon: Icon(_filtering ? Icons.close : Icons.search),
                  onPressed: () => setState(() {
                    _filtering = !_filtering;
                    if (!_filtering) _filter = '';
                  }),
                ),
                if (!widget.library && !widget.favorites && repo.playlist(widget.id) != null)
                  PopupMenuButton<String>(
                    onSelected: (v) async {
                      final p = repo.playlist(widget.id);
                      if (p == null) return;
                      if (v == 'renomear') await renamePlaylist(context, p);
                      if (v != 'apagar' || !context.mounted) return;
                      final gone = await deletePlaylist(context, p);
                      if (gone && context.mounted) Navigator.of(context).pop();
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'renomear', child: Text('Renomear')),
                      PopupMenuItem(value: 'apagar', child: Text('Apagar playlist')),
                    ],
                  ),
              ],
            ),
            SliverToBoxAdapter(
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      (widget.favorites ? const Color(0xFF0D5C2B) : seedColor(widget.id)).withValues(alpha: 0.8),
                      C.bg,
                    ],
                  ),
                ),
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Center(
                    child: Container(
                      decoration: const BoxDecoration(boxShadow: [BoxShadow(color: Colors.black54, blurRadius: 24, offset: Offset(0, 8))]),
                      child: cover,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(repo.playlist(widget.id)?.label ?? widget.title, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 6),
                  Text(
                    '${plural(all.length, 'música', 'músicas')}'
                    '${total > 0 ? ' · ${fmtTotal(total)}' : ''}'
                    '${cached > 0 ? ' · $cached no celular' : ''}',
                    style: const TextStyle(color: C.sub, fontSize: 13),
                  ),
                  const SizedBox(height: 6),
                  Row(children: [
                    if (pinned)
                      const Tooltip(
                          message: 'Baixada automaticamente (Configurações › Músicas no celular)',
                          child: Padding(padding: EdgeInsets.only(right: 4), child: DownloadedBadge(size: 22))),
                    const Spacer(),
                    IconButton(
                      iconSize: 28,
                      tooltip: 'Aleatório',
                      color: C.sub,
                      icon: const Icon(Icons.shuffle),
                      onPressed: () => _playAll(all, shuffled: true),
                    ),
                    const SizedBox(width: 6),
                    StreamBuilder<bool>(
                      stream: player.player.playingStream,
                      builder: (context, snap) {
                        final playingHere = isCurrentList && (snap.data ?? false);
                        return PlayCircle(
                          playing: playingHere,
                          onTap: () {
                            if (isCurrentList && player.currentTrack != null) {
                              player.toggle();
                            } else {
                              _playAll(all);
                            }
                          },
                        );
                      },
                    ),
                  ]),
                ]),
              ),
            ),
            if (all.isEmpty)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: Text('Lista vazia.', style: TextStyle(color: C.sub))),
              ),
            SliverList.builder(
              itemCount: shown.length,
              itemBuilder: (context, i) => TrackTile(
                track: shown[i],
                inList: widget.library ? null : widget.id,
                onTap: () => _play(shown, i),
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 24)),
          ]),
        );
      },
    );
  }
}
