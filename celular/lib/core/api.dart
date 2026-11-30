import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

class ApiError implements Exception {
  final String message;
  final bool auth; // senha errada (precisa conectar de novo)
  const ApiError(this.message, {this.auth = false});
  @override
  String toString() => message;
}

/// Endereço + senha lidos do QR code ("spotify2://conectar?url=...&token=...").
class Connection {
  final String url;
  final String token;
  const Connection(this.url, this.token);

  static Connection? parse(String text) {
    final uri = Uri.tryParse(text.trim());
    if (uri == null || uri.scheme != 'spotify2') return null;
    final url = uri.queryParameters['url'];
    final token = uri.queryParameters['token'];
    if (url == null || token == null || token.isEmpty) return null;
    return Connection(normalizeUrl(url), token);
  }

  /// "100.1.2.3:8765" → "http://100.1.2.3:8765" (sem barra no fim e sem "/login").
  static String normalizeUrl(String url) {
    var u = url.trim();
    if (!u.contains('://')) u = 'http://$u';
    u = u.replaceAll(RegExp(r'/+(login)?/*$'), '');
    return u;
  }
}

/// Cliente da API do servidor do PC (spotify2/servidor.py).
class Api {
  final String base;
  final String token;
  final http.Client _client = http.Client();

  Api(String url, this.token) : base = Connection.normalizeUrl(url);

  Map<String, String> get headers => {'Authorization': 'Bearer $token'};

  Uri uri(String path) => Uri.parse('$base$path');
  Uri audioUri(String id) => uri('/api/tracks/${Uri.encodeComponent(id)}/audio');
  Uri coverUri(String id) => uri('/api/tracks/${Uri.encodeComponent(id)}/cover');
  Uri lyricsUri(String id) => uri('/api/tracks/${Uri.encodeComponent(id)}/lyrics');

  Future<dynamic> getJson(String path, {Duration timeout = const Duration(seconds: 10)}) async {
    final r = await _get(uri(path), timeout);
    return jsonDecode(utf8.decode(r.bodyBytes));
  }

  Future<List<int>> getBytes(Uri u, {Duration timeout = const Duration(seconds: 20)}) async {
    final r = await _get(u, timeout);
    return r.bodyBytes;
  }

  Future<http.Response> _get(Uri u, Duration timeout) async {
    http.Response r;
    try {
      r = await _client.get(u, headers: headers).timeout(timeout);
    } on SocketException {
      throw const ApiError('Sem conexão com o PC. O Tailscale está ligado no celular e o '
          'servidor está ligado no PC?');
    } on HttpException catch (e) {
      throw ApiError('Erro de conexão: ${e.message}');
    } on Exception catch (e) {
      if (e.toString().contains('TimeoutException')) {
        throw const ApiError('O PC não respondeu. Confira o Tailscale e se o PC está ligado.');
      }
      throw ApiError('Erro de conexão: $e');
    }
    if (r.statusCode == 401) {
      throw const ApiError('Senha de acesso inválida. Leia o QR code de novo.', auth: true);
    }
    if (r.statusCode == 404) throw const ApiError('Não encontrado no PC.');
    if (r.statusCode != 200) throw ApiError('O PC respondeu com erro ${r.statusCode}.');
    return r;
  }

  /// Baixa um arquivo grande direto para o disco (sem guardar tudo na memória).
  /// Grava em `<destino>.dl` e só renomeia no fim, para nunca sobrar arquivo pela metade.
  Future<void> download(Uri u, File dest, {bool Function()? cancelled}) async {
    final tmp = File('${dest.path}.dl');
    final req = http.Request('GET', u)..headers.addAll(headers);
    final resp = await _client.send(req).timeout(const Duration(seconds: 20));
    if (resp.statusCode != 200) {
      await resp.stream.drain<void>();
      throw ApiError('O PC respondeu com erro ${resp.statusCode}.', auth: resp.statusCode == 401);
    }
    final sink = tmp.openWrite();
    try {
      await for (final chunk in resp.stream.timeout(const Duration(seconds: 30))) {
        if (cancelled != null && cancelled()) throw const ApiError('cancelado');
        sink.add(chunk);
      }
      await sink.close();
    } catch (_) {
      await sink.close();
      if (await tmp.exists()) await tmp.delete();
      rethrow;
    }
    await tmp.rename(dest.path);
  }

  void close() => _client.close();
}
