"""Modelo de uma música (arquivo) e renomeação segura em lote."""
import os
import uuid

from .constants import PREFIX_RE


class Track:
    def __init__(self, path):
        self.path = os.path.normpath(path)
        stem, self.ext = os.path.splitext(os.path.basename(self.path))
        m = PREFIX_RE.match(stem)
        self.old_num = m.group(1) if m else ""
        self.title = m.group(2).strip() if m else stem.strip()
        if " - " in self.title:
            self.artist, self.song = [s.strip() for s in self.title.split(" - ", 1)]
        else:
            self.artist, self.song = "", self.title

    def new_name(self, number, pad):
        return f"{number:0{pad}d} - {self.title}{self.ext}"


def safe_rename(pairs):
    """Renomeia vários arquivos em duas fases (via nomes temporários),
    evitando colisões como 0002 -> 0003 enquanto 0003 ainda existe.
    Faz rollback se algo falhar."""
    pairs = [(s, d) for s, d in pairs if s != d]
    if not pairs:
        return
    staged = []
    try:
        for i, (s, d) in enumerate(pairs):
            tmp = os.path.join(os.path.dirname(s), f".tmp_{uuid.uuid4().hex}_{i}")
            os.rename(s, tmp)
            staged.append((tmp, s, d))
    except Exception:
        for tmp, s, _ in staged:
            os.rename(tmp, s)
        raise
    finished = []
    try:
        for tmp, s, d in staged:
            os.rename(tmp, d)
            finished.append((tmp, s, d))
    except Exception:
        for _, s, d in finished:
            os.rename(d, s)
        for tmp, s, _ in staged[len(finished):]:
            os.rename(tmp, s)
        raise
