// Letra no formato LRC, busca no LRCLIB e a sincronização de ponta a ponta: este código do celular
// contra o app do PC de verdade, só em 127.0.0.1. O app precisa estar compilado para testes:
//   em desktop/: npx tauri build --no-bundle --features tauri/custom-protocol,inspecao
// Sem ele, a parte da sincronização é pulada. Rodar em celular/: flutter test test/sync_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spotify2_celular/core/cache.dart';
import 'package:spotify2_celular/core/history.dart';
import 'package:spotify2_celular/core/importer.dart';
import 'package:spotify2_celular/core/link.dart';
import 'package:spotify2_celular/core/lrclib.dart';
import 'package:spotify2_celular/core/models.dart';
import 'package:spotify2_celular/core/repo.dart';

import 'fakes.dart';

const exe = '../desktop/src-tauri/target/release/Gambify.exe';
final profile = Directory('../_testes/perfil_par').absolute.path;

/// O app do PC aberto, controlado pela ponte de testes.
class Desk {
  final Process process;
  final Socket socket;
  final _wait = <int, Completer<dynamic>>{};
  var _n = 0;
  Desk._(this.process, this.socket) {
    socket.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()).listen((l) {
      final j = jsonDecode(l) as Map;
      _wait.remove(j['id'])?.complete(j['result']);
    }, onError: (_) {});
  }

  static Future<Desk> open() async {
    // só uma cópia roda por vez: com o app do usuário aberto, o teste mexeria na biblioteca dele
    final open = await Process.run('tasklist', ['/FI', 'IMAGENAME eq Gambify.exe', '/NH']);
    if ('${open.stdout}'.contains('Gambify.exe')) throw StateError('já há um Gambify aberto; feche antes de testar');
    final p = await Process.start(exe, [],
        environment: {'USERPROFILE': profile, 'SPOTIFY2_SEM_LIXEIRA': '1', 'SINCRONIZAR_LOCAL': '1'});
    unawaited(p.stdout.drain<void>());
    unawaited(p.stderr.drain<void>());
    for (var i = 0; i < 100; i++) {
      try {
        final d = Desk._(p, await Socket.connect('127.0.0.1', 9333));
        while (await d.js("!!document.querySelector('.sync')") != true) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        return d;
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
    }
    throw StateError('o app do PC não abriu');
  }

  Future<dynamic> js(String code) async {
    final c = _wait[++_n] = Completer<dynamic>();
    socket.write('${jsonEncode({'id': _n, 'method': 'Runtime.evaluate', 'params': {'expression': code, 'awaitPromise': true, 'returnByValue': true}})}\n');
    final r = await c.future as Map;
    if (r['exceptionDetails'] != null) throw StateError(jsonEncode(r['exceptionDetails']));
    return (r['result'] as Map)['value'];
  }

  Future<dynamic> call(String cmd, [Object args = const {}]) => js('window.__TAURI_INTERNALS__.invoke(${jsonEncode(cmd)}, ${jsonEncode(args)})');

  /// "Um|Dois" de uma playlist, ou da biblioteca (null).
  Future<List<String>> songs([String? list]) async {
    final s = await call('load') as Map;
    final names = {for (final t in s['tracks'] as List) t['id']: t['title'] as String};
    final ids = list == null ? s['order'] as List : ((s['playlists'] as List).firstWhere((p) => p['name'] == list, orElse: () => {'tracks': []})['tracks'] as List);
    return [for (final id in ids) names[id] ?? '?'];
  }

  Future<List<String>> lists() async => [for (final p in (await call('load') as Map)['playlists'] as List) p['name'] as String];
  Future<String> listId(String name) async => ((await call('load') as Map)['playlists'] as List).firstWhere((p) => p['name'] == name)['id'] as String;
  Future<PairCode> qr() async => PairCode.parse((await call('link_pair') as Map)['text'] as String)!;
  /// O clique em Sincronizar no PC (sem celular pareado, ele mostra o QR code).
  Future<void> click() async {
    try {
      await call('link_start');
    } on StateError catch (_) {}
  }

  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 2600)); // o PC relê a cada 2 s

  Future<void> close() async {
    socket.destroy();
    process.kill();
    await process.exitCode;
  }
}

