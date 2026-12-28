import 'package:flutter/material.dart';

import '../app.dart';
import '../core/models.dart';
import '../core/text.dart';
import 'nav.dart';
import 'widgets.dart';

/// Capa do álbum: a que veio do PC, a de uma das músicas ou o desenho do app.
class AlbumCover extends StatelessWidget {
  final Album album;
  final double size;
  final double radius;
  const AlbumCover(this.album, {super.key, required this.size, this.radius = 10});

  @override
  Widget build(BuildContext context) {
    final songs = repo.resolve(album.ids);
    // sem capa nenhuma, o desenho é o mesmo do PC: vem do nome do álbum
    final shown = songs.where((t) => t.art == album.art && t.hasCover).firstOrNull ??
        songs.where((t) => t.hasCover).firstOrNull ??
        Track(id: album.name, title: album.name, artist: album.artist, ext: '');
    return CoverImage(track: shown, size: size, radius: radius);
  }
}

/// Quantos álbuns cabem lado a lado (dois; mais em telas largas), e a largura da capa.
(int, double) _columns(double width) {
  final n = (width / 190).floor().clamp(2, 6);
  return (n, (width - 16 - n * 16) / n);
}

class _AlbumCard extends StatelessWidget {
  final Album album;
  final double size;
  final String? note;
  const _AlbumCard(this.album, {required this.size, this.note});

  @override
  Widget build(BuildContext context) => InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => openAlbum(context, album),
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: SizedBox(
            width: size,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              AlbumCover(album, size: size),
              const SizedBox(height: 8),
              Text(album.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Row(children: [
                Flexible(
                  child: Text(note ?? album.artist,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.sub, fontSize: 13)),
                ),
                if (album.year != null) Text(' · ${album.year}', style: const TextStyle(color: C.sub, fontSize: 13)),
              ]),
            ]),
          ),
        ),
      );
}

/// Poucos álbuns lado a lado, todos montados de uma vez. [note]: no lugar do artista.
class AlbumGrid extends StatelessWidget {
  final List<Album> albums;
  final String Function(Album)? note;
  const AlbumGrid(this.albums, {super.key, this.note});

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final (_, size) = _columns(box.maxWidth);
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Wrap(children: [for (final a in albums) _AlbumCard(a, size: size, note: note?.call(a))]),
        );
      });
}

/// O mesmo para muitos álbuns: só monta as linhas perto da tela, para não abrir todas as capas.
class _SliverAlbums extends StatelessWidget {
  final List<Album> albums;
  const _SliverAlbums(this.albums);

  @override
  Widget build(BuildContext context) => SliverLayoutBuilder(builder: (context, box) {
        final (n, size) = _columns(box.crossAxisExtent);
        return SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          sliver: SliverList.builder(
            itemCount: (albums.length / n).ceil(),
            itemBuilder: (context, row) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (final a in albums.skip(row * n).take(n)) _AlbumCard(a, size: size),
            ]),
          ),
        );
      });
}

/// Alguns álbuns, com "Ver todos" se houver mais.
class SomeAlbums extends StatefulWidget {
  final List<Album> albums;
  final String Function(Album)? note;
  const SomeAlbums(this.albums, {super.key, this.note});
  @override
  State<SomeAlbums> createState() => _SomeAlbumsState();
}

class _SomeAlbumsState extends State<SomeAlbums> {
  static const _few = 4;
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final list = widget.albums;
    if (list.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SectionTitle('Álbuns'),
      AlbumGrid(_all ? list : list.take(_few).toList(), note: widget.note),
      if (list.length > _few)
        Padding(
          padding: const EdgeInsets.only(left: 8),
          child: TextButton(onPressed: () => setState(() => _all = !_all), child: Text(_all ? 'Mostrar menos' : 'Ver todos (${list.length})')),
        ),
    ]);
  }
}

enum _By {
  most('Mais músicas'),
  name('Nome'),
  year('Ano'),
  artist('Artista');

  final String label;
  const _By(this.label);
}

/// Tela "Álbuns". Eles são definidos no PC e chegam ao sincronizar.
class AlbumsScreen extends StatefulWidget {
  const AlbumsScreen({super.key});
  @override
  State<AlbumsScreen> createState() => _AlbumsScreenState();
}

class _AlbumsScreenState extends State<AlbumsScreen> {
  _By _by = _By.values.firstWhere((b) => b.name == repo.prefs.getString('albuns.ordem'), orElse: () => _By.most);

  List<Album> _sorted() {
    int text(String a, String b) => fold(a).compareTo(fold(b));
    final list = [...repo.albums]..sort((a, b) => text(a.name, b.name));
    // a ordenação do Dart não garante manter os empates: o nome desempata
    int by(Album a, Album b) => switch (_by) {
          _By.most => b.songs.length.compareTo(a.songs.length),
          _By.name => 0,
          _By.year => (b.year ?? 0).compareTo(a.year ?? 0),
          _By.artist => text(a.artist, b.artist),
        };
    return list
      ..sort((a, b) {
        final c = by(a, b);
        return c != 0 ? c : text(a.name, b.name);
      });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([repo, repo.cache]),
        builder: (context, _) {
          final all = _sorted();
          final big = [for (final a in all) if (a.songs.length > 1) a], one = [for (final a in all) if (a.songs.length == 1) a];
          final loose = repo.loose.length, inside = all.fold(0, (n, a) => n + a.songs.length);
          final from = repo.phoneOnly ? 'Os álbuns são definidos no PC.' : 'Os álbuns são definidos no PC e chegam ao sincronizar.';
          return Scaffold(
            appBar: AppBar(backgroundColor: C.bg),
            body: CustomScrollView(slivers: [
              SliverToBoxAdapter(child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('Álbuns', style: TextStyle(fontSize: 27, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  Text(
                      all.isEmpty
                          ? 'Nenhum álbum ainda. $from'
                          : '${plural(all.length, 'álbum', 'álbuns')} · ${plural(inside, 'música', 'músicas')}',
                      style: const TextStyle(color: C.sub, height: 1.4)),
                ]),
              )),
              if (all.isNotEmpty) ...[
                SliverToBoxAdapter(child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                  child: Row(spacing: 8, children: [
                    for (final b in _By.values)
                      Pill(b.label, on: b == _by, onTap: () {
                        repo.prefs.setString('albuns.ordem', b.name);
                        setState(() => _by = b);
                      }),
                  ]),
                )),
                _SliverAlbums(big),
                if (one.isNotEmpty) ...[const SliverToBoxAdapter(child: SectionTitle('Com uma música só')), _SliverAlbums(one)],
                if (loose > 0)
                  SliverToBoxAdapter(child: Container(
                    margin: const EdgeInsets.fromLTRB(16, 20, 16, 0),
                    padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
                    decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(10)),
                    child: Row(children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('${plural(loose, 'música', 'músicas')} sem álbum', style: const TextStyle(fontWeight: FontWeight.w600)),
                          const SizedBox(height: 3),
                          Text(from, style: const TextStyle(color: C.sub, fontSize: 13)),
                        ]),
                      ),
                      const SizedBox(width: 10),
                      Pill('Ver', onTap: () => openLoose(context)),
                    ]),
                  )),
              ],
              const SliverToBoxAdapter(child: SizedBox(height: 24)),
            ]),
          );
        },
      );
}
