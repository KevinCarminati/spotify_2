"""Servidor para ouvir as músicas no celular (FastAPI + uvicorn).

Roda num processo separado da janela (`organizador_musicas.py --servidor`), para continuar
funcionando com o app fechado. Lê o mesmo banco do app (biblioteca.db).

Segurança:
- Escuta só no IP do Tailscale (100.64.0.0/10), nunca em todas as interfaces. Sem Tailscale,
  não liga (a menos que um --host seja passado, como 127.0.0.1 nos testes).
- Toda rota, menos a de login, exige a senha de acesso (token): no cabeçalho
  "Authorization: Bearer <token>" (app do celular) ou no cookie criado pela página de login
  (navegador). Comparação em tempo constante.
- As músicas são pedidas pelo ID do banco, nunca por caminho: não há como pedir um arquivo
  fora da biblioteca.
- Escrita (API versão 2, sincronização com o celular): músicas novas do celular só entram
  na pasta escolhida para elas (nome limpo, nunca um caminho vindo de fora, sem substituir
  arquivo existente, até 1 GB, só mp3/wav/ogg/flac); letras só são gravadas ao lado de uma
  música do banco que ainda não tem letra (nunca substitui); playlists mudam só pelas
  operações de apply_changes. "Apagar dos dois lados" (DELETE /api/tracks/ID) manda os
  arquivos para a Lixeira do Windows (dá para recuperar), nunca apaga de vez.

Arquivos (em ~/.organizador_musicas):
- servidor.json: porta e senha de acesso (criada na primeira vez).
- servidor.estado.json: enquanto o servidor roda, o PID e o endereço (o app lê para mostrar
  a situação nas Configurações). Também guarda o último erro ao ligar.
- servidor.log: registro (até 1 MB, mais um arquivo antigo).
"""
import argparse
import asyncio
import contextlib
import hmac
import ipaddress
import json
import logging
import logging.handlers
import os
import re
import secrets
import shutil
import signal
import socket
import subprocess
import sys
import time
from urllib.parse import parse_qs

from . import lrc
from .biblioteca import ID_RE, Biblioteca, DB_FILE, fingerprint
from .constants import APP_NAME, AUDIO_EXTS, CONFIG_DIR
from .track import Track
from .utils import atomic_write, norm

CONF_FILE = os.path.join(CONFIG_DIR, "servidor.json")
STATE_FILE = os.path.join(CONFIG_DIR, "servidor.estado.json")
LOG_FILE = os.path.join(CONFIG_DIR, "servidor.log")
DEFAULT_PORT = 8765
API_VERSION = 3  # 2: sincronização vinda do celular; 3: apagar dos dois lados e devolver o que sumiu
MAX_UPLOAD = 1024 ** 3
MAX_JSON = 2 * 1024 * 1024
# recusa músicas do celular se o disco ficar com menos que isso (a variável é só para testes)
MIN_FREE = int(os.environ.get("SPOTIFY2_MIN_FREE") or 5 * 1024 ** 3)
LOW_SPACE = "O PC está com pouco espaço (menos de 5 GB livres). Libere espaço para receber as músicas do celular."
COOKIE = "s2_token"
TAILSCALE_NET = ipaddress.ip_network("100.64.0.0/10")
MEDIA_TYPES = {".mp3": "audio/mpeg", ".wav": "audio/wav", ".ogg": "audio/ogg", ".flac": "audio/flac"}

log = logging.getLogger("spotify2.servidor")


# ------------------------------------------------------------ configuração
DPAPI_ENTROPY = b"Spotify2-servidor-senha"


def _dpapi(data, protect):
    """Criptografa/descriptografa com a proteção de dados do Windows (DPAPI): só o mesmo
    usuário, no mesmo PC, consegue abrir. Erro -> OSError."""
    import ctypes
    from ctypes import wintypes

    class Blob(ctypes.Structure):
        _fields_ = [("cbData", wintypes.DWORD), ("pbData", ctypes.POINTER(ctypes.c_char))]

    def blob(b):
        buf = ctypes.create_string_buffer(b, len(b))
        return Blob(len(b), ctypes.cast(buf, ctypes.POINTER(ctypes.c_char))), buf

    crypt32, k32 = ctypes.windll.crypt32, ctypes.windll.kernel32
    (inp, _b1), (ent, _b2), out = blob(data), blob(DPAPI_ENTROPY), Blob()
    fn = crypt32.CryptProtectData if protect else crypt32.CryptUnprotectData
    if not fn(ctypes.byref(inp), None, ctypes.byref(ent), None, None, 0x1, ctypes.byref(out)):
        raise OSError("DPAPI falhou")
    try:
        return ctypes.string_at(out.pbData, out.cbData)
    finally:
        k32.LocalFree(out.pbData)


