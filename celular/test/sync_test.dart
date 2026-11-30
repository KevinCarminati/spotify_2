// Etapas 2 e 3: letra achada no celular e sincronização com o PC, contra o servidor Python
// de verdade (perfil de teste em _testes/perfil_sync_dart, preparado por
// _testes/sync_dart_prep.py, porta 8797 em 127.0.0.1). Rodar em celular/: flutter test
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spotify2_celular/core/api.dart';
import 'package:spotify2_celular/core/importer.dart';
import 'package:spotify2_celular/core/lrclib.dart';
import 'package:spotify2_celular/core/repo.dart';

class FakePaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  final String dir;
  FakePaths(this.dir);
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

const python = '../.venv/Scripts/python.exe';
const port = 8797;

Future<void> waitSync(Repo r) async {
  for (var i = 0; i < 150 && (r.syncBusy || r.loading); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 200));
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

  test('só conecta a endereços do Tailscale', () async {
    expect(await Api.isTailscaleAddress('100.74.160.72:8765'), isTrue);
    expect(await Api.isTailscaleAddress('http://100.127.0.1:8765'), isTrue);
    expect(await Api.isTailscaleAddress('http://127.0.0.1:8797'), isTrue);
    expect(await Api.isTailscaleAddress('http://100.128.0.1:8765'), isFalse);
    expect(await Api.isTailscaleAddress('http://192.168.0.10:8765'), isFalse);
    expect(await Api.isTailscaleAddress('http://8.8.8.8'), isFalse);
    expect(await Api.isTailscaleAddress('http://exemplo.invalid'), isFalse);
    expect(await Api.isTailscaleAddress(''), isFalse);
  });

  group('com o servidor do PC', () {
    late Map<String, dynamic> pc;
    late Process server;
    late Directory app;
    late Api check;

    setUpAll(() async {
      final prep = await Process.run(python, ['../_testes/sync_dart_prep.py']);
      expect(prep.exitCode, 0, reason: prep.stderr.toString());
      pc = jsonDecode(prep.stdout.toString().trim().split('\n').last) as Map<String, dynamic>;
      server = await Process.start(
          python, ['organizador_musicas.py', '--servidor', '--host', '127.0.0.1', '--port', '$port'],
          workingDirectory: '..', environment: {'USERPROFILE': pc['profile'], 'HOME': pc['profile']});
      check = Api('http://127.0.0.1:$port', pc['token'] as String);
      for (var i = 0; i < 80; i++) {
        try {
          await check.getJson('/api/info');
          break;
        } catch (_) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
      }
      app = await Directory('${pc['profile']}/app').create();
      PathProviderPlatform.instance = FakePaths(app.path);
      durationOf = (_) async => 180.0;
    });

    tearDownAll(() async {
      check.close();
      server.kill();
      await server.exitCode;
    });

    test('só celular → conectar: músicas, playlists, curtidas e letra vão para o PC', () async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({'sync.wifi': false});
      final repo = await Repo.open();
      await repo.startPhoneOnly();
      final files = [
        for (final n in ['Mesma - Do PC.mp3', 'Artista Novo - Só no celular.mp3'])
          (n, () => File('${pc['phone']}/$n').openRead())
      ];
      final (res, ids) = await repo.addFiles(files);
      expect(res.added, 2);
      final same = ids[0], fresh = ids[1];
      final pl = await repo.createPlaylist('Minha');
      await repo.addToPlaylist(pl, ids);
      await repo.toggleFavorite(fresh);
      await repo.saveFoundLyrics(repo.tracks[fresh]!, '[ar:Artista Novo]\n[re:Spotify 2 - LRCLIB]\n\n[00:01.00]Oi\n');
      expect(repo.tracks[fresh]!.lyrics, isTrue);
      expect(repo.cache.lyricsNow(repo.tracks[fresh]!)!.lines.single.text, 'Oi');
      expect(repo.pendingLyrics, 1);

      final err = await repo.connect(Connection('http://127.0.0.1:$port', pc['token'] as String));
      expect(err, isNull);
      expect(repo.phoneOnly, isFalse);
      await waitSync(repo);
      expect(repo.syncNote, isNull);
      expect(repo.hasPending, isFalse);

      // a igual ao PC ficou com o ID do PC (arquivo renomeado em minhas/); a nova foi enviada
      final pcTracks = (await check.getJson('/api/tracks'))['tracks'] as List;
      final pcIds = {for (final t in pcTracks) t['id'] as String: t};
      expect(pcIds.containsKey(same), isFalse);
      final sameNow = repo.local.uploaded.firstWhere((id) => id != fresh);
      expect(pcIds.containsKey(sameNow), isTrue);
      expect(File('${app.path}/minhas/$sameNow.mp3').existsSync(), isTrue);
      expect(File('${app.path}/minhas/$same.mp3').existsSync(), isFalse);
      expect(pcIds[fresh]!['title'], 'Só no celular');
      expect(pcIds[fresh]!['lyrics'], isTrue);
      expect(File('${pc['lib']}/Artista Novo - Só no celular.mp3').existsSync(), isTrue);
      expect(File('${pc['lib']}/Artista Novo - Só no celular.lrc').readAsStringSync(), contains('[00:01.00]Oi'));
      // a letra do celular virou letra comum do cache
      expect(repo.cache.phoneLyricsFile(fresh).existsSync(), isFalse);
      expect(repo.cache.lyricsNow(repo.tracks[fresh]!)!.lines.single.text, 'Oi');

      final pls = {for (final p in (await check.getJson('/api/playlists'))['playlists'] as List) p['name']: p};
      expect(pls['Minha']['id'], pl);
      expect(pls['Minha']['tracks'], [sameNow, fresh]);
      expect(pls['Favoritas']['tracks'], [fresh]);
      expect(pls.containsKey('Do PC'), isTrue);
      // e o celular agora vê o PC + o que era dele
      expect(repo.playlists.map((p) => p.label), containsAll(['Do PC', 'Minha', 'Músicas curtidas']));
      expect(repo.playlist(pl)!.tracks, [sameNow, fresh]);
      expect(repo.library, containsAll([sameNow, fresh]));
      expect(repo.library.toSet().length, repo.library.length); // sem repetir

      // mudança feita conectado vai sozinha (depois de 2 s)
      await repo.removeFromPlaylist(pl, [sameNow]);
      expect(repo.pendingChanges, 1);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await waitSync(repo);
      expect(repo.pendingChanges, 0);
      final pls2 = {for (final p in (await check.getJson('/api/playlists'))['playlists'] as List) p['name']: p};
      expect(pls2['Minha']['tracks'], [fresh]);

      // reabrir o app: nada para enviar, tudo igual
      // a senha fica no cofre, não nas preferências
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('pc.token'), isNull);
      expect(await const FlutterSecureStorage().read(key: 'pc.token'), pc['token']);
      final again = await Repo.open();
      expect(again.connected, isTrue);
      expect(again.hasPending, isFalse);
      expect(again.playlist(pl)!.tracks, [fresh]);
      expect(again.tracks[fresh]!.own, isTrue);
    });
  });
}
