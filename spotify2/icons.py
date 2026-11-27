"""Ícones desenhados em código (sem arquivos de imagem):
o ícone do app e os ícones dos botões do player."""
import base64
import math
import struct
import zlib
import tkinter as tk

from .utils import hex_rgb

# ------------------------------------------------------------------- ícone do app
ICON_GREEN = (29, 185, 84)
ICON_DARK = (18, 18, 18)
ICON_BARS = (0.22, 0.38, 0.54, 0.34, 0.20)  # alturas das barras do equalizador


def _icon_sample(u, v):
    """Cor (r, g, b) no ponto (u, v) do ícone, ou None se for transparente."""
    dx, dy = u - 0.5, v - 0.5
    if dx * dx + dy * dy > 0.47 ** 2:
        return None
    half_w = 0.032
    for i, h in enumerate(ICON_BARS):
        ddx = u - (0.5 + (i - 2) * 0.115)
        seg = max(0.0, abs(dy) - (h / 2 - half_w))
        if ddx * ddx + seg * seg <= half_w * half_w:
            return ICON_DARK
    return ICON_GREEN


def make_icon_png(size):
    """Desenha o ícone (disco verde com barras de equalizador) e devolve um PNG RGBA.
    Feito só com a biblioteca padrão, sem arquivos de imagem."""
    ss = 3  # suavização das bordas (3x3 amostras por pixel)
    rows = []
    for y in range(size):
        row = bytearray()
        for x in range(size):
            r = g = b = n = 0
            for sy in range(ss):
                for sx in range(ss):
                    c = _icon_sample((x + (sx + 0.5) / ss) / size, (y + (sy + 0.5) / ss) / size)
                    if c:
                        r += c[0]
                        g += c[1]
                        b += c[2]
                        n += 1
            if n:
                row += bytes((r // n, g // n, b // n, round(255 * n / (ss * ss))))
            else:
                row += bytes(4)
        rows.append(b"\x00" + bytes(row))

    def chunk(tag, data):
        body = tag + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)

    return (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(b"".join(rows), 9))
            + chunk(b"IEND", b""))


# ------------------------------------------------------- ícones dos botões do player
_MASKS, _IMAGES = {}, {}


class _Raster:
    """Mini rasterizador: desenha formas simples com bordas suavizadas, sem bibliotecas."""
    SS = 4  # 4x4 amostras por pixel

    def __init__(self, size):
        self.size = size
        self.n = size * self.SS
        self.g = [bytearray(self.n) for _ in range(self.n)]

    def _fill(self, x0, y0, x1, y1, inside):
        n = self.n
        ix0, ix1 = max(0, int(x0 * n)), min(n - 1, int(x1 * n) + 1)
        iy0, iy1 = max(0, int(y0 * n)), min(n - 1, int(y1 * n) + 1)
        for iy in range(iy0, iy1 + 1):
            v = (iy + 0.5) / n
            row = self.g[iy]
            for ix in range(ix0, ix1 + 1):
                if inside((ix + 0.5) / n, v):
                    row[ix] = 1

    def capsule(self, p, q, r):
        (ax, ay), (bx, by) = p, q
        dx, dy = bx - ax, by - ay
        ln = (dx * dx + dy * dy) or 1e-9

        def inside(x, y):
            t = max(0.0, min(1.0, ((x - ax) * dx + (y - ay) * dy) / ln))
            ex, ey = x - (ax + t * dx), y - (ay + t * dy)
            return ex * ex + ey * ey <= r * r

        self._fill(min(ax, bx) - r, min(ay, by) - r, max(ax, bx) + r, max(ay, by) + r, inside)

    def poly(self, pts):  # polígono convexo
        edges = list(zip(pts, pts[1:] + pts[:1]))
        area = sum(a[0] * b[1] - b[0] * a[1] for a, b in edges)
        sign = 1 if area > 0 else -1

        def inside(x, y):
            return all(sign * ((b[0] - a[0]) * (y - a[1]) - (b[1] - a[1]) * (x - a[0])) >= 0
                       for a, b in edges)

        xs, ys = [p[0] for p in pts], [p[1] for p in pts]
        self._fill(min(xs), min(ys), max(xs), max(ys), inside)

    def rounded_poly(self, pts, r):  # polígono com cantos arredondados
        self.poly(pts)
        for a, b in zip(pts, pts[1:] + pts[:1]):
            self.capsule(a, b, r)

    def rrect(self, x0, y0, x1, y1, r):
        def inside(x, y):
            ex = max(x0 + r - x, 0.0, x - (x1 - r))
            ey = max(y0 + r - y, 0.0, y - (y1 - r))
            return ex * ex + ey * ey <= r * r

        self._fill(x0, y0, x1, y1, inside)

    def circle(self, cx, cy, r):
        self.capsule((cx, cy), (cx, cy), r)

    def path(self, pts, r):  # linha grossa com pontas e quinas redondas
        for a, b in zip(pts, pts[1:]):
            self.capsule(a, b, r)

    def arc(self, cx, cy, rad, a0, a1, r, steps=20):  # arco grosso (ângulos em graus)
        pts = [(cx + rad * math.cos(math.radians(a0 + (a1 - a0) * i / steps)),
                cy + rad * math.sin(math.radians(a0 + (a1 - a0) * i / steps)))
               for i in range(steps + 1)]
        self.path(pts, r)

    def alpha(self):
        s, size = self.SS, self.size
        out = []
        for y in range(size):
            rows = self.g[y * s:(y + 1) * s]
            for x in range(size):
                out.append(round(255 * sum(sum(r[x * s:(x + 1) * s]) for r in rows) / (s * s)))
        return out


