import 'dart:async';
import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import 'equalizer.dart';
import 'history.dart';
import 'log.dart';
import 'models.dart';
import 'repo.dart';

/// O que tocava antes da retrospectiva.
class _Away {
  final List<Track> items;
  final List<int> order;
  final int pos, repeat, next;
  final bool shuffle, playing;
  final String? source;
  final Duration at;
  const _Away(this.items, this.order, this.pos, this.shuffle, this.repeat, this.source, this.next, this.at, this.playing);
}

/// Player com fila, aleatório e repetir. Funciona com o app em segundo plano: os controles
/// aparecem na notificação, na tela de bloqueio e respondem aos botões do fone.
class PlayerHandler extends BaseAudioHandler with SeekHandler {
  final Repo repo;
  final _effect = AndroidEqualizer();
  late final AudioPlayer player = AudioPlayer(audioPipeline: AudioPipeline(androidAudioEffects: [_effect]));

  List<Track> items = []; // fila na ordem da lista
  List<int> order = []; // ordem de reprodução (índices de items); embaralhada no aleatório
  int pos = -1; // posição em order
  bool shuffle = false;
  int repeat = 0; // 0 desligado, 1 repetir a fila, 2 repetir a música
  String? source; // nome da lista de onde a fila veio

  /// Música atual (para a interface).
  final ValueNotifier<Track?> current = ValueNotifier(null);

  /// Muda quando aleatório/repetir/fila mudam (para a interface redesenhar).
  final ValueNotifier<int> changes = ValueNotifier(0);

  /// Mensagens de erro para mostrar na tela.
  final StreamController<String> errors = StreamController.broadcast();

  _Away? _away; // o que tocava antes da retrospectiva

  bool _loaded = false; // a música atual já foi carregada no player
  bool _stopped = false; // encerrado (notificação removida): o sistema vê "parado"
  Duration _pendingPos = Duration.zero; // tempo de onde continuar (sessão restaurada)
  int _loadGen = 0;
  int _next = 0; // músicas de "tocar a seguir" ainda na frente da fila
  Timer? _saveTimer;

  /// Tempo ouvido da música atual, para o histórico.
  final Meter meter = Meter();

