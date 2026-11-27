"""Letra no estilo karaokê dentro de um tk.Text: destaca a frase que está tocando, com
transição suave e a frase atual sempre centralizada. Usada no painel de letras e na
prévia da janela "Buscar letra".

Cada frase é um bloco do Text: a linha da frase e, se houver tradução, uma linha menor
logo abaixo. self.first[i] e self.tr_line[i] guardam as linhas (do Text) de cada bloco."""
import time
from bisect import bisect_right

from ..utils import mix

FADE_MS = 250    # duração da troca de frase (cor e rolagem juntas)
FRAME_MS = 16    # ~60 quadros por segundo


def ease(t):
    """Reage na hora e desacelera no fim (curva "ease-out"), para acompanhar a voz."""
    return 1 - (1 - t) ** 3


class Karaoke:
    """Controla as cores e a rolagem de um tk.Text que mostra uma letra (lrc.Lyrics)."""

    def __init__(self, app, text, msg_font=None, tr_font=None):
        self.app, self.txt = app, text
        self.msg_font = msg_font or (app.ff, 11)
        self.tr_font = tr_font or (app.ff, 14)
        self.lyr = None          # lrc.Lyrics ou None
        self.trans = None        # uma tradução por frase ("" = sem), ou None
        self.first = []          # linha do Text onde começa cada frase (1, 2, ...)
        self.tr_line = []        # linha da tradução de cada frase (ou None)
        self.cur = -1            # frase destacada
        self.fade_job = None     # after() da transição entre frases
        self.fade_p = 1.0        # progresso da transição (0 a 1, já com a curva aplicada)
        self.fade_from = 1.0     # quanto a frase que está saindo já estava "acesa"
        self.fade_t0 = 0.0
        self.fade_scroll = False
        self.resize_job = None
        text.bind("<Configure>", self.on_resize, add="+")
        text.bind("<Destroy>", lambda e: self.on_destroy() if e.widget is text else None, add="+")

    # ------------------------------------------------------------ cores
    def paint(self, *_):
        # lógica de karaokê: já cantadas bem apagadas, a atual com contraste máximo e as
        # próximas em cinza médio, legíveis para quem canta junto
        c, w = self.app.c, self.txt
        w.config(bg=c["bg"], fg=c["sub"], selectbackground=c["sel"],
                 inactiveselectbackground=c["sel"], selectforeground=c["fg"])
        w.tag_configure("plain", foreground=c["fg"])
        w.tag_configure("msg", foreground=c["sub"], font=self.msg_font, spacing1=2, spacing3=2)
        w.tag_configure("past", foreground=self.past_color())
        # tradução: fonte menor, colada na frase, e um pouco mais apagada que ela
        w.tag_configure("tr", font=self.tr_font, spacing1=0, spacing3=10, foreground=self.tr(c["sub"]))
        w.tag_configure("tr_plain", foreground=self.tr(c["fg"]))
        w.tag_configure("tr_past", foreground=self.tr(self.past_color()))
        self.paint_fade()  # cria as tags "cur" e "leaving" antes de ordená-las
        for tag in ("tr_plain", "tr_past", "leaving", "tr_leaving", "cur", "tr_cur"):
            w.tag_raise(tag)

    def tr(self, color):
        """Cor da tradução: a mesma da frase, 30% mais perto do fundo."""
        return mix(color, self.app.c["bg"], 0.3)

    def past_color(self):
        c = self.app.c
        return mix(c["fg"], c["bg"], 0.65)  # 35% do caminho entre o fundo e o texto

    def paint_fade(self):
        """Desenha o passo atual da transição: a frase nova "acende" e a anterior apaga
        (partindo de onde estava, se a troca anterior ainda não tinha terminado)."""
        c, p, p0 = self.app.c, self.fade_p, self.fade_from
        lit = mix(c["sub"], c["fg"], p0)  # cor da frase que sai, no momento em que começou a sair
        cur, leaving = mix(c["sub"], c["fg"], p), mix(lit, self.past_color(), p)
        self.txt.tag_configure("cur", foreground=cur)
        self.txt.tag_configure("leaving", foreground=leaving)
        self.txt.tag_configure("tr_cur", foreground=self.tr(cur))
        self.txt.tag_configure("tr_leaving", foreground=self.tr(leaving))

    # ------------------------------------------------------------ conteúdo
    def show(self, lyr, message="", trans=None):
        """Mostra a letra (ou, sem letra, a mensagem) a partir do topo, sem destaque.
        trans: uma tradução por linha de lyr.lines ("" = sem tradução), ou None."""
        self.stop()
        self.lyr, self.cur = lyr, -1
        self.trans = trans if lyr and trans and len(trans) == len(lyr.lines) else None
        self.first, self.tr_line = [], []
        txt = self.txt
        txt.configure(state="normal")
        txt.delete("1.0", "end")
        if lyr:
            n = 1
            for i, (_, line) in enumerate(lyr.lines):
                shown = (line or "♪") if lyr.synced else line  # frase vazia com tempo = instrumental
                txt.insert("end", shown + "\n", () if lyr.synced else "plain")
                self.first.append(n)
                n += 1
                tr = (self.trans[i] or "").strip() if self.trans else ""
                if tr and line:
                    txt.insert("end", tr + "\n", ("tr",) if lyr.synced else ("tr", "tr_plain"))
                    self.tr_line.append(n)
                    n += 1
                else:
                    self.tr_line.append(None)
        else:
            txt.insert("end", message, "msg")
        txt.configure(state="disabled", cursor="hand2" if lyr and lyr.synced else "arrow")
        txt.yview_moveto(0)

    def update(self, pos):
        """Destaca a frase da posição `pos` (segundos); None = nada tocando (sem destaque)."""
        if not (self.lyr and self.lyr.synced):
            return
        i = self.lyr.index_at(pos) if pos is not None else -1
        if i == self.cur:
            return
        old, self.cur = self.cur, i
        txt = self.txt
        lit = self.fade_p  # se a troca anterior ainda não acabou, a frase sai daí
        self.stop()
        for tag in ("cur", "past", "leaving", "tr_cur", "tr_past", "tr_leaving"):
            txt.tag_remove(tag, "1.0", "end")
        if i < 0:
            return
        if i > 0:
            txt.tag_add("past", "1.0", self.end(i - 1))
            for k in range(i):
                self.tag_tr("tr_past", k)
        self.tag_phrase("cur", i)
        if 0 <= old < i <= old + 2:  # avanço normal da música: troca suave
            self.tag_phrase("leaving", old)
            self.fade_from, self.fade_p = lit, 0.0
            self.fade_t0 = time.monotonic()
            self.fade_scroll = self.center_delta(i) is not None
            if not self.fade_scroll:
                self.center(i)
            self.paint_fade()
            self.fade_job = self.app.after(FRAME_MS, self.fade)
        else:  # abriu a letra agora ou pulou para outro trecho: vai direto
            self.paint_fade()
            self.center(i)

    def redraw(self):
        """Força refazer o destaque na próxima atualização (ex.: depois de um salto)."""
        self.cur = -2

    def line_at(self, e):
        """Índice da frase clicada (só em letra sincronizada), ou None. Clicar na tradução
        conta como clicar na frase."""
        if not (self.lyr and self.lyr.synced and self.first):
            return None
        line = int(self.txt.index(f"@{e.x},{e.y}").split(".")[0])
        i = bisect_right(self.first, line) - 1
        return i if 0 <= i < len(self.lyr.lines) else None

    # ------------------------------------------------------------ blocos (frase + tradução)
    def start(self, i):
        return f"{self.first[i]}.0"

    def end(self, i):
        """Fim do bloco da frase i (depois da tradução, se houver)."""
        return f"{self.tr_line[i] or self.first[i]}.end"

    def tag_phrase(self, state, i):
        """Aplica o estado ("cur", "leaving") à frase i e o equivalente à sua tradução."""
        self.txt.tag_add(state, self.start(i), f"{self.first[i]}.end")
        self.tag_tr("tr_" + state, i)

    def tag_tr(self, tag, i):
        if self.tr_line[i]:
            self.txt.tag_add(tag, f"{self.tr_line[i]}.0", f"{self.tr_line[i]}.end")

    def line_start(self, i):
        """Segundo da música em que a frase i começa."""
        return max(0.0, self.lyr.lines[i][0] - self.lyr.offset)

    # ------------------------------------------------------------ animação e rolagem
    def fade(self):
        """Um quadro da transição (cor e rolagem até centralizar a frase)."""
        self.fade_job = None
        if not self.txt.winfo_exists():
            return
        t = min(1.0, (time.monotonic() - self.fade_t0) * 1000 / FADE_MS)
        prev, self.fade_p = self.fade_p, ease(t)
        self.paint_fade()
        if self.fade_scroll and self.cur >= 0:
            # anda, neste quadro, a mesma fração que falta da curva; como é recalculado a
            # cada quadro, acompanha a mudança de altura das linhas
            share = 1.0 if t >= 1 else (self.fade_p - prev) / max(1e-6, 1 - prev)
            rest = self.center_delta(self.cur)
            if rest is None:
                self.center(self.cur)
                self.fade_scroll = False
            else:
                step = round(rest * share)
                if step:
                    self.txt.yview_scroll(step, "pixels")
        if t < 1:
            self.fade_job = self.app.after(FRAME_MS, self.fade)
        else:
            self.txt.tag_remove("leaving", "1.0", "end")
            self.txt.tag_remove("tr_leaving", "1.0", "end")
            self.fade_scroll = False

    def stop(self):
        """Interrompe a transição (a frase fica no estado final)."""
        if self.fade_job:
            self.app.after_cancel(self.fade_job)
            self.fade_job = None
        self.fade_p = 1.0
        self.fade_scroll = False

    def on_destroy(self):
        self.stop()
        if self.resize_job:
            self.app.after_cancel(self.resize_job)
            self.resize_job = None

    def center_delta(self, i):
        """Quantos pixels rolar para a frase i ficar no meio (None se ela não estiver visível)."""
        txt = self.txt
        txt.update_idletasks()
        first = txt.dlineinfo(self.start(i))
        last = txt.dlineinfo(self.end(i))  # o bloco pode ocupar mais de uma linha na tela
        if not first or not last:
            return None
        middle = (first[1] + last[1] + last[3]) // 2
        return middle - txt.winfo_height() // 2

    def center(self, i):
        self.txt.see(self.end(i))  # o bloco inteiro (frase + tradução) precisa estar visível
        self.txt.see(self.start(i))
        delta = self.center_delta(i)
        if delta:
            self.txt.yview_scroll(delta, "pixels")

    def on_resize(self, _e=None):
        """Ao mudar o tamanho, a frase atual volta para o meio (espera o redimensionamento
        parar por um instante, para não recentralizar a cada pixel)."""
        if self.resize_job:
            self.app.after_cancel(self.resize_job)
        self.resize_job = self.app.after(60, self.recenter)

    def recenter(self):
        self.resize_job = None
        # durante a transição a rolagem já é recalculada a cada quadro
        if self.txt.winfo_exists() and self.cur >= 0 and not self.fade_scroll:
            self.center(self.cur)
