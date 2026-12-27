import 'dart:io';
import 'dart:ui' as ui;

import 'log.dart';

/// Cor mais marcante da capa: agrupa por matiz, com peso maior para cores vivas. Mesma conta de
/// `covers::color` no app do PC, para a mesma música ter a mesma cor nos dois.
Future<ui.Color?> coverTint(File file) async {
  try {
    final codec = await ui.instantiateImageCodec(await file.readAsBytes(), targetWidth: 48);
    final image = (await codec.getNextFrame()).image;
    final data = await image.toByteData();
    final n = image.width * image.height;
    image.dispose();
    codec.dispose();
    if (data == null) return null;
    final bins = List.generate(12, (_) => [0.0, 0.0, 0.0, 0.0]);
    final gray = [0.0, 0.0, 0.0, 0.0];
    for (var i = 0; i < n * 4; i += 4) {
      final r = data.getUint8(i) / 255, g = data.getUint8(i + 1) / 255, b = data.getUint8(i + 2) / 255;
      final max = [r, g, b].reduce((x, y) => x > y ? x : y), min = [r, g, b].reduce((x, y) => x < y ? x : y);
      final d = max - min, sat = max > 0 ? d / max : 0.0;
      final hue = d == 0
          ? 0.0
          : max == r
              ? ((g - b) / d) % 6
              : max == g
                  ? (b - r) / d + 2
                  : (r - g) / d + 4;
      for (final (slot, v) in [(bins[(hue * 2).floor().clamp(0, 11)], sat * sat * max), (gray, 0.01)]) {
        slot[0] += r * v;
        slot[1] += g * v;
        slot[2] += b * v;
        slot[3] += v;
      }
    }
    final best = bins.reduce((x, y) => y[3] > x[3] ? y : x);
    final c = best[3] > n * 0.01 ? best : gray;
    if (c[3] <= 0) return null;
    int v(int i) => (c[i] / c[3] * 255).round().clamp(0, 255);
    return ui.Color.fromARGB(255, v(0), v(1), v(2));
  } catch (e) {
    Log.write('cor da capa', e);
    return null;
  }
}
