"""Classe principal da janela: junta todos os mixins."""
import base64
import os
import queue
import sys
import threading
import tkinter as tk
import tkinter.font as tkfont

import pygame

from ..constants import APP_NAME, LIBRARY, PALETTES, ROOT_DIR
from ..icons import make_icon_png
from ..utils import norm
from .duplicates import DuplicatesMixin
from .editing import EditingMixin
from .layout import LayoutMixin
from .library import LibraryMixin
from .lyrics import LyricsMixin
from .lyrics_editor import LyricsEditorMixin
from .lyrics_search import LyricsSearchMixin
from .lyrics_translation import TranslationMixin
from .player import PlayerMixin
from .playlists import PlaylistsMixin
from .reorder import ReorderMixin
from .session import SessionMixin
from .settings import SettingsMixin
from .system import SystemMixin
from .theme import ThemeMixin
from .views import ViewsMixin


class App(SessionMixin, ThemeMixin, LayoutMixin, LibraryMixin, ViewsMixin, ReorderMixin,
          PlaylistsMixin, EditingMixin, DuplicatesMixin, PlayerMixin, LyricsMixin, LyricsSearchMixin,
          LyricsEditorMixin, TranslationMixin, SettingsMixin, SystemMixin, tk.Tk):
    def __init__(self):
        super().__init__()
        self.title(APP_NAME)
        self.set_app_icon()
        # abre centralizado, com o último tamanho usado (sem passar do tamanho do monitor)
        sw, sh = self.winfo_screenwidth(), self.winfo_screenheight()
        saved = self.load_config().get("win_size") or [1180, 740]
        try:
            w, h = max(980, int(saved[0])), max(600, int(saved[1]))
        except Exception:
            w, h = 1180, 740
        w, h = min(w, sw - 40), min(h, sh - 80)
        self.geometry(f"{w}x{h}+{(sw - w) // 2}+{max(0, (sh - h) // 2 - 20)}")
        self.minsize(980, 600)
        pygame.mixer.init()

        self.ff = tkfont.nametofont("TkDefaultFont").actual("family")
        # negrito pequeno fica "serrilhado"; o semibold da Segoe UI é bem mais limpo
        self.ffb = "Segoe UI Semibold" if (self.ff == "Segoe UI" and "Segoe UI Semibold"
                                           in tkfont.families(self)) else None
        self.cfg = self.load_config()
        self.db = None
        self.mode = self.cfg.get("theme", "dark")
        if self.mode not in PALETTES:
            self.mode = "dark"
        self.c = PALETTES[self.mode]
        self.reg_list = []

        self.folder = self.cfg.get("folder", "")
        # playlists, favoritas e sessão ficam no banco (biblioteca.db), com ID fixo por música
        self.playlists, self.favorites = self.open_database()
        self.library = []
        self.items = self.library
        self.current_view = LIBRARY
        self.side_names = [LIBRARY]
        self.len_cache = {}
        self.hover_row = None
        self.order_undo = []  # histórico de ordens (para desfazer)
        self.tick_n = 0
        self.filter_text = ""
        self.sort_col = None
        self.sort_asc = True
        self.dur_token = 0
        self.bad_len = set()
        self.muted = False
        self.media_q = queue.Queue()
        self.press_col = ""
        self.last_play_click = 0.0
        self.fav_set = {norm(p) for p in self.favorites}
        self.dup_paths = None  # resultado da busca por duplicadas (None = ainda não buscou)
        self.dup_map = {}      # caminho -> número do grupo
        self.queue_view = LIBRARY  # de qual lista veio a fila que está tocando
        self.taskbar = None        # botões da miniatura na barra de tarefas (Windows)
        self.next_pending = 0      # músicas de "tocar a seguir" ainda na frente da fila

        # cabeçalho
        self.hdr_kind = "PASTA"
        self.hdr_title = "Biblioteca"
        self.hdr_sub = ""

        # player
        self.queue = []
        self.qi = -1
        self.state = "stopped"  # stopped | playing | paused
        self.t0 = 0.0          # instante (monotonic) em que a posição 0 "começou"
        self.pause_pos = 0.0   # posição guardada enquanto pausado
        self.length = 0.0
        self.err_count = 0
        self.playing_path = None
        self.repeat_mode = 0
        self.shuffle_on = False
        self.vol = float(self.cfg.get("volume", 70))

        # numeração
        self.start_var = tk.IntVar(value=1)
        self.pad_var = tk.IntVar(value=4)

        self.drag_row = None
        self.drag_moved = False
        self.drag_ok = True
        self.drag_items = []
        self.drag_orig = []
        self.drag_ghost = None
        self.drag_scroll_job = None
        self.drag_y = 0
        self.press_y = 0
        self.press_keep_sel = False
        self.flash_job = None

        self.build_ui()
        pygame.mixer.music.set_volume(self.vol / 100)
        self.start_var.trace_add("write", self.on_numbering_change)
        self.pad_var.trace_add("write", self.on_numbering_change)
        self.search_var.trace_add("write", self.apply_filter)
        self.set_titlebar()
        # toda janela avulsa (busca, editor, "Editar nome"...) recebe a barra de título do
        # tema quando aparece na tela
        self.bind_class("Toplevel", "<Map>",
                        lambda e: self.set_titlebar(e.widget) if isinstance(e.widget, tk.Toplevel) else None,
                        add="+")

        if self.folder and os.path.isdir(self.folder):
            self.load_folder()
        else:
            self.find_moved_files()
            self.show_view(LIBRARY)
            self.after(300, self.choose_folder)

        self.restore_session()
        threading.Thread(target=self.autostart_server, daemon=True).start()
        self.start_media_keys()
        self.start_taskbar_buttons()
        self.after(100, self.poll_media)
        self.after(250, self.tick)
        self.after(self.WATCH_MS, self.watch_db)  # mudanças feitas pelo celular
        self.after(200, self.grab_focus)
        self.protocol("WM_DELETE_WINDOW", self.on_close)

    def set_app_icon(self):
        """Ícone da janela e da barra de tarefas. Se existir um 'icone.ico' ao lado do
        programa (coloque ali a logo que quiser), ele é usado; senão, usa o ícone próprio."""
        for folder in (ROOT_DIR, os.path.dirname(sys.executable)):
            path = os.path.join(folder, "icone.ico")
            if os.path.exists(path):
                try:
                    self.iconbitmap(default=path)
                    return
                except tk.TclError:
                    pass
        try:
            self.app_icons = [tk.PhotoImage(data=base64.b64encode(make_icon_png(n)).decode("ascii"))
                              for n in (16, 32, 48, 64)]
            self.iconphoto(True, *self.app_icons)
        except Exception as e:
            print("Não foi possível definir o ícone:", e)

    def on_close(self):
        self.save_config()  # antes de parar, para guardar música e tempo
        if self.taskbar:
            self.taskbar.release()
        try:
            self.stop()
            pygame.mixer.quit()
        except Exception:
            pass
        try:
            self.stop_server_on_close()
        except Exception as e:
            print("Não foi possível desligar o servidor do celular:", e)
        if self.db:
            self.db.close()
        self.destroy()
