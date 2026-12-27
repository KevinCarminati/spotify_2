import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app.dart';
import '../core/cache.dart';
import '../core/log.dart';
import 'add_music.dart';
import 'connect.dart';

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

  static const _limits = [512, 1024, 2048, 4096, 8192, 16384, 32768];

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

  Future<void> _apply({CacheMode? mode, int? limit, Set<String>? chosen, bool? wifi}) async {
    await repo.cache.setOptions(mode: mode, limitMb: limit, chosen: chosen, wifiOnly: wifi);
    await repo.syncCache(playing: player.current.value?.id);
  }

  String _ago(int? t) {
    if (t == null) return 'nunca';
    final d = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(t * 1000));
    if (d.inMinutes < 1) return 'agora há pouco';
    if (d.inHours < 1) return 'há ${d.inMinutes} min';
    if (d.inDays < 1) return 'há ${d.inHours} h';
    return 'há ${plural(d.inDays, 'dia', 'dias')}';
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
                leading: Icon(repo.online ? Icons.cloud_done : Icons.cloud_off,
                    color: repo.online ? C.accent : const Color(0xFFF5C542)),
                title: Text(repo.online ? 'Conectado' : 'Sem conexão'),
                subtitle: Text(
                  '${repo.serverUrl ?? '—'}\nÚltima atualização: ${_ago(repo.syncedAt)}'
                  '${!repo.online && repo.error != null ? '\n${repo.error}' : ''}',
                  style: const TextStyle(color: C.sub),
                ),
                isThreeLine: true,
              ),
              _Action(
                icon: Icons.refresh,
                text: repo.loading ? 'Atualizando…' : 'Atualizar agora',
                onTap: repo.loading ? null : () => repo.refresh(playing: player.current.value?.id),
              ),
              _Action(
                icon: Icons.qr_code_scanner,
                text: 'Ler o QR code de novo',
                onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ConnectScreen(again: true))),
              ),
              _Action(
                icon: Icons.link_off,
                text: 'Esquecer o PC e usar só no celular',
                onTap: _forgetPc,
              ),
              ..._syncSection(),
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
                        'Ficam sempre no celular (o cache nunca apaga).',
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
              title: Text('Spotify 2 para celular'),
              subtitle: Text('Ouve as músicas do PC ou funciona só no celular.',
                  style: TextStyle(color: C.sub)),
            ),
          ]);
        },
      ),
    );
  }

  List<Widget> _cacheOptions(Cache cache) => [
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text(
            'Músicas guardadas tocam sem o PC (sem internet ou com o PC desligado). '
            'Sempre na qualidade original, sem conversão.',
            style: TextStyle(color: C.sub, fontSize: 13),
          ),
        ),
        RadioGroup<CacheMode>(
          groupValue: cache.mode,
          onChanged: (m) => _apply(mode: m),
          child: const Column(children: [
            RadioListTile<CacheMode>(
              value: CacheMode.auto,
              title: Text('Automático'),
              subtitle: Text('Guarda no celular o que você ouve, até o limite de espaço. Quando enche, '
                  'sai o que foi ouvido há mais tempo.', style: TextStyle(color: C.sub)),
            ),
            RadioListTile<CacheMode>(
              value: CacheMode.playlists,
              title: Text('Só as playlists escolhidas'),
              subtitle: Text('Baixa as playlists marcadas abaixo e mantém atualizadas.',
                  style: TextStyle(color: C.sub)),
            ),
            RadioListTile<CacheMode>(
              value: CacheMode.all,
              title: Text('Tudo'),
              subtitle: Text('Baixa todas as músicas da biblioteca e das playlists.',
                  style: TextStyle(color: C.sub)),
            ),
          ]),
        ),
        if (cache.mode == CacheMode.auto) _limitSlider(cache),
        if (cache.mode == CacheMode.playlists) ..._playlistChoices(cache),
        SwitchListTile(
          value: cache.wifiOnly,
          onChanged: (v) => _apply(wifi: v),
          title: const Text('Baixar só no Wi-Fi'),
          subtitle: const Text('No 4G as músicas tocam direto do PC, mas não são guardadas no celular.',
              style: TextStyle(color: C.sub)),
        ),
        if (cache.downloading)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Baixando ${cache.done + 1} de ${cache.total}…', style: const TextStyle(color: C.sub)),
              const SizedBox(height: 6),
              LinearProgressIndicator(value: cache.total > 0 ? cache.done / cache.total : null),
            ]),
          ),
        if (!cache.downloading && cache.status != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Text(cache.status!, style: const TextStyle(color: Color(0xFFF5C542))),
          ),
        if (!cache.downloading && cache.mode != CacheMode.auto)
          _Action(
            icon: Icons.download,
            text: 'Baixar o que falta agora',
            onTap: repo.online ? () => repo.syncCache(playing: player.current.value?.id) : null,
          ),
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
          text: 'Apagar o cache (músicas do PC guardadas)',
          onTap: () async {
            final ok = await showDialog<bool>(
              context: context,
              builder: (c) => AlertDialog(
                title: const Text('Apagar o cache?'),
                content: const Text('As músicas do PC guardadas no celular serão apagadas (no PC nada muda). '
                    'Nos modos "playlists" e "Tudo", elas serão baixadas de novo. Suas músicas continuam.'),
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
              await _measure();
            }
          },
        ),
      ];

  List<Widget> _syncSection() {
    final up = repo.toUpload.length, ch = repo.pendingChanges, ly = repo.pendingLyrics;
    final parts = [
      if (up > 0) plural(up, 'música', 'músicas'),
      if (ly > 0) plural(ly, 'letra', 'letras'),
      if (ch > 0) plural(ch, 'mudança nas playlists', 'mudanças nas playlists'),
    ];
    final busy = repo.syncing.busy;
    return [
      const _Header('Sincronização com o PC'),
      ListTile(
        leading: Icon(busy ? Icons.sync : parts.isEmpty ? Icons.cloud_done_outlined : Icons.cloud_upload_outlined,
            color: parts.isEmpty ? C.accent : C.fg),
        title: Text(busy
            ? '${repo.syncing.text} (${repo.syncing.done + 1 > repo.syncing.total ? repo.syncing.total : repo.syncing.done + 1} de ${repo.syncing.total})…'
            : parts.isEmpty
                ? 'Tudo enviado ao PC'
                : 'Falta enviar: ${parts.join(', ')}'),
        subtitle: Text(
          [
            if (repo.syncNote != null) repo.syncNote!,
            if (repo.waitingNewSync > 0)
              '${plural(repo.waitingNewSync, 'nome corrigido ou letra trocada fica', 'nomes corrigidos ou letras trocadas ficam')} '
                  'só neste celular até a sincronização nova chegar.',
            'O que você adiciona ou muda no celular (músicas, letras, playlists e favoritas) vai para o PC, '
                'que fica sendo o backup; o que é novo no PC vem para cá.',
          ].join('\n'),
          style: TextStyle(color: repo.syncNote != null ? const Color(0xFFF5C542) : C.sub),
        ),
      ),
      if (busy)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: LinearProgressIndicator(
              value: repo.syncing.total > 0 ? repo.syncing.done / repo.syncing.total : null),
        ),
      SwitchListTile(
        value: repo.syncWifiOnly,
        onChanged: repo.setSyncWifiOnly,
        title: const Text('Enviar músicas só no Wi-Fi'),
        subtitle: const Text('Letras e playlists vão sempre (são pequenas).', style: TextStyle(color: C.sub)),
      ),
      _Action(
        icon: Icons.sync,
        text: 'Sincronizar agora',
        onTap: busy || repo.loading ? null : () => repo.refresh(playing: player.current.value?.id),
      ),
    ];
  }

  Future<void> _connectPc() async {
    final n = repo.tracks.length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Conectar a um PC?'),
        content: Text('Depois de conectar, ${plural(n, 'a música', 'as $n músicas')} do celular, as playlists, '
            'as favoritas e as letras vão para o PC (as músicas entram na pasta escolhida no app do PC, '
            'em Configurações › Celular). As músicas do PC também passam a aparecer aqui. '
            'Músicas que o PC já tem não são enviadas de novo.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancelar')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Continuar')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ConnectScreen(again: true)));
  }

  Future<void> _forgetPc() async {
    final n = repo.notDownloaded;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Esquecer o PC?'),
        content: Text('As músicas baixadas passam a ser do celular, com as playlists e as favoritas. '
            '${n > 0 ? '${plural(n, 'música não está baixada e vai sair', 'músicas não estão baixadas e vão sair')} '
                'da biblioteca e das playlists (para manter, escolha "Tudo" em Músicas no celular e espere baixar). ' : ''}'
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

  Widget _limitSlider(Cache cache) {
    var i = _limits.indexWhere((v) => v >= cache.limitMb);
    if (i < 0) i = _limits.length - 1;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Limite: ${fmtBytes(_limits[i] * 1024 * 1024)}', style: const TextStyle(fontWeight: FontWeight.w500)),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(activeTrackColor: C.accent, thumbColor: C.accent),
          child: Slider(
            value: i.toDouble(),
            min: 0,
            max: (_limits.length - 1).toDouble(),
            divisions: _limits.length - 1,
            onChanged: (v) => _apply(limit: _limits[v.round()]),
          ),
        ),
      ]),
    );
  }

  List<Widget> _playlistChoices(Cache cache) {
    final fav = repo.favorites;
    final lists = [?fav, ...repo.userPlaylists];
    if (lists.isEmpty) {
      return const [Padding(padding: EdgeInsets.all(16), child: Text('Nenhuma playlist no PC.', style: TextStyle(color: C.sub)))];
    }
    return [
      const Padding(
        padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Text('Playlists para baixar', style: TextStyle(fontWeight: FontWeight.w500)),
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
            _apply(chosen: s);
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
