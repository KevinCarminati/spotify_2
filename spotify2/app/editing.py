"""Editar o nome (artista/título) de uma música e renomear o arquivo no disco."""
import os
import tkinter as tk
from tkinter import messagebox

import pygame

from .. import lrc
from ..track import Track
from ..utils import norm


class EditingMixin:
    """Janela de edição do nome e renomeação de um arquivo."""

    def build_filename(self, t, artist, song):
        """Nome do arquivo: mantém o número do início e troca artista/título."""
        bad = set('<>:"/|?*') | {chr(92)}
        clean = lambda x: "".join(ch for ch in x if ch not in bad).strip()
        artist, song = clean(artist), clean(song)
        if not song:
            return ""
        title = f"{artist} - {song}" if artist else song
        prefix = f"{t.old_num} - " if t.old_num else ""
        return f"{prefix}{title}{t.ext}"

    def edit_name(self):
        idx = self.selected_indices()
        if len(idx) != 1:
            messagebox.showinfo("Editar nome", "Selecione uma única música para editar.")
            return
        t = self.items[idx[0]]
        c = self.c
        win = tk.Toplevel(self)
        win.title("Editar nome")
        win.configure(bg=c["panel"])
        win.transient(self)
        win.resizable(False, False)

        def label(text, fg=None, size=9, bold=False, **kw):
            return tk.Label(win, text=text, bg=c["panel"], fg=fg or c["sub"], anchor="w",
                            font=self.bold(size) if bold else (self.ff, size), **kw)

        def entry(var):
            return tk.Entry(win, textvariable=var, width=52, relief="flat", bd=0,
                            font=(self.ff, 11), bg=c["pill"], fg=c["fg"], insertbackground=c["fg"],
                            highlightthickness=1, highlightbackground=c["pill"],
                            highlightcolor=c["accent"])

        artist_var, song_var = tk.StringVar(value=t.artist), tk.StringVar(value=t.song)
        label("ARTISTA", bold=True).pack(fill="x", padx=18, pady=(16, 2))
        entry(artist_var).pack(padx=18, ipady=6)
        label("TÍTULO", bold=True).pack(fill="x", padx=18, pady=(12, 2))
        e2 = entry(song_var)
        e2.pack(padx=18, ipady=6)
        label("NOVO NOME DO ARQUIVO", bold=True).pack(fill="x", padx=18, pady=(14, 2))
        preview = label("", fg=c["accent_text"], size=10, wraplength=430, justify="left")
        preview.pack(fill="x", padx=18)
        label("Antes: " + os.path.basename(t.path), wraplength=430,
              justify="left").pack(fill="x", padx=18, pady=(4, 0))
        n_tr = len(lrc.translations_available(t.path))
        if os.path.isfile(lrc.lyrics_path(t.path)) or n_tr:
            what = "A letra (.lrc)" + (" e as traduções serão renomeadas" if n_tr > 1 else
                                       " e a tradução serão renomeadas" if n_tr else " será renomeada")
            label(what + " junto.").pack(fill="x", padx=18, pady=(4, 0))

        def save():
            name = self.build_filename(t, artist_var.get(), song_var.get())
            if name and self.rename_track(t, name):
                win.destroy()

        btns = tk.Frame(win, bg=c["panel"])
        btns.pack(fill="x", padx=18, pady=16)
        save_btn = tk.Button(btns, text="Salvar", command=save, bg=c["accent"], fg="#000000",
                             activebackground=c["accent_h"], relief="flat", bd=0, padx=18, pady=6,
                             cursor="hand2", font=self.bold(10))
        save_btn.pack(side="right")
        tk.Button(btns, text="Cancelar", command=win.destroy, bg=c["pill"], fg=c["fg"],
                  activebackground=c["pill_h"], activeforeground=c["fg"], relief="flat", bd=0,
                  padx=14, pady=6, cursor="hand2", font=(self.ff, 10)).pack(side="right", padx=8)

        def update_preview(*_):
            name = self.build_filename(t, artist_var.get(), song_var.get())
            preview.config(text=name or "Digite o título da música")
            save_btn.config(state="normal" if name else "disabled")

        artist_var.trace_add("write", update_preview)
        song_var.trace_add("write", update_preview)
        update_preview()
        win.bind("<Return>", lambda e: save())
        win.bind("<Escape>", lambda e: win.destroy())
        win.update_idletasks()
        x = self.winfo_rootx() + (self.winfo_width() - win.winfo_width()) // 2
        y = self.winfo_rooty() + (self.winfo_height() - win.winfo_height()) // 3
        win.geometry(f"+{max(0, x)}+{max(0, y)}")
        e2.focus_set()
        e2.select_range(0, "end")
        try:
            win.grab_set()
        except tk.TclError:
            pass

    def rename_track(self, t, new_name):
        """Renomeia o arquivo no disco e atualiza playlists, favoritas, fila e listas."""
        old = t.path
        new = os.path.join(os.path.dirname(old), new_name)
        if norm(new) == norm(old):
            return True
        if os.path.exists(new):
            messagebox.showerror("Editar nome", "Já existe um arquivo com esse nome na pasta.")
            return False
        was_current = self.playing_path == norm(old)
        st, pos = self.state, self.current_pos()

        def reload_current(path):
            try:
                self.load_paused(path, pos)
                if st == "playing":
                    self.toggle_pause()
            except Exception as e:
                print("Não foi possível retomar a música:", e)

        if was_current:  # no Windows, arquivo em uso não pode ser renomeado
            self.stop()
            try:
                pygame.mixer.music.unload()
            except Exception:
                pass
        try:
            os.rename(old, new)
        except Exception as e:
            messagebox.showerror("Erro ao renomear", str(e))
            if was_current:
                reload_current(old)
            return False
        self.move_lyrics(old, new)
        self.update_playlist_paths({norm(old): new})
        for lst in (self.library, self.items):
            for i, it in enumerate(lst):
                if norm(it.path) == norm(old):
                    lst[i] = Track(new)
        if old in self.len_cache:
            self.len_cache[new] = self.len_cache.pop(old)
        if norm(old) in self.dup_map:
            self.dup_map[norm(new)] = self.dup_map.pop(norm(old))
        if self.dup_paths:
            self.dup_paths = [new if norm(p) == norm(old) else p for p in self.dup_paths]
        self.queue = [new if norm(p) == norm(old) else p for p in self.queue]
        log = self.cfg.get("last_rename") or []
        if any(norm(cur) == norm(old) for cur, _ in log):
            self.cfg["last_rename"] = None  # o "Desfazer numeração" não vale mais
        self.save_config()
        if was_current:
            reload_current(new)
        self.refresh_tree()
        return True
