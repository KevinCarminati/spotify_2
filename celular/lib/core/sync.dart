part of 'repo.dart';

enum SyncPhase { idle, finding, asking, running, done, failed }

/// Algo que a sincronização vai apagar, se o usuário deixar.
class Deletion {
  final String id;
  final String name;
  final bool playlist;
  final bool lyrics; // só a letra; a música fica
  final bool here; // true: some do celular; false: some do PC
  const Deletion(this.id, this.name, {this.playlist = false, this.lyrics = false, required this.here});
}

enum ConflictKind { lyrics, name, shift }

/// A mesma coisa mudou no celular e no PC desde a última sincronização: o usuário escolhe.
class Conflict {
  final String id;
  final ConflictKind kind;
  final String title;
  final String phone, pc; // as duas versões, para mostrar
  bool? keepPhone; // null: ainda não escolheu
  Conflict(this.id, this.kind, this.title, {required this.phone, required this.pc});
}

/// Andamento da sincronização, para o botão e a janela.
class SyncState extends ChangeNotifier {
  SyncPhase phase = SyncPhase.idle;

  /// "receive" (músicas para o PC), "send" (para o celular) ou "lists"
  String step = 'lists';
  int done = 0, total = 0;
  String? error;
  bool unknown = false; // o PC esqueceu este celular
  List<Deletion> deletions = const [];
  List<Conflict> conflicts = const [];
  List<String> summary = const [];
  Completer<Set<Deletion>?>? _answer;

  bool get busy => phase == SyncPhase.finding || phase == SyncPhase.asking || phase == SyncPhase.running;

  /// Resposta às perguntas: dos apagados, o que manter; dos [conflicts], o que ficou em cada um. null = desistir da sincronização.
  void answer(Set<Deletion>? keep) {
    if (_answer?.isCompleted == false) _answer!.complete(keep);
  }

  void show(SyncPhase p) {
    phase = p;
    notifyListeners();
  }

  String get text => switch (phase) {
        SyncPhase.finding => 'Procurando o PC…',
        SyncPhase.asking => 'Esperando a sua resposta',
        SyncPhase.running => step == 'lists' || total == 0
            ? 'Playlists, favoritas e letras'
            : '${step == 'send' ? 'Copiando' : 'Enviando'} ${min(done + 1, total)} de $total músicas',
        _ => '',
      };
}

class _Cancelled implements Exception {}

/// Uma sincronização, do começo ao fim. Cada passo fica gravado: se parar no meio, a próxima
/// continua de onde esta parou.
class _SyncJob {
  final Repo repo;
  final String? playing;
  final PcClient pc;
  _SyncJob(this.repo, this.pc, this.playing);

  SyncState get state => repo.syncing;
  LocalData get local => repo.local;
  Cache get cache => repo.cache;
  final List<String> problems = [];
  var received = 0, sent = 0, lyrics = 0, erased = 0, kept = 0, renamed = 0, fromPhone = 0, fromPc = 0;
  final Set<String> _keepShift = {}; // ajustes de tempo que valem mesmo com a letra mudada no PC

  void _check() {
    if (pc.closed) throw _Cancelled();
  }

  DateTime _told = DateTime(0);
  Future<void> _step(String step, int done, int total) async {
    _check();
    state
      ..step = step
      ..done = done
      ..total = total
      ..show(SyncPhase.running);
    // o PC mostra o mesmo andamento; um aviso por segundo basta
    if (done > 0 && done < total && DateTime.now().difference(_told).inMilliseconds < 1000) return;
    _told = DateTime.now();
    await pc.send('POST', 'progress', {'step': step, 'done': done, 'total': total});
  }

