"""Playlists e favoritas: criar, renomear, excluir, adicionar e remover músicas."""
import os
from tkinter import filedialog, messagebox, simpledialog

import pygame

from ..constants import DUPLICATES, FAVORITES, LIBRARY
from ..track import Track
from ..utils import norm


class PlaylistsMixin:
    """Gerenciamento de playlists e favoritas."""

    # ------------------------------------------- mudanças feitas pelo celular
    WATCH_MS = 2000

    def watch_db(self):
        """O servidor do celular grava no mesmo banco: a cada 2 s, confere se as playlists
        mudaram ou se chegaram músicas, e recarrega (senão a próxima gravação do app
        apagaria o que veio do celular)."""
        try:
            busy = self.drag_moved or self.drag_row is not None
            if not busy and self.db.lists_changed():
                self.reload_lists()
            if self.db.uploads_changed():
                self.reload_library()
        except Exception as e:
            print("Erro ao conferir o banco:", e)
        self.after(self.WATCH_MS, self.watch_db)

    def reload_lists(self, old_ids=None):
        if old_ids is None:
            old_ids = dict(self.db.list_ids)  # nome -> ID, antes de recarregar
        self.playlists, self.favorites = self.db.load_lists()
        self.fav_set = {norm(p) for p in self.favorites}
        names = {pid: n for n, pid in self.db.list_ids.items()}

        def follow(view):  # a playlist pode ter sido renomeada no celular
            if view in (LIBRARY, FAVORITES, DUPLICATES, None) or view in self.playlists:
                return view
            return names.get(old_ids.get(view))

        if self.queue_view not in (LIBRARY, FAVORITES, DUPLICATES, None):
            self.queue_view = follow(self.queue_view)
        cv = self.current_view
        if cv in (LIBRARY, DUPLICATES):
            self.refresh_side()
            return
        new = follow(cv)
        if new is None:  # a playlist aberta foi apagada no celular
            settings, lyrics = self.settings_open, self.lyr_open
            self.show_view(LIBRARY)  # fecha os painéis: reabre o que estava aberto
            if settings:
                self.show_settings()
            elif lyrics:
                self.show_lyrics()
            return
        paths = self.favorites if new == FAVORITES else self.playlists.get(new, [])
        if new == FAVORITES:
            paths = [p for p in paths if os.path.exists(p)]
        if new != cv:
            self.current_view = new
            self.hdr_title = new
            self.draw_header()
        if [norm(t.path) for t in self.items] != [norm(p) for p in paths]:
            self.items = [Track(p) for p in paths]
            self.order_undo.clear()
            self.refresh_tree()
        self.refresh_side()

    def save_playlist(self):
        if self.current_view == FAVORITES:
            self.favorites = [t.path for t in self.items]
            self.fav_set = {norm(p) for p in self.favorites}
            self.save_config()
        elif self.current_view != LIBRARY and self.current_view in self.playlists:
            self.playlists[self.current_view] = [t.path for t in self.items]
            self.save_config()

    def new_playlist(self, open_it=False):
        name = simpledialog.askstring("Nova playlist", "Nome da playlist:", parent=self)
        if not name or not name.strip():
            return None
        name = name.strip()
        if name in self.playlists:
            messagebox.showerror("Playlist", "Já existe uma playlist com esse nome.")
            return None
        self.playlists[name] = []
        self.save_config()
        if open_it:
            self.show_view(name)
        else:
            self.refresh_side()
        return name

    def rename_playlist(self, name=None):
        name = name or self.current_view
        if name == LIBRARY:
            messagebox.showinfo("Playlist", "Selecione uma playlist na barra lateral.")
            return
        new = simpledialog.askstring("Renomear", "Novo nome:", initialvalue=name, parent=self)
        if not new or not new.strip() or new.strip() == name:
            return
        new = new.strip()
        if new in self.playlists:
            messagebox.showerror("Playlist", "Já existe uma playlist com esse nome.")
            return
        self.playlists = {(new if k == name else k): v for k, v in self.playlists.items()}
        try:
            self.db.rename_playlist(name, new)  # mantém o ID da playlist
        except Exception as e:
            print("Erro ao renomear no banco:", e)
        if self.current_view == name:
            self.current_view = new
            self.hdr_title = new
            self.draw_header()
        if self.queue_view == name:  # a fila tocando vinha desta playlist
            self.queue_view = new
        self.save_config()
        self.refresh_side()

    def delete_playlist(self, name=None):
        name = name or self.current_view
        if name == LIBRARY:
            messagebox.showinfo("Playlist", "Selecione uma playlist na barra lateral.")
            return
        if messagebox.askyesno("Excluir", f"Excluir a playlist “{name}”? (os arquivos não são apagados)"):
            del self.playlists[name]
            self.save_config()
            if self.current_view == name:
                self.show_view(LIBRARY)
            else:
                self.refresh_side()

    def add_to_playlist(self, name):
        idx = self.selected_indices()
        if not idx:
            messagebox.showinfo("Playlist", "Selecione uma ou mais músicas primeiro.")
            return
        if name is None:
            name = self.new_playlist()
            if not name:
                return
        cur = self.playlists[name]
        have = {norm(p) for p in cur}
        added = 0
        for i in idx:
            p = self.items[i].path
            if norm(p) not in have:
                cur.append(p)
                have.add(norm(p))
                added += 1
        self.save_config()
        self.refresh_side()
        self.set_info(f"{added} música(s) adicionada(s) à playlist “{name}”.")

    def build_add_menu(self, parent):
        menu = self.themed_menu(parent)
        for n in self.playlists:
            menu.add_command(label=n, command=lambda n=n: self.add_to_playlist(n))
        if self.playlists:
            menu.add_separator()
        menu.add_command(label="＋ Nova playlist…", command=lambda: self.add_to_playlist(None))
        return menu

    def popup_add_menu(self):
        menu = self.build_add_menu(self)
        menu.tk_popup(self.add_btn.winfo_rootx(),
                      self.add_btn.winfo_rooty() + self.add_btn.winfo_height())

    def remove_from_playlist(self):
        if self.current_view in (LIBRARY, DUPLICATES):
            return
        idx = set(self.selected_indices())
        if not idx:
            return
        self.push_undo()
        self.items[:] = [t for i, t in enumerate(self.items) if i not in idx]
        self.after_edit([])

    def add_files_to_playlist(self):
        if self.current_view == LIBRARY:
            return
        files = filedialog.askopenfilenames(
            title="Adicionar arquivos à playlist",
            initialdir=self.folder or os.path.expanduser("~"),
            filetypes=[("Áudio", "*.mp3 *.wav *.ogg *.flac"), ("Todos", "*.*")])
        have = {norm(t.path) for t in self.items}
        for f in files:
            if norm(f) not in have:
                self.items.append(Track(f))
        if files:
            self.after_edit([])

    def on_right_click(self, e):
        row = self.tree.identify_row(e.y)
        if row and row not in self.tree.selection():
            self.tree.selection_set(row)
        menu = self.themed_menu(self)
        menu.add_command(label="▶ Tocar", command=self.play_selected)
        menu.add_command(label="⏭ Tocar a seguir", command=self.play_next)
        menu.add_command(label="♥ Favoritar / desfavoritar", command=self.toggle_favorite)
        menu.add_command(label="✎ Editar nome…", command=self.edit_name)
        menu.add_separator()
        menu.add_command(label="Mover para o topo", command=lambda: self.move_selected_to(0))
        menu.add_command(label="Mover para o fim", command=lambda: self.move_selected_to(10 ** 9))
        menu.add_command(label="Mover para posição…", command=self.ask_move_to)
        menu.add_separator()
        menu.add_cascade(label="Adicionar à playlist", menu=self.build_add_menu(menu))
        if self.current_view not in (LIBRARY, DUPLICATES):
            menu.add_command(label="Remover da playlist", command=self.remove_from_playlist)
        menu.add_separator()
        menu.add_command(label="Apagar dos dois lados (PC e celular)…", command=self.erase_selected)
        menu.tk_popup(e.x_root, e.y_root)

    def erase_selected(self):
        """Apaga as músicas selecionadas no PC e no celular: os arquivos (e as letras) vão
        para a Lixeira do Windows e elas saem de todas as playlists. Sem isso, a sincronização
        devolveria a música do celular para o PC."""
        tracks = [self.items[i] for i in self.selected_indices() if i < len(self.items)]
        if not tracks:
            messagebox.showinfo("Apagar", "Selecione uma ou mais músicas primeiro.")
            return
        what = f"“{tracks[0].song}”" if len(tracks) == 1 else f"{len(tracks)} músicas"
        if not messagebox.askyesno(
                "Apagar dos dois lados",
                f"Apagar {what} do PC e do celular?\n\n"
                "Os arquivos (e as letras) vão para a Lixeira do Windows e as músicas saem de "
                "todas as playlists e das favoritas. No celular, elas são apagadas na próxima "
                "sincronização.", icon="warning", default="no", parent=self):
            return
        keys = {norm(t.path) for t in tracks}
        if self.playing_path in keys:  # o Windows não deixa mover um arquivo aberto
            self.stop()
            try:
                pygame.mixer.music.unload()
            except Exception:
                pass
        self.save_config()  # o que estava pendente nas listas vai antes
        failed = []
        for t in tracks:
            try:
                tid = self.db.register([t.path])[norm(t.path)]
                self.db.erase_track(tid)
            except Exception as e:
                failed.append(f"{os.path.basename(t.path)}: {e}")
                keys.discard(norm(t.path))
        cur = self.queue[self.qi] if 0 <= self.qi < len(self.queue) else None
        self.queue = [p for p in self.queue if norm(p) not in keys]
        self.qi = next((i for i, p in enumerate(self.queue) if cur and norm(p) == norm(cur)), -1)
        if self.dup_paths is not None:
            self.dup_paths = [p for p in self.dup_paths if norm(p) not in keys]
        self.reload_lists()
        self.db.uploads_changed()  # já tratado aqui
        self.reload_library()
        if self.current_view == DUPLICATES:
            self.show_view(DUPLICATES)
        if failed:
            messagebox.showerror("Apagar", "Não foi possível apagar:\n" + "\n".join(failed[:10]), parent=self)

    def toggle_favorite(self):
        idx = self.selected_indices()
        if not idx:
            messagebox.showinfo("Favoritas", "Selecione uma ou mais músicas primeiro.")
            return
        paths = [self.items[i].path for i in idx]
        if all(norm(p) in self.fav_set for p in paths):
            gone = {norm(p) for p in paths}
            self.favorites = [p for p in self.favorites if norm(p) not in gone]
        else:
            for p in paths:
                if norm(p) not in self.fav_set:
                    self.favorites.append(p)
                    self.fav_set.add(norm(p))
        self.fav_set = {norm(p) for p in self.favorites}
        self.save_config()
        if self.current_view == FAVORITES:
            self.items[:] = [t for t in self.items if norm(t.path) in self.fav_set]
            self.refresh_tree([])
        else:
            self.mark_playing()
            self.refresh_side()
