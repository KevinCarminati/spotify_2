"""Banco de dados da biblioteca (SQLite): cada música tem um ID fixo.

Playlists, favoritas e sessão guardam IDs, não caminhos. Assim, renomear ou mover um
arquivo não tira a música das listas: basta atualizar o caminho guardado junto do ID.
Este módulo não depende do Tkinter: é usado pelo app do PC e pelo servidor do celular.

Tabelas:
- tracks: id, caminho atual, chave (caminho normalizado), tamanho, impressão digital
  (trecho do meio do arquivo), se está faltando e a revisão da última mudança.
- playlists: id, nome, tipo ("playlist" ou "favorites"), posição na barra lateral.
- items: as músicas de cada playlist, na ordem.
- meta: chave/valor (versão do esquema, revisão atual, pasta, sessão do PC...).

A "revisão" é um contador que aumenta a cada alteração. Cada música e cada playlist
guarda a revisão em que mudou pela última vez, para o celular poder baixar só o que
mudou desde a última sincronização.
"""
import hashlib
import json
import os
import re
import secrets
import sqlite3
import time

from .constants import AUDIO_EXTS, CONFIG_DIR
from .track import Track
from .utils import norm

DB_FILE = os.path.join(CONFIG_DIR, "biblioteca.db")
SCHEMA_VERSION = 1
FAVORITES_ID = "favoritas"
FP_BYTES = 16384  # tamanho do trecho lido para a impressão digital
ID_RE = re.compile(r"^[0-9a-f]{16}$")  # formato dos IDs (new_id), também os criados no celular
NAME_MAX = 120
CTRL_RE = re.compile(r"[\x00-\x1f\x7f]")
# meta: revisão da última mudança nas playlists / músicas novas vindas de fora do app
# (o app do PC confere esses valores e recarrega quando o celular mexeu em algo)
LISTS_KEY = "lists_rev"
UPLOADS_KEY = "uploads_rev"

SCHEMA = """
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
"""


def new_id():
    return secrets.token_hex(8)


