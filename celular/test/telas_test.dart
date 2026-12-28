// Abre o app inteiro com músicas de exemplo, usa as telas e guarda uma foto de cada uma em
// _testes/celular_flutter/telas/. Rodar em celular/: flutter test test/telas_test.dart
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spotify2_celular/app.dart';
import 'package:spotify2_celular/core/link.dart';
import 'package:spotify2_celular/core/player.dart';
import 'package:spotify2_celular/core/repo.dart';
import 'package:spotify2_celular/main.dart';
import 'package:spotify2_celular/ui/nav.dart';
import 'package:spotify2_celular/ui/player_screen.dart';
import 'package:spotify2_celular/ui/sync_sheet.dart';
import 'package:spotify2_celular/ui/widgets.dart';

import 'fakes.dart';

const names = [
  ['Future, Juice WRLD', 'Fine China'], ['Future, Juice WRLD', 'No Issue'], ['Juice WRLD', 'Lucid Dreams'],
  ['Juice WRLD', 'All Girls Are The Same'], ['Juice WRLD', 'Black & White'], ['Future, Metro Boomin, Kendrick Lamar', 'Like That'],
  ['Kendrick Lamar', 'Not Like Us'], ['Travis Scott', 'HYAENA'], ['The Weeknd, Playboi Carti', 'Timeless'],
  ['Travis Scott, Playboi Carti', 'FE!N'], ['Drake', 'FAMILY MATTERS com um nome bem comprido para cortar'],
];

