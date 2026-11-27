"""Busca por músicas repetidas (pelo nome ou pela duração)."""
import unicodedata
from tkinter import messagebox

from ..constants import DUPLICATES
from ..utils import norm

try:
    from mutagen import File as MutagenFile
except ImportError:  # comparação pela duração fica indisponível sem o mutagen
    MutagenFile = None


class DuplicatesMixin:
    """Detecção de duplicadas na biblioteca."""

    def popup_dup_menu(self):
        menu = self.themed_menu(self)
        menu.add_command(label="Pelo nome", command=lambda: self.find_duplicates("name"))
        menu.add_command(label="Pela duração (mesmo tempo, ±1 s)",
                         command=lambda: self.find_duplicates("dur"))
        menu.tk_popup(self.dup_btn.winfo_rootx(),
                      self.dup_btn.winfo_rooty() + self.dup_btn.winfo_height())

    def dup_key(self, t):
        txt = unicodedata.normalize("NFKD", t.title.lower())
        return "".join(ch for ch in txt if ch.isalnum())

    def find_duplicates(self, mode):
        """Procura repetidas em toda a biblioteca e mostra na lista 'Duplicadas'."""
        tracks = list(self.library)
        if not tracks:
            messagebox.showinfo("Duplicadas", "Escolha uma pasta com músicas primeiro.")
            return
        groups = []
        if mode == "name":
            buckets = {}
            for t in tracks:
                buckets.setdefault(self.dup_key(t), []).append(t)
            groups = [g for g in buckets.values() if len(g) > 1]
        else:
            if not MutagenFile:
                messagebox.showinfo("Duplicadas", "Para comparar pela duração é preciso instalar "
                                                  "o mutagen (pip install mutagen).")
                return
            self.config(cursor="watch")
            self.update_idletasks()
            timed = []
            try:
                for t in tracks:
                    length = self.quick_length(t.path)
                    if length > 0:
                        timed.append((length, t))
            except Exception as e:
                messagebox.showerror("Duplicadas", f"Não foi possível ler a duração das músicas:\n{e}")
                return
            finally:  # antes, um erro no meio deixava o cursor preso em "carregando"
                self.config(cursor="")
            timed.sort(key=lambda x: x[0])
            cur = []
            for length, t in timed + [(None, None)]:
                if cur and (length is None or length - cur[-1][0] > 1.0):
                    if len(cur) > 1:
                        groups.append([x[1] for x in cur])
                    cur = []
                if length is not None:
                    cur.append((length, t))
        if not groups:
            messagebox.showinfo("Duplicadas", "Nenhuma música repetida encontrada.")
            return
        self.dup_paths, self.dup_map = [], {}
        for n, g in enumerate(groups, 1):
            for t in g:
                self.dup_paths.append(t.path)
                self.dup_map[norm(t.path)] = n
        self.show_view(DUPLICATES)
