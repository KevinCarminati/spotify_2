// Dados vindos do servidor do PC (spotify2/servidor.py, API versão 1).

class Track {
  final String id;
  final String title;
  final String artist;
  final String? number; // número do arquivo ("0001 - ...")
  final String ext;
  final int? size;
  final double? duration; // segundos
  final bool cover;
  final bool missing;
  final bool lyrics;
  final List<String> translations;

  const Track({
    required this.id,
    required this.title,
    required this.artist,
    this.number,
    required this.ext,
    this.size,
    this.duration,
    this.cover = false,
    this.missing = false,
    this.lyrics = false,
    this.translations = const [],
  });

  factory Track.fromJson(Map<String, dynamic> j) => Track(
        id: j['id'] as String,
        title: (j['title'] as String?) ?? '',
        artist: (j['artist'] as String?) ?? '',
        number: j['num']?.toString(),
        ext: (j['ext'] as String?) ?? 'mp3',
        size: (j['size'] as num?)?.toInt(),
        duration: (j['duration'] as num?)?.toDouble(),
        cover: j['cover'] == true,
        missing: j['missing'] == true,
        lyrics: j['lyrics'] == true,
        translations: [for (final t in (j['translations'] as List? ?? const [])) t.toString()],
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'artist': artist,
        'num': number,
        'ext': ext,
        'size': size,
        'duration': duration,
        'cover': cover,
        'missing': missing,
        'lyrics': lyrics,
        'translations': translations,
      };

  /// "Título" ou o nome do arquivo quando não há título.
  String get label => title.isNotEmpty ? title : 'Sem título';
  String get artistLabel => artist.isNotEmpty ? artist : 'Artista desconhecido';
}

class Playlist {
  final String id;
  final String name;
  final String kind; // "playlist" ou "favorites"
  final List<String> tracks;

  const Playlist({required this.id, required this.name, required this.kind, required this.tracks});

  bool get isFavorites => kind == 'favorites';
  String get label => isFavorites ? 'Músicas curtidas' : name;

  factory Playlist.fromJson(Map<String, dynamic> j) => Playlist(
        id: j['id'] as String,
        name: (j['name'] as String?) ?? '',
        kind: (j['kind'] as String?) ?? 'playlist',
        tracks: [for (final t in (j['tracks'] as List? ?? const [])) t.toString()],
      );

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'kind': kind, 'tracks': tracks};
}

/// Uma linha da letra: tempo (s) e texto.
class LyricLine {
  final double t;
  final String text;
  const LyricLine(this.t, this.text);
}

class Lyrics {
  final bool synced;
  final double offset; // somado ao tempo da música para achar a linha
  final List<LyricLine> lines;
  final Map<String, LyricTranslation> translations;

  const Lyrics({required this.synced, required this.offset, required this.lines, required this.translations});

  factory Lyrics.fromJson(Map<String, dynamic> j) {
    final tr = <String, LyricTranslation>{};
    final raw = j['translations'];
    if (raw is Map) {
      raw.forEach((k, v) {
        if (v is Map) {
          tr[k.toString()] = LyricTranslation(
            name: (v['name'] ?? k).toString(),
            lines: [for (final l in (v['lines'] as List? ?? const [])) l?.toString()],
            stale: v['stale'] == true,
          );
        }
      });
    }
    return Lyrics(
      synced: j['synced'] == true,
      offset: (j['offset'] as num?)?.toDouble() ?? 0,
      lines: [
        for (final l in (j['lines'] as List? ?? const []))
          if (l is Map) LyricLine((l['t'] as num?)?.toDouble() ?? 0, (l['text'] ?? '').toString())
      ],
      translations: tr,
    );
  }

  /// Índice da linha que está tocando em [pos] segundos (-1 antes da primeira).
  int lineAt(double pos) {
    if (!synced) return -1;
    final p = pos + offset;
    var i = -1;
    for (var k = 0; k < lines.length && lines[k].t <= p; k++) {
      i = k;
    }
    return i;
  }
}

class LyricTranslation {
  final String name;
  final List<String?> lines; // alinhada com as linhas da letra
  final bool stale;
  const LyricTranslation({required this.name, required this.lines, required this.stale});
}

/// Sessão (fila, música e tempo) do celular ou do PC.
class Session {
  final List<String> queue;
  final String? current;
  final double pos;
  final bool shuffle;
  final int repeat; // 0 desligado, 1 repetir a fila, 2 repetir a música
  final String? source; // nome da lista de onde a fila veio
  final int updated; // segundos desde 1970

  const Session({
    this.queue = const [],
    this.current,
    this.pos = 0,
    this.shuffle = false,
    this.repeat = 0,
    this.source,
    this.updated = 0,
  });

  bool get isEmpty => current == null || queue.isEmpty;

  factory Session.fromJson(Map<String, dynamic> j) => Session(
        queue: [for (final t in (j['queue'] as List? ?? const [])) t.toString()],
        current: j['current']?.toString(),
        pos: (j['pos'] as num?)?.toDouble() ?? 0,
        shuffle: j['shuffle'] == true,
        repeat: ((j['repeat'] as num?)?.toInt() ?? 0) % 3,
        source: j['source']?.toString(),
        updated: (j['updated'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toJson() => {
        'queue': queue,
        'current': current,
        'pos': pos,
        'shuffle': shuffle,
        'repeat': repeat,
        'source': source,
        'updated': updated,
      };
}
