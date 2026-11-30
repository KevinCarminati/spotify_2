import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

class ApiError implements Exception {
  final String message;
  final bool auth; // senha errada (precisa conectar de novo)
  final int? status; // código HTTP, quando o PC respondeu
  const ApiError(this.message, {this.auth = false, this.status});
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

  /// O app só conversa (em http://) com o PC pela rede do Tailscale: o endereço precisa ser
  /// 100.64.0.0/10 (ou um nome que só leve a endereços assim, como os do MagicDNS). O
  /// próprio celular (127.x) também vale. Assim, a senha nunca vai para outro lugar.
  static Future<bool> isTailscaleAddress(String url) async {
    final host = Uri.tryParse(Connection.normalizeUrl(url))?.host ?? '';
    if (host.isEmpty) return false;
    bool ok(InternetAddress a) {
      if (a.type != InternetAddressType.IPv4) return false;
      final b = a.rawAddress;
      return (b[0] == 100 && b[1] >= 64 && b[1] <= 127) || b[0] == 127;
    }

    final literal = InternetAddress.tryParse(host);
    if (literal != null) return ok(literal);
    try {
      final found = await InternetAddress.lookup(host).timeout(const Duration(seconds: 5));
      return found.isNotEmpty && found.every(ok);
    } catch (_) {
      return false;
    }
  }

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

  Future<http.Response> _get(Uri u, Duration timeout) =>
      _guard(() => _client.get(u, headers: headers).timeout(timeout));

  /// POST/PUT com corpo JSON; devolve o JSON da resposta.
  Future<dynamic> sendJson(String method, String path, Object body,
      {Duration timeout = const Duration(seconds: 30)}) async {
    final r = await _guard(() async {
      final req = http.Request(method, uri(path))
        ..headers.addAll({...headers, 'Content-Type': 'application/json'})
        ..body = jsonEncode(body);
      return http.Response.fromStream(await _client.send(req).timeout(timeout));
    });
    return jsonDecode(utf8.decode(r.bodyBytes));
  }

  /// PUT de um arquivo (lido aos poucos, sem carregar tudo na memória).
  Future<dynamic> upload(String path, File f) async {
    final len = await f.length();
    // tempo limite generoso: até ~20 KB/s mais 1 minuto
    final timeout = Duration(seconds: 60 + len ~/ 20000);
    final r = await _guard(() async {
      final req = http.StreamedRequest('PUT', uri(path))
        ..headers.addAll({...headers, 'Content-Type': 'application/octet-stream'})
        ..contentLength = len;
      final sending = _client.send(req);
      await req.sink.addStream(f.openRead());
      await req.sink.close();
      return http.Response.fromStream(await sending.timeout(timeout));
    });
    return jsonDecode(utf8.decode(r.bodyBytes));
  }

  /// Faz o pedido e traduz os erros para mensagens.
  Future<http.Response> _guard(Future<http.Response> Function() send) async {
    http.Response r;
    try {
      r = await send();
    } on SocketException {
      throw const ApiError('Sem conexão com o PC. O Tailscale está ligado no celular e o '
          'servidor está ligado no PC?');
    } on HttpException catch (e) {
      throw ApiError('Erro de conexão: ${e.message}');
    } on http.ClientException catch (e) {
      throw ApiError('Erro de conexão: ${e.message}');
    } on Exception catch (e) {
      if (e.toString().contains('TimeoutException')) {
        throw const ApiError('O PC não respondeu. Confira o Tailscale e se o PC está ligado.');
      }
      throw ApiError('Erro de conexão: $e');
    }
    if (r.statusCode == 401) {
      throw const ApiError('Senha de acesso inválida. Leia o QR code de novo.', auth: true, status: 401);
    }
    if (r.statusCode == 404) throw const ApiError('Não encontrado no PC.', status: 404);
    if (r.statusCode != 200) {
      String? detail;
      try {
        final j = jsonDecode(utf8.decode(r.bodyBytes));
        if (j is Map && j['detail'] is String) detail = j['detail'] as String;
      } catch (_) {}
      throw ApiError(detail ?? 'O PC respondeu com erro ${r.statusCode}.', status: r.statusCode);
    }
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
