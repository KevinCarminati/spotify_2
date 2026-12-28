import 'package:flutter/material.dart';

import '../app.dart';
import '../core/autos.dart';
import '../core/models.dart';
import '../core/month.dart';
import '../core/text.dart';
import 'albums.dart';
import 'edit_lists.dart';
import 'nav.dart';
import 'widgets.dart';

enum _Sort { list, title, artist, duration, reversed }

const _sortNames = {
  _Sort.list: 'Ordem da lista',
  _Sort.title: 'Título',
  _Sort.artist: 'Artista',
  _Sort.duration: 'Duração',
  _Sort.reversed: 'Invertida',
};

/// Uma lista de músicas: playlist, favoritas, lista automática, a biblioteca inteira ou a página de um artista ou de um álbum.
class TrackListScreen extends StatefulWidget {
  final String id; // ID da playlist, "biblioteca" ou "artista:nome"
  final String title;
  final bool favorites;
  final bool library;
  final String? artist;
  final AutoKind? auto;
  final String? album; // ID do álbum
  final bool loose; // músicas sem álbum
  const TrackListScreen(
      {super.key, this.album, this.loose = false, required this.id, required this.title, this.favorites = false, this.library = false, this.artist, this.auto});

  @override
  State<TrackListScreen> createState() => _TrackListScreenState();
}

class _TrackListScreenState extends State<TrackListScreen> {
  String _filter = '';
  bool _filtering = false;
  _Sort _sort = _Sort.list; // só muda o que aparece na tela
  List<String>? _moving; // mudando a ordem da playlist

  Album? get _album => widget.album == null ? null : repo.album(widget.album!);

  List<String> get _ids => widget.library
      ? repo.library
      : widget.album != null
      ? [...?_album?.ids]
      : widget.loose
      ? [for (final t in repo.loose) t.id]
      : widget.auto != null
      ? repo.autos.ids[widget.auto]!
      : widget.artist != null
          ? repo.songsOf(widget.artist!)
          : repo.playlist(widget.id)?.tracks ?? const [];

  List<Track> _sorted(List<Track> all) {
    final out = [...all];
    List<Track> by(String Function(Folded) f) {
      final keys = [for (final t in all) (f(Folded.of(t)), t)]..sort((a, b) => a.$1.compareTo(b.$1));
      return [for (final (_, t) in keys) t];
    }

    switch (_sort) {
      case _Sort.list:
        break;
      case _Sort.title:
        return by((t) => t.title);
      case _Sort.artist:
        return by((t) => '${t.artist} ${t.title}');
      case _Sort.duration:
        out.sort((a, b) => (a.duration ?? 0).compareTo(b.duration ?? 0));
      case _Sort.reversed:
        return out.reversed.toList();
    }
    return out;
  }

  Future<void> _menu(Playlist p) async {
    final v = await sheet<String>(
        context,
        (c) => [
              SheetTitle(p.label),
              ListTile(leading: const Icon(Icons.swap_vert), title: const Text('Mudar a ordem'), onTap: () => Navigator.pop(c, 'ordem')),
              if (repo.orderDiffers(p.id))
                ListTile(
                    leading: const Icon(Icons.computer),
                    title: const Text('Usar a ordem do PC'),
                    onTap: () => Navigator.pop(c, 'pc')),
              if (!p.isFavorites) ...[
                ListTile(leading: const Icon(Icons.edit_outlined), title: const Text('Renomear'), onTap: () => Navigator.pop(c, 'renomear')),
                ListTile(
                    leading: const Icon(Icons.delete_outline, color: C.danger),
                    title: const Text('Excluir playlist', style: TextStyle(color: C.danger)),
                    onTap: () => Navigator.pop(c, 'excluir')),
              ],
            ]);
    if (!mounted) return;
    switch (v) {
      case 'ordem':
        setState(() {
          _moving = [...repo.playlist(p.id)?.tracks ?? p.tracks];
          _sort = _Sort.list;
          _filtering = false;
          _filter = '';
        });
      case 'pc':
        await repo.usePcOrder(p.id);
        if (mounted) toast(context, 'A playlist voltou a seguir a ordem do PC.');
      case 'renomear':
        await renamePlaylist(context, p);
      case 'excluir':
        final messenger = ScaffoldMessenger.of(context);
        Navigator.of(context).pop();
        final undo = await repo.deletePlaylist(p.id);
        toastOn(messenger, 'Playlist “${p.label}” excluída.', undo: undo);
    }
  }

  /// Vira uma playlist comum, que não muda mais sozinha.
  Future<void> _save(List<Track> all) async {
    final now = DateTime.now();
    await newPlaylist(context,
        ids: [for (final t in all) t.id], initial: '${widget.title} (${monthNames[now.month - 1].substring(0, 3)}. de ${now.year})');
  }

