import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Registro de erros do app (erros.log na pasta de dados), para copiar nas Configurações
/// e mandar para análise. Guarda só o final (até ~200 KB).
class Log {
  static File? _file;

  static Future<void> init() async {
    final dir = await getApplicationSupportDirectory();
    _file = File('${dir.path}/erros.log');
    try {
      if (await _file!.exists() && await _file!.length() > 200 * 1024) {
        final text = await _file!.readAsString();
        await _file!.writeAsString(text.substring(text.length - 100 * 1024));
      }
    } catch (_) {}
  }

  static void write(String msg, [Object? error, StackTrace? stack]) {
    final f = _file;
    if (f == null) return;
    final now = DateTime.now().toIso8601String().substring(0, 19).replaceFirst('T', ' ');
    final b = StringBuffer('[$now] $msg');
    if (error != null) b.write('\n  $error');
    if (stack != null) {
      b.write('\n  ${stack.toString().split('\n').take(12).join('\n  ')}');
    }
    b.write('\n');
    try {
      f.writeAsStringSync(b.toString(), mode: FileMode.append, flush: true);
    } catch (_) {}
  }

  static Future<String> read() async {
    final f = _file;
    if (f == null || !await f.exists()) return '';
    return f.readAsString();
  }

  static Future<void> clear() async {
    final f = _file;
    if (f != null && await f.exists()) await f.writeAsString('');
  }
}
