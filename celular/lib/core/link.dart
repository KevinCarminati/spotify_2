import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'log.dart';

/// Falha ao falar com o PC. [status]: resposta HTTP, se houve uma.
class LinkError implements Exception {
  final String message;
  final int? status;

  /// O PC não reconhece mais este celular: precisa ler o QR code de novo.
  final bool unknown;
  const LinkError(this.message, {this.status, this.unknown = false});
  @override
  String toString() => message;
}

const _notFound = 'PC não encontrado. Confira se o QR code ainda está na tela do PC e se os dois estão no mesmo Wi-Fi.';
const _notWaiting = 'PC não encontrado. Clique em Sincronizar também no PC e confira se os dois estão no mesmo Wi-Fi.';

/// O PC pareado e a identidade que ele deu a este celular (guardada no cofre do Android).
class PcLink {
  final String name;
  final List<String> hosts; // o último que funcionou vem primeiro
  final int port;
  final String print; // SHA-256 do certificado do PC: é assim que se sabe que é ele
  final String cert, key; // identidade deste celular

  const PcLink({required this.name, required this.hosts, required this.port, required this.print, required this.cert, required this.key});

  PcLink at(String host) => PcLink(
      name: name, hosts: [host, for (final h in hosts) if (h != host) h].take(6).toList(), port: port, print: print, cert: cert, key: key);

  String encode() =>
      jsonEncode({'name': name, 'hosts': hosts, 'port': port, 'print': print, 'cert': cert, 'key': key});

  static PcLink? decode(String? text) {
    try {
      final j = jsonDecode(text!) as Map<String, dynamic>;
      return PcLink(
          name: j['name'] as String,
          hosts: [for (final h in j['hosts'] as List) h as String],
          port: j['port'] as int,
          print: j['print'] as String,
          cert: j['cert'] as String,
          key: j['key'] as String);
    } catch (_) {
      return null;
    }
  }
}

/// O que vem no QR code do PC.
class PairCode {
  final List<String> hosts;
  final int port;
  final String print, code;
  const PairCode(this.hosts, this.port, this.print, this.code);

  static PairCode? parse(String text) {
    final u = Uri.tryParse(text.trim());
    if (u == null || u.scheme != 'spotify2' || u.host != 'parear') return null;
    final q = u.queryParameters;
    final hosts = [
      for (final h in (q['h'] ?? '').split(','))
        if (InternetAddress.tryParse(h)?.type == InternetAddressType.IPv4) h
    ];
    final port = int.tryParse(q['p'] ?? '') ?? 0;
    final hex = RegExp(r'^[0-9a-f]+$');
    final print = q['f'] ?? '', code = q['c'] ?? '';
    if (hosts.isEmpty || port <= 0 || port > 65535) return null;
    if (print.length != 64 || !hex.hasMatch(print) || code.length != 32 || !hex.hasMatch(code)) return null;
    return PairCode(hosts, port, print, code);
  }
}

/// Conexão criptografada com o PC. Só aceita o PC do certificado [print].
class PcClient {
  final HttpClient _http;
  final String host;
  final int port;
  bool closed = false;
  PcClient._(this._http, this.host, this.port);

  static bool _isPc(X509Certificate c, String print) => sha256.convert(c.der).toString() == print;

  static SecurityContext _identity(PcLink? link) {
    final ctx = SecurityContext(withTrustedRoots: false);
    if (link != null) {
      ctx.useCertificateChainBytes(utf8.encode(link.cert));
      ctx.usePrivateKeyBytes(utf8.encode(link.key));
    }
    return ctx;
  }

  static PcClient _open(String host, int port, String print, PcLink? link) {
    final http = HttpClient(context: _identity(link))
      ..connectionTimeout = const Duration(seconds: 6)
      ..idleTimeout = const Duration(seconds: 20)
      ..findProxy = ((_) => 'DIRECT')
      ..badCertificateCallback = (c, _, _) => _isPc(c, print);
    return PcClient._(http, host, port);
  }