def load_conf():
    """Porta e senha de acesso. Cria a senha na primeira vez. No Windows, a senha fica
    criptografada no arquivo ("token_dpapi"); a versão antiga, em texto ("token"), é
    convertida na primeira leitura."""
    import base64
    try:
        with open(CONF_FILE, encoding="utf-8") as f:
            conf = json.load(f)
        if not isinstance(conf, dict):
            conf = {}
    except (OSError, ValueError):
        conf = {}
    changed = False
    enc = conf.pop("token_dpapi", None)
    if isinstance(enc, str):
        try:
            conf["token"] = _dpapi(base64.b64decode(enc), False).decode("utf-8")
        except (OSError, ValueError):
            conf.pop("token", None)  # outro usuário/PC: gera uma senha nova
    elif isinstance(conf.get("token"), str) and os.name == "nt":
        changed = True  # senha antiga em texto: regrava criptografada
    if not isinstance(conf.get("token"), str) or len(conf["token"]) < 20:
        conf["token"] = secrets.token_urlsafe(24)
        changed = True
    if not isinstance(conf.get("port"), int) or not 1024 <= conf["port"] <= 65535:
        conf["port"] = DEFAULT_PORT
        changed = True
    if changed:
        save_conf(conf)
    return conf


def save_conf(conf):
    import base64
    os.makedirs(CONFIG_DIR, exist_ok=True)
    out = dict(conf)
    if os.name == "nt" and isinstance(out.get("token"), str):
        out["token_dpapi"] = base64.b64encode(_dpapi(out.pop("token").encode("utf-8"), True)).decode("ascii")
    atomic_write(CONF_FILE, json.dumps(out, indent=2))


def new_token():
    """Troca a senha de acesso (o celular precisa entrar de novo)."""
    conf = load_conf()
    conf["token"] = secrets.token_urlsafe(24)
    save_conf(conf)
    return conf["token"]


# ------------------------------------------------- músicas vindas do celular
def upload_folder_setting():
    """Pasta escolhida para as músicas vindas do celular ("" = a pasta da biblioteca)."""
    v = load_conf().get("upload_folder")
    return v if isinstance(v, str) else ""


def set_upload_folder(path):
    conf = load_conf()
    if path:
        conf["upload_folder"] = os.path.normpath(path)
    else:
        conf.pop("upload_folder", None)
    save_conf(conf)


def upload_folder(db):
    """Onde gravar as músicas vindas do celular: a pasta escolhida, ou a da biblioteca (aí
    elas aparecem na Biblioteca do PC como as outras). None se nenhuma existir."""
    for d in (upload_folder_setting(), db.get_meta("folder") or ""):
        if d and os.path.isdir(d):
            return d
    return None


BAD_CHARS = re.compile(r'[<>:"/\\|?*\x00-\x1f\x7f]')
RESERVED = {"con", "prn", "aux", "nul", *(f"com{i}" for i in range(10)), *(f"lpt{i}" for i in range(10))}


def safe_filename(name, ext):
    """Nome de arquivo seguro a partir do nome mandado pelo celular (só o nome, sem pastas)."""
    stem = os.path.splitext(os.path.basename(str(name).replace("\\", "/")))[0]
    stem = " ".join(BAD_CHARS.sub(" ", stem).split()).strip(" .")[:150].strip(" .")
    if not stem or stem.lower() in RESERVED or stem.startswith(".tmp_"):
        stem = "Música do celular"
    return stem + ext


def free_space(folder):
    try:
        return shutil.disk_usage(folder).free
    except OSError:
        return 0


