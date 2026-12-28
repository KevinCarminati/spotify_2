// Dados vindos do PC (desktop/src-tauri/src/phone.rs) e do próprio celular.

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

  /// O app do PC procurou e não achou o arquivo (apagado no PC, não só renomeado). O
  /// celular devolve a música ao PC se tiver o arquivo.
  final bool gone;
  final bool lyrics;
  final List<String> translations;

  /// Muda quando a letra ou uma tradução muda no PC.
  final int lyricsStamp;

  /// Música do celular: o arquivo fica em `minhas/` (nunca apagada pelo cache) ou em [path].
  /// As do PC (own = false) só ficam no celular como cache, em `musicas/`.
  final bool own;

  /// Volume percebido (LUFS), medido pelo PC. null: ainda não medida.
  final double? lufs;

  /// Caminho do arquivo numa pasta do celular (pasta vigiada). null: arquivo do app.
  final String? path;

  /// Impressão digital igual à do PC (tamanho + sha1 de 16 KB do meio), para reconhecer a
  /// mesma música nos dois lados na sincronização.
  final int? fpSize;
  final String? fpHash;

  /// Capa do álbum (`capas_albuns/<art>.jpg`), para a música sem capa própria. Vem dos álbuns; não é gravada.
  final String? art;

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
    this.gone = false,
    this.lyrics = false,
    this.translations = const [],
    this.lyricsStamp = 0,
    this.own = false,
    this.lufs,
    this.path,
    this.fpSize,
    this.fpHash,
    this.art,
  });

  Track copyWith({
    String? id,
    String? title,
    String? artist,
    double? duration,
    bool? missing,
    bool? own,
    bool? lyrics,
    List<String>? translations,
    double? lufs,
    String? path,
    int? fpSize,
    String? fpHash,
    String? art,
  }) =>
      Track(
        id: id ?? this.id,
        title: title ?? this.title,
        artist: artist ?? this.artist,
        number: number,
        ext: ext,
        size: size,
        duration: duration ?? this.duration,
        cover: cover,
        missing: missing ?? this.missing,
        gone: gone,
        lyrics: lyrics ?? this.lyrics,
        translations: translations ?? this.translations,
        lyricsStamp: lyricsStamp,
        own: own ?? this.own,
        lufs: lufs ?? this.lufs,
        path: path ?? this.path,
        fpSize: fpSize ?? this.fpSize,
        fpHash: fpHash ?? this.fpHash,
        art: art ?? this.art,
      );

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
        gone: j['gone'] == true,
        lyrics: j['lyrics'] == true,
        translations: [for (final t in (j['translations'] as List? ?? const [])) t.toString()],
        lyricsStamp: (j['lyricsStamp'] as num?)?.toInt() ?? 0,
        own: j['own'] == true,
        lufs: (j['lufs'] as num?)?.toDouble(),
        path: j['path'] as String?,
        fpSize: (j['fp_size'] as num?)?.toInt(),
        fpHash: j['fp_hash'] as String?,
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
        if (gone) 'gone': true,
        'lyrics': lyrics,
        'translations': translations,
        'lyricsStamp': lyricsStamp,
        if (own) 'own': true,
        if (lufs != null) 'lufs': lufs,
        if (path != null) 'path': path,
        if (fpSize != null) 'fp_size': fpSize,
        if (fpHash != null) 'fp_hash': fpHash,
      };

  bool get hasCover => cover || art != null;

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

  Playlist copyWith({String? name, List<String>? tracks}) =>
      Playlist(id: id, name: name ?? this.name, kind: kind, tracks: tracks ?? this.tracks);
  String get label => isFavorites ? 'Favoritas' : name;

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
  static bool near(double a, double b) => (a - b).abs() < 0.02; // o .lrc guarda centésimos

  /// As frases têm os mesmos tempos (o texto pode ter sido corrigido).
  bool sameTimes(Lyrics o) =>
      synced == o.synced && lines.length == o.lines.length && (!synced || [for (final (i, x) in lines.indexed) near(x.t, o.lines[i].t)].every((ok) => ok));

  /// Mesma letra, sem contar as traduções.
  bool sameAs(Lyrics o) =>
      sameTimes(o) && near(offset, o.offset) && [for (final (i, x) in lines.indexed) x.text == o.lines[i].text].every((ok) => ok);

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

  /// Mesmo formato do servidor (para guardar em `letras/<id>.json`).
  Map<String, dynamic> toJson() => {
        'synced': synced,
        'offset': offset,
        'lines': [for (final l in lines) {'t': l.t, 'text': l.text}],
        'translations': {
          for (final e in translations.entries)
            e.key: {'name': e.value.name, 'lines': e.value.lines, 'stale': e.value.stale}
        },
      };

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

/// Um álbum, como o PC manda (desktop/src-tauri/src/albums.rs).
class Album {
  final String id;
  final String name;
  final String artist;
  final int? year;
  final String? art; // capa guardada pelo PC
  final List<(String, int?)> songs; // música e número da faixa, na ordem

  const Album({required this.id, required this.name, required this.artist, this.year, this.art, required this.songs});

  Iterable<String> get ids => songs.map((s) => s.$1);

  /// O mesmo álbum só com estas músicas.
  Album only(bool Function(String id) keep) =>
      Album(id: id, name: name, artist: artist, year: year, art: art, songs: [for (final s in songs) if (keep(s.$1)) s]);

  static final _art = RegExp(r'^[0-9a-f]{16}$'); // vira nome de arquivo

  factory Album.fromJson(Map<String, dynamic> j) => Album(
        id: j['id'] as String,
        name: j['name'] as String,
        artist: (j['artist'] as String?) ?? '',
        year: (j['year'] as num?)?.toInt(),
        art: _art.hasMatch(j['art']?.toString() ?? '') ? j['art'] as String : null,
        songs: [for (final s in j['songs'] as List) ((s as Map)['id'] as String, (s['n'] as num?)?.toInt())],
      );

  Map<String, dynamic> toJson() => {
        'id': id, 'name': name, 'artist': artist, 'year': year, 'art': art,
        'songs': [for (final (id, n) in songs) {'id': id, 'n': n}],
      };
}