  Future<void> run() async {
    await pc.begin();
    final before = {for (final p in repo.playlists) p.id: '${p.name}|${p.tracks.join(',')}'};
    final oldAlbums = {for (final a in repo._pcAlbums) a.id: jsonEncode(a)};
    var remote = _Remote(await pc.send('GET', 'library') as Map<String, dynamic>);
    await _ask(remote);
    await _rescue(remote);
    await _push(remote);
    remote = _Remote(await pc.send('GET', 'library') as Map<String, dynamic>);
    await repo._adoptLibrary(remote);
    await _copy();
    await _texts();
    await _plays();
    _check();
    final lists = repo.playlists.where((p) => before[p.id] != '${p.name}|${p.tracks.join(',')}').length +
        before.keys.where((id) => repo.playlist(id) == null).length;
    final albums = {for (final a in repo._pcAlbums) a.id: jsonEncode(a)};
    final newAlbums = {...albums.keys, ...oldAlbums.keys}.where((id) => albums[id] != oldAlbums[id]).length;
    String n(int v, String one, String many) => '$v ${v == 1 ? one : many}';
    state.summary = [
      if (received > 0) n(received, 'música nova no celular', 'músicas novas no celular'),
      if (sent > 0) n(sent, 'música nova no PC', 'músicas novas no PC'),
      if (renamed > 0) n(renamed, 'nome corrigido no PC', 'nomes corrigidos no PC'),
      if (lists > 0) n(lists, 'playlist atualizada', 'playlists atualizadas'),
      if (newAlbums > 0) n(newAlbums, 'álbum atualizado', 'álbuns atualizados'),
      if (lyrics > 0) n(lyrics, 'letra atualizada', 'letras atualizadas'),
      if (fromPhone > 0) n(fromPhone, 'versão do celular mantida', 'versões do celular mantidas'),
      if (fromPc > 0) n(fromPc, 'versão do PC mantida', 'versões do PC mantidas'),
      if (erased > 0) n(erased, 'item apagado', 'itens apagados'),
      if (kept > 0) n(kept, 'item mantido', 'itens mantidos'),
      ...problems,
    ];
    if (state.summary.isEmpty) state.summary = ['Já estava tudo em dia.'];
    await pc.send('POST', 'done', {
      'rev': remote.rev,
      'summary': state.summary,
      'level': repo.leveling, // ligado: o PC mede as músicas que faltam
      'orders': {for (final p in repo.playlists) if (repo.hasOwnOrder(p.id)) p.id: p.tracks},
    });
    repo.syncedAt = nowSec();
    await repo._saveSnapshot();
  }

  // ------------------------------------------------- perguntas, antes de mudar qualquer coisa
  static String label(Track t) => t.artist.isEmpty ? t.label : '${t.label} — ${t.artist}';

  /// O que mudou nos dois lados. Mudança em um lado só passa direto.
  Future<List<Conflict>> _conflicts(_Remote r) async {
    final list = <Conflict>[];
    Future<Map<String, dynamic>?> lyricsOf(String id) async {
      Map<String, dynamic>? j;
      await _try(() async => j = await pc.send('GET', 'tracks/$id/lyrics') as Map<String, dynamic>);
      return j;
    }

    for (final id in local.pendingLyrics) {
      final t = r.tracks[id];
      if (t == null || !t.lyrics || local.stamps[id] == t.lyricsStamp) continue;
      final text = await cache.phoneLyricsText(id);
      final mine = text == null ? null : parseLrc(text);
      final json = await lyricsOf(id);
      if (mine == null || json == null) continue;
      final theirs = Lyrics.fromJson(json), before = cache.pcLyrics(id);
      if (theirs.sameAs(mine) || (before != null && theirs.sameAs(before))) continue; // igual, ou só mudou a tradução
      String show(Lyrics l) {
        final first = l.lines.map((x) => x.text).firstWhere((x) => x.isNotEmpty && x != '♪', orElse: () => '♪');
        return '“$first”\n${l.lines.length} ${l.lines.length == 1 ? 'frase' : 'frases'}, ${l.synced ? 'com tempos' : 'sem tempos'}';
      }

      list.add(Conflict(id, ConflictKind.lyrics, label(repo.tracks[id] ?? t),
          phone: show(mine), pc: '${show(theirs)}${json['edited'] == true ? '\nEditada à mão' : ''}'));
    }
    for (final e in local.names.entries) {
      final now = r.tracks[e.key], before = repo._pcTracks[e.key];
      if (now == null || before == null) continue;
      final (artist, title) = e.value;
      if ((now.artist, now.title) == (before.artist, before.title) || (now.artist, now.title) == (artist, title)) continue;
      list.add(Conflict(e.key, ConflictKind.name, label(before),
          phone: label(before.copyWith(artist: artist, title: title)), pc: label(now)));
    }
    for (final e in local.shift.entries) {
      final id = e.key, t = r.tracks[id], here = cache.pcLyrics(id);
      if (t == null || here == null || !t.lyrics || local.phoneLyrics.contains(id) || local.stamps[id] == t.lyricsStamp) continue;
      final json = await lyricsOf(id);
      if (json == null) continue;
      final there = Lyrics.fromJson(json);
      final want = here.offset + e.value;
      if (!there.synced || Lyrics.near(there.offset, want)) continue;
      final times = there.sameTimes(here);
      if (times && Lyrics.near(there.offset, here.offset)) continue;
      String show(double v) =>
          v.abs() < 0.02 ? 'No tempo original' : '${v.abs().toStringAsFixed(1).replaceAll('.', ',')} s ${v > 0 ? 'antes' : 'depois'}';
      list.add(Conflict(id, ConflictKind.shift, label(repo.tracks[id] ?? t),
          phone: show(want), pc: '${show(there.offset)}${times ? '' : '\nOs tempos da letra mudaram'}'));
    }
    return list;
  }

