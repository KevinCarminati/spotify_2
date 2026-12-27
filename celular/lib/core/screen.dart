import 'dart:io';

import 'package:flutter/services.dart';

const _channel = MethodChannel('app/aparelho');

/// Mantém a tela acesa durante a sincronização: apagada, o Android pode parar a cópia no meio.
Future<void> keepScreenOn(bool on) async {
  try {
    await _channel.invokeMethod<void>('telaAcesa', on);
  } catch (_) {}
}

/// Modelo do celular, para o PC mostrar ("Galaxy S23").
Future<String> deviceName() async {
  try {
    return await _channel.invokeMethod<String>('nome') ?? 'Celular';
  } catch (_) {
    return Platform.isAndroid ? 'Celular' : 'Celular de teste';
  }
}