def _draw_glyph(r, name, dot):
    """Desenha o ícone em um quadrado de 1x1 (coordenadas de 0 a 1)."""
    if name == "play":      # triângulo de cantos arredondados, dentro do botão redondo
        r.rounded_poly([(0.405, 0.325), (0.405, 0.675), (0.68, 0.50)], 0.035)
    elif name == "pause":
        r.rrect(0.335, 0.31, 0.445, 0.69, 0.025)
        r.rrect(0.555, 0.31, 0.665, 0.69, 0.025)
    elif name == "prev":
        r.rrect(0.16, 0.22, 0.27, 0.78, 0.03)
        r.rounded_poly([(0.84, 0.26), (0.84, 0.74), (0.40, 0.50)], 0.04)
    elif name == "next":
        r.rrect(0.73, 0.22, 0.84, 0.78, 0.03)
        r.rounded_poly([(0.16, 0.26), (0.16, 0.74), (0.60, 0.50)], 0.04)
    elif name == "shuffle":
        r.path([(0.10, 0.30), (0.32, 0.30), (0.60, 0.70), (0.70, 0.70)], 0.04)
        r.path([(0.10, 0.70), (0.32, 0.70), (0.60, 0.30), (0.70, 0.30)], 0.04)
        r.rounded_poly([(0.70, 0.19), (0.70, 0.41), (0.88, 0.30)], 0.025)
        r.rounded_poly([(0.70, 0.59), (0.70, 0.81), (0.88, 0.70)], 0.025)
    elif name in ("repeat", "repeat1"):
        r.path([(0.12, 0.58), (0.12, 0.42), (0.22, 0.30), (0.68, 0.30)], 0.04)
        r.path([(0.88, 0.42), (0.88, 0.58), (0.78, 0.70), (0.32, 0.70)], 0.04)
        r.rounded_poly([(0.68, 0.17), (0.68, 0.43), (0.88, 0.30)], 0.025)
        r.rounded_poly([(0.32, 0.57), (0.32, 0.83), (0.12, 0.70)], 0.025)
        if name == "repeat1":
            r.path([(0.50, 0.42), (0.50, 0.60)], 0.03)
            r.path([(0.43, 0.47), (0.50, 0.42)], 0.03)
    elif name == "lyrics":  # letras: balão de fala com uma nota musical dentro
        x0, y0, x1, y1, k, t = 0.12, 0.14, 0.88, 0.68, 0.12, 0.04
        r.path([(x0 + k, y0), (x1 - k, y0)], t)
        r.path([(x1, y0 + k), (x1, y1 - k)], t)
        r.path([(x1 - k, y1), (0.44, y1)], t)
        r.path([(0.30, y1), (x0 + k, y1)], t)
        r.path([(x0, y1 - k), (x0, y0 + k)], t)
        for cx, cy, a0 in ((x0 + k, y0 + k, 180), (x1 - k, y0 + k, 270),
                           (x1 - k, y1 - k, 0), (x0 + k, y1 - k, 90)):
            r.arc(cx, cy, k, a0, a0 + 90, t, steps=8)
        r.path([(0.44, y1), (0.26, 0.86), (0.30, y1)], t)  # "rabinho" do balão
        r.circle(0.47, 0.50, 0.075)                   # nota: cabeça
        r.path([(0.53, 0.49), (0.53, 0.27)], 0.035)   # haste
        r.path([(0.53, 0.27), (0.66, 0.35)], 0.035)   # bandeirinha
    elif name in ("vol0", "vol1", "vol2"):  # alto-falante; ondas conforme o volume
        r.rrect(0.10, 0.37, 0.30, 0.63, 0.04)
        r.rounded_poly([(0.24, 0.37), (0.48, 0.18), (0.48, 0.82), (0.24, 0.63)], 0.03)
        if name == "vol0":  # mudo
            r.path([(0.62, 0.38), (0.86, 0.62)], 0.04)
            r.path([(0.62, 0.62), (0.86, 0.38)], 0.04)
        else:
            r.arc(0.44, 0.50, 0.22, -45, 45, 0.04)
            if name == "vol2":
                r.arc(0.44, 0.50, 0.40, -48, 48, 0.04)
    if dot:
        r.circle(0.5, 0.93, 0.035)


