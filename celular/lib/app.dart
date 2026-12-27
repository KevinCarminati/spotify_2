import 'package:flutter/material.dart';

import 'core/player.dart';
import 'core/repo.dart';

/// Objetos do app inteiro (criados em main.dart antes de abrir a interface).
late final Repo repo;
late final PlayerHandler player;

/// Cores (as mesmas do app novo do PC: violeta sobre cinza-escuro neutro).
class C {
  static const bg = Color(0xFF121212);
  static const surface = Color(0xFF1F1F1F);
  static const card = Color(0xFF242424);
  static const cardHi = Color(0xFF3A3A3A);
  static const fg = Color(0xFFF5F5F5);
  static const sub = Color(0xFFABABAB);
  static const dim = Color(0xFF858585);
  static const accent = Color(0xFF9D7BFF);
  static const ink = Color(0xFF120726); // texto sobre o violeta
  static const red = Color(0xFFE2604F); // favoritas
  static const danger = Color(0xFFFF8A7A);
}

ThemeData buildTheme() {
  final base = ThemeData(brightness: Brightness.dark, useMaterial3: true);
  return base.copyWith(
    scaffoldBackgroundColor: C.bg,
    colorScheme: const ColorScheme.dark(
      primary: C.accent,
      secondary: C.accent,
      surface: C.bg,
      onPrimary: C.ink,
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
      inactiveTrackColor: Colors.white24,
      thumbColor: C.fg,
      overlayColor: Color(0x22FFFFFF),
      trackHeight: 3,
      thumbShape: RoundSliderThumbShape(enabledThumbRadius: 6),
      overlayShape: RoundSliderOverlayShape(overlayRadius: 14),
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: C.fg,
      contentTextStyle: TextStyle(color: Color(0xFF141414)),
      actionTextColor: Color(0xFF5B35C9),
      behavior: SnackBarBehavior.floating,
    ),
    progressIndicatorTheme:
        const ProgressIndicatorThemeData(color: C.accent, linearTrackColor: Colors.white24, circularTrackColor: Colors.white24),
    dividerTheme: const DividerThemeData(color: Colors.white12),
    dialogTheme: DialogThemeData(
      backgroundColor: C.card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      titleTextStyle: const TextStyle(fontSize: 19, fontWeight: FontWeight.w600, color: C.fg),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? C.ink : C.sub),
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

/// Aviso rápido. Com [undo], ganha o botão "Desfazer".
void toast(BuildContext context, String msg, {Future<void> Function()? undo}) =>
    toastOn(ScaffoldMessenger.of(context), msg, undo: undo);

void toastOn(ScaffoldMessengerState messenger, String msg, {Future<void> Function()? undo}) => messenger
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(
    content: Text(msg),
    persist: false,
    duration: Duration(seconds: undo == null ? 3 : 5),
    action: undo == null ? null : SnackBarAction(label: 'Desfazer', onPressed: () => undo()),
  ));