  /// O primeiro endereço em que este PC (e não outro aparelho) responde.
  static Future<String?> _reach(List<String> hosts, int port, String print, PcLink? link) async {
    if (hosts.isEmpty) return null;
    final found = Completer<String?>();
    var left = hosts.length;
    for (final h in hosts) {
      SecureSocket.connect(h, port,
              context: _identity(link), timeout: const Duration(seconds: 3), onBadCertificate: (c) => _isPc(c, print))
          .then((s) {
        s.destroy();
        if (!found.isCompleted) found.complete(h);
      }, onError: (Object _) {}).whenComplete(() {
        if (--left == 0 && !found.isCompleted) found.complete(null);
      });
    }
    return found.future.timeout(const Duration(seconds: 5), onTimeout: () => null);
  }

  /// Pergunta na rede onde o PC está (o endereço dele pode ter mudado). A resposta só dá o
  /// endereço: quem prova que é ele é o certificado.
  static Future<List<String>> ask(int port, String print) async {
    final found = <String>{};
    RawDatagramSocket? udp;
    try {
      udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      udp.broadcastEnabled = true;
      udp.listen((e) {
        final d = e == RawSocketEvent.read ? udp?.receive() : null;
        if (d != null && d.data.length == 4 && String.fromCharCodes(d.data) == 'aqui') found.add(d.address.address);
      }, onError: (Object _) {});
      final to = {'255.255.255.255'};
      for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
        for (final a in i.addresses) {
          final b = a.rawAddress;
          to.add('${b[0]}.${b[1]}.${b[2]}.255');
        }
      }
      final question = utf8.encode('onde-esta-o-pc/1 ${print.substring(0, 32)}');
      for (var n = 0; n < 4 && found.isEmpty; n++) {
        for (final a in to) {
          try {
            udp.send(question, InternetAddress(a), port);
          } catch (_) {} // uma das redes pode não deixar
        }
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
    } catch (e) {
      Log.write('procurar o PC na rede', e);
    } finally {
      udp?.close();
    }
    return found.toList();
  }

  /// Acha o PC pareado e abre a conexão. Ele só responde depois do clique em Sincronizar lá.
  static Future<PcClient> find(PcLink link) async {
    var host = await _reach(link.hosts, link.port, link.print, link);
    host ??= await _reach(await ask(link.port, link.print), link.port, link.print, link);
    if (host == null) throw const LinkError(_notWaiting);
    return _open(host, link.port, link.print, link);
  }

  /// Usa o QR code e recebe a identidade deste celular.
  static Future<PcLink> pair(PairCode q, String name) async {
    final host = await _reach(q.hosts, q.port, q.print, null);
    if (host == null) throw const LinkError(_notFound);
    final c = _open(host, q.port, q.print, null);
    try {
      final r = await c.send('POST', 'pair', {'code': q.code, 'name': name}) as Map;
      return PcLink(
          name: r['pc'] as String, hosts: [host, for (final h in q.hosts) if (h != host) h], port: q.port, print: q.print,
          cert: r['cert'] as String, key: r['key'] as String);
    } finally {
      c.close();
    }
  }

  // ---------------------------------------------------------------- pedidos
  Future<HttpClientResponse> _ask(String method, String path, Future<void> Function(HttpClientRequest r)? fill, Duration timeout) async {
    if (closed) throw const LinkError('Sincronização cancelada.');
    try {
      final r = await _http.openUrl(method, Uri(scheme: 'https', host: host, port: port, path: '/v1/$path'));
      r.followRedirects = false;
      if (fill != null) await fill(r);
      final a = await r.close().timeout(timeout);
      if (a.statusCode < 300) return a;
      String? why;
      try {
        why = (jsonDecode(await utf8.decodeStream(a).timeout(timeout)) as Map)['detail'] as String?;
      } catch (_) {}
      if (a.statusCode == 401) throw _unknown;
      if (why != null && why.isNotEmpty) why = '${why[0].toUpperCase()}${why.substring(1)}.';
      throw LinkError(why ?? 'O PC respondeu com erro ${a.statusCode}.', status: a.statusCode);
    } on LinkError {
      rethrow;
    } on FileSystemException {
      rethrow; // problema no arquivo do celular, não na conexão
    } on TimeoutException {
      throw const LinkError('O PC parou de responder.');
    } catch (e) {
      if (closed) throw const LinkError('Sincronização cancelada.');
      Log.write('pedido $method $path', e);
      throw const LinkError('A conexão com o PC caiu. Tente de novo: continua de onde parou.');
    }
  }

