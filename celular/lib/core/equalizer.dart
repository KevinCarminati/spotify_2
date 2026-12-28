import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

/// Equalizador: os mesmos ajustes e faixas do PC (desktop/src/Equalizer.tsx e equalizer.rs). Quem muda
/// o som é o do próprio Android.
class Equalizer {
  static const freqs = [60.0, 230.0, 910.0, 3600.0, 14000.0];
  static const names = ['60 Hz', '230 Hz', '910 Hz', '3,6 kHz', '14 kHz'];
  static const limit = 12.0; // dB, para cima e para baixo
  static const flat = [0.0, 0.0, 0.0, 0.0, 0.0];
  static const presets = {
    'Normal': flat,
    'Mais grave': [6.0, 3.0, 0.0, 0.0, 0.0],
    'Mais agudo': [0.0, 0.0, 0.0, 3.0, 6.0],
    'Voz em destaque': [-3.0, 0.0, 4.0, 3.0, -1.0],
    'Grave e agudo': [5.0, 1.0, -2.0, 2.0, 5.0],
    'Noite': [-6.0, -2.0, 0.0, 0.0, -2.0],
  };

  final bool on;
  final String? preset; // null = o ajuste feito à mão
  final List<double> bands; // dB
  final List<double>? mine; // o último feito à mão, para voltar a ele

  const Equalizer({this.on = false, this.preset = 'Normal', this.bands = flat, this.mine});

  String get label => preset ?? 'Do meu jeito';

  Equalizer turn(bool v) => Equalizer(on: v, preset: preset, bands: bands, mine: mine);
  Equalizer pick(String? name) =>
      Equalizer(on: true, preset: name, bands: name == null ? mine ?? flat : presets[name]!, mine: mine);

  /// Mexer numa faixa liga o equalizador: senão, nada mudaria no som.
  Equalizer move(int band, double db) {
    final next = [...bands]..[band] = db;
    return Equalizer(on: true, preset: null, bands: next, mine: next);
  }

  /// Quanto mudar numa frequência qualquer: as faixas de cada aparelho podem ser outras.
  double at(double hz) {
    if (hz <= freqs.first) return bands.first;
    if (hz >= freqs.last) return bands.last;
    final i = freqs.indexWhere((f) => f >= hz);
    final t = log(hz / freqs[i - 1]) / log(freqs[i] / freqs[i - 1]);
    return bands[i - 1] + (bands[i] - bands[i - 1]) * t;
  }

  /// Por quanto multiplicar o volume, para o que foi aumentado não distorcer.
  double get room => on ? pow(10, -max(0, bands.reduce(max)) / 20).toDouble() : 1;

  static const _key = 'equalizador';

  static Equalizer read(SharedPreferences prefs) {
    try {
      final j = jsonDecode(prefs.getString(_key)!) as Map<String, dynamic>;
      List<double>? list(Object? l) {
        final v = l == null ? null : [for (final x in l as List) (x as num).toDouble().clamp(-limit, limit)];
        return v?.length == freqs.length ? v : null;
      }

      final name = j['ajuste'] as String?, mine = list(j['meu']);
      final bands = name == null ? list(j['faixas']) : presets[name];
      if (bands == null) return const Equalizer();
      return Equalizer(on: j['ligado'] == true, preset: name, bands: bands, mine: mine);
    } catch (_) {
      return const Equalizer(); // nunca escolhido, ou estragado
    }
  }

  Future<void> save(SharedPreferences prefs) =>
      prefs.setString(_key, jsonEncode({'ligado': on, 'ajuste': preset, 'faixas': bands, 'meu': mine}));
}
