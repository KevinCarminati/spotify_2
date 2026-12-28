import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app.dart';
import '../core/cache.dart';
import '../core/log.dart';
import 'add_music.dart';
import 'connect.dart';
import 'equalizer.dart';
import 'sync_sheet.dart';

/// Configurações do app do celular: conexão com o PC e músicas guardadas no celular.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  int? _used;
  int? _count;
  (int, int)? _own; // músicas do celular: (quantidade, bytes)

  @override
  void initState() {
    super.initState();
    repo.cache.addListener(_measure);
    _measure();
  }

  @override
  void dispose() {
    repo.cache.removeListener(_measure);
    super.dispose();
  }

  Future<void> _measure() async {
    final u = await repo.cache.usedBytes();
    final n = await repo.cache.countAudio();
    final own = await repo.cache.ownUsage();
    if (!mounted) return;
    setState(() {
      _used = u;
      _count = n;
      _own = own;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Configurações')),
      body: ListenableBuilder(
        listenable: Listenable.merge([repo, repo.cache, repo.importing, repo.syncing]),
        builder: (context, _) {
          final cache = repo.cache;
          return ListView(padding: const EdgeInsets.only(bottom: 32), children: [
            // ------------------------------------------------------- Conexão
            const _Header('Conexão com o PC'),
            if (repo.phoneOnly) ...[
              const ListTile(
                leading: Icon(Icons.phone_android, color: C.accent),
                title: Text('Só no celular'),
                subtitle: Text('O app funciona sem o PC. Conectado a um PC, as suas músicas, playlists e '
                    'letras vão para ele, que fica sendo o backup.',
                    style: TextStyle(color: C.sub)),
              ),
              _Action(icon: Icons.qr_code_scanner, text: 'Conectar a um PC', onTap: _connectPc),
            ] else ...[
              ListTile(
                leading: Icon(repo.connected ? Icons.computer : Icons.qr_code_scanner, color: C.accent),
                title: Text(repo.link?.name ?? 'Nenhum PC conectado'),
                subtitle: Text(
                    '${syncNote()}\nOs dois só conversam quando você toca em Sincronizar aqui e no PC, na rede de casa.',
                    style: const TextStyle(color: C.sub)),
                isThreeLine: true,
              ),
              _Action(
                icon: Icons.sync,
                text: 'Sincronizar',
                onTap: () => startSync(context),
              ),
              if (repo.connected)
                _Action(
                  icon: Icons.qr_code_scanner,
                  text: 'Conectar a outro PC',
                  onTap: repo.syncing.busy
                      ? null
                      : () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ConnectScreen(again: true))),
                ),
              _Action(
                icon: Icons.link_off,
                text: 'Esquecer o PC e usar só no celular',
                onTap: repo.syncing.busy ? null : _forgetPc,
              ),
            ],

            // ---------------------------------------------- Músicas no celular
            const _Header('Músicas no celular'),
            ListTile(
              leading: const Icon(Icons.phone_android),
              title: const Text('Suas músicas'),
              subtitle: Text(
                _own == null
                    ? 'Calculando…'
                    : '${plural(_own!.$1, 'música', 'músicas')} · ${fmtBytes(_own!.$2)}\n'
                        'Adicionadas aqui. Só saem se você apagar.',
                style: const TextStyle(color: C.sub),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: const Text('Pasta de músicas'),
              subtitle: Text(
                repo.watchedFolder == null
                    ? 'Nenhuma. Escolha uma pasta e o app pega as músicas dela sozinho (sem copiar), '
                        'ao abrir e ao puxar a lista para atualizar.'
                    : repo.watchedFolder!,
                style: const TextStyle(color: C.sub),
              ),
            ),
            _Action(
              icon: Icons.drive_folder_upload_outlined,
              text: repo.watchedFolder == null ? 'Escolher a pasta' : 'Trocar a pasta',
              onTap: repo.importing.busy ? null : () => chooseFolder(context),
            ),
            if (repo.watchedFolder != null) ...[
              _Action(
                icon: Icons.search,
                text: 'Procurar músicas novas agora',
                onTap: repo.importing.busy ? null : () => scanFolder(context),
              ),
              _Action(
                icon: Icons.folder_off_outlined,
                text: 'Parar de usar a pasta',
                onTap: () async {
                  await repo.setWatchedFolder(null);
                  if (context.mounted) toast(context, 'Pronto. As músicas que já entraram continuam.');
                },
              ),
            ],
            if (!repo.phoneOnly) ..._cacheOptions(cache),

            // ------------------------------------------------------ Reprodução
            const _Header('Reprodução'),
            SwitchListTile(
              value: repo.leveling,
              onChanged: (v) async {
                await repo.setLeveling(v);
                await player.applyLevel();
              },
              title: const Text('Nivelar o volume'),
              subtitle: Text(_levelNote(), style: const TextStyle(color: C.sub)),
            ),
            ValueListenableBuilder(
              valueListenable: player.equalizer,
              builder: (context, eq, _) => ListTile(
                title: const Text('Equalizador'),
                subtitle: Text(eq.on ? eq.label : 'Desligado', style: const TextStyle(color: C.sub)),
                trailing: const Icon(Icons.chevron_right, color: C.sub),
                onTap: () => openEqualizer(context),
              ),
            ),

            // ---------------------------------------------------------- Letras
            const _Header('Letras'),
            SwitchListTile(
              value: repo.autoLyrics,
              onChanged: repo.setAutoLyrics,
              title: const Text('Buscar letra sozinho'),
              subtitle: const Text(
                  'Ao tocar uma música sem letra, o celular busca no LRCLIB e só guarda se tiver certeza '
                  '(mesmo título, artista e duração). Para escolher você mesmo: player › Letra.',
                  style: TextStyle(color: C.sub)),
            ),

            // ------------------------------------------------ Registro de erros
            const _Header('Registro de erros'),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 4),
              child: Text('Se algo der errado, copie o registro e mande para análise.',
                  style: TextStyle(color: C.sub, fontSize: 13)),
            ),
            _Action(
              icon: Icons.copy,
              text: 'Copiar o registro',
              onTap: () async {
                final text = await Log.read();
                await Clipboard.setData(ClipboardData(text: text.isEmpty ? '(registro vazio)' : text));
                if (context.mounted) toast(context, 'Registro copiado.');
              },
            ),
            _Action(
              icon: Icons.delete_sweep_outlined,
              text: 'Limpar o registro',
              onTap: () async {
                await Log.clear();
                if (context.mounted) toast(context, 'Registro limpo.');
              },
            ),

            // ---------------------------------------------------------- Sobre
            const _Header('Sobre'),
            const ListTile(
              title: Text('Gambify para celular'),
              subtitle: Text('Toca as músicas copiadas do PC e as do celular.',
                  style: TextStyle(color: C.sub)),
            ),
          ]);
        },
      ),
    );
  }

  String _levelNote() {
    if (!repo.leveling) return 'Cada música toca no volume em que foi gravada.';
    final left = repo.everySong.where((t) => repo.playable(t) && t.lufs == null).length;
    return 'As músicas gravadas mais altas são abaixadas para o volume das outras. A medição é feita no PC e chega ao '
        'sincronizar.${left > 0 ? ' ${plural(left, 'música ainda não foi medida e toca como antes', 'músicas ainda não foram medidas e tocam como antes')}.' : ''}';
  }

  List<Widget> _cacheOptions(Cache cache) => [
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text(
            'Quais músicas do PC são copiadas ao sincronizar. Sempre na qualidade original.',
            style: TextStyle(color: C.sub, fontSize: 13),
          ),
        ),
        RadioGroup<CacheMode>(
          groupValue: cache.mode,
          onChanged: (m) => cache.setOptions(mode: m),
          child: const Column(children: [
            RadioListTile<CacheMode>(
              value: CacheMode.all,
              title: Text('Tudo'),
              subtitle: Text('Copia toda a biblioteca e as playlists.',
                  style: TextStyle(color: C.sub)),
            ),
            RadioListTile<CacheMode>(
              value: CacheMode.playlists,
              title: Text('Só as playlists escolhidas'),
              subtitle: Text('Copia as marcadas abaixo. As outras saem do celular na próxima sincronização.',
                  style: TextStyle(color: C.sub)),
            ),
          ]),
        ),
        if (cache.mode == CacheMode.playlists) ..._playlistChoices(cache),
        ListTile(
          leading: const Icon(Icons.sd_storage_outlined),
          title: const Text('Espaço usado'),
          subtitle: Text(
            _used == null ? 'Calculando…' : '${fmtBytes(_used!)} · ${plural(_count ?? 0, 'música', 'músicas')}',
            style: const TextStyle(color: C.sub),
          ),
        ),
        _Action(
          icon: Icons.delete_outline,
          text: 'Apagar as cópias do PC',
          onTap: () async {
            final ok = await showDialog<bool>(
              context: context,
              builder: (c) => AlertDialog(
                title: const Text('Apagar as cópias?'),
                content: const Text('As músicas copiadas do PC saem do celular (no PC nada muda) e voltam na próxima sincronização. '
                    'As que você adicionou no celular continuam.'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancelar')),
                  TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Apagar')),
                ],
              ),
            );
            if (ok == true) {
              await player.stop();
              await repo.cache.clearAll(keep: {
                for (final t in repo.tracks.values)
                  if (t.own || t.path != null) t.id
              });
              await repo.cache.cleanArts(repo.wantedArts);
              await _measure();
            }
          },
        ),
      ];

  Future<void> _connectPc() async {
    final n = repo.tracks.length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Conectar a um PC?'),
        content: Text('Depois de conectar, ${plural(n, 'a música', 'as $n músicas')} do celular, as playlists, '
            'as favoritas e as letras vão para o PC, e as músicas do PC são copiadas para cá. '
            'Músicas que o PC já tem não são enviadas de novo.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancelar')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Continuar')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await startSync(context);
  }

  Future<void> _forgetPc() async {
    final n = repo.notDownloaded;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Esquecer o PC?'),
        content: Text('As músicas baixadas passam a ser do celular, com as playlists e as favoritas. '
            '${n > 0 ? '${plural(n, 'música não está baixada e vai sair', 'músicas não estão baixadas e vão sair')} '
                'da biblioteca e das playlists (para manter, sincronize antes com a opção “Tudo”). ' : ''}'
            'No PC nada muda.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancelar')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Esquecer o PC')),
        ],
      ),
    );
    if (ok != true) return;
    await player.stop();
    await repo.forgetPc();
    // a fila volta com as músicas do celular (as que saíram ficam de fora)
    final s = repo.phoneSession;
    if (s != null && !s.isEmpty) await player.restore(s);
    await _measure();
    if (mounted) toast(context, 'Pronto: agora o app usa só o celular.');
  }

  List<Widget> _playlistChoices(Cache cache) {
    final fav = repo.favorites;
    final lists = [?fav, ...repo.userPlaylists];
    if (lists.isEmpty) {
      return const [Padding(padding: EdgeInsets.all(16), child: Text('Nenhuma playlist ainda.', style: TextStyle(color: C.sub)))];
    }
    return [
      const Padding(
        padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Text('Playlists para copiar', style: TextStyle(fontWeight: FontWeight.w500)),
      ),
      for (final p in lists)
        CheckboxListTile(
          value: cache.chosen.contains(p.id),
          activeColor: C.accent,
          checkColor: C.ink,
          title: Text(p.label),
          subtitle: Text(plural(p.tracks.length, 'música', 'músicas'), style: const TextStyle(color: C.sub)),
          onChanged: (v) {
            final s = Set.of(cache.chosen);
            if (v == true) {
              s.add(p.id);
            } else {
              s.remove(p.id);
            }
            cache.setOptions(chosen: s);
          },
        ),
    ];
  }
}

class _Header extends StatelessWidget {
  final String text;
  const _Header(this.text);
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 24, 16, 6),
        child: Text(text, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
      );
}

class _Action extends StatelessWidget {
  final IconData icon;
  final String text;
  final VoidCallback? onTap;
  const _Action({required this.icon, required this.text, this.onTap});
  @override
  Widget build(BuildContext context) => ListTile(
        leading: Icon(icon, color: onTap == null ? C.dim : C.fg),
        title: Text(text, style: TextStyle(color: onTap == null ? C.dim : C.fg)),
        onTap: onTap,
      );
}