  static const _unknown = LinkError(
      'O PC não reconhece mais este celular. Leia o QR code de novo para conectar.', status: 401, unknown: true);

  /// Pedido com resposta em JSON.
  Future<dynamic> send(String method, String path, [Object? body]) async {
    final a = await _ask(method, path, body == null ? null : (r) async {
      final data = utf8.encode(jsonEncode(body));
      r.contentLength = data.length;
      r.headers.contentType = ContentType.json;
      r.add(data);
    }, const Duration(seconds: 90));
    return _read(() async => jsonDecode(await utf8.decodeStream(a).timeout(const Duration(seconds: 60))));
  }

  /// Primeiro pedido da sincronização. Um PC que esqueceu este celular corta a conexão aqui.
  Future<void> begin() async {
    try {
      await send('POST', 'begin');
    } on LinkError catch (e) {
      if (e.status == null && !closed) throw _unknown;
      rethrow;
    }
  }

  Future<Uint8List> bytes(String path) async {
    final a = await _ask('GET', path, null, const Duration(seconds: 30));
    return _read(() async {
      final b = BytesBuilder(copy: false);
      await for (final c in a.timeout(const Duration(seconds: 30))) {
        b.add(c);
        if (b.length > 40 * 1024 * 1024) throw const LinkError('Capa grande demais.');
      }
      return b.takeBytes();
    });
  }

  Future<T> _read<T>(Future<T> Function() f) async {
    try {
      return await f();
    } on LinkError {
      rethrow;
    } on FileSystemException {
      rethrow;
    } catch (e) {
      if (closed) throw const LinkError('Sincronização cancelada.');
      Log.write('resposta do PC', e);
      throw const LinkError('A conexão com o PC caiu. Tente de novo: continua de onde parou.');
    }
  }

  /// Envia uma música, lida aos poucos. Devolve o ID dela no PC.
  Future<String> upload(String id, File f, String name) async {
    final size = await f.length();
    final a = await _ask('PUT', 'tracks/$id/file', (r) async {
      r.contentLength = size;
      r.headers.set('X-Name', Uri.encodeComponent(name));
      await r.addStream(f.openRead());
    }, const Duration(seconds: 90));
    final j = await _read(() async => jsonDecode(await utf8.decodeStream(a))) as Map;
    return j['id'] as String;
  }

  /// Copia uma música para [to]. Se uma cópia parou no meio, continua dela (`<destino>.dl`).
  Future<void> download(String id, File to) async {
    final tmp = File('${to.path}.dl');
    var have = await tmp.exists() ? await tmp.length() : 0;
    HttpClientResponse a;
    Future<HttpClientResponse> ask() => _ask('GET', 'tracks/$id/file',
        have == 0 ? null : (r) async => r.headers.set('Range', 'bytes=$have-'), const Duration(seconds: 30));
    try {
      a = await ask();
    } on LinkError catch (e) {
      if (e.status != 416) rethrow;
      await tmp.delete(); // o arquivo mudou no PC
      have = 0;
      a = await ask();
    }
    final total = int.tryParse((a.headers.value('content-range') ?? '').split('/').last) ?? -1;
    final out = tmp.openWrite(mode: have > 0 ? FileMode.append : FileMode.write);
    try {
      await _read(() => out.addStream(a.timeout(const Duration(seconds: 30))));
    } finally {
      await out.close();
    }
    if (total >= 0 && await tmp.length() != total) {
      await tmp.delete();
      throw const LinkError('A cópia veio incompleta.');
    }
    await tmp.rename(to.path);
  }

  /// Fecha; um pedido em andamento é interrompido.
  void close() {
    closed = true;
    _http.close(force: true);
  }
}
