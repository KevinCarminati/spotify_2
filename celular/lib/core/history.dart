import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'link.dart';
import 'local.dart';
import 'log.dart';
import 'models.dart';

/// Uma música ouvida, no PC ou no celular. O nome e o artista vão junto: apagar a música não a
/// tira do histórico.
class Play {
  final String id, track, title, artist, device; // device: "pc" ou "phone"
  final double at, secs, duration; // quando começou; quanto foi ouvido de verdade; tamanho da música
  const Play({
    required this.id, required this.track, required this.at, required this.secs, required this.title,
    required this.artist, required this.duration, this.device = 'phone'});

  factory Play.fromJson(Map<String, dynamic> j) => Play(
      id: j['id'] as String,
      track: j['track'] as String,
      at: (j['at'] as num).toDouble(),
      secs: (j['secs'] as num).toDouble(),
      title: j['title'] as String,
      artist: j['artist'] as String,
      duration: (j['duration'] as num).toDouble(),
      device: j['device'] as String);

  Map<String, dynamic> toJson() => {
        'id': id, 'track': track, 'at': at, 'secs': secs, 'title': title, 'artist': artist, 'duration': duration, 'device': device};

  Play withTrack(String t) =>
      Play(id: id, track: t, at: at, secs: secs, title: title, artist: artist, duration: duration, device: device);
}

/// Soma o tempo tocado da música atual, com as mesmas regras do PC (`history.rs`).
class Meter {
  /// Relógio que só anda para a frente (trocado nos testes).
  Duration Function() clock = (Stopwatch()..start()).elapsedMicroseconds.toDuration;
  static const _maxStep = Duration(seconds: 12); // o player confere a cada 5 s; mais que isso, ele dormiu

  Track? _track;
  String _id = '';
  double _at = 0, _secs = 0;
  Duration _last = Duration.zero;
  bool _on = false;

  /// Chamar sempre que tocar, pausar ou de tempos em tempos. [on]: está saindo som agora.
  void tick(Track? t, bool on) {
    final now = clock(), d = now - _last;
    _last = now;
    if (_on && _track != null) _secs += (d > _maxStep ? _maxStep : d).inMilliseconds / 1000;
    _on = on;
    if (on && _track == null && t != null) {
      _track = t;
      _id = newId();
      _at = DateTime.now().millisecondsSinceEpoch / 1000;
      _secs = 0;
    }
  }

  /// A atual, se já conta: 30 segundos ouvidos, ou quase tudo de uma música mais curta.
  Play? get now {
    final t = _track, len = t?.duration ?? 0;
    if (t == null || _secs < (len > 0 && len * 0.8 < 30 ? len * 0.8 : 30)) return null;
    return Play(
        id: _id, track: t.id, at: _at, secs: (_secs * 10).round() / 10, title: t.title, artist: t.artist, duration: len);
  }

  /// A música acabou ou foi trocada.
  Play? done() {
    tick(null, false);
    final p = now;
    _track = null;
    return p;
  }
}

extension on int {
  Duration toDuration() => Duration(microseconds: this);
}

/// O que foi ouvido. `historico.jsonl` é o que o PC também tem; `historico_novo.jsonl`, o que falta
/// enviar. Uma linha por música, sempre acrescentada no fim.
class History {
  final File _all, _new;
  final SharedPreferences _prefs;
  List<Play> pending = [];

  /// Tudo o que foi ouvido, para as listas automáticas. Muda a cada música tocada ou sincronização.
  final ValueNotifier<List<Play>> seen = ValueNotifier(const []);
  final Map<String, String> _moved = {}; // músicas que ganharam o ID do PC
  Future<void> _busy = Future.value(); // uma gravação de cada vez

  History._(Directory dir, this._prefs)
      : _all = File('${dir.path}/historico.jsonl'),
        _new = File('${dir.path}/historico_novo.jsonl');

  static const _current = 'historico.atual', _db = 'historico.pc', _since = 'historico.desde';

  static Future<History> open(Directory dir, SharedPreferences prefs) async {
    final h = History._(dir, prefs);
    h.pending = await _read(h._new);
    // o app foi encerrado no meio da música: o que tocou não se perde
    try {
      final raw = prefs.getString(_current);
      if (raw != null) await h.add(Play.fromJson(jsonDecode(raw) as Map<String, dynamic>));
    } catch (e) {
      Log.write('histórico: música em andamento', e);
      await prefs.remove(_current);
    }
    return h;
  }

