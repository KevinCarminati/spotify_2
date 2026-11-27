"""Busca de letras online (LRCLIB): janela para escolher o resultado e modo automático."""
import os
import queue
import threading
import tkinter as tk
from tkinter import messagebox, ttk

from .. import lrc, lrclib
from ..icons import ui_icon
from ..widgets import PillBtn
from ..track import Track
from ..utils import fmt_time, norm
from .karaoke import Karaoke

LYRICS_MODES = (("off", "Desativada"), ("manual", "Só quando eu clicar"), ("auto", "Automática"))
MODE_SHORT = {"off": "Desativada", "manual": "Ao clicar", "auto": "Automática"}


class LyricsSearchMixin:
    """Modos: 'off' (nenhuma requisição), 'manual' (padrão) e 'auto'."""

    # ------------------------------------------------------------ modo
    def lyrics_mode(self):
        mode = self.cfg.get("lyrics_search", "manual")
        return mode if mode in MODE_SHORT else "manual"

    def popup_lyrics_mode(self):
        var = tk.StringVar(master=self, value=self.lyrics_mode())
        menu = self.themed_menu(self)
        menu.configure(selectcolor=self.c["accent"])
        for value, label in LYRICS_MODES:
            menu.add_radiobutton(label=label, value=value, variable=var,
                                 command=lambda v=value: self.set_lyrics_mode(v))
        b = self.lyr_mode_btn
        menu.tk_popup(b.winfo_rootx(), b.winfo_rooty() + b.winfo_height())

    def set_lyrics_mode(self, mode):
        self.cfg["lyrics_search"] = mode
        self.save_config()
        self.update_lyrics_buttons()
        self.lyr_key = None  # redesenha o painel (e, no modo automático, já busca)

    def update_lyrics_buttons(self):
        mode = self.lyrics_mode()
        if mode == "off":
            self.lyr_search_btn.pack_forget()
        elif not self.lyr_search_btn.winfo_manager():
            self.lyr_search_btn.pack(side="left", padx=(0, 6), before=self.lyr_edit_btn)
        self.set_lyr_btn(self.lyr_mode_btn, f"Busca online: {MODE_SHORT[mode]}")

    # ------------------------------------------------------------ segundo plano
    def run_bg(self, fn, done):
        """Roda fn() numa thread e chama done(ok, resultado_ou_erro) na thread da interface
        (o Tkinter não pode ser usado de outras threads)."""
        box = queue.Queue(maxsize=1)

        def work():
            try:
                box.put((True, fn()))
            except Exception as e:
                box.put((False, e))

        def check():
            try:
                ok, val = box.get_nowait()
            except queue.Empty:
                self.after(100, check)
                return
            try:
                done(ok, val)
            except Exception as e:
                print("Erro ao tratar o resultado da busca:", e)

        threading.Thread(target=work, daemon=True).start()
        self.after(100, check)

    # ------------------------------------------------------------ automático
    def auto_lyrics(self, path):
        """Modo automático: busca a letra de uma música que não tem .lrc e só salva se
        houver um resultado sem dúvida. Cada música é buscada no máximo uma vez por sessão."""
        if self.lyrics_mode() != "auto" or not path:
            return
        key = norm(path)
        if key in self.lyr_auto_state or os.path.isfile(lrc.lyrics_path(path)):
            return
        self.lyr_auto_state[key] = ("searching", "")
        t = Track(path)
        length = self.quick_length(path)

        def done(ok, val):
            if not ok:
                self.lyr_auto_state[key] = ("error", str(val))
            else:
                best = lrclib.confident_match(val, t.artist, t.song, length)
                if best is None:
                    self.lyr_auto_state[key] = ("multiple" if val else "none", "")
                elif os.path.isfile(path) and not os.path.isfile(lrc.lyrics_path(path)):
                    try:
                        lrc.save_text(path, lrclib.to_lrc(best))
                        self.lyr_auto_state.pop(key, None)
                    except OSError as e:
                        self.lyr_auto_state[key] = ("error", f"não foi possível salvar: {e}")
            if self.lyr_key == key:
                self.lyr_key = None  # o painel mostra o resultado

        self.run_bg(lambda: lrclib.search(track=t.song, artist=t.artist or None), done)

    def no_lyrics_message(self, target):
        kind, detail = self.lyr_auto_state.get(norm(target), ("", ""))
        if self.lyrics_mode() == "off":
            how = "Use “Importar…” para escolher um arquivo .lrc (com tempos) ou .txt (só o texto)."
        else:
            how = ("Use “Buscar letra” para procurar online, ou “Importar…” para "
                   "escolher um arquivo .lrc (com tempos) ou .txt (só o texto).")
        if kind == "searching":
            return "Buscando a letra online…"
        if kind == "multiple":
            return ("A busca automática encontrou opções, mas nenhuma com certeza suficiente, "
                    "então nada foi salvo.\n\nClique em “Buscar letra” para escolher.")
        if kind == "none":
            return "A busca automática não encontrou esta música.\n\n" + how
        if kind == "error":
            return f"A busca automática falhou: {detail}.\n\n" + how
        return ("Nenhuma letra para esta música.\n\n" + how + "\nA letra é salva ao lado da "
                f"música, com o mesmo nome:\n{os.path.basename(lrc.lyrics_path(target))}")

    # ------------------------------------------------------------ janela de busca
    def open_lyrics_search(self):
        if self.lyrics_mode() == "off":
            return
        target = self.lyr_target or self.lyrics_target()
        if not target:
            messagebox.showinfo("Buscar letra", "Toque ou selecione uma música primeiro.")
            return
        t = Track(target)
        length = self.quick_length(target)
        c, ff = self.c, self.ff
        win = tk.Toplevel(self)
        win.title("Buscar letra")
        win.configure(bg=c["panel"])
        win.transient(self)
        win.minsize(860, 480)

        def label(parent, text, fg=None, size=9, bold=False, **kw):
            return tk.Label(parent, text=text, bg=c["panel"], fg=fg or c["sub"], anchor="w",
                            font=self.bold(size) if bold else (ff, size), **kw)

        def button(parent, text, cmd, accent=False):
            return tk.Button(parent, text=text, command=cmd, relief="flat", bd=0, padx=16, pady=6,
                             cursor="hand2", font=self.bold(10) if accent else (ff, 10),
                             bg=c["accent"] if accent else c["pill"],
                             fg="#000000" if accent else c["fg"],
                             activebackground=c["accent_h"] if accent else c["pill_h"],
                             activeforeground="#000000" if accent else c["fg"])

        check = ui_icon("check", c["accent_text"], gap=6)
        clock = ui_icon("clock", c["sub"])
        label(win, "LETRA PARA", bold=True).pack(fill="x", padx=18, pady=(16, 0))
        label(win, os.path.basename(target), fg=c["fg"], size=10).pack(fill="x", padx=18)

        row = tk.Frame(win, bg=c["panel"])
        row.pack(fill="x", padx=18, pady=(10, 4))
        query = tk.StringVar(value=f"{t.artist} {t.song}".strip())
        entry = tk.Entry(row, textvariable=query, relief="flat", bd=0, font=(ff, 11),
                         bg=c["pill"], fg=c["fg"], insertbackground=c["fg"], highlightthickness=1,
                         highlightbackground=c["pill"], highlightcolor=c["accent"],
                         selectbackground=c["accent"], selectforeground="#000000")
        entry.pack(side="left", fill="x", expand=True, ipady=6)
        # mesmo botão com ícone desenhado do resto do app (o tk.Button do Windows afasta
        # o ícone do texto)
        search_btn = PillBtn(row, self, "Buscar", lambda: do_search(), kind="accent",
                             icon="search", padx=16)
        search_btn.pack(side="left", padx=(8, 0))
        status = label(win, "")
        status.pack(fill="x", padx=18, pady=(2, 6))

        bottom = tk.Frame(win, bg=c["panel"])
        bottom.pack(side="bottom", fill="x", padx=18, pady=14)  # antes do meio: nunca some
        use_btn = button(bottom, "Usar esta letra", lambda: use(), accent=True)
        use_btn.pack(side="right")
        use_btn.config(state="disabled")
        button(bottom, "Cancelar", win.destroy).pack(side="right", padx=8)
        if length > 0:
            label(bottom, f"= mesma duração do seu arquivo ({fmt_time(length)})",
                  image=check, compound="left").pack(side="left")

        mid = tk.Frame(win, bg=c["panel"])
        mid.pack(fill="both", expand=True, padx=18)
        # o ✓ fica na coluna #0, a única do Treeview que aceita imagem
        cols = ("track", "artist", "album", "dur", "kind")
        tree = ttk.Treeview(mid, columns=cols, show=("tree", "headings"), selectmode="browse",
                            style="Spot.Treeview")
        tree.column("#0", width=34, minwidth=34, stretch=False)
        for col, text, width, anchor, stretch in (
                ("track", "TÍTULO", 200, "w", True),
                ("artist", "ARTISTA", 150, "w", True), ("album", "ÁLBUM", 150, "w", True),
                ("dur", "TEMPO", 60, "center", False), ("kind", "LETRA", 120, "w", False)):
            tree.heading(col, text=text, anchor=anchor)
            tree.column(col, width=width, anchor=anchor, stretch=stretch)
        tree.tag_configure("match", foreground=c["accent_text"])
        vs = ttk.Scrollbar(mid, orient="vertical", style="Spot.Vertical.TScrollbar", command=tree.yview)
        tree.configure(yscrollcommand=vs.set)
        tree.pack(side="left", fill="both", expand=True)
        vs.pack(side="left", fill="y")
        # prévia no mesmo estilo do painel de letras (karaokê): se a música estiver tocando,
        # a letra acompanha; clicar numa frase toca a música a partir dela
        side = tk.Frame(mid, bg=c["bg"])
        # empacotada antes da lista: a lista é que encolhe quando falta largura
        side.pack(side="right", fill="both", padx=(10, 0), before=tree)
        head = tk.Label(side, text="", bg=c["bg"], fg=c["sub"], font=self.bold(10), anchor="w",
                        justify="left", compound="left", padx=14, pady=8)
        head.pack(fill="x")
        hint = tk.Label(side, text="", bg=c["bg"], fg=c["sub"], font=(ff, 9), anchor="w",
                        justify="left", padx=14, pady=6)
        hint.pack(side="bottom", fill="x")
        side.bind("<Configure>", lambda e: [w.config(wraplength=max(100, e.width - 30))
                                            for w in (head, hint)])
        preview = tk.Text(side, width=28, wrap="word", relief="flat", bd=0, highlightthickness=0,
                          padx=14, pady=6, cursor="arrow", takefocus=0,
                          font=(ff, 14, "bold"), spacing1=4, spacing3=4)
        preview.pack(fill="both", expand=True)
        view = Karaoke(self, preview)
        view.paint()
        preview.configure(state="disabled")

        results = []
        token = [0]

        def current():
            sel = tree.selection()
            return results[int(sel[0])] if sel else None

        def show_preview(_=None):
            r = current()
            parsed = lrc.parse(r.synced or r.plain or "") if r else None
            if r:
                text = r.kind.upper() + (f"  •  {r.album}" if r.album else "")
                head.config(text=("  " + text) if r.synced else text,
                            image=clock if r.synced else "")
            else:
                head.config(text="", image="")
            view.show(parsed, "(sem letra)" if r else "")
            follow()
            synced = bool(parsed and parsed.synced)
            hint.config(text="Clique numa frase para ouvir a partir dela." if synced else "")
            use_btn.config(state="normal" if r and r.has_lyrics else "disabled")

        def follow():
            """A prévia acompanha a música, se for ela que está tocando."""
            view.update(self.current_pos() if self.lyrics_playing(target) else None)

        def tick():
            if not win.winfo_exists():
                return
            try:
                follow()
            except Exception as e:
                print("Erro na prévia da letra:", e)
            win.after(100, tick)

        def on_preview_click(e):
            i = view.line_at(e)
            if i is not None:
                start = view.line_start(i)
                if self.lyrics_playing(target):
                    self.seek_seconds(start)
                else:
                    self.editor_play(target, start)
                view.redraw()
            return "break"  # não seleciona texto

        def do_search(*_):
            q = query.get().strip()
            if not q:
                status.config(text="Digite o nome da música (e, se quiser, o artista).")
                return
            token[0] += 1
            mine = token[0]
            status.config(text="Buscando…")

            def done(ok, val):
                if mine != token[0] or not win.winfo_exists():
                    return  # janela fechada ou já existe uma busca mais nova
                tree.delete(*tree.get_children())
                results[:] = []
                if not ok:
                    status.config(text=f"Não foi possível buscar: {val}.")
                    show_preview()
                    return
                results[:] = lrclib.rank(val, length)
                for i, r in enumerate(results):
                    match = lrclib.duration_match(r, length)
                    tree.insert("", "end", iid=str(i), tags=("match",) if match else (),
                                image=check if match else "",
                                values=(r.track, r.artist, r.album,
                                        fmt_time(r.duration) if r.duration else "", r.kind))
                status.config(text=f"{len(results)} resultado(s). Clique em um para ver a letra."
                              if results else "Nenhum resultado. Tente outro nome (ou só o título).")
                if results:
                    tree.selection_set("0")
                    tree.focus("0")
                show_preview()

            self.run_bg(lambda: lrclib.search(query=q), done)

        def use(*_):
            r = current()
            if not r or not r.has_lyrics:
                return
            if not self.confirm_replace_lyrics(target, "Buscar letra", "Substituir pela letra "
                                               "encontrada?", parent=win):
                return
            try:
                lrc.save_text(target, lrclib.to_lrc(r))
            except OSError as e:
                messagebox.showerror("Buscar letra", f"Não foi possível salvar a letra:\n{e}", parent=win)
                return
            self.lyr_auto_state.pop(norm(target), None)
            self.lyr_key = None  # o painel recarrega a letra
            win.destroy()

        tree.bind("<<TreeviewSelect>>", show_preview)
        preview.bind("<Button-1>", on_preview_click)
        tree.bind("<Double-1>", lambda e: use() if tree.identify_row(e.y) else None)
        entry.bind("<Return>", do_search)
        win.bind("<Escape>", lambda e: win.destroy())

        win.update_idletasks()
        w, h = 1100, 580
        x = self.winfo_rootx() + (self.winfo_width() - w) // 2
        y = self.winfo_rooty() + (self.winfo_height() - h) // 3
        win.geometry(f"{w}x{h}+{max(0, x)}+{max(0, y)}")
        entry.focus_set()
        entry.icursor("end")
        try:
            win.grab_set()
        except tk.TclError:
            pass
        do_search()  # você clicou em "Buscar letra": já busca com o nome da música
        tick()
