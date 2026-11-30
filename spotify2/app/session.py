"""Configuração (config.json) e sessão (lista, fila, música e tempo ao reabrir)."""
import json
import os
import shutil
from tkinter import messagebox

import pygame

from ..biblioteca import Biblioteca
from ..constants import CONFIG_DIR, CONFIG_FILE, DUPLICATES, FAVORITES, LIBRARY
from ..track import Track
from ..utils import atomic_write, fmt_time, norm


class SessionMixin:
    """Salvar/carregar configuração e restaurar a sessão."""

    def load_config(self):
        try:
            with open(CONFIG_FILE, encoding="utf-8") as f:
                return json.load(f)
        except Exception:
            return {}

    # chaves que saíram do config.json e foram para o banco (biblioteca.db)
    DB_KEYS = ("playlists", "favorites", "session")

    def open_database(self):
        """Abre o banco da biblioteca. Na primeira vez, traz playlists, favoritas e sessão
        do config.json (guardando uma cópia dele antes) e tira essas chaves de lá."""
        try:
            self.db = Biblioteca()
            if not self.db.migrated():
                if any(k in self.cfg for k in self.DB_KEYS) and os.path.exists(CONFIG_FILE):
                    backup = os.path.join(CONFIG_DIR, "config.antes-do-banco.json")
                    if not os.path.exists(backup):
                        shutil.copy2(CONFIG_FILE, backup)
                self.db.migrate_from_config(self.cfg)
                for k in self.DB_KEYS:
                    self.cfg.pop(k, None)
                self.write_config()
            return self.db.load_lists()
        except Exception as e:
            messagebox.showerror(
                "Banco de dados",
                f"Não foi possível abrir o banco da biblioteca:\n{e}\n\n"
                "O app vai fechar para não perder suas playlists. O arquivo fica em:\n"
                + os.path.join(CONFIG_DIR, "biblioteca.db"))
            raise SystemExit(1)

    def write_config(self):
        os.makedirs(CONFIG_DIR, exist_ok=True)
        atomic_write(CONFIG_FILE, json.dumps(self.cfg, ensure_ascii=False, indent=2))

    def current_size(self):
        """Tamanho atual da janela (None se maximizada ou ainda não exibida)."""
        try:
            if self.wm_state() == "zoomed":
                return None
            w, h = self.winfo_width(), self.winfo_height()
            return [w, h] if w > 300 and h > 300 else None
        except Exception:
            return None

    def save_config(self):
        """Preferências no config.json; playlists, favoritas e sessão no banco."""
        try:
            size = self.current_size()
            if size:
                self.cfg["win_size"] = size
            self.cfg.update(folder=self.folder, volume=int(self.vol), theme=self.mode)
            self.write_config()
        except Exception as e:
            print("Erro ao salvar config:", e)
        try:
            self.db.save_folder(self.folder)
            old_ids = dict(self.db.list_ids)
            if self.db.save_lists(self.playlists, self.favorites):
                # o celular tinha mudado as playlists: o banco juntou as duas versões, e a
                # memória do app passa a ser o resultado
                self.reload_lists(old_ids)
            self.db.save_session(self.session_data())
        except Exception as e:
            print("Erro ao salvar no banco:", e)

    # ----------------------------------------------------------- sessão
    def session_data(self):
        """O que é lembrado ao fechar: lista aberta, fila, música e tempo."""
        data = {"view": LIBRARY if self.current_view == DUPLICATES else self.current_view,
                "queue_view": self.queue_view, "shuffle": self.shuffle_on,
                "repeat": self.repeat_mode, "queue": [], "current": None, "pos": 0.0}
        if self.state != "stopped" and 0 <= self.qi < len(self.queue):
            data.update(queue=list(self.queue), current=self.queue[self.qi],
                        pos=round(self.current_pos(), 1))
        return data

    def restore_session(self):
        """Reabre a lista, a música e o tempo de onde parou (em pausa)."""
        s = self.db.load_session()
        try:
            self.shuffle_on = bool(s.get("shuffle", False))
            self.repeat_mode = int(s.get("repeat", 0)) % 3
            view = s.get("view")
            if view in self.playlists or view == FAVORITES:
                self.show_view(view)
            queue = [p for p in s.get("queue", []) if os.path.exists(p)]
            cur = s.get("current")
            if queue and cur and os.path.exists(cur):
                normed = [norm(p) for p in queue]
                if norm(cur) in normed:
                    self.queue = queue
                    self.qi = normed.index(norm(cur))
                    self.queue_view = s.get("queue_view", view or LIBRARY)
                    self.load_paused(cur, float(s.get("pos", 0.0)))
            self.update_player_icons()
        except Exception as e:
            print("Não foi possível restaurar a sessão:", e)

    def load_paused(self, path, pos):
        pygame.mixer.music.load(path)
        self.length = self.get_length(path)
        if self.length > 0:
            pos = max(0.0, min(pos, self.length - 1))
        try:
            pygame.mixer.music.set_volume(0)  # evita qualquer estalo ao posicionar
            try:
                pygame.mixer.music.play(start=pos)
            except pygame.error:
                pygame.mixer.music.play()
                pos = 0.0
            pygame.mixer.music.pause()
        finally:  # respeita o mudo (antes voltava o som mesmo com o mudo ligado)
            pygame.mixer.music.set_volume(0 if self.muted else self.vol / 100)
        self.pause_pos = pos
        self.state = "paused"
        self.playing_path = norm(path)
        t = Track(path)
        self.np_title.config(text=t.song)
        self.np_artist.config(text=t.artist)
        self.cur_lbl.config(text=fmt_time(pos))
        self.tot_lbl.config(text=fmt_time(self.length) if self.length else "--:--")
        if self.length > 0:
            self.prog.set(pos / self.length)
        self.mark_playing()
        for i, it in enumerate(self.items):
            if norm(it.path) == self.playing_path:
                self.tree.selection_set(str(i))
                self.tree.see(str(i))
                break
