import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'models.dart';

/// ID novo no mesmo formato do PC (`secrets.token_hex(8)`: 16 letras hexadecimais).
String newId() {
  final r = Random.secure();
  return [for (var i = 0; i < 8; i++) r.nextInt(256).toRadixString(16).padLeft(2, '0')].join();
}

int nowSec() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

/// Uma mudança feita no celular nas playlists/favoritas.
///
/// Conectado ao PC, as mudanças ficam guardadas e são aplicadas por cima do que vem do PC a
/// cada atualização (assim nada se perde). Na sincronização (etapa 3) elas vão para o PC,
/// e é isso que "junta" as playlists: adições dos dois lados ficam, o que foi tirado sai.
/// Tipos: create (id, name), rename (id, name), delete (id), add (id, tracks), remove (id, track).
class Change {
  final String op;
  final String list; // ID da playlist
  final String? name;
  final List<String> tracks;
  final int at;

  const Change(this.op, this.list, {this.name, this.tracks = const [], required this.at});

  factory Change.fromJson(Map<String, dynamic> j) => Change(
        j['op'] as String,
        j['list'] as String,
        name: j['name'] as String?,
        tracks: [for (final t in (j['tracks'] as List? ?? const [])) t.toString()],
        at: (j['at'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toJson() => {
        'op': op,
        'list': list,
        if (name != null) 'name': name,
        if (tracks.isNotEmpty) 'tracks': tracks,
        'at': at,
      };
}

/// Aplica [changes] sobre [base] (sem mudar [base]).
List<Playlist> applyChanges(List<Playlist> base, Iterable<Change> changes) {
  final out = [...base];
  int find(String id) => out.indexWhere((p) => p.id == id);
  for (final c in changes) {
    final i = find(c.list);
    switch (c.op) {
      case 'create':
        if (i < 0) out.add(Playlist(id: c.list, name: c.name ?? 'Nova playlist', kind: 'playlist', tracks: const []));
      case 'rename':
        if (i >= 0 && c.name != null) out[i] = out[i].copyWith(name: c.name);
      case 'delete':
        if (i >= 0 && !out[i].isFavorites) out.removeAt(i);
      case 'add':
        if (i >= 0) {
          final have = out[i].tracks.toSet();
          out[i] = out[i].copyWith(tracks: [...out[i].tracks, for (final t in c.tracks) if (have.add(t)) t]);
        }
      case 'remove':
        if (i >= 0) {
          final drop = c.tracks.toSet();
          out[i] = out[i].copyWith(tracks: [for (final t in out[i].tracks) if (!drop.contains(t)) t]);
        }
    }
  }
  return out;
}

/// Dados do próprio celular (arquivo `celular.json` na pasta de dados do app):
/// - [tracks]/[library]: músicas do celular, na ordem em que entraram;
/// - [playlists]: só no modo "só celular" (conectado, as playlists vêm do PC + [changes]);
/// - [changes]: mudanças feitas no celular sobre as playlists do PC, ainda não enviadas;
/// - [uploaded]: músicas do celular que o PC já tem (enviadas ou reconhecidas);
/// - [phoneLyrics]: músicas com letra achada pelo celular (`letras_celular/<id>.lrc`);
/// - [pendingLyrics]: dessas, as que ainda não foram enviadas ao PC;
/// - [replaced]: dessas, as trocadas no celular numa música que já tinha letra (as outras nunca
///   tomam o lugar da do PC);
/// - [names]: artista e título corrigidos no celular, ainda não enviados;
/// - [stamps]: versão da letra do PC guardada aqui, para buscar de novo só quando mudar;
/// - [order]: ordem das playlists feita no celular. Vale só aqui, nunca vai para o PC;
/// - [shift]: segundos que a letra foi adiantada (positivo) ou atrasada no celular, ainda não
///   gravados na letra do PC.
class LocalData {
  final File file;
  Map<String, Track> tracks = {};
  List<String> library = [];
  List<Playlist> playlists = [];
  List<Change> changes = [];
  Set<String> uploaded = {};
  Set<String> phoneLyrics = {};
  Set<String> pendingLyrics = {};
  Set<String> replaced = {};
  Map<String, (String, String)> names = {};
  Map<String, List<String>> order = {};
  Map<String, double> shift = {};
  Map<String, int> stamps = {};
  List<Album> albums = []; // os que ficaram ao esquecer o PC
  Set<String> refused = {}; // músicas que o PC recusou (não são áudio): não tenta de novo
  Set<String> pendingErase = {}; // "Apagar dos dois lados" ainda não enviado ao PC
  Set<String> hidden = {}; // "tamanho:sha1" de arquivos da pasta vigiada que o Android não deixou apagar

  LocalData(this.file);

  static Future<LocalData> open(File file) async {
    final d = LocalData(file);
    try {
      if (await file.exists()) {
        final j = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        d.tracks = {
          for (final t in (j['tracks'] as List? ?? const []))
            (t['id'] as String): Track.fromJson(t as Map<String, dynamic>)
        };
        d.library = [for (final id in (j['library'] as List? ?? const [])) id.toString()];
        d.playlists = [
          for (final p in (j['playlists'] as List? ?? const [])) Playlist.fromJson(p as Map<String, dynamic>)
        ];
        d.changes = [for (final c in (j['changes'] as List? ?? const [])) Change.fromJson(c as Map<String, dynamic>)];
        Set<String> ids(String k) => {for (final v in (j[k] as List? ?? const [])) v.toString()};
        d.uploaded = ids('uploaded');
        d.phoneLyrics = ids('phone_lyrics');
        d.pendingLyrics = ids('pending_lyrics');
        d.replaced = ids('replaced');
        d.names = {
          for (final e in (j['names'] as Map? ?? const {}).entries)
            e.key.toString(): ((e.value as List)[0].toString(), (e.value as List)[1].toString())
        };
        d.order = {
          for (final e in (j['order'] as Map? ?? const {}).entries)
            e.key.toString(): [for (final id in e.value as List) id.toString()]
        };
        d.shift = {for (final e in (j['shift'] as Map? ?? const {}).entries) e.key.toString(): (e.value as num).toDouble()};
        d.stamps = {for (final e in (j['stamps'] as Map? ?? const {}).entries) e.key.toString(): (e.value as num).toInt()};
        d.albums = [for (final a in (j['albums'] as List? ?? const [])) Album.fromJson(a as Map<String, dynamic>)];
        d.refused = ids('refused');
        d.pendingErase = ids('pending_erase');
        d.hidden = ids('hidden');
      }
    } catch (_) {
      // arquivo estragado: guarda uma cópia para análise e começa do zero
      try {
        await file.copy('${file.path}.estragado');
      } catch (_) {}
    }
    return d;
  }

  Future<void> save() async {
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode({
      'tracks': [for (final t in tracks.values) t.toJson()],
      'library': library,
      'playlists': [for (final p in playlists) p.toJson()],
      'changes': [for (final c in changes) c.toJson()],
      'uploaded': uploaded.toList(),
      'phone_lyrics': phoneLyrics.toList(),
      'pending_lyrics': pendingLyrics.toList(),
      'replaced': replaced.toList(),
      'names': {for (final e in names.entries) e.key: [e.value.$1, e.value.$2]},
      'order': order,
      'shift': shift,
      'stamps': stamps,
      'albums': [for (final a in albums) a.toJson()],
      'refused': refused.toList(),
      'pending_erase': pendingErase.toList(),
      'hidden': hidden.toList(),
    }), flush: true);
    await tmp.rename(file.path);
  }
}
