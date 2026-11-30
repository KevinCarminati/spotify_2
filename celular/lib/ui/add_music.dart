import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../app.dart';
import '../core/log.dart';
import 'edit_lists.dart';

// "Adicionar músicas": pelo seletor de arquivos (o app copia) e pela pasta vigiada (as músicas
// ficam onde estão).

/// Menu do botão "+" em Sua biblioteca.
Future<void> showAddMenu(BuildContext context) async {
  final folder = repo.watchedFolder;
  final choice = await showModalBottomSheet<String>(
    context: context,
    backgroundColor: C.surface,
    builder: (c) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text('Adicionar', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          ),
        ),
        ListTile(
          leading: const Icon(Icons.library_add),
          title: const Text('Escolher arquivos'),
          subtitle: const Text('Marque uma ou várias músicas. O app guarda uma cópia.', style: TextStyle(color: C.sub)),
          onTap: () => Navigator.pop(c, 'arquivos'),
        ),
        ListTile(
          leading: const Icon(Icons.playlist_add),
          title: const Text('Nova playlist'),
          onTap: () => Navigator.pop(c, 'playlist'),
        ),
        ListTile(
          leading: const Icon(Icons.folder_outlined),
          title: Text(folder == null ? 'Escolher uma pasta de músicas' : 'Procurar músicas novas na pasta'),
          subtitle: Text(folder ?? 'O app pega todas as músicas da pasta, sem copiar.',
              style: const TextStyle(color: C.sub)),
          onTap: () => Navigator.pop(c, folder == null ? 'pasta' : 'procurar'),
        ),
        const SizedBox(height: 8),
      ]),
    ),
  );
  if (!context.mounted) return;
  switch (choice) {
    case 'arquivos':
      await pickFiles(context);
    case 'pasta':
      await chooseFolder(context);
    case 'procurar':
      await scanFolder(context);
    case 'playlist':
      await newPlaylist(context);
  }
}

/// Seletor de arquivos do Android: copia as músicas marcadas para o celular.
Future<List<String>> pickFiles(BuildContext context) async {
  if (repo.importing.busy) {
    toast(context, 'Espere terminar de adicionar as outras músicas.');
    return const [];
  }
  List<PlatformFile> files;
  try {
    files = await FilePicker.pickFiles(type: FileType.audio, dialogTitle: 'Escolha as músicas');
  } catch (e) {
    Log.write('seletor de arquivos', e);
    if (context.mounted) toast(context, 'Não foi possível abrir o seletor de arquivos.');
    return const [];
  }
  if (files.isEmpty) return const [];
  final (res, ids) = await repo.addFiles([for (final f in files) (f.name, f.readAsByteStream)]);
  try {
    await FilePicker.clearTemporaryFiles();
  } catch (_) {}
  if (context.mounted) toast(context, res.summary());
  // opção de já pôr as músicas novas numa playlist
  if (ids.isNotEmpty && context.mounted) {
    await addToPlaylistSheet(context, ids, question: 'Adicionar também a uma playlist?');
  }
  return ids;
}

/// Permissão de música e áudio (Android 13+) ou de armazenamento (Android 12 ou antes).
Future<bool> askAudioPermission(BuildContext context) async {
  final r = await [Permission.audio, Permission.storage].request();
  final ok = r.values.any((s) => s.isGranted || s.isLimited);
  if (!ok && context.mounted) {
    final permanent = r.values.every((s) => s.isPermanentlyDenied);
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Permissão necessária'),
        content: Text('Para ler as músicas da pasta, o app precisa da permissão "Música e áudio".'
            '${permanent ? ' Ative nas configurações do Android.' : ''}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Agora não')),
          if (permanent) TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Abrir configurações')),
        ],
      ),
    );
    if (go == true) await openAppSettings();
  }
  return ok;
}

/// Escolhe a pasta vigiada e já procura as músicas nela.
Future<void> chooseFolder(BuildContext context) async {
  if (!await askAudioPermission(context)) return;
  String? path;
  try {
    path = await FilePicker.getDirectoryPath(dialogTitle: 'Escolha a pasta das músicas');
  } catch (e) {
    Log.write('seletor de pasta', e);
  }
  if (path == null || !context.mounted) return;
  if (path == '/' || !path.startsWith('/')) {
    toast(context, 'Não foi possível usar essa pasta. Escolha outra (por exemplo, Music).');
    return;
  }
  await repo.setWatchedFolder(path);
  if (context.mounted) await scanFolder(context);
}

/// Procura músicas novas na pasta vigiada e mostra o resultado.
Future<void> scanFolder(BuildContext context, {bool quiet = false}) async {
  if (repo.watchedFolder == null) return;
  if (!quiet && !await askAudioPermission(context)) return;
  if (quiet && !await hasAudioPermission()) return;
  final res = await repo.scanFolder();
  if (res != null && context.mounted && (!quiet || res.added + res.moved + res.gone > 0)) {
    toast(context, res.summary());
  }
}

Future<bool> hasAudioPermission() async =>
    await Permission.audio.isGranted || await Permission.storage.isGranted;

/// Faixa com o andamento de "Adicionar músicas" / procura na pasta.
class ImportBanner extends StatelessWidget {
  const ImportBanner({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: repo.importing,
      builder: (context, _) {
        final p = repo.importing;
        if (!p.busy) return const SizedBox.shrink();
        return Container(
          color: C.surface,
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(p.total > 0 ? '${p.text}: ${p.done} de ${p.total}…' : '${p.text}…',
                style: const TextStyle(color: C.sub, fontSize: 13)),
            const SizedBox(height: 6),
            LinearProgressIndicator(value: p.total > 0 ? p.done / p.total : null),
          ]),
        );
      },
    );
  }
}
