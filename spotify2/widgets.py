"""Widgets próprios desenhados em Canvas (estilo Spotify)."""
import tkinter as tk

from .icons import button_image, glyph_image, ui_icon


class Slider(tk.Canvas):
    """Barra fina estilo Spotify (progresso e volume)."""

    def __init__(self, parent, app, on_change=None, on_release=None, **kw):
        kw.setdefault("width", 1)  # largura mínima: o pack expande depois
        super().__init__(parent, height=18, highlightthickness=0, bd=0, cursor="hand2", **kw)
        self.app = app
        self.on_change = on_change
        self.on_release = on_release
        self.value = 0.0
        self.dragging = False
        self.hover = False
        self.bind("<Configure>", lambda e: self.draw())
        self.bind("<Enter>", lambda e: self._hov(True))
        self.bind("<Leave>", lambda e: self._hov(False))
        self.bind("<ButtonPress-1>", self._press)
        self.bind("<B1-Motion>", self._move)
        self.bind("<ButtonRelease-1>", self._release)

    def _hov(self, v):
        self.hover = v
        self.draw()

    def _frac(self, x):
        w = max(1, self.winfo_width() - 12)
        return min(1.0, max(0.0, (x - 6) / w))

    def _press(self, e):
        self.dragging = True
        self.value = self._frac(e.x)
        self.draw()
        if self.on_change:
            self.on_change(self.value)

    def _move(self, e):
        if self.dragging:
            self.value = self._frac(e.x)
            self.draw()
            if self.on_change:
                self.on_change(self.value)

    def _release(self, e):
        if self.dragging:
            self.dragging = False
            self.value = self._frac(e.x)
            self.draw()
            if self.on_release:
                self.on_release(self.value)

    def set(self, v):
        if not self.dragging:
            self.value = min(1.0, max(0.0, v))
            self.draw()

    def draw(self):
        c = self.app.c
        self.configure(bg=self.master.cget("bg"))
        self.delete("all")
        w, h = self.winfo_width(), self.winfo_height()
        y = h // 2
        x0, x1 = 6, max(7, w - 6)
        xv = x0 + (x1 - x0) * self.value
        self.create_line(x0, y, x1, y, width=4, fill=c["track"], capstyle="round")
        active = self.hover or self.dragging
        if xv > x0:
            self.create_line(x0, y, xv, y, width=4,
                             fill=c["accent"] if active else c["fg"], capstyle="round")
        if active:
            self.create_oval(xv - 6, y - 6, xv + 6, y + 6, fill=c["fg"], outline="")


