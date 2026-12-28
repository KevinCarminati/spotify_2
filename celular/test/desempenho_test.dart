// O que foi feito para gastar menos continua valendo: relógio parado com o app fora da tela, fila
// gravada só quando muda, capas de álbum abertas aos poucos e abas escondidas quietas.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spotify2_celular/app.dart';
import 'package:spotify2_celular/core/models.dart';
import 'package:spotify2_celular/core/player.dart';
import 'package:spotify2_celular/core/repo.dart';
import 'package:spotify2_celular/ui/albums.dart';
import 'package:spotify2_celular/ui/player_screen.dart';
import 'package:spotify2_celular/ui/tabs.dart';

import 'fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  setUp(() async {
    dir = await (await Directory('../_testes/celular_flutter').create(recursive: true)).createTemp('desempenho_');
    PathProviderPlatform.instance = FakePaths(dir.path);
    fakeAudio();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'modo': 'celular'});
  });
  tearDown(() => dir.delete(recursive: true));

  const queue = ['a', 'b', 'c'];
  Session at(double pos, {List<String> queue = queue, String current = 'b'}) =>
      Session(queue: queue, current: current, pos: pos, shuffle: true, repeat: 1, source: 'Rap', updated: 7);
  (String?, String, double, bool, int, String?, int) all(Session s) =>
      (s.current, s.queue.join(), s.pos, s.shuffle, s.repeat, s.source, s.updated);

  test('sessão: a fila só é gravada quando muda, e reabrir junta as duas partes', () async {
    final file = File('${dir.path}/fila.json');
    var r = await Repo.open();
    expect(r.phoneSession, null);
    await r.saveSession(at(10));
    final first = await file.readAsString();
    await r.saveSession(at(15));
    expect(await file.readAsString(), first, reason: 'só a posição mudou');
    expect(r.prefs.getString('sessao'), isNot(contains('queue')));
    r = await Repo.open();
    expect(all(r.phoneSession!), ('b', 'abc', 15.0, true, 1, 'Rap', 7));
    await r.saveSession(at(20));
    expect(await file.readAsString(), first, reason: 'depois de reabrir também');
    await r.saveSession(at(1, queue: ['c', 'd'], current: 'd'));
    r = await Repo.open();
    expect(all(r.phoneSession!), ('d', 'cd', 1.0, true, 1, 'Rap', 7));
    await r.clearSession();
    expect((await Repo.open()).phoneSession, null);
  });

  test('sessão: formato antigo, e app encerrado entre as duas gravações', () async {
    SharedPreferences.setMockInitialValues({'modo': 'celular', 'sessao': jsonEncode(at(33).toJson())});
    var r = await Repo.open();
    expect(all(r.phoneSession!), ('b', 'abc', 33.0, true, 1, 'Rap', 7));
    await r.saveSession(at(34));
    expect(all((await Repo.open()).phoneSession!), ('b', 'abc', 34.0, true, 1, 'Rap', 7));

    final old = r.prefs.getString('sessao')!;
    await r.saveSession(at(2, queue: ['x', 'y'], current: 'x'));
    await r.prefs.setString('sessao', old); // a fila nova foi gravada; o resto, não
    r = await Repo.open();
    expect(all(r.phoneSession!), ('x', 'xy', 2.0, true, 1, 'Rap', 7));

    await File('${dir.path}/fila.json').writeAsString('{"que');
    r = await Repo.open();
    expect(r.phoneSession, null, reason: 'arquivo estragado: abre sem música, sem erro');
    await r.saveSession(at(5));
    expect((await Repo.open()).phoneSession!.queue, queue);
  });

  // repo e player são globais e só podem ser abertos uma vez: os dois casos ficam juntos
  testWidgets('tela Álbuns aos poucos, e posição parada com o app fora da tela', (tester) async {
    await tester.runAsync(() async {
      final songs = [for (var i = 0; i < 400; i++) 's$i'];
      SharedPreferences.setMockInitialValues({'pc.antigo': true});
      await File('${dir.path}/biblioteca.json').writeAsString(jsonEncode({
        'tracks': [for (final id in songs) song(id, 'x', id)],
        'library': songs,
        'playlists': <Object>[],
        'albums': [
          for (var i = 0; i < 200; i++)
            {'id': 'al$i', 'name': 'Álbum $i', 'artist': 'x', 'songs': [{'id': 's${i * 2}', 'n': 1}, {'id': 's${i * 2 + 1}', 'n': 2}]},
        ],
        'synced': 1,
      }));
      await Directory('${dir.path}/musicas').create();
      await File('${dir.path}/musicas/s0.mp3').writeAsString('x');
      repo = await Repo.open();
      player = PlayerHandler(repo);
    });
    expect(repo.albums.length, 200);
    await tester.pumpWidget(MaterialApp(theme: buildTheme(), home: const AlbumsScreen()));
    await tester.pump();
    expect(tester.widgetList(find.byType(AlbumCover)).length, inInclusiveRange(4, 30));
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -60000));
    await tester.pump();
    expect(tester.widgetList(find.byType(AlbumCover)).length, inInclusiveRange(2, 30));
    await tester.pumpWidget(const SizedBox());

    void go(List<AppLifecycleState> l) => l.forEach(tester.binding.handleAppLifecycleStateChanged);
    await tester.runAsync(() async {
      await player.playList([repo.tracks['s0']!], 0);
      expect(player.player.playing, true);
      go([AppLifecycleState.resumed]);
      var n = 0;
      final sub = positionStream().listen((_) => n++);
      Future<int> count(int ms) async {
        n = 0;
        await Future<void>.delayed(Duration(milliseconds: ms));
        return n;
      }

      expect(await count(1100), greaterThanOrEqualTo(3));
      go([AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);
      expect(await count(700), 0);
      go([AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);
      expect(await count(50), greaterThanOrEqualTo(1), reason: 'a posição certa vem logo');
      expect(await count(1100), greaterThanOrEqualTo(3));
      await sub.cancel();
      expect(await count(500), 0);
      await player.pause();
      await Future<void>.delayed(const Duration(milliseconds: 200)); // termina de gravar a sessão
      player.dispose();
    });
  });

  testWidgets('aba escondida só se redesenha ao aparecer', (tester) async {
    final value = ValueNotifier(0), tab = ValueNotifier(0);
    final built = [0, 0];
    // como no app: a raiz de cada aba é sempre o mesmo widget
    final tabs = [
      for (final i in [0, 1])
        SeenBuilder(
            listenable: value,
            builder: (context, _) {
              built[i]++;
              return Text('$i:${value.value}');
            }),
    ];
    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: ListenableBuilder(
        listenable: tab,
        builder: (context, _) => IndexedStack(index: tab.value, children: [
          for (final i in [0, 1])
            Navigator(
              onGenerateRoute: (_) => MaterialPageRoute<void>(
                builder: (_) => tabs[i],
              ),
            ),
        ]),
      ),
    ));
    final before = [...built];
    value.value = 1;
    await tester.pump();
    value.value = 2;
    await tester.pump();
    expect((built[0] - before[0], built[1] - before[1]), (2, 0));
    tab.value = 1;
    await tester.pump();
    expect(find.text('1:2'), findsOneWidget);
    expect((built[0] - before[0], built[1] - before[1]), (2, 1));
    tab.value = 0;
    await tester.pump();
    expect((built[0] - before[0], built[1] - before[1]), (2, 1), reason: 'nada mudou: não refaz');
  });
}
