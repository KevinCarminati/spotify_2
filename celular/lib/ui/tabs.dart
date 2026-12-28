import 'package:flutter/material.dart';

import '../app.dart';
import '../core/autos.dart';
import '../core/models.dart';
import '../core/text.dart';
import '../core/year.dart';
import 'add_music.dart';
import 'albums.dart';
import 'nav.dart';
import 'settings.dart';
import 'retro.dart';
import 'sound.dart';
import 'sync_sheet.dart';
import 'widgets.dart';

// Abas da tela principal: Início, Buscar e Biblioteca.

void openSettings(BuildContext context) =>
    Navigator.of(context, rootNavigator: true).push(MaterialPageRoute(builder: (_) => const SettingsScreen()));

/// Puxar a lista para baixo: procura músicas novas na pasta do celular. (Com o PC, só o botão
/// Sincronizar conversa.)
Future<void> _refresh(BuildContext context) => scanFolder(context, quiet: true);

class _TabTitle extends StatelessWidget {
  final String text;
  final List<Widget> actions;
  const _TabTitle(this.text, {this.actions = const []});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 4, 8),
        child: SizedBox(
          height: 44,
          child: Row(children: [
            Expanded(child: Text(text, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700))),
            ...actions,
          ]),
        ),
      );
}

/// Como o [ListenableBuilder], mas numa aba escondida espera ela aparecer para redesenhar.
class SeenBuilder extends StatefulWidget {
  final Listenable listenable;
  final TransitionBuilder builder;
  const SeenBuilder({super.key, required this.listenable, required this.builder});
  @override
  State<SeenBuilder> createState() => _SeenBuilderState();
}

class _SeenBuilderState extends State<SeenBuilder> {
  Widget? _child;
  bool _changed = true, _seen = true;

  void _change() {
    _changed = true;
    if (_seen) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    widget.listenable.addListener(_change);
  }

  @override
  void didUpdateWidget(SeenBuilder old) {
    super.didUpdateWidget(old);
    old.listenable.removeListener(_change);
    widget.listenable.addListener(_change);
    _changed = true;
  }

  @override
  void dispose() {
    widget.listenable.removeListener(_change);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _seen = Visibility.of(context); // o IndexedStack das abas esconde as outras com Visibility
    if (_child == null || (_changed && _seen)) {
      final make = widget.builder;
      _child = Builder(builder: (context) => make(context, null));
      _changed = false;
    }
    return _child!;
  }
}

// ------------------------------------------------------------------ Início
class HomeTab extends StatelessWidget {
  const HomeTab({super.key});

  String get _greeting {
    final h = DateTime.now().hour;
    if (h < 5) return 'Boa noite';
    if (h < 12) return 'Bom dia';
    if (h < 18) return 'Boa tarde';
    return 'Boa noite';
  }

  @override
  Widget build(BuildContext context) {
    return SeenBuilder(
      listenable: Listenable.merge([repo, player.current]),
      builder: (context, _) {
        final fav = repo.favorites;
        final recent = repo.resolve(repo.cache.recent).take(8).toList();
        final quick = <Widget>[
          if (fav != null)
            _QuickTile(
                cover: ListCover(trackIds: fav.tracks, favorites: true, size: 44), title: fav.label, onTap: () => openPlaylist(context, fav)),
          _QuickTile(
              cover: ListCover(trackIds: repo.library, library: true, size: 44),
              title: 'Todas as músicas',
              onTap: () => openLibrary(context)),
          _QuickTile(
              cover: Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(color: C.cardHi, borderRadius: BorderRadius.circular(6)),
                child: const Icon(Icons.graphic_eq, color: C.accent, size: 24),
              ),
              title: 'Seu som',
              onTap: () => openSound(context)),
          for (final p in repo.userPlaylists.take(6))
            _QuickTile(cover: ListCover(trackIds: p.tracks, size: 44), title: p.label, onTap: () => openPlaylist(context, p)),
        ];
        return Scaffold(
          body: SafeArea(
            bottom: false,
            child: RefreshIndicator(
              onRefresh: () => _refresh(context),
              color: C.accent,
              child: ListView(padding: EdgeInsets.zero, children: [
                _TabTitle(_greeting, actions: [
                  if (!repo.phoneOnly) const SyncButton(),
                  IconButton(
                    tooltip: 'Configurações',
                    icon: const Icon(Icons.settings_outlined),
                    onPressed: () => openSettings(context),
                  ),
                ]),
                if (!repo.hasData)
                  Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(
                        repo.phoneOnly
                            ? 'Nenhuma música ainda. Em Biblioteca, toque em + para adicionar as músicas do celular.'
                            : 'Nenhuma música ainda. Toque em Sincronizar, no topo, para copiar as do PC.',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: C.sub)),
                  ),
                if (repo.hasData) ...[
                  if (freshYear() case final y?)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: ValueListenableBuilder(valueListenable: repo.history.seen, builder: (_, plays, _) => YearCard(year: y, plays: plays)),
                    ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: GridView(
                      shrinkWrap: true,
                      padding: EdgeInsets.zero,
                      physics: const NeverScrollableScrollPhysics(),
                      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 2, mainAxisSpacing: 8, crossAxisSpacing: 8, mainAxisExtent: 54),
                      children: quick,
                    ),
                  ),
                  const _ContinueCard(),
                  if (recent.isNotEmpty) ...[
                    const SectionTitle('Ouvidas recentemente'),
                    for (final (i, t) in recent.indexed)
                      TrackTile(track: t, onTap: () => player.playList(recent, i, source: 'Ouvidas recentemente')),
                  ],
                  const SizedBox(height: 24),
                ],
              ]),
            ),
          ),
        );
      },
    );
  }
}

