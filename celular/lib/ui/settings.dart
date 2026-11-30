import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app.dart';
import '../core/cache.dart';
import '../core/log.dart';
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
    if (!mounted) return;
    setState(() {
      _used = u;
      _count = n;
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
        listenable: Listenable.merge([repo, repo.cache]),
        builder: (context, _) {
          final cache = repo.cache;
          return ListView(padding: const EdgeInsets.only(bottom: 32), children: [
            // ------------------------------------------------------- Conexão
            const _Header('Conexão com o PC'),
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
              text: 'Desconectar deste PC',
              onTap: () async {
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (c) => AlertDialog(
                    title: const Text('Desconectar?'),
                    content: const Text('O app esquece o endereço e a senha do PC. As músicas baixadas continuam no celular.'),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancelar')),
                      TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Desconectar')),
                    ],
                  ),
                );
                if (ok == true) {
                  await repo.disconnect();
                  if (context.mounted) Navigator.of(context).popUntil((r) => r.isFirst);
                }
              },
            ),

            // ---------------------------------------------- Músicas no celular
            const _Header('Músicas no celular'),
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
              text: 'Apagar as músicas do celular',
              onTap: () async {
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (c) => AlertDialog(
                    title: const Text('Apagar as músicas do celular?'),
                    content: const Text('As músicas, capas e letras guardadas serão apagadas do celular (no PC '
                        'nada muda). Nos modos "playlists" e "Tudo", elas serão baixadas de novo.'),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancelar')),
                      TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Apagar')),
                    ],
                  ),
                );
                if (ok == true) {
                  await player.stop();
                  await repo.cache.clearAll();
                  await _measure();
                }
              },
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
              subtitle: Text('Versão 1: ouvir as músicas do PC. Playlists e favoritas são editadas no PC.',
                  style: TextStyle(color: C.sub)),
            ),
          ]);
        },
      ),
    );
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
          checkColor: Colors.black,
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
