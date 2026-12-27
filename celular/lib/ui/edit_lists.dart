import 'package:flutter/material.dart';

import '../app.dart';
import '../core/models.dart';
import '../core/text.dart';
import 'lyrics_search.dart';
import 'nav.dart';
import 'widgets.dart';

// Mudar playlists, favoritas e músicas. Com o PC conectado, as mudanças ficam guardadas no
// celular (aplicadas por cima do PC) e vão para o PC na sincronização (Repo.sync).

/// Pede um nome (nova playlist ou renomear). null se cancelar ou deixar vazio.
Future<String?> askName(BuildContext context, {required String title, String initial = '', String ok = 'Salvar'}) async {
  final ctrl = TextEditingController(text: initial);
  final name = await showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: ctrl,
        autofocus: true,
        textCapitalization: TextCapitalization.sentences,
        decoration: const InputDecoration(hintText: 'Nome da playlist'),
        onSubmitted: (v) => Navigator.pop(c, v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancelar')),
        TextButton(onPressed: () => Navigator.pop(c, ctrl.text), child: Text(ok)),
      ],
    ),
  );
  final n = name?.trim() ?? '';
  return n.isEmpty ? null : n;
}

/// Cria uma playlist (e já põe [ids] nela, se vierem). Devolve o ID.
Future<String?> newPlaylist(BuildContext context, {List<String> ids = const []}) async {
  final name = await askName(context, title: 'Nova playlist', ok: 'Criar');
  if (name == null) return null;
  final id = await repo.createPlaylist(name);
  if (ids.isNotEmpty) await repo.addToPlaylist(id, ids);
  if (context.mounted) {
    toast(context, ids.isEmpty ? 'Playlist “$name” criada.' : '${plural(ids.length, 'música', 'músicas')} em “$name”.');
  }
  return id;
}

/// Escolhe uma playlist para pôr [ids]. [question]: título (ex.: depois de adicionar músicas).
Future<void> addToPlaylistSheet(BuildContext context, List<String> ids, {String? question}) async {
  final choice = await sheet<String>(
      context,
      (c) => [
            SheetTitle(question ?? 'Adicionar à playlist'),
            ListTile(leading: const Icon(Icons.add), title: const Text('Nova playlist'), onTap: () => Navigator.pop(c, '')),
            for (final p in repo.userPlaylists)
              ListTile(
                leading: ListCover(trackIds: p.tracks, size: 40),
                title: Text(p.label),
                subtitle: Text(plural(p.tracks.length, 'música', 'músicas'), style: const TextStyle(color: C.sub)),
                onTap: () => Navigator.pop(c, p.id),
              ),
            if (question != null)
              ListTile(leading: const Icon(Icons.close), title: const Text('Agora não'), onTap: () => Navigator.pop(c)),
          ]);
  if (choice == null || !context.mounted) return;
  if (choice.isEmpty) {
    await newPlaylist(context, ids: ids);
    return;
  }
  final p = repo.playlist(choice);
  if (p == null) return;
  final have = p.tracks.toSet();
  final fresh = [for (final id in ids) if (!have.contains(id)) id];
  if (fresh.isNotEmpty) await repo.addToPlaylist(p.id, fresh);
  if (!context.mounted) return;
  final rest = ids.length - fresh.length;
  toast(context, fresh.isEmpty
      ? 'Já estava em “${p.label}”.'
      : '${plural(fresh.length, 'música', 'músicas')} em “${p.label}”${rest > 0 ? ' ($rest já ${rest == 1 ? 'estava' : 'estavam'})' : ''}.');
}

Future<void> removeFrom(BuildContext context, Playlist p, List<String> ids) async {
  final messenger = ScaffoldMessenger.of(context);
  final undo = await repo.removeFromPlaylist(p.id, ids);
  toastOn(messenger, '${plural(ids.length, 'música', 'músicas')} fora de “${p.label}”.', undo: undo);
}

Future<void> playNext(BuildContext context, List<Track> list) async {
  final ok = [for (final t in list) if (repo.playable(t)) t];
  if (ok.isEmpty) return toast(context, 'Essa música não pode tocar agora.');
  toast(context, '${plural(ok.length, 'música', 'músicas')} na fila, depois da atual.');
  await player.playNext(ok);
}