def looks_like_audio(path, ext):
    """O arquivo é mesmo áudio do formato da extensão? Confere a assinatura do começo do
    arquivo e se o mutagen consegue ler a duração."""
    try:
        with open(path, "rb") as f:
            head = f.read(12)
    except OSError:
        return False
    if ext == ".mp3":
        sig = head[:3] == b"ID3" or (len(head) > 1 and head[0] == 0xFF and head[1] & 0xE0 == 0xE0)
    elif ext == ".wav":
        sig = head[:4] == b"RIFF" and head[8:12] == b"WAVE"
    elif ext == ".ogg":
        sig = head[:4] == b"OggS"
    elif ext == ".flac":
        sig = head[:4] == b"fLaC" or head[:3] == b"ID3"
    else:
        sig = False
    if not sig:
        return False
    try:
        from mutagen import File as MutagenFile
        audio = MutagenFile(path)
        return audio is not None and audio.info.length > 0
    except Exception:
        return False


def free_path(folder, filename, taken=lambda p: False):
    """Caminho que ainda não existe: "Nome.mp3", "Nome (2).mp3"... (nem no disco, nem
    no banco: `taken`)"""
    stem, ext = os.path.splitext(filename)
    path, n = os.path.join(folder, filename), 2
    while os.path.exists(path) or os.path.exists(lrc.lyrics_path(path)) or taken(path):
        path = os.path.join(folder, f"{stem} ({n}){ext}")
        n += 1
    return path


# ---------------------------------------------------------------- Tailscale
def is_tailscale(ip):
    try:
        return ipaddress.ip_address(ip) in TAILSCALE_NET
    except ValueError:
        return False


def tailscale_ip():
    """IPv4 deste PC na rede do Tailscale, ou None se o Tailscale não estiver ligado."""
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            if is_tailscale(info[4][0]):
                return info[4][0]
    except OSError:
        pass
    exe = shutil.which("tailscale") or r"C:\Program Files\Tailscale\tailscale.exe"
    if not os.path.isfile(exe):
        return None
    try:
        out = subprocess.run([exe, "ip", "-4"], capture_output=True, text=True, timeout=5,
                             creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0)).stdout
    except (OSError, subprocess.SubprocessError):
        return None
    for line in out.split():
        if is_tailscale(line.strip()):
            return line.strip()
    return None


# ------------------------------------------------- situação (para o app)
def pid_alive(pid):
    if not isinstance(pid, int) or pid <= 0:
        return False
    if os.name == "nt":  # os.kill(pid, 0) no Windows manda Ctrl+C: usar a API do sistema
        import ctypes
        k32 = ctypes.windll.kernel32
        h = k32.OpenProcess(0x1000, False, pid)  # PROCESS_QUERY_LIMITED_INFORMATION
        if not h:
            return False
        code = ctypes.c_ulong()
        ok = k32.GetExitCodeProcess(h, ctypes.byref(code))
        k32.CloseHandle(h)
        return bool(ok) and code.value == 259  # STILL_ACTIVE
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def read_state():
    try:
        with open(STATE_FILE, encoding="utf-8") as f:
            st = json.load(f)
        return st if isinstance(st, dict) else {}
    except (OSError, ValueError):
        return {}


def write_state(**st):
    os.makedirs(CONFIG_DIR, exist_ok=True)
    atomic_write(STATE_FILE, json.dumps(st, indent=2))


def status():
    """{"running": bool, "url": ..., "error": ...} para mostrar nas Configurações."""
    st = read_state()
    if st.get("pid") and pid_alive(st["pid"]):
        return {"running": True, "url": st.get("url"), "pid": st["pid"],
                "waiting": bool(st.get("waiting"))}
    return {"running": False, "error": st.get("error")}


def server_command(*extra):
    """Comando (lista) e pasta para ligar o servidor sem janela."""
    if getattr(sys, "frozen", False):  # .exe do PyInstaller
        return [sys.executable, "--servidor", *extra], os.path.dirname(sys.executable)
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    pyw = os.path.join(os.path.dirname(sys.executable), "pythonw.exe")
    return [pyw if os.path.isfile(pyw) else sys.executable,
            os.path.join(root, "organizador_musicas.py"), "--servidor", *extra], root