void main() {
  test('LRC: lê tempos, offset, várias marcas por linha e texto simples', () {
    final l = parseLrc('[ar:X]\n[offset:+500]\n[00:02.50][00:10.00]Refrão\n[00:01.00]Oi <00:01.50>tudo\n[Refrão: Y]')!;
    expect(l.synced, isTrue);
    expect(l.offset, 0.5);
    expect([for (final x in l.lines) x.t], [1.0, 2.5, 10.0]);
    expect(l.lines[0].text, 'Oi tudo');
    final p = parseLrc('\n[ti:Y]\nLinha 1\n\n[Refrão]\nLinha 2\n\n')!;
    expect(p.synced, isFalse);
    expect([for (final x in p.lines) x.text], ['Linha 1', '', '[Refrão]', 'Linha 2']);
    expect(parseLrc('[ar:Só cabeçalho]\n'), isNull);
  });

  test('LRCLIB: leitura, ordem, escolha automática e .lrc como o PC', () {
    final res = parseResults([
      {'trackName': 'Canção', 'artistName': 'Ana', 'duration': 200, 'plainLyrics': 'a'},
      {'trackName': 'Cancao', 'artistName': 'ANA', 'albumName': 'Disco', 'duration': 181, 'syncedLyrics': '[00:01.00]a'},
      {'trackName': 'Canção', 'artistName': 'Ana', 'duration': 180.5, 'plainLyrics': 'b\r\nc\u0001'},
      {'trackName': '', 'artistName': 'x'},
      'lixo',
    ]);
    expect(res.length, 3);
    expect(res[2].plain, 'b\nc');
    final ranked = rank(res, 180);
    expect(ranked.first.album, 'Disco'); // duração bate e sincronizada
    expect(ranked.last.duration, 200);
    expect(simplify('Canção, Ação!'), 'cancaoacao');
    expect(confidentMatch(res, 'Ana', 'Canção', 180)!.album, 'Disco');
    expect(confidentMatch(res, 'Outro', 'Canção', 180), isNull);
    final two = parseResults([
      {'trackName': 'X', 'artistName': 'A', 'duration': 100, 'plainLyrics': 'a'},
      {'trackName': 'X', 'artistName': 'B', 'duration': 100, 'plainLyrics': 'b'},
    ]);
    expect(confidentMatch(two, '', 'X', 100), isNull); // dois artistas: dúvida
    expect(toLrc(res[1]),
        '[ar:ANA]\n[ti:Cancao]\n[al:Disco]\n[length:03:01]\n[re:Spotify 2 - LRCLIB]\n\n[00:01.00]a\n');
  });

  test('QR code do PC', () {
    final f = 'a' * 64, c = 'b' * 32;
    final q = PairCode.parse('spotify2://parear?v=1&h=192.168.0.5,10.0.0.2&p=50000&f=$f&c=$c')!;
    expect((q.hosts.join(','), q.port, q.print, q.code), ('192.168.0.5,10.0.0.2', 50000, f, c));
    for (final bad in [
      'https://exemplo.com', 'spotify2://conectar?url=http://100.1.2.3&token=x', 'spotify2://parear?h=192.168.0.5&p=0&f=$f&c=$c',
      'spotify2://parear?h=exemplo.com&p=5&f=$f&c=$c', 'spotify2://parear?h=1.2.3.4&p=5&f=zz&c=$c', '',
    ]) {
      expect(PairCode.parse(bad), isNull, reason: bad);
    }
    const l = PcLink(name: 'PC', hosts: ['1.1.1.1', '2.2.2.2'], port: 5, print: 'x', cert: 'c', key: 'k');
    expect(PcLink.decode(l.at('2.2.2.2').encode())!.hosts, ['2.2.2.2', '1.1.1.1']);
    expect((PcLink.decode(null), PcLink.decode('{'), PcLink.decode('{"name":1}')), (null, null, null));
  });

  group('com o app do PC', () {
    late Desk pc;
    late Directory dir;
    late Repo r;
    String on(String list) => [for (final t in r.resolve(r.playlists.firstWhere((p) => p.label == list).tracks)) t.title].join('|');
    File phoneFile(String title) => r.cache.audioFile(r.tracks.values.firstWhere((t) => t.title == title));
    bool file(String name) => File('$profile/musicas/$name').existsSync();

    /// Sincroniza; se houver a pergunta, mantém o que [keep] escolher.
    Future<List<String>> sync([bool Function(Deletion d)? keep, bool? phone]) async {
      final asked = <String>[];
      void listen() {
        if (r.syncing.phase != SyncPhase.asking) return;
        asked.addAll([for (final d in r.syncing.deletions) '${d.here ? 'celular' : 'pc'}:${d.name}']);
        for (final c in r.syncing.conflicts) {
          asked.add('${c.kind.name}:${c.phone}|${c.pc}'.replaceAll('\n', ' '));
          c.keepPhone = phone;
        }
        r.syncing.answer({for (final d in r.syncing.deletions) if (keep?.call(d) ?? false) d});
      }

      r.syncing.addListener(listen);
      await pc.click();
      await r.sync();
      r.syncing.removeListener(listen);
      return asked..sort();
    }

    Future<Repo> phone({Map<String, String> secret = const {}, Map<String, Object> prefs = const {}}) async {
      FlutterSecureStorage.setMockInitialValues({...secret});
      SharedPreferences.setMockInitialValues({...prefs});
      dir = await Directory('$profile/app_${DateTime.now().microsecondsSinceEpoch}').create();
      PathProviderPlatform.instance = FakePaths(dir.path);
      return r = await Repo.open();
    }

    setUpAll(() async {
      final prep = await Process.run('../.venv/Scripts/python.exe', ['_testes/sincronizar_prep.py'], workingDirectory: '..');
      expect(prep.exitCode, 0, reason: prep.stderr.toString());
      durationOf = (_) async => 10.0;
      Repo.patience = Duration.zero;
      pc = await Desk.open();
    });
    tearDownAll(() async {
      await pc.close(); // o perfil é refeito do zero na próxima vez
    });

    test('primeira vez: vai tudo dos dois lados, sem repetir', () async {
      await phone();
      await r.startPhoneOnly();
      Stream<List<int>> Function() read(String n) => () => File('$profile/celular/$n').openRead();
      final (_, ids) = await r.addFiles([('Nome diferente.mp3', read('Nome diferente.mp3')), ('Novo - Do celular.m4a', read('Novo - Do celular.m4a'))]);
      final mine = await r.createPlaylist('Minha');
      await r.addToPlaylist(mine, ids);
      await r.toggleFavorite(ids.last);
      await r.saveFoundLyrics(r.tracks[ids.last]!, '[00:01.00]Achada no celular');
      expect(await r.pair(PairCode(['127.0.0.1'], 1, 'a' * 64, 'b' * 32), 'x'), contains('não encontrado'));
      expect(await r.pair(await pc.qr(), 'Celular'), isNull);
      expect((r.connected, r.phoneOnly), (true, false));
      await sync();
      expect((r.syncing.phase, r.syncing.error), (SyncPhase.done, null));
      expect(r.syncing.summary, containsAll(['6 músicas novas no celular', '1 música nova no PC']));
      expect((r.library.length, r.pending), (8, 0));
      expect(r.everySong.every(r.playable), isTrue);
      expect(phoneFile('Um').readAsBytesSync(), File('$profile/musicas/0001 - A - Um.mp3').readAsBytesSync());
      expect(r.cache.lyricsNow(r.tracks.values.firstWhere((t) => t.title == 'Um'))!.translations['pt']!.lines, ['Traducao']);
      expect(r.cache.cover(r.tracks.values.firstWhere((t) => t.title == 'Dois')), isNotNull);
      expect(on('Minha'), 'Tres|Do celular', reason: 'a que o PC já tinha usa os dados dele');
      expect(on('Favoritas'), 'Dois|Do celular');
      await pc.settle();
      expect(await pc.songs('Minha'), ['Tres', 'Do celular']);
      expect((file('Novo - Do celular.m4a'), file('Novo - Do celular.lrc'), file('Nome diferente.mp3')), (true, true, false));
      expect((await pc.call('link_info') as Map)['pending'], 0);
    });

    test('sem mudanças, não faz nada; reabrir mantém tudo', () async {
      await sync();
      expect(r.syncing.summary, ['Já estava tudo em dia.']);
      r = await Repo.open();
      expect((r.connected, r.library.length, on('Do PC')), (true, 8, 'Um|Dois|Tres|Quatro'));
      await sync();
      expect(r.syncing.summary, ['Já estava tudo em dia.']);
    });

    test('precisa do clique nos dois, em qualquer ordem', () async {
      Future<Map> info() async => await pc.call('link_info') as Map;
      final port = r.link!.port;
      Future<bool> open() => Socket.connect('127.0.0.1', port).then((s) => (s..destroy()) == s, onError: (_) => false);
      await Future<void>.delayed(const Duration(milliseconds: 6500));
      expect(await open(), isFalse, reason: 'a porta fecha depois de terminar');
      await r.sync();
      expect((r.syncing.phase, r.syncing.error!.contains('também no PC')), (SyncPhase.failed, true), reason: r.syncing.error);
      // celular primeiro
      Repo.patience = const Duration(seconds: 30);
      final run = r.sync();
      await Future<void>.delayed(const Duration(seconds: 3));
      expect(r.syncing.phase, SyncPhase.finding);
      await pc.click();
      await run;
      Repo.patience = Duration.zero;
      expect((r.syncing.phase, r.syncing.error), (SyncPhase.done, null));
      expect((await info())['summary'], ['Já estava tudo em dia.']);
      // a porta ainda está aberta, mas um clique vale por uma sincronização só
      await r.sync();
      expect((r.syncing.phase, r.syncing.error!.contains('também no PC')), (SyncPhase.failed, true), reason: r.syncing.error);
      // clicar e desistir no PC
      await pc.click();
      expect((await info())['waiting'], true);
      await pc.call('link_cancel');
      expect((await info())['waiting'], false);
    });

    test('mudanças dos dois lados se juntam', () async {
      String id(String t) => r.tracks.values.firstWhere((x) => x.title == t).id;
      final list = r.playlists.firstWhere((p) => p.label == 'Do PC').id;
      await r.renameTrack(id('Um'), 'A', 'Um certo');
      await r.saveFoundLyrics(r.tracks[id('Um certo')]!, '[00:02.00]Trocada');
      await r.removeFromPlaylist(list, [id('Dois')]);
      await r.setOrder(list, [id('Quatro'), id('Tres'), id('Um certo')]);
      await pc.call('edit', {'edit': {'op': 'add', 'list': list, 'tracks': [id('Seis')]}});
      await pc.call('edit', {'edit': {'op': 'create', 'name': 'Nova no PC', 'tracks': [id('Sete')]}});
      expect(await sync(), isEmpty);
      expect(r.syncing.summary, containsAll(['1 nome corrigido no PC', '1 letra atualizada']));
      expect((on('Do PC'), on('Nova no PC'), r.pending), ('Quatro|Tres|Um certo|Seis', 'Sete', 0));
      expect(r.cache.lyricsNow(r.tracks[id('Um certo')]!)!.lines.first.text, 'Trocada');
      await pc.settle();
      expect(await pc.songs('Do PC'), ['Um certo', 'Tres', 'Quatro', 'Seis'], reason: 'a ordem do celular não vai para o PC');
      expect((file('0001 - A - Um certo.mp3'), file('0001 - A - Um.mp3')), (true, false));
      expect(File('$profile/musicas/0001 - A - Um certo.lrc').readAsStringSync(), contains('Trocada'));
      File('$profile/musicas/0001 - A - Um certo.lrc').writeAsStringSync('[00:03.00]Mudada no PC');
      await sync();
      expect(r.cache.lyricsNow(r.tracks[id('Um certo')]!)!.lines.first.text, 'Mudada no PC');
    });

    test('o ajuste de tempo da letra vai para o PC', () async {
      final id = r.tracks.values.firstWhere((x) => x.title == 'Um certo').id;
      final lrc = File('$profile/musicas/0001 - A - Um certo.lrc');
      double offset() => r.cache.lyricsNow(r.tracks[id]!)!.offset;
      lrc.writeAsStringSync('[ar:A]\n\n[00:03.00]Frase');
      await sync();
      await r.setLyricsShift(id, 0.5);
      expect(r.pending, 1);
      await sync();
      expect(lrc.readAsStringSync(), '[ar:A]\n[offset:+500]\n\n[00:03.00]Frase');
      expect((offset(), r.lyricsShift(id), r.pending), (0.5, 0.0, 0), reason: 'não conta duas vezes');
      expect(r.syncing.summary, ['1 letra atualizada']);
      await sync();
      expect(r.syncing.summary, ['Já estava tudo em dia.']);
      await r.setLyricsShift(id, -1);
      await sync();
      expect((offset(), r.lyricsShift(id)), (-0.5, 0.0), reason: 'soma ao que já estava gravado');
      // a resposta se perdeu depois de o PC gravar: não aplica de novo
      final before = lrc.readAsStringSync();
      await r.setLyricsShift(id, 0.5);
      lrc.writeAsStringSync(before.replaceFirst('[offset:-500]\n', ''));
      await sync();
      expect((lrc.readAsStringSync().contains('offset'), offset(), r.lyricsShift(id)), (false, 0.0, 0.0));
      // os tempos mudaram no PC: pergunta
      await r.setLyricsShift(id, 2);
      lrc.writeAsStringSync('[00:07.00]Outros tempos');
      expect(await sync(null, false), ['shift:2,0 s antes|No tempo original Os tempos da letra mudaram']);
      expect((lrc.readAsStringSync(), offset(), r.lyricsShift(id)), ('[00:07.00]Outros tempos', 0.0, 0.0));
      // letra trocada e ajustada no celular: vão juntas
      await r.saveFoundLyrics(r.tracks[id]!, '[00:02.00]Trocada de novo');
      await r.setLyricsShift(id, 0.5);
      expect(r.pending, 1);
      await sync();
      expect(lrc.readAsStringSync(), '[offset:+500]\n[00:02.00]Trocada de novo');
      expect((offset(), r.lyricsShift(id), r.pending), (0.5, 0.0, 0));
    });

    test('o que foi ouvido se junta nos dois, sem repetir', () async {
      Future<String> sql(String q) async {
        final p = await Process.run('../.venv/Scripts/python.exe', ['-c',
            'import sqlite3,sys;c=sqlite3.connect(sys.argv[1]);r=c.execute(sys.argv[2]).fetchall();c.commit();print(r)',
            '$profile/.organizador_musicas/biblioteca.db', q]);
        expect(p.exitCode, 0, reason: '${p.stderr}');
        return (p.stdout as String).trim();
      }

      String hex(int n) => n.toRadixString(16).padLeft(16, '0');
      final song = r.library.first;
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000 - 5000;
      await r.history.add(Play(id: hex(1), track: song, at: now + 1, secs: 60, title: 'T1', artist: 'A', duration: 200));
      await sql("INSERT INTO plays VALUES ('${hex(2)}','$song',${now + 2},45,'No PC','A',200,'pc',1)");
      final pending = r.pending;
      await sync();
      expect((r.syncing.phase, r.syncing.summary.join('|'), r.pending), (SyncPhase.done, 'Já estava tudo em dia.', pending));
      Future<String> here() async => ([for (final p in await r.history.all()) '${p.title}:${p.device}']..sort()).join(' ');
      expect((await here(), r.history.pending.length), ('No PC:pc T1:phone', 0));
      expect(await sql('SELECT title, device, seq FROM plays ORDER BY seq'), "[('No PC', 'pc', 1), ('T1', 'phone', 2)]");
      await sync();
      r = await Repo.open();
      expect(await here(), 'No PC:pc T1:phone');
      // o banco do PC foi refeito: o celular devolve tudo
      await sql('DELETE FROM plays');
      await sync();
      expect(await sql('SELECT COUNT(*), COUNT(DISTINCT device) FROM plays'), '[(2, 2)]');
      expect(await here(), 'No PC:pc T1:phone');
    });

    test('volume nivelado: o PC só mede quando alguém liga, e a medida chega ao sincronizar', () async {
      Future<List<dynamic>> measured() async => await pc.call('level_progress') as List;
      await sync();
      expect(((await measured())[0], r.everySong.every((t) => t.lufs == null)), (0, true));
      await r.setLeveling(true);
      await sync(); // o PC fica sabendo e começa a medir
      for (var i = 0; i < 50; i++) {
        final [done, all] = await measured();
        if (done == all) break;
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      await sync();
      expect(r.syncing.summary, ['Já estava tudo em dia.']);
      expect(r.everySong.where((t) => t.lufs != null), isNotEmpty);
      expect((await pc.call('prefs') as Map)['level'], false, reason: 'a opção do PC é à parte');
      r = await Repo.open();
      expect((r.leveling, r.everySong.any((t) => t.lufs != null)), (true, true));
      await r.setLeveling(false);
      await sync();
      expect((await pc.call('prefs') as Map)['phoneLevel'], false);
    });

    test('álbuns e capas do PC chegam ao celular, e o que sai de lá sai daqui', () async {
      final arts = Directory('$profile/.organizador_musicas/app-novo/capas');
      Track song(String id) => r.tracks[id]!;
      final here = r.everySong.where(r.playable); // só a segunda tem capa no arquivo
      final plain = here.firstWhere((t) => !t.cover), own = here.firstWhere((t) => t.cover);
      expect((plain.cover, own.cover, r.albums.length), (false, true, 0));
      final image = File('../_testes/desktop/capas/9.jpg').absolute.path.replaceAll('/', r'\\');
      final art = (await pc.call('album_art_test', {'path': image}) as Map)['art'] as String;
      Future<dynamic> set(Object art) => pc.call('album_set', {
            'edit': {
              'id': null, 'name': 'Disco', 'artist': 'A', 'year': 2020, 'art': art,
              'songs': [{'id': own.id, 'n': 2}, {'id': plain.id, 'n': 1}],
            }
          });
      await set({'use': art});
      await sync();
      expect((r.syncing.phase, r.syncing.summary.join('|')), (SyncPhase.done, '1 álbum atualizado'));
      final a = r.albums.single;
      expect((a.name, a.artist, a.year, a.ids.join(' ')), ('Disco', 'A', 2020, '${plain.id} ${own.id}'));
      expect(r.cache.artFile(art).readAsBytesSync(), File('${arts.path}/$art.jpg').readAsBytesSync());
      expect(r.cache.cover(song(plain.id))!.path, r.cache.artFile(art).path);
      expect(r.cache.cover(song(own.id))!.path, r.cache.coverFile(own.id).path, reason: 'a capa própria continua');
      await sync();
      expect(r.syncing.summary, ['Já estava tudo em dia.']);
      r = await Repo.open();
      expect((r.albums.single.name, song(plain.id).art), ('Disco', art), reason: 'continua sem o PC');

      await set('remove');
      await sync();
      expect((r.albums.single.art, r.cache.artFile(art).existsSync(), r.cache.cover(song(plain.id))), (null, false, null));
      await pc.call('album_remove', {'tracks': [plain.id, own.id]});
      await sync();
      expect((r.albums.length, r.syncing.summary.join('|')), (0, '1 álbum atualizado'));
    });

    test('mudou nos dois lados: pergunta qual manter', () async {
      final id = r.tracks.values.firstWhere((x) => x.title == 'Um certo').id;
      final lrc = File('$profile/musicas/0001 - A - Um certo.lrc');
      Lyrics now() => r.cache.lyricsNow(r.tracks[id]!)!;
      lrc.writeAsStringSync('[00:01.00]Base');
      await sync();
      // mudou só no celular: passa direto
      await r.saveFoundLyrics(r.tracks[id]!, '[00:01.00]Do celular');
      expect(await sync(), isEmpty);
      expect(lrc.readAsStringSync(), contains('Do celular'));
      // só a tradução mudou no PC: não é conflito
      await r.saveFoundLyrics(r.tracks[id]!, '[00:01.00]Do celular 2');
      File('$profile/musicas/0001 - A - Um certo.es.lrc').writeAsStringSync('[00:01.00]Hola');
      expect(await sync(), isEmpty);
      expect(lrc.readAsStringSync(), contains('Do celular 2'));
      // letra: desistir não muda nada; depois, a do PC; depois, a do celular
      await r.saveFoundLyrics(r.tracks[id]!, '[00:01.00]Celular 3');
      lrc.writeAsStringSync('[00:01.00]PC 3');
      const ask = ['lyrics:“Celular 3” 1 frase, com tempos|“PC 3” 1 frase, com tempos'];
      expect(await sync(), ask);
      expect((r.syncing.phase, now().lines.first.text, lrc.readAsStringSync()), (SyncPhase.idle, 'Celular 3', '[00:01.00]PC 3'));
      expect(await sync(null, false), ask);
      expect((now().lines.first.text, lrc.readAsStringSync(), r.pending), ('PC 3', '[00:01.00]PC 3', 0));
      expect(r.syncing.summary, contains('1 versão do PC mantida'));
      await r.saveFoundLyrics(r.tracks[id]!, '[00:01.00]Celular 4');
      lrc.writeAsStringSync('[00:01.00]PC 4');
      expect((await sync(null, true)).length, 1);
      expect((now().lines.first.text, lrc.readAsStringSync()), ('Celular 4', '[00:01.00]Celular 4'));
      expect(r.syncing.summary, contains('1 versão do celular mantida'));
      // ajuste de tempo
      await r.setLyricsShift(id, 0.5);
      lrc.writeAsStringSync('[offset:-1000]\n[00:01.00]Celular 4');
      expect(await sync(null, true), ['shift:0,5 s antes|1,0 s depois']);
      expect((lrc.readAsStringSync(), now().offset, r.lyricsShift(id)), ('[offset:+500]\n[00:01.00]Celular 4', 0.5, 0.0));
      // nome
      Future<void> onPc(String title) async {
        final c = await pc.call('rename_songs', {'names': [{'id': id, 'artist': 'A', 'title': title}]}).then((_) => true);
        expect(c, isTrue);
        await pc.settle();
      }

      await r.renameTrack(id, 'A', 'Nome do celular');
      await onPc('Nome do PC');
      expect(await sync(null, false), ['name:Nome do celular — A|Nome do PC — A']);
      expect(r.tracks[id]!.title, 'Nome do PC');
      await r.renameTrack(id, 'A', 'Um certo');
      await onPc('Outro nome');
      expect((await sync(null, true)).length, 1);
      expect((r.tracks[id]!.title, lrc.existsSync()), ('Um certo', true));
      await pc.settle();
      // letra apagada no PC: manter devolve; não manter apaga aqui
      lrc.deleteSync();
      expect(await sync((_) => true), ['celular:Um certo — A']);
      expect((lrc.readAsStringSync(), now().offset), ('[offset:+500]\n[00:01.00]Celular 4\n', 0.5));
      lrc.deleteSync();
      expect(await sync(), ['celular:Um certo — A']);
      expect((lrc.existsSync(), r.tracks[id]!.lyrics), (false, false));
      expect(await sync(), isEmpty);
      expect(r.syncing.summary, ['Já estava tudo em dia.']);
    });

    test('a ordem do celular chega ao PC sem mudar nada lá', () async {
      final list = r.playlists.firstWhere((p) => p.label == 'Do PC').id;
      final here = r.playlist(list)!.tracks, before = await pc.songs('Do PC');
      expect(((await pc.call('link_info') as Map)['orders'] as Map)[list], here);
      expect(r.orderDiffers(list), isTrue);
      final there = ((await pc.call('load') as Map)['playlists'] as List).firstWhere((p) => p['id'] == list)['tracks'];
      await pc.call('edit', {'edit': {'op': 'order', 'list': list, 'base': there, 'tracks': here}});
      await sync();
      expect((r.orderDiffers(list), r.hasOwnOrder(list), r.playlist(list)!.tracks.join()), (false, true, here.join()));
      await pc.call('undo');
      expect(await pc.songs('Do PC'), before);
      await sync();
      expect(r.orderDiffers(list), isTrue);
      await r.usePcOrder(list);
      await sync();
      expect(((await pc.call('link_info') as Map)['orders'] as Map).containsKey(list), isFalse);
      await r.setOrder(list, here);
    });

    test('pergunta antes de apagar, e o que for mantido volta', () async {
      String id(String t) => r.tracks.values.firstWhere((x) => x.title == t).id;
      final (tres, quatro, cinco, seis) = (id('Tres'), id('Quatro'), id('Cinco'), id('Seis'));
      final outra = await pc.listId('Outra'), nova = await pc.listId('Nova no PC'), minha = await pc.listId('Minha');
      await r.eraseEverywhere(r.tracks[quatro]!);
      await r.eraseEverywhere(r.tracks[cinco]!);
      await r.deletePlaylist(nova);
      await pc.call('erase', {'ids': [tres, seis]});
      await pc.call('edit', {'edit': {'op': 'delete', 'list': outra}});
      await pc.call('edit', {'edit': {'op': 'delete', 'list': minha}});
      await pc.settle();
      // desistir da pergunta não apaga nada
      void quit() => r.syncing.phase == SyncPhase.asking ? r.syncing.answer(null) : null;
      r.syncing.addListener(quit);
      await pc.click();
      await r.sync();
      r.syncing.removeListener(quit);
      expect((r.syncing.phase, r.tracks[tres] != null, file('0004 - B - Quatro.mp3')), (SyncPhase.idle, true, true));

      final asked = await sync((d) => {'Tres — B', 'Cinco — C', 'Minha', 'Nova no PC'}.contains(d.name));
      expect(asked, ['celular:Minha', 'celular:Outra', 'celular:Seis — C', 'celular:Tres — B', 'pc:Cinco — C', 'pc:Nova no PC', 'pc:Quatro — B']);
      expect(r.syncing.phase, SyncPhase.done, reason: '${r.syncing.error}');
      expect(r.syncing.summary, containsAll(['3 itens apagados', '4 itens mantidos']));
      await pc.settle();
      expect((await pc.songs()).toSet(), {'Um certo', 'Dois', 'Tres', 'Cinco', 'Sete', 'Do celular'});
      expect((await pc.lists()).toSet(), {'Favoritas', 'Do PC', 'Minha', 'Nova no PC'});
      expect((await pc.songs('Minha')).toSet(), {'Tres', 'Do celular'});
      expect((await pc.songs('Do PC')).toSet(), {'Um certo', 'Tres'});
      expect(r.everySong.map((t) => t.title).toSet(), {'Um certo', 'Dois', 'Tres', 'Cinco', 'Sete', 'Do celular'});
      expect(r.everySong.every(r.playable), isTrue);
      expect((r.tracks[tres]!.id, r.tracks[seis], r.tracks[quatro]), (tres, null, null));
      expect(await sync(), isEmpty, reason: 'não pergunta de novo');
      expect(r.syncing.summary, ['Já estava tudo em dia.']);
    });

    test('cópia que parou no meio continua; cancelar não estraga', () async {
      final t = r.tracks.values.firstWhere((x) => x.title == 'Sete');
      final f = r.cache.cacheFile(t), data = f.readAsBytesSync();
      f.deleteSync();
      File('${f.path}.dl').writeAsBytesSync(data.sublist(0, 200000));
      await sync();
      expect(f.readAsBytesSync(), data);
      for (final x in r.cache.audioDir.listSync()) {
        x.deleteSync();
      }
      var seen = 0;
      void stop() {
        if (r.syncing.step == 'send' && r.syncing.done == 2 && seen++ == 0) r.cancelSync();
      }

      r.syncing.addListener(stop);
      await pc.click();
      await r.sync();
      r.syncing.removeListener(stop);
      expect((r.syncing.phase, r.syncing.error == null || seen > 0), (SyncPhase.idle, true));
      await sync();
      expect((r.syncing.phase, r.everySong.every(r.playable)), (SyncPhase.done, true));
    });

    test('só as playlists escolhidas', () async {
      await r.cache.setOptions(mode: CacheMode.playlists, chosen: {await pc.listId('Do PC')});
      await sync();
      expect(r.cache.audioDir.listSync().length, 1, reason: 'Um certo; a Tres virou do celular ao ser mantida');
      await r.cache.setOptions(mode: CacheMode.all);
      await sync();
      expect(r.everySong.every(r.playable), isTrue);
    });

    test('quem usava a conexão antiga só lê o QR code: nada some nem é copiado de novo', () async {
      final old = dir, snapshot = File('${dir.path}/biblioteca.json').readAsStringSync();
      final cached = {for (final f in r.cache.audioDir.listSync()) f.uri.pathSegments.last: f.statSync().modified};
      await phone(secret: {'pc.token': 'x'}, prefs: {'pc.url': 'http://100.1.2.3:8765', 'cache.modo': 'auto'});
      for (final s in ['musicas', 'minhas']) {
        await Directory('${dir.path}/$s').delete(recursive: true);
        await Directory('${old.path}/$s').rename('${dir.path}/$s');
      }
      File('${dir.path}/biblioteca.json').writeAsStringSync(snapshot);
      File('${old.path}/celular.json').copySync('${dir.path}/celular.json');
      r = await Repo.open();
      expect((r.ready, r.needsPairing, r.library.length, r.cache.mode), (true, true, 6, CacheMode.all));
      expect(r.prefs.getString('pc.url'), isNull);
      await sync();
      expect(r.syncing.phase, SyncPhase.idle, reason: 'sem parear, não conversa');
      expect(await r.pair(await pc.qr(), 'Celular'), isNull);
      expect(await sync(), isEmpty);
      expect(r.syncing.phase, SyncPhase.done, reason: '${r.syncing.error}');
      expect({for (final f in r.cache.audioDir.listSync()) f.uri.pathSegments.last: f.statSync().modified}, cached);
      expect((await pc.songs()).length, 6);
    });

    test('esquecido no PC: pede o QR code, sem perder nada', () async {
      await pc.call('link_forget');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await sync();
      expect((r.syncing.phase, r.library.length), (SyncPhase.failed, 6));
      final off = r.syncing.error; // sem celular pareado, a porta do PC fecha
      expect(off, contains('PC não encontrado'));
      final q = await pc.qr(); // com o QR code na tela ela abre, e o certificado antigo é recusado
      await sync();
      expect((r.syncing.phase, r.syncing.unknown || r.syncing.error!.contains('não encontrado')), (SyncPhase.failed, true), reason: '${r.syncing.error}');
      expect(await r.pair(q, 'Celular'), isNull);
      await sync();
      expect(r.syncing.phase, SyncPhase.done, reason: '${r.syncing.error}');
    });
  }, skip: File(exe).existsSync() ? null : 'app do PC não compilado');
}