def fingerprint(path):
    """(tamanho, sha1 de um trecho do meio do arquivo). Reconhece o arquivo depois de
    renomeado ou movido pelo Explorer. Devolve (None, None) se não der para ler."""
    try:
        size = os.path.getsize(path)
        with open(path, "rb") as f:
            f.seek(max(0, size // 2 - FP_BYTES // 2))
            data = f.read(FP_BYTES)
        return size, hashlib.sha1(data).hexdigest()
    except OSError:
        return None, None


def to_recycle_bin(paths):
    """Manda arquivos para a Lixeira (Windows). Falha -> OSError, e o que não foi movido
    continua no lugar. Com SPOTIFY2_SEM_LIXEIRA=1 (testes), apaga direto."""
    paths = [os.path.abspath(p) for p in paths]
    if os.name != "nt" or os.environ.get("SPOTIFY2_SEM_LIXEIRA") == "1":
        for p in paths:
            os.remove(p)
        return
    import ctypes
    from ctypes import wintypes

    class SHFileOpStruct(ctypes.Structure):
        _fields_ = [("hwnd", wintypes.HWND), ("wFunc", wintypes.UINT), ("pFrom", wintypes.LPCWSTR),
                    ("pTo", wintypes.LPCWSTR), ("fFlags", ctypes.c_ushort),
                    ("fAnyOperationsAborted", wintypes.BOOL), ("hNameMappings", ctypes.c_void_p),
                    ("lpszProgressTitle", wintypes.LPCWSTR)]

    # FO_DELETE + FOF_ALLOWUNDO (Lixeira) | NOCONFIRMATION | SILENT | NOERRORUI
    op = SHFileOpStruct(None, 3, "\0".join(paths) + "\0", None, 0x40 | 0x10 | 0x4 | 0x400, False, None, None)
    rc = ctypes.windll.shell32.SHFileOperationW(ctypes.byref(op))
    left = [p for p in paths if os.path.exists(p)]
    if rc or op.fAnyOperationsAborted or left:
        raise OSError(f"não foi possível mandar para a Lixeira (código {rc}): "
                      f"{', '.join(os.path.basename(p) for p in left)}")


class Biblioteca:
    """Acesso ao banco. Uma instância por processo/thread (o sqlite3 não compartilha a
    conexão entre threads)."""

    def __init__(self, path=DB_FILE):
        self.path = path
        os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
        self.con = sqlite3.connect(path, timeout=10)
        self.con.row_factory = sqlite3.Row
        self.con.execute("PRAGMA journal_mode=WAL")  # app e servidor abertos ao mesmo tempo
        self.con.execute("PRAGMA foreign_keys=ON")
        self.con.executescript(SCHEMA)
        if self.get_meta("schema") is None:
            self.set_meta("schema", str(SCHEMA_VERSION))
            self.con.commit()
        # o que foi gravado por último (para só regravar as playlists que mudaram)
        self._saved_lists = None
        self._saved_session = None
        self._saved_folder = None
        # últimos valores de LISTS_KEY/UPLOADS_KEY vistos por esta conexão
        self._lists_seen = self.get_meta(LISTS_KEY)
        self._uploads_seen = self.get_meta(UPLOADS_KEY)
        self.list_ids = {}  # {nome da playlist: ID} da última leitura (load_lists)

    def close(self):
        try:
            self.con.close()
        except Exception:
            pass

    # ------------------------------------------------------------------ meta
    def get_meta(self, key, default=None):
        row = self.con.execute("SELECT value FROM meta WHERE key = ?", (key,)).fetchone()
        return row[0] if row else default

    def set_meta(self, key, value):
        self.con.execute("INSERT INTO meta (key, value) VALUES (?, ?) "
                         "ON CONFLICT (key) DO UPDATE SET value = excluded.value", (key, value))

    def revision(self):
        return int(self.get_meta("rev", "0"))

    def _bump(self):
        """Nova revisão (chamar dentro de uma transação)."""
        rev = self.revision() + 1
        self.set_meta("rev", str(rev))
        return rev

    # --------------------------------------------------------------- músicas
    def track_id(self, path, rev=None):
        """ID da música neste caminho, registrando-a se for nova."""
        key = norm(path)
        row = self.con.execute("SELECT id FROM tracks WHERE pkey = ?", (key,)).fetchone()
        if row:
            return row[0]
        size, fp = fingerprint(path)
        tid = new_id()
        self.con.execute(
            "INSERT INTO tracks (id, path, pkey, size, fp, missing, added, rev) "
            "VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
            (tid, os.path.normpath(path), key, size, fp, int(size is None), time.time(),
             rev if rev is not None else self._bump()))
        return tid

    def register(self, paths):
        """Registra várias músicas (ex.: as da pasta da biblioteca). Devolve {pkey: id}."""
        out = {}
        with self.con:
            known = {r[0]: r[1] for r in self.con.execute("SELECT pkey, id FROM tracks")}
            rev = None
            for p in paths:
                key = norm(p)
                if key not in known:
                    rev = rev or self._bump()
                    known[key] = self.track_id(p, rev)
                out[key] = known[key]
        return out

    def path_of(self, tid):
        row = self.con.execute("SELECT path FROM tracks WHERE id = ?", (tid,)).fetchone()
        return row[0] if row else None

    def track(self, tid):
        return self.con.execute("SELECT * FROM tracks WHERE id = ?", (tid,)).fetchone()

    def tracks(self):
        return self.con.execute("SELECT * FROM tracks").fetchall()

    def renamed(self, mapping):
        """Arquivos renomeados pelo app: {caminho antigo normalizado: caminho novo}."""
        if not mapping:
            return
        with self.con:
            rev = self._bump()
            # duas fases: numa renumeração, o nome novo de uma música pode ser o antigo de
            # outra, e a coluna pkey é única
            rows = []
            for old_key, new in mapping.items():
                row = self.con.execute("SELECT id FROM tracks WHERE pkey = ?", (old_key,)).fetchone()
                if row:
                    rows.append((row[0], new))
                    self.con.execute("UPDATE tracks SET pkey = ? WHERE id = ?",
                                     (f"~{row[0]}", row[0]))
            for tid, new in rows:
                key = norm(new)
                # outro registro já usava o caminho novo (arquivo que existia antes)
                other = self.con.execute("SELECT id FROM tracks WHERE pkey = ?", (key,)).fetchone()
                if other:
                    self._merge(other[0], tid, rev)
                self.con.execute("UPDATE tracks SET path = ?, pkey = ?, missing = 0, rev = ? "
                                 "WHERE id = ?", (os.path.normpath(new), key, rev, tid))
        # as listas guardam IDs (não mudam); a cópia do que foi gravado passa a usar os
        # caminhos novos, para continuar servindo de base na junção (save_lists)
        if self._saved_lists:
            m = {k: norm(v) for k, v in mapping.items()}
            names, fav = self._saved_lists
            self._saved_lists = ([(n, tuple(m.get(k, k) for k in ks)) for n, ks in names],
                                 tuple(m.get(k, k) for k in fav))

    def _merge(self, gone, keep, rev):
        """Troca o ID `gone` por `keep` nas playlists e apaga `gone`."""
        self.con.execute("UPDATE items SET track_id = ? WHERE track_id = ?", (keep, gone))
        self.con.execute("DELETE FROM tracks WHERE id = ?", (gone,))
        self._mark_deleted("track", gone, rev)

    def _mark_deleted(self, kind, oid, rev):
        self.con.execute("INSERT INTO deleted (kind, id, rev) VALUES (?, ?, ?) "
                         "ON CONFLICT (kind, id) DO UPDATE SET rev = excluded.rev", (kind, oid, rev))

    # ------------------------------------------------- arquivos movidos por fora
    def relocate_missing(self, extra_dirs=()):
        """Procura as músicas cujo arquivo sumiu (renomeado ou movido pelo Explorer).
        Procura nas pastas das músicas conhecidas e em `extra_dirs` (sem subpastas).
        Reconhece pelo tamanho + trecho do meio do arquivo; se não achar, pelo nome
        "Artista - Título" (sem o número), desde que só um arquivo combine.
        Devolve ({caminho antigo normalizado: caminho novo}, quantas continuam faltando)."""
        rows = self.con.execute("SELECT id, path, pkey, size, fp, missing FROM tracks").fetchall()
        gone = [r for r in rows if not os.path.exists(r["path"])]
        back = [r for r in rows if r["missing"] and os.path.exists(r["path"])]
        if back:
            with self.con:
                rev = self._bump()
                for r in back:
                    self.con.execute("UPDATE tracks SET missing = 0, rev = ? WHERE id = ?", (rev, r["id"]))
        if not gone:
            return {}, 0
        known = {r["pkey"] for r in rows}
        dirs = {os.path.dirname(r["path"]) for r in rows} | {d for d in extra_dirs if d}
        candidates = []
        for d in dirs:
            try:
                names = os.listdir(d)
            except OSError:
                continue
            for n in names:
                p = os.path.join(d, n)
                if (os.path.splitext(n)[1].lower() in AUDIO_EXTS and not n.startswith(".tmp_")
                        and norm(p) not in known):
                    candidates.append(p)
        by_fp, by_title = {}, {}
        for p in candidates:
            by_fp.setdefault(fingerprint(p), []).append(p)
            t = Track(p)
            by_title.setdefault((t.title.lower(), t.ext.lower()), []).append(p)
        found, used = {}, set()
        for r in gone:
            hit = by_fp.get((r["size"], r["fp"])) if r["fp"] else None
            if not hit or len(hit) != 1:
                t = Track(r["path"])
                hit = by_title.get((t.title.lower(), t.ext.lower()))
                if hit and len(hit) == 1:  # o nome também precisa ser único entre os sumidos
                    same = [g for g in gone if (Track(g["path"]).title.lower(),
                                                Track(g["path"]).ext.lower()) ==
                            (t.title.lower(), t.ext.lower())]
                    if len(same) != 1:
                        hit = None
            if hit and len(hit) == 1 and norm(hit[0]) not in used:
                used.add(norm(hit[0]))
                found[r["pkey"]] = hit[0]
        if found:
            self.renamed(found)
        still = [r for r in gone if r["pkey"] not in found and not r["missing"]]
        if still:
            with self.con:
                rev = self._bump()
                for r in still:
                    self.con.execute("UPDATE tracks SET missing = 1, rev = ? WHERE id = ?", (rev, r["id"]))
        return found, len(gone) - len(found)

    # ------------------------------------------------- playlists e favoritas
    def load_lists(self):
        """(playlists {nome: [caminhos]} na ordem da barra lateral, favoritas [caminhos])."""
        playlists, favorites = {}, []
        self._lists_seen = self.get_meta(LISTS_KEY)
        lists = self.con.execute("SELECT id, name, kind FROM playlists ORDER BY pos, name").fetchall()
        self.list_ids = {pl["name"]: pl["id"] for pl in lists if pl["kind"] == "playlist"}
        for pl in lists:
            paths = [r[0] for r in self.con.execute(
                "SELECT t.path FROM items i JOIN tracks t ON t.id = i.track_id "
                "WHERE i.playlist_id = ? ORDER BY i.pos", (pl["id"],))]
            if pl["kind"] == "favorites":
                favorites = paths
            else:
                playlists[pl["name"]] = paths
        self._saved_lists = self._snapshot(playlists, favorites)
        return playlists, favorites

    @staticmethod
    def _snapshot(playlists, favorites):
        return ([(n, tuple(norm(p) for p in ps)) for n, ps in playlists.items()],
                tuple(norm(p) for p in favorites))

    def rename_playlist(self, old, new):
        """Mantém o ID da playlist ao trocar o nome (senão viraria outra playlist)."""
        with self.con:
            rev = self._bump()
            self.con.execute("UPDATE playlists SET name = ?, rev = ? WHERE name = ? AND kind = 'playlist'",
                             (new, rev, old))
            self._lists_written(rev)
        if old in self.list_ids:
            self.list_ids[new] = self.list_ids.pop(old)
        if self._saved_lists:
            names, fav = self._saved_lists
            self._saved_lists = ([(new if n == old else n, ps) for n, ps in names], fav)

    def save_lists(self, playlists, favorites):
        """Grava as playlists e as favoritas. Só mexe nas que mudaram.

        O banco fica travado durante a gravação (o servidor do celular espera). Se o
        celular mudou as playlists desde a última leitura, as duas versões são juntadas
        (_join_outside) em vez de o app sobrescrever. Devolve True nesse caso: aí o app
        precisa recarregar as listas (o resultado não é mais o que ele tem na memória)."""
        snap = self._snapshot(playlists, favorites)
        if snap == self._saved_lists:
            return False
        if self.con.in_transaction:
            self.con.commit()
        self.con.execute("BEGIN IMMEDIATE")  # ninguém mais grava até o fim
        joined = False
        with self.con:  # grava tudo no fim (ou desfaz, se der erro)
            if self._saved_lists is not None and self.get_meta(LISTS_KEY) != self._lists_seen:
                playlists, favorites = self._join_outside(playlists, favorites)
                joined = True
            rev = self._bump()
            rows = {r["name"]: r for r in self.con.execute(
                "SELECT id, name, pos FROM playlists WHERE kind = 'playlist'")}
            old_items = {}
            for r in self.con.execute("SELECT i.playlist_id, t.pkey FROM items i "
                                      "JOIN tracks t ON t.id = i.track_id ORDER BY i.pos"):
                old_items.setdefault(r[0], []).append(r[1])
            # playlists que saíram
            for name, r in rows.items():
                if name not in playlists:
                    self.con.execute("DELETE FROM playlists WHERE id = ?", (r["id"],))
                    self._mark_deleted("playlist", r["id"], rev)
            # playlists novas ou alteradas
            for pos, (name, paths) in enumerate(playlists.items()):
                r = rows.get(name)
                pid = r["id"] if r else new_id()
                if not r:
                    self.con.execute("INSERT INTO playlists (id, name, kind, pos, rev) "
                                     "VALUES (?, ?, 'playlist', ?, ?)", (pid, name, pos, rev))
                elif r["pos"] != pos:
                    self.con.execute("UPDATE playlists SET pos = ?, rev = ? WHERE id = ?", (pos, rev, pid))
                self._write_items(pid, paths, old_items.get(pid), rev)
            # favoritas
            if not self.con.execute("SELECT 1 FROM playlists WHERE id = ?", (FAVORITES_ID,)).fetchone():
                self.con.execute("INSERT INTO playlists (id, name, kind, pos, rev) "
                                 "VALUES (?, 'Favoritas', 'favorites', -1, ?)", (FAVORITES_ID, rev))
            self._write_items(FAVORITES_ID, favorites, old_items.get(FAVORITES_ID), rev)
            self._lists_written(rev)
            self.list_ids = {r["name"]: r["id"] for r in self.con.execute(
                "SELECT id, name FROM playlists WHERE kind = 'playlist'")}
        self._saved_lists = self._snapshot(playlists, favorites) if joined else snap
        return joined

    @staticmethod
    def _join3(base, mine, theirs):
        """Junta uma lista mudada nos dois lados (chaves de música). O que um lado tirou sai,
        o que um lado pôs entra (sem repetir). Se só um lado mudou, vale ele inteiro (com a
        ordem nova); se os dois mudaram, fica a ordem de `theirs` com as adições de `mine` no fim."""
        if mine == base:
            return list(theirs)
        if theirs == base:
            return list(mine)
        gone = set(base) - set(mine)
        out = [k for k in theirs if k not in gone]
        have, b = set(out), set(base)
        out += [k for k in mine if k not in b and k not in have and not have.add(k)]
        return out

    def _join_outside(self, playlists, favorites):
        """O celular mudou as playlists depois da última leitura do app: junta
        base (o que o app leu/gravou por último) + memória do app + banco atual."""
        base_lists, base_fav = self._saved_lists
        base = dict(base_lists)
        path_of = {r[0]: r[1] for r in self.con.execute("SELECT pkey, path FROM tracks")}
        mine_paths = {norm(p): p for ps in [*playlists.values(), favorites] for p in ps}
        to_path = lambda keys: [mine_paths.get(k) or path_of[k] for k in keys]
        theirs = []  # [(id, nome, chaves)] na ordem do banco
        for pl in self.con.execute("SELECT id, name FROM playlists WHERE kind = 'playlist' ORDER BY pos, name"):
            keys = [r[0] for r in self.con.execute(
                "SELECT t.pkey FROM items i JOIN tracks t ON t.id = i.track_id "
                "WHERE i.playlist_id = ? ORDER BY i.pos", (pl["id"],))]
            theirs.append((pl["id"], pl["name"], keys))
        theirs_fav = [r[0] for r in self.con.execute(
            "SELECT t.pkey FROM items i JOIN tracks t ON t.id = i.track_id "
            "WHERE i.playlist_id = ? ORDER BY i.pos", (FAVORITES_ID,))]
        base_name = {pid: n for n, pid in self.list_ids.items()}  # ID -> nome na base
        out = {}
        for pid, name, keys in theirs:
            bname = base_name.get(pid)
            if bname is None or bname not in base:  # criada no celular
                out[name] = to_path(keys)
            elif bname in playlists:  # nos dois lados: junta
                mine = [norm(p) for p in playlists[bname]]
                out[name] = to_path(self._join3(list(base[bname]), mine, keys))
            # senão: apagada no app do PC -> continua apagada
        for name, paths in playlists.items():  # criadas no app do PC
            if name not in base and name not in out:
                out[name] = paths
        fav = to_path(self._join3(list(base_fav), [norm(p) for p in favorites], theirs_fav))
        return out, fav

    def _lists_written(self, rev):
        """Esta conexão mudou as playlists (dentro da transação)."""
        self.set_meta(LISTS_KEY, str(rev))
        self._lists_seen = str(rev)

    def lists_changed(self):
        """As playlists mudaram por fora (pelo celular, via servidor) desde a última vez que
        esta conexão as leu ou gravou."""
        return self.get_meta(LISTS_KEY) != self._lists_seen

    def uploads_changed(self):
        """Chegaram músicas novas do celular desde a última conferência (e marca como vistas)."""
        cur = self.get_meta(UPLOADS_KEY)
        if cur == self._uploads_seen:
            return False
        self._uploads_seen = cur
        return True

    # ------------------------------------------------- mudanças vindas do celular
    def find_fp(self, size, fp):
        """ID de uma música (com o arquivo no lugar) com esta impressão digital, ou None."""
        row = self.con.execute("SELECT id FROM tracks WHERE size = ? AND fp = ? AND missing = 0 "
                               "LIMIT 1", (size, fp)).fetchone()
        return row[0] if row else None

    def add_track(self, path, tid):
        """Registra uma música que chegou do celular, com o ID que ela já tinha lá."""
        size, fp = fingerprint(path)
        with self.con:
            rev = self._bump()
            self.con.execute(
                "INSERT INTO tracks (id, path, pkey, size, fp, missing, added, rev) "
                "VALUES (?, ?, ?, ?, ?, 0, ?, ?)",
                (tid, os.path.normpath(path), norm(path), size, fp, time.time(), rev))
            self.set_meta(UPLOADS_KEY, str(rev))
        return tid

    def restore_track(self, tid, path):
        """Uma música que tinha sumido do PC (apagada) voltou pelo celular, com o mesmo ID:
        continua nas mesmas playlists."""
        size, fp = fingerprint(path)
        with self.con:
            rev = self._bump()
            self.con.execute("UPDATE tracks SET path = ?, pkey = ?, size = ?, fp = ?, missing = 0, rev = ? "
                             "WHERE id = ?", (os.path.normpath(path), norm(path), size, fp, rev, tid))
            self.set_meta(UPLOADS_KEY, str(rev))
            self.set_meta(LISTS_KEY, str(rev))  # o app do PC relê os caminhos das listas
        return tid

    def path_taken(self, path, except_id=None):
        """Outra música do banco já usa este caminho."""
        return self.con.execute("SELECT 1 FROM tracks WHERE pkey = ? AND id != ?",
                                (norm(path), except_id or "")).fetchone() is not None

    def erased_ids(self):
        """Músicas apagadas de propósito ("Apagar dos dois lados"): o celular apaga também."""
        return [r[0] for r in self.con.execute("SELECT id FROM deleted WHERE kind = 'erased'")]

    def erase_track(self, tid):
        """"Apagar dos dois lados": a música, a letra e as traduções vão para a Lixeira do
        Windows (dá para recuperar), e a música sai do banco e de todas as playlists.
        Devolve False se ela não existia. Erro ao mover os arquivos -> OSError (nada muda)."""
        from . import lrc
        row = self.track(tid)
        if row is None:
            return False
        files = [p for p in [row["path"], *lrc.companion_paths(row["path"])] if os.path.exists(p)]
        if files:
            to_recycle_bin(files)
        with self.con:
            rev = self._bump()
            for (pid,) in self.con.execute("SELECT DISTINCT playlist_id FROM items WHERE track_id = ?",
                                           (tid,)).fetchall():
                self._set_items(pid, [t for t in self._items(pid) if t != tid], rev)
            self.con.execute("DELETE FROM tracks WHERE id = ?", (tid,))
            self._mark_deleted("erased", tid, rev)
            self.set_meta(UPLOADS_KEY, str(rev))
            self.set_meta(LISTS_KEY, str(rev))
        return True

    @staticmethod
    def clean_name(name):
        if not isinstance(name, str):
            return ""
        return " ".join(CTRL_RE.sub(" ", name).split())[:NAME_MAX]

    def _free_name(self, name, pid):
        """Nome de playlist que ainda não existe (as playlists do PC são achadas pelo nome)."""
        taken = {r[0] for r in self.con.execute(
            "SELECT name FROM playlists WHERE kind = 'playlist' AND id != ?", (pid,))}
        if name not in taken and not name.startswith("__"):
            return name
        n = 1
        while True:
            cand = f"{name} (celular)" if n == 1 else f"{name} (celular {n})"
            if cand not in taken:
                return cand
            n += 1

    def _items(self, pid):
        return [r[0] for r in self.con.execute(
            "SELECT track_id FROM items WHERE playlist_id = ? ORDER BY pos", (pid,))]

    def _set_items(self, pid, ids, rev):
        self.con.execute("DELETE FROM items WHERE playlist_id = ?", (pid,))
        self.con.executemany("INSERT INTO items (playlist_id, pos, track_id) VALUES (?, ?, ?)",
                             [(pid, i, t) for i, t in enumerate(ids)])
        self.con.execute("UPDATE playlists SET rev = ? WHERE id = ?", (rev, pid))

    def apply_changes(self, changes):
        """Aplica as mudanças feitas no celular nas playlists e favoritas, na ordem.
        Cada uma: {"op": create|rename|delete|add|remove, "list": ID, "name", "tracks"}.
        É assim que as playlists mudadas dos dois lados se juntam: o que foi adicionado no
        celular entra (sem repetir), o que foi tirado sai. IDs de música desconhecidos são
        ignorados. Devolve quantas mudaram algo."""
        applied = 0
        with self.con:
            rev = self._bump()
            known = {r[0] for r in self.con.execute("SELECT id FROM tracks")}
            for c in changes:
                if not isinstance(c, dict):
                    continue
                op, pid = c.get("op"), c.get("list")
                if not isinstance(pid, str) or not (pid == FAVORITES_ID or ID_RE.match(pid)):
                    continue
                row = self.con.execute("SELECT kind FROM playlists WHERE id = ?", (pid,)).fetchone()
                if row is None and pid == FAVORITES_ID and op in ("add", "remove"):
                    self.con.execute("INSERT INTO playlists (id, name, kind, pos, rev) "
                                     "VALUES (?, 'Favoritas', 'favorites', -1, ?)", (pid, rev))
                    row = {"kind": "favorites"}
                tracks = [t for t in (c.get("tracks") or []) if isinstance(t, str)]
                if op == "create":
                    name = self.clean_name(c.get("name")) or "Nova playlist"
                    if row is None and pid != FAVORITES_ID:
                        pos = self.con.execute("SELECT COALESCE(MAX(pos), -1) + 1 FROM playlists").fetchone()[0]
                        self.con.execute("INSERT INTO playlists (id, name, kind, pos, rev) "
                                         "VALUES (?, ?, 'playlist', ?, ?)",
                                         (pid, self._free_name(name, pid), pos, rev))
                        self.con.execute("DELETE FROM deleted WHERE kind = 'playlist' AND id = ?", (pid,))
                        applied += 1
                elif row is None:
                    continue  # playlist apagada no PC: a mudança não tem onde entrar
                elif op == "rename":
                    name = self.clean_name(c.get("name"))
                    if name and row["kind"] == "playlist":
                        self.con.execute("UPDATE playlists SET name = ?, rev = ? WHERE id = ?",
                                         (self._free_name(name, pid), rev, pid))
                        applied += 1
                elif op == "delete":
                    if row["kind"] == "playlist":
                        self.con.execute("DELETE FROM playlists WHERE id = ?", (pid,))
                        self._mark_deleted("playlist", pid, rev)
                        applied += 1
                elif op == "add":
                    have = self._items(pid)
                    seen = set(have)
                    new = [t for t in tracks if t in known and t not in seen and not seen.add(t)]
                    if new:
                        self._set_items(pid, have + new, rev)
                        applied += 1
                elif op == "remove":
                    have = self._items(pid)
                    drop = set(tracks)
                    if drop & set(have):
                        self._set_items(pid, [t for t in have if t not in drop], rev)
                        applied += 1
            if applied:
                self.set_meta(LISTS_KEY, str(rev))  # o app do PC vê e recarrega as listas
        return applied

    def _write_items(self, pid, paths, old_keys, rev):
        if old_keys is not None and [norm(p) for p in paths] == old_keys:
            return
        self.con.execute("DELETE FROM items WHERE playlist_id = ?", (pid,))
        self.con.executemany("INSERT INTO items (playlist_id, pos, track_id) VALUES (?, ?, ?)",
                             [(pid, i, self.track_id(p, rev)) for i, p in enumerate(paths)])
        self.con.execute("UPDATE playlists SET rev = ? WHERE id = ?", (rev, pid))

    # ------------------------------------------------------- pasta e sessão
    def save_folder(self, folder):
        if folder == self._saved_folder:
            return
        with self.con:
            if self.get_meta("folder") != (folder or ""):
                self._bump()
                self.set_meta("folder", folder or "")
        self._saved_folder = folder

    def load_session(self, key="session_pc"):
        """Sessão com os IDs trocados pelos caminhos atuais (mesmo formato do app)."""
        try:
            s = json.loads(self.get_meta(key) or "{}")
        except ValueError:
            return {}
        if not isinstance(s, dict):
            return {}
        s["queue"] = [p for p in (self.path_of(t) for t in s.get("queue", [])) if p]
        s["current"] = self.path_of(s["current"]) if s.get("current") else None
        self._saved_session = None
        return s

    def save_session(self, data, key="session_pc"):
        """Grava a sessão trocando os caminhos (fila e música atual) por IDs."""
        s = dict(data)
        if s.get("queue"):
            ids = self.register(s["queue"])
            s["queue"] = [ids[norm(p)] for p in s["queue"]]
        if s.get("current"):
            s["current"] = self.register([s["current"]])[norm(s["current"])]
        s.pop("updated", None)
        text = json.dumps(s, ensure_ascii=False, sort_keys=True)
        if self._saved_session is None:  # primeira gravação desta execução: compara com o banco
            try:
                old = json.loads(self.get_meta(key) or "{}")
                old.pop("updated", None)
                self._saved_session = json.dumps(old, ensure_ascii=False, sort_keys=True)
            except (ValueError, AttributeError):
                pass
        if text == self._saved_session:
            return
        # "updated": quando a sessão mudou (o celular compara com a dele para oferecer
        # "continuar de onde parou no PC"); fica fora da comparação acima
        stored = json.dumps({**s, "updated": round(time.time())}, ensure_ascii=False,
                            sort_keys=True)
        with self.con:
            self.set_meta(key, stored)  # a sessão não muda a revisão (muda a cada 10 s tocando)
        self._saved_session = text

    # -------------------------------------------------------------- migração
    def migrated(self):
        return self.get_meta("migrated") == "1"

    def migrate_from_config(self, cfg):
        """Primeira execução: traz playlists, favoritas, pasta e sessão do config.json
        (onde ficavam como caminhos)."""
        playlists = cfg.get("playlists") or {}
        favorites = cfg.get("favorites") or []
        if not isinstance(playlists, dict):
            playlists = {}
        playlists = {str(n): [p for p in ps if isinstance(p, str)]
                     for n, ps in playlists.items() if isinstance(ps, list)}
        favorites = [p for p in favorites if isinstance(p, str)]
        self._saved_lists = None
        self.save_lists(playlists, favorites)
        self.save_folder(cfg.get("folder") or "")
        session = cfg.get("session")
        if isinstance(session, dict):
            session = dict(session)
            session["queue"] = [p for p in session.get("queue", []) if isinstance(p, str)]
            if not isinstance(session.get("current"), str):
                session["current"] = None
            self.save_session(session)
        with self.con:
            self.set_meta("migrated", "1")

    # ---------------------------------------------------------- informações
    def stats(self):
        q = lambda sql: self.con.execute(sql).fetchone()[0]
        return {"tracks": q("SELECT COUNT(*) FROM tracks"),
                "missing": q("SELECT COUNT(*) FROM tracks WHERE missing = 1"),
                "playlists": q("SELECT COUNT(*) FROM playlists WHERE kind = 'playlist'"),
                "favorites": q(f"SELECT COUNT(*) FROM items WHERE playlist_id = '{FAVORITES_ID}'"),
                "rev": self.revision()}