def start_process():
    """Liga o servidor num processo separado, sem janela, que continua com o app fechado."""
    cmd, cwd = server_command()
    flags = 0
    for name in ("CREATE_NO_WINDOW", "DETACHED_PROCESS", "CREATE_NEW_PROCESS_GROUP"):
        flags |= getattr(subprocess, name, 0)
    return subprocess.Popen(cmd, cwd=cwd, creationflags=flags, close_fds=True,
                            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL)


# ------------------------------------------- ligar sozinho (app / Windows)
RUN_KEY = r"Software\Microsoft\Windows\CurrentVersion\Run"
RUN_NAME = f"{APP_NAME} - servidor do celular"


def start_with_app():
    """Opção "Ligar ao abrir o app" (ligada por padrão)."""
    return load_conf().get("start_with_app", True) is not False


def set_start_with_app(on):
    conf = load_conf()
    conf["start_with_app"] = bool(on)
    save_conf(conf)


def windows_startup():
    """True se o servidor está na lista de programas que iniciam com o Windows."""
    if os.name != "nt":
        return False
    import winreg
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, RUN_KEY) as k:
            winreg.QueryValueEx(k, RUN_NAME)
        return True
    except OSError:
        return False


def set_windows_startup(on):
    """Coloca ou tira o servidor da inicialização do Windows (chave Run do usuário, sem
    precisar de administrador; aparece em Gerenciador de Tarefas > Aplicativos de
    inicialização)."""
    import winreg
    with winreg.CreateKey(winreg.HKEY_CURRENT_USER, RUN_KEY) as k:
        if on:
            cmd, _ = server_command("--ao-iniciar")
            winreg.SetValueEx(k, RUN_NAME, 0, winreg.REG_SZ, subprocess.list2cmdline(cmd))
        else:
            with contextlib.suppress(FileNotFoundError):
                winreg.DeleteValue(k, RUN_NAME)


def autostart():
    """Chamado ao abrir o app: liga o servidor se a opção estiver ligada e atualiza o
    caminho da inicialização do Windows (caso o app tenha mudado de pasta). Devolve True
    se ligou o servidor (aí o app o desliga ao fechar)."""
    with contextlib.suppress(OSError):
        if windows_startup():
            set_windows_startup(True)
    if start_with_app() and not status()["running"]:
        start_process()
        return True
    return False


def stop_process():
    st = read_state()
    pid = st.get("pid")
    if pid and pid_alive(pid):
        try:
            os.kill(pid, signal.SIGTERM)  # no Windows: TerminateProcess
        except OSError as e:
            return str(e)
    with contextlib.suppress(OSError):
        os.remove(STATE_FILE)
    return None


def connect_uri(url, token):
    """Texto do QR code que o app do celular lê para se conectar (endereço + senha)."""
    from urllib.parse import urlencode
    return "spotify2://conectar?" + urlencode({"url": url, "token": token})


# ---------------------------------------------------------------- dados
_media = {}  # (caminho, mtime, tamanho) -> (segundos, tem capa)


def find_cover(audio):
    """(bytes, tipo) da capa embutida num arquivo aberto pelo mutagen, ou None."""
    pics = getattr(audio, "pictures", None)  # FLAC
    if pics:
        return pics[0].data, pics[0].mime or "image/jpeg"
    tags = getattr(audio, "tags", None)
    if not tags:
        return None
    if hasattr(tags, "getall"):  # ID3 (MP3, WAV)
        apic = tags.getall("APIC")
        if apic:
            return apic[0].data, apic[0].mime or "image/jpeg"
        return None
    try:  # Ogg Vorbis: imagem em base64 no comentário METADATA_BLOCK_PICTURE
        vals = tags.get("metadata_block_picture") or []
        if vals:
            import base64
            from mutagen.flac import Picture
            p = Picture(base64.b64decode(vals[0]))
            return p.data, p.mime or "image/jpeg"
    except Exception:
        pass
    return None


def media_info(path):
    """(duração em segundos, tem capa embutida), com cache por arquivo."""
    try:
        stt = os.stat(path)
    except OSError:
        return None, False
    key = (path, stt.st_mtime, stt.st_size)
    if key not in _media:
        try:
            from mutagen import File as MutagenFile
            audio = MutagenFile(path)
            dur = round(float(audio.info.length), 2)
            try:
                has_cover = find_cover(audio) is not None
            except Exception:
                has_cover = False
            _media[key] = (dur, has_cover)
        except Exception:
            _media[key] = (None, False)
    return _media[key]


