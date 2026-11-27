"""Funções auxiliares pequenas (caminhos, arquivos, tempo e cores)."""
import os
import uuid


def norm(p):
    return os.path.normcase(os.path.normpath(p))


def atomic_write(path, text):
    """Grava um arquivo de texto em UTF-8 sem risco de deixá-lo pela metade: escreve num
    temporário na mesma pasta e só então troca pelo definitivo."""
    tmp = os.path.join(os.path.dirname(path) or ".", f".tmp_{uuid.uuid4().hex}")
    try:
        with open(tmp, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.remove(tmp)
        except OSError:
            pass
        raise


def fmt_time(sec):
    sec = int(max(0, sec))
    return f"{sec // 60}:{sec % 60:02d}"


def mix(c1, c2, t):
    a = [int(c1[i:i + 2], 16) for i in (1, 3, 5)]
    b = [int(c2[i:i + 2], 16) for i in (1, 3, 5)]
    return "#%02x%02x%02x" % tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))


def hex_rgb(color):
    return int(color[1:3], 16), int(color[3:5], 16), int(color[5:7], 16)