  Future<void> _settle(Conflict c) async {
    final id = c.id;
    c.keepPhone! ? fromPhone++ : fromPc++;
    switch (c.kind) {
      case ConflictKind.lyrics when c.keepPhone!:
        local.replaced.add(id); // toma o lugar da do PC, que vai para a Lixeira
      case ConflictKind.lyrics:
        await cache.dropPhoneLyrics(id);
        for (final s in [local.phoneLyrics, local.pendingLyrics, local.replaced]) {
          s.remove(id);
        }
        local.shift.remove(id); // era da letra do celular
      case ConflictKind.name:
        if (!c.keepPhone!) local.names.remove(id);
      case ConflictKind.shift:
        c.keepPhone! ? _keepShift.add(id) : local.shift.remove(id);
    }
  }

  Future<void> _ask(_Remote r) async {
    final conflicts = await _conflicts(r);
    final list = <Deletion>[];
    for (final id in r.erased) {
      final t = repo.tracks[id] ?? local.tracks[id];
      if (t != null && cache.has(t)) list.add(Deletion(id, label(t), here: true));
    }
    for (final id in local.pendingErase) {
      final t = r.tracks[id];
      if (t != null) list.add(Deletion(id, label(t), here: false));
    }
    for (final t in r.tracks.values) {
      // a letra que estava aqui foi apagada no PC
      final mine = repo.tracks[t.id];
      if (mine == null || t.lyrics || t.missing || local.phoneLyrics.contains(t.id) || !cache.has(mine)) continue;
      if (cache.pcLyrics(t.id) != null) list.add(Deletion(t.id, label(mine), lyrics: true, here: true));
    }
    final gone = {for (final c in local.changes) if (c.op == 'delete') c.list};
    for (final p in repo._pcPlaylists) {
      if (r.deletedPlaylists.contains(p.id) && !gone.contains(p.id)) {
        list.add(Deletion(p.id, repo.playlist(p.id)?.name ?? p.name, playlist: true, here: true));
      }
    }
    for (final p in r.playlists) {
      if (gone.contains(p.id)) list.add(Deletion(p.id, p.name, playlist: true, here: false));
    }
    if (list.isEmpty && conflicts.isEmpty) return;
    state
      ..deletions = list
      ..conflicts = conflicts
      .._answer = Completer()
      ..show(SyncPhase.asking);
    // o PC fecha a porta se o celular ficar calado; pensar na resposta pode demorar
    void still() => unawaited(pc.send('POST', 'progress', {'step': 'ask', 'done': 0, 'total': 0}).then((_) {}, onError: (Object e) {
          if (e is LinkError && e.status == 410) state.answer(null); // cancelada no PC
        }));
    still();
    final clock = Timer.periodic(const Duration(seconds: 10), (_) => still());
    final Set<Deletion>? keep;
    try {
      keep = await state._answer!.future;
    } finally {
      clock.cancel();
    }
    if (keep == null || conflicts.any((c) => c.keepPhone == null)) throw _Cancelled();
    _check();
    for (final c in conflicts) {
      await _settle(c);
    }
    for (final d in list) {
      keep.contains(d) ? await _keep(d) : await _erase(d);
    }
    kept = keep.length;
    erased = list.length - kept;
    await repo._saved();
  }

  Future<void> _erase(Deletion d) async {
    if (!d.here) return; // vai em `_push`
    if (d.lyrics) {
      await cache.dropLyrics(d.id);
      local.shift.remove(d.id);
      return;
    }
    if (d.playlist) {
      local.changes = [for (final c in local.changes) if (c.list != d.id) c];
      repo._pcPlaylists = [for (final p in repo._pcPlaylists) if (p.id != d.id) p];
      return;
    }
    repo.onErased?.call({d.id});
    await repo._eraseLocal(repo.tracks[d.id] ?? local.tracks[d.id]!);
    repo._pcTracks.remove(d.id);
  }

