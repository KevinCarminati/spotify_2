"""Busca de letras no LRCLIB (https://lrclib.net), um banco de letras aberto e gratuito.

Segurança:
- só HTTPS (redirecionamentos para HTTP são recusados), com tempo limite;
- só o texto da busca é enviado (nunca caminhos de arquivo ou dados do computador);
- a resposta tem tamanho máximo e cada campo é conferido e limpo antes de ser usado.
"""
import json
import socket
import unicodedata
import urllib.error
import urllib.parse
import urllib.request

from .lrc import CTRL_RE

API = "https://lrclib.net/api/search"
USER_AGENT = "Spotify2/1.0 (player de musica local)"
TIMEOUT = 8                   # segundos
MAX_RESPONSE = 4 * 1024 * 1024
MAX_LYRICS = 200_000          # caracteres por letra
MAX_RESULTS = 30
DUR_TOLERANCE = 2.0           # segundos de diferença para considerar "a mesma versão"


class SearchError(Exception):
    """Erro com mensagem pronta para mostrar ao usuário."""


class Result:
    def __init__(self, track, artist, album, duration, instrumental, synced, plain):
        self.track, self.artist, self.album = track, artist, album
        self.duration = duration          # segundos (0 = desconhecida)
        self.instrumental = instrumental
        self.synced = synced              # texto LRC com tempos, ou None
        self.plain = plain                # texto simples, ou None

    @property
    def has_lyrics(self):
        return bool(self.synced or self.plain)

    @property
    def kind(self):
        if self.synced:
            return "sincronizada"
        if self.plain:
            return "só texto"
        return "instrumental" if self.instrumental else "sem letra"


class _HttpsOnly(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if not newurl.lower().startswith("https://"):
            raise urllib.error.HTTPError(newurl, code, "redirecionamento inseguro recusado", headers, fp)
        return super().redirect_request(req, fp, code, msg, headers, newurl)


_opener = urllib.request.build_opener(_HttpsOnly)


# ---------------------------------------------------------------- limpeza
def _line(v, limit=300):
    """Campo de uma linha só (título, artista, álbum)."""
    if not isinstance(v, str):
        return ""
    v = CTRL_RE.sub("", v.replace("\r", " ").replace("\n", " ").replace("\t", " "))
    return " ".join(v.split())[:limit]


def _lyrics(v):
    if not isinstance(v, str) or len(v) > MAX_LYRICS:
        return None
    v = CTRL_RE.sub("", v.replace("\r\n", "\n").replace("\r", "\n")).strip()
    return v or None


def _duration(v):
    if isinstance(v, bool) or not isinstance(v, (int, float)):
        return 0.0
    return float(v) if 0 < v < 24 * 3600 else 0.0


def simplify(text):
    """Texto para comparação: sem acentos, minúsculo, só letras e números."""
    text = unicodedata.normalize("NFKD", text.lower())
    return "".join(ch for ch in text if ch.isalnum())


# ---------------------------------------------------------------- busca
def search(query=None, track=None, artist=None):
    """Busca por texto livre (`query`) ou por título/artista. Devolve uma lista de Result.
    Feita para rodar fora da thread da interface (pode demorar até TIMEOUT segundos)."""
    params = {}
    if query:
        params["q"] = query.strip()[:200]
    if track:
        params["track_name"] = track.strip()[:200]
    if artist:
        params["artist_name"] = artist.strip()[:200]
    if not any(params.values()):
        raise SearchError("digite o nome da música para buscar")
    req = urllib.request.Request(f"{API}?{urllib.parse.urlencode(params)}",
                                 headers={"User-Agent": USER_AGENT, "Accept": "application/json"})
    try:
        with _opener.open(req, timeout=TIMEOUT) as resp:
            data = resp.read(MAX_RESPONSE + 1)
    except urllib.error.HTTPError as e:
        raise SearchError(f"o site de letras respondeu com erro {e.code}") from None
    except (socket.timeout, TimeoutError):
        raise SearchError("o site de letras demorou demais para responder") from None
    except urllib.error.URLError as e:
        if isinstance(e.reason, (socket.timeout, TimeoutError)):
            raise SearchError("o site de letras demorou demais para responder") from None
        raise SearchError("sem conexão com a internet (ou o site de letras está fora do ar)") from None
    except OSError:
        raise SearchError("falha de conexão com o site de letras") from None
    if len(data) > MAX_RESPONSE:
        raise SearchError("resposta grande demais do site de letras")
    try:
        items = json.loads(data.decode("utf-8"))
    except (UnicodeDecodeError, ValueError):
        raise SearchError("resposta inválida do site de letras") from None
    if not isinstance(items, list):
        raise SearchError("resposta inválida do site de letras")
    out = []
    for it in items[:MAX_RESULTS]:
        if not isinstance(it, dict):
            continue
        r = Result(_line(it.get("trackName") or it.get("name")), _line(it.get("artistName")),
                   _line(it.get("albumName")), _duration(it.get("duration")),
                   it.get("instrumental") is True,
                   _lyrics(it.get("syncedLyrics")), _lyrics(it.get("plainLyrics")))
        if r.track:
            out.append(r)
    return out


# ---------------------------------------------------------------- escolha
def duration_match(r, length):
    return length > 0 and r.duration > 0 and abs(r.duration - length) <= DUR_TOLERANCE


def rank(results, length):
    """Ordena: duração igual à do arquivo primeiro, depois sincronizadas, depois só texto."""
    return sorted(results, key=lambda r: (not duration_match(r, length), not r.has_lyrics,
                                          r.synced is None,
                                          abs(r.duration - length) if length > 0 and r.duration else 0))


def confident_match(results, artist, song, length):
    """Para a busca automática: devolve o resultado só se não houver dúvida (mesmo título,
    mesmo artista, duração batendo). Se houver mais de um artista possível, devolve None."""
    want_t, want_a = simplify(song), simplify(artist)
    cands = [r for r in results
             if r.has_lyrics and not r.instrumental and duration_match(r, length)
             and simplify(r.track) == want_t and (not want_a or simplify(r.artist) == want_a)]
    if not cands or len({simplify(r.artist) for r in cands}) != 1:
        return None
    return min(cands, key=lambda r: (r.synced is None, abs(r.duration - length)))


def _tag(v):
    return v.replace("[", "(").replace("]", ")")


def to_lrc(r):
    """Texto do .lrc a salvar, com cabeçalho de identificação."""
    head = [f"[ar:{_tag(r.artist)}]", f"[ti:{_tag(r.track)}]"]
    if r.album:
        head.append(f"[al:{_tag(r.album)}]")
    if r.duration:
        sec = int(round(r.duration))
        head.append(f"[length:{sec // 60:02d}:{sec % 60:02d}]")
    head.append("[re:Spotify 2 - LRCLIB]")
    return "\n".join(head) + "\n\n" + (r.synced or r.plain or "") + "\n"
