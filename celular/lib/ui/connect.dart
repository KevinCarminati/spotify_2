import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../app.dart';
import '../core/link.dart';
import '../core/screen.dart';
import 'widgets.dart';

/// Conectar ao PC lendo o QR code que ele mostra. Devolve true ao conectar ([again]).
class ConnectScreen extends StatefulWidget {
  final bool again; // aberta pelas Configurações (já havia conexão)
  const ConnectScreen({super.key, this.again = false});
  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  bool _busy = false;
  String? _error;

  Future<void> _scan() async {
    final text = await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => const _ScanScreen()));
    if (text == null || !mounted) return;
    final code = PairCode.parse(text);
    if (code == null) {
      setState(() => _error = 'Esse não é o QR code do app do PC. No PC, clique em Sincronizar, na barra lateral.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await repo.pair(code, await deviceName());
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = err;
    });
    if (err != null) return;
    if (widget.again) {
      Navigator.of(context).pop(true);
    } else {
      repo.sync(); // a primeira cópia já começa; o andamento aparece no botão do topo
    }
  }

  Future<void> _phoneOnly() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Usar só no celular?'),
        content: const Text('O app funciona sem o PC: você adiciona as músicas do próprio celular e '
            'cria as playlists aqui. Dá para conectar a um PC depois, em Configurações: '
            'aí as músicas, as playlists e as letras do celular vão para o PC, que fica sendo o backup.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancelar')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Usar só no celular')),
        ],
      ),
    );
    if (ok == true) await repo.startPhoneOnly();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: widget.again ? AppBar() : null,
      body: SafeArea(
        child: ListView(padding: const EdgeInsets.fromLTRB(28, 48, 28, 28), children: [
          const Center(child: Logo(size: 88)),
          const SizedBox(height: 24),
          Text(repo.phoneOnly ? 'Conectar a um PC' : 'Conectar ao PC',
              textAlign: TextAlign.center, style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold)),
          const SizedBox(height: 18),
          const _Step(n: 1, text: 'Deixe o celular e o PC no mesmo Wi-Fi.'),
          const _Step(n: 2, text: 'No app do PC, clique em Sincronizar, na barra lateral.'),
          const _Step(n: 3, text: 'Leia o QR code que aparecer. Só precisa fazer isso uma vez.'),
          const SizedBox(height: 28),
          if (_busy)
            const Center(child: Padding(padding: EdgeInsets.all(12), child: CircularProgressIndicator()))
          else ...[
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: C.accent,
                foregroundColor: C.ink,
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: const StadiumBorder(),
                textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('Ler QR code'),
              onPressed: _scan,
            ),
            if (!widget.again) ...[
              const SizedBox(height: 28),
              const Text('Sem PC?', textAlign: TextAlign.center, style: TextStyle(color: C.sub)),
              TextButton(
                style: TextButton.styleFrom(foregroundColor: C.fg),
                onPressed: _phoneOnly,
                child: const Text('Usar só no celular', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          ],
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 20),
              child: Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Color(0xFFFF8A80))),
            ),
        ]),
      ),
    );
  }
}

class _Step extends StatelessWidget {
  final int n;
  final String text;
  const _Step({required this.n, required this.text});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          CircleAvatar(radius: 12, backgroundColor: C.card, child: Text('$n', style: const TextStyle(fontSize: 12, color: C.fg))),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: const TextStyle(color: C.sub, fontSize: 14.5, height: 1.35))),
        ]),
      );
}

/// Câmera lendo o QR code.
class _ScanScreen extends StatefulWidget {
  const _ScanScreen();
  @override
  State<_ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends State<_ScanScreen> {
  final _ctrl = MobileScannerController(formats: const [BarcodeFormat.qrCode]);
  bool _done = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Ler QR code', style: TextStyle(fontSize: 18))),
      body: Stack(children: [
        MobileScanner(
          controller: _ctrl,
          onDetect: (cap) {
            if (_done) return;
            for (final b in cap.barcodes) {
              final v = b.rawValue;
              if (v != null && v.isNotEmpty) {
                _done = true;
                Navigator.of(context).pop(v);
                return;
              }
            }
          },
          errorBuilder: (context, error) => Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text('Não foi possível usar a câmera (${error.errorCode.name}). '
                  'Permita o acesso à câmera nas configurações do Android.',
                  textAlign: TextAlign.center),
            ),
          ),
        ),
        Center(
          child: Container(
            width: 250,
            height: 250,
            decoration: BoxDecoration(border: Border.all(color: C.accent, width: 3), borderRadius: BorderRadius.circular(16)),
          ),
        ),
        const Positioned(
          left: 24,
          right: 24,
          bottom: 40,
          child: Text('No PC, clique em Sincronizar e aponte para o QR code.',
              textAlign: TextAlign.center, style: TextStyle(fontSize: 15, shadows: [Shadow(blurRadius: 6)])),
        ),
      ]),
    );
  }
}
