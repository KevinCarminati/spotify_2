import 'package:flutter/material.dart';

import '../app.dart';
import '../core/equalizer.dart';
import 'widgets.dart';

void openEqualizer(BuildContext context) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const EqualizerScreen()));

/// Tela própria: dentro das Configurações, rolar com o dedo mexeria nas faixas sem querer.
class EqualizerScreen extends StatelessWidget {
  const EqualizerScreen({super.key});

  String _text(double db) {
    final n = (db.abs() * 2).round() / 2; // de meio em meio
    return n == 0 ? '0' : '${db > 0 ? '+' : '−'}${n.toStringAsFixed(n % 1 == 0 ? 0 : 1).replaceAll('.', ',')}';
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Equalizador')),
        body: ValueListenableBuilder(
          valueListenable: player.equalizer,
          builder: (context, eq, _) => ListView(padding: const EdgeInsets.only(bottom: 24), children: [
            SwitchListTile(
              value: eq.on,
              onChanged: (v) => player.setEqualizer(eq.turn(v)),
              title: Text(eq.on ? 'Ligado' : 'Desligado'),
              subtitle: Text(
                  eq.on ? 'Muda os graves e os agudos na hora de tocar. Os arquivos continuam iguais.' : 'O som sai como foi gravado.',
                  style: const TextStyle(color: C.sub)),
            ),
            AnimatedOpacity(
              opacity: eq.on ? 1 : 0.5,
              duration: const Duration(milliseconds: 150),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  child: Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final name in [...Equalizer.presets.keys, if (eq.mine != null) null])
                      Pill(name ?? 'Do meu jeito', on: name == eq.preset, onTap: () => player.setEqualizer(eq.pick(name))),
                  ]),
                ),
                Container(
                  margin: const EdgeInsets.symmetric(horizontal: 16),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  decoration: BoxDecoration(color: C.surface, borderRadius: BorderRadius.circular(12)),
                  child: Stack(children: [
                    // o zero: 210 de altura das faixas, abaixo do número
                    Positioned(left: 0, right: 0, top: 20 + 105, child: Container(height: 1, color: C.cardHi)),
                    Row(children: [
                    for (final (i, name) in Equalizer.names.indexed)
                      Expanded(
                        child: Column(children: [
                          SizedBox(height: 20, child: Text(_text(eq.bands[i]), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
                          SizedBox(
                            height: 210,
                            child: RotatedBox(
                              quarterTurns: 3,
                              child: SliderTheme(
                                data: SliderTheme.of(context).copyWith(
                                    activeTrackColor: C.cardHi, inactiveTrackColor: C.cardHi, thumbColor: C.accent, tickMarkShape: SliderTickMarkShape.noTickMark),
                                child: Slider(
                                min: -Equalizer.limit,
                                max: Equalizer.limit,
                                divisions: (Equalizer.limit * 4).round(),
                                value: eq.bands[i],
                                semanticFormatterCallback: (v) => '$name: ${_text(v)} dB',
                                onChanged: (v) => player.setEqualizer(eq.move(i, v), keep: false),
                                onChangeEnd: (_) => player.setEqualizer(player.equalizer.value),
                                ),
                              ),
                            ),
                          ),
                          Text(name, style: const TextStyle(fontSize: 12.5, color: C.sub)),
                        ]),
                      ),
                    ]),
                  ]),
                ),
              ]),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 14, 16, 0),
              child: Text('Para voltar tudo ao zero, toque em Normal. Ao aumentar uma faixa, o volume geral abaixa um pouco, para o som não distorcer.',
                  style: TextStyle(color: C.sub, fontSize: 13, height: 1.4)),
            ),
          ]),
        ),
      );
}
