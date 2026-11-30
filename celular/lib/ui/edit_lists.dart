import 'package:flutter/material.dart';

import '../app.dart';
import '../core/models.dart';
import 'lyrics_search.dart';

// Editar playlists e curtidas no celular. Com o PC conectado, as mudanças ficam guardadas no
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
  if (context.mounted) toast(context, ids.isEmpty ? 'Playlist "$name" criada.' : 'Adicionada(s) a "$name".');
  return id;
}

/// Escolhe uma playlist para pôr [ids]. [question]: título (ex.: depois de adicionar músicas).
Future<void> addToPlaylistSheet(BuildContext context, List<String> ids, {String? question}) async {
  final lists = repo.userPlaylists;
  final choice = await showModalBottomSheet<String>(
    context: context,
    backgroundColor: C.surface,
    isScrollControlled: true,
    builder: (c) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.7),
        child: ListView(shrinkWrap: true, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text(question ?? 'Adicionar à playlist',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          ),
          ListTile(
            leading: const Icon(Icons.add),
            title: const Text('Nova playlist'),
            onTap: () => Navigator.pop(c, ''),
          ),
          for (final p in lists)
            ListTile(
              leading: const Icon(Icons.queue_music),
              title: Text(p.label),
              subtitle: Text(plural(p.tracks.length, 'música', 'músicas'), style: const TextStyle(color: C.sub)),
              onTap: () => Navigator.pop(c, p.id),
            ),
          if (question != null)
            ListTile(
              leading: const Icon(Icons.close),
              title: const Text('Agora não'),
              onTap: () => Navigator.pop(c),
            ),
        ]),
      ),
    ),
  );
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
  if (context.mounted) {
    toast(context, fresh.isEmpty ? 'Já estava em "${p.label}".' : 'Adicionada(s) a "${p.label}".');
  }
}

/// Menu de uma música (⋮ ou tocar e segurar). [inList]: playlist aberta (para "Remover").
Future<void> showTrackMenu(BuildContext context, Track t, {String? inList}) async {
  final fav = repo.isFavorite(t.id);
  final hasLyrics = (repo.tracks[t.id] ?? t).lyrics;
  final list = inList == null ? null : repo.playlist(inList);
  final choice = await showModalBottomSheet<String>(
    context: context,
    backgroundColor: C.surface,
    builder: (c) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(
          title: Text(t.label, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.bold)),
          subtitle: Text(t.artistLabel, style: const TextStyle(color: C.sub)),
        ),
        const Divider(height: 1),
        if (repo.favorites != null)
          ListTile(
            leading: Icon(fav ? Icons.favorite : Icons.favorite_border, color: fav ? C.accent : null),
            title: Text(fav ? 'Tirar das curtidas' : 'Curtir'),
            onTap: () => Navigator.pop(c, 'curtir'),
          ),
        ListTile(
          leading: const Icon(Icons.playlist_add),
          title: const Text('Adicionar à playlist'),
          onTap: () => Navigator.pop(c, 'playlist'),
        ),
        if (!hasLyrics)
          ListTile(
            leading: const Icon(Icons.lyrics_outlined),
            title: const Text('Buscar letra'),
            onTap: () => Navigator.pop(c, 'letra'),
          ),
        if (list != null && !list.isFavorites)
          ListTile(
            leading: const Icon(Icons.remove_circle_outline),
            title: Text('Remover de "${list.label}"'),
            onTap: () => Navigator.pop(c, 'remover'),
          ),
        ListTile(
          leading: const Icon(Icons.delete_forever_outlined, color: Color(0xFFFF8A80)),
          title: Text(repo.phoneOnly ? 'Apagar do celular' : 'Apagar dos dois lados'),
          onTap: () => Navigator.pop(c, 'apagar'),
        ),
        const SizedBox(height: 8),
      ]),
    ),
  );
  if (!context.mounted) return;
  switch (choice) {
    case 'apagar':
      await eraseTrack(context, t);
    case 'curtir':
      await repo.toggleFavorite(t.id);
    case 'playlist':
      await addToPlaylistSheet(context, [t.id]);
    case 'letra':
      await openLyricsSearch(context, t);
    case 'remover':
      await repo.removeFromPlaylist(list!.id, [t.id]);
      if (context.mounted) toast(context, 'Removida de "${list.label}".');
  }
}

/// "Apagar dos dois lados" (ou "Apagar do celular", no modo só celular), com confirmação.
Future<void> eraseTrack(BuildContext context, Track t) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(repo.phoneOnly ? 'Apagar "${t.label}" do celular?' : 'Apagar "${t.label}" dos dois lados?'),
      content: Text(repo.phoneOnly
          ? 'A música sai do celular e de todas as playlists. Não dá para desfazer.'
          : 'A música sai do celular e do PC, e de todas as playlists e das curtidas. '
              'No PC, o arquivo (e a letra) vai para a Lixeira do Windows. '
              'Sem conexão agora, ela some daqui já e é apagada no PC quando conectar.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancelar')),
        TextButton(
          style: TextButton.styleFrom(foregroundColor: const Color(0xFFFF8A80)),
          onPressed: () => Navigator.pop(c, true),
          child: const Text('Apagar'),
        ),
      ],
    ),
  );
  if (ok != true) return;
  if (player.current.value?.id == t.id) await player.stop();
  final fileGone = await repo.eraseEverywhere(t);
  if (!context.mounted) return;
  toast(context, fileGone
      ? 'Música apagada.'
      : 'Música apagada do app, mas o Android não deixou apagar o arquivo da pasta. '
          'Ele não volta para a biblioteca; apague pelo gerenciador de arquivos, se quiser.');
}

/// Renomear/apagar a playlist aberta.
Future<void> renamePlaylist(BuildContext context, Playlist p) async {
  final name = await askName(context, title: 'Renomear playlist', initial: p.name);
  if (name != null && name != p.name) await repo.renamePlaylist(p.id, name);
}

/// Devolve true se apagou (a tela da playlist deve fechar).
Future<bool> deletePlaylist(BuildContext context, Playlist p) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text('Apagar "${p.label}"?'),
      content: const Text('A playlist sai do celular. As músicas continuam na biblioteca.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancelar')),
        TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Apagar')),
      ],
    ),
  );
  if (ok != true) return false;
  await repo.deletePlaylist(p.id);
  return true;
}
