import 'package:flutter/material.dart';

import '../app.dart';
import '../core/models.dart';
import 'add_music.dart';
import 'settings.dart';
import 'track_list.dart';
import 'widgets.dart';

// Abas da tela principal: Início, Buscar e Sua biblioteca.

void openPlaylist(BuildContext context, Playlist p) => Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => TrackListScreen(id: p.id, title: p.label, favorites: p.isFavorites)));

void openLibrary(BuildContext context) => Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => const TrackListScreen(id: 'biblioteca', title: 'Todas as músicas', library: true)));

void openSettings(BuildContext context) =>
    Navigator.of(context, rootNavigator: true).push(MaterialPageRoute(builder: (_) => const SettingsScreen()));

/// Puxar a lista para baixo: atualiza do PC e procura músicas novas na pasta vigiada.
Future<void> _refresh(BuildContext context) async {
  await repo.refresh(playing: player.current.value?.id);
  if (context.mounted) await scanFolder(context, quiet: true);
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
    return ListenableBuilder(
      listenable: repo,
      builder: (context, _) {
        final fav = repo.favorites;
        final quick = <Widget>[
          if (fav != null)
            _QuickTile(
              cover: ListCover(id: fav.id, trackIds: fav.tracks, favorites: true, size: 56, radius: 0),
              title: fav.label,
              onTap: () => openPlaylist(context, fav),
            ),
          _QuickTile(
            cover: ListCover(id: 'biblioteca', trackIds: repo.library, library: true, size: 56, radius: 0),
            title: 'Todas as músicas',
            onTap: () => openLibrary(context),
          ),
          for (final p in repo.userPlaylists.take(fav != null ? 4 : 5))
            _QuickTile(
              cover: ListCover(id: p.id, trackIds: p.tracks, size: 56, radius: 0),
              title: p.label,
              onTap: () => openPlaylist(context, p),
            ),
        ];
        return Scaffold(
          body: SafeArea(
            bottom: false,
            child: RefreshIndicator(
              onRefresh: () => _refresh(context),
              color: C.accent,
              child: ListView(padding: EdgeInsets.zero, children: [
                const OfflineBanner(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 4, 8),
                  child: Row(children: [
                    Expanded(
                      child: Text(_greeting, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
                    ),
                    IconButton(
                      tooltip: 'Configurações',
                      icon: const Icon(Icons.settings_outlined),
                      onPressed: () => openSettings(context),
                    ),
                  ]),
                ),
                if (!repo.hasData && repo.loading)
                  const Padding(
                    padding: EdgeInsets.all(48),
                    child: Center(child: CircularProgressIndicator()),
                  ),
                if (!repo.hasData && !repo.loading)
                  Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(
                        repo.error ??
                            'Nenhuma música ainda. Em Sua biblioteca, toque em + para adicionar as músicas do celular.',
                        textAlign: TextAlign.center, style: const TextStyle(color: C.sub)),
                  ),
                if (repo.hasData) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: GridView.count(
                      crossAxisCount: 2,
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      mainAxisSpacing: 8,
                      crossAxisSpacing: 8,
                      childAspectRatio: 3.0,
                      children: quick,
                    ),
                  ),
                  const _ContinueCard(),
                  if (repo.userPlaylists.isNotEmpty) ...[
                    const _SectionTitle('Suas playlists'),
                    SizedBox(
                      height: 200,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        children: [
                          for (final p in repo.userPlaylists)
                            _BigCard(
                              cover: ListCover(id: p.id, trackIds: p.tracks, size: 150, radius: 6),
                              title: p.label,
                              subtitle: plural(p.tracks.length, 'música', 'músicas'),
                              onTap: () => openPlaylist(context, p),
                            ),
                        ],
                      ),
                    ),
                  ],
                  const _RecentRow(),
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

class _SectionTitle extends StatelessWidget {
  final String text;
  const _SectionTitle(this.text);
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 24, 16, 12),
        child: Text(text, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
      );
}

class _QuickTile extends StatelessWidget {
  final Widget cover;
  final String title;
  final VoidCallback onTap;
  const _QuickTile({required this.cover, required this.title, required this.onTap});

  @override
  Widget build(BuildContext context) => Material(
        color: C.card,
        borderRadius: BorderRadius.circular(4),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Row(children: [
            cover,
            const SizedBox(width: 8),
            Expanded(
              child: Text(title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
            ),
            const SizedBox(width: 6),
          ]),
        ),
      );
}

class _BigCard extends StatelessWidget {
  final Widget cover;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  const _BigCard({required this.cover, required this.title, required this.subtitle, required this.onTap});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(right: 14),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(6),
          child: SizedBox(
            width: 150,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              cover,
              const SizedBox(height: 8),
              Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 2),
              Text(subtitle, maxLines: 1, style: const TextStyle(color: C.sub, fontSize: 12.5)),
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
    return ValueListenableBuilder<Track?>(
      valueListenable: player.current,
      builder: (context, cur, _) {
        if (cur?.id == t.id) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
          child: Material(
            color: C.header,
            borderRadius: BorderRadius.circular(8),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () async {
                final ok = await player.restore(s, play: true);
                if (!ok && context.mounted) toast(context, 'Não foi possível continuar a sessão do PC.');
              },
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(children: [
                  CoverImage(track: t, size: 56),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('CONTINUAR DE ONDE PAROU NO PC',
                          style: TextStyle(fontSize: 10.5, color: C.sub, letterSpacing: 0.8, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 4),
                      Text(t.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.bold)),
                      Text('${t.artistLabel} · ${fmtTime(Duration(seconds: s.pos.round()))}',
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.sub, fontSize: 13)),
                    ]),
                  ),
                  const PlayCircleIcon(),
                ]),
              ),
            ),
          ),
        );
      },
    );
  }
}

