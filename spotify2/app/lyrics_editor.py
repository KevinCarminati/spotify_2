"""Editor de letra: escrever/colar o texto e marcar o tempo de cada frase ("toque para marcar")."""
import difflib
import os
import tkinter as tk
from tkinter import filedialog, messagebox, ttk

from .. import lrc
from ..track import Track
from ..utils import atomic_write, fmt_time, mix, norm
from ..widgets import PillBtn, Slider
from .lyrics_translation import TranslationPage

STEP = 0.1         # ajuste fino de uma frase / da letra inteira (segundos)
SEEK = 5.0         # voltar/avançar no editor (segundos)
PREROLL = 1.5      # ao começar a marcar com a música parada, volta um pouco antes da última marcação
INSTRUMENTAL = "♪"  # no texto, uma linha só com ♪ é um trecho instrumental
MARK_CHARS = 48    # texto da frase mostrado no botão "Marcar" (corta com …)

SHORTCUTS = (
    ("Espaço ou Enter", "Marcar a frase e ir para a próxima (com a música parada, começa a tocar)"),
    ("Backspace", "Desfazer a última marcação"),
    ("↑  ↓", "Escolher a frase"),
    ("−  +", "Tempo da frase 0,1 s antes / depois"),
    ("Delete", "Apagar o tempo da frase"),
    ("P", "Tocar / pausar"),
    ("←  →", "Voltar / avançar 5 s"),
    ("F2 ou duplo clique", "Editar o texto da frase"),
    ("Clique no número", "Ouvir a partir da frase"),
    ("Ctrl+S", "Salvar"),
)


def text_to_rows(text):
    """Texto do editor (ou um .lrc colado) -> (linhas, offset ou None, cabeçalhos).
    linhas: [[segundos ou None, texto, linha_em_branco_antes]]."""
    rows, offset, headers, blank = [], None, [], False
    for raw in text.replace("\r\n", "\n").replace("\r", "\n").split("\n"):
        line = lrc.CTRL_RE.sub("", raw).strip()
        if not line:
            blank = True
            continue
        tag = lrc.header_tag(line)
        if tag:
            if tag[0] == "offset":
                try:
                    offset = int(tag[1]) / 1000.0
                except ValueError:
                    pass
            else:
                headers.append(tag)
            continue
        times, txt = lrc.split_line(line)
        if txt == INSTRUMENTAL:
            txt = ""
        for i, t in enumerate(times or [None]):  # [01:00][02:00]Refrão vira duas frases
            rows.append([t, txt, blank and bool(rows) and i == 0])
        blank = False
    timed = [r[0] for r in rows if r[0] is not None]
    if rows and len(timed) == len(rows) and timed != sorted(timed):
        rows.sort(key=lambda r: r[0])  # refrões com vários tempos: coloca na ordem em que tocam
    return rows, offset, headers


def rows_to_text(rows):
    out = []
    for _, txt, blank in rows:
        if blank and out:
            out.append("")
        out.append(txt or INSTRUMENTAL)
    return "\n".join(out)


def keep_times(old, new):
    """Depois de mexer no texto, as frases que não mudaram (ou só tiveram o texto corrigido,
    no mesmo lugar) continuam com o tempo que já tinham."""
    if any(r[0] is not None for r in new):
        return  # o texto colado já veio com tempos
    sm = difflib.SequenceMatcher(None, [r[1] for r in old], [r[1] for r in new], autojunk=False)
    for op, i1, i2, j1, j2 in sm.get_opcodes():
        if op == "equal" or (op == "replace" and i2 - i1 == j2 - j1):
            for k in range(j2 - j1):
                new[j1 + k][0] = old[i1 + k][0]


def fmt_mark(t):
    return "—" if t is None else f"{int(t // 60)}:{t % 60:05.2f}".replace(".", ",")


def fmt_delay(sec):
    v = round(sec, 1)
    return ("0,0 s" if v == 0 else f"{v:+.1f} s".replace(".", ",").replace("-", "−"))


def wrap(lbl):
    """Faz o texto do rótulo quebrar linha conforme a largura disponível."""
    lbl.bind("<Configure>", lambda e: lbl.config(wraplength=max(200, e.width - 4)))
    return lbl


class LyricsEditorMixin:
    """Botão “✎ Editar letra” do painel de letras."""

    def open_lyrics_editor(self, page=None):
        """Abre o editor da letra (page="tr" abre direto no passo da tradução)."""
        target = self.lyr_target or self.lyrics_target()
        if not target:
            messagebox.showinfo("Editar letra", "Toque ou selecione uma música primeiro.")
            return
        ed = getattr(self, "lyr_editor", None)
        if ed and ed.alive():
            if norm(ed.target) == norm(target):
                ed.win.deiconify()
                ed.win.lift()
                ed.win.focus_force()
                if page:
                    ed.show_page(page)
                return
            if not ed.close():
                return
        self.lyr_editor = LyricsEditor(self, target, page)

    def seek_seconds(self, sec):
        """Pula a música que está tocando para `sec` segundos."""
        if self.state == "stopped" or self.length <= 0:
            return
        frac = max(0.0, min(1.0, sec / self.length))
        self.prog.set(frac)
        self.on_seek_release(frac)

    def editor_play(self, path, start=0.0):
        """Toca `path` a partir de `start`. Se ela estiver na fila (ou na lista aberta),
        continua dentro dessa fila; senão, toca só ela."""
        key = norm(path)
        if self.state != "stopped" and self.playing_path == key:
            self.seek_seconds(start)
            if self.state == "paused":
                self.toggle_pause()
            return
        normed = [norm(p) for p in self.queue]
        if key in normed:
            self.qi = normed.index(key)
        else:
            vis = self.visible_indices()
            found = [i for i in vis if norm(self.items[i].path) == key]
            if found:
                self.queue = [self.items[i].path for i in vis]
                self.qi = vis.index(found[0])
                self.queue_view = self.current_view
            else:
                self.queue, self.qi, self.queue_view = [path], 0, None
        self.next_pending = 0
        self.err_count = 0
        self.play_current(start)


