"""Biblioteca: escolher a pasta, carregar as músicas e aplicar/desfazer a numeração."""
import os
from tkinter import filedialog, messagebox

import pygame

from .. import lrc
from ..constants import AUDIO_EXTS, LIBRARY
from ..track import Track, safe_rename
from ..utils import norm


class LibraryMixin:
    """Pasta de músicas e renumeração dos arquivos."""

    def choose_folder(self):
        path = filedialog.askdirectory(
            title="Escolha a pasta com as músicas",
            initialdir=self.folder or os.path.expanduser("~"))
        if path:
            self.folder = os.path.normpath(path)
            self.save_config()
            self.load_folder()

    def load_folder(self):
        self.find_moved_files()  # antes de registrar os nomes novos da pasta
        if not self.folder or not os.path.isdir(self.folder):
            return
        tracks = self.scan_folder()
        self.library[:] = tracks
        self.dup_paths, self.dup_map = None, {}
        widest = max([len(t.old_num) for t in tracks] + [4, len(str(len(tracks)))])
        self.pad_var.set(widest)
        self.show_view(LIBRARY)

    def scan_folder(self):
        """Músicas da pasta da biblioteca, na ordem (número, depois título)."""
        files = [os.path.join(self.folder, f) for f in os.listdir(self.folder)
                 if os.path.splitext(f)[1].lower() in AUDIO_EXTS and not f.startswith(".tmp_")]
        try:
            self.db.register(files)  # toda música da pasta ganha um ID (o celular usa)
        except Exception as e:
            print("Erro ao registrar as músicas no banco:", e)
        tracks = [Track(p) for p in files]
        tracks.sort(key=lambda t: (int(t.old_num) if t.old_num else 10 ** 12, t.title.lower()))
        return tracks

    def reload_library(self):
        """Chegaram músicas do celular: atualiza a Biblioteca sem trocar de lista."""
        if not self.folder or not os.path.isdir(self.folder):
            return
        tracks = self.scan_folder()
        if [t.path for t in tracks] == [t.path for t in self.library]:
            return
        self.library[:] = tracks
        if self.current_view == LIBRARY:
            self.refresh_tree()
        else:
            self.refresh_side()

    def numbering(self):
        try:
            start = max(0, int(self.start_var.get()))
        except Exception:
            start = 1
        try:
            pad = max(1, int(self.pad_var.get()))
        except Exception:
            pad = 4
        pad = max(pad, len(str(start + max(len(self.library), 1) - 1)))
        return start, pad

    def on_numbering_change(self, *_):
        if self.current_view == LIBRARY and hasattr(self, "tree"):
            self.refresh_tree()

    def apply_numbering(self):
        if self.current_view != LIBRARY or not self.library:
            messagebox.showinfo("Aplicar numeração", "Vá para a 'Biblioteca' para renumerar os arquivos.")
            return
        start, pad = self.numbering()
        pairs = [(t.path, os.path.join(self.folder, t.new_name(start + i, pad)))
                 for i, t in enumerate(self.library)]
        changes = [(s, d) for s, d in pairs if s != d]
        if not changes:
            messagebox.showinfo("Aplicar numeração", "Os arquivos já estão com a numeração correta.")
            return
        lyr_changes = lrc.companion_pairs(changes)  # letras e traduções acompanham as músicas
        sources = {norm(s) for s, _ in pairs} | {norm(s) for s, _ in lyr_changes}
        for _, d in changes + lyr_changes:
            if os.path.exists(d) and norm(d) not in sources:
                messagebox.showerror("Conflito", f"Já existe um arquivo com o nome:\n{os.path.basename(d)}")
                return
        extra = f" (e {len(lyr_changes)} arquivo(s) de letra/tradução)" if lyr_changes else ""
        if not messagebox.askyesno("Aplicar numeração",
                                   f"{len(changes)} arquivo(s){extra} serão renomeados. Continuar?"):
            return
        self.stop()
        try:
            pygame.mixer.music.unload()
        except Exception:
            pass
        try:
            safe_rename(changes + lyr_changes)
        except Exception as e:
            messagebox.showerror("Erro ao renomear", f"{e}\n\nNenhuma alteração foi mantida.")
            self.load_folder()
            return
        self.update_playlist_paths({norm(s): d for s, d in changes})
        self.cfg["last_rename"] = [[d, s] for s, d in changes]
        self.dup_paths, self.dup_map = None, {}
        self.library[:] = [Track(d) for _, d in pairs]
        self.order_undo.clear()
        self.save_config()
        self.refresh_tree()
        messagebox.showinfo("Pronto", f"{len(changes)} arquivo(s) renomeados.")

    def undo_rename(self):
        log = self.cfg.get("last_rename")
        if not log:
            messagebox.showinfo("Desfazer", "Não há renomeação para desfazer.")
            return
        pairs = [(cur, orig) for cur, orig in log]
        if not all(os.path.exists(c) for c, _ in pairs):
            messagebox.showerror("Desfazer", "Alguns arquivos mudaram desde a última renumeração; "
                                             "não é possível desfazer.")
            return
        if not messagebox.askyesno("Desfazer", f"Restaurar os nomes originais de {len(pairs)} arquivo(s)?"):
            return
        self.stop()
        try:
            pygame.mixer.music.unload()
        except Exception:
            pass
        try:
            safe_rename(pairs + lrc.companion_pairs(pairs))
        except Exception as e:
            messagebox.showerror("Erro", str(e))
            return
        self.update_playlist_paths({norm(c): o for c, o in pairs})
        self.cfg["last_rename"] = None
        self.save_config()
        self.load_folder()

    def find_moved_files(self):
        """Músicas das playlists renomeadas ou movidas pelo Explorer: o banco as reconhece
        pelo conteúdo e as listas passam a usar o caminho novo. Devolve (achadas, faltando)."""
        try:
            found, missing = self.db.relocate_missing([self.folder])
        except Exception as e:
            print("Erro ao procurar arquivos movidos:", e)
            return 0, 0
        if found:
            self.update_playlist_paths(found, in_db=False)
            self.save_config()
        return len(found), missing

    def update_playlist_paths(self, mapping, in_db=True):
        if in_db:  # o ID da música continua o mesmo; só o caminho guardado muda
            try:
                self.db.renamed(mapping)
            except Exception as e:
                print("Erro ao atualizar o banco:", e)
        for name, paths in self.playlists.items():
            self.playlists[name] = [mapping.get(norm(p), p) for p in paths]
        self.favorites = [mapping.get(norm(p), p) for p in self.favorites]
        self.fav_set = {norm(p) for p in self.favorites}
        # a fila também guarda caminhos: sem isso ela apontava para arquivos que não existem mais
        self.queue = [mapping.get(norm(p), p) for p in self.queue]