  static Future<List<Play>> _read(File f) async {
    if (!await f.exists()) return [];
    final seen = <String>{}, out = <Play>[];
    final text = utf8.decode(await f.readAsBytes(), allowMalformed: true);
    for (final line in const LineSplitter().convert(text)) {
      try {
        final p = Play.fromJson(jsonDecode(line) as Map<String, dynamic>);
        if (seen.add(p.id)) out.add(p);
      } catch (_) {} // linha pela metade
    }
    // a próxima linha não pode grudar numa que ficou pela metade
    if (text.isNotEmpty && !text.endsWith('\n')) await f.writeAsString('\n', mode: FileMode.append, flush: true);
    return out;
  }

  static String _lines(Iterable<Play> l) => [for (final p in l) '${jsonEncode(p.toJson())}\n'].join();

  Future<T> _then<T>(Future<T> Function() f) {
    final r = _busy.then((_) => f());
    _busy = r.then((_) {}, onError: (Object e) => Log.write('histórico', e));
    return r;
  }

  /// Tudo o que foi ouvido nos dois aparelhos, na ordem em que chegou.
  Future<List<Play>> all() => _then(() async {
        final l = await _read(_all), seen = {for (final p in l) p.id};
        return [...l, for (final p in pending) if (!seen.contains(p.id)) p];
      });

  Future<void> refresh() async => seen.value = await all();

  /// Guarda a música que ainda toca, para o caso de o app ser encerrado.
  void keep(Play? p) {
    if (p != null) _prefs.setString(_current, jsonEncode(_fix(p).toJson()));
  }

  Play _fix(Play p) => _moved.containsKey(p.track) ? p.withTrack(_moved[p.track]!) : p;

  Future<void> add(Play? p) => _then(() async {
        if (p != null && !pending.any((x) => x.id == p.id)) {
          final x = _fix(p);
          pending.add(x);
          await _new.writeAsString(_lines([x]), mode: FileMode.append, flush: true);
          seen.value = [...seen.value, x];
        }
        await _prefs.remove(_current);
      });

  /// O PC já tinha a música com outro ID.
  Future<void> remap(String from, String to) => _then(() async {
        _moved[from] = to;
        if (!pending.any((p) => p.track == from)) return;
        pending = [for (final p in pending) p.track == from ? p.withTrack(to) : p];
        await _write(_new, pending);
      });

  static Future<void> _write(File f, List<Play> l) async {
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(_lines(l), flush: true);
    await tmp.rename(f.path);
  }

  /// Troca com o PC: vai o que ele não tem e vem o que falta aqui. Parar no meio não perde nem repete.
  Future<void> sync(PcClient pc) async {
    const page = 2000;
    var db = _prefs.getString(_db) ?? '', since = _prefs.getInt(_since) ?? 0;
    final known = {for (final p in await all()) p.id};
    var send = [...pending], resets = 0;
    while (true) {
      final part = send.take(page).toList();
      final a = await pc.send('POST', 'plays', {'db': db, 'since': since, 'plays': part}) as Map<String, dynamic>;
      db = a['db'] as String;
      if (a['reset'] == true) {
        // outro PC, ou o banco dele foi refeito: manda e recebe tudo
        if (++resets > 2) throw const LinkError('O histórico não pôde ser trocado com o PC.');
        since = 0;
        send = await all();
        continue;
      }
      final got = [for (final p in a['plays'] as List) Play.fromJson(p as Map<String, dynamic>)];
      final sent = {for (final p in part) p.id};
      await _then(() async {
        final had = {for (final p in await _read(_all)) p.id};
        final fresh = [
          for (final p in pending) if (sent.contains(p.id) && had.add(p.id)) p,
          for (final p in got) if (!known.contains(p.id) && had.add(p.id)) p,
        ];
        if (fresh.isNotEmpty) await _all.writeAsString(_lines(fresh), mode: FileMode.append, flush: true);
        known.addAll([for (final p in fresh) p.id]);
        if (pending.any((p) => sent.contains(p.id))) {
          pending = [for (final p in pending) if (!sent.contains(p.id)) p];
          await _write(_new, pending);
        }
      });
      since = (a['next'] as num).toInt();
      await _prefs.setString(_db, db);
      await _prefs.setInt(_since, since);
      send = send.skip(part.length).toList();
      if (send.isEmpty && a['more'] != true) return;
    }
  }
}