class PlayCircleIcon extends StatelessWidget {
  const PlayCircleIcon({super.key});
  @override
  Widget build(BuildContext context) => Container(
        width: 40,
        height: 40,
        decoration: const BoxDecoration(color: C.accent, shape: BoxShape.circle),
        child: const Icon(Icons.play_arrow, color: Colors.black),
      );
}

/// Fila atual (músicas da última lista tocada).
class _RecentRow extends StatelessWidget {
  const _RecentRow();

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: player.changes,
      builder: (context, _, _) {
        if (player.items.isEmpty) return const SizedBox.shrink();
        final cur = player.currentTrack;
        final next = <Track>[];
        for (var k = player.pos + 1; k < player.order.length && next.length < 10; k++) {
          next.add(player.items[player.order[k]]);
        }
        if (next.isEmpty) return const SizedBox.shrink();
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _SectionTitle(player.source != null ? 'A seguir em ${player.source}' : 'A seguir'),
          SizedBox(
            height: 196,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                for (final t in next)
                  _BigCard(
                    cover: CoverImage(track: t, size: 150, radius: 6),
                    title: t.label,
                    subtitle: t.artistLabel,
                    onTap: () {
                      final i = player.items.indexOf(t);
                      if (i >= 0 && t != cur) player.skipToQueueItem(i);
                    },
                  ),
              ],
            ),
          ),
        ]);
      },
    );
  }
}

// ------------------------------------------------------------------ Buscar
class SearchTab extends StatefulWidget {
  const SearchTab({super.key});
  @override
  State<SearchTab> createState() => _SearchTabState();
}

class _SearchTabState extends State<SearchTab> {
  final _ctrl = TextEditingController();
  String _q = '';

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  static String _fold(String s) {
    const from = 'áàâãäéèêëíìîïóòôõöúùûüçñ';
    const to = 'aaaaaeeeeiiiiooooouuuucn';
    final b = StringBuffer();
    for (final ch in s.toLowerCase().split('')) {
      final i = from.indexOf(ch);
      b.write(i >= 0 ? to[i] : ch);
    }
    return b.toString();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: repo,
      builder: (context, _) {
        final q = _fold(_q.trim());
        final results = q.isEmpty
            ? <Track>[]
            : [
                for (final t in repo.tracks.values)
                  if (_fold('${t.title} ${t.artist}').contains(q)) t
              ];
        results.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
        final lists = q.isEmpty
            ? <Playlist>[]
            : [for (final p in repo.playlists) if (_fold(p.label).contains(q)) p];
        return Scaffold(
          body: SafeArea(
            bottom: false,
            child: Column(children: [
              const OfflineBanner(),
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 14, 16, 12),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text('Buscar', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextField(
                  controller: _ctrl,
                  onChanged: (v) => setState(() => _q = v),
                  style: const TextStyle(color: Colors.black, fontSize: 15),
                  cursorColor: Colors.black,
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: Colors.white,
                    hintText: 'O que você quer ouvir?',
                    hintStyle: const TextStyle(color: Color(0xFF555555)),
                    prefixIcon: const Icon(Icons.search, color: Colors.black),
                    suffixIcon: _q.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.close, color: Colors.black),
                            onPressed: () => setState(() {
                              _ctrl.clear();
                              _q = '';
                            }),
                          ),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: BorderSide.none),
                    contentPadding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: q.isEmpty
                    ? _Browse()
                    : ListView(children: [
                        for (final p in lists)
                          ListTile(
                            leading: ListCover(id: p.id, trackIds: p.tracks, favorites: p.isFavorites, size: 48),
                            title: Text(p.label),
                            subtitle: Text('Playlist · ${plural(p.tracks.length, 'música', 'músicas')}',
                                style: const TextStyle(color: C.sub)),
                            onTap: () => openPlaylist(context, p),
                          ),
                        for (var i = 0; i < results.length; i++)
                          TrackTile(track: results[i], onTap: () => player.playList(results, i, source: 'Busca')),
                        if (results.isEmpty && lists.isEmpty)
                          Padding(
                            padding: const EdgeInsets.all(32),
                            child: Text('Nada encontrado para "$_q".',
                                textAlign: TextAlign.center, style: const TextStyle(color: C.sub)),
                          ),
                      ]),
              ),
            ]),
          ),
        );
      },
    );
  }
}