  Future<void> _doneMoving() async {
    final ids = _moving!;
    final now = repo.playlist(widget.id)?.tracks ?? const [];
    setState(() => _moving = null);
    if (ids.length == now.length && [for (var i = 0; i < ids.length; i++) ids[i] == now[i]].every((x) => x)) return;
    await repo.setOrder(widget.id, ids);
    if (mounted) toast(context, 'Ordem guardada só neste celular.');
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _moving == null,
      onPopInvokedWithResult: (did, _) {
        if (!did) _doneMoving();
      },
      child: ListenableBuilder(
        listenable: Listenable.merge([repo, repo.cache]),
        builder: (context, _) {
          final ids = _ids;
          final all = repo.resolve(ids);
          final words = fold(_filter).split(' ').where((w) => w.isNotEmpty).toList();
          final sorted = _sorted(all);
          bool has(Folded t) => words.every('${t.title} ${t.artist}'.contains);
          final shown = words.isEmpty ? sorted : [for (final t in sorted) if (has(Folded.of(t))) t];
          final playlist = widget.library || widget.artist != null || widget.auto != null || widget.album != null || widget.loose ? null : repo.playlist(widget.id);
          final numbers = {for (final (id, n) in _album?.songs ?? const <(String, int?)>[]) id: n};
          final numbered = numbers.values.any((n) => n != null);
          return Scaffold(
            body: CustomScrollView(slivers: [
              SliverAppBar(
                pinned: true,
                backgroundColor: C.bg,
                title: _filtering
                    ? TextField(
                        autofocus: true,
                        style: const TextStyle(fontSize: 16),
                        decoration: const InputDecoration(hintText: 'Buscar nesta lista', border: InputBorder.none),
                        onChanged: (v) => setState(() => _filter = v),
                      )
                    : null,
                actions: _moving != null
                    ? [TextButton(onPressed: _doneMoving, child: const Text('Pronto')), const SizedBox(width: 8)]
                    : [
                        IconButton(
                          tooltip: _filtering ? 'Fechar a busca' : 'Buscar nesta lista',
                          icon: Icon(_filtering ? Icons.close : Icons.search),
                          onPressed: () => setState(() {
                            _filtering = !_filtering;
                            _filter = '';
                          }),
                        ),
                        if (playlist != null)
                          IconButton(
                              tooltip: 'Opções da playlist', icon: const Icon(Icons.more_vert), onPressed: () => _menu(playlist)),
                      ],
              ),
              SliverToBoxAdapter(child: _head(all, playlist, shown)),
              if (_moving != null)
                _reorder()
              else ...[
                SliverList.builder(
                  itemCount: shown.length,
                  itemBuilder: (context, i) => TrackTile(
                    track: shown[i],
                    words: words,
                    inList: playlist?.id,
                    number: widget.album == null ? null : numbered ? '${numbers[shown[i].id] ?? '–'}' : '${ids.indexOf(shown[i].id) + 1}',
                    note: repo.autos.notes[widget.auto]?[shown[i].id],
                    // escolhida pela busca, a fila segue com a lista inteira
                    onTap: () => player.playList(sorted, sorted.indexOf(shown[i]), source: playlist?.label ?? widget.title),
                  ),
                ),
                if (shown.isEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Text(
                          words.isNotEmpty
                              ? 'Nada encontrado para “$_filter”.'
                              : widget.auto != null
                                  ? repo.autos.empty(widget.auto!)
                              : widget.favorites
                                  ? 'Toque no coração de uma música para ela aparecer aqui.'
                                  : widget.loose
                                  ? 'Todas as músicas têm álbum.'
                                  : 'Nenhuma música aqui.',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: C.sub)),
                    ),
                  ),
              ],
              const SliverToBoxAdapter(child: SizedBox(height: 24)),
            ]),
          );
        },
      ),
    );
  }

  Widget _head(List<Track> all, Playlist? playlist, List<Track> shown) {
    final total = all.fold<double>(0, (s, t) => s + (t.duration ?? 0));
    final album = _album;
    final title = playlist?.label ?? album?.name ?? widget.title;
    final here = player.source == title;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(children: [
          if (album != null)
            AlbumCover(album, size: 112)
          else
          ListCover(
              trackIds: [for (final t in all) t.id],
              size: widget.artist != null ? 104 : 88,
              favorites: widget.favorites,
              library: widget.library,
              auto: widget.auto,
              round: widget.artist != null),
          const SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(widget.album != null ? 'Álbum' : widget.loose ? 'Biblioteca' : widget.artist != null ? 'Artista' : widget.library ? 'Biblioteca' : widget.auto != null ? 'Lista automática' : 'Playlist',
                  style: const TextStyle(color: C.sub, fontSize: 13)),
              Text(title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 25, height: 1.15, fontWeight: FontWeight.w700)),
              const SizedBox(height: 5),
              if (album != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 3),
                  child: ArtistLinks(
                      track: Track(id: album.id, title: album.name, artist: album.artist, ext: ''),
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                ),
              Text('${album?.year != null ? '${album!.year} · ' : ''}${plural(all.length, 'música', 'músicas')}${total > 0 ? ' · ${fmtTotal(total)}' : ''}',
                  style: const TextStyle(color: C.sub, fontSize: 13)),
            ]),
          ),
        ]),
      ),
      if (widget.auto != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
          child: Text(widget.auto!.rule, style: const TextStyle(color: C.sub, height: 1.4)),
        ),
      if (widget.artist != null) _Partners(tracks: all, me: widget.artist!),
      if (widget.artist != null) _albumsOf(widget.artist!, all),
      if (_moving != null)
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 18, 16, 10),
          child: Text('Arraste pela alça para mudar a ordem. Vale só neste celular.', style: TextStyle(color: C.sub, fontSize: 13)),
        )
      else
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
          child: Row(children: [
            ListenableBuilder(
              listenable: player.changes,
              builder: (context, _) => StreamBuilder<bool>(
                stream: player.player.playingStream,
                builder: (context, snap) => PlayCircle(
                  playing: here && (snap.data ?? false),
                  onTap: () => player.source == title && player.currentTrack != null
                      ? player.toggle()
                      : playAll(context, shown, source: title),
                ),
              ),
            ),
            IconButton(
              tooltip: 'Tocar em ordem aleatória',
              color: C.sub,
              iconSize: 25,
              icon: const Icon(Icons.shuffle),
              onPressed: () => playAll(context, shown, source: title, shuffled: true),
            ),
            const Spacer(),
            if (widget.auto != null)
              if (all.isNotEmpty)
                Pill('Salvar como playlist', onTap: () => _save(all))
              else
                const SizedBox.shrink()
            else
            Pill(_sort == _Sort.list ? 'Ordenar' : _sortNames[_sort]!, on: _sort != _Sort.list, onTap: () async {
              final v = await choose(context, 'Ordenar por', [for (final e in _sortNames.entries) (e.key, e.value)], _sort);
              if (v != null && mounted) setState(() => _sort = v);
            }),
          ]),
        ),
    ]);
  }

  /// Os álbuns do artista primeiro; depois, os de outros em que ele participa.
  Widget _albumsOf(String artist, List<Track> songs) {
    final me = fold(artist), here = {for (final t in songs) t.id};
    bool own(Album a) => artistsOf(a.artist).any((x) => fold(x) == me);
    final list = [for (final a in repo.albums) if (own(a) || a.ids.any(here.contains)) a];
    return SomeAlbums([...list.where(own), ...list.where((a) => !own(a))],
        note: (a) => own(a) ? plural(a.songs.length, 'música', 'músicas') : 'Participa · ${a.artist}');
  }

  Widget _reorder() {
    final ids = _moving!;
    return SliverReorderableList(
      itemCount: ids.length,
      onReorderItem: (from, to) => setState(() => ids.insert(to, ids.removeAt(from))),
      proxyDecorator: (child, _, _) => Material(color: C.card, elevation: 8, child: child),
      itemBuilder: (context, i) {
        final t = repo.tracks[ids[i]];
        return KeyedSubtree(
          key: ValueKey(ids[i]),
          child: t == null
              ? const SizedBox.shrink()
              : TrackTile(track: t, onTap: () {}, selectable: false, trailing: DragHandle(index: i)),
        );
      },
    );
  }
}

