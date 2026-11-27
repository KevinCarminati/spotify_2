"""Letras no formato LRC: localizar, ler, interpretar e gravar.

Formato:   [00:12.34] Primeira frase
           [01:02.00][02:10.50] Refrão (a mesma frase em mais de um tempo)
           [offset:+300]   (ajuste geral em ms; positivo = a letra aparece antes)

A letra de cada música fica ao lado dela, com o mesmo nome e extensão .lrc.
Um arquivo sem nenhum tempo também é aceito: vira uma letra "sem marcação".
"""
import os
import re
from bisect import bisect_right

from .utils import atomic_write

MAX_BYTES = 1024 * 1024  # letras maiores que isso são recusadas (proteção contra arquivos estranhos)

TIME_RE = re.compile(r"\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]")
# tags de cabeçalho conhecidas: [ar:Artista], [offset:+300] ... (outras, como "[Refrão: X]", são letra)
META_RE = re.compile(r"^\[(ar|ti|al|au|by|re|ve|tool|lang|length|offset|#)\s*:(.*)\]$", re.I)
WORD_RE = re.compile(r"<\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?>")  # tempos por palavra (LRC "enhanced")
CTRL_RE = re.compile(r"[\x00-\x08\x0b-\x1f\x7f]")           # caracteres de controle (menos \t e \n)


def lyrics_path(audio_path):
    """Caminho do .lrc de uma música: mesmo nome, extensão .lrc."""
    return os.path.splitext(audio_path)[0] + ".lrc"


class Lyrics:
    def __init__(self, lines, synced, offset=0.0):
        self.lines = lines          # [(segundos ou None, texto)]
        self.synced = synced        # True se as frases têm tempo
        self.offset = offset        # segundos (positivo = a letra aparece antes)
        self.times = [t for t, _ in lines] if synced else []

    def index_at(self, pos):
        """Índice da frase que deve estar destacada na posição `pos` (segundos), ou -1."""
        if not self.synced:
            return -1
        return bisect_right(self.times, pos + self.offset) - 1


def _seconds(mm, ss, frac):
    return int(mm) * 60 + int(ss) + (int(frac) / 10 ** len(frac) if frac else 0.0)


def parse(text):
    """Interpreta o texto de um .lrc (ou .txt). Devolve Lyrics, ou None se não houver letra."""
    timed, plain, offset = [], [], 0.0
    for raw in text.split("\n"):
        line = raw.strip()
        if not line:
            plain.append("")
            continue
        times, pos = [], 0
        while True:
            m = TIME_RE.match(line, pos)
            if not m:
                break
            times.append(_seconds(*m.groups()))
            pos = m.end()
        if times:
            txt = WORD_RE.sub("", line[pos:]).strip()
            timed.extend((t, txt) for t in times)
            continue
        meta = META_RE.match(line)
        if meta:  # [ar:], [ti:], [al:], [by:], [offset:] ...
            if meta.group(1).lower() == "offset":
                try:
                    offset = int(meta.group(2).strip()) / 1000.0
                except ValueError:
                    pass
            continue
        plain.append(WORD_RE.sub("", line).strip())
    if timed:
        timed.sort(key=lambda x: x[0])  # sort estável: frases no mesmo tempo mantêm a ordem
        return Lyrics(timed, True, offset)
    while plain and not plain[0]:
        plain.pop(0)
    while plain and not plain[-1]:
        plain.pop()
    return Lyrics([(None, t) for t in plain], False) if plain else None


def read_text(path):
    """Lê um arquivo de letra como texto limpo (UTF-8, ou Windows-1252 se não for UTF-8)."""
    if os.path.getsize(path) > MAX_BYTES:
        raise ValueError("arquivo grande demais para ser uma letra (limite de 1 MB)")
    with open(path, "rb") as f:
        data = f.read(MAX_BYTES + 1)
    try:
        text = data.decode("utf-8-sig")
    except UnicodeDecodeError:
        text = data.decode("cp1252", errors="replace")
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    return CTRL_RE.sub("", text)


def load(audio_path):
    """Letra da música, ou None se ela não tiver .lrc."""
    path = lyrics_path(audio_path)
    if not os.path.isfile(path):
        return None
    return parse(read_text(path))


def save_text(audio_path, text):
    """Grava a letra ao lado da música (de forma atômica)."""
    atomic_write(lyrics_path(audio_path), text)


def companion_pairs(pairs):
    """Para renomeações de áudio [(origem, destino)], devolve as renomeações dos .lrc
    que existem, para que a letra acompanhe a música."""
    out, seen = [], set()
    for s, d in pairs:
        ls, ld = lyrics_path(s), lyrics_path(d)
        key = os.path.normcase(os.path.normpath(ls))
        if key in seen or ls == ld or not os.path.isfile(ls):
            continue
        seen.add(key)
        out.append((ls, ld))
    return out


# ---------------------------------------------------------------- gravação (editor)
def format_time(sec):
    """Segundos -> "mm:ss.cc" (formato dos tempos do LRC)."""
    cs = int(round(max(0.0, sec) * 100))
    return f"{cs // 6000:02d}:{cs // 100 % 60:02d}.{cs % 100:02d}"


def split_line(line):
    """Separa uma linha de .lrc em (tempos, texto). Sem tempos: ([], linha)."""
    line = line.strip()
    times, pos = [], 0
    while True:
        m = TIME_RE.match(line, pos)
        if not m:
            break
        times.append(_seconds(*m.groups()))
        pos = m.end()
    return times, WORD_RE.sub("", line[pos:]).strip()


def header_tag(line):
    """("nome", "valor") se a linha for uma tag de cabeçalho ([ar:...], [offset:...]), senão None."""
    m = META_RE.match(line.strip())
    return (m.group(1).lower(), m.group(2).strip()) if m else None


def clean_tag(value):
    return CTRL_RE.sub("", str(value)).replace("[", "(").replace("]", ")").replace("\n", " ").strip()


def format_lrc(rows, offset=0.0, headers=()):
    """Gera o texto de um .lrc.

    rows: [(segundos ou None, texto, linha_em_branco_antes)]. Se nenhuma frase tiver tempo,
          a letra é gravada como texto simples (sem marcação). Frases sem tempo numa letra
          sincronizada ficam de fora (o formato não tem como mostrá-las).
    offset: ajuste geral em segundos (positivo = a letra aparece antes).
    headers: [(nome, valor)] de cabeçalho, ex.: [("ar", "Artista")]. "offset" é ignorado aqui.
    """
    synced = any(t is not None for t, _, _ in rows)
    out = [f"[{k}:{clean_tag(v)}]" for k, v in headers if k != "offset"]
    ms = int(round(offset * 1000))
    if synced and ms:
        out.append(f"[offset:{ms:+d}]")
    if out:
        out.append("")
    body = []
    for t, text, blank in rows:
        if synced and t is None:
            continue
        if blank and body:
            body.append("")
        text = CTRL_RE.sub("", text.replace("\n", " ")).strip()
        body.append(f"[{format_time(t)}]{text}" if synced else text)
    return "\n".join(out + body) + "\n"


EDITOR_TAG = "Spotify 2 - editor"  # valor de [re:] nas letras salvas pelo editor


def is_hand_edited(audio_path):
    """True se a letra da música foi salva pelo editor (editada/sincronizada à mão)."""
    try:
        text = read_text(lyrics_path(audio_path))
    except (OSError, ValueError):
        return False
    for line in text.split("\n"):
        tag = header_tag(line)
        if tag and tag[0] == "re" and tag[1] == EDITOR_TAG:
            return True
    return False