  /// O que o usuário manteve volta para o outro aparelho, com o mesmo ID.
  Future<void> _keep(Deletion d) async {
    if (d.lyrics) {
      // a cópia daqui volta para o PC (sem as traduções, se elas também foram apagadas lá)
      await cache.savePhoneLyrics(d.id, lrcOf(cache.pcLyrics(d.id)!));
      local.phoneLyrics.add(d.id);
      local.pendingLyrics.add(d.id);
      return;
    }
    if (!d.playlist) {
      d.here ? await _own(d.id) : local.pendingErase.remove(d.id);
    } else if (d.here) {
      final p = repo._pcPlaylists.firstWhere((p) => p.id == d.id);
      _recreate(p);
    } else {
      local.changes = [for (final c in local.changes) if (c.op != 'delete' || c.list != d.id) c];
    }
  }

  void _recreate(Playlist p) => local.changes = [
        Change('create', p.id, name: p.name, at: nowSec()),
        if (p.tracks.isNotEmpty) Change('add', p.id, tracks: p.tracks, at: nowSec()),
        ...local.changes,
      ];

  /// A cópia guardada vira música do celular, para ir (ou voltar) para o PC, nas mesmas playlists.
  Future<void> _own(String id) async {
    final t = repo.tracks[id] ?? local.tracks[id];
    if (t == null || !cache.has(t)) return;
    var own = t;
    if (!t.own && t.path == null) {
      own = t.copyWith(own: true);
      await cache.cacheFile(t).rename(cache.ownFile(own).path);
    }
    final (size, hash) = await fingerprint(cache.audioFile(own));
    local.tracks[id] = own.copyWith(missing: false, fpSize: size, fpHash: hash);
    if (!local.library.contains(id)) local.library.add(id);
    local.uploaded.remove(id);
    for (final p in repo.playlists) {
      if (p.tracks.contains(id)) local.changes.add(Change('add', p.id, tracks: [id], at: nowSec()));
    }
  }

  /// O que o PC perdeu sem ninguém mandar apagar (arquivo sumido, banco novo, outro PC): o que
  /// estiver guardado aqui volta para ele.
  Future<void> _rescue(_Remote r) async {
    for (final t in [...repo._pcTracks.values]) {
      final there = r.tracks[t.id];
      final lost = there == null ? !r.erased.contains(t.id) : there.gone;
      if (!lost || local.pendingErase.contains(t.id)) continue;
      if (local.tracks.containsKey(t.id)) {
        local.uploaded.remove(t.id);
      } else {
        await _own(t.id);
      }
    }
    final names = {for (final p in r.playlists) p.id};
    for (final p in repo._pcPlaylists) {
      final wanted = local.changes.any((c) => c.list == p.id && (c.op == 'create' || c.op == 'delete'));
      if (!p.isFavorites && !names.contains(p.id) && !r.deletedPlaylists.contains(p.id) && !wanted) _recreate(p);
    }
    await repo._saved();
  }