/// Alça para arrastar uma linha.
class DragHandle extends StatelessWidget {
  final int index;
  const DragHandle({super.key, required this.index});
  @override
  Widget build(BuildContext context) => ReorderableDragStartListener(
        index: index,
        child: const Padding(
          padding: EdgeInsets.fromLTRB(14, 10, 6, 10),
          child: Icon(Icons.drag_handle, color: C.sub, semanticLabel: 'Arrastar'),
        ),
      );
}

/// Com quem o artista divide músicas, as parcerias mais frequentes primeiro.
class _Partners extends StatefulWidget {
  final List<Track> tracks;
  final String me;
  const _Partners({required this.tracks, required this.me});
  @override
  State<_Partners> createState() => _PartnersState();
}

class _PartnersState extends State<_Partners> {
  static const _few = 6;
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final me = fold(widget.me);
    final names = <String, String>{};
    final songs = <String, List<String>>{};
    for (final t in widget.tracks) {
      for (final a in artistsOf(t.artist)) {
        final k = fold(a);
        if (k == me) continue;
        names.putIfAbsent(k, () => a);
        songs.putIfAbsent(k, () => []).add(t.id);
      }
    }
    if (names.isEmpty) return const SizedBox.shrink();
    final keys = names.keys.toList();
    final at = {for (final (i, k) in keys.indexed) k: i};
    keys.sort((a, b) {
      final c = songs[b]!.length.compareTo(songs[a]!.length);
      return c != 0 ? c : at[a]!.compareTo(at[b]!);
    });
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SectionTitle('Canta com'),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
        child: Wrap(spacing: 8, runSpacing: 8, children: [
          for (final k in _all ? keys : keys.take(_few))
            Pill('${names[k]}  ${songs[k]!.length}',
                leading: ListCover(trackIds: songs[k]!, size: 28, round: true), onTap: () => openArtist(names[k]!)),
          if (keys.length > _few)
            Pill(_all ? 'Mostrar menos' : 'Mais ${keys.length - _few}', onTap: () => setState(() => _all = !_all)),
        ]),
      ),
    ]);
  }
}
