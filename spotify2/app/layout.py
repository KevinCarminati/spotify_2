"""Montagem da interface: barra lateral, área principal, player e cabeçalho."""
import base64
import tkinter as tk
from tkinter import ttk

from ..constants import APP_NAME
from ..icons import make_icon_png, ui_icon
from ..utils import fmt_time, mix
from ..widgets import IconBtn, RoundBtn, Slider


class LayoutMixin:
    """Criação dos widgets da janela."""

    def build_ui(self):
        self.style = ttk.Style(self)
        try:
            self.style.theme_use("clam")
        except tk.TclError:
            pass
        self.config_styles()
        self.configure(bg=self.c["side"])
        self.grid_rowconfigure(0, weight=1)
        self.grid_columnconfigure(0, weight=1)

        body = self.reg(tk.Frame(self), bg="side")
        body.grid(row=0, column=0, sticky="nsew", padx=8, pady=(8, 0))
        body.grid_rowconfigure(0, weight=1)
        body.grid_columnconfigure(1, weight=1)

        self.build_sidebar(body)
        self.build_main(body)
        self.build_lyrics(body)
        self.build_settings(body)
        self.build_player()
        self.config_tags()
        self.update_theme_btn()

        # atalhos (não atrapalham quando você digita em uma caixa de texto)
        self.bind_all("<space>", self.guarded(self.toggle_pause))
        self.bind_all("<Control-Right>", self.guarded(lambda: self.next_track(auto=False)))
        self.bind_all("<Control-Left>", self.guarded(self.prev_track))
        self.bind_all("<Control-l>", self.guarded(self.toggle_lyrics))
        self.bind_all("<Control-f>", lambda e: (self.search_entry.focus_set(),
                                                self.search_entry.select_range(0, "end"), "break")[2])

    def build_sidebar(self, body):
        side = self.reg(tk.Frame(body, width=270), bg="panel")
        side.grid(row=0, column=0, sticky="ns", padx=(0, 8))
        side.pack_propagate(False)
        # logo: o próprio ícone do app (disco verde com equalizador) ao lado do nome
        self.logo_img = tk.PhotoImage(data=base64.b64encode(make_icon_png(26)).decode("ascii"))
        self.reg(tk.Label(side, text=APP_NAME, image=self.logo_img, compound="left",
                          anchor="w", padx=18, pady=16, font=(self.ff, 15, "bold")),
                 bg="panel", fg="accent_text").pack(fill="x")
        self.reg(tk.Label(side, text="SUA BIBLIOTECA", anchor="w", padx=18, pady=4,
                          font=self.bold(8)), bg="panel", fg="sub").pack(fill="x")
        self.side_list = self.reg(tk.Frame(side), bg="panel")
        self.side_list.pack(fill="both", expand=True, pady=4)
        self.make_btn(side, "Nova playlist", lambda: self.new_playlist(open_it=True),
                      icon="plus").pack(fill="x", padx=12, pady=(12, 6))
        # "Configurações" fica sempre embaixo (redesenhada junto com a lista, em refresh_side)
        self.side_bottom = self.reg(tk.Frame(side), bg="panel")
        self.side_bottom.pack(fill="x", pady=(0, 8))

    def build_main(self, body):
        main = self.reg(tk.Frame(body), bg="bg")
        main.grid(row=0, column=1, sticky="nsew")
        self.main_area = main  # o painel de letras ocupa este lugar quando aberto

        # cabeçalho com degradê
        self.hdr = tk.Canvas(main, height=150, highlightthickness=0, bd=0)
        self.hdr.pack(fill="x")
        self.hdr.bind("<Configure>", lambda e: self.draw_header())
        self.theme_btn = self.make_btn(main, "", self.toggle_theme, kind="pill")
        self.theme_btn.place(relx=1.0, x=-16, y=14, anchor="ne")

        # barra de ações
        actions = self.reg(tk.Frame(main), bg="bg")
        actions.pack(fill="x", padx=20, pady=(10, 4))
        self.play_all_btn = RoundBtn(actions, self, 52, "accent", "▶", self.play_all)
        self.reg(self.play_all_btn, fn=lambda w, c: w.draw())
        self.play_all_btn.pack(side="left", padx=(0, 14))
        # botões com texto que viram só ícone quando falta largura (ver fit_actions)
        self.actions = actions
        self.shrinkable = {}
        # a ordem muda arrastando as músicas (ver reorder.py); mover para o topo/fim/posição
        # fica no menu do botão direito, e subir/descer em Alt+↑/↓
        b = self.make_btn(actions, "", self.undo_order, icon="undo", padx=8)
        b.tooltip = "Desfazer ordem (Ctrl+Z)"
        b.pack(side="left", padx=3)
        self.add_btn = self.make_btn(actions, "Playlist", self.popup_add_menu,
                                     icon="playlist_add", caret=True, padx=11)
        self.add_btn.tooltip = "Adicionar à playlist"
        self.add_btn.pack(side="left", padx=(12, 3))
        self.dup_btn = self.make_btn(actions, "Duplicadas", self.popup_dup_menu,
                                     icon="duplicate", caret=True, padx=11)
        self.dup_btn.tooltip = "Duplicadas"
        self.dup_btn.pack(side="left", padx=3)
        self.shrinkable.update({"Playlist": self.add_btn, "Duplicadas": self.dup_btn})

        self.pl_tools = self.reg(tk.Frame(actions), bg="bg")
        for icon, text, tip, cmd in (
                ("minus", "Remover", "Remover da playlist (Delete)", self.remove_from_playlist),
                ("plus", "Arquivos", "Adicionar arquivos", self.add_files_to_playlist),
                ("edit", "Renomear", "Renomear playlist", lambda: self.rename_playlist()),
                ("trash", "Excluir", "Excluir playlist", lambda: self.delete_playlist())):
            b = self.make_btn(self.pl_tools, text, cmd, icon=icon, padx=11)
            b.tooltip = tip
            b.pack(side="left", padx=3)
            self.shrinkable[text] = b
        self.fit_job = None
        actions.bind("<Configure>", lambda e: self.schedule_fit_actions())

        # barra da biblioteca (numeração)
        self.lib_holder = self.reg(tk.Frame(main), bg="bg")
        self.lib_holder.pack(fill="x", padx=20)
        self.lib_bar = self.reg(tk.Frame(self.lib_holder), bg="bg")
        self.lib_bar.pack(fill="x", pady=(6, 2))
        self.make_btn(self.lib_bar, "Pasta", self.choose_folder, icon="folder").pack(side="left")
        self.reg(tk.Label(self.lib_bar, text="  Começar em", font=(self.ff, 9)),
                 bg="bg", fg="sub").pack(side="left")
        ttk.Spinbox(self.lib_bar, from_=0, to=99999, width=6, style="Spot.TSpinbox",
                    textvariable=self.start_var).pack(side="left", padx=(4, 0))
        self.reg(tk.Label(self.lib_bar, text="  Dígitos", font=(self.ff, 9)),
                 bg="bg", fg="sub").pack(side="left")
        ttk.Spinbox(self.lib_bar, from_=1, to=8, width=3, style="Spot.TSpinbox",
                    textvariable=self.pad_var).pack(side="left", padx=(4, 12))
        self.make_btn(self.lib_bar, "Aplicar numeração", self.apply_numbering,
                      kind="accent", icon="check").pack(side="left", padx=3)
        self.make_btn(self.lib_bar, "Desfazer", self.undo_rename, icon="undo").pack(side="left", padx=3)
        self.make_btn(self.lib_bar, "Recarregar", self.load_folder, icon="refresh").pack(side="left", padx=3)

        # busca
        sbar = self.reg(tk.Frame(main), bg="bg")
        sbar.pack(fill="x", padx=20, pady=(6, 0))
        self.sbar = sbar
        self.reg(tk.Label(sbar, text="Buscar", font=(self.ff, 10), compound="left"),
                 fn=lambda w, c: w.config(bg=c["bg"], fg=c["sub"],
                                          image=ui_icon("search", c["sub"], gap=7))).pack(side="left")
        self.search_var = tk.StringVar()
        self.search_entry = tk.Entry(sbar, textvariable=self.search_var, relief="flat", bd=0,
                                     font=(self.ff, 10), highlightthickness=1)
        self.reg(self.search_entry, fn=lambda w, c: w.config(
            bg=c["pill"], fg=c["fg"], insertbackground=c["fg"],
            highlightbackground=c["pill"], highlightcolor=c["accent"],
            selectbackground=c["accent"], selectforeground="#000000"))
        self.search_entry.pack(side="left", fill="x", expand=True, ipady=6, padx=(8, 6))
        self.make_btn(sbar, "", self.clear_search, kind="icon", icon="close",
                      padx=8, pady=4).pack(side="left")
        self.search_entry.bind("<Escape>", lambda e: (self.clear_search(), "break")[1])
        self.search_entry.bind("<Return>", lambda e: self.tree.focus_set())

        # lista de músicas
        tf = self.reg(tk.Frame(main), bg="bg")
        tf.pack(fill="both", expand=True, padx=(12, 8), pady=(6, 8))
        cols = ("new", "song", "artist", "dur", "old")
        self.tree = ttk.Treeview(tf, columns=cols, show="headings", selectmode="extended",
                                 style="Spot.Treeview")
        self.tree.column("new", width=90, anchor="center", stretch=False)
        # Título e Artista começam estreitas e se esticam para ocupar o espaço livre: com
        # 360/260, a soma passava da largura da lista e "Nº ATUAL" ficava cortado
        self.tree.column("song", width=220, minwidth=120, anchor="w")
        self.tree.column("artist", width=150, minwidth=100, anchor="w")
        self.tree.column("dur", width=80, anchor="center", stretch=False)
        self.tree.column("old", width=115, anchor="center", stretch=False)
        vs = ttk.Scrollbar(tf, orient="vertical", style="Spot.Vertical.TScrollbar",
                           command=self.tree.yview)
        self.tree.configure(yscrollcommand=vs.set)
        self.tree.pack(side="left", fill="both", expand=True)
        vs.pack(side="right", fill="y")

        self.tree.bind("<ButtonPress-1>", self.on_press, add="+")
        self.tree.bind("<B1-Motion>", self.on_motion, add="+")
        self.tree.bind("<ButtonRelease-1>", self.on_release, add="+")
        self.tree.bind("<Motion>", self.on_hover_motion)
        self.tree.bind("<Leave>", lambda e: (self.set_hover(None), self.tree.configure(cursor="")))
        self.tree.bind("<<TreeviewSelect>>", self.on_tree_select)
        self.tree.bind("<Double-1>", self.on_double_click)
        self.tree.bind("<Return>", lambda e: self.play_selected())
        self.tree.bind("<space>", lambda e: (self.toggle_pause(), "break")[1])
        self.tree.bind("<Delete>", lambda e: self.remove_from_playlist())
        self.tree.bind("<Control-z>", lambda e: self.undo_order())
        self.tree.bind("<F2>", lambda e: self.edit_name())
        self.tree.bind("<Alt-Up>", lambda e: self.move_block(-1))
        self.tree.bind("<Alt-Down>", lambda e: self.move_block(1))
        self.tree.bind("<Escape>", self.on_drag_escape)
        self.tree.bind("<Button-3>", self.on_right_click)
        self.tree.bind("<Button-2>", self.on_right_click)

    def build_player(self):
        bar = self.reg(tk.Frame(self, height=92), bg="side")
        bar.grid(row=1, column=0, sticky="ew", padx=12, pady=(6, 8))
        bar.grid_propagate(False)
        bar.grid_rowconfigure(0, weight=1)
        bar.grid_columnconfigure(0, weight=1, uniform="p")
        bar.grid_columnconfigure(1, weight=2, uniform="p")
        bar.grid_columnconfigure(2, weight=1, uniform="p")

        # esquerda: tocando agora
        left = self.reg(tk.Frame(bar), bg="side")
        left.grid(row=0, column=0, sticky="w")
        self.np_title = self.reg(tk.Label(left, text="Nada tocando", anchor="w", width=30,
                                          font=self.bold(11)), bg="side", fg="fg")
        self.np_title.pack(anchor="w")
        self.np_artist = self.reg(tk.Label(left, text="", anchor="w", width=34,
                                           font=(self.ff, 9)), bg="side", fg="sub")
        self.np_artist.pack(anchor="w")

        # centro: controles + progresso
        center = self.reg(tk.Frame(bar), bg="side")
        center.grid(row=0, column=1, sticky="ew")
        ctl = self.reg(tk.Frame(center), bg="side")
        ctl.pack(pady=(6, 0))
        self.shuffle_btn = IconBtn(ctl, self, "shuffle", self.toggle_shuffle)
        self.reg(self.shuffle_btn, fn=lambda w, c: w.draw())
        self.shuffle_btn.pack(side="left", padx=8)
        prev_btn = IconBtn(ctl, self, "prev", self.prev_track)
        self.reg(prev_btn, fn=lambda w, c: w.draw())
        prev_btn.pack(side="left", padx=8)
        self.play_round = RoundBtn(ctl, self, 44, "white", "▶", self.toggle_pause)
        self.reg(self.play_round, fn=lambda w, c: w.draw())
        self.play_round.pack(side="left", padx=8)
        next_btn = IconBtn(ctl, self, "next", lambda: self.next_track(auto=False))
        self.reg(next_btn, fn=lambda w, c: w.draw())
        next_btn.pack(side="left", padx=8)
        self.repeat_btn = IconBtn(ctl, self, "repeat", self.cycle_repeat)
        self.reg(self.repeat_btn, fn=lambda w, c: w.draw())
        self.repeat_btn.pack(side="left", padx=8)

        prog = self.reg(tk.Frame(center), bg="side")
        prog.pack(fill="x", pady=(2, 0))
        self.cur_lbl = self.reg(tk.Label(prog, text="0:00", width=6, font=(self.ff, 9)),
                                bg="side", fg="sub")
        self.cur_lbl.pack(side="left")
        self.prog = Slider(prog, self,
                           on_change=lambda f: self.cur_lbl.config(text=fmt_time(f * self.length)),
                           on_release=self.on_seek_release)
        self.reg(self.prog, fn=lambda w, c: w.draw())
        self.prog.pack(side="left", fill="x", expand=True)
        self.tot_lbl = self.reg(tk.Label(prog, text="0:00", width=6, font=(self.ff, 9)),
                                bg="side", fg="sub")
        self.tot_lbl.pack(side="left")

        # direita: volume
        right = self.reg(tk.Frame(bar), bg="side")
        right.grid(row=0, column=2, sticky="e")
        # ícones desenhados (letras e volume), no mesmo estilo de aleatório/repetir
        self.lyr_btn = IconBtn(right, self, "lyrics", self.toggle_lyrics)
        self.reg(self.lyr_btn, fn=lambda w, c: w.draw())
        self.lyr_btn.pack(side="left", padx=(0, 4))
        self.vol_btn = IconBtn(right, self, "vol2", self.toggle_mute)
        self.reg(self.vol_btn, fn=lambda w, c: w.draw())
        self.vol_btn.pack(side="left")
        self.vol_slider = Slider(right, self, width=110,
                                 on_change=lambda f: self.set_volume(f * 100))
        self.reg(self.vol_slider, fn=lambda w, c: w.draw())
        self.vol_slider.pack(side="left", padx=(2, 0))
        self.vol_lbl = self.reg(tk.Label(right, text="", width=5, anchor="w", font=(self.ff, 9)),
                                bg="side", fg="sub")
        self.vol_lbl.pack(side="left", padx=(4, 0))
        self.update_volume_ui()

    # ordem em que os botões perdem o texto quando a barra não cabe na largura
    # (em pares, para vizinhos parecidos ficarem iguais)
    SHRINK_ORDER = (("Duplicadas", "Playlist"), ("Renomear", "Excluir"), ("Arquivos", "Remover"))

    def schedule_fit_actions(self):
        if self.fit_job is None:
            self.fit_job = self.after_idle(self.fit_actions)

    def fit_actions(self):
        """Mostra o texto de todos os botões da barra de ações se couberem; se não, tira o
        texto (fica só o ícone, com dica ao passar o mouse) um por um, até caber."""
        bar = self.actions
        avail = bar.winfo_width()
        if avail >= 50:
            for text, b in self.shrinkable.items():
                if b.tx.cget("text") != text:
                    b.set(text)
            for group in self.SHRINK_ORDER:
                bar.update_idletasks()
                if bar.winfo_reqwidth() <= avail:
                    break
                for text in group:
                    self.shrinkable[text].set("")
            bar.update_idletasks()
        self.fit_job = None  # depois do update: ignora o <Configure> das próprias mudanças

    def draw_header(self):
        cv, c = self.hdr, self.c
        cv.delete("all")
        w, h = cv.winfo_width(), cv.winfo_height()
        if w < 20:
            return
        cv.configure(bg=c["bg"])
        for i in range(0, h, 2):
            cv.create_rectangle(0, i, w, i + 2, fill=mix(c["hdr"], c["bg"], i / h), outline="")
        cv.create_text(24, 36, anchor="w", text=self.hdr_kind, fill=c["fg"], font=self.bold(9))
        cv.create_text(24, 80, anchor="w", text=self.hdr_title, fill=c["fg"], font=(self.ff, 32, "bold"))
        cv.create_text(24, 124, anchor="w", text=self.hdr_sub, fill=c["sub"], font=(self.ff, 10),
                       width=max(100, w - 48))

    def set_info(self, text):
        self.hdr_sub = text
        self.draw_header()
