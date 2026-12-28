import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';

const _channel = MethodChannel('app/aparelho');

/// Mantém a tela acesa durante a sincronização: apagada, o Android pode parar a cópia no meio.
Future<void> keepScreenOn(bool on) async {
  try {
    await _channel.invokeMethod<void>('telaAcesa', on);
  } catch (_) {}
}

/// Guarda a imagem na galeria, no álbum Gambify. Antes do Android 10, numa pasta que o usuário escolhe.
/// false: ele desistiu.
Future<bool> saveImage(String name, Uint8List png) async {
  if (await _channel.invokeMethod<bool>('salvarImagem', {'nome': name, 'png': png}) == true) return true;
  return await FilePicker.saveFile(fileName: name, bytes: png, mimeType: 'image/png') != null;
}

/// Modelo do celular, para o PC mostrar ("Galaxy S23").
Future<String> deviceName() async {
  try {
    return await _channel.invokeMethod<String>('nome') ?? 'Celular';
  } catch (_) {
    return Platform.isAndroid ? 'Celular' : 'Celular de teste';
  }
}