class _QuickTile extends StatelessWidget {
  final Widget cover;
  final String title;
  final VoidCallback onTap;
  const _QuickTile({required this.cover, required this.title, required this.onTap});

  @override
  Widget build(BuildContext context) => Material(
        color: C.surface,
        borderRadius: BorderRadius.circular(9),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(5),
            child: Row(children: [
              cover,
              const SizedBox(width: 9),
              Expanded(
                child: Text(title,
                    maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, height: 1.2, fontWeight: FontWeight.w500)),
              ),
            ]),
          ),
        ),
      );
}

/// "Continuar de onde parou no PC": aparece quando a sessão do PC é mais nova.
class _ContinueCard extends StatelessWidget {
  const _ContinueCard();

  @override
  Widget build(BuildContext context) {
    if (!repo.pcSessionIsNewer) return const SizedBox.shrink();
    final s = repo.pcSession!;
    final t = repo.tracks[s.current]!;
    if (player.current.value?.id == t.id) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SectionTitle('Continuar de onde parou no PC'),
      ListRow(
        cover: CoverImage(track: t, size: 50),
        title: t.label,
        subtitle: '${t.artistLabel} · ${fmtTime(Duration(seconds: s.pos.round()))}',
        onTap: () async {
          final ok = await player.restore(s, play: true);
          if (!ok && context.mounted) toast(context, 'Não foi possível continuar a sessão do PC.');
        },
      ),
    ]);
  }
}

// ------------------------------------------------------------------ Buscar
class SearchTab extends StatefulWidget {
  const SearchTab({super.key});
  @override
  State<SearchTab> createState() => _SearchTabState();
}

class _SearchTabState extends State<SearchTab> {
  static const _few = 4;
  final _ctrl = TextEditingController();
  bool _allArtists = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _changed() => setState(() => _allArtists = false);