/// Com a busca vazia: as listas em blocos coloridos.
class _Browse extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final tiles = <Widget>[
      _ColorTile(title: 'Todas as músicas', color: const Color(0xFF2B4A5E), onTap: () => openLibrary(context)),
      for (final p in repo.playlists)
        _ColorTile(
          title: p.label,
          color: p.isFavorites ? const Color(0xFF117A37) : seedColor(p.id),
          onTap: () => openPlaylist(context, p),
        ),
    ];
    return ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
      const Padding(
        padding: EdgeInsets.only(bottom: 12, top: 8),
        child: Text('Navegar por tudo', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
      ),
      GridView.count(
        crossAxisCount: 2,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        childAspectRatio: 1.7,
        children: tiles,
      ),
    ]);
  }
}

class _ColorTile extends StatelessWidget {
  final String title;
  final Color color;
  final VoidCallback onTap;
  const _ColorTile({required this.title, required this.color, required this.onTap});

  @override
  Widget build(BuildContext context) => Material(
        color: Color.lerp(color, Colors.white, 0.08),
        borderRadius: BorderRadius.circular(6),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Align(
              alignment: Alignment.topLeft,
              child: Text(title,
                  maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            ),
          ),
        ),
      );
}

// --------------------------------------------------------- Sua biblioteca
class LibraryTab extends StatelessWidget {
  const LibraryTab({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([repo, repo.cache]),
      builder: (context, _) {
        final fav = repo.favorites;
        return Scaffold(
          body: SafeArea(
            bottom: false,
            child: RefreshIndicator(
              onRefresh: () => _refresh(context),
              color: C.accent,
              child: ListView(padding: EdgeInsets.zero, children: [
                const OfflineBanner(),
                const ImportBanner(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 4, 8),
                  child: Row(children: [
                    const Logo(size: 30),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Text('Sua biblioteca', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
                    ),
                    IconButton(
                      tooltip: 'Adicionar músicas ou playlist',
                      icon: const Icon(Icons.add),
                      onPressed: () => showAddMenu(context),
                    ),
                    IconButton(
                      tooltip: 'Configurações',
                      icon: const Icon(Icons.settings_outlined),
                      onPressed: () => openSettings(context),
                    ),
                  ]),
                ),
                if (fav != null)
                  _LibRow(
                    cover: ListCover(id: fav.id, trackIds: fav.tracks, favorites: true, size: 64),
                    title: fav.label,
                    subtitle: 'Playlist · ${plural(fav.tracks.length, 'música', 'músicas')}',
                    ids: fav.tracks,
                    onTap: () => openPlaylist(context, fav),
                  ),
                _LibRow(
                  cover: ListCover(id: 'biblioteca', trackIds: repo.library, library: true, size: 64),
                  title: 'Todas as músicas',
                  subtitle: '${repo.phoneOnly ? 'No celular' : repo.local.library.isEmpty ? 'Pasta do PC' : 'PC e celular'} · ${plural(repo.library.length, 'música', 'músicas')}',
                  ids: repo.library,
                  onTap: () => openLibrary(context),
                ),
                for (final p in repo.userPlaylists)
                  _LibRow(
                    cover: ListCover(id: p.id, trackIds: p.tracks, size: 64),
                    title: p.label,
                    subtitle: 'Playlist · ${plural(p.tracks.length, 'música', 'músicas')}',
                    ids: p.tracks,
                    onTap: () => openPlaylist(context, p),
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

class _LibRow extends StatelessWidget {
  final Widget cover;
  final String title;
  final String subtitle;
  final List<String> ids;
  final VoidCallback onTap;
  const _LibRow({required this.cover, required this.title, required this.subtitle, required this.ids, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final tracks = repo.resolve(ids);
    final allCached = tracks.isNotEmpty && tracks.every(repo.cache.has);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(children: [
          cover,
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500)),
              const SizedBox(height: 4),
              Row(children: [
                if (allCached) const DownloadedBadge(),
                Expanded(
                  child: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.sub, fontSize: 13)),
                ),
              ]),
            ]),
          ),
        ]),
      ),
    );
  }
}