/// Menu de uma música (⋮). [inList]: playlist aberta. [inPlayer]: aberto pelo player.
Future<void> showTrackMenu(BuildContext context, Track track, {String? inList, bool inPlayer = false}) async {
  final t = repo.tracks[track.id] ?? track;
  final fav = repo.isFavorite(t.id);
  final list = inList == null ? null : repo.playlist(inList);
  final choice = await sheet<String>(context, (c) {
    Widget item(IconData icon, String text, String value, {Color? color}) => ListTile(
          leading: Icon(icon, color: color),
          title: Text(text, style: TextStyle(color: color)),
          onTap: () => Navigator.pop(c, value),
        );
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(18, 6, 18, 10),
        child: Row(children: [
          CoverImage(track: t, size: 46),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(t.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              ArtistLinks(track: t, style: const TextStyle(color: C.sub, fontSize: 14)),
            ]),
          ),
        ]),
      ),
      const Divider(height: 1),
      if (!inPlayer) item(Icons.queue_play_next, 'Tocar a seguir', 'seguir'),
      if (repo.favorites != null)
        item(fav ? Icons.heart_broken_outlined : Icons.favorite_border, fav ? 'Tirar das favoritas' : 'Favoritar', 'curtir'),
      item(Icons.playlist_add, 'Adicionar à playlist', 'playlist'),
      if (list != null && !list.isFavorites) item(Icons.playlist_remove, 'Tirar desta playlist', 'tirar'),
      item(Icons.lyrics_outlined, t.lyrics ? 'Trocar a letra' : 'Buscar letra', 'letra'),
      item(Icons.edit_outlined, 'Editar nome', 'nome'),
      if (!inPlayer) item(Icons.checklist, 'Escolher várias', 'varias'),
      item(Icons.delete_outline, repo.phoneOnly ? 'Apagar do celular' : 'Apagar dos dois lados', 'apagar', color: C.danger),
    ];
  });
  if (!context.mounted) return;
  switch (choice) {
    case 'seguir':
      await playNext(context, [t]);
    case 'curtir':
      await repo.toggleFavorite(t.id);
    case 'playlist':
      await addToPlaylistSheet(context, [t.id]);
    case 'tirar':
      await removeFrom(context, list!, [t.id]);
    case 'letra':
      await openLyricsSearch(context, t);
    case 'nome':
      await editName(context, t);
    case 'varias':
      select(t.id, inList: inList);
    case 'apagar':
      await eraseTracks(context, [t]);
  }
}

/// Corrige artista e título.
Future<void> editName(BuildContext context, Track t) async {
  final artist = TextEditingController(text: t.artist), title = TextEditingController(text: t.title);
  String? error;
  final name = await showDialog<(String, String)>(
    context: context,
    builder: (c) => StatefulBuilder(builder: (c, set) {
      void save() {
        final n = cleanName(artist.text, title.text);
        if (n.error != null) return set(() => error = n.error);
        Navigator.pop(c, (n.artist, n.title));
      }

      return AlertDialog(
        title: const Text('Editar nome'),
        scrollable: true,
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: artist, textInputAction: TextInputAction.next, decoration: const InputDecoration(labelText: 'Artista')),
          const SizedBox(height: 8),
          TextField(
            controller: title,
            decoration: InputDecoration(labelText: 'Título', errorText: error, errorMaxLines: 3),
            onChanged: (_) {
              if (error != null) set(() => error = null);
            },
            onSubmitted: (_) => save(),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancelar')),
          TextButton(onPressed: save, child: const Text('Salvar')),
        ],
      );
    }),
  );
  if (name == null || (name.$1 == t.artist && name.$2 == t.title)) return;
  await repo.renameTrack(t.id, name.$1, name.$2);
  player.renamed(repo.tracks[t.id] ?? t);
  if (context.mounted) toast(context, 'Nome corrigido.');
}

/// "Apagar dos dois lados" (ou "do celular", no modo só celular), com confirmação. Devolve true
/// se apagou.
Future<bool> eraseTracks(BuildContext context, List<Track> list) async {
  if (list.isEmpty) return false;
  final messenger = ScaffoldMessenger.of(context); // a linha apagada some, o aviso não
  final one = list.length == 1, phone = repo.phoneOnly;
  final ids = {for (final t in list) t.id};
  final lists = [for (final p in repo.playlists) if (p.tracks.any(ids.contains)) p.label];
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(phone ? 'Apagar do celular?' : 'Apagar do celular e do PC?'),
      content: Text([
        one ? '“${list.first.label}”, de ${list.first.artistLabel}.' : '${plural(list.length, 'música', 'músicas')}.',
        if (lists.isNotEmpty) '${one ? 'Sai' : 'Saem'} de ${lists.join(', ')}.',
        phone
            ? 'Não dá para desfazer.'
            : 'No PC, ${one ? 'o arquivo e a letra vão' : 'os arquivos e as letras vão'} para a Lixeira do Windows. '
                'Sem conexão agora, ${one ? 'ela some daqui já e é apagada' : 'elas somem daqui já e são apagadas'} no PC quando sincronizar.',
      ].join('\n\n')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancelar')),
        TextButton(
            style: TextButton.styleFrom(foregroundColor: C.danger), onPressed: () => Navigator.pop(c, true), child: const Text('Apagar')),
      ],
    ),
  );
  if (ok != true) return false;
  await player.forget(ids); // solta o arquivo, se estiver tocando
  var stuck = 0;
  for (final t in list) {
    if (!await repo.eraseEverywhere(t)) stuck++;
  }
  toastOn(messenger, stuck == 0
      ? (one ? 'Música apagada.' : '${list.length} músicas apagadas.')
      : 'Apagada do app, mas o Android não deixou apagar ${stuck == 1 ? 'um arquivo' : '$stuck arquivos'} da pasta. '
          'Se quiser, apague pelo gerenciador de arquivos.');
  return true;
}

Future<void> renamePlaylist(BuildContext context, Playlist p) async {
  final name = await askName(context, title: 'Renomear playlist', initial: p.name);
  if (name != null && name != p.name) await repo.renamePlaylist(p.id, name);
}