  @override
  Widget build(BuildContext context) {
    return SeenBuilder(
      listenable: repo,
      builder: (context, _) {
        final words = fold(_ctrl.text).split(' ').where((w) => w.isNotEmpty).toList();
        return Scaffold(
          body: SafeArea(
            bottom: false,
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
                child: TextField(
                  controller: _ctrl,
                  onChanged: (_) => _changed(),
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: Colors.white.withValues(alpha: 0.08),
                    hintText: 'Músicas, artistas, álbuns e playlists',
                    hintStyle: const TextStyle(color: C.sub),
                    prefixIcon: const Icon(Icons.search, color: C.sub),
                    suffixIcon: _ctrl.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Limpar',
                            icon: const Icon(Icons.close, color: C.sub),
                            onPressed: () {
                              _ctrl.clear();
                              _changed();
                            }),
                    focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: C.accent, width: 1.5)),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                    contentPadding: const EdgeInsets.symmetric(vertical: 13),
                  ),
                ),
              ),
              Expanded(
                child: words.isEmpty
                    ? const Padding(
                        padding: EdgeInsets.all(28),
                        child: Text('Procure em toda a biblioteca, sem precisar abrir a lista certa.',
                            textAlign: TextAlign.center, style: TextStyle(color: C.sub)),
                      )
                    : _results(words),
              ),
            ]),
          ),
        );
      },
    );
  }

  /// Toca a música e segue por "Todas as músicas".
  void _play(Track t) {
    final all = repo.library.contains(t.id); // senão, só está em alguma playlist
    final list = all ? repo.resolve(repo.library) : repo.everySong;
    player.playList(list, list.indexWhere((x) => x.id == t.id), source: all ? 'Todas as músicas' : 'Busca');
  }

  Widget _results(List<String> words) {
    bool has(String s) => words.every(s.contains);
    int rank(Track t) {
      final s = Folded.of(t).title;
      return s.startsWith(words.first) ? 0 : s.contains(words.first) ? 1 : 2;
    }

    final songs = repo.everySong;
    final artists = <String, (String, List<String>)>{};
    for (final t in songs) {
      for (final (a, k) in Folded.of(t).artists) {
        if (has(k)) artists.putIfAbsent(k, () => (a, [])).$2.add(t.id);
      }
    }
    final people = artists.values.toList()..sort((a, b) => b.$2.length.compareTo(a.$2.length));
    final inside = {for (final a in repo.albums) for (final id in a.ids) id: a};
    final names = {for (final a in repo.albums) a: fold(a.name)};
    final records = [for (final a in repo.albums) if (has(names[a]!)) a];
    final ranked = <List<Track>>[[], [], []];
    for (final t in songs) {
      final f = Folded.of(t);
      if (has('${f.title} ${f.artist} ${names[inside[t.id]] ?? ''}')) ranked[rank(t)].add(t);
    }
    final hits = [for (final l in ranked) ...l];
    final lists = [for (final p in repo.playlists) if (has(fold(p.label))) p];
    if (people.isEmpty && hits.isEmpty && lists.isEmpty && records.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(28),
        child: Text('Nada encontrado para “${_ctrl.text.trim()}”.', textAlign: TextAlign.center, style: const TextStyle(color: C.sub)),
      );
    }
    return CustomScrollView(keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag, slivers: [
      SliverList.list(children: [
        SomeAlbums(records),
        if (people.isNotEmpty) const SectionTitle('Artistas'),
        for (final (name, ids) in _allArtists ? people : people.take(_few))
          ListRow(
            cover: ListCover(trackIds: ids, size: 46, round: true),
            title: name,
            words: words,
            subtitle: plural(ids.length, 'música', 'músicas'),
            onTap: () => openArtist(name),
          ),
        if (people.length > _few && !_allArtists)
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(left: 8),
              child: TextButton(onPressed: () => setState(() => _allArtists = true), child: Text('Ver todos (${people.length})')),
            ),
          ),
        if (lists.isNotEmpty) const SectionTitle('Playlists'),
        for (final p in lists)
          ListRow(
            cover: ListCover(trackIds: p.tracks, favorites: p.isFavorites, size: 46),
            title: p.label,
            words: words,
            subtitle: plural(p.tracks.length, 'música', 'músicas'),
            onTap: () => openPlaylist(context, p),
          ),
        if (hits.isNotEmpty) const SectionTitle('Músicas'),
      ]),
      SliverList.builder(
        itemCount: hits.length,
        itemBuilder: (context, i) =>
            TrackTile(track: hits[i], words: words, onTap: () => _play(hits[i])),
      ),
      const SliverToBoxAdapter(child: SizedBox(height: 24)),
    ]);
  }
}

// -------------------------------------------------------------- Biblioteca
class LibraryTab extends StatelessWidget {
  const LibraryTab({super.key});

  @override
  Widget build(BuildContext context) {
    return SeenBuilder(
      listenable: Listenable.merge([repo, repo.cache, repo.syncing]),
      builder: (context, _) {
        final fav = repo.favorites;
        Widget row(Playlist p) => ListRow(
              cover: ListCover(trackIds: p.tracks, favorites: p.isFavorites),
              title: p.label,
              subtitle: plural(p.tracks.length, 'música', 'músicas'),
              onTap: () => openPlaylist(context, p),
            );
        return Scaffold(
          body: SafeArea(
            bottom: false,
            child: RefreshIndicator(
              onRefresh: () => _refresh(context),
              color: C.accent,
              child: ListView(padding: EdgeInsets.zero, children: [
                const ImportBanner(),
                _TabTitle('Sua biblioteca', actions: [
                  if (!repo.phoneOnly) const SyncButton(),
                  IconButton(
                    tooltip: 'Adicionar músicas ou playlist',
                    icon: const Icon(Icons.add, size: 27),
                    onPressed: () => showAddMenu(context),
                  ),
                ]),
                if (!repo.phoneOnly)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Text(syncNote(), style: const TextStyle(color: C.sub, fontSize: 13)),
                  ),
                ListRow(
                  cover: ListCover(trackIds: repo.library, library: true),
                  title: 'Todas as músicas',
                  subtitle: plural(repo.library.length, 'música', 'músicas'),
                  onTap: () => openLibrary(context),
                ),
                if (fav != null) row(fav),
                if (repo.hasData)
                  ListRow(
                    cover: const ListCover(albums: true),
                    title: 'Álbuns',
                    subtitle: repo.albums.isEmpty ? 'Nenhum ainda' : plural(repo.albums.length, 'álbum', 'álbuns'),
                    onTap: () => openAlbums(context),
                  ),
                if (repo.hasData) ...[
                  const SectionTitle('Automáticas'),
                  for (final k in AutoKind.values)
                    ListRow(
                      cover: ListCover(auto: k),
                      title: k.title,
                      subtitle: plural(repo.autos.ids[k]!.length, 'música', 'músicas'),
                      onTap: () => openAuto(context, k),
                    ),
                ],
                if (repo.userPlaylists.isNotEmpty) const SectionTitle('Playlists'),
                for (final p in repo.userPlaylists) row(p),
                const SizedBox(height: 24),
              ]),
            ),
          ),
        );
      },
    );
  }
}