def _icon_alpha(name, size, dot=False):
    key = (name, size, dot)
    if key not in _MASKS:
        r = _Raster(size)
        _draw_glyph(r, name, dot)
        _MASKS[key] = r.alpha()
    return _MASKS[key]


def _circle_alpha(size, scale):
    key = ("circle", size, scale)
    if key not in _MASKS:
        c, rad = size / 2.0, scale * size / 2.0
        _MASKS[key] = [round(255 * max(0.0, min(1.0, rad - (((x + 0.5 - c) ** 2 + (y + 0.5 - c) ** 2) ** 0.5) + 0.5)))
                       for y in range(size) for x in range(size)]
    return _MASKS[key]


def _compose(size, layers, width=None):
    """Junta camadas (máscara de transparência + cor) e devolve um PNG.
    `width` maior que `size` deixa uma faixa transparente à direita (as máscaras já
    precisam ter essa largura)."""
    width = width or size
    out = bytearray(size * width * 4)
    for i in range(size * width):
        pr = pg = pb = pa = 0.0
        for mask, (r, g, b) in layers:
            a = mask[i] / 255.0
            if a:
                k = 1.0 - a
                pr, pg, pb, pa = r * a + pr * k, g * a + pg * k, b * a + pb * k, a + pa * k
        if pa:
            out[i * 4:i * 4 + 4] = bytes((round(pr / pa), round(pg / pa), round(pb / pa), round(255 * pa)))
    raw = b"".join(b"\x00" + bytes(out[y * width * 4:(y + 1) * width * 4]) for y in range(size))

    def chunk(tag, body):
        blob = tag + body
        return struct.pack(">I", len(body)) + blob + struct.pack(">I", zlib.crc32(blob) & 0xFFFFFFFF)

    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, size, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 6)) + chunk(b"IEND", b""))