class LyricsEditor:
    """Janela do editor. Passo 1: escrever a letra. Passo 2: marcar os tempos.
    Passo 3: tradução (TranslationPage, em lyrics_translation.py)."""

    def __init__(self, app, target, page=None):
        self.app, self.target = app, target
        self.rows = []       # [[segundos ou None, texto, linha_em_branco_antes]]
        self.offset = 0.0    # como no .lrc: positivo = a letra aparece antes
        self.headers = []    # [(nome, valor)]
        self.undo = []       # marcações, para o Backspace: (linha, tempo anterior)
        self.dirty = False
        self.page = None
        self.job = None
        self.now_row = -1    # frase tocando agora (verde)
        self.cur_row = -1    # frase escolhida: a próxima a ser marcada (●)
        self.hover_row = -1  # frase com o mouse em cima (▶ no número)
        self.edit_entry = None  # caixa de edição sobre a frase (duplo clique / F2)
        self.edit_row = -1
        self.mark_state = None  # (texto, ícone) do botão Marcar, para não redesenhar à toa
        self.adjust_win = self.keys_win = None
        self.length = app.quick_length(target)
        self.load()
        self.build()
        self.trp.load_files()
        self.fill_tree()
        has_times = any(r[0] is not None for r in self.rows)
        self.show_page("sync" if has_times else "text")
        if page and page != self.page:
            self.show_page(page)
        self.tick()

    def basis(self):
        """Índices de self.rows na ordem em que as frases ficam no .lrc salvo (numa letra
        sincronizada, só as que têm tempo, na ordem dos tempos). É a ordem das linhas
        dos arquivos de tradução."""
        timed = [i for i, r in enumerate(self.rows) if r[0] is not None]
        if timed:
            return sorted(timed, key=lambda i: self.rows[i][0])  # sorted é estável, como lrc.parse
        return list(range(len(self.rows)))

    # ------------------------------------------------------------ dados
    def load(self):
        t = Track(self.target)
        path = lrc.lyrics_path(self.target)
        text = ""
        if os.path.isfile(path):
            try:
                text = lrc.read_text(path)
            except Exception as e:
                messagebox.showwarning("Editar letra", f"Não foi possível ler a letra atual:\n{e}\n\n"
                                                      "O editor vai começar vazio.", parent=self.app)
        self.rows, offset, self.headers = text_to_rows(text)
        self.offset = offset or 0.0
        if not self.headers:
            self.headers = ([("ar", t.artist)] if t.artist else []) + [("ti", t.song)]

    def alive(self):
        try:
            return bool(self.win.winfo_exists())
        except tk.TclError:
            return False

    # ------------------------------------------------------------ interface
    def label(self, parent, text, fg=None, size=9, bold=False, anchor="w", **kw):
        c = self.app.c
        return tk.Label(parent, text=text, bg=c["panel"], fg=fg or c["sub"], anchor=anchor,
                        font=self.app.bold(size) if bold else (self.app.ff, size), **kw)

    def button(self, parent, text, cmd, kind="pill", icon=None, tip=None, **kw):
        b = PillBtn(parent, self.app, text, cmd, kind=kind, icon=icon, **kw)
        b.tooltip = tip
        return b

    def build(self):
        app, c = self.app, self.app.c
        self.c = c
        win = self.win = tk.Toplevel(app)
        win.title("Editar letra")
        win.configure(bg=c["panel"])
        win.transient(app)
        win.minsize(820, 600)
        win.protocol("WM_DELETE_WINDOW", self.close)
        app.style.configure("Lyr.Spot.Treeview", font=(app.ff, 12), rowheight=36)
        label, button = self.label, self.button

        label(win, "EDITAR LETRA", bold=True).pack(fill="x", padx=18, pady=(16, 0))
        label(win, os.path.basename(self.target), fg=c["fg"], size=10).pack(fill="x", padx=18)

        # passos (abas) e contador de frases marcadas
        tabs = tk.Frame(win, bg=c["panel"])
        tabs.pack(fill="x", padx=18, pady=(12, 8))
        self.tab_btns = {}
        for key, text in (("text", "1. Escrever letra"), ("sync", "2. Marcar tempos"),
                          ("tr", "3. Tradução")):
            b = tk.Label(tabs, text=text, cursor="hand2", padx=16, pady=6, font=app.bold(10))
            b.pack(side="left", padx=(0, 6))
            b.bind("<Button-1>", lambda e, k=key: self.show_page(k))
            self.tab_btns[key] = b
        self.count_lbl = label(tabs, "", size=10)
        self.count_lbl.pack(side="right")

        # rodapé (empacotado antes das páginas para nunca sumir)
        bottom = tk.Frame(win, bg=c["panel"])
        bottom.pack(side="bottom", fill="x", padx=18, pady=14)
        button(bottom, "Salvar", self.save, kind="accent", padx=20, tip="Salvar (Ctrl+S)").pack(side="right")
        button(bottom, "Fechar", self.close).pack(side="right", padx=8)
        more = button(bottom, "", lambda: self.popup_more(more), icon="more", padx=9,
                      tip="Mais opções")
        more.pack(side="right")
        self.adjust_btn = button(bottom, "", self.open_adjust, icon="clock", caret=True)
        self.status = label(bottom, "", size=10)
        self.status.pack(side="left", fill="x", expand=True, padx=(12, 8))

        pages = tk.Frame(win, bg=c["panel"])
        pages.pack(fill="both", expand=True, padx=18)
        self.trp = TranslationPage(self, pages)
        self.pages = {"text": self.build_text_page(pages), "sync": self.build_sync_page(pages),
                      "tr": self.trp.frame}

        # teclas dos passos 2 e 3 (fora das caixas de texto): (passo 2, passo 3)
        trp = self.trp
        keys = {("<space>",): (self.mark, None),
                ("<Return>", "<KP_Enter>"): (self.mark, trp.edit_current),
                ("<BackSpace>",): (self.undo_mark, None),
                ("<Delete>",): (self.clear_time, trp.clear_current),
                ("<Insert>",): (None, trp.push_down),
                ("<Control-z>", "<Control-Z>"): (None, trp.undo_op),
                ("<minus>", "<KP_Subtract>"): (lambda: self.nudge(-STEP), None),
                ("<plus>", "<equal>", "<KP_Add>"): (lambda: self.nudge(STEP), None),
                ("<Left>",): (lambda: self.skip(-SEEK), None),
                ("<Right>",): (lambda: self.skip(SEEK), None),
                ("<p>", "<P>"): (self.play_pause, None),
                ("<F2>",): (self.edit_current, trp.edit_current),
                ("<Up>",): (lambda: self.move_cursor(-1), lambda: trp.move_cursor(-1)),
                ("<Down>",): (lambda: self.move_cursor(1), lambda: trp.move_cursor(1))}
        for seqs, (fn, tr_fn) in keys.items():
            for seq in seqs:
                win.bind(seq, self.sync_key(fn, tr_fn))
        win.bind("<Control-s>", lambda e: (self.save(), "break")[1])
        win.bind("<Escape>", lambda e: self.close())

        w, h = 980, 700
        x = app.winfo_rootx() + (app.winfo_width() - w) // 2
        y = app.winfo_rooty() + (app.winfo_height() - h) // 3
        win.geometry(f"{w}x{h}+{max(0, x)}+{max(0, y)}")

    def build_text_page(self, parent):
        c, ff = self.app.c, self.app.ff
        page = tk.Frame(parent, bg=c["panel"])
        wrap(self.label(page, "Cole ou digite a letra, uma frase por linha. Linhas em branco separam as "
                              f"estrofes e uma linha só com {INSTRUMENTAL} marca um trecho instrumental. "
                              "Também dá para colar um .lrc inteiro (com os tempos).",
                        size=10, justify="left")).pack(fill="x", pady=(0, 8))
        foot = tk.Frame(page, bg=c["panel"])
        foot.pack(side="bottom", fill="x", pady=(8, 0))
        self.button(foot, "Próximo: marcar os tempos  →", lambda: self.show_page("sync"),
                    kind="accent").pack(side="right")
        box = tk.Frame(page, bg=c["bg"])
        box.pack(fill="both", expand=True)
        self.text = tk.Text(box, wrap="word", undo=True, relief="flat", bd=0, highlightthickness=0,
                            padx=14, pady=10, font=(ff, 13), spacing1=2, spacing3=2,
                            bg=c["bg"], fg=c["fg"], insertbackground=c["fg"],
                            selectbackground=c["sel"], selectforeground=c["fg"])
        vs = ttk.Scrollbar(box, orient="vertical", style="Spot.Vertical.TScrollbar",
                           command=self.text.yview)
        self.text.configure(yscrollcommand=vs.set)
        self.text.pack(side="left", fill="both", expand=True)
        vs.pack(side="right", fill="y")
        return page

    def build_sync_page(self, parent):
        app, c, ff = self.app, self.app.c, self.app.ff
        label, button = self.label, self.button
        page = tk.Frame(parent, bg=c["panel"])

        # mini player: tocar/pausar, ±5 s e barra de progresso clicável
        top = tk.Frame(page, bg=c["panel"])
        top.pack(fill="x", pady=(0, 8))
        self.play_btn = button(top, "", self.play_pause, icon="play", padx=10, tip="Tocar / pausar (P)")
        self.play_btn.pack(side="left")
        button(top, "5 s", lambda: self.skip(-SEEK), icon="rewind", padx=10).pack(side="left", padx=(6, 0))
        button(top, "5 s", lambda: self.skip(SEEK), icon="forward", padx=10).pack(side="left", padx=(6, 0))
        self.pos_lbl = label(top, "0:00", fg=c["fg"], size=10, width=6, anchor="e")
        self.pos_lbl.pack(side="left", padx=(10, 2))
        self.len_lbl = label(top, fmt_time(self.length) if self.length > 0 else "", size=10, width=6)
        self.len_lbl.pack(side="right")
        self.seek = Slider(top, app, on_change=self.on_seek_drag, on_release=self.on_seek_drop)
        self.seek.pack(side="left", fill="x", expand=True, padx=4)

        # ação principal, embaixo da lista
        foot = tk.Frame(page, bg=c["panel"])
        foot.pack(side="bottom", fill="x", pady=(12, 0))
        self.mark_btn = button(foot, "", self.mark, kind="accent", icon="play",
                               font=app.bold(12), padx=26, pady=11)
        self.mark_btn.pack()
        hint = tk.Frame(foot, bg=c["panel"])
        hint.pack(pady=(8, 0))
        label(hint, "Espaço marca a frase   ·   Backspace desfaz   ·   ").pack(side="left")
        link = label(hint, "ver todos os atalhos", fg=c["accent_text"], cursor="hand2")
        link.config(font=(ff, 9, "underline"))
        link.pack(side="left")
        link.bind("<Button-1>", lambda e: self.show_shortcuts())

        # lista de frases
        mid = tk.Frame(page, bg=c["bg"])
        mid.pack(fill="both", expand=True)
        tree = self.tree = ttk.Treeview(mid, columns=("n", "time", "text"), show="headings",
                                        selectmode="browse", style="Lyr.Spot.Treeview")
        for col, text, width, anchor, stretch in (("n", "#", 56, "center", False),
                                                   ("time", "TEMPO", 110, "center", False),
                                                   ("text", "FRASE", 600, "w", True)):
            tree.heading(col, text=text, anchor=anchor)
            tree.column(col, width=width, anchor=anchor, stretch=stretch)
        self.paint_tags()
        vs = ttk.Scrollbar(mid, orient="vertical", style="Spot.Vertical.TScrollbar", command=tree.yview)
        tree.configure(yscrollcommand=lambda *a: (vs.set(*a), self.on_tree_scroll()))
        tree.pack(side="left", fill="both", expand=True)
        vs.pack(side="right", fill="y")
        tree.bind("<<TreeviewSelect>>", lambda e: self.on_select())
        tree.bind("<Motion>", self.on_hover)
        tree.bind("<Leave>", lambda e: (self.set_hover(-1), tree.configure(cursor="")))
        tree.bind("<Button-1>", self.on_click)
        tree.bind("<Double-1>", self.on_double)
        tree.bind("<Button-3>", self.on_right_click)
        tree.bind("<Configure>", lambda e: self.place_row_bar(), add="+")

        # ações da frase escolhida, sobre a própria linha (à direita)
        bar = self.row_bar = tk.Frame(tree, bg=c["sel"])
        small = dict(font=(ff, 9), padx=8, pady=3)
        self.bar_time = [
            button(bar, "−0,1 s", lambda: self.nudge(-STEP), tip="Tempo 0,1 s antes (−)", **small),
            button(bar, "+0,1 s", lambda: self.nudge(STEP), tip="Tempo 0,1 s depois (+)", **small),
            button(bar, "", self.clear_time, icon="close", tip="Apagar o tempo (Delete)", **small)]
        self.bar_edit = button(bar, "", self.edit_current, icon="edit",
                               tip="Editar o texto (F2 ou duplo clique)", **small)
        return page

    def paint_tags(self):
        """Cores de karaokê na lista: já cantadas apagadas, a que toca em verde."""
        c = self.c = self.app.c
        self.tree.tag_configure("untimed", foreground=c["sub"])
        self.tree.tag_configure("past", foreground=mix(c["fg"], c["bg"], 0.65))
        self.tree.tag_configure("now", foreground=c["accent_text"])

    def say(self, text):
        self.status.config(text=text)

    def show_page(self, key):
        if key == self.page:
            return
        if self.page == "text":
            self.apply_text()
        elif self.page == "sync":
            self.end_edit()
        elif self.page == "tr":
            self.trp.end_edit()
        if key in ("sync", "tr") and not self.rows:
            if self.page is None:  # abriu direto na tradução, mas a música não tem letra
                self.show_page("text")
            self.say("Escreva ou cole a letra primeiro.")
            self.text.focus_set()
            return
        if self.page:
            self.pages[self.page].pack_forget()
        self.page = key
        self.pages[key].pack(fill="both", expand=True)
        c = self.app.c  # paleta atual (o tema pode ter mudado com o editor aberto)
        for k, b in self.tab_btns.items():
            b.config(bg=c["pill"] if k == key else c["panel"], fg=c["fg"] if k == key else c["sub"])
        if key == "text":
            self.adjust_btn.pack_forget()
            self.count_lbl.pack_forget()
            self.text.delete("1.0", "end")
            self.text.insert("1.0", rows_to_text(self.rows))
            self.text.edit_reset()
            self.text.edit_modified(False)
            self.text.mark_set("insert", "1.0")
            self.text.focus_set()
            self.say("")
        elif key == "tr":
            self.adjust_btn.pack_forget()
            self.count_lbl.pack(side="right")
            self.row_bar.place_forget()
            self.trp.show()
        else:
            self.trp.row_bar.place_forget()
            self.adjust_btn.pack(side="left", before=self.status)
            self.count_lbl.pack(side="right")
            todo = [i for i, r in enumerate(self.rows) if r[0] is None]
            self.select(todo[0] if todo else self.cursor() if self.cursor() >= 0 else 0)
            self.tree.focus_set()
            self.say("Dê play e aperte Espaço no começo de cada frase." if todo else
                     "Todas as frases têm tempo. Clique no número de uma frase para ouvir a partir dela.")
            self.update_mark_btn()
            self.win.after_idle(self.place_row_bar)

    def apply_text(self):
        """Leva o que foi digitado no passo 1 para a lista de frases."""
        if not self.text.edit_modified():
            return
        rows, offset, headers = text_to_rows(self.text.get("1.0", "end-1c"))
        keep_times(self.rows, rows)
        self.trp.remap([r[1] for r in self.rows], [r[1] for r in rows])  # traduções acompanham
        self.rows = rows
        if offset is not None:
            self.offset = offset
        if headers:
            self.headers = headers
        self.undo.clear()
        self.text.edit_modified(False)
        self.dirty = True
        self.fill_tree()

    # ------------------------------------------------------------ lista de frases
    def fill_tree(self):
        self.tree.delete(*self.tree.get_children())
        self.now_row = self.cur_row = self.hover_row = -1
        for i in range(len(self.rows)):
            self.tree.insert("", "end", iid=str(i))
            self.refresh_row(i)
        self.update_count()
        self.update_adjust_btn()

    def refresh_row(self, i):
        t, txt, _ = self.rows[i]
        if i == self.now_row:
            tag = "now"
        elif t is None:
            tag = "untimed"
        elif i < self.now_row:
            tag = "past"
        else:
            tag = ""
        n = "▶" if i == self.hover_row else "●" if i == self.cur_row else str(i + 1)
        self.tree.item(str(i), values=(n, fmt_mark(t), txt or INSTRUMENTAL),
                       tags=(tag,) if tag else ())

    def refresh_all(self):
        for i in range(len(self.rows)):
            self.refresh_row(i)

    def update_count(self):
        n = len(self.rows)
        done = sum(r[0] is not None for r in self.rows)
        c = self.app.c
        self.count_lbl.config(text=f"{done} de {n} frases marcadas" if n else "",
                              fg=c["accent_text"] if n and done == n else c["sub"])

    def cursor(self):
        sel = self.tree.selection()
        return int(sel[0]) if sel else -1

    def select(self, i):
        if 0 <= i < len(self.rows):
            iid = str(i)
            self.tree.selection_set(iid)
            self.tree.focus(iid)
            self.tree.see(iid)

    def move_cursor(self, d):
        if self.win.focus_get() is self.tree:
            return  # a própria lista já trata ↑ ↓
        self.select(max(0, min(len(self.rows) - 1, self.cursor() + d)))

    def on_select(self):
        self.end_edit()
        old, self.cur_row = self.cur_row, self.cursor()
        for i in (old, self.cur_row):
            if 0 <= i < len(self.rows):
                self.refresh_row(i)
        self.place_row_bar()
        self.update_mark_btn()

    def set_hover(self, i):
        if i == self.hover_row:
            return
        old, self.hover_row = self.hover_row, i
        for k in (old, i):
            if 0 <= k < len(self.rows):
                self.refresh_row(k)

    def on_hover(self, e):
        row = self.tree.identify_row(e.y)
        self.set_hover(int(row) if row else -1)
        on_number = bool(row) and self.tree.identify_column(e.x) == "#1"
        self.tree.configure(cursor="hand2" if on_number else "")

    def on_click(self, e):
        """Clique no número da frase: ouve a partir dela."""
        row = self.tree.identify_row(e.y)
        if row and self.tree.identify_column(e.x) == "#1":
            self.tree.focus_set()
            self.select(int(row))
            self.listen()
            return "break"

    def on_double(self, e):
        row = self.tree.identify_row(e.y)
        if row and self.tree.identify_column(e.x) != "#1":
            self.select(int(row))
            self.start_edit(int(row))
            return "break"

    def on_right_click(self, e):
        row = self.tree.identify_row(e.y)
        if not row:
            return
        i = int(row)
        self.select(i)
        state = "normal" if self.rows[i][0] is not None else "disabled"
        menu = self.app.themed_menu(self.win)
        menu.add_command(label="Ouvir a partir desta frase", command=self.listen)
        menu.add_command(label="Editar o texto", command=lambda: self.start_edit(i))
        menu.add_separator()
        menu.add_command(label="Tempo 0,1 s antes", command=lambda: self.nudge(-STEP), state=state)
        menu.add_command(label="Tempo 0,1 s depois", command=lambda: self.nudge(STEP), state=state)
        menu.add_command(label="Apagar o tempo", command=self.clear_time, state=state)
        menu.tk_popup(e.x_root, e.y_root)

    def on_tree_scroll(self):
        if self.edit_entry is not None:
            self.end_edit()
        self.place_row_bar()

    def place_row_bar(self):
        """Mostra as ações (±0,1 s, apagar tempo, editar) sobre a frase escolhida."""
        bar = getattr(self, "row_bar", None)
        if bar is None or not self.alive():
            return
        i = self.cursor()
        box = (self.tree.bbox(str(i)) if self.page == "sync" and self.edit_entry is None
               and 0 <= i < len(self.rows) else "")
        if not box:
            bar.place_forget()
            return
        for b in self.bar_time + [self.bar_edit]:
            b.pack_forget()
        shown = (self.bar_time if self.rows[i][0] is not None else []) + [self.bar_edit]
        for b in shown:
            b.pack(side="left", padx=(4, 0))
        bar.config(bg=self.app.c["sel"])
        bar.update_idletasks()
        x, y, w, h = box
        bar.place(x=x + w - bar.winfo_reqwidth() - 10, y=y + (h - bar.winfo_reqheight()) // 2)
        bar.lift()

    # ------------------------------------------------------------ editar o texto de uma frase
    def edit_current(self):
        i = self.cursor()
        if 0 <= i < len(self.rows):
            self.start_edit(i)

    def start_edit(self, i):
        self.end_edit()
        iid = str(i)
        self.tree.see(iid)
        self.tree.update_idletasks()
        box = self.tree.bbox(iid, "text")
        if not box:
            return
        x, y, w, h = box
        c = self.app.c
        e = tk.Entry(self.tree, relief="flat", bd=0, font=(self.app.ff, 12), bg=c["pill"], fg=c["fg"],
                     insertbackground=c["fg"], highlightthickness=1, highlightbackground=c["accent"],
                     highlightcolor=c["accent"], selectbackground=c["accent"],
                     selectforeground="#000000")
        e.insert(0, self.rows[i][1])
        e.place(x=x, y=y + 3, width=max(120, w - 12), height=h - 6)
        e.select_range(0, "end")
        e.icursor("end")
        e.focus_set()
        for seq in ("<Return>", "<KP_Enter>"):
            e.bind(seq, lambda ev: (self.end_edit(True), "break")[1])
        e.bind("<Escape>", lambda ev: (self.end_edit(False), "break")[1])
        e.bind("<FocusOut>", lambda ev: self.end_edit(True))
        self.edit_entry, self.edit_row = e, i
        self.row_bar.place_forget()
        self.say("Enter confirma, Esc cancela.")

    def end_edit(self, apply=True):
        e, i = self.edit_entry, self.edit_row
        if e is None:
            return
        self.edit_entry, self.edit_row = None, -1
        if apply and 0 <= i < len(self.rows):
            txt = lrc.CTRL_RE.sub("", e.get()).strip()
            if txt == INSTRUMENTAL:
                txt = ""
            if txt != self.rows[i][1]:
                self.rows[i][1] = txt
                self.dirty = True
                self.refresh_row(i)
                self.say(f"Frase {i + 1} alterada.")
            else:
                self.say("")
        else:
            self.say("")
        try:
            e.destroy()
        except tk.TclError:
            pass
        if self.alive():
            self.tree.focus_set()
            self.place_row_bar()
            self.update_mark_btn()

    def set_time(self, i, t):
        self.rows[i][0] = None if t is None else round(max(0.0, t), 2)
        self.dirty = True
        self.refresh_row(i)
        self.update_count()
        if i == self.cursor():
            self.place_row_bar()  # com ou sem os botões de tempo

    # ------------------------------------------------------------ marcar
    def sync_key(self, fn, tr_fn=None):
        """Tecla dos passos 2 (fn) e 3 (tr_fn); não atrapalha quem está digitando numa
        caixa de texto."""
        def handler(_e=None):
            run = fn if self.page == "sync" else tr_fn if self.page == "tr" else None
            if run is None or isinstance(self.win.focus_get(), (tk.Entry, tk.Text)):
                return None
            run()
            return "break"  # não deixa o Espaço chegar no atalho de pausar do player
        return handler

    def playing_here(self):
        a = self.app
        return a.state != "stopped" and a.playing_path == norm(self.target)

    def resume_point(self):
        """Onde começar a tocar: um pouco antes da última frase já marcada antes da atual."""
        i = self.cursor()
        prev = [r[0] for r in self.rows[:max(0, i)] if r[0] is not None]
        return max(0.0, prev[-1] - self.offset - PREROLL) if prev else 0.0

    def update_mark_btn(self):
        """O botão principal diz o que o próximo toque vai fazer."""
        a, i = self.app, self.cursor()
        if not self.playing_here():
            state = ("Tocar e começar a marcar", "play")
        elif a.state == "paused":
            state = ("Continuar e marcar", "play")
        else:
            txt = (self.rows[i][1] if 0 <= i < len(self.rows) else "") or INSTRUMENTAL
            if len(txt) > MARK_CHARS:
                txt = txt[:MARK_CHARS - 1].rstrip() + "…"
            state = (f"Marcar  “{txt}”", "clock")
        if state != self.mark_state:
            self.mark_state = state
            self.mark_btn.set(*state)

    def mark(self):
        if not self.rows:
            return
        a = self.app
        if not self.playing_here():
            start = self.resume_point()
            a.editor_play(self.target, start)
            self.say(f"Tocando a partir de {fmt_time(start)}. Aperte Espaço quando cada frase começar.")
        elif a.state == "paused":
            a.toggle_pause()
            self.say("Continuando. Aperte Espaço quando cada frase começar.")
        else:
            i = max(0, self.cursor())
            self.undo.append((i, self.rows[i][0]))
            self.set_time(i, a.current_pos())
            if i + 1 < len(self.rows):
                self.select(i + 1)
                self.say(f"Frase {i + 1} marcada em {fmt_mark(self.rows[i][0])}.")
            else:
                self.say("Última frase marcada! Clique no número de uma frase para conferir e "
                         "depois em Salvar.")
        self.update_mark_btn()

    def undo_mark(self):
        if not self.undo:
            self.say("Nada para desfazer.")
            return
        i, old = self.undo.pop()
        if i < len(self.rows):
            self.set_time(i, old)
            self.select(i)
            self.say(f"Marcação da frase {i + 1} desfeita.")

    def clear_time(self):
        i = self.cursor()
        if 0 <= i < len(self.rows) and self.rows[i][0] is not None:
            self.undo.append((i, self.rows[i][0]))
            self.set_time(i, None)
            self.say(f"Tempo da frase {i + 1} apagado (Backspace desfaz).")

    def nudge(self, d):
        i = self.cursor()
        if not 0 <= i < len(self.rows):
            return
        if self.rows[i][0] is None:
            self.say("Esta frase ainda não tem tempo: marque-a primeiro.")
            return
        self.set_time(i, self.rows[i][0] + d)
        self.say(f"Frase {i + 1}: {fmt_mark(self.rows[i][0])}.")

    # ------------------------------------------------------------ letra inteira adiantada/atrasada
    def update_adjust_btn(self):
        d = round(-self.offset, 1)
        self.adjust_btn.set("Adiantar/atrasar a letra" if d == 0 else f"Letra inteira: {fmt_delay(d)}")
        if self.adjust_win is not None and self.adjust_win.winfo_exists():
            self.adjust_val.config(text=fmt_delay(d))

    def set_delay(self, d):
        """Positivo = a letra aparece depois (no .lrc vira [offset:] negativo). None = zerar."""
        self.offset = 0.0 if d is None else round(self.offset - d, 1)
        self.update_adjust_btn()
        self.dirty = True
        self.now_row = -2  # redesenha o destaque

    def open_adjust(self):
        if self.adjust_win is not None and self.adjust_win.winfo_exists():
            self.adjust_win.lift()
            return
        c, label, button = self.app.c, self.label, self.button
        w = self.adjust_win = tk.Toplevel(self.win)
        w.title("Adiantar ou atrasar a letra")
        w.configure(bg=c["panel"])
        w.transient(self.win)
        w.resizable(False, False)
        label(w, "Use quando a letra inteira aparece cedo ou tarde demais em relação à voz. "
                 "Todas as frases mudam juntas; as marcações continuam como estão.",
              size=10, justify="left", wraplength=400).pack(fill="x", padx=18, pady=(16, 12))
        row = tk.Frame(w, bg=c["panel"])
        row.pack(padx=18)
        button(row, "Mostrar antes", lambda: self.set_delay(-STEP), icon="rewind").pack(side="left")
        self.adjust_val = label(row, fmt_delay(-self.offset), fg=c["fg"], size=12, bold=True,
                                width=8, anchor="center")
        self.adjust_val.pack(side="left", padx=8)
        button(row, "Mostrar depois", lambda: self.set_delay(STEP), icon="forward").pack(side="left")
        label(w, "Cada clique muda 0,1 s. Dê play para conferir enquanto ajusta.").pack(
            fill="x", padx=18, pady=(10, 0))
        foot = tk.Frame(w, bg=c["panel"])
        foot.pack(fill="x", padx=18, pady=14)
        button(foot, "Pronto", w.destroy, kind="accent", padx=18).pack(side="right")
        button(foot, "Zerar", lambda: self.set_delay(None)).pack(side="right", padx=8)
        w.bind("<Escape>", lambda e: w.destroy())
        w.update_idletasks()
        b = self.adjust_btn
        w.geometry(f"+{b.winfo_rootx()}+{max(0, b.winfo_rooty() - w.winfo_reqheight() - 40)}")

    def show_shortcuts(self):
        if self.keys_win is not None and self.keys_win.winfo_exists():
            self.keys_win.lift()
            return
        c, label = self.app.c, self.label
        w = self.keys_win = tk.Toplevel(self.win)
        w.title("Atalhos do editor")
        w.configure(bg=c["panel"])
        w.transient(self.win)
        w.resizable(False, False)
        grid = tk.Frame(w, bg=c["panel"])
        grid.pack(padx=20, pady=(16, 6))
        for r, (key, what) in enumerate(SHORTCUTS):
            label(grid, key, fg=c["fg"], size=10, bold=True).grid(row=r, column=0, sticky="w", pady=3)
            label(grid, what, size=10).grid(row=r, column=1, sticky="w", padx=(18, 0), pady=3)
        foot = tk.Frame(w, bg=c["panel"])
        foot.pack(fill="x", padx=20, pady=14)
        self.button(foot, "Fechar", w.destroy).pack(side="right")
        w.bind("<Escape>", lambda e: w.destroy())
        w.update_idletasks()
        x = self.win.winfo_rootx() + (self.win.winfo_width() - w.winfo_reqwidth()) // 2
        y = self.win.winfo_rooty() + (self.win.winfo_height() - w.winfo_reqheight()) // 2
        w.geometry(f"+{max(0, x)}+{max(0, y)}")

    def popup_more(self, btn):
        menu = self.app.themed_menu(self.win)
        menu.add_command(label="Exportar .lrc…", command=self.export)
        menu.tk_popup(btn.winfo_rootx(), btn.winfo_rooty() + btn.winfo_height())

    # ------------------------------------------------------------ tocar
    def play_pause(self):
        if self.playing_here():
            self.app.toggle_pause()
        else:
            self.app.editor_play(self.target, self.resume_point())

    def skip(self, d):
        if self.playing_here():
            self.app.seek_seconds(self.app.current_pos() + d)

    def track_length(self):
        if self.playing_here() and self.app.length > 0:
            return self.app.length
        return self.length

    def on_seek_drag(self, f):
        length = self.track_length()
        if length > 0:
            self.pos_lbl.config(text=fmt_time(f * length))

    def on_seek_drop(self, f):
        length = self.track_length()
        if length <= 0:
            return
        if self.playing_here():
            self.app.seek_seconds(f * length)
        else:
            self.app.editor_play(self.target, f * length)

    def listen(self):
        """Toca a partir do começo exato da frase escolhida."""
        i = self.cursor()
        if not 0 <= i < len(self.rows):
            return
        t = self.rows[i][0]
        if t is None:
            prev = [r[0] for r in self.rows[:i] if r[0] is not None]
            if not prev:
                self.say("Esta frase ainda não tem tempo. Use “Tocar e começar a marcar”.")
                return
            t = prev[-1]
            self.say("Esta frase ainda não tem tempo: tocando da última frase marcada antes dela.")
        self.app.editor_play(self.target, max(0.0, t - self.offset))

    def tick(self):
        self.job = None
        if not self.alive():
            return
        try:
            a = self.app
            if a.c is not self.c:  # o tema mudou com o editor aberto
                self.paint_tags()
                self.trp.paint_tags()
                self.update_count()
                self.trp.update_count()
                self.place_row_bar()
                self.trp.place_row_bar()
            here = self.playing_here()
            pos = a.current_pos() if here else 0.0
            if not self.seek.dragging:
                length = self.track_length()
                self.pos_lbl.config(text=fmt_time(pos))
                self.seek.set(pos / length if length > 0 else 0.0)
                if length > 0:
                    self.len_lbl.config(text=fmt_time(length))
            icon = "pause" if here and a.state == "playing" else "play"
            if self.play_btn.icon != icon:
                self.play_btn.set(icon=icon)
            now, best = -1, None
            if here:
                at = pos + self.offset
                for i, (t, _, _) in enumerate(self.rows):
                    if t is not None and t <= at and (best is None or t >= best):
                        now, best = i, t
            if now != self.now_row:
                self.now_row = now
                self.refresh_all()
                if self.page == "tr" and self.trp.edit_entry is None:
                    self.trp.refresh_all()
            self.update_mark_btn()
        except Exception as e:
            print("Erro no editor de letra:", e)
        self.job = self.win.after(100, self.tick)

    # ------------------------------------------------------------ salvar
    def flush(self):
        """Leva para os dados o que estiver sendo editado (texto do passo 1, caixas de edição)."""
        if self.page == "text":
            self.apply_text()
        else:
            self.end_edit()
            self.trp.end_edit()

    def lrc_text(self):
        """Texto final do .lrc, ou None se não for para salvar."""
        self.flush()
        if not self.rows:
            messagebox.showinfo("Editar letra", "A letra está vazia.", parent=self.win)
            return None
        missing = [i + 1 for i, r in enumerate(self.rows) if r[0] is None]
        if missing and len(missing) < len(self.rows):
            first = ", ".join(map(str, missing[:8])) + ("…" if len(missing) > 8 else "")
            if not messagebox.askyesno(
                    "Editar letra",
                    f"{len(missing)} frase(s) ainda sem tempo ({first}).\n\nNuma letra sincronizada elas "
                    "ficam de fora. Salvar mesmo assim?", parent=self.win):
                return None
        headers = [h for h in self.headers if h[0] != "re"] + [("re", lrc.EDITOR_TAG)]
        return lrc.format_lrc(self.rows, self.offset, headers)

    def saved(self):
        self.dirty = False
        self.app.lyr_auto_state.pop(norm(self.target), None)
        self.app.lyr_key = None  # o painel recarrega a letra

    def save(self):
        if not os.path.isfile(self.target):
            messagebox.showerror("Editar letra", "A música não está mais neste lugar (foi renomeada "
                                                 "ou apagada). Use “Exportar .lrc…”.", parent=self.win)
            return False
        self.flush()
        # a letra só é regravada se mudou: adicionar uma tradução não marca a letra como
        # editada à mão
        original = self.dirty or not os.path.isfile(lrc.lyrics_path(self.target))
        if not original and not self.trp.dirty:
            self.say("Nenhuma alteração para salvar.")
            return True
        if original:
            text = self.lrc_text()
            if text is None:
                return False
            try:
                lrc.save_text(self.target, text)
            except OSError as e:
                messagebox.showerror("Editar letra", f"Não foi possível salvar a letra:\n{e}",
                                     parent=self.win)
                return False
        saved_tr = sorted(self.trp.dirty | (set(self.trp.data) if original else set()))
        try:
            self.trp.save(original)
        except OSError as e:
            messagebox.showerror("Editar letra", f"Não foi possível salvar a tradução:\n{e}",
                                 parent=self.win)
            return False
        self.saved()
        names = ([os.path.basename(lrc.lyrics_path(self.target))] if original else []) + \
                [os.path.basename(lrc.translation_path(self.target, k)) for k in saved_tr
                 if os.path.isfile(lrc.translation_path(self.target, k))]
        self.say("Salvo: " + ", ".join(names) + "." if names else "Salvo.")
        return True

    def export(self):
        text = self.lrc_text()
        if text is None:
            return
        dst = lrc.lyrics_path(self.target)
        path = filedialog.asksaveasfilename(
            parent=self.win, title="Exportar letra", defaultextension=".lrc",
            initialdir=os.path.dirname(dst), initialfile=os.path.basename(dst),
            filetypes=[("Letra sincronizada", "*.lrc"), ("Todos", "*.*")])
        if not path:
            return
        try:
            atomic_write(path, text)
        except OSError as e:
            messagebox.showerror("Editar letra", f"Não foi possível exportar:\n{e}", parent=self.win)
            return
        if norm(path) == norm(dst):
            self.saved()
        self.say(f"Exportado: {os.path.basename(path)}.")

    def close(self):
        """Fecha o editor (pergunta antes se houver alterações). Devolve True se fechou."""
        if not self.alive():
            return True
        self.flush()
        if self.dirty or self.trp.dirty:
            ans = messagebox.askyesnocancel("Editar letra", "Salvar as alterações na letra?",
                                            parent=self.win)
            if ans is None or (ans and not self.save()):
                return False
        if self.job:
            self.win.after_cancel(self.job)
            self.job = None
        self.win.destroy()
        if getattr(self.app, "lyr_editor", None) is self:
            self.app.lyr_editor = None
        return True
