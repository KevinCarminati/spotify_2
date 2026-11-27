"""Listas exibidas: troca de lista, barra lateral, linhas da tabela, busca e durações."""
import os
import tkinter as tk

from ..constants import DUPLICATES, FAVORITES, LIBRARY
from ..icons import ui_icon
from ..track import Track
from ..utils import fmt_time, norm
from .settings import SETTINGS

try:
    from mutagen import File as MutagenFile
except ImportError:  # duração fica limitada sem o mutagen
    MutagenFile = None


class ViewsMixin:
    """Exibição da lista aberta e da barra lateral."""

    def show_view(self, name):
        self.hide_lyrics()
        self.hide_settings()
        self.order_undo.clear()
        self.sort_col = None
        self.filter_text = ""
        if self.search_var.get():
            self.search_var.set("")
        self.current_view = name
        if name == LIBRARY:
            self.items = self.library
            self.hdr_kind, self.hdr_title = "PASTA", "Biblioteca"
            self.pl_tools.pack_forget()
            self.lib_holder.pack(fill="x", padx=20, before=self.sbar)
        else:
            if name == FAVORITES:
                self.items = [Track(p) for p in self.favorites if os.path.exists(p)]
                self.hdr_kind, self.hdr_title = "LISTA", "Favoritas"
            elif name == DUPLICATES:
                self.items = [Track(p) for p in (self.dup_paths or [])]
                self.hdr_kind, self.hdr_title = "DUPLICADAS", "Músicas repetidas"
            else:
                self.items = [Track(p) for p in self.playlists.get(name, [])]
                self.hdr_kind, self.hdr_title = "PLAYLIST", name
            self.lib_holder.pack_forget()
            self.pl_tools.pack_forget()
            if name not in (FAVORITES, DUPLICATES):
                self.pl_tools.pack(side="left", padx=(12, 0))
        self.schedule_fit_actions()
        self.update_headings()
        self.refresh_side()
        self.refresh_tree(select=[])
        self.update_player_icons()

    def refresh_side(self):
        for w in self.side_list.winfo_children():
            w.destroy()
        self.side_names = [LIBRARY] + list(self.playlists)
        self.side_row(LIBRARY, "Biblioteca", len(self.library), "library")
        self.side_row(FAVORITES, "Favoritas", len(self.favorites), "heart")
        if self.dup_paths is not None:
            self.side_row(DUPLICATES, "Duplicadas", len(self.dup_paths), "duplicate")
        for n in self.playlists:
            self.side_row(n, n, len(self.playlists[n]), "note")
        for w in self.side_bottom.winfo_children():
            w.destroy()
        self.side_row(SETTINGS, "Configurações", "", "gear", parent=self.side_bottom)

    def side_click(self, name):
        if name == SETTINGS:
            self.show_settings()
        elif name != self.current_view:
            self.show_view(name)
        else:  # a lista já é a aberta: só fecha o que estiver por cima dela
            self.hide_settings()
            self.hide_lyrics()

    def side_row(self, name, label, count, icon, parent=None):
        c = self.c
        if name == SETTINGS:
            selected = self.settings_open
        else:
            selected = name == self.current_view and not self.settings_open
        bg = c["pill"] if selected else c["panel"]
        row = tk.Frame(parent or self.side_list, bg=bg, cursor="hand2")
        row.pack(fill="x", padx=8, pady=1)
        fg = c["fg"] if selected else c["sub"]
        l1 = tk.Label(row, text=label, bg=bg, anchor="w", padx=10, pady=9, fg=fg,
                      image=ui_icon(icon, fg, gap=12), compound="left",
                      font=self.bold(10) if selected else (self.ff, 10))
        l1.pack(side="left", fill="x", expand=True)
        l2 = tk.Label(row, text=str(count), bg=bg, fg=c["sub"], font=(self.ff, 9), padx=10)
        l2.pack(side="right")

        def paint(bg_):
            for w in (row, l1, l2):
                w.config(bg=bg_)

        for w in (row, l1, l2):
            w.bind("<Button-1>", lambda e, n=name: self.side_click(n))
            if not selected:
                w.bind("<Enter>", lambda e: paint(c["hover"]))
                w.bind("<Leave>", lambda e: paint(c["panel"]))
            if name not in (LIBRARY, FAVORITES, DUPLICATES, SETTINGS):
                w.bind("<Button-3>", lambda e, n=name: self.playlist_menu(e, n))
                w.bind("<Button-2>", lambda e, n=name: self.playlist_menu(e, n))

    def playlist_menu(self, e, name):
        menu = self.themed_menu(self)
        menu.add_command(label="Abrir", command=lambda: self.show_view(name))
        menu.add_command(label="Renomear…", command=lambda: self.rename_playlist(name))
        menu.add_command(label="Excluir", command=lambda: self.delete_playlist(name))
        menu.tk_popup(e.x_root, e.y_root)

    def row_info(self, i, t, start, pad):
        lib = self.current_view == LIBRARY
        if lib:
            num = f"{start + i:0{pad}d}"
            changed = os.path.basename(t.path) != t.new_name(start + i, pad)
        elif self.current_view == DUPLICATES:
            num, changed = f"G{self.dup_map.get(norm(t.path), '?')}", False
        else:
            num, changed = str(i + 1), False
        playing = bool(self.playing_path) and norm(t.path) == self.playing_path
        if str(i) == self.hover_row:  # botão de play/pause ao passar o mouse
            glyph = "❚❚" if (playing and self.state == "playing") else "▶"
            shown = f"{glyph} {num}"
        else:
            shown = f"▶ {num}" if playing else num
        tags = ("playing",) if playing else (("changed",) if changed else ())
        song = ("♥ " if norm(t.path) in self.fav_set else "") + t.song
        return (shown, song, t.artist, self.dur_text(t.path), t.old_num or "—"), tags, changed

    def refresh_tree(self, select=None):
        if select is None:
            select = self.selected_indices()
        yview = self.tree.yview()[0]
        self.hover_row = None
        self.tree.delete(*self.tree.get_children())
        start, pad = self.numbering()
        changed_count = 0
        shown_ids = self.visible_indices()
        shown_set = set(shown_ids)
        for i, t in enumerate(self.items):
            vals, tags, changed = self.row_info(i, t, start, pad)
            changed_count += changed
            if i in shown_set:
                self.tree.insert("", "end", iid=str(i), values=vals, tags=tags)
        count_txt = (f"{len(shown_ids)} de {len(self.items)} músicas" if self.filter_text
                     else f"{len(self.items)} músicas")
        valid = [str(i) for i in select if i in shown_set]
        if valid:
            self.tree.selection_set(valid)
            self.tree.see(valid[0])
        else:
            self.tree.yview_moveto(yview)
        if self.current_view == LIBRARY:
            where = self.folder or "nenhuma pasta escolhida"
            self.set_info(f"{count_txt}  •  {changed_count} serão renomeadas ao aplicar "
                          f"(números em amarelo)\n{where}")
        elif self.current_view == DUPLICATES:
            self.set_info(f"{count_txt} em {len(set(self.dup_map.values()))} grupos  •  "
                          "a coluna GRUPO mostra quais se repetem")
        else:
            self.set_info(count_txt)
        self.schedule_durations(shown_ids)
        self.refresh_side()

    def mark_playing(self):
        for iid in self.tree.get_children():
            self.refresh_row(iid)

    def refresh_row(self, iid):
        try:
            i = int(iid)
            if i >= len(self.items) or not self.tree.exists(iid):
                return
        except (ValueError, tk.TclError):
            return
        start, pad = self.numbering()
        vals, tags, _ = self.row_info(i, self.items[i], start, pad)
        if iid == self.hover_row and iid not in self.tree.selection():
            tags = tags + ("hover",)
        self.tree.item(iid, values=vals, tags=tags)

    def set_hover(self, row):
        if row == self.hover_row:
            return
        old = self.hover_row
        self.hover_row = row
        if old:
            self.refresh_row(old)
        if row:
            self.refresh_row(row)

    def on_hover_motion(self, e):
        row = self.tree.identify_row(e.y)
        self.set_hover(row or None)
        col = self.tree.identify_column(e.x)
        self.tree.configure(cursor="hand2" if row and col == "#1" else "")

    def on_tree_select(self, _):
        if self.hover_row:
            self.refresh_row(self.hover_row)

    def visible_indices(self):
        q = self.filter_text
        if not q:
            return list(range(len(self.items)))
        words = q.split()
        out = []
        for i, t in enumerate(self.items):
            hay = f"{t.title} {t.old_num}".lower()
            if all(w in hay for w in words):
                out.append(i)
        return out

    def apply_filter(self, *_):
        q = self.search_var.get().strip().lower()
        if q == self.filter_text:
            return
        self.filter_text = q
        self.refresh_tree()

    def clear_search(self):
        self.search_var.set("")
        self.tree.focus_set()

    def quick_length(self, path):
        v = self.len_cache.get(path, 0)
        if v > 0 or not MutagenFile or path in self.bad_len:
            return v
        try:
            v = float(MutagenFile(path).info.length)
        except Exception:
            v = 0.0
        if v > 0:
            self.len_cache[path] = v
        else:
            self.bad_len.add(path)
        return v

    def dur_text(self, path):
        v = self.len_cache.get(path, 0)
        return fmt_time(v) if v > 0 else ""

    def schedule_durations(self, indices):
        """Preenche a coluna TEMPO aos poucos, sem travar a tela."""
        self.dur_token += 1
        self.after(20, self.fill_durations, self.dur_token, list(indices), 0)

    def fill_durations(self, token, indices, pos):
        if token != self.dur_token:
            return
        for i in indices[pos:pos + 25]:
            if i < len(self.items) and self.tree.exists(str(i)):
                v = self.quick_length(self.items[i].path)
                if v > 0:
                    self.tree.set(str(i), "dur", fmt_time(v))
        if pos + 25 < len(indices):
            self.after(5, self.fill_durations, token, indices, pos + 25)