def glyph_image(name, size, color, dot=False):
    """Ícone de uma cor só (anterior, próxima, aleatório, repetir)."""
    key = ("glyph", name, size, color, dot)
    if key not in _IMAGES:
        png = _compose(size, [(_icon_alpha(name, size, dot), hex_rgb(color))])
        _IMAGES[key] = tk.PhotoImage(data=base64.b64encode(png).decode("ascii"))
    return _IMAGES[key]


def button_image(name, size, circle_color, glyph_color, scale=1.0):
    """Botão redondo com ▶ ou ❚❚ por dentro (estilo Spotify)."""
    key = ("button", name, size, circle_color, glyph_color, scale)
    if key not in _IMAGES:
        png = _compose(size, [(_circle_alpha(size, scale), hex_rgb(circle_color)),
                              (_icon_alpha(name, size), hex_rgb(glyph_color))])
        _IMAGES[key] = tk.PhotoImage(data=base64.b64encode(png).decode("ascii"))
    return _IMAGES[key]


# ------------------------------------------------ ícones pequenos dos botões e menus
# Desenhados numa grade de 16 unidades (1 unidade = 1 pixel no tamanho padrão de 16 px).
# Os traços têm 1,5 unidade e ficam alinhados à grade para saírem nítidos.
UI_STROKE = 0.8  # meia largura do traço, em unidades


class _Grid:
    """Envolve o _Raster usando coordenadas de 0 a 16 em vez de 0 a 1."""

    def __init__(self, r, units=16.0):
        self.r, self.k = r, 1.0 / units

    def _p(self, pts):
        return [(x * self.k, y * self.k) for x, y in pts]

    def line(self, *pts, w=UI_STROKE):
        self.r.path(self._p(pts), w * self.k)

    def loop(self, *pts, w=UI_STROKE):  # contorno fechado
        self.line(*pts, pts[0], w=w)

    def fill(self, *pts, round_=0.0):  # polígono convexo cheio
        if round_:
            self.r.rounded_poly(self._p(pts), round_ * self.k)
        else:
            self.r.poly(self._p(pts))

    def dot(self, x, y, rad):
        self.r.circle(x * self.k, y * self.k, rad * self.k)

    def ring(self, x, y, rad, a0=0, a1=360, w=UI_STROKE):
        steps = max(8, int(abs(a1 - a0) / 10))
        self.r.arc(x * self.k, y * self.k, rad * self.k, a0, a1, w * self.k, steps)

    def ellipse_ring(self, x, y, rx, ry, w=UI_STROKE, steps=40):
        pts = [(x + rx * math.cos(2 * math.pi * i / steps), y + ry * math.sin(2 * math.pi * i / steps))
               for i in range(steps + 1)]
        self.line(*pts, w=w)

    def shape(self, x0, y0, x1, y1, inside):  # forma livre: inside(x, y) em unidades
        k = self.k
        self.r._fill(x0 * k, y0 * k, x1 * k, y1 * k, lambda u, v: inside(u / k, v / k))

    def head(self, x, y, dx, dy, s=3.6):  # ponta de seta cheia; (x, y) = bico, (dx, dy) = direção
        n = math.hypot(dx, dy) or 1
        dx, dy = dx / n, dy / n
        bx, by = x - dx * s, y - dy * s
        self.fill((x, y), (bx - dy * s * 0.8, by + dx * s * 0.8), (bx + dy * s * 0.8, by - dx * s * 0.8),
                  round_=0.35)


