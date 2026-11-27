"""Tema claro/escuro, estilos ttk e botões que se repintam ao trocar o tema."""
import os
import tkinter as tk
from tkinter import ttk

from ..constants import PALETTES
from ..widgets import IconBtn, PillBtn, Slider

# opções de cor repintadas nas janelas avulsas ao trocar o tema
COLOR_OPTS = ("bg", "fg", "activebackground", "activeforeground", "highlightbackground",
              "highlightcolor", "insertbackground", "selectbackground", "selectforeground",
              "inactiveselectbackground")
FG_OPTS = {"fg", "activeforeground", "insertbackground", "selectforeground", "foreground"}
# cores da paleta que essas janelas não usam: ficam de fora para não confundir, por exemplo,
# o preto fixo do texto dos botões verdes com o "side" do tema escuro (também preto)
THEME_SKIP = {"side", "hdr", "changed", "track"}


class ThemeMixin:
    """Registro de widgets temáveis e troca de tema."""

    def reg(self, w, fn=None, **keys):
        """Registra um widget para ser repintado quando o tema muda."""
        self.reg_list.append((w, keys, fn))
        self.paint(w, keys, fn)
        return w

    def paint(self, w, keys, fn):
        if keys:
            w.configure(**{k: self.c[v] for k, v in keys.items()})
        if fn:
            fn(w, self.c)

    def bold(self, size):
        """Fonte em destaque: semibold até o tamanho 12 (mais nítido), negrito acima disso."""
        if self.ffb and size <= 12:
            return (self.ffb, size)
        return (self.ff, size, "bold")

    def make_btn(self, parent, text, cmd, kind="pill", font=None, padx=14, pady=7,
                 icon=None, caret=False):
        """Botão com ícone desenhado (ver icons.ui_icon) e setinha de menu opcional."""
        b = PillBtn(parent, self, text, cmd, kind=kind, icon=icon, caret=caret,
                    font=font, padx=padx, pady=pady)
        self.reg(b, fn=lambda w, c: w.draw())
        return b

    def config_styles(self):
        c, st, ff = self.c, self.style, self.ff
        st.configure("Spot.Treeview", background=c["bg"], fieldbackground=c["bg"],
                     foreground=c["fg"], borderwidth=0, relief="flat", rowheight=40, font=self.bold(10))
        st.layout("Spot.Treeview", [("Treeview.treearea", {"sticky": "nswe"})])
        # sem cor de texto fixa para "selected": assim as tags (verde = tocando,
        # amarelo = vai mudar) continuam valendo mesmo com a linha selecionada
        st.map("Spot.Treeview", background=[("selected", c["sel"])], foreground=[])
        st.configure("Spot.Treeview.Heading", background=c["bg"], foreground=c["sub"],
                     relief="flat", borderwidth=0, bordercolor=c["bg"], lightcolor=c["bg"],
                     darkcolor=c["bg"], font=self.bold(9), padding=(8, 10))
        st.map("Spot.Treeview.Heading", background=[("active", c["bg"])],
               foreground=[("active", c["fg"])])
        st.layout("Spot.Vertical.TScrollbar", [
            ("Vertical.Scrollbar.trough", {"sticky": "ns", "children": [
                ("Vertical.Scrollbar.thumb", {"expand": "1", "sticky": "nswe"})]})])
        st.configure("Spot.Vertical.TScrollbar", background=c["track"], troughcolor=c["bg"],
                     bordercolor=c["bg"], lightcolor=c["track"], darkcolor=c["track"],
                     gripcount=0, width=10)
        st.map("Spot.Vertical.TScrollbar", background=[("active", c["sub"])])
        st.configure("Spot.TSpinbox", fieldbackground=c["pill"], background=c["pill"],
                     foreground=c["fg"], arrowcolor=c["fg"], bordercolor=c["pill"],
                     lightcolor=c["pill"], darkcolor=c["pill"], insertcolor=c["fg"],
                     selectbackground=c["accent"], selectforeground="#000000")

    def config_tags(self):
        c = self.c
        self.tree.tag_configure("changed", foreground=c["changed"])
        self.tree.tag_configure("playing", foreground=c["accent_text"])
        self.tree.tag_configure("hover", background=c["hover"])

    def apply_theme(self):
        old, self.c = self.c, PALETTES[self.mode]
        for w in self.winfo_children():  # janelas avulsas abertas (busca, editor de letra...)
            if isinstance(w, tk.Toplevel):
                self.retheme_window(w, old, self.c)
                self.set_titlebar(w)
        self.configure(bg=self.c["side"])
        self.config_styles()
        for w, keys, fn in self.reg_list:
            self.paint(w, keys, fn)
        self.config_tags()
        self.update_theme_btn()
        self.update_player_icons()
        self.refresh_side()
        self.draw_header()
        self.set_titlebar()

    def retheme_window(self, root, old, new):
        """Repinta uma janela avulsa: cada cor que for da paleta antiga vira a cor
        equivalente da nova. Assim as janelas não precisam registrar cada widget."""
        # no tema escuro, "accent" e "accent_text" são a mesma cor: em opções de texto ela
        # vira "accent_text" da paleta nova; em fundos e bordas, "accent"
        swap_bg, swap_fg = {}, {}
        for k, v in old.items():
            if k in THEME_SKIP:
                continue
            if k != "accent_text":
                swap_bg[v.lower()] = new[k]
                swap_fg.setdefault(v.lower(), new[k])
        swap_fg[old["accent_text"].lower()] = new["accent_text"]

        def swap_for(opt):
            return swap_fg if opt in FG_OPTS else swap_bg
        stack, drawn = [root], []
        while stack:
            w = stack.pop()
            stack.extend(w.winfo_children())
            try:
                if isinstance(w, ttk.Treeview):  # cores das linhas (os estilos já são do tema)
                    for tag in w.tk.splitlist(w.tk.call(w, "tag", "names")):
                        self.retheme_opts(lambda o, t=tag: w.tag_configure(t, o),
                                          lambda **kw: w.tag_configure(tag, **kw),
                                          ("foreground", "background"), swap_for)
                elif not isinstance(w, ttk.Widget):
                    self.retheme_opts(w.cget, w.configure, COLOR_OPTS, swap_for)
                    if isinstance(w, tk.Text):
                        for tag in w.tag_names():
                            self.retheme_opts(lambda o, t=tag: w.tag_cget(t, o),
                                              lambda **kw: w.tag_configure(tag, **kw),
                                              ("foreground", "background"), swap_for)
                if isinstance(w, (PillBtn, Slider, IconBtn)):
                    drawn.append(w)
            except tk.TclError:
                pass
        # widgets desenhados com a paleta (os ícones são imagens): redesenhados no fim, depois
        # da troca de cores, para nenhuma cor nova ser trocada de novo (o texto claro de um
        # tema pode ser igual ao fundo do outro)
        for w in drawn:
            try:
                w.draw()
            except tk.TclError:
                pass

    @staticmethod
    def retheme_opts(get, put, opts, swap_for):
        for opt in opts:
            try:
                val = get(opt)
            except tk.TclError:
                continue
            new = swap_for(opt).get(str(val).lower()) if val else None
            if new:
                put(**{opt: new})

    def toggle_theme(self):
        self.mode = "light" if self.mode == "dark" else "dark"
        self.apply_theme()
        self.save_config()

    def update_theme_btn(self):
        if self.mode == "dark":
            self.theme_btn.set("Modo claro", "sun")
        else:
            self.theme_btn.set("Modo escuro", "moon")

    def set_titlebar(self, win=None):
        """Barra de título escura/clara no Windows 10/11 (ignorado em outros sistemas).
        Sem `win`, vale para a janela principal."""
        if os.name != "nt":
            return
        win = win or self
        try:
            import ctypes
            win.update_idletasks()
            hwnd = ctypes.windll.user32.GetParent(win.winfo_id())
            val = ctypes.c_int(1 if self.mode == "dark" else 0)
            for attr in (20, 19):
                ctypes.windll.dwmapi.DwmSetWindowAttribute(
                    hwnd, attr, ctypes.byref(val), ctypes.sizeof(val))
        except Exception:
            pass

    def themed_menu(self, parent):
        c = self.c
        return tk.Menu(parent, tearoff=0, bg=c["pill"], fg=c["fg"], activebackground=c["accent"],
                       activeforeground="#000000", bd=0, relief="flat", font=(self.ff, 10))
