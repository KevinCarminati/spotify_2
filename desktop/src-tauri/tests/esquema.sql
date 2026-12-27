-- Copiado de spotify2/biblioteca.py (SCHEMA), para os testes
PRAGMA journal_mode=WAL;
CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE IF NOT EXISTS tracks (
    id TEXT PRIMARY KEY,
    path TEXT NOT NULL,
    pkey TEXT NOT NULL UNIQUE,
    size INTEGER,
    fp TEXT,
    missing INTEGER NOT NULL DEFAULT 0,
    added REAL,
    rev INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS tracks_fp ON tracks (size, fp);
CREATE TABLE IF NOT EXISTS playlists (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    kind TEXT NOT NULL DEFAULT 'playlist',
    pos INTEGER NOT NULL DEFAULT 0,
    rev INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS items (
    playlist_id TEXT NOT NULL REFERENCES playlists (id) ON DELETE CASCADE,
    pos INTEGER NOT NULL,
    track_id TEXT NOT NULL REFERENCES tracks (id),
    PRIMARY KEY (playlist_id, pos)
);
CREATE TABLE IF NOT EXISTS deleted (
    kind TEXT NOT NULL,
    id TEXT NOT NULL,
    rev INTEGER NOT NULL,
    PRIMARY KEY (kind, id)
);
INSERT INTO meta VALUES ('schema', '1');