def duration(path):
    return media_info(path)[0]


def track_info(row):
    path = row["path"]
    t = Track(path)
    exists = not row["missing"] and os.path.isfile(path)
    dur, has_cover = media_info(path) if exists else (None, False)
    return {
        "id": row["id"], "title": t.song, "artist": t.artist, "num": t.old_num,
        "ext": t.ext.lower().lstrip("."), "size": row["size"],
        "duration": dur, "cover": has_cover,
        "missing": not exists,
        # o app do PC procurou e não achou (apagada, não só renomeada): o celular devolve
        "gone": bool(row["missing"]),
        "lyrics": exists and os.path.isfile(lrc.lyrics_path(path)),
        "translations": lrc.translations_available(path) if exists else [],
        "rev": row["rev"],
    }


def library_ids(db):
    """IDs das músicas da pasta da biblioteca, na ordem do app (número, depois título)."""
    folder = db.get_meta("folder") or ""
    if not folder or not os.path.isdir(folder):
        return folder, []
    files = [os.path.join(folder, f) for f in os.listdir(folder)
             if os.path.splitext(f)[1].lower() in AUDIO_EXTS and not f.startswith(".tmp_")]
    tracks = sorted((Track(p) for p in files),
                    key=lambda t: (int(t.old_num) if t.old_num else 10 ** 12, t.title.lower()))
    ids = db.register([t.path for t in tracks])
    return folder, [ids[norm(t.path)] for t in tracks]


def lyrics_json(path):
    lyr = lrc.load(path)
    if lyr is None:
        return None
    out = {"synced": lyr.synced, "offset": lyr.offset,
           "lines": [{"t": t, "text": txt} for t, txt in lyr.lines], "translations": {}}
    for lang in lrc.translations_available(path):
        res = lrc.load_translation(path, lang, lyr)
        if res:
            out["translations"][lang] = {"name": lrc.LANG_NAMES.get(lang, lang),
                                         "lines": res[0], "stale": res[1]}
    return out


