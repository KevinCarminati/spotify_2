// Interface nova (seção 38 das notas): fila, ordem, nomes, letra trocada, desfazer, artistas e
// timer. Rodar em celular/: flutter test test/interface_nova_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spotify2_celular/core/autos.dart';
import 'package:spotify2_celular/core/equalizer.dart';
import 'package:spotify2_celular/core/history.dart';
import 'package:spotify2_celular/core/models.dart';
import 'package:spotify2_celular/core/month.dart';
import 'package:spotify2_celular/core/player.dart';
import 'package:spotify2_celular/core/repo.dart';
import 'package:spotify2_celular/core/text.dart';
import 'package:spotify2_celular/core/tint.dart';

import 'fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late FakeAudio audio;

  setUp(() async {
    dir = await (await Directory('../_testes/celular_flutter').create(recursive: true)).createTemp('nova_');
    PathProviderPlatform.instance = FakePaths(dir.path);
    audio = fakeAudio();
  });
  tearDown(() => dir.delete(recursive: true));

  /// Conectado a um PC que não responde, com 6 músicas (a-f) baixadas e duas listas.
  Future<Repo> open({bool fresh = true}) async {
    if (fresh) {
      FlutterSecureStorage.setMockInitialValues({'pc.token': 'x'});
      SharedPreferences.setMockInitialValues({'pc.url': 'http://127.0.0.1:1'});
      await File('${dir.path}/biblioteca.json').writeAsString(jsonEncode({
        'tracks': [for (final id in 'abcdef'.split('')) song(id, 'Future, Juice WRLD', 'T$id', lyrics: id == 'a')],
        'library': 'abcdef'.split(''),
        'playlists': [
          {'id': 'favoritas', 'name': '', 'kind': 'favorites', 'tracks': ['c']},
          {'id': 'p', 'name': 'Rap', 'kind': 'playlist', 'tracks': 'abcde'.split('')},
        ],
        'synced': 1,
      }));
      for (final s in ['musicas', 'letras']) {
        await Directory('${dir.path}/$s').create();
      }
      for (final id in 'abcdef'.split('')) {
        await File('${dir.path}/musicas/$id.mp3').writeAsString('x');
      }
      await File('${dir.path}/letras/a.json').writeAsString(jsonEncode({
        'synced': true, 'offset': 0, 'lines': [{'t': 1, 'text': 'do pc'}], 'translations': {},
      }));
    }
    return Repo.open();
  }

  String ids(Repo r, String list) => r.playlist(list)!.tracks.join();

  test('artistas e nomes', () {
    expect(artistsOf('Future, Juice WRLD'), ['Future', 'Juice WRLD']);
    expect(artistsOf('Drake feat. Future; Ye'), ['Drake', 'Future', 'Ye']);
    expect(artistsOf('Tyler, The Creator, A\$AP Rocky'), ['Tyler, The Creator', 'A\$AP Rocky']);
    expect(artistsOf('Jorge & Mateus'), ['Jorge & Mateus']);
    expect(artistsOf(''), isEmpty);
    expect(splitArtists('A ft. B').map((e) => e.$1 + e.$2).join(), 'A ft. B');
    expect(fold('ÁÉçÃo'), 'aecao');
    final ok = cleanName(' Playboi  Carti ', '20:24?');
    expect((ok.artist, ok.title, ok.error), ('Playboi Carti', '2024', null));
    for (final (a, t) in [('A', ' ?'), ('A - B', 'C'), ('', '20 - Min'), ('', 'A - B'), ('A', 'x' * 200)]) {
      expect(cleanName(a, t).error, isNotNull, reason: '$a|$t');
    }
  });

  test('ordem feita no celular não é mudança para o PC', () async {
    var r = await open();
    await r.setOrder('p', 'edcba'.split(''));
    expect((ids(r, 'p'), r.pending, r.orderDiffers('p')), ('edcba', 0, true));
    await r.setOrder('p', 'abcde'.split(''));
    expect(r.orderDiffers('p'), isFalse, reason: 'igual à do PC: a opção não aparece');
    await r.setOrder('p', 'edcba'.split(''));
    await r.addToPlaylist('p', ['f']); // música nova: no fim
    await r.removeFromPlaylist('p', ['c']);
    expect(ids(r, 'p'), 'edbaf');
    r = await open(fresh: false);
    expect((ids(r, 'p'), r.hasOwnOrder('p')), ('edbaf', true));
    await r.usePcOrder('p');
    expect((ids(r, 'p'), r.pending), ('abdef', 2));
  });

  test('desfazer tirar e excluir', () async {
    final r = await open();
    var undo = await r.removeFromPlaylist('p', ['b', 'd']);
    expect(ids(r, 'p'), 'ace');
    await undo();
    expect((ids(r, 'p'), r.pending), ('abcde', 0));
    undo = await r.deletePlaylist('p');
    expect(r.playlist('p'), isNull);
    r.local.changes = []; // já foi enviada ao PC
    await undo();
    expect(r.local.changes.map((c) => c.op), ['create', 'add']);
    expect(r.local.changes.last.tracks.join(), 'abcde');
  });

  test('desfazer no modo só celular volta para o mesmo lugar', () async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final r = await Repo.open();
    await r.startPhoneOnly();
    final x = await r.createPlaylist('X'), y = await r.createPlaylist('Y');
    final undo = await r.deletePlaylist(x);
    expect(r.userPlaylists.map((p) => p.id), [y]);
    await undo();
    expect(r.userPlaylists.map((p) => p.id), [x, y]);
  });

  test('nome corrigido vale nas listas, na busca do artista e ao reabrir', () async {
    var r = await open();
    await r.renameTrack('a', 'Juice WRLD', 'Certo');
    expect((r.tracks['a']!.title, r.pending), ('Certo', 1));
    expect(r.songsOf('future').join(), 'bcdef');
    expect(r.songsOf('juice wrld').join(), 'abcdef');
    r = await open(fresh: false);
    expect(r.tracks['a']!.artist, 'Juice WRLD');
  });

  test('trocar a letra, desfazer, ajustar o tempo e voltar à do PC', () async {
    var r = await open();
    String text() => r.cache.lyricsNow(r.tracks['a']!)!.lines.first.text;
    expect(text(), 'do pc');
    var undo = await r.saveFoundLyrics(r.tracks['a']!, '[00:02.00]nova');
    expect((text(), r.lyricsReplaced('a'), r.pending), ('nova', true, 1));
    await r.setLyricsShift('a', 0.5);
    undo = await r.saveFoundLyrics(r.tracks['a']!, '[00:02.00]outra');
    expect((text(), r.lyricsShift('a')), ('outra', 0.0), reason: 'o ajuste era da letra antiga');
    await undo();
    expect((text(), r.lyricsShift('a')), ('nova', 0.5));
    r = await open(fresh: false);
    expect((text(), r.lyricsShift('a')), ('nova', 0.5));
    await r.usePcLyrics('a');
    expect((text(), r.lyricsReplaced('a')), ('do pc', false));
    await r.saveFoundLyrics(r.tracks['b']!, '[00:02.00]primeira'); // não tinha: vai para o PC normalmente
    expect((r.lyricsReplaced('b'), r.pending), (false, 1));
  });

  test('fila: tocar a seguir, tirar, mover, apagar e timer', () async {
    final r = await open();
    final p = PlayerHandler(r);
    String q() => [p.currentTrack!.id, '|', for (final (_, t) in p.upcoming) t.id].join();
    List<dynamic> t(String s) => r.resolve(s.split(''));
    await p.playList(t('abcd').cast(), 0);
    expect((q(), p.player.playing), ('a|bcd', true));
    await p.playNext(t('e').cast());
    await p.playNext(t('f').cast());
    expect(q(), 'a|efbcd');
    final undo = p.removeFromQueue(1);
    expect(q(), 'a|fbcd');
    undo();
    expect(q(), 'a|efbcd');
    p.moveInQueue(p.upcoming.last.$1, p.upcoming.first.$1);
    expect(q(), 'a|defbc');
    await p.skipToNext();
    expect(q(), 'd|efbc');
    await p.forget({'d', 'f'}); // a atual saiu: toca a próxima
    expect((q(), p.player.playing), ('e|bc', true));
    p.toggleShuffle();
    await p.playNext(t('f').cast());
    expect(q().substring(0, 3), 'e|f');
    p.toggleShuffle();
    expect(p.items.map((x) => x.id).toSet(), 'aebcf'.split('').toSet());

    await r.renameTrack('e', 'X', 'Nome novo');
    p.renamed(r.tracks['e']!);
    expect((p.current.value!.title, p.mediaItem.value!.title), ('Nome novo', 'Nome novo'));

    p.setSleep(PlayerHandler.sleepAtEnd);
    audio.last!.finish();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect((p.player.playing, p.currentTrack!.id, p.sleep.value), (false, 'e', null));
    await p.play();
    p.setSleep(DateTime.now().add(const Duration(milliseconds: 80)));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect((p.player.playing, p.sleep.value), (false, null));

    await p.forget('abcdef'.split('').toSet());
    expect((p.currentTrack, p.current.value, r.phoneSession), (null, null, null));
    p.dispose();
  });

  test('troca sem pausa: a próxima entra na lista do tocador antes do fim', () async {
    final r = await open();
    final p = PlayerHandler(r);
    String q() => [p.currentTrack!.id, '|', for (final (_, t) in p.upcoming) t.id].join();
    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 60));
    List<Track> t(String s) => r.resolve(s.split(''));
    Future<void> nearEnd() async {
      await p.seek(const Duration(minutes: 2, seconds: 50));
      await settle();
    }

    await p.playList(t('abcd'), 0);
    final fake = audio.last!;
    await p.lookAhead();
    expect(fake.count, 1, reason: 'longe do fim');
    await nearEnd();
    expect(fake.count, 2);
    await p.playNext(t('e')); // a fila mudou no último instante
    await settle();
    expect((fake.count, q()), (2, 'a|ebcd'));
    fake.finish();
    await settle();
    expect((q(), p.current.value!.id, p.mediaItem.value!.id, p.player.playing, p.position.inSeconds), ('e|bcd', 'e', 'e', true, 0));
    await p.playNext(t('f')); // depois da emenda, "tocar a seguir" continua certo
    expect(q(), 'e|fbcd');
    await nearEnd();
    p.cycleRepeat();
    p.cycleRepeat(); // repetir esta
    await settle();
    fake.finish();
    await settle();
    expect((q(), p.position.inSeconds), ('e|fbcd', 0));
    p.cycleRepeat();
    await nearEnd();
    p.setSleep(PlayerHandler.sleepAtEnd); // parar no fim: nada pode emendar
    await settle();
    fake.finish();
    await settle();
    expect((p.currentTrack!.id, p.player.playing), ('e', false));
    await p.playList(t('ab'), 1);
    await nearEnd();
    expect(fake.count, 1, reason: 'a última da fila não tem próxima');
    p.dispose();
  });

  test('volume nivelado: só abaixa, troca junto com a música e desligar volta ao de antes', () async {
    var r = await open();
    final json = jsonDecode(await File('${dir.path}/biblioteca.json').readAsString()) as Map<String, dynamic>;
    for (final t in json['tracks'] as List) {
      t['lufs'] = {'a': -8.0, 'b': -20.0, 'c': -11.0}[t['id']];
    }
    await File('${dir.path}/biblioteca.json').writeAsString(jsonEncode(json));
    r = await open(fresh: false);
    expect((r.leveling, r.tracks['a']!.lufs, r.tracks['d']!.lufs), (false, -8.0, null), reason: 'vem desligado');
    final p = PlayerHandler(r);
    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 60));
    await p.playList(r.resolve('abcd'.split('')), 0);
    final fake = audio.last!;
    expect(fake.volume, 1.0);
    await r.setLeveling(true);
    await p.applyLevel();
    expect(fake.volume, closeTo(0.501, 0.001), reason: '6 dB a menos, já nesta música');
    await p.seek(const Duration(minutes: 2, seconds: 50));
    await settle();
    fake.finish();
    await settle();
    expect((p.currentTrack!.id, fake.volume), ('b', 1.0), reason: 'emendou numa baixa: fica como é');
    await p.skipToNext();
    expect(fake.volume, closeTo(0.708, 0.001));
    await p.skipToNext();
    expect((p.currentTrack!.id, fake.volume), ('d', 1.0), reason: 'sem medida, toca como antes');
    await p.skipToPrevious();
    await r.setLeveling(false);
    await p.applyLevel();
    expect((p.currentTrack!.id, fake.volume), ('c', 1.0));
    await r.forgetPc();
    r = await open(fresh: false);
    expect(r.tracks['a']!.lufs, -8.0, reason: 'a medida fica ao esquecer o PC');
    p.dispose();
  });

  test('equalizador: vem desligado, vale nas faixas do aparelho, volta ao original e lembra', () async {
    final r = await open();
    var p = PlayerHandler(r);
    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 60));
    await p.playList(r.resolve('ab'.split('')), 0);
    await settle();
    var fake = audio.last!;
    expect((p.equalizer.value.on, fake.equalizer, fake.volume), (false, false, 1.0));
    await p.setEqualizer(p.equalizer.value.pick('Mais grave'));
    expect((fake.equalizer, fake.gains.first, fake.gains.last), (true, 5.0, 0.0));
    expect(fake.gains[1], inExclusiveRange(-1.5, 5.0), reason: '125 Hz fica entre 60 e 250');
    expect(fake.volume, closeTo(0.562, 0.001), reason: '5 dB de folga para não distorcer');
    await p.setEqualizer(p.equalizer.value.move(4, 12), keep: false);
    expect(fake.gains.last, 10, reason: 'o máximo deste aparelho');
    await p.setEqualizer(p.equalizer.value);
    final mine = p.equalizer.value.bands;
    await p.setEqualizer(p.equalizer.value.pick('Normal'));
    expect((fake.gains.every((g) => g == 0), fake.volume), (true, 1.0), reason: 'como foi gravado');
    await p.setEqualizer(p.equalizer.value.pick(null));
    expect(p.equalizer.value.bands, mine, reason: '"Do meu jeito" volta');
    await p.setEqualizer(p.equalizer.value.turn(false));
    expect((fake.equalizer, fake.gains.every((g) => g == 0), fake.volume), (false, true, 1.0));
    await p.setEqualizer(p.equalizer.value.turn(true));
    p.dispose();

    p = PlayerHandler(await open(fresh: false)); // reabriu o app
    expect((p.equalizer.value.on, p.equalizer.value.preset, p.equalizer.value.bands.join()), (true, null, mine.join()));
    await p.playList(r.resolve(['a']), 0);
    await settle();
    fake = audio.last!;
    expect((fake.equalizer, fake.gains.first, fake.gains.last), (true, 5.0, 10.0), reason: 'vale já na primeira música');
    p.dispose();
    await r.prefs.setString('equalizador', '{"ligado":true,"ajuste":"Que não existe"}');
    expect((Equalizer.read(r.prefs).on, Equalizer.read(r.prefs).bands), (false, Equalizer.flat));
  });

  test('álbuns: capa só onde falta, resto intacto ao esquecer o PC', () async {
    var r = await open();
    final file = File('${dir.path}/biblioteca.json'), json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    (json['tracks'] as List)[1]['cover'] = true; // a "b" tem capa própria
    const art = '00112233445566aa';
    json['albums'] = [
      {'id': 'x', 'name': 'Disco', 'artist': 'Future', 'year': 2020, 'art': art, 'songs': [{'id': 'b', 'n': 1}, {'id': 'a', 'n': null}, {'id': 'sumiu', 'n': 3}]},
      {'id': 'y', 'name': 'Sem nada', 'artist': 'Z', 'year': null, 'art': '../../fora', 'songs': [{'id': 'nada', 'n': 1}]},
      {'id': 'z', 'name': 'Outro', 'artist': 'Z', 'year': null, 'art': '../../fora', 'songs': [{'id': 'c', 'n': 1}, {'id': 'a', 'n': 1}]},
    ];
    await file.writeAsString(jsonEncode(json));
    r = await open(fresh: false);
    expect([for (final a in r.albums) '${a.name}:${a.ids.join()}:${a.art}'], ['Disco:ba:$art', 'Outro:c:null'], reason: 'uma música só em um álbum; endereço estranho não vira arquivo');
    expect((r.tracks['a']!.art, r.tracks['b']!.art, r.loose.map((t) => t.id).join()), (art, null, 'def'));
    await r.cache.saveArt(art, [1]);
    await r.cache.saveArt('ffffffffffffffff', [1]);
    await r.cache.cleanArts(r.wantedArts);
    expect((r.cache.cover(r.tracks['a']!)!.path, r.cache.artFile('ffffffffffffffff').existsSync()), (r.cache.artFile(art).path, false));
    await r.renameTrack('a', 'Future', 'Outro nome');
    expect(r.tracks['a']!.art, art);
    await r.forgetPc();
    r = await open(fresh: false);
    expect((r.phoneOnly, r.albums.length, r.albums.first.year, r.cache.cover(r.tracks['a']!) != null), (true, 2, 2020, true));
  });

  test('histórico: conta depois de 30 s ouvidos, sem as pausas', () {
    var t = Duration.zero;
    final m = Meter()..clock = () => t;
    void play(Track s, int secs) {
      m.tick(s, true);
      for (var i = 0; i < secs; i++) {
        t += const Duration(seconds: 1);
        m.tick(s, true);
      }
    }

    const a = Track(id: 'a', title: 'T', artist: 'A', ext: 'mp3', duration: 200), b = Track(id: 'b', title: 'Curta', artist: '', ext: 'mp3', duration: 10);
    play(a, 29);
    expect(m.now, isNull);
    m.tick(a, false); // pausa de uma hora
    t += const Duration(hours: 1);
    play(a, 1);
    expect((m.now!.secs, m.now!.title, m.now!.device), (30.0, 'T', 'phone'));
    final id = m.now!.id;
    t += const Duration(hours: 5); // o Android congelou o app
    m.tick(a, true);
    expect((m.now!.id, m.now!.secs), (id, 42.0));
    expect((m.done()!.id, m.done()), (id, null));
    play(b, 8);
    expect(m.done()!.secs, 8.0, reason: 'música curta, quase inteira');
    play(a, 5);
    expect(m.done(), isNull, reason: 'pulada no começo');
  });

  test('listas automáticas', () {
    final now = DateTime(2027, 8, 15, 12);
    var n = 0;
    Play play(String track, int daysAgo, {String title = 'x', double secs = 60}) => Play(
        id: '${n++}', track: track, at: now.subtract(Duration(days: daysAgo)).millisecondsSinceEpoch / 1000, secs: secs, title: title, artist: 'A', duration: 200);
    Track t(String id, {bool missing = false}) => Track(id: id, title: id.toUpperCase(), artist: 'A', ext: 'mp3', missing: missing);
    final songs = [t('novissima'), t('b'), t('c'), t('d'), t('e'), t('f'), t('sumida', missing: true), t('velha')];
    final a = AutoLists([
      for (var i = 0; i < 4; i++) play('b', 3),
      play('c', 29), play('c', 40), play('c', 40), // 1 vez nos 30 dias
      play('antigo', 2, title: 'D'), play('d', 5), // mudou de ID: soma
      for (var i = 0; i < 3; i++) play('e', 200 - i * 40), // a última há 120 dias
      play('f', 150), play('f', 150), // só 2 vezes: não era das mais ouvidas
      play('nao-existe', 1), play('sumida', 1),
    ], songs, now: now);
    String show(AutoKind k) => a.ids[k]!.map((id) => '$id${a.notes[k] == null ? '' : ' ${a.notes[k]![id]}'}').join(', ');
    expect(show(AutoKind.top), 'b 4 vezes, d 2 vezes, c 1 vez');
    expect(show(AutoKind.fresh), 'velha, novissima');
    expect(show(AutoKind.old), 'e há 4 meses');
    expect(a.empty(AutoKind.old, now: now), 'Nada esquecido por enquanto.');
    final first = AutoLists([Play(id: '1', track: 'b', at: DateTime(2026, 12, 28).millisecondsSinceEpoch / 1000, secs: 40, title: '', artist: '', duration: 0)], songs, now: DateTime(2026, 12, 29));
    expect(first.empty(AutoKind.old, now: DateTime(2026, 12, 29)), endsWith('em março de 2027.'));
  });

  test('seu som: contas do mês', () {
    var n = 0;
    Play play(String track, int month, int day, {double secs = 60, String title = 'Sumiu', String artist = 'Antigo', int hour = 12}) => Play(
        id: '${n++}', track: track, at: DateTime(2027, month, day, hour).millisecondsSinceEpoch / 1000, secs: secs, title: title, artist: artist, duration: 200);
    Track t(String id, String title, String artist) => Track(id: id, title: title, artist: artist, ext: 'mp3');
    final tracks = {for (final x in [t('a', 'A', 'Future, Juice WRLD'), t('b', 'B', 'juice wrld'), t('c', 'C', 'Drake')]) x.id: x};
    final all = [
      play('a', 1, 5),
      play('c', 4, 3), play('c', 4, 4), play('a', 4, 9),
      play('a', 5, 1, hour: 23), play('a', 5, 2, hour: 23), play('b', 5, 3, secs: 200, hour: 23), play('c', 5, 9),
      play('x', 5, 20), play('velho', 5, 21, title: 'A', artist: 'Future, Juice WRLD'),
      play('a', 6, 1),
    ];
    final s = MonthSound(DateTime(2027, 5, 17), all, tracks);
    expect([for (final x in s.songs) '${x.title}:${x.count}'].join(' '), 'A:3 B:1 Sumiu:1 C:1', reason: 'a que mudou de ID se junta pelo nome');
    expect([for (final a in s.artists) '${a.key}:${a.secs.round()}'].join(' '), 'juice wrld:380 future:180 antigo:60 drake:60');
    expect((s.total, s.previous, s.best, s.streak, s.hour, s.days.length), (500.0, 180.0, 2, 3, 23, 31));
    expect((s.artists.first.song.title, s.stays, s.met?.title), ('A', false, 'B'));
    expect((s.artistMove(0)!.$1, s.artistMove(3)!.$1, s.artistMove(2)!.$1), ('subiu 2', 'caiu 3', 'novo no mês'));
    final jan = MonthSound(DateTime(2027), all, tracks);
    expect((jan.previous, jan.artistMove(0), jan.met), (null, null, null), reason: 'sem mês anterior, não compara');
    expect((MonthSound(DateTime(2027, 8), all, tracks).songs.isEmpty, listened(3900), listened(3600), listened(125)), (true, '1 h 05', '1 h', '2 min'));
  });

  test('histórico: sobrevive a reabrir, a linha cortada e à troca de ID', () async {
    var r = await open();
    Play play(String id, String track) => Play(id: id, track: track, at: 1.8e9, secs: 40, title: 'T', artist: 'A', duration: 200);
    await r.history.add(play('1', 'x'));
    await r.history.add(play('1', 'x'));
    r.history.keep(play('2', 'y'));
    final f = File('${dir.path}/historico_novo.jsonl');
    f.writeAsStringSync('{"id":"cort', mode: FileMode.append);
    r = await open(fresh: false);
    expect([for (final p in await r.history.all()) p.id], ['1', '2'], reason: 'a que tocava quando o app fechou também entra');
    await r.history.remap('x', 'z');
    await r.history.add(play('3', 'x'));
    r = await open(fresh: false);
    expect([for (final p in await r.history.all()) p.track], ['z', 'y', 'z']);
  });

  test('cor da capa parecida com a do PC', () async {
    final c = await coverTint(File('../_testes/desktop/capas/1.jpg'));
    expect(c, isNotNull);
    expect(c!.r, greaterThan(c.b));
    expect(await coverTint(File('${dir.path}/nada')), isNull);
  });
}