  PlayerHandler(this.repo) {
    unawaited(_effect.parameters.then((p) {
      _device = p; // o Android só diz quais são as faixas dele depois de carregar uma música
      return _applyEqualizer();
    }));
    unawaited(_applyEqualizer());
    player.playbackEventStream.listen((_) => _broadcast(), onError: (Object e, StackTrace st) {
      Log.write('erro do player (${currentTrack?.id})', e, st);
      errors.add('Erro ao tocar: $e');
    });
    player.playingStream.listen((_) {
      _count();
      _broadcast();
      saveSession();
    });
    player.processingStateStream.listen((s) {
      Log.write('estado: ${s.name} (tocando=${player.playing}, ${player.position.inSeconds} s)');
      if (s == ProcessingState.completed) _onCompleted();
    });
    player.durationStream.listen((d) {
      final item = mediaItem.value;
      if (d != null && item != null && item.duration == null) mediaItem.add(item.copyWith(duration: d));
    });
    _saveTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!player.playing) return;
      _count();
      saveSession();
      lookAhead();
    });
    player.currentIndexStream.listen(_onIndex);
    _setupSession();
  }

  Future<void> _setupSession() async {
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.music());
    // fone desconectado: pausa (em vez de tocar no alto-falante)
    session.becomingNoisyEventStream.listen((_) => player.pause());
    // depois de abaixar para uma notificação, o just_audio dobra o volume em vez de voltar ao que era
    session.interruptionEventStream.listen((e) {
      if (!e.begin && e.type == AudioInterruptionType.duck) Timer.run(applyLevel);
    });
  }

  /// Soma o tempo tocado até agora e guarda, para o caso de o Android encerrar o app.
  void _count() {
    if (_away != null) return; // a da retrospectiva não entra no histórico
    meter.tick(currentTrack, player.playing && _loaded && player.processingState != ProcessingState.completed);
    repo.history.keep(meter.now);
  }

  /// A música acabou, foi trocada ou recomeçou.
  void _heard() {
    if (_away != null) return;
    final p = meter.done();
    if (p != null) unawaited(repo.history.add(p));
  }

  // ------------------------------------------------ volume nivelado
  /// Volume em que todas tocam, em LUFS: o mesmo do PC (loudness.rs). No celular só dá para abaixar.
  static const _target = -14.0;

  /// Acerta o volume para a música atual. Desligado (ou sem a medida): o volume de sempre.
  Future<void> applyLevel() {
    final lufs = repo.leveling ? currentTrack?.lufs : null;
    final level = lufs == null ? 1.0 : pow(10, min(0, _target - lufs) / 20).toDouble();
    return player.setVolume(level * equalizer.value.room);
  }

  // ------------------------------------------------ retrospectiva
  /// Toca [t] em volta, sem entrar no histórico, e guarda onde se estava.
  Future<void> playGuest(Track t) async {
    if (_away != null || !repo.playable(t)) return;
    _count();
    saveSession();
    meter.tick(currentTrack, false);
    _away = _Away(items, order, pos, shuffle, repeat, source, _next, position, player.playing);
    items = [t];
    order = [0];
    pos = 0;
    shuffle = false;
    repeat = 2;
    source = 'Retrospectiva';
    _next = 0;
    changes.value++;
    await _load(true, null);
  }

  /// Volta para a música e o ponto de antes. [resume]: continua tocando, se tocava.
  Future<void> endGuest({bool resume = true}) async {
    final a = _away;
    if (a == null) return;
    _loadGen++;
    items = a.items;
    order = a.order;
    pos = a.pos;
    shuffle = a.shuffle;
    repeat = a.repeat;
    source = a.source;
    _next = a.next;
    changes.value++;
    final t = currentTrack;
    if (t != null && a.playing && resume) {
      await _load(true, a.at); // ainda com [_away]: a música de antes continua sendo a mesma vez
      _away = null;
      _count();
    } else {
      _loaded = false;
      _ahead = null;
      _pendingPos = a.at;
      current.value = t;
      if (t != null) mediaItem.add(_item(t, null));
      if (t != null) _loadCover(t);
      await player.stop();
      _away = null;
      _broadcast();
    }
    saveSession();
    refresh();
    // músicas apagadas enquanto isso
    final gone = {for (final x in items) if (!repo.tracks.containsKey(x.id)) x.id};
    if (gone.isNotEmpty) await forget(gone);
  }

  // ------------------------------------------------ equalizador
  late final ValueNotifier<Equalizer> equalizer = ValueNotifier(Equalizer.read(repo.prefs));
  AndroidEqualizerParameters? _device;

  /// Muda o som na hora. [keep]: false enquanto o dedo arrasta; só o fim é gravado.
  Future<void> setEqualizer(Equalizer e, {bool keep = true}) async {
    equalizer.value = e;
    if (keep) await e.save(repo.prefs);
    await _applyEqualizer();
  }

  Future<void> _applyEqualizer() async {
    final e = equalizer.value;
    try {
      await applyLevel(); // antes de aumentar uma faixa, abre espaço para ela
      await _effect.setEnabled(e.on);
      final d = _device;
      if (d == null) return;
      for (final band in d.bands) {
        if (!identical(e, equalizer.value)) return; // já há um ajuste mais novo
        await band.setGain(e.on ? e.at(band.centerFrequency).clamp(d.minDecibels, d.maxDecibels) : 0);
      }
    } catch (err) {
      Log.write('equalizador', err);
    }
  }

  // ------------------------------------------------ troca sem pausa
  // Perto do fim, a próxima música entra na lista do tocador do Android, que emenda uma na outra. As
  // que já tocaram ficam nessa lista até a próxima vez que o usuário escolher uma música.
  int _index = 0; // lugar da atual na lista do tocador
  int? _ahead; // posição em [order] da próxima, já na lista do tocador
  String? _aheadId;
  Future<void> _work = Future.value(); // uma mudança na lista do tocador de cada vez

  /// A que toca quando esta acabar (posição em [order]). null: para no fim.
  int? _peek() {
    if (sleep.value == sleepAtEnd || pos < 0) return null;
    if (repeat == 2) return pos;
    var p = pos;
    for (var n = 0; n < order.length; n++) {
      if (++p >= order.length) {
        if (repeat == 0) return null;
        p = 0;
      }
      if (repo.playable(items[order[p]])) return p;
    }
    return null;
  }

  /// Prepara a próxima, se a atual está no fim, ou desfaz o preparo se a fila mudou.
  Future<void> lookAhead() => _work = _work.then((_) async {
        final gen = _loadGen, want = _peek(), t = want == null ? null : items[order[want]];
        if (_ahead != null) {
          if (t?.id == _aheadId) {
            _ahead = want; // só mudou de lugar na fila
            return;
          }
          _ahead = null;
          if (player.currentIndex == _index) await player.removeAudioSourceAt(_index + 1);
        }
        final d = player.duration;
        if (t == null || !_loaded || d == null || d - player.position > const Duration(seconds: 30)) return;
        await player.addAudioSource(_source(t));
        if (gen != _loadGen) return;
        _ahead = want;
        _aheadId = t.id;
      }).catchError((Object e, StackTrace st) => Log.write('preparar a próxima', e, st));

  /// O tocador passou sozinho para a próxima.
  void _onIndex(int? i) {
    final to = _ahead;
    if (i == null || i <= _index || to == null) return;
    _heard();
    _index = i;
    _ahead = null;
    _next = to > pos ? max(0, _next - (to - pos)) : 0;
    pos = to;
    unawaited(applyLevel());
    final t = currentTrack!;
    Log.write('emendou em ${t.id}');
    current.value = t;
    mediaItem.add(_item(t, null));
    if (_away == null) repo.cache.touch(t.id);
    _loadCover(t);
    changes.value++;
    _count();
    _broadcast();
    saveSession();
    unawaited(repo.autoFindLyrics(t));
  }

  Track? get currentTrack => pos >= 0 && pos < order.length ? items[order[pos]] : null;
  Duration get position => _loaded ? player.position : _pendingPos;

  // ------------------------------------------------------ estado do sistema
  void _broadcast() {
    playbackState.add(playbackState.value.copyWith(
      controls: [
        MediaControl.skipToPrevious,
        if (player.playing) MediaControl.pause else MediaControl.play,
        MediaControl.skipToNext,
        // botões extras (ícones em res/drawable/ic_ctrl_*; desligado = meio transparente)
        MediaControl.custom(
          androidIcon: const ['drawable/ic_ctrl_repeat_off', 'drawable/ic_ctrl_repeat',
              'drawable/ic_ctrl_repeat_one'][repeat],
          label: const ['Repetir: desligado', 'Repetir a fila', 'Repetir esta música'][repeat],
          name: 'repetir',
        ),
        MediaControl.custom(
          androidIcon: shuffle ? 'drawable/ic_ctrl_shuffle' : 'drawable/ic_ctrl_shuffle_off',
          label: shuffle ? 'Aleatório: ligado' : 'Aleatório: desligado',
          name: 'aleatorio',
        ),
      ],
      systemActions: const {
        MediaAction.seek, MediaAction.seekForward, MediaAction.seekBackward,
        MediaAction.play, MediaAction.pause, MediaAction.playPause,
        MediaAction.skipToNext, MediaAction.skipToPrevious, MediaAction.stop,
      },
      androidCompactActionIndices: const [0, 1, 2],
      processingState: _loaded
          ? const {
              ProcessingState.idle: AudioProcessingState.idle,
              ProcessingState.loading: AudioProcessingState.loading,
              ProcessingState.buffering: AudioProcessingState.buffering,
              ProcessingState.ready: AudioProcessingState.ready,
              ProcessingState.completed: AudioProcessingState.completed,
            }[player.processingState]!
          : (currentTrack != null && !_stopped ? AudioProcessingState.ready : AudioProcessingState.idle),
      playing: player.playing,
      updatePosition: position,
      bufferedPosition: player.bufferedPosition,
      speed: player.speed,
      queueIndex: pos >= 0 ? order[pos] : null,
      repeatMode: const [AudioServiceRepeatMode.none, AudioServiceRepeatMode.all, AudioServiceRepeatMode.one][repeat],
      shuffleMode: shuffle ? AudioServiceShuffleMode.all : AudioServiceShuffleMode.none,
    ));
  }

  MediaItem _item(Track t, Uri? art) => MediaItem(
        id: t.id,
        title: t.label,
        artist: t.artistLabel,
        album: source ?? 'Gambify',
        duration: t.duration != null ? Duration(milliseconds: (t.duration! * 1000).round()) : null,
        artUri: art,
      );

  // ------------------------------------------------------------- fila
  /// Toca [list] a partir de [start].
  Future<void> playList(List<Track> list, int start,
      {String? source, Duration? at, bool autoplay = true}) async {
    if (list.isEmpty) return;
    if (_away case final a?) {
      shuffle = a.shuffle;
      repeat = a.repeat; // escolheu outra coisa: não há para onde voltar
      _away = null;
    }
    items = List.of(list);
    _next = 0;
    this.source = source;
    start = start.clamp(0, items.length - 1);
    _makeOrder(start);
    queue.add([for (final t in items) _item(t, null)]);
    changes.value++;
    if (autoplay) {
      await _load(true, at);
    } else {
      _prepare(at ?? Duration.zero);
    }
  }

  /// Músicas que ainda vão tocar, com a posição delas em [order].
  List<(int, Track)> get upcoming => [for (var p = pos + 1; p < order.length; p++) (p, items[order[p]])];

  /// Encaixa músicas depois da atual (e depois das que já foram encaixadas).
  Future<void> playNext(List<Track> list) async {
    if (list.isEmpty) return;
    if (currentTrack == null) return playList(list, 0);
    final at = order[pos] + 1 + (shuffle ? 0 : _next);
    items.insertAll(at, list);
    order = [for (final i in order) i >= at ? i + list.length : i];
    order.insertAll(pos + 1 + _next, [for (var k = 0; k < list.length; k++) at + k]);
    _next += list.length;
    _queueChanged();
  }

  /// Tira da fila uma música que ainda vai tocar ([p]: posição em [order]). Devolve como desfazer.
  void Function() removeFromQueue(int p) {
    if (p <= pos || p >= order.length) return () {};
    final before = (List.of(items), List.of(order), _next, currentTrack);
    final i = order.removeAt(p);
    items.removeAt(i);
    order = [for (final x in order) x > i ? x - 1 : x];
    if (p <= pos + _next) _next--;
    _queueChanged();
    return () {
      if (!identical(currentTrack, before.$4)) return; // já passou para outra música
      items = before.$1;
      order = before.$2;
      _next = before.$3;
      _queueChanged();
    };
  }

  /// Muda de lugar uma música que ainda vai tocar (posições em [order]).
  void moveInQueue(int from, int to) {
    if (from <= pos || to <= pos || from >= order.length || to >= order.length || from == to) return;
    order.insert(to, order.removeAt(from));
    if (!shuffle) {
      // sem o aleatório, a ordem da lista passa a ser esta
      items = [for (final i in order) items[i]];
      order = List.generate(items.length, (i) => i);
    }
    _next = 0;
    _queueChanged();
  }

  /// Músicas apagadas saem da fila; se a atual saiu, toca a próxima.
  Future<void> forget(Set<String> ids) async {
    if (!items.any((t) => ids.contains(t.id))) return;
    final lost = currentTrack != null && ids.contains(currentTrack!.id);
    final was = player.playing;
    final keep = [for (final i in order) if (!ids.contains(items[i].id)) i];
    final at = order.take(pos).where((i) => !ids.contains(items[i].id)).length;
    final ahead = order.skip(pos + 1).take(_next).where((i) => !ids.contains(items[i].id)).length;
    final sorted = [...keep]..sort();
    items = [for (final i in sorted) items[i]];
    order = [for (final i in keep) sorted.indexOf(i)];
    pos = at;
    _next = lost && ahead > 0 ? ahead - 1 : ahead;
    if (!lost) return _queueChanged();
    if (order.isEmpty) {
      pos = -1;
      _loadGen++;
      _loaded = false;
      _pendingPos = Duration.zero;
      current.value = null;
      _queueChanged();
      await repo.clearSession();
      await stop();
      return;
    }
    final more = pos < order.length;
    if (!more) pos = 0;
    _queueChanged();
    if (was && more) {
      await _load(true, null);
    } else {
      _prepare(Duration.zero);
      saveSession();
    }
  }

  /// O nome da música mudou: atualiza a fila, a tela e a notificação.
  void renamed(Track t) {
    items = [for (final i in items) i.id == t.id ? t : i];
    final item = mediaItem.value;
    if (current.value?.id == t.id) {
      current.value = t;
      if (item != null) mediaItem.add(item.copyWith(title: t.label, artist: t.artistLabel));
    }
    changes.value++;
  }

  void _queueChanged() {
    queue.add([for (final t in items) _item(t, null)]);
    changes.value++;
    _broadcast();
    saveSession();
    lookAhead();
  }

  // --------------------------------------------------- timer para dormir
  Timer? _sleepTimer;

  /// Quando a música vai parar sozinha: um horário, [sleepAtEnd] (fim da atual) ou null.
  final ValueNotifier<DateTime?> sleep = ValueNotifier(null);
  static final sleepAtEnd = DateTime(0);

  void setSleep(DateTime? when) {
    _sleepTimer?.cancel();
    sleep.value = when;
    lookAhead();
    if (when == null || when == sleepAtEnd) return;
    _sleepTimer = Timer(when.difference(DateTime.now()), () {
      sleep.value = null;
      Log.write('timer para dormir: pausa');
      pause();
    });
  }

  void _makeOrder(int first) {
    order = List.generate(items.length, (i) => i);
    if (shuffle) {
      order.remove(first);
      order.shuffle(Random());
      order.insert(0, first);
      pos = 0;
    } else {
      pos = first;
    }
  }

  /// Mostra a música como atual sem carregar (carrega ao tocar em "tocar").
  void _prepare(Duration at) {
    final t = currentTrack;
    if (t == null) return;
    _heard();
    _loadGen++;
    _loaded = false;
    _pendingPos = at;
    current.value = t;
    mediaItem.add(_item(t, null));
    unawaited(player.stop());
    _broadcast();
    _loadCover(t);
  }

  AudioSource _source(Track t) {
    if (!repo.cache.has(t)) throw StateError('a música não está no celular');
    return AudioSource.file(repo.cache.audioFile(t).path);
  }

  Future<void> _load(bool play, Duration? at) async {
    final t = currentTrack;
    if (t == null) return;
    final gen = ++_loadGen;
    _heard();
    current.value = t;
    mediaItem.add(_item(t, null));
    if (_away == null) repo.cache.touch(t.id);
    _loadCover(t);
    await _work; // uma próxima que ainda entrava na lista cairia na lista nova
    if (gen != _loadGen) return;
    try {
      _loaded = true;
      _stopped = false;
      _index = 0;
      _ahead = null;
      final src = _source(t);
      Log.write('carregar ${t.id} (${src.runtimeType}, em ${at?.inSeconds ?? 0} s, play=$play)');
      await applyLevel();
      if (gen != _loadGen) return;
      await player.setAudioSource(src, initialPosition: at);
    } catch (e, st) {
      Log.write('falha ao carregar ${t.id}', e, st);
      if (gen != _loadGen) return;
      _loaded = false;
      _pendingPos = Duration.zero;
      _broadcast();
      errors.add(repo.cache.has(t)
          ? 'Não foi possível tocar “${t.label}”.'
          : '“${t.label}” ainda não foi copiada para o celular.');
      return;
    }
    if (gen != _loadGen) return;
    if (play) unawaited(player.play());
    _count(); // já tocava: a troca de música não avisa
    saveSession();
    if (_away == null) unawaited(repo.autoFindLyrics(t)); // só faz algo com a opção ligada e sem letra
  }

  void _loadCover(Track t) {
    final f = repo.cache.cover(t);
    if (f != null && mediaItem.value?.id == t.id) mediaItem.add(mediaItem.value!.copyWith(artUri: f.uri));
  }

  /// Depois de sincronizar: nomes e capas podem ter mudado.
  void refresh() {
    items = [for (final t in items) repo.tracks[t.id] ?? t];
    final t = currentTrack;
    if (t == null) return;
    current.value = t;
    final item = mediaItem.value;
    if (item?.id == t.id) mediaItem.add(item!.copyWith(title: t.label, artist: t.artistLabel));
    _loadCover(t);
    changes.value++;
  }

  /// Anda [dir] posições, pulando as músicas que não dá para tocar agora.
  Future<void> _step(int dir, {bool auto = false}) async {
    if (order.isEmpty) return;
    var p = pos;
    for (var n = 0; n < order.length; n++) {
      p += dir;
      if (p >= order.length) {
        if (auto && repeat == 0) {
          // fim da fila: para no começo da última música, como no PC
          await player.pause();
          await player.seek(Duration.zero);
          return;
        }
        p = 0;
      } else if (p < 0) {
        p = order.length - 1;
      }
      if (repo.playable(items[order[p]])) {
        _next = dir > 0 && p > pos ? max(0, _next - (p - pos)) : 0;
        pos = p;
        changes.value++;
        await _load(true, null);
        return;
      }
    }
    errors.add('Nenhuma música desta fila está no celular.');
  }

  void _onCompleted() {
    _heard();
    if (sleep.value == sleepAtEnd) {
      sleep.value = null;
      player.pause().then((_) => player.seek(Duration.zero));
      return;
    }
    if (repeat == 2) {
      player.seek(Duration.zero).then((_) {
        _count();
        return player.play();
      });
    } else {
      _step(1, auto: true);
    }
  }

  // ------------------------------------------------------------ comandos
  @override
  Future<void> play() async {
    if (currentTrack == null) return;
    _stopped = false;
    if (!_loaded) {
      await _load(true, _pendingPos);
    } else {
      if (player.processingState == ProcessingState.completed) await player.seek(Duration.zero);
      await player.play();
    }
  }

  @override
  Future<void> pause() => player.pause();

  Future<void> toggle() => player.playing ? pause() : play();

  @override
  Future<void> seek(Duration position) async {
    if (!_loaded) {
      _pendingPos = position;
      _broadcast();
      return;
    }
    Log.write('avançar para ${position.inSeconds} s');
    try {
      await player.seek(position);
      lookAhead();
    } catch (e, st) {
      Log.write('falha ao avançar', e, st);
    }
  }

  @override
  Future<void> skipToNext() => _step(1);

  /// Música anterior, sem voltar ao começo da atual antes (deslizar a capa).
  Future<void> previousTrack() => _step(-1);

  @override
  Future<void> skipToPrevious() async {
    if (position > const Duration(seconds: 3)) {
      _heard(); // ouvir de novo é outra vez
      await seek(Duration.zero);
      _count();
    } else {
      await _step(-1);
    }
  }

  @override
  Future<void> skipToQueueItem(int index) async {
    final p = order.indexOf(index);
    if (p < 0) return;
    _next = 0;
    pos = p;
    changes.value++;
    await _load(true, null);
  }

  void toggleShuffle() {
    shuffle = !shuffle;
    if (pos >= 0) {
      _makeOrder(order[pos]);
    }
    _next = 0;
    changes.value++;
    _broadcast(); // atualiza o botão na notificação
    saveSession();
    lookAhead();
  }

  void cycleRepeat() {
    repeat = (repeat + 1) % 3;
    changes.value++;
    _broadcast();
    saveSession();
    lookAhead();
  }

  /// Botões extras da notificação (repetir e aleatório).
  @override
  Future<dynamic> customAction(String name, [Map<String, dynamic>? extras]) async {
    if (name == 'repetir') cycleRepeat();
    if (name == 'aleatorio') toggleShuffle();
  }

  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode repeatMode) async {
    repeat = switch (repeatMode) {
      AudioServiceRepeatMode.none => 0,
      AudioServiceRepeatMode.one => 2,
      _ => 1,
    };
    changes.value++;
    _broadcast();
    saveSession();
    lookAhead();
  }

  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode shuffleMode) async {
    if ((shuffleMode != AudioServiceShuffleMode.none) != shuffle) toggleShuffle();
  }

  @override
  Future<void> stop() async {
    Log.write('encerrar (notificação removida ou app fechado em pausa)');
    saveSession();
    // guarda o tempo para continuar dali ao tocar de novo
    if (_loaded) _pendingPos = player.position;
    _stopped = true;
    _heard();
    await player.stop();
    _loaded = false;
    await super.stop(); // processingState idle: o audio_service encerra o serviço e a notificação
  }

  @override
  Future<void> onTaskRemoved() async {
    await endGuest(resume: false); // fechou o app no meio da retrospectiva
    // app fechado pela lista de recentes: continua se estiver tocando, senão encerra
    if (!player.playing) await stop();
  }

  // -------------------------------------------------------------- sessão
  void saveSession() {
    final t = currentTrack;
    if (t == null || _away != null) return; // na retrospectiva, vale o que foi guardado antes dela
    repo.saveSession(Session(
      queue: [for (final i in items) i.id],
      current: t.id,
      pos: position.inMilliseconds / 1000,
      shuffle: shuffle,
      repeat: repeat,
      source: source,
      updated: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    ));
  }

  /// Volta para uma sessão salva (do celular ou do PC), em pausa, a menos que [play].
  Future<bool> restore(Session s, {bool play = false}) async {
    final list = repo.resolve(s.queue);
    final i = list.indexWhere((t) => t.id == s.current);
    if (i < 0) return false;
    shuffle = s.shuffle;
    repeat = s.repeat;
    await playList(list, i,
        source: s.source,
        at: Duration(milliseconds: (s.pos * 1000).round()),
        autoplay: play);
    return true;
  }

  void dispose() {
    _saveTimer?.cancel();
    _sleepTimer?.cancel();
    player.dispose();
  }
}