# -------------------------------------------------------------- aplicação
def create_app(token, db_path=DB_FILE):
    from fastapi import FastAPI, HTTPException, Request
    from fastapi.responses import FileResponse, HTMLResponse, JSONResponse, RedirectResponse

    from .servidor_pagina import LOGIN_HTML, PLAYER_HTML

    app = FastAPI(title=APP_NAME, docs_url=None, redoc_url=None, openapi_url=None)

    @contextlib.contextmanager
    def open_db():
        db = Biblioteca(db_path)  # uma conexão por requisição (sqlite3 não divide entre threads)
        try:
            yield db
        finally:
            db.close()

    def authed(request):
        got = request.cookies.get(COOKIE, "")
        h = request.headers.get("authorization", "")
        if h.lower().startswith("bearer "):
            got = h[7:].strip()
        return bool(got) and hmac.compare_digest(got.encode(), token.encode())

    @app.middleware("http")
    async def guard(request: Request, call_next):
        public = request.url.path in ("/login", "/favicon.ico")
        if not public and not authed(request):
            if request.url.path.startswith("/api/"):
                await asyncio.sleep(1.0)  # atrasa tentativas repetidas, como no login
                return JSONResponse({"erro": "senha de acesso inválida"}, status_code=401)
            return RedirectResponse("/login", status_code=303)
        resp = await call_next(request)
        resp.headers["X-Content-Type-Options"] = "nosniff"
        resp.headers["Referrer-Policy"] = "no-referrer"
        resp.headers["X-Frame-Options"] = "DENY"
        return resp

    # ------------------------------------------------------- navegador
    @app.get("/login", response_class=HTMLResponse)
    def login_page():
        return LOGIN_HTML.replace("{{erro}}", "")

    @app.post("/login")
    async def login(request: Request):
        body = (await request.body())[:2048].decode("utf-8", "replace")
        got = (parse_qs(body).get("token") or [""])[0].strip()
        if not (got and hmac.compare_digest(got.encode(), token.encode())):
            log.warning("senha errada no login (%s)", request.client.host if request.client else "?")
            await asyncio.sleep(1.0)  # atrasa tentativas repetidas
            return HTMLResponse(LOGIN_HTML.replace("{{erro}}", "Senha incorreta."), status_code=401)
        resp = RedirectResponse("/", status_code=303)
        resp.set_cookie(COOKIE, token, max_age=365 * 24 * 3600, httponly=True, samesite="strict")
        return resp

    @app.get("/sair")
    def logout():
        resp = RedirectResponse("/login", status_code=303)
        resp.delete_cookie(COOKIE)
        return resp

    @app.get("/", response_class=HTMLResponse)
    def player_page():
        return PLAYER_HTML

    # ------------------------------------------------------------- API
    @app.get("/api/info")
    def info():
        with open_db() as db:
            return {"app": APP_NAME, "api": API_VERSION, "rev": db.revision(), **db.stats()}

    @app.get("/api/tracks")
    def tracks():
        with open_db() as db:
            library_ids(db)  # registra as músicas novas da pasta
            return {"rev": db.revision(), "tracks": [track_info(r) for r in db.tracks()],
                    "erased": db.erased_ids()}

    @app.get("/api/library")
    def library():
        with open_db() as db:
            folder, ids = library_ids(db)
            return {"folder": folder, "tracks": ids}

    @app.get("/api/playlists")
    def playlists():
        with open_db() as db:
            out = []
            for pl in db.con.execute("SELECT id, name, kind, rev FROM playlists ORDER BY pos, name"):
                ids = [r[0] for r in db.con.execute(
                    "SELECT track_id FROM items WHERE playlist_id = ? ORDER BY pos", (pl["id"],))]
                out.append({"id": pl["id"], "name": pl["name"], "kind": pl["kind"],
                            "rev": pl["rev"], "tracks": ids})
            return {"rev": db.revision(), "playlists": out}

    @app.get("/api/session")
    def session():
        with open_db() as db:
            try:
                return json.loads(db.get_meta("session_pc") or "{}")
            except ValueError:
                return {}

    def track_path(tid):
        with open_db() as db:
            path = db.path_of(tid)
        if not path or not os.path.isfile(path):
            raise HTTPException(404, "música não encontrada")
        return path

    @app.get("/api/tracks/{tid}/audio")
    def audio(tid: str):
        path = track_path(tid)
        ext = os.path.splitext(path)[1].lower()
        # FileResponse responde a "Range" (avançar a música sem baixar tudo)
        return FileResponse(path, media_type=MEDIA_TYPES.get(ext, "application/octet-stream"))

    @app.get("/api/tracks/{tid}/cover")
    def cover(tid: str):
        from fastapi.responses import Response
        from mutagen import File as MutagenFile
        path = track_path(tid)
        try:
            found = find_cover(MutagenFile(path))
        except Exception:
            found = None
        if not found:
            raise HTTPException(404, "esta música não tem capa")
        data, mime = found
        return Response(data, media_type=mime if mime.startswith("image/") else "image/jpeg",
                        headers={"Cache-Control": "private, max-age=86400"})

    @app.get("/api/tracks/{tid}/lyrics")
    def lyrics(tid: str):
        path = track_path(tid)
        try:
            data = lyrics_json(path)
        except (OSError, ValueError) as e:
            raise HTTPException(422, f"não foi possível ler a letra: {e}")
        if data is None:
            raise HTTPException(404, "esta música não tem letra")
        return data

    # ------------------------------------------- escrita (sincronização, versão 2)
    async def read_json(request):
        if int(request.headers.get("content-length") or 0) > MAX_JSON:
            raise HTTPException(413, "pedido grande demais")
        body = b""
        async for chunk in request.stream():
            body += chunk
            if len(body) > MAX_JSON:
                raise HTTPException(413, "pedido grande demais")
        try:
            data = json.loads(body.decode("utf-8"))
        except (UnicodeDecodeError, ValueError):
            raise HTTPException(400, "JSON inválido") from None
        if not isinstance(data, dict):
            raise HTTPException(400, "JSON inválido")
        return data

    @app.post("/api/tracks/match")
    async def match(request: Request):
        """Quais músicas do celular o PC já tem: {"tracks": [{id, size, hash}]} →
        {"ids": {id do celular: id no PC}}. Mesmo ID (já enviada antes) ou mesma impressão
        digital (a mesma música, que veio de outro jeito)."""
        items = (await read_json(request)).get("tracks")
        if not isinstance(items, list) or len(items) > 20000:
            raise HTTPException(400, "lista de músicas inválida")
        out = {}
        with open_db() as db:
            for it in items:
                tid = it.get("id") if isinstance(it, dict) else None
                if not isinstance(tid, str) or not ID_RE.match(tid):
                    continue
                row = db.track(tid)
                if row is not None and not row["missing"]:
                    out[tid] = tid
                    continue
                size, fp = it.get("size"), it.get("hash")
                if isinstance(size, int) and isinstance(fp, str):
                    found = db.find_fp(size, fp)
                    if found:
                        out[tid] = found
        return {"ids": out}

    @app.put("/api/tracks/{tid}/upload")
    async def upload(tid: str, request: Request, name: str = ""):
        """Recebe uma música do celular (corpo = o arquivo). Grava na pasta das músicas do
        celular com o mesmo ID. Devolve {"id": ID no PC, "new": se gravou agora}."""
        declared = request.headers.get("content-length")
        if declared and (not declared.isdigit() or int(declared) > MAX_UPLOAD):
            raise HTTPException(413, "arquivo grande demais")

        async def refuse(code, msg):
            # lê e descarta o que o celular está enviando antes de responder (responder no
            # meio do envio derruba a conexão, e o celular não veria a mensagem)
            async for _ in request.stream():
                pass
            raise HTTPException(code, msg)

        if not ID_RE.match(tid):
            await refuse(400, "ID inválido")
        ext = os.path.splitext(name)[1].lower()
        if ext not in AUDIO_EXTS:
            await refuse(415, "formato não aceito")
        with open_db() as db:
            row = db.track(tid)
            already = row is not None and not row["missing"]
            folder = upload_folder(db)
        if already:  # já veio antes (a resposta pode ter se perdido)
            async for _ in request.stream():
                pass
            return {"id": tid, "new": False}
        if not folder:
            await refuse(409, "Escolha a pasta das músicas no app do PC.")
        if free_space(folder) - int(declared or 0) < MIN_FREE:
            await refuse(507, LOW_SPACE)
        tmp = os.path.join(folder, f".tmp_{tid}_{secrets.token_hex(4)}{ext}")
        got = 0
        try:
            with open(tmp, "wb") as f:
                async for chunk in request.stream():
                    got += len(chunk)
                    if got > MAX_UPLOAD:
                        raise HTTPException(413, "arquivo grande demais")
                    f.write(chunk)
            if got == 0 or (declared and got != int(declared)):
                raise HTTPException(400, "envio incompleto")
            if free_space(folder) < MIN_FREE:  # sem tamanho declarado: confere depois
                raise HTTPException(507, LOW_SPACE)
            if not looks_like_audio(tmp, ext):
                raise HTTPException(415, "O arquivo não é uma música (ou está estragado).")
            size, fp = fingerprint(tmp)
            with open_db() as db:
                row = db.track(tid)
                if row is not None and not row["missing"]:
                    return {"id": tid, "new": False}
                same = db.find_fp(size, fp)
                if same:
                    return {"id": same, "new": False}
                dest = free_path(folder, safe_filename(name, ext), lambda p: db.path_taken(p, tid))
                os.rename(tmp, dest)  # não substitui: falha se o nome já existir
                if row is not None:  # tinha sumido do PC: volta com o mesmo ID e nas mesmas listas
                    db.restore_track(tid, dest)
                else:
                    db.add_track(dest, tid)
            log.info("música recebida do celular: %s", os.path.basename(dest))
            return {"id": tid, "new": True}
        finally:
            with contextlib.suppress(OSError):
                if os.path.exists(tmp):
                    os.remove(tmp)

    @app.delete("/api/tracks/{tid}")
    def erase(tid: str):
        """"Apagar dos dois lados" pedido pelo celular: a música (e a letra) vai para a
        Lixeira do PC e sai do banco e das playlists."""
        if not ID_RE.match(tid):
            raise HTTPException(400, "ID inválido")
        with open_db() as db:
            try:
                done = db.erase_track(tid)
            except OSError as e:
                log.warning("não foi possível apagar %s: %s", tid, e)
                raise HTTPException(409, "Não foi possível apagar no PC (a música está tocando no app do PC?). "
                                         "Tente de novo depois.") from None
        if done:
            log.info("música apagada a pedido do celular: %s", tid)
        return {"erased": done}

    @app.put("/api/tracks/{tid}/lyrics")
    async def put_lyrics(tid: str, request: Request):
        """Letra achada pelo celular ({"lrc": texto}). Só grava se a música ainda não tiver
        letra: nunca substitui (a do PC pode ter sido editada à mão)."""
        text = (await read_json(request)).get("lrc")
        if not isinstance(text, str) or not text.strip() or len(text.encode("utf-8")) > lrc.MAX_BYTES:
            raise HTTPException(400, "letra inválida")
        text = lrc.CTRL_RE.sub("", text.replace("\r\n", "\n").replace("\r", "\n"))
        if lrc.parse(text) is None:
            raise HTTPException(422, "letra vazia")
        path = track_path(tid)
        if os.path.exists(lrc.lyrics_path(path)):
            return {"saved": False}
        lrc.save_text(path, text)
        log.info("letra recebida do celular: %s", os.path.basename(lrc.lyrics_path(path)))
        return {"saved": True}

    @app.post("/api/playlists/changes")
    async def playlist_changes(request: Request):
        """Mudanças feitas no celular nas playlists (ver Biblioteca.apply_changes)."""
        changes = (await read_json(request)).get("changes")
        if not isinstance(changes, list) or len(changes) > 10000:
            raise HTTPException(400, "lista de mudanças inválida")
        with open_db() as db:
            n = db.apply_changes(changes)
            return {"applied": n, "rev": db.revision()}

    return app


