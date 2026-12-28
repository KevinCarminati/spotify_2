// Testes de "Adicionar músicas" (etapa 1b): nome do arquivo, impressão digital igual à do PC,
// cópia pelo seletor e pasta vigiada. Rodar em celular/: flutter test
// A referência da impressão digital (fp_pc.json) é gerada pelo código do PC
// (spotify2/biblioteca.py fingerprint) em _testes/celular_flutter/.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spotify2_celular/core/importer.dart';
import 'package:spotify2_celular/core/repo.dart';

class FakePaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  final String dir;
  FakePaths(this.dir);
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

const testRoot = '../_testes/celular_flutter';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUp(() async {
    durationOf = (_) async => 180.0;
    dir = await Directory(testRoot).createTemp('imp_');
    PathProviderPlatform.instance = FakePaths('${dir.path}/app');
    await Directory('${dir.path}/app').create();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'modo': 'celular'});
  });

  tearDown(() async => dir.delete(recursive: true));

  test('nome do arquivo como no PC', () {
    expect(parseName('0001 - Artista - Música.mp3'), ('0001', 'Música', 'Artista'));
    expect(parseName('Artista - Música - Ao vivo.flac'), (null, 'Música - Ao vivo', 'Artista'));
    expect(parseName('12-Só título.ogg'), ('12', 'Só título', ''));
    expect(parseName('sem extensao'), (null, 'sem extensao', ''));
    expect(extOf('a.MP3'), 'mp3');
  });

  test('impressão digital igual à do PC', () async {
    final ref = jsonDecode(File('$testRoot/fp_pc.json').readAsStringSync()) as Map<String, dynamic>;
    for (final name in ['grande.mp3', 'pequeno.mp3']) {
      final (size, hash) = await fingerprint(File('$testRoot/$name'));
      expect([size, hash], ref[name], reason: name);
    }
  });

  Stream<List<int>> Function() bytes(List<int> b) => () => Stream.value(b);

  /// Arquivo falso de [n] bytes com a assinatura do formato no começo.
  List<int> audio(String ext, int n, int fill) {
    final sig = {'mp3': 'ID3', 'flac': 'fLaC', 'ogg': 'OggS', 'm4a': '\x00\x00\x00\x20ftypM4A '}[ext]!.codeUnits;
    return [...sig, ...List.filled(n - sig.length, fill)];
  }

  test('M4A: entra pelo conteúdo, não pelo nome', () async {
    final repo = await Repo.open();
    await repo.startPhoneOnly();
    final (r, ids) = await repo.addFiles([
      ('0001 - A - Um.m4a', bytes(audio('m4a', 40000, 1))),
      ('Falsa.m4a', bytes(audio('mp3', 30000, 2))),
      ('Curta.m4a', bytes([0, 0, 0])),
    ]);
    expect((r.added, r.failed, repo.tracks[ids.single]!.ext), (1, 2, 'm4a'));
  });

  test('escolher arquivos: copia, não repete e recusa formato errado', () async {
    final repo = await Repo.open();
    await repo.startPhoneOnly();
    final (r1, ids) = await repo.addFiles([
      ('0003 - Banda - Um.mp3', bytes(audio('mp3', 40000, 1))),
      ('Dois.flac', bytes(audio('flac', 30000, 2))),
      ('Falsa.mp3', bytes(List.filled(30000, 3))), // só o nome de música
      ('capa.jpg', bytes([1, 2, 3])),
    ]);
    expect((r1.added, r1.failed, r1.repeated), (2, 2, 0));
    final t = repo.tracks[ids[0]]!;
    expect((t.title, t.artist, t.number, t.ext, t.own, t.path), ('Um', 'Banda', '0003', 'mp3', true, null));
    expect(t.fpSize, 40000);
    expect(t.duration, 180.0);
    expect(repo.cache.has(t), isTrue);
    expect(repo.library, ids);
    expect(repo.cache.ownDir.listSync().length, 2); // sem .tmp sobrando
    // a mesma música de novo (outro nome): não entra
    final (r2, _) = await repo.addFiles([('outro nome.mp3', bytes(audio('mp3', 40000, 1)))]);
    expect((r2.added, r2.repeated), (0, 1));
    expect(repo.cache.ownDir.listSync().length, 2);
    // continua depois de reabrir
    final again = await Repo.open();
    expect(again.library, ids);
    expect(again.playable(again.tracks[ids[1]]!), isTrue);
  });

  test('pasta vigiada: novas, renomeada, sumida e de volta', () async {
    final music = await Directory('${dir.path}/Music/sub').create(recursive: true);
    File('${dir.path}/Music/A - Um.mp3').writeAsBytesSync(audio('mp3', 20000, 5));
    File('${music.path}/Dois.ogg').writeAsBytesSync(audio('ogg', 21000, 6));
    File('${music.path}/Falsa.ogg').writeAsBytesSync(List.filled(21000, 7));
    File('${dir.path}/Music/nota.txt').writeAsStringSync('x');
    final repo = await Repo.open();
    await repo.startPhoneOnly();
    await repo.setWatchedFolder('${dir.path}/Music');

    var r = (await repo.scanFolder())!;
    expect((r.added, r.failed), (2, 1)); // Falsa.ogg não é música
    expect(repo.library.length, 2);
    final um = repo.tracks.values.firstWhere((t) => t.title == 'Um');
    expect((um.artist, um.own, um.path!.endsWith('A - Um.mp3')), ('A', false, true));
    expect(repo.cache.ownDir.listSync(), isEmpty); // não copia
    await repo.addToPlaylist(repo.favorites!.id, [um.id]);

    r = (await repo.scanFolder())!; // nada mudou
    expect((r.added, r.moved, r.gone), (0, 0, 0));

    // renomeado: mesma música (mesmo ID), continua nas curtidas
    File(um.path!).renameSync('${dir.path}/Music/A - Um (nova).mp3');
    r = (await repo.scanFolder())!;
    expect((r.added, r.moved, r.gone), (0, 1, 0));
    expect(repo.tracks[um.id]!.path!.endsWith('Um (nova).mp3'), isTrue);
    expect(repo.isFavorite(um.id), isTrue);

    // apagado: sai da biblioteca, fica nas curtidas sem tocar
    final kept = File(repo.tracks[um.id]!.path!).readAsBytesSync();
    File(repo.tracks[um.id]!.path!).deleteSync();
    r = (await repo.scanFolder())!;
    expect(r.gone, 1);
    expect(repo.library.contains(um.id), isFalse);
    expect(repo.isFavorite(um.id), isTrue);
    expect(repo.playable(repo.tracks[um.id]!), isFalse);

    // voltou (em outra subpasta): reconhecida, volta para a biblioteca
    File('${music.path}/Um.mp3').writeAsBytesSync(kept);
    r = (await repo.scanFolder())!;
    expect((r.added, r.moved), (0, 1));
    expect(repo.library.contains(um.id), isTrue);
    expect(repo.playable(repo.tracks[um.id]!), isTrue);
  });
}