def _draw_ui(g, name):
    """Ícones de interface (grade 16x16)."""
    if name == "plus":
        g.line((8, 3), (8, 13))
        g.line((3, 8), (13, 8))
    elif name == "minus":
        g.line((3, 8), (13, 8))
    elif name == "close":
        g.line((4, 4), (12, 12))
        g.line((4, 12), (12, 4))
    elif name == "check":
        g.line((3, 8.5), (6.5, 12), (13, 4.5))
    elif name == "caret":  # setinha de menu (▾)
        g.line((4.5, 6.5), (8, 10), (11.5, 6.5))
    elif name == "up":
        g.line((8, 13.5), (8, 3))
        g.line((3.5, 7.5), (8, 3), (12.5, 7.5))
    elif name == "down":
        g.line((8, 2.5), (8, 13))
        g.line((3.5, 8.5), (8, 13), (12.5, 8.5))
    elif name == "top":     # seta até a barra do topo
        g.line((3, 2.5), (13, 2.5))
        g.line((8, 14), (8, 6.5))
        g.line((4, 10.5), (8, 6.5), (12, 10.5))
    elif name == "bottom":  # seta até a barra do fim
        g.line((3, 13.5), (13, 13.5))
        g.line((8, 2), (8, 9.5))
        g.line((4, 5.5), (8, 9.5), (12, 5.5))
    elif name == "moveto":  # seta entrando numa lista
        for y, x1 in ((3.5, 14), (8, 14), (12.5, 14)):
            g.line((8.5, y), (x1, y))
        g.line((2, 8), (5.5, 8))
        g.head(6.6, 8, 1, 0, 3.2)
    elif name == "undo":    # seta em curva, voltando
        g.line((5, 5.5), (10, 5.5))
        g.ring(10, 9.25, 3.75, -90, 90)
        g.line((10, 13), (5.5, 13))
        g.head(2, 5.5, -1, 0, 3.6)
    elif name == "refresh":  # círculo quase fechado com seta (sentido horário)
        g.ring(8, 8.5, 5.5, 0, 265)
        g.head(11.4, 3.0, 1, 0, 3.6)  # na ponta de cima, apontando para a direita
    elif name == "playlist_add":  # linhas de lista com um "+"
        g.line((2, 3.5), (14, 3.5))
        g.line((2, 8), (8.5, 8))
        g.line((2, 12.5), (7.5, 12.5))
        g.line((12, 8.75), (12, 15.25))
        g.line((8.75, 12), (15.25, 12))
    elif name == "duplicate":  # dois quadrados sobrepostos
        g.loop((6, 6), (14, 6), (14, 14), (6, 14))
        g.line((3.5, 10.5), (2, 10.5), (2, 2), (10.5, 2), (10.5, 3.5))
    elif name == "search":
        g.ring(6.75, 6.75, 4.5)
        g.line((10.2, 10.2), (14, 14), w=1.0)
    elif name == "edit":  # lápis
        g.loop((10.5, 2.5), (13.5, 5.5), (5.5, 13.5), (2.5, 13.5), (2.5, 10.5))
        g.line((8.75, 4.25), (11.75, 7.25))
    elif name == "file":  # folha com o canto dobrado e linhas de texto
        g.loop((3, 1.5), (9.5, 1.5), (13, 5), (13, 14.5), (3, 14.5))
        g.line((9.5, 1.5), (9.5, 5), (13, 5))
        g.line((5.5, 8.5), (10.5, 8.5))
        g.line((5.5, 11.5), (10.5, 11.5))
    elif name == "globe":
        g.ring(8, 8, 6.25)
        g.ellipse_ring(8, 8, 2.6, 6.25)
        g.line((2, 8), (14, 8))
    elif name == "sun":
        g.dot(8, 8, 2.9)
        for i in range(8):
            a = math.radians(i * 45)
            g.line((8 + 4.9 * math.cos(a), 8 + 4.9 * math.sin(a)),
                   (8 + 6.7 * math.cos(a), 8 + 6.7 * math.sin(a)), w=0.75)
    elif name == "moon":  # lua crescente cheia
        g.shape(1, 1, 15, 15, lambda x, y: (x - 8) ** 2 + (y - 8) ** 2 <= 6.2 ** 2
                and (x - 11.2) ** 2 + (y - 5.2) ** 2 > 5.0 ** 2)
    elif name == "library":  # dois livros em pé e um inclinado
        g.line((3, 2.5), (3, 13.5))
        g.line((7, 2.5), (7, 13.5))
        g.line((10.2, 3), (13.4, 13.3))
    elif name == "heart":
        g.dot(5.3, 6.0, 3.4)
        g.dot(10.7, 6.0, 3.4)
        g.fill((2.05, 7.1), (8, 6.4), (13.95, 7.1), (8, 13.6), round_=0.5)
    elif name == "note":  # nota musical (♪)
        g.dot(5.5, 11.5, 2.75)
        g.line((7.6, 11.5), (7.6, 2.5), w=0.85)
        g.line((7.6, 2.5), (12, 4.8), (12, 6.8), w=0.85)
    elif name == "folder":
        g.loop((1.75, 3), (6.25, 3), (8, 5), (14.25, 5), (14.25, 13), (1.75, 13))
    elif name == "trash":
        g.line((2, 4), (14, 4))
        g.line((6, 4), (6, 1.75), (10, 1.75), (10, 4))
        g.line((3.75, 4), (4.5, 14.25), (11.5, 14.25), (12.25, 4))
    elif name == "clock":  # letra sincronizada
        g.ring(8, 8, 6.0)
        g.line((8, 4.5), (8, 8), (10.5, 9.75))
    elif name == "play":
        g.fill((4.5, 2.5), (13.5, 8), (4.5, 13.5), round_=1.0)
    elif name == "pause":
        g.fill((4, 2.5), (6.75, 2.5), (6.75, 13.5), (4, 13.5), round_=0.6)
        g.fill((9.25, 2.5), (12, 2.5), (12, 13.5), (9.25, 13.5), round_=0.6)
    elif name == "rewind":  # dois triângulos para a esquerda
        g.fill((8, 3.5), (8, 12.5), (1.5, 8), round_=0.6)
        g.fill((14.5, 3.5), (14.5, 12.5), (8, 8), round_=0.6)
    elif name == "forward":
        g.fill((8, 3.5), (8, 12.5), (14.5, 8), round_=0.6)
        g.fill((1.5, 3.5), (1.5, 12.5), (8, 8), round_=0.6)
    elif name == "translate":  # "A" e "文" (tradução)
        g.line((1, 14), (4.25, 3), (7.5, 14))
        g.line((2.4, 10.25), (6.1, 10.25))
        g.line((12, 1.75), (12, 3.5))
        g.line((8.75, 5), (15.25, 5))
        g.line((10, 5.5), (15, 14))
        g.line((14, 5.5), (9, 14))
    elif name == "gear":  # engrenagem (configurações): 8 dentes e um furo no meio
        def inside(x, y):
            dx, dy = x - 8, y - 8
            d = math.hypot(dx, dy)
            tooth = math.cos(8 * math.atan2(dy, dx)) > -0.1
            return 2.3 <= d <= (7.0 if tooth else 5.3)
        g.shape(0.5, 0.5, 15.5, 15.5, inside)
    elif name == "more":  # três pontos (mais opções)
        for x in (3, 8, 13):
            g.dot(x, 8, 1.5)


def _ui_alpha(name, size, gap):
    key = ("ui", name, size, gap)
    if key not in _MASKS:
        r = _Raster(size)
        _draw_ui(_Grid(r), name)
        a = r.alpha()
        if gap:
            a = [v for y in range(size) for v in a[y * size:(y + 1) * size] + [0] * gap]
        _MASKS[key] = a
    return _MASKS[key]


def ui_icon(name, color, size=16, gap=0):
    """Ícone pequeno de uma cor (botões, barra lateral). `gap` = pixels transparentes
    à direita, para separar o ícone do texto ao lado (compound="left")."""
    key = ("ui", name, size, color, gap)
    if key not in _IMAGES:
        png = _compose(size, [(_ui_alpha(name, size, gap), hex_rgb(color))], width=size + gap)
        _IMAGES[key] = tk.PhotoImage(data=base64.b64encode(png).decode("ascii"))
    return _IMAGES[key]
