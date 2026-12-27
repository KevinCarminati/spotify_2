part of 'repo.dart';

enum SyncPhase { idle, finding, asking, running, done, failed }

/// Algo que a sincronização vai apagar, se o usuário deixar.
class Deletion {
  final String id;
  final String name;
  final bool playlist;
  final bool here; // true: some do celular; false: some do PC
  const Deletion(this.id, this.name, {this.playlist = false, required this.here});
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
  List<String> summary = const [];
  Completer<Set<Deletion>?>? _answer;

  bool get busy => phase == SyncPhase.finding || phase == SyncPhase.asking || phase == SyncPhase.running;

  /// Resposta à pergunta: o que manter. null = desistir da sincronização.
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
  var received = 0, sent = 0, lyrics = 0, erased = 0, kept = 0, renamed = 0;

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
    var remote = _Remote(await pc.send('GET', 'library') as Map<String, dynamic>);
    await _askDeletions(remote);
    await _rescue(remote);
    await _push(remote);
    remote = _Remote(await pc.send('GET', 'library') as Map<String, dynamic>);
    await repo._adoptLibrary(remote);
    await _copy();
    await _texts();
    _check();
    final lists = repo.playlists.where((p) => before[p.id] != '${p.name}|${p.tracks.join(',')}').length +
        before.keys.where((id) => repo.playlist(id) == null).length;
    String n(int v, String one, String many) => '$v ${v == 1 ? one : many}';
    state.summary = [
      if (received > 0) n(received, 'música nova no celular', 'músicas novas no celular'),
      if (sent > 0) n(sent, 'música nova no PC', 'músicas novas no PC'),
      if (renamed > 0) n(renamed, 'nome corrigido no PC', 'nomes corrigidos no PC'),
      if (lists > 0) n(lists, 'playlist atualizada', 'playlists atualizadas'),
      if (lyrics > 0) n(lyrics, 'letra atualizada', 'letras atualizadas'),
      if (erased > 0) n(erased, 'item apagado', 'itens apagados'),
      if (kept > 0) n(kept, 'item mantido', 'itens mantidos'),
      ...problems,
    ];
    if (state.summary.isEmpty) state.summary = ['Já estava tudo em dia.'];
    await pc.send('POST', 'done', {'rev': remote.rev, 'summary': state.summary});
    repo.syncedAt = nowSec();
    await repo._saveSnapshot();
  }

  // ------------------------------------------------- pergunta antes de apagar
  Future<void> _askDeletions(_Remote r) async {
    String label(Track t) => t.artist.isEmpty ? t.label : '${t.label} — ${t.artist}';
    final list = <Deletion>[];
    for (final id in r.erased) {
      final t = repo.tracks[id] ?? local.tracks[id];
      if (t != null && cache.has(t)) list.add(Deletion(id, label(t), here: true));
    }
    for (final id in local.pendingErase) {
      final t = r.tracks[id];
      if (t != null) list.add(Deletion(id, label(t), here: false));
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
    if (list.isEmpty) return;
    state
      ..deletions = list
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
    if (keep == null) throw _Cancelled();
    _check();
    for (final d in list) {
      keep.contains(d) ? await _keep(d) : await _erase(d);
    }
    kept = keep.length;
    erased = list.length - kept;
    await repo._saved();
  }

  Future<void> _erase(Deletion d) async {
    if (!d.here) return; // vai em `_push`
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

  /// O ajuste de tempo feito aqui passa para a letra do PC. Se a letra ou o ajuste mudaram lá,
  /// vale o do PC: o daqui era para outra versão.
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
        bool near(double a, double b) => (a - b).abs() < 0.02;
        final same = l.synced && here.synced && near(l.offset, here.offset) && l.lines.length == here.lines.length &&
            [for (final (i, x) in l.lines.indexed) near(x.t, here.lines[i].t)].every((ok) => ok);
        if (same) {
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

  _Remote(Map<String, dynamic> j)
      : rev = j['rev'] as int,
        tracks = {for (final t in j['tracks'] as List) t['id'] as String: Track.fromJson(t as Map<String, dynamic>)},
        library = [for (final id in j['library'] as List) id as String],
        playlists = [for (final p in j['playlists'] as List) Playlist.fromJson(p as Map<String, dynamic>)],
        session = j['session'] is Map<String, dynamic> ? Session.fromJson(j['session'] as Map<String, dynamic>) : null,
        erased = {for (final id in j['erased'] as List) id as String},
        deletedPlaylists = {for (final id in j['deletedPlaylists'] as List) id as String};
}