# ------------------------------------------------------------------ main
def setup_logging():
    os.makedirs(CONFIG_DIR, exist_ok=True)
    h = logging.handlers.RotatingFileHandler(LOG_FILE, maxBytes=1_000_000, backupCount=1,
                                             encoding="utf-8")
    h.setFormatter(logging.Formatter("%(asctime)s %(levelname)s %(name)s: %(message)s"))
    root = logging.getLogger()
    root.addHandler(h)
    root.setLevel(logging.INFO)
    if sys.stderr:
        root.addHandler(logging.StreamHandler())


def main(argv=None):
    ap = argparse.ArgumentParser(prog="organizador_musicas.py --servidor")
    ap.add_argument("--servidor", action="store_true")
    ap.add_argument("--host", help="IP onde escutar (padrão: o IP do Tailscale)")
    ap.add_argument("--port", type=int)
    ap.add_argument("--ao-iniciar", action="store_true",
                    help="ligado pelo Windows ao entrar: espera o Tailscale ficar pronto")
    args = ap.parse_args(argv)
    setup_logging()

    st = status()
    if st["running"]:
        log.info("o servidor já está ligado (PID %s)", st["pid"])
        return 0
    conf = load_conf()
    host = args.host or tailscale_ip()
    if not host and args.ao_iniciar:
        # ao entrar no Windows o Tailscale pode demorar: espera até 3 min (o PID fica no
        # estado, para o app não ligar um segundo servidor enquanto isso)
        write_state(pid=os.getpid(), waiting=True, time=time.time())
        log.info("esperando o Tailscale")
        end = time.monotonic() + 180
        while not host and time.monotonic() < end:
            time.sleep(5)
            host = tailscale_ip()
    if not host:
        msg = "Tailscale não encontrado: instale e entre na sua conta para ligar o servidor."
        log.error(msg)
        write_state(error=msg, time=time.time())
        return 2
    port = args.port or conf["port"]
    url = f"http://{host}:{port}"
    try:  # porta ocupada: avisa em vez de falhar sem explicação
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
            s.bind((host, port))
    except OSError as e:
        msg = f"Não foi possível usar {host}:{port} ({e.strerror or e})."
        log.error(msg)
        write_state(error=msg, time=time.time())
        return 3

    import uvicorn
    app = create_app(conf["token"])
    write_state(pid=os.getpid(), url=url, started=time.time())
    log.info("servidor ligado em %s", url)
    try:
        uvicorn.run(app, host=host, port=port, log_config=None, access_log=False,
                    server_header=False)
    finally:
        if read_state().get("pid") == os.getpid():
            with contextlib.suppress(OSError):
                os.remove(STATE_FILE)
        log.info("servidor desligado")
    return 0
