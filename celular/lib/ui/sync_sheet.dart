import 'package:flutter/material.dart';

import '../app.dart';
import '../core/repo.dart';
import 'connect.dart';
import 'widgets.dart';

String ago(int? sec) {
  if (sec == null) return 'nunca';
  final d = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(sec * 1000));
  if (d.inMinutes < 1) return 'agora mesmo';
  if (d.inHours < 1) return 'há ${d.inMinutes} min';
  if (d.inDays < 1) return 'há ${d.inHours} h';
  return 'há ${plural(d.inDays, 'dia', 'dias')}';
}

/// "Sincronizado há 5 dias · 4 mudanças para enviar"
String syncNote() {
  if (repo.syncing.busy) return repo.syncing.text;
  final n = repo.pending;
  final send = n == 0 ? '' : ' · ${plural(n, 'mudança', 'mudanças')} para enviar';
  if (repo.phoneOnly) return 'Só neste celular';
  if (repo.needsPairing) return 'Falta conectar ao PC pelo QR code$send';
  if (repo.syncedAt == null) return 'Ainda não sincronizado$send';
  return 'Sincronizado ${ago(repo.syncedAt)}$send';
}

/// Toque em Sincronizar: pareia, se faltar, e sincroniza.
Future<void> startSync(BuildContext context) async {
  if (!repo.syncing.busy) {
    if (!repo.connected) {
      final ok = await Navigator.of(context, rootNavigator: true)
          .push<bool>(MaterialPageRoute(builder: (_) => const ConnectScreen(again: true)));
      if (ok != true || !context.mounted) return;
    }
    repo.sync(playing: player.current.value?.id);
  }
  await sheet<void>(context, (_) => const [SyncPanel()]);
}

/// Botão redondo do topo.
class SyncButton extends StatelessWidget {
  const SyncButton({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: repo.syncing,
        builder: (context, _) {
          final s = repo.syncing;
          return IconButton(
            tooltip: s.busy ? s.text : 'Sincronizar',
            onPressed: () => startSync(context),
            icon: s.phase == SyncPhase.asking // com a janela fechada, dá para ver que falta responder
                ? const Icon(Icons.help_outline, color: C.accent, size: 26)
                : s.busy
                ? SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                        strokeWidth: 2.5, value: s.phase == SyncPhase.running && s.total > 0 ? (s.done / s.total).clamp(0.04, 1) : null))
                : const Icon(Icons.sync, color: C.accent, size: 26),
          );
        },
      );
}

/// Janela da sincronização: a pergunta antes de apagar, o andamento e o resumo.
class SyncPanel extends StatefulWidget {
  const SyncPanel({super.key});
  @override
  State<SyncPanel> createState() => _SyncPanelState();
}

class _SyncPanelState extends State<SyncPanel> {
  final Set<Deletion> _keep = {};

  Widget _button(String text, VoidCallback onTap) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
        child: SizedBox(width: double.infinity, height: 48, child: FilledButton(onPressed: onTap, child: Text(text))),
      );

  Widget _note(String text, {Color color = C.sub}) =>
      Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 4), child: Text(text, style: TextStyle(color: color, height: 1.4)));

  void _close() => Navigator.of(context).pop();

  void _cancel() {
    repo.cancelSync();
    _close();
  }

  Future<void> _again({bool pair = false}) async {
    if (pair || repo.syncing.unknown) {
      final ok = await Navigator.of(context, rootNavigator: true)
          .push<bool>(MaterialPageRoute(builder: (_) => const ConnectScreen(again: true)));
      if (ok != true) return;
    }
    await repo.sync(playing: player.current.value?.id);
  }

  List<Widget> _group(String title, Iterable<Deletion> list) => [
        if (list.isNotEmpty) SectionTitle(title),
        for (final d in list)
          CheckboxListTile(
            value: !_keep.contains(d),
            controlAffinity: ListTileControlAffinity.leading,
            activeColor: C.accent,
            checkColor: C.ink,
            dense: true,
            title: Text(d.playlist ? 'Playlist “${d.name}”' : d.name, style: const TextStyle(fontSize: 15)),
            onChanged: (v) => setState(() => v! ? _keep.remove(d) : _keep.add(d)),
          ),
      ];

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: repo.syncing,
        builder: (context, _) {
          final s = repo.syncing;
          return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: switch (s.phase) {
            SyncPhase.asking => [
                const SheetTitle('Apagar também?'),
                _note('Isto foi apagado de um lado. Desmarque o que quiser manter: volta para o outro aparelho.'),
                ..._group('Do celular', s.deletions.where((d) => d.here)),
                ..._group('Do PC', s.deletions.where((d) => !d.here)),
                if (s.deletions.any((d) => !d.here && !d.playlist)) _note('As músicas do PC vão para a Lixeira do Windows.'),
                _button(
                    switch (s.deletions.length - _keep.length) {
                      0 => 'Manter tudo',
                      1 => 'Apagar 1 item',
                      final n => 'Apagar $n itens',
                    },
                    () => s.answer({..._keep})),
                Center(child: TextButton(onPressed: _cancel, child: const Text('Agora não'))),
              ],
            SyncPhase.finding || SyncPhase.running => [
                const SheetTitle('Sincronizando'),
                _note(s.text),
                if (s.phase == SyncPhase.finding) _note('No PC, clique em Sincronizar também.', color: C.fg),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
                  child: LinearProgressIndicator(
                      value: s.phase == SyncPhase.running && s.total > 0 ? s.done / s.total : null, borderRadius: BorderRadius.circular(3)),
                ),
                _note('Deixe o app aberto até terminar.'),
                Center(child: TextButton(onPressed: _cancel, child: const Text('Cancelar'))),
              ],
            SyncPhase.done => [
                const SheetTitle('Tudo sincronizado'),
                for (final line in s.summary) _note(line),
                _button('Fechar', _close),
              ],
            SyncPhase.failed => [
                const SheetTitle('Não terminou'),
                _note(s.error ?? ''),
                _button(s.unknown ? 'Ler o QR code' : 'Tentar de novo', _again),
                if (!s.unknown) // esquecido no PC, ele nem responde: parece desligado
                  Center(child: TextButton(onPressed: () => _again(pair: true), child: const Text('Ler o QR code de novo'))),
                Center(child: TextButton(onPressed: _close, child: const Text('Fechar'))),
              ],
            SyncPhase.idle => [
                const SheetTitle('Sincronização parada'),
                _note('A próxima continua de onde esta parou.'),
                _button('Fechar', _close),
              ],
          });
        },
      );
}