  // ------------------------------------------------- do celular para o PC
  Future<void> _push(_Remote r) async {
    for (final id in [...local.pendingErase]) {
      final ok = !r.tracks.containsKey(id) || await _try(() => pc.send('DELETE', 'tracks/$id'));
      if (ok) local.pendingErase.remove(id);
      await local.save();
    }
    await _upload();
    for (final e in [...local.names.entries]) {
      final there = await _try(() => pc.send('PUT', 'tracks/${e.key}/name', {'artist': e.value.$1, 'title': e.value.$2}));
      if (!there) continue;
      renamed++;
      local.names.remove(e.key);
      final t = repo._pcTracks[e.key];
      if (t != null) repo._pcTracks[e.key] = t.copyWith(artist: e.value.$1, title: e.value.$2);
      await local.save();
    }
    for (final id in [...local.pendingLyrics]) {
      final text = await cache.phoneLyricsText(id);
      var saved = false;
      final ok = text == null ||
          await _try(() async {
            final a = await pc.send('PUT', 'tracks/$id/lyrics', {'lrc': text, 'replace': local.replaced.contains(id)});
            saved = (a as Map)['saved'] == true;
          });
      if (!ok) continue;
      if (saved) lyrics++;
      if (saved) {
        await cache.adoptPhoneLyrics(id);
      } else {
        await cache.dropPhoneLyrics(id); // já tinha uma: vale a do PC
        local.shift.remove(id); // o ajuste era da outra
      }
      for (final s in [local.pendingLyrics, local.phoneLyrics, local.replaced]) {
        s.remove(id);
      }
      local.stamps.remove(id);
      await local.save();
    }
    await _pushShifts(r);
    // mudanças que citam músicas ainda não enviadas esperam (o PC as ignoraria)
    final waiting = {for (final t in repo.toUpload) t.id};
    final batch = [...local.changes];
    if (batch.isEmpty || batch.any((c) => c.tracks.any(waiting.contains))) return;
    await _step('lists', 0, 0);
    await pc.send('POST', 'playlists', {'changes': [for (final c in batch) c.toJson()]});
    local.changes = [for (final c in local.changes) if (!batch.contains(c)) c]; // outras podem ter chegado
    repo._pcPlaylists = applyChanges(repo._pcPlaylists, batch);
    await local.save();
    await repo._saveSnapshot();
  }

  /// O ajuste de tempo feito aqui passa para a letra do PC. Se a letra ou o ajuste mudaram lá, só
  /// com a escolha do usuário (`_conflicts`).
  Future<void> _pushShifts(_Remote r) async {
    for (final e in [...local.shift.entries]) {
      final id = e.key;
      final onPc = r.tracks.containsKey(id) || local.uploaded.contains(id);
      final here = cache.pcLyrics(id); // a letra em que o ajuste foi feito
      if (!onPc || here == null || local.phoneLyrics.contains(id)) continue;
      Map<String, dynamic>? now;
      if (!await _try(() async => now = await pc.send('GET', 'tracks/$id/lyrics') as Map<String, dynamic>)) continue;
      final there = now;
      if (there != null) {
        final l = Lyrics.fromJson(there);
        final same = l.sameTimes(here) && Lyrics.near(l.offset, here.offset);
        if (l.synced && (same || _keepShift.contains(id))) {
          final to = ((here.offset + e.value) * 1000).round() / 1000;
          var saved = false;
          await _try(() async {
            await pc.send('PUT', 'tracks/$id/offset', {'seconds': to});
            saved = true;
          });
          if (!saved) continue;
          there['offset'] = to;
        }
        await cache.saveLyrics(id, there);
      }
      // o que foi mexido durante o pedido fica para a próxima
      final left = (((local.shift[id] ?? 0) - e.value) * 10).round() / 10;
      left == 0 ? local.shift.remove(id) : local.shift[id] = left;
      await local.save();
    }
  }

  /// Faz um pedido que pode ser recusado sem estragar o resto. Devolve false se foi recusado de um
  /// jeito que vale tentar na próxima.
  Future<bool> _try(Future<void> Function() f) async {
    _check();
    try {
      await f();
      return true;
    } on LinkError catch (e) {
      if (e.status == null || e.status == 401 || e.status == 410) rethrow;
      Log.write('o PC recusou', e);
      if (e.status == 404 || e.status == 400 || e.status == 422) return true; // não adianta insistir
      if (!problems.contains(e.message)) problems.add(e.message);
      return false;
    }
  }

  Future<void> _upload() async {
    final todo = repo.toUpload;
    if (todo.isEmpty) return;
    await _step('receive', 0, todo.length);
    // o PC já tem alguma? (mesmo ID, ou a mesma música com outro ID)
    final items = <Map<String, dynamic>>[];
    for (final t in todo) {
      final (size, hash) = t.fpSize != null && t.fpHash != null ? (t.fpSize!, t.fpHash!) : await fingerprint(cache.audioFile(t));
      items.add({'id': t.id, 'size': size, 'hash': hash});
    }
    final known = (await pc.send('POST', 'match', {'tracks': items}) as Map)['ids'] as Map;
    var done = 0;
    for (final t in todo) {
      await _step('receive', done, todo.length);
      final there = known[t.id];
      if (there is String) {
        await repo._adopt(t.id, there);
      } else {
        try {
          final id = await pc.upload(t.id, cache.audioFile(t), Repo.uploadName(repo.tracks[t.id] ?? t));
          await repo._adopt(t.id, id);
          sent++;
        } on LinkError catch (e) {
          if (e.status == null || e.status == 401 || e.status == 410) rethrow;
          Log.write('o PC não aceitou ${t.id}', e);
          if (e.status == 415) {
            local.refused.add(t.id); // não é música: não tenta de novo
          } else {
            if (!problems.contains(e.message)) problems.add(e.message);
            break; // sem espaço ou sem pasta: as outras também não iriam
          }
        }
      }
      await local.save();
      done++;
    }
    repo._rebuild();
  }

