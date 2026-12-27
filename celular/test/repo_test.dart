// Testes da biblioteca do celular (etapa 1a): mudanças nas playlists, modo só celular e
// "Esquecer o PC". Rodar em celular/: flutter test
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spotify2_celular/core/local.dart';
import 'package:spotify2_celular/core/models.dart';
import 'package:spotify2_celular/core/repo.dart';

class FakePaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  final String dir;
  FakePaths(this.dir);
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

Map<String, dynamic> trackJson(String id, String title) =>
    {'id': id, 'title': title, 'artist': 'A', 'ext': 'mp3', 'size': 10, 'duration': 100.0};

void main() {
  late Directory dir;

  setUp(() async {
    // dentro do projeto (_testes/, fora do git), nunca na pasta Temp do Windows
    final base = await Directory('../_testes/celular_flutter').create(recursive: true);
    dir = await base.createTemp('repo_');
    PathProviderPlatform.instance = FakePaths(dir.path);
  });

  tearDown(() async {
    await dir.delete(recursive: true);
  });

  test('newId no formato do PC', () {
    final id = newId();
    expect(RegExp(r'^[0-9a-f]{16}$').hasMatch(id), isTrue);
    expect(newId(), isNot(id));
  });

  test('applyChanges junta adições, tira removidas e não mexe na base', () {
    final base = [
      const Playlist(id: 'f', name: '', kind: 'favorites', tracks: ['a']),
      const Playlist(id: 'p', name: 'Rock', kind: 'playlist', tracks: ['a', 'b']),
    ];
    final out = applyChanges(base, const [
      Change('add', 'p', tracks: ['c', 'a'], at: 1), // 'a' já está: não duplica
      Change('remove', 'p', tracks: ['b'], at: 2),
      Change('rename', 'p', name: 'Rock nacional', at: 3),
      Change('create', 'n', name: 'Nova', at: 4),
      Change('add', 'n', tracks: ['x'], at: 5),
      Change('delete', 'f', at: 6), // curtidas não se apagam
      Change('add', 'sumiu', tracks: ['y'], at: 7), // playlist que não existe: ignora
    ]);
    expect(out.map((p) => p.id), ['f', 'p', 'n']);
    expect(out[1].tracks, ['a', 'c']);
    expect(out[1].name, 'Rock nacional');
    expect(out[2].tracks, ['x']);
    expect(base[1].tracks, ['a', 'b']);
    final del = applyChanges(out, const [Change('delete', 'n', at: 8)]);
    expect(del.map((p) => p.id), ['f', 'p']);
  });

  test('só celular: começa com as curtidas e guarda as mudanças', () async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final repo = await Repo.open();
    expect(repo.ready, isFalse);
    await repo.startPhoneOnly();
    expect(repo.ready && repo.phoneOnly, isTrue);
    expect(repo.favorites, isNotNull);
    final id = await repo.createPlaylist('  Treino ');
    await repo.addToPlaylist(id, ['t1']);
    await repo.toggleFavorite('t1');
    expect(repo.playlist(id)!.name, 'Treino');
    expect(repo.isFavorite('t1'), isTrue);
    expect(repo.local.changes, isEmpty); // só celular: vai direto para as playlists

    final again = await Repo.open(); // reabrir o app
    expect(again.phoneOnly, isTrue);
    expect(again.playlist(id)!.tracks, ['t1']);
    expect(again.isFavorite('t1'), isTrue);
  });

  test('com o PC: mudanças ficam guardadas e aplicadas por cima do PC', () async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'pc.url': 'http://100.1.2.3:8765', 'pc.token': 'x' * 30});
    await File('${dir.path}/biblioteca.json').writeAsString(jsonEncode({
      'tracks': [trackJson('a', 'Um'), trackJson('b', 'Dois')],
      'library': ['a', 'b'],
      'playlists': [
        {'id': 'fav', 'name': '', 'kind': 'favorites', 'tracks': <String>[]},
        {'id': 'p', 'name': 'Rock', 'kind': 'playlist', 'tracks': ['a']},
      ],
      'synced': 1,
    }));
    final repo = await Repo.open();
    // vinha da conexão antiga: a biblioteca continua e falta só ler o QR code
    expect((repo.ready, repo.connected, repo.needsPairing), (true, false, true));
    expect((repo.prefs.getString('pc.url'), repo.prefs.getString('pc.token')), (null, null));
    expect(await const FlutterSecureStorage().read(key: 'pc.token'), isNull);
    await repo.addToPlaylist('p', ['b']);
    await repo.toggleFavorite('a');
    expect(repo.playlist('p')!.tracks, ['a', 'b']);
    expect(repo.local.changes.length, 2);

    final again = await Repo.open();
    expect(again.playlist('p')!.tracks, ['a', 'b']);
    expect(again.isFavorite('a'), isTrue);
  });

  test('esquecer o PC: baixadas viram do celular, as outras saem', () async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'pc.url': 'http://100.1.2.3:8765', 'pc.token': 'x' * 30});
    await File('${dir.path}/biblioteca.json').writeAsString(jsonEncode({
      'tracks': [trackJson('a', 'Um'), trackJson('b', 'Dois'), trackJson('c', 'Três')],
      'library': ['a', 'b', 'c'],
      'playlists': [
        {'id': 'fav', 'name': '', 'kind': 'favorites', 'tracks': ['b']},
        {'id': 'p', 'name': 'Rock', 'kind': 'playlist', 'tracks': ['a', 'b', 'c']},
      ],
      'synced': 1,
    }));
    final repo = await Repo.open();
    // 'a' e 'c' baixadas (cache); 'b' não
    for (final id in ['a', 'c']) {
      await File('${repo.cache.audioDir.path}/$id.mp3').writeAsString('audio $id');
    }
    await File('${repo.cache.lyricsDir.path}/a.json').writeAsString('{}');
    await repo.addToPlaylist('fav', ['c']);
    expect(repo.notDownloaded, 1);

    await repo.forgetPc();
    expect(repo.phoneOnly && !repo.connected, isTrue);
    expect(repo.library, ['a', 'c']);
    expect(repo.playlist('p')!.tracks, ['a', 'c']);
    expect(repo.favorites!.tracks, ['c']);
    expect(repo.tracks['a']!.own, isTrue);
    expect(File('${repo.cache.ownDir.path}/a.mp3').readAsStringSync(), 'audio a');
    expect(repo.cache.has(repo.tracks['c']!), isTrue);
    expect(repo.cache.audioDir.listSync(), isEmpty); // cache vazio
    expect(File('${repo.cache.lyricsDir.path}/a.json').existsSync(), isTrue); // letra ficou
    expect(repo.local.changes, isEmpty);
    expect(repo.prefs.getString('pc.url'), isNull);
    expect(File('${dir.path}/biblioteca.json').existsSync(), isFalse);
    expect(repo.playable(repo.tracks['a']!), isTrue);

    final again = await Repo.open();
    expect(again.phoneOnly, isTrue);
    expect(again.library, ['a', 'c']);
    expect(again.playable(again.tracks['c']!), isTrue);
    // limpar o cache não apaga as músicas do celular
    await again.cache.clearAll(keep: again.tracks.keys.toSet());
    expect(again.cache.has(again.tracks['a']!), isTrue);
    expect(File('${again.cache.lyricsDir.path}/a.json').existsSync(), isTrue);
  });
}