class RoundBtn(tk.Canvas):
    """Botão circular (play)."""

    def __init__(self, parent, app, size, kind, glyph, command):
        super().__init__(parent, width=size, height=size, highlightthickness=0, bd=0, cursor="hand2")
        self.app, self.size, self.kind, self.glyph = app, size, kind, glyph
        self.hover = False
        self.bind("<Button-1>", lambda e: command())
        self.bind("<Enter>", lambda e: self._hov(True))
        self.bind("<Leave>", lambda e: self._hov(False))

    def _hov(self, v):
        self.hover = v
        self.draw()

    def set_glyph(self, g):
        self.glyph = g
        self.draw()

    def draw(self):
        c = self.app.c
        self.configure(bg=self.master.cget("bg"))
        self.delete("all")
        s = self.size
        if self.kind == "accent":
            fill = c["accent_h"] if self.hover else c["accent"]
            glyph_color = "#000000"
        else:
            fill, glyph_color = c["fg"], c["bg"]
        self._img = button_image("pause" if self.glyph == "❚❚" else "play", s, fill, glyph_color,
                                 1.0 if self.hover else 0.94)
        self.create_image(s // 2, s // 2, image=self._img)


class IconBtn(tk.Canvas):
    """Botão com ícone desenhado (anterior, próxima, aleatório, repetir, letras, volume)."""

    def __init__(self, parent, app, name, command, size=28):
        super().__init__(parent, width=size, height=size, highlightthickness=0, bd=0, cursor="hand2")
        self.app, self.name, self.size = app, name, size
        self.active = False
        self.hover = False
        self.bind("<Button-1>", lambda e: command())
        self.bind("<Enter>", lambda e: self._hov(True))
        self.bind("<Leave>", lambda e: self._hov(False))

    def _hov(self, v):
        self.hover = v
        self.draw()

    def draw(self):
        c = self.app.c
        self.configure(bg=self.master.cget("bg"))
        self.delete("all")
        color = c["accent_text"] if self.active else (c["fg"] if self.hover else c["sub"])
        dot = self.active and self.name in ("shuffle", "repeat", "repeat1", "lyrics")
        self._img = glyph_image(self.name, self.size, color, dot)
        self.create_image(self.size // 2, self.size // 2, image=self._img)


class PillBtn(tk.Frame):
    """Botão de texto com ícone desenhado à esquerda e, opcionalmente, uma setinha de menu
    à direita. kind: "pill" (cinza), "accent" (verde) ou "icon" (só o ícone, sem fundo).
    Sem texto, vira um botão só de ícone com a mesma altura dos outros."""
    GAP = 6  # espaço entre o ícone e o texto

    def __init__(self, parent, app, text, command, kind="pill", icon=None, caret=False,
                 font=None, padx=14, pady=7):
        super().__init__(parent, bd=0, highlightthickness=0, cursor="hand2")
        self.app, self.kind, self.icon, self.caret = app, kind, icon, caret
        self.command = command
        self.active = False
        self.hover = False
        self.padx = padx
        self.tooltip = None  # dica mostrada ao passar o mouse quando o botão está sem texto
        self._tip_win = self._tip_job = None
        self.ic = tk.Label(self, bd=0, padx=0, pady=0, cursor="hand2")
        self.tx = tk.Label(self, bd=0, padx=0, pady=0, cursor="hand2", font=font or app.bold(10))
        self.cr = tk.Label(self, bd=0, padx=0, pady=0, cursor="hand2")
        self.tx.pack(side="left", pady=pady)  # o texto (mesmo vazio) dá a altura do botão
        self.set(text, icon)
        for w in (self, self.ic, self.tx, self.cr):
            w.bind("<Button-1>", lambda e: (self._hide_tip(), self.command()))
            w.bind("<Enter>", lambda e: self._hov(True))
            w.bind("<Leave>", self._leave)
        self.bind("<Destroy>", lambda e: self._hide_tip(), add="+")

    def set(self, text=None, icon=None):
        """Troca o texto e/ou o ícone."""
        if icon is not None:
            self.icon = icon
        if text is not None:
            self.tx.config(text=text)
        has_text = bool(self.tx.cget("text"))
        for w in (self.ic, self.cr):
            w.pack_forget()
        p = self.padx
        if self.icon:
            self.ic.pack(side="left", before=self.tx,
                         padx=(p, self.GAP if has_text else (0 if self.caret else p)))
        self.tx.pack_configure(padx=(0 if self.icon else p,
                                     0 if (self.caret or not has_text) else p))
        if self.caret:
            self.cr.pack(side="left", padx=(5 if has_text or self.icon else p, p - 4))
        self.draw()

    def _hov(self, v):
        if v == self.hover:
            return
        self.hover = v
        self.draw()
        if v and self.tooltip and not self.tx.cget("text"):
            self._tip_job = self.after(450, self._show_tip)
        elif not v:
            self._hide_tip()

    def _show_tip(self):
        self._tip_job = None
        if self._tip_win or not self.winfo_viewable():
            return
        c = self.app.c
        tw = self._tip_win = tk.Toplevel(self)
        tw.wm_overrideredirect(True)
        tw.attributes("-topmost", True)
        tk.Label(tw, text=self.tooltip, bg=c["pill_h"], fg=c["fg"], padx=8, pady=4,
                 font=(self.app.ff, 9)).pack()
        tw.update_idletasks()
        x = self.winfo_rootx() + (self.winfo_width() - tw.winfo_reqwidth()) // 2
        tw.geometry(f"+{max(0, x)}+{self.winfo_rooty() + self.winfo_height() + 6}")

    def _hide_tip(self):
        if self._tip_job:
            self.after_cancel(self._tip_job)
            self._tip_job = None
        if self._tip_win:
            try:
                self._tip_win.destroy()
            except tk.TclError:
                pass
            self._tip_win = None

    def _leave(self, e):
        # sair do rótulo para dentro do próprio botão não conta como sair
        w = self.winfo_containing(e.x_root, e.y_root)
        while w is not None and w is not self:
            w = w.master
        if w is None:
            self._hov(False)

    def draw(self):
        c = self.app.c
        if self.kind == "accent":
            bg = c["accent_h"] if self.hover else c["accent"]
            fg = "#000000"
        elif self.kind == "pill":
            bg = c["pill_h"] if self.hover else c["pill"]
            fg = c["fg"]
        else:  # só ícone, sobre o fundo de quem o contém
            bg = self.master.cget("bg")
            fg = c["accent_text"] if self.active else (c["fg"] if self.hover else c["sub"])
        self.config(bg=bg)
        self.tx.config(bg=bg, fg=fg)
        self.ic.config(bg=bg, image=ui_icon(self.icon, fg) if self.icon else "")
        self.cr.config(bg=bg, image=ui_icon("caret", fg, 14) if self.caret else "")
