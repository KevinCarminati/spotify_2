import 'package:flutter/material.dart';

import '../app.dart';
import '../core/autos.dart';
import '../core/models.dart';
import 'albums.dart';
import 'track_list.dart';

/// Abre uma tela dentro da aba atual, fechando antes o player e as janelas (definido pelo Shell).
void Function(Route<void>)? _push;
void setTabPusher(void Function(Route<void>)? f) => _push = f;

/// Página do artista, de qualquer lugar do app.
void openArtist(String name) =>
    _push?.call(MaterialPageRoute(builder: (_) => TrackListScreen(id: 'artista:$name', title: name, artist: name)));

void openPlaylist(BuildContext context, Playlist p) => Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => TrackListScreen(id: p.id, title: p.label, favorites: p.isFavorites)));

void openLibrary(BuildContext context) => Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => const TrackListScreen(id: 'biblioteca', title: 'Todas as músicas', library: true)));

void openAlbums(BuildContext context) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AlbumsScreen()));

void openAlbum(BuildContext context, Album a) => Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => TrackListScreen(id: 'album:${a.id}', title: a.name, album: a.id)));

void openLoose(BuildContext context) => Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => const TrackListScreen(id: 'sem-album', title: 'Sem álbum', loose: true)));

void openAuto(BuildContext context, AutoKind k) => Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => TrackListScreen(id: 'auto:${k.name}', title: k.title, auto: k)));

/// Músicas marcadas (segurar uma música começa). null = ninguém está escolhendo.
class Selection {
  final Set<String> ids;
  final String? inList; // playlist aberta, para "tirar desta playlist"
  const Selection(this.ids, this.inList);
}

final ValueNotifier<Selection?> selection = ValueNotifier(null);

void select(String id, {String? inList}) {
  final s = selection.value;
  final ids = {...?s?.ids};
  if (!ids.remove(id)) ids.add(id);
  selection.value = ids.isEmpty ? null : Selection(ids, s?.inList ?? inList);
}

/// Toca [list] a partir de [start]; com [shuffled], em ordem aleatória.
void playAll(BuildContext context, List<Track> list, {required String source, bool shuffled = false}) {
  final ok = [for (final t in list) if (repo.playable(t)) t];
  if (ok.isEmpty) return toast(context, 'Nenhuma música desta lista pode tocar agora.');
  if (shuffled != player.shuffle) player.toggleShuffle();
  player.playList(ok, shuffled ? DateTime.now().microsecond % ok.length : 0, source: source);
}