  // ------------------------------------------------- do PC para o celular
  Future<void> _copy() async {
    final want = cache.wanted(repo.tracks, repo.library, repo.playlists);
    await cache.dropUnwanted(want, keep: playing);
    final todo = [for (final id in want) if (!cache.has(repo.tracks[id]!) && repo._pcTracks.containsKey(id)) repo.tracks[id]!];
    for (final (i, t) in todo.indexed) {
      await _step('send', i, todo.length);
      try {
        await pc.download(t.id, cache.cacheFile(t));
        received++;
      } on LinkError catch (e) {
        if (e.status == null && !e.message.startsWith('A cópia') || e.status == 401 || e.status == 410) rethrow;
        problems.add('“${t.label}” não foi copiada.');
      } on FileSystemException catch (e) {
        Log.write('gravar ${t.id}', e);
        throw const LinkError('Não foi possível gravar no celular. Ele pode estar sem espaço.');
      }
      if (i % 5 == 4) repo._changed(); // as novas já aparecem enquanto as outras chegam
    }
  }

  /// O que foi ouvido em cada aparelho. Se não der, a sincronização segue: fica para a próxima.
  Future<void> _plays() async {
    _check();
    try {
      await repo.history.sync(pc);
      await repo.history.refresh();
    } on LinkError catch (e) {
      if (e.status == null || e.status == 401 || e.status == 410) rethrow;
      Log.write('histórico não sincronizado', e);
    }
  }

  /// Capas e letras que faltam ou mudaram no PC.
  Future<void> _texts() async {
    await _step('lists', 0, 0);
    for (final t in [...repo._pcTracks.values]) {
      if (!cache.has(repo.tracks[t.id] ?? t)) continue;
      _check();
      if (t.cover && !cache.coverFile(t.id).existsSync()) {
        await _try(() async => cache.saveCover(t.id, await pc.bytes('tracks/${t.id}/cover')));
      }
      if (local.phoneLyrics.contains(t.id) || local.stamps[t.id] == t.lyricsStamp) continue;
      if (t.lyrics) {
        final fresh = !cache.lyricsFile(t.id).existsSync() || local.stamps.containsKey(t.id);
        final ok = await _try(() async => cache.saveLyrics(t.id, await pc.send('GET', 'tracks/${t.id}/lyrics')));
        if (!ok) continue;
        if (fresh) lyrics++;
      } else {
        await cache.dropLyrics(t.id);
      }
      local.stamps[t.id] = t.lyricsStamp;
    }
    for (final art in repo.wantedArts) {
      if (cache.artFile(art).existsSync()) continue;
      _check();
      await _try(() async => cache.saveArt(art, await pc.bytes('covers/$art')));
    }
    await cache.cleanArts(repo.wantedArts);
    await local.save();
    repo._changed();
  }
}

/// A biblioteca do PC, como ele manda.
class _Remote {
  final int rev;
  final Map<String, Track> tracks;
  final List<String> library;
  final List<Playlist> playlists;
  final Session? session;
  final Set<String> erased, deletedPlaylists;
  final List<Album>? albums; // null: app do PC mais antigo

  _Remote(Map<String, dynamic> j)
      : rev = j['rev'] as int,
        tracks = {for (final t in j['tracks'] as List) t['id'] as String: Track.fromJson(t as Map<String, dynamic>)},
        library = [for (final id in j['library'] as List) id as String],
        playlists = [for (final p in j['playlists'] as List) Playlist.fromJson(p as Map<String, dynamic>)],
        session = j['session'] is Map<String, dynamic> ? Session.fromJson(j['session'] as Map<String, dynamic>) : null,
        albums = j['albums'] is List ? [for (final a in j['albums'] as List) Album.fromJson(a as Map<String, dynamic>)] : null,
        erased = {for (final id in j['erased'] as List) id as String},
        deletedPlaylists = {for (final id in j['deletedPlaylists'] as List) id as String};
}
