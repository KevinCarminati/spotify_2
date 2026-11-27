"""Reordenar músicas: arrastar e soltar, mover (atalhos e menu), ordenar pelo cabeçalho e desfazer."""
import tkinter as tk
from tkinter import messagebox, simpledialog

from ..constants import DUPLICATES, LIBRARY
from ..icons import ui_icon
from ..utils import mix


class ReorderMixin:
    """Mudança da ordem das músicas na lista aberta."""

    def selected_indices(self):
        try:
            return sorted(int(i) for i in self.tree.selection())
        except Exception:
            return []

    def after_edit(self, select=None):
        if self.current_view != LIBRARY:
            self.save_playlist()
        self.refresh_tree(select)

    def move_block(self, delta):
        idx = self.selected_indices()
        if not idx or self.reorder_blocked():
            return "break"
        items = self.items
        snap = list(items)
        if delta < 0:
            if idx[0] == 0:
                return "break"
            for i in idx:
                items[i - 1], items[i] = items[i], items[i - 1]
            new = [i - 1 for i in idx]
        else:
            if idx[-1] == len(items) - 1:
                return "break"
            for i in reversed(idx):
                items[i + 1], items[i] = items[i], items[i + 1]
            new = [i + 1 for i in idx]
        self.push_undo(snap)
        self.clear_sort()
        self.after_edit(new)
        return "break"

    def move_selected_to(self, target):
        idx = self.selected_indices()
        if not idx or self.reorder_blocked():
            return
        chosen = set(idx)
        sel = [self.items[i] for i in idx]
        rest = [t for i, t in enumerate(self.items) if i not in chosen]
        target = max(0, min(target, len(rest)))
        self.push_undo()
        self.items[:] = rest[:target] + sel + rest[target:]
        self.clear_sort()
        self.after_edit(list(range(target, target + len(sel))))

    def ask_move_to(self):
        if self.reorder_blocked():
            return
        idx = self.selected_indices()
        if not idx:
            messagebox.showinfo("Mover", "Selecione uma ou mais músicas primeiro.")
            return
        n = len(self.items)
        pos = simpledialog.askinteger(
            "Mover para posição",
            f"Nova posição (1 a {n}) — as demais músicas se ajustam automaticamente:",
            parent=self, minvalue=1, maxvalue=n, initialvalue=idx[0] + 1)
        if pos:
            self.move_selected_to(pos - 1)

    def sort_by(self, col):
        """Clique no cabeçalho: ordena (clicar de novo inverte). Reordena de verdade,
        então os números novos acompanham; o botão ↶ desfaz."""
        if not self.items:
            return
        if self.sort_col == col:
            self.sort_asc = not self.sort_asc
        else:
            self.sort_col, self.sort_asc = col, True
        keys = {
            "song": lambda t: (t.song.lower(), t.artist.lower()),
            "artist": lambda t: (t.artist.lower(), t.song.lower()),
            "old": lambda t: (int(t.old_num) if t.old_num else 10 ** 12, t.title.lower()),
            "dur": lambda t: self.quick_length(t.path),
        }
        self.push_undo()
        self.items.sort(key=keys[col], reverse=not self.sort_asc)
        self.update_headings()
        self.after_edit([])

    def clear_sort(self):
        if self.sort_col:
            self.sort_col = None
            self.update_headings()

    def update_headings(self):
        lib = self.current_view == LIBRARY
        names = {"new": "NOVO Nº" if lib else ("GRUPO" if self.current_view == DUPLICATES else "#"),
                 "song": "TÍTULO", "artist": "ARTISTA",
                 "dur": "TEMPO", "old": "Nº ATUAL" if lib else "Nº ARQUIVO"}
        for col, text in names.items():
            if self.sort_col == col:
                text += " ▲" if self.sort_asc else " ▼"
            self.tree.heading(col, text=text,
                              anchor="w" if col in ("song", "artist") else "center",
                              command="" if col == "new" else (lambda c=col: self.sort_by(c)))

    def push_undo(self, snap=None):
        self.order_undo.append(list(snap if snap is not None else self.items))
        del self.order_undo[:-50]

    def undo_order(self):
        if not self.order_undo:
            self.set_info("Nada para desfazer.")
            return
        self.items[:] = self.order_undo.pop()
        self.clear_sort()
        self.after_edit([])

    # arrastar e soltar: as linhas trocam de lugar enquanto o mouse se move, uma etiqueta
    # segue o cursor, a lista rola sozinha perto das bordas e a música solta pisca em verde
    DRAG_START_PX = 5    # quanto o mouse precisa andar para virar arrasto (e não clique)
    SCROLL_EDGE = 36     # faixa perto da borda de cima/baixo que rola a lista
    FLASH_MS = 450       # duração do destaque verde ao soltar

    def on_press(self, e):
        self.drag_end(cancel=True)
        row = self.tree.identify_row(e.y)
        self.drag_row = row
        self.press_col = self.tree.identify_column(e.x)
        self.press_y = e.y
        self.drag_moved = False
        self.drag_ok = bool(row) and not (e.state & 0x0005)  # sem Shift/Ctrl
        sel = self.tree.selection()
        # clicar numa música de uma seleção múltipla não pode desfazer a seleção antes de
        # saber se é um arrasto (de todas elas) ou só um clique (aí vira seleção única ao soltar)
        self.press_keep_sel = self.drag_ok and len(sel) > 1 and row in sel
        if self.press_keep_sel:
            self.tree.focus_set()
            self.tree.focus(row)
            return "break"

    def on_motion(self, e):
        if not (self.drag_row and self.drag_ok):
            return
        self.drag_y = e.y
        if not self.drag_moved:
            if abs(e.y - self.press_y) < self.DRAG_START_PX or not self.drag_begin():
                return
        self.drag_update_target()
        self.drag_move_ghost(e.x_root, e.y_root)
        self.drag_autoscroll()
        return "break"

    def drag_begin(self):
        if self.reorder_blocked():
            self.drag_ok = False
            return False
        if self.drag_row not in self.tree.selection():
            self.tree.selection_set(self.drag_row)
        kids = self.tree.get_children()
        pos = {iid: k for k, iid in enumerate(kids)}
        self.drag_items = sorted(self.tree.selection(), key=pos.get)
        self.drag_orig = list(kids)
        self.drag_moved = True
        self.set_hover(None)
        self.tree.configure(cursor="fleur")
        self.drag_make_ghost()
        return True

    def drag_make_ghost(self):
        c, n = self.c, len(self.drag_items)
        if n == 1:
            t = self.items[int(self.drag_items[0])]
            text = f"{t.song}  —  {t.artist}" if t.artist else t.song
        else:
            text = f"{n} músicas"
        if len(text) > 60:
            text = text[:59] + "…"
        g = tk.Toplevel(self)
        g.withdraw()
        g.overrideredirect(True)
        try:
            g.attributes("-alpha", 0.92)
            g.attributes("-topmost", True)
        except tk.TclError:
            pass
        tk.Label(g, text=text, font=self.bold(10), bg=c["pill_h"], fg=c["fg"], padx=12, pady=6,
                 image=ui_icon("note", c["accent_text"], gap=8), compound="left").pack()
        self.drag_ghost = g

    def drag_move_ghost(self, x, y):
        g = self.drag_ghost
        if g:
            g.geometry(f"+{x + 16}+{y + 12}")
            if g.state() == "withdrawn":
                g.deiconify()

    def drag_list_top(self):
        """Altura do cabeçalho das colunas (onde começam as linhas)."""
        top, h = 0, self.tree.winfo_height()
        while top < h and self.tree.identify_region(5, top) == "heading":
            top += 4
        return top

    def drag_update_target(self):
        """Põe as músicas arrastadas na posição que está debaixo do mouse."""
        h = self.tree.winfo_height()
        y = max(self.drag_list_top() + 1, min(self.drag_y, h - 2))
        row = self.tree.identify_row(y)
        if row in self.drag_items:
            return
        dragged = set(self.drag_items)
        rest = [iid for iid in self.tree.get_children() if iid not in dragged]
        if not row:
            target = len(rest)  # abaixo da última música
        else:
            box = self.tree.bbox(row)
            target = rest.index(row)
            if box and y >= box[1] + box[3] / 2:
                target += 1
        new = rest[:target] + self.drag_items + rest[target:]
        if new == list(self.tree.get_children()):
            return
        for iid in self.drag_items:
            self.tree.detach(iid)
        for k, iid in enumerate(self.drag_items):
            self.tree.move(iid, "", target + k)
        self.tree.selection_set(self.drag_items)

    def drag_autoscroll(self):
        if self.drag_scroll_job is None:
            self.drag_scroll_tick()

    def drag_scroll_tick(self):
        self.drag_scroll_job = None
        if not self.drag_moved:
            return
        y, h, edge = self.drag_y, self.tree.winfo_height(), self.SCROLL_EDGE
        top = self.drag_list_top()
        if y < top + edge:
            over, step = top + edge - y, -1
        elif y > h - edge:
            over, step = y - (h - edge), 1
        else:
            return
        # mais fundo na borda (ou fora da lista) = mais rápido
        step *= 1 if over < edge else (2 if over < edge + 60 else 4)
        before = self.tree.yview()
        self.tree.yview_scroll(step, "units")
        if self.tree.yview() != before:
            self.drag_update_target()
        self.drag_scroll_job = self.after(55, self.drag_scroll_tick)

    def on_release(self, e):
        row = self.tree.identify_row(e.y)
        if self.drag_moved:
            self.drag_end(cancel=False)
        elif self.drag_row and self.drag_ok and row == self.drag_row:
            if self.press_keep_sel:
                self.tree.selection_set(row)
            if self.press_col == "#1" and self.tree.identify_column(e.x) == "#1":
                self.row_play_clicked(int(row))
        self.drag_row = None
        self.press_keep_sel = False

    def on_drag_escape(self, _e):
        if self.drag_moved:
            self.drag_end(cancel=True)
            return "break"

    def drag_end(self, cancel):
        """Termina o arrasto: grava a nova ordem ou, com cancel, devolve tudo ao lugar."""
        if not self.drag_moved:
            return
        self.drag_moved = False
        self.drag_row = None
        if self.drag_scroll_job is not None:
            self.after_cancel(self.drag_scroll_job)
            self.drag_scroll_job = None
        if self.drag_ghost:
            self.drag_ghost.destroy()
            self.drag_ghost = None
        self.tree.configure(cursor="")
        order = list(self.tree.get_children())
        yview = self.tree.yview()[0]
        if order == self.drag_orig:
            return
        if cancel:
            self.refresh_tree([int(i) for i in self.drag_items])
        else:
            self.push_undo()
            self.items[:] = [self.items[int(iid)] for iid in order]
            self.clear_sort()
            moved = set(self.drag_items)
            self.after_edit([k for k, iid in enumerate(order) if iid in moved])
            self.flash_selection()
        self.tree.yview_moveto(yview)

    def flash_selection(self, step=0):
        """A seleção (as músicas recém-soltas) acende em verde e volta ao normal."""
        if step == 0 and self.flash_job is not None:
            self.after_cancel(self.flash_job)
        frames = max(1, self.FLASH_MS // 16)
        t = step / frames
        ease = 1 - (1 - t) ** 3  # ease-out: apaga rápido no começo e desacelera
        c = self.c
        color = mix(mix(c["accent"], c["sel"], 0.45), c["sel"], ease)
        self.style.map("Spot.Treeview", background=[("selected", color)], foreground=[])
        self.flash_job = self.after(16, self.flash_selection, step + 1) if step < frames else None

    def reorder_blocked(self):
        if self.filter_text:
            self.set_info("Limpe a busca para reordenar as músicas.")
            return True
        return False