void main() {
  LiveTestWidgetsFlutterBinding.ensureInitialized().framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  late Directory dir;
  final shots = Directory('../_testes/celular_flutter/telas');
  final root = GlobalKey();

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
    dir = await (await Directory('../_testes/celular_flutter').create(recursive: true)).createTemp('telas_');
    PathProviderPlatform.instance = FakePaths(dir.path);
    fakeAudio();
    FlutterSecureStorage.setMockInitialValues({'pc.token': 'x'});
    SharedPreferences.setMockInitialValues({'pc.url': 'http://127.0.0.1:1', 'cache.ouvidas': '{"t2":5,"t8":4,"t4":3}'});
    await File('${dir.path}/biblioteca.json').writeAsString(jsonEncode({
      'tracks': [
        for (final (i, n) in names.indexed)
          song('t$i', n[0], n[1], lyrics: i == 0 || i == 2, cover: i.isEven, duration: 150.0 + i * 13)
      ],
      'library': [for (var i = 0; i < names.length; i++) 't$i'],
      'playlists': [
        {'id': 'favoritas', 'name': '', 'kind': 'favorites', 'tracks': ['t2', 't6']},
        {'id': 'p1', 'name': 'Treino', 'kind': 'playlist', 'tracks': ['t5', 't6', 't7', 't0', 't3']},
        {'id': 'p2', 'name': 'Noite', 'kind': 'playlist', 'tracks': ['t8', 't2']},
      ],
      'albums': [
        {'id': 'a1', 'name': 'WRLD ON DRUGS', 'artist': 'Future, Juice WRLD', 'year': 2018, 'art': '00000000000000a1', 'songs': [{'id': 't0', 'n': 5}, {'id': 't1', 'n': 9}]},
        {'id': 'a2', 'name': 'UTOPIA', 'artist': 'Travis Scott', 'year': 2023, 'art': '00000000000000a2', 'songs': [{'id': 't7', 'n': 1}, {'id': 't9', 'n': 8}]},
        {'id': 'a3', 'name': 'Goodbye & Good Riddance', 'artist': 'Juice WRLD', 'year': 2018, 'art': null, 'songs': [{'id': 't3', 'n': 2}, {'id': 't2', 'n': 6}]},
        {'id': 'a4', 'name': 'Um álbum com o nome bem comprido para cortar', 'artist': 'Um artista com nome comprido também', 'year': 2024, 'art': '00000000000000a4', 'songs': [{'id': 't5', 'n': 6}]},
      ],
      'synced': 1,
    }));
    for (final s in ['musicas', 'letras', 'capas']) {
      await Directory('${dir.path}/$s').create();
    }
    await Directory('${dir.path}/capas_albuns').create();
    for (final i in [1, 2, 4]) {
      await File('../_testes/desktop/capas/${i * 3}.jpg').copy('${dir.path}/capas_albuns/00000000000000a$i.jpg');
    }
    for (var i = 0; i < names.length; i++) {
      if (i != 9) await File('${dir.path}/musicas/t$i.mp3').writeAsString('x');
      if (i.isEven) await File('../_testes/desktop/capas/${i * 2 + 1}.jpg').copy('${dir.path}/capas/t$i');
    }
    for (final i in [0, 2]) {
      await File('${dir.path}/letras/t$i.json').writeAsString(jsonEncode({
        'synced': true, 'offset': 0,
        'lines': [for (var k = 0; k < 30; k++) {'t': k * 5 + 1, 'text': 'Frase número ${k + 1} da letra'}],
        'translations': {
          'pt': {'name': 'Português', 'lines': [for (var k = 0; k < 30; k++) 'Tradução ${k + 1}'], 'stale': false},
          'es': {'name': 'Espanhol', 'lines': [for (var k = 0; k < 30; k++) 'Traducción ${k + 1}'], 'stale': false},
        },
      }));
    }
    // histórico inventado: este mês e o anterior
    final today = DateTime.now(), plays = <String>[];
    void heard(int song, int month, int day, int hour) => plays.add(jsonEncode({
          'id': '${plays.length}', 'track': 't$song', 'at': DateTime(today.year, today.month + month, day, hour).millisecondsSinceEpoch / 1000,
          'secs': 170.0 + song, 'title': names[song][1], 'artist': names[song][0], 'duration': 180.0, 'device': day.isEven ? 'pc' : 'phone',
        }));
    for (var d = 1; d <= 28; d++) {
      for (var i = 0; i < 2 + d * 7 % 9; i++) {
        heard(const [0, 6, 2, 0, 8, 6, 0, 3][(d + i) % 8], 0, d, 14 + i);
        if (i.isEven) heard(const [6, 6, 8, 5, 0][(d + i) % 5], -1, d, 14 + i);
      }
    }
    await File('${dir.path}/historico.jsonl').writeAsString('${plays.join('\n')}\n');
    repo = await Repo.open();
    player = PlayerHandler(repo);
  });

  tearDownAll(() async {
    player.dispose();
    await dir.delete(recursive: true);
  });

  testWidgets('usa o app inteiro', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    Future<void> wait([int ms = 450]) async {
      await tester.pump();
      await tester.pump(Duration(milliseconds: ms));
      await tester.pump();
    }

    Future<void> shot(String name) async {
      await wait();
      final img = await (root.currentContext!.findRenderObject() as RenderRepaintBoundary).toImage(pixelRatio: 1.5);
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      await File('${shots.path}/$name.png').writeAsBytes(png!.buffer.asUint8List());
    }

    Future<void> tap(Finder f) async {
      await tester.tap(f.hitTestable().first, warnIfMissed: false);
      await wait();
    }

    Finder inSheet(String s) => find.text(s).last;
    Future<void> back() async {
      await tester.binding.handlePopRoute();
      await wait();
    }

    await tester.pumpWidget(RepaintBoundary(key: root, child: const GambifyApp()));
    await wait(900);
    await shot('01-inicio');
    expect(find.text('Ouvidas recentemente'), findsOneWidget);

    // playlist: tocar, ordenar, mudar a ordem
    await tap(find.text('Treino'));
    await shot('02-playlist');
    await tap(find.text('Ordenar'));
    await shot('03-ordenar');
    await tap(inSheet('Título'));
    expect(tester.widget<TrackTile>(find.byType(TrackTile).first).track.title, 'All Girls Are The Same');
    await tap(find.text('Título'));
    await tap(inSheet('Ordem da lista'));
    await tap(find.text('Like That'));
    expect((player.current.value!.id, player.player.playing), ('t5', true));
    await tap(find.byTooltip('Opções da playlist'));
    await tap(find.text('Mudar a ordem'));
    final from = tester.getCenter(find.byIcon(Icons.drag_handle).first);
    final g = await tester.startGesture(from);
    await wait(100);
    for (var i = 0; i < 8; i++) {
      await g.moveBy(const Offset(0, 17));
      await wait(30);
    }
    await shot('04-arrastar');
    await g.up();
    await wait(500);
    await tap(find.text('Pronto'));
    expect(repo.playlist('p1')!.tracks, ['t6', 't7', 't5', 't0', 't3']);
    expect(repo.pending, 0, reason: 'a ordem não vai para o PC');
    await tap(find.byTooltip('Opções da playlist'));
    expect(find.text('Usar a ordem do PC'), findsOneWidget);
    await back();

    // escolher várias
    await tester.longPress(find.text('HYAENA'));
    await wait();
    await tap(find.text('Not Like Us'));
    await shot('05-varias');
    expect(selection.value!.ids, {'t7', 't6'});
    await tap(find.byTooltip('Tirar desta playlist'));
    expect((selection.value, repo.playlist('p1')!.tracks.length), (null, 3));
    await shot('06-desfazer');
    await tap(find.text('Desfazer'));
    expect(repo.playlist('p1')!.tracks, ['t6', 't7', 't5', 't0', 't3']);
    await tester.longPress(find.text('HYAENA'));
    await wait();
    await back(); // o voltar cancela a escolha, sem sair da tela
    expect((selection.value, find.text('HYAENA').evaluate().length), (null, 1));

    // tocar uma música achada pela busca: a fila segue com a playlist inteira
    await tap(find.byTooltip('Buscar nesta lista'));
    await tester.enterText(find.byType(TextField).hitTestable(), 'hyaena');
    await wait();
    expect(find.byType(TrackTile).hitTestable().evaluate().length, 1);
    await tap(find.byType(TrackTile));
    expect('${player.currentTrack!.id}: ${player.upcoming.map((e) => e.$2.id).join(' ')}', 't7: t5 t0 t3');
    await tap(find.byTooltip('Fechar a busca'));

    // menu da música e editar nome
    await tap(find.byTooltip('Mais opções').at(1));
    await shot('07-menu');
    await tap(find.text('Editar nome'));
    await tester.enterText(find.byType(TextField).last, ' ? ');
    await tap(find.text('Salvar'));
    expect(find.text('Digite o título da música.'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'Hyaena certa');
    await shot('08-nome');
    await tap(find.text('Salvar'));
    expect(repo.tracks['t7']!.title, 'Hyaena certa');
    await wait(3500); // o aviso some

    // player
    await player.playList(repo.resolve(['t0', 't2', 't6', 't8']), 0, source: 'Treino');
    await wait();
    await tap(find.byType(MiniPlayer));
    await shot('09-player');
    await tester.drag(find.byType(SwipeCover), const Offset(-220, 0));
    await wait();
    expect(player.current.value!.id, 't2');
    await tester.drag(find.byType(SwipeCover), const Offset(220, 0));
    await wait();
    expect(player.current.value!.id, 't0');
    await tap(find.byTooltip('Favoritar'));
    expect(repo.isFavorite('t0'), isTrue);
    await tap(find.text('Timer'));
    await shot('10-timer');
    await tap(find.text('Em 30 minutos'));
    expect(player.sleep.value, isNotNull);
    expect(find.textContaining('Até '), findsOneWidget);
    player.setSleep(null);

    // letra
    await player.seek(const Duration(seconds: 52));
    await tap(find.text('Letra'));
    await wait(900);
    await shot('11-letra');
    expect(find.text('Tradução 11'), findsOneWidget);
    await tester.drag(find.byType(SingleChildScrollView).last, const Offset(0, 200));
    await wait();
    expect(find.text('Voltar à frase atual'), findsOneWidget);
    await tap(find.text('Voltar à frase atual'));
    expect(find.text('Voltar à frase atual'), findsNothing);
    await tap(find.byTooltip('Opções da letra'));
    await tap(find.text('Adiantar 0,5 s'));
    await shot('12-letra-opcoes');
    expect(repo.lyricsShift('t0'), 0.5);
    await tap(find.text('Tradução: Português'));
    await tap(inSheet('Espanhol'));
    expect(find.text('Traducción 11'), findsOneWidget);
    await repo.saveFoundLyrics(repo.tracks['t0']!, '[00:50.00]Letra trocada');
    await wait();
    expect(find.text('Letra trocada'), findsOneWidget);
    await tap(find.byTooltip('Opções da letra'));
    await tap(find.text('Voltar à letra do PC'));
    for (var i = 0; i < 40 && find.text('Letra trocada').evaluate().isNotEmpty; i++) {
      await wait(50); // com o computador ocupado, apagar o arquivo demora
    }
    expect(find.text('Letra trocada'), findsNothing);
    await player.skipToNext(); // t2: a tela acompanha a música
    await player.skipToNext(); // t6: sem letra
    await wait();
    await shot('13-sem-letra');
    expect(find.text('Buscar letra'), findsOneWidget);
    await wait(3500);
    await back();

    // fila
    await player.playList(repo.resolve(['t0', 't2', 't6', 't8', 't4']), 0, source: 'Treino');
    await tap(find.text('Fila'));
    await shot('14-fila');
    final h = await tester.startGesture(tester.getCenter(find.byIcon(Icons.drag_handle).first));
    await wait(100);
    for (var i = 0; i < 5; i++) {
      await h.moveBy(const Offset(0, 12));
      await wait(30);
    }
    await h.up();
    await wait(500);
    expect(player.upcoming.map((e) => e.$2.id), ['t6', 't2', 't8', 't4']);
    await tap(find.byTooltip('Tirar da fila'));
    expect(player.upcoming.map((e) => e.$2.id), ['t2', 't8', 't4']);
    await tap(find.text('Desfazer'));
    expect(player.upcoming.length, 4);
    await back();

    // artista, a partir do player
    final link = tester.getTopLeft(find.byType(ArtistLinks).last);
    await tester.tapAt(link + const Offset(12, 8));
    await wait(700);
    await shot('15-artista');
    expect((find.text('Artista').evaluate().length, find.text('Canta com').evaluate().length), (1, 1));
    await tap(find.textContaining('Kendrick Lamar  '));
    expect(find.text('2 músicas · 7 min'), findsOneWidget);
    await back();
    await back();

    // busca
    await tap(find.text('Buscar'));
    await tester.enterText(find.byType(TextField).hitTestable(), 'juíce');
    await shot('16-busca');
    final hit = find.byType(TrackTile).hitTestable().first;
    final id = tester.widget<TrackTile>(hit).track.id;
    await tap(hit);
    final lib = repo.library, at = lib.indexOf(id);
    expect((player.currentTrack!.id, player.source, player.items.map((t) => t.id).join()), (id, 'Todas as músicas', repo.resolve(lib).map((t) => t.id).join()));
    expect(player.upcoming.length, player.shuffle ? player.items.length - 1 : repo.resolve(lib.sublist(at + 1)).length);
    expect(find.text('Artistas'), findsOneWidget);
    await tester.enterText(find.byType(TextField).hitTestable(), 'xyz');
    await wait();
    expect(find.textContaining('Nada encontrado'), findsOneWidget);

    // biblioteca: excluir playlist e desfazer
    await tap(find.text('Biblioteca'));
    await shot('17-biblioteca');
    await tap(find.text('Noite'));
    await tap(find.byTooltip('Opções da playlist'));
    await tap(find.text('Excluir playlist'));
    expect(repo.playlist('p2'), isNull);
    await tap(find.text('Desfazer'));
    expect(repo.playlist('p2')!.tracks, ['t8', 't2']);

    // apagar a que está tocando
    await tap(find.text('Todas as músicas'));
    await player.playList(repo.resolve(['t4', 't6']), 0, source: 'x');
    await wait();
    await tester.longPress(find.text('Black & White').first);
    await wait();
    await tap(find.byTooltip('Apagar'));
    await shot('18-apagar');
    await tap(find.text('Apagar').last);
    expect((repo.tracks['t4'], player.current.value!.id, player.player.playing), (null, 't6', true));
    await back();

    // telas menores e deitada
    await wait(3500);
    await tap(find.byType(MiniPlayer));
    for (final (n, size) in [('19-pequena', const Size(320, 568)), ('20-deitada', const Size(740, 360))]) {
      await tester.binding.setSurfaceSize(size);
      await shot(n);
    }
    await tester.binding.setSurfaceSize(const Size(320, 568));
    await back();
    await tap(find.text('Início'));
    await tap(find.text('Início')); // de novo: volta ao começo da aba
    await shot('21-inicio-pequena');
    // seu som
    await tester.binding.setSurfaceSize(const Size(390, 844));
    await tap(find.text('Seu som').hitTestable());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await wait(700);
    await shot('32-seu-som');
    expect(find.textContaining(' de música'), findsOneWidget);
    expect(find.textContaining(' que em '), findsOneWidget);
    await tester.tapAt(tester.getTopLeft(find.byType(AnimatedContainer).first) + const Offset(3, 1));
    await wait();
    expect(find.textContaining('Dia 1: '), findsOneWidget);
    await tester.drag(find.byType(ListView).last, const Offset(0, -1500));
    await shot('33-seu-som-fim');
    await tap(find.text('Criar playlist com as mais tocadas'));
    await wait(700);
    await shot('34-playlist-do-mes');
    final made = repo.playlists.last;
    expect((made.tracks.length, made.label.contains(' de ')), (5, true));
    await back();
    await tester.drag(find.byType(ListView).last, const Offset(0, 1600));
    await wait();
    await tap(find.byTooltip('Mês anterior'));
    expect(tester.widget<IconButton>(find.ancestor(of: find.byIcon(Icons.chevron_left), matching: find.byType(IconButton))).onPressed, isNull);
    await shot('35-mes-anterior');
    await back();
    await repo.deletePlaylist(made.id);
    await wait(3500);
    // listas automáticas
    await tap(find.text('Biblioteca'));
    await shot('36-automaticas');
    expect(find.text('Automáticas'), findsOneWidget);
    await tap(find.text('Mais ouvidas'));
    await wait(700);
    await shot('37-mais-ouvidas');
    expect(find.textContaining(' vezes'), findsWidgets);
    await tap(find.text('Salvar como playlist'));
    expect(find.textContaining('Mais ouvidas ('), findsOneWidget);
    await tap(find.text('Cancelar'));
    await back();
    await tap(find.text('Esquecidas'));
    await wait(700);
    await shot('38-esquecidas');
    expect(find.textContaining('Nada esquecido por enquanto'), findsOneWidget);
    await back();
    await tap(find.text('Início'));
    // sincronizar: sem parear, pede o QR code
    await tap(find.byTooltip('Sincronizar').hitTestable());
    await shot('24-conectar');
    expect(find.text('Ler QR code'), findsOneWidget);
    await back();
    repo.link = const PcLink(name: 'PC-DA-SALA', hosts: ['127.0.0.1'], port: 1, print: 'x', cert: 'x', key: 'x');
    repo.syncedAt = DateTime.now().millisecondsSinceEpoch ~/ 1000 - 5 * 86400;
    final s = repo.syncing;
    s
      ..deletions = const [Deletion('a', 'Fine China — Future, Juice WRLD', here: true), Deletion('b', 'Lucid Dreams — Juice WRLD', here: false), Deletion('p', 'Festa', playlist: true, here: false)]
      ..show(SyncPhase.asking);
    await shot('25-antes');
    await tap(find.byType(SyncButton));
    await tap(find.textContaining('Lucid Dreams — '));
    expect(find.text('Apagar 2 itens'), findsOneWidget);
    await shot('25-perguntar');
    s
      ..conflicts = [
        Conflict('a', ConflictKind.lyrics, 'Fine China — Future, Juice WRLD',
            phone: '“Primeira frase da letra nova”\n48 frases, com tempos', pc: '“Primeira frase”\n46 frases, com tempos\nEditada à mão'),
        Conflict('b', ConflictKind.name, 'HYAENA — Travis Scott', phone: 'HYAENA — Travis Scott', pc: 'Hyaena — Travis Scott feat. Alguém'),
      ]
      ..deletions = const [Deletion('a', 'Lucid Dreams — Juice WRLD', lyrics: true, here: true)]
      ..show(SyncPhase.asking);
    await shot('30-qual-manter');
    await tap(find.text('PC').first);
    Future<void> roll(double dy) async {
      await tester.drag(find.byType(SyncPanel), Offset(0, dy), warnIfMissed: false);
      await wait();
    }

    await roll(-600);
    await tap(find.text('Continuar'));
    expect(find.text('Falta escolher uma versão em 1 item.'), findsOneWidget);
    await shot('31-falta-escolher');
    await roll(900);
    await tap(find.text('Usar todas do celular'));
    expect(s.conflicts.every((c) => c.keepPhone!), isTrue);
    s
      ..step = 'send'
      ..done = 11
      ..total = 219
      ..show(SyncPhase.running);
    await shot('26-copiando');
    expect(find.text('Copiando 12 de 219 músicas'), findsOneWidget);
    s
      ..summary = const ['208 músicas novas no celular', '2 playlists atualizadas', '1 item apagado']
      ..show(SyncPhase.done);
    await shot('27-pronto');
    s
      ..error = 'PC não encontrado. Abra o app no PC e confira se os dois estão no mesmo Wi-Fi.'
      ..show(SyncPhase.failed);
    await shot('28-falhou');
    await tap(find.text('Fechar'));
    s.show(SyncPhase.idle);
    await tap(find.text('Biblioteca'));
    await shot('29-biblioteca');
    expect(find.textContaining('Sincronizado há 5 dias'), findsOneWidget);
    await tap(find.text('Álbuns'));
    await shot('40-albuns');
    expect(find.text('Com uma música só'), findsOneWidget);
    await tap(find.text('Nome'));
    expect(tester.getTopLeft(find.text('Goodbye & Good Riddance')).dx, lessThan(tester.getTopLeft(find.text('UTOPIA')).dx));
    await tap(find.text('UTOPIA'));
    await shot('41-album');
    expect(find.text('8'), findsOneWidget, reason: 'número da faixa');
    await tap(find.text('Hyaena certa'));
    expect((player.current.value!.id, player.source), ('t7', 'UTOPIA'));
    await back();
    await tester.drag(find.text('UTOPIA').first, const Offset(0, -600));
    await wait();
    await tap(find.text('Ver'));
    await shot('42-sem-album');
    await back();
    await back();
    await tap(find.text('Buscar'));
    await tester.enterText(find.byType(TextField), 'utopia');
    await shot('43-busca-album');
    expect(find.text('Hyaena certa'), findsWidgets);
    await tap(find.text('Início'));
    await tap(find.byTooltip('Configurações'));
    await shot('22-configuracoes');
    await tester.scrollUntilVisible(find.text('Nivelar o volume'), 200, scrollable: find.byType(Scrollable).last);
    await tester.drag(find.byType(Scrollable).last, const Offset(0, -200));
    await tap(find.text('Nivelar o volume'));
    await shot('39-nivelar');
    await tap(find.text('Equalizador'));
    await tap(find.text('Grave e agudo'));
    await shot('44-equalizador');
    await tester.drag(find.byType(Slider).at(2), const Offset(0, -60));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Do meu jeito'), findsOneWidget);
    expect(player.equalizer.value.bands[2], greaterThan(0));
    await shot('45-equalizador-meu');
    await back();
    await tester.drag(find.byType(Scrollable).last, const Offset(0, -1500));
    await shot('23-configuracoes-fim');
    await tester.pumpWidget(const SizedBox());
  }, timeout: const Timeout(Duration(minutes: 4)));
}
