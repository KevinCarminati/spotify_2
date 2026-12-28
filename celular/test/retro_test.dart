// Retrospectiva: as contas, a música que toca nela e as telas, com fotos em
// _testes/celular_flutter/telas/. Rodar em celular/: flutter test test/retro_test.dart
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spotify2_celular/app.dart';
import 'package:spotify2_celular/core/history.dart';
import 'package:spotify2_celular/core/models.dart';
import 'package:spotify2_celular/core/player.dart';
import 'package:spotify2_celular/core/repo.dart';
import 'package:spotify2_celular/core/year.dart';
import 'package:spotify2_celular/main.dart';

import 'fakes.dart';

const names = [
  ['Kendrick Lamar', 'Not Like Us'], ['Kendrick Lamar', 'squabble up'], ['Travis Scott', 'HYAENA'], ['Travis Scott, Playboi Carti', 'FE!N'],
  ['Future, Metro Boomin, Kendrick Lamar', 'Like That'], ['Pop Smoke', 'Dior'], ['Kanye West', 'Um nome de música bem comprido para caber'],
];

void main() {
  LiveTestWidgetsFlutterBinding.ensureInitialized().framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  late Directory dir;
  final shots = Directory('../_testes/celular_flutter/telas'), root = GlobalKey();
  final plays = <Play>[];

  setUpAll(() async {
    const fonts = 'C:/flutter/bin/cache/artifacts/material_fonts';
    Future<void> font(String family, List<String> files) async {
      final l = FontLoader(family);
      for (final f in files) {
        l.addFont(File('$fonts/$f').readAsBytes().then((b) => ByteData.sublistView(b)));
      }
      await l.load();
    }

    await font('Roboto', ['roboto-regular.ttf', 'roboto-medium.ttf', 'roboto-bold.ttf']);
    await font('sans-serif-condensed', ['robotocondensed-bold.ttf']);
    await font('MaterialIcons', ['materialicons-regular.otf']);
    await shots.create(recursive: true);
    dir = await (await Directory('../_testes/celular_flutter').create(recursive: true)).createTemp('retro_');
    PathProviderPlatform.instance = FakePaths(dir.path);
    fakeAudio();
    FlutterSecureStorage.setMockInitialValues({'pc.token': 'x'});
    SharedPreferences.setMockInitialValues({'pc.url': 'http://127.0.0.1:1'});
    await File('${dir.path}/biblioteca.json').writeAsString(jsonEncode({
      'tracks': [for (final (i, n) in names.indexed) song('t$i', n[0], n[1], cover: i.isOdd)],
      'library': [for (var i = 0; i < names.length; i++) 't$i'],
      'playlists': [{'id': 'favoritas', 'name': '', 'kind': 'favorites', 'tracks': ['t2']}],
      'synced': 1,
    }));
    for (final s in ['musicas', 'letras', 'capas']) {
      await Directory('${dir.path}/$s').create();
    }
    final r = Random(7);
    for (var i = 0; i < names.length; i++) {
      await File('${dir.path}/musicas/t$i.mp3').writeAsString('x');
      if (i.isOdd) await File('../_testes/desktop/capas/${i * 2 + 1}.jpg').copy('${dir.path}/capas/t$i');
    }
    for (var d = DateTime(2025); d.year == 2025; d = DateTime(d.year, d.month, d.day + 1)) {
      for (var n = 1 + r.nextInt(9); n > 0; n--) {
        var i = min(r.nextInt(9), r.nextInt(9)) % names.length;
        if (d.month > 5 && d.month < 9 && r.nextBool()) i = 0;
        if (i == 5 && d.month > 2 && d.month < 10) i = 1; // Dior some de março a setembro
        plays.add(Play(id: '${plays.length}', track: 't$i', at: DateTime(2025, d.month, d.day, 10 + r.nextInt(14)).millisecondsSinceEpoch / 1000,
            secs: 100 + r.nextInt(120).toDouble(), title: names[i][1], artist: names[i][0], duration: 230));
      }
    }
    await File('${dir.path}/historico.jsonl').writeAsString(plays.map((p) => '${jsonEncode(p.toJson())}\n').join());
    repo = await Repo.open();
    player = PlayerHandler(repo);
  });

  tearDownAll(() async {
    player.dispose();
    await dir.delete(recursive: true);
  });

  test('contas do ano', () {
    var n = 0;
    Play play(String track, int month, int day, {double secs = 60, int hour = 12, int year = 2027}) => Play(
        id: '${n++}', track: track, at: DateTime(year, month, day, hour).millisecondsSinceEpoch / 1000, secs: secs, title: track, artist: 'Sumiu', duration: 200);
    Track t(String id, String artist) => Track(id: id, title: id.toUpperCase(), artist: artist, ext: 'mp3');
    final tracks = {for (final x in [t('a', 'Future, Juice WRLD'), t('b', 'Drake')]) x.id: x};
    final all = [
      play('a', 12, 20, year: 2026), play('a', 1, 2, hour: 23), play('a', 1, 3, hour: 22), play('b', 2, 10, secs: 100), play('b', 2, 11, secs: 100),
      play('a', 6, 10, hour: 23), play('a', 6, 12), play('a', 12, 31, hour: 23), play('b', 1, 1, year: 2028),
    ];
    final s = YearSound.of(2027, all, tracks)!;
    expect((s.total, s.months[0], s.months[1], s.peak, s.hour), (500.0, 120.0, 200.0, 1, 12));
    expect((s.night - 240 / 500).abs() < 1e-9, true, reason: 'das 21h às 5h');
    expect([for (final x in s.songs) '${x.title}:${x.count}'].join(' '), 'A:5 B:2');
    expect([for (final a in s.artists) '${a.name}:${a.secs.round()}'].join(' '), 'Future:300 Juice WRLD:300 Drake:200');
    expect((s.artistMonths[0][5], s.artistMonths[2][1]), (120.0, 200.0));
    expect((s.first, s.weeks[0], s.weeks[51], s.weeks.length), (all[1].at, 2.0, 1.0, 52));
    expect((s.back!.song.title, s.back!.days.round(), s.back!.at, s.back!.after), ('A', 202, all[7].at, 0), reason: 'a maior pausa');
    expect(YearSound.of(2026, all, tracks), isNull, reason: 'histórico começou em dezembro');
    expect(YearSound.of(2029, all, tracks), isNull, reason: 'ano sem nada');
    final late = [play('a', 10, 1)];
    expect(YearSound.of(2027, late, tracks), isNull, reason: 'começou em outubro');
    expect(YearSound.of(2027, [play('a', 9, 30)], tracks)!.back, isNull);
  });

  test('a música da retrospectiva não entra no histórico e tudo volta ao que era', () async {
    var t = Duration.zero;
    player.meter.clock = () => t;
    final list = repo.resolve(['t1', 't2', 't3']);
    player.repeat = 1;
    await player.playList(list, 1, source: 'Rap', at: const Duration(seconds: 40));
    t += const Duration(seconds: 10);
    player.meter.tick(player.currentTrack, true);
    final before = repo.phoneSession!, heard = repo.history.pending.length;
    await player.playGuest(repo.tracks['t0']!);
    expect((player.currentTrack!.id, player.repeat, player.player.playing), ('t0', 2, true));
    t += const Duration(seconds: 8);
    player.saveSession();
    expect((repo.phoneSession!.current, repo.phoneSession!.queue.length), (before.current, 3), reason: 'fechar aqui não perde a fila');
    await player.lookAhead();
    await player.endGuest();
    expect((player.currentTrack!.id, player.items.length, player.repeat, player.source, player.player.playing), ('t2', 3, 1, 'Rap', true));
    expect(player.position.inSeconds, inInclusiveRange(39, 42));
    for (var i = 0; i < 25; i++) {
      t += const Duration(seconds: 1);
      player.meter.tick(player.currentTrack, true);
    }
    final now = player.meter.now!;
    expect((now.track, now.secs >= 34 && now.secs <= 36.5), ('t2', true), reason: 'continua a mesma vez, sem os segundos da outra: ${now.secs}');
    await player.pause();
    await player.playGuest(repo.tracks['t0']!);
    await player.endGuest();
    expect((player.currentTrack!.id, player.player.playing), ('t2', false), reason: 'estava em pausa');
    expect(repo.history.pending.length, heard);
    await player.playGuest(repo.tracks['t0']!);
    await player.playList(list, 0);
    expect((player.repeat, player.currentTrack!.id), (1, 't1'), reason: 'escolher outra música sai da retrospectiva');
    await player.endGuest();
    expect(player.currentTrack!.id, 't1');
    await player.pause();
    player.meter.done();
  });

  testWidgets('as telas', (tester) async {
    freshYear = () => 2025;
    final saved = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('app/aparelho'), (c) async {
      if (c.method != 'salvarImagem') return null;
      final png = (c.arguments as Map)['png'] as Uint8List;
      await File('${shots.path}/r-imagem.png').writeAsBytes(png);
      saved.add('${(c.arguments as Map)['nome']}');
      return true;
    });
    await tester.binding.setSurfaceSize(const Size(390, 844));
    Future<void> wait([int ms = 450]) async {
      await tester.pump();
      await tester.pump(Duration(milliseconds: ms));
      await tester.pump();
    }

    Future<void> shot(String name) async {
      final img = await (root.currentContext!.findRenderObject() as RenderRepaintBoundary).toImage(pixelRatio: 1);
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      await File('${shots.path}/$name.png').writeAsBytes(png!.buffer.asUint8List());
    }

    Future<void> next(int ms) async {
      await tester.tapAt(Offset(250, 330));
      await wait(ms);
    }

    await tester.pumpWidget(RepaintBoundary(key: root, child: const GambifyApp()));
    await wait(900);
    expect(find.textContaining('Sua retrospectiva chegou'), findsOneWidget);
    await shot('r-00-inicio');
    await player.playList(repo.resolve(['t2', 't3']), 0);
    await player.pause();
    await tester.tap(find.textContaining('Sua retrospectiva chegou'));
    await wait(600);
    expect(find.text('Falta o que você ouviu no PC'), findsOneWidget);
    await shot('r-01-aviso');
    await tester.tap(find.text('Ver agora'));
    await wait(1700);
    expect((find.text('Sua retrospectiva').evaluate().length, player.currentTrack!.id), (1, 't0'));
    await shot('r-02-capa');
    await next(2300);
    final s = YearSound.of(2025, repo.history.seen.value, repo.tracks)!;
    final min = (s.total / 60).round();
    expect(find.text('${min ~/ 1000}.${(min % 1000).toString().padLeft(3, '0')}'), findsOneWidget);
    await shot('r-03-minutos');
    await next(1700);
    expect(find.text('${s.hour}h'), findsOneWidget);
    await shot('r-04-relogio');
    await next(1200);
    await shot('r-05-palpite');
    await tester.tap(find.text('Travis Scott'));
    await wait(500);
    await shot('r-06-resposta');
    await wait(2300);
    expect(find.textContaining('Quase! Seu artista do ano'), findsOneWidget);
    await shot('r-07-artista');
    await next(4000);
    await shot('r-08-disputa');
    await next(1700);
    expect(find.textContaining('Tocou ${s.songs.first.count} vezes'), findsOneWidget);
    await shot('r-09-musica');
    await next(1200);
    await shot('r-10-cinco');
    await next(1700);
    expect(find.text('Dior'), findsOneWidget);
    await shot('r-11-esquecida');
    await tester.tap(find.byTooltip('Pausar'));
    await wait(300);
    expect(player.player.playing, false);
    await next(1700);
    expect(player.player.playing, true, reason: 'avançar continua');
    await shot('r-12-imagem');
    await tester.tap(find.text('Salvar imagem'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 600)));
    await wait(900);
    expect((saved.join(), find.text('Imagem salva na galeria.').evaluate().length), ('Retrospectiva 2025.png', 1));
    await tester.tap(find.text('Ver de novo'));
    await wait(700);
    expect(find.text('Sua retrospectiva'), findsOneWidget);
    await tester.tapAt(const Offset(40, 400)); // na primeira, voltar não faz nada
    await wait(200);
    for (final (n, size) in [('r-13-pequena', const Size(320, 568)), ('r-14-alta', const Size(412, 915))]) {
      await tester.binding.setSurfaceSize(size);
      await wait(900);
      for (var i = 0; i < 9; i++) {
        await tester.tapAt(Offset(size.width * 0.8, size.height * 0.62));
        await wait(n == 'r-13-pequena' ? 1100 : 250);
        if (n == 'r-13-pequena') await shot('$n-$i');
        if (find.textContaining('palpite').evaluate().isNotEmpty) {
          await tester.tapAt(Offset(size.width * 0.8, 100));
          await wait(200);
        }
      }
      while (find.text('Ver de novo').evaluate().isEmpty) {
        await tester.tapAt(Offset(size.width * 0.8, 100));
        await wait(200);
      }
      await tester.tap(find.text('Ver de novo'));
      await wait(300);
    }
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('Fechar'));
    await wait(900);
    expect((player.currentTrack!.id, player.items.length, player.player.playing), ('t2', 2, false), reason: 'volta ao que estava');
    await player.stop();
    freshYear = () => null;
  }, timeout: const Timeout(Duration(minutes: 3)));
}
