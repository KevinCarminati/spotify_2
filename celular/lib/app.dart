import 'package:flutter/material.dart';

import 'core/player.dart';
import 'core/repo.dart';

/// Objetos do app inteiro (criados em main.dart antes de abrir a interface).
late final Repo repo;
late final PlayerHandler player;

/// Cores (as mesmas do tema escuro do app do PC).
class C {
  static const bg = Color(0xFF121212);
  static const surface = Color(0xFF1F1F1F);
  static const card = Color(0xFF2A2A2A);
  static const cardHi = Color(0xFF3A3A3A);
  static const fg = Color(0xFFFFFFFF);
  static const sub = Color(0xFFB3B3B3);
  static const dim = Color(0xFF6A6A6A);
  static const accent = Color(0xFF1DB954);
  static const accentHi = Color(0xFF1ED760);
  static const header = Color(0xFF1F4D34);
}

ThemeData buildTheme() {
  final base = ThemeData(brightness: Brightness.dark, useMaterial3: true);
  return base.copyWith(
    scaffoldBackgroundColor: C.bg,
    colorScheme: const ColorScheme.dark(
      primary: C.accent,
      secondary: C.accent,
      surface: C.bg,
      onPrimary: Colors.black,
      onSurface: C.fg,
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: C.bg,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      titleTextStyle: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: C.fg),
    ),
    textTheme: base.textTheme.apply(bodyColor: C.fg, displayColor: C.fg),
    sliderTheme: const SliderThemeData(
      activeTrackColor: C.fg,
      inactiveTrackColor: C.cardHi,
      thumbColor: C.fg,
      overlayColor: Color(0x22FFFFFF),
      trackHeight: 3,
      thumbShape: RoundSliderThumbShape(enabledThumbRadius: 6),
      overlayShape: RoundSliderOverlayShape(overlayRadius: 14),
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: C.card,
      contentTextStyle: TextStyle(color: C.fg),
      behavior: SnackBarBehavior.floating,
    ),
    dividerColor: C.card,
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? C.fg : C.sub),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? C.accent : C.card),
    ),
  );
}

/// 3:07, 1:02:03
String fmtTime(Duration d) {
  final s = d.inSeconds.clamp(0, 1 << 30);
  final h = s ~/ 3600, m = (s % 3600) ~/ 60, ss = s % 60;
  final two = ss.toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$two' : '$m:$two';
}

/// "1 h 12 min", "45 min"
String fmtTotal(double seconds) {
  final m = (seconds / 60).round();
  if (m >= 60) return '${m ~/ 60} h ${m % 60} min';
  return '$m min';
}

String plural(int n, String one, String many) => '$n ${n == 1 ? one : many}';

String fmtBytes(int b) {
  if (b >= 1 << 30) return '${(b / (1 << 30)).toStringAsFixed(1).replaceAll('.', ',')} GB';
  if (b >= 1 << 20) return '${(b / (1 << 20)).round()} MB';
  return '${(b / 1024).round()} KB';
}

void toast(BuildContext context, String msg) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 3)));
}
