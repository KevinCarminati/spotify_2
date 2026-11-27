"""Tradução das letras: botão "Tradução" do painel e o passo "3. Tradução" do editor.

A tradução é colada pelo usuário (copiada de um site, como o Letras.mus.br); nada é
buscado na internet. Ela fica ao lado da música em "Música.pt.lrc" (ver lrc.py), com uma
linha por frase e os mesmos tempos da letra original.
"""
import copy
import os
import tkinter as tk
from tkinter import messagebox, ttk

from .. import lrc
from .. import translation as tl
from ..utils import atomic_write, mix


class TranslationMixin:
    """Botão "Tradução" do painel de letras. A escolha (idioma ou desligada) é lembrada."""

    def translation_lang(self):
        lang = self.cfg.get("lyrics_translation") or ""
        return lang if lang in lrc.LANG_NAMES else ""

    def update_translation_btn(self):
        lang = self.translation_lang()
        self.lyr_tr_btn.tooltip = "Tradução da letra"
        self.set_lyr_btn(self.lyr_tr_btn, f"Tradução: {lrc.LANG_NAMES[lang]}" if lang else "Tradução")

    def popup_translation(self):
        target = self.lyr_target or self.lyrics_target()
        have = lrc.translations_available(target) if target else []
        cur = self.translation_lang()
        var = tk.StringVar(master=self, value=cur)
        menu = self.themed_menu(self)
        menu.configure(selectcolor=self.c["accent"])
        menu.add_radiobutton(label="Não mostrar tradução", value="", variable=var,
                             command=lambda: self.set_translation_lang(""))
        menu.add_separator()
        if have:
            for code in have:
                menu.add_radiobutton(label=lrc.LANG_NAMES[code], value=code, variable=var,
                                     command=lambda v=code: self.set_translation_lang(v))
        else:
            menu.add_command(label="Esta música ainda não tem tradução", state="disabled")
        others = [(k, n) for k, n in lrc.LANGS if k not in have]
        if others:
            sub = self.themed_menu(menu)
            sub.configure(selectcolor=self.c["accent"])
            for code, name in others:
                sub.add_radiobutton(label=name, value=code, variable=var,
                                    command=lambda v=code: self.set_translation_lang(v))
            menu.add_cascade(label="Outros idiomas", menu=sub)
        menu.add_separator()
        menu.add_command(label="Adicionar ou editar tradução…",
                         command=lambda: self.open_lyrics_editor(page="tr"))
        b = self.lyr_tr_btn
        menu.tk_popup(b.winfo_rootx(), b.winfo_rooty() + b.winfo_height())

    def set_translation_lang(self, lang):
        self.cfg["lyrics_translation"] = lang
        self.save_config()
        self.update_translation_btn()
        self.lyr_key = None  # recarrega o painel

    def panel_translation(self, target, lyr):
        """(traduções por linha de lyr.lines ou None, aviso para a linha de status)."""
        lang = self.translation_lang()
        if not lang or lyr is None:
            return None, ""
        name = lrc.LANG_NAMES[lang].lower()
        try:
            res = lrc.load_translation(target, lang, lyr)
        except Exception as e:
            return None, f"não foi possível ler a tradução: {e}"
        if res is None:
            return None, f"sem tradução em {name}"
        trans, stale = res
        if not any(trans):
            return None, ("a tradução é de outra versão da letra (abra Editar → 3. Tradução)"
                          if stale else f"tradução em {name} vazia")
        return trans, f"tradução em {name}" + (" (pode estar desatualizada)" if stale else "")


# ======================================================================== editor
class TranslationPage:
    """Passo "3. Tradução" do editor de letra (LyricsEditor). Os dados ficam aqui:
    para cada idioma, uma tradução e uma marca ("" ou "check" = conferir) por frase do
    editor, e as linhas coladas que sobraram."""

    def __init__(self, ed, parent):
        self.ed, self.app = ed, ed.app
        self.lang = self.app.translation_lang() or "pt"
        self.data = {}       # idioma -> {"tr": [...], "marks": [...], "extra": [...]}
        self.dirty = set()   # idiomas alterados desde a última gravação
        self.notes = {}      # idioma -> aviso (ex.: tradução feita para outra versão da letra)
        self.undo = []       # (idioma, cópia dos dados) antes de cada alteração (Ctrl+Z)
        self.edit_entry, self.edit_row = None, -1
        self.hover_row = -1
        self.paste_win = None
        self.frame = self.build(parent)

    # ------------------------------------------------------------ dados
    def cur(self):
        """Dados do idioma escolhido (criados vazios se ainda não existirem)."""
        n = len(self.ed.rows)
        d = self.data.setdefault(self.lang, {"tr": [""] * n, "marks": [""] * n, "extra": []})
        for key in ("tr", "marks"):  # garante o tamanho (a letra pode ter mudado)
            d[key] = (d[key] + [""] * n)[:n]
        return d

    def texts(self):
        return [r[1] for r in self.ed.rows]

    def slots(self):
        return tl.translatable(self.texts())

    def load_files(self):
        """Lê as traduções já salvas da música e liga cada linha a uma frase do editor."""
        ed = self.ed
        if not ed.rows:
            return
        order = ed.basis()
        phrases = [(ed.rows[i][0], ed.rows[i][1]) for i in order]
        for lang in lrc.translations_available(ed.target):
            try:
                mark, entries = lrc.read_translation(lrc.translation_path(ed.target, lang))
            except Exception as e:
                self.notes[lang] = f"Não foi possível ler a tradução salva: {e}"
                continue
            texts, stale = lrc.match_translation(phrases, mark, entries)
            tr = [""] * len(ed.rows)
            for i, t in zip(order, texts):
                tr[i] = t
            self.data[lang] = {"tr": tr, "marks": [""] * len(ed.rows), "extra": []}
            if stale:
                got = sum(bool(t) for t in texts)
                self.notes[lang] = (
                    "A tradução salva foi feita para outra versão da letra. "
                    + (f"{got} frase(s) foram recuperadas pelo tempo: confira e salve de novo."
                       if got else "Nenhuma frase pôde ser recuperada: cole a tradução de novo."))

    def remap(self, old_texts, new_texts):
        """O texto da letra mudou no passo 1: cada tradução acompanha a sua frase."""
        for d in self.data.values():
            d["tr"] = tl.remap(old_texts, new_texts, d["tr"])
            d["marks"] = tl.remap(old_texts, new_texts, d["marks"])

    def save(self, original_changed):
        """Grava as traduções alteradas (todas, se a letra original mudou: a ordem e a
        marca do original mudam junto). Levanta OSError se não conseguir."""
        ed = self.ed
        langs = set(self.data) if original_changed else set(self.dirty)
        order = ed.basis()
        phrases = [(ed.rows[i][0], ed.rows[i][1]) for i in order]
        for lang in sorted(langs):
            path = lrc.translation_path(ed.target, lang)
            d = self.data.get(lang)
            tr = [d["tr"][i] if d and i < len(d["tr"]) else "" for i in order]
            if not any(t.strip() for t in tr):
                if lang in self.dirty and os.path.isfile(path):
                    os.remove(path)  # o usuário apagou a tradução inteira
                continue
            atomic_write(path, lrc.format_translation(lang, phrases, tr, ed.offset, ed.headers))
            self.notes.pop(lang, None)
        self.dirty.clear()
        self.update_note()

    def snapshot(self):
        self.undo.append((self.lang, copy.deepcopy(self.cur())))
        del self.undo[:-50]

    def changed(self, msg=None):
        self.dirty.add(self.lang)
        self.refresh_all()
        self.update_count()
        self.place_row_bar()
        if msg is not None:
            self.ed.say(msg)

    def undo_op(self):
        if not self.undo:
            self.ed.say("Nada para desfazer.")
            return
        self.end_edit(False)
        lang, d = self.undo.pop()
        self.data[lang] = d
        self.lang = lang
        self.dirty.add(lang)
        self.update_lang_btn()
        self.fill()
        self.ed.say("Alteração desfeita.")

    # ------------------------------------------------------------ interface
    def build(self, parent):
        ed, app, c = self.ed, self.app, self.app.c
        label, button = ed.label, ed.button
        page = tk.Frame(parent, bg=c["panel"])

        top = tk.Frame(page, bg=c["panel"])
        top.pack(fill="x", pady=(0, 6))
        label(top, "Idioma da tradução:", size=10).pack(side="left")
        self.lang_btn = button(top, "", self.popup_lang, icon="translate", caret=True)
        self.lang_btn.pack(side="left", padx=(8, 0))
        button(top, "Colar tradução…", self.open_paste, kind="accent", icon="file").pack(side="right")
        self.update_lang_btn()

        self.help = label(page, "", size=10, justify="left")
        self.help.config(text="Copie a tradução de um site (por exemplo, o Letras.mus.br) e clique em "
                              "“Colar tradução…”. Depois confira a coluna da direita: duplo clique "
                              "corrige uma linha, e os botões da linha empurram as traduções seguintes "
                              "para baixo ou para cima quando ficarem desencontradas.")
        self.help.bind("<Configure>", lambda e: self.help.config(wraplength=max(200, e.width - 4)))
        self.help.pack(fill="x", pady=(0, 4))
        self.note = label(page, "", fg=c["fg"], size=10, bold=True, justify="left")
        self.note.bind("<Configure>", lambda e: self.note.config(wraplength=max(200, e.width - 4)))

        foot = tk.Frame(page, bg=c["panel"])
        foot.pack(side="bottom", fill="x", pady=(8, 0))
        label(foot, "Duplo clique ou F2 edita   ·   Delete apaga   ·   Insert empurra para baixo   ·   "
                    "Ctrl+Z desfaz   ·   clique no número para ouvir").pack(side="left")

        mid = tk.Frame(page, bg=c["bg"])
        mid.pack(fill="both", expand=True, pady=(4, 0))
        tree = self.tree = ttk.Treeview(mid, columns=("n", "orig", "tr", "ok"), show="headings",
                                        selectmode="browse", style="Lyr.Spot.Treeview")
        for col, text, width, anchor, stretch in (("n", "#", 56, "center", False),
                                                   ("orig", "LETRA", 330, "w", True),
                                                   ("tr", "TRADUÇÃO", 330, "w", True),
                                                   ("ok", "", 34, "center", False)):
            tree.heading(col, text=text, anchor=anchor)
            tree.column(col, width=width, minwidth=34, anchor=anchor, stretch=stretch)
        self.paint_tags()
        vs = ttk.Scrollbar(mid, orient="vertical", style="Spot.Vertical.TScrollbar", command=tree.yview)
        tree.configure(yscrollcommand=lambda *a: (vs.set(*a), self.on_scroll()))
        tree.pack(side="left", fill="both", expand=True)
        vs.pack(side="right", fill="y")
        tree.bind("<<TreeviewSelect>>", lambda e: self.on_select())
        tree.bind("<Motion>", self.on_hover)
        tree.bind("<Leave>", lambda e: (self.set_hover(-1), tree.configure(cursor="")))
        tree.bind("<Button-1>", self.on_click)
        tree.bind("<Double-1>", self.on_double)
        tree.bind("<Button-3>", self.on_right_click)
        tree.bind("<Configure>", lambda e: self.place_row_bar(), add="+")

        bar = self.row_bar = tk.Frame(tree, bg=c["sel"])
        small = dict(font=(app.ff, 9), padx=7, pady=3)
        self.bar_btns = [
            button(bar, "", self.push_down, icon="down", **small,
                   tip="Empurrar as traduções para baixo (Insert): põe uma linha vazia aqui"),
            button(bar, "", self.pull_up, icon="up", **small,
                   tip="Puxar as traduções para cima: tira a desta frase e sobe as seguintes"),
            button(bar, "Juntar", self.join_next, **small,
                   tip="Juntar com a tradução de baixo (o site quebrou a frase em duas linhas)"),
            button(bar, "", self.edit_current, icon="edit", **small, tip="Editar a tradução (F2)")]
        for b in self.bar_btns:
            b.pack(side="left", padx=(4, 0))
        return page

    def paint_tags(self):
        c = self.app.c
        self.tree.tag_configure("missing", foreground=c["sub"])
        self.tree.tag_configure("extra", foreground=c["sub"])
        self.tree.tag_configure("past", foreground=mix(c["fg"], c["bg"], 0.65))
        self.tree.tag_configure("now", foreground=c["accent_text"])

    def update_lang_btn(self):
        self.lang_btn.set(lrc.LANG_NAMES.get(self.lang, self.lang))

    def update_note(self):
        note = self.notes.get(self.lang, "")
        self.note.config(text=note)
        if note and not self.note.winfo_manager():
            self.note.pack(fill="x", pady=(0, 4), after=self.help)
        elif not note:
            self.note.pack_forget()

    def popup_lang(self):
        var = tk.StringVar(master=self.ed.win, value=self.lang)
        menu = self.app.themed_menu(self.ed.win)
        menu.configure(selectcolor=self.app.c["accent"])
        have = {k for k, d in self.data.items() if any(d["tr"])}
        for code, name in lrc.LANGS:
            menu.add_radiobutton(label=name + ("   (tem tradução)" if code in have else ""),
                                 value=code, variable=var, command=lambda v=code: self.set_lang(v))
        b = self.lang_btn
        menu.tk_popup(b.winfo_rootx(), b.winfo_rooty() + b.winfo_height())

    def set_lang(self, lang):
        self.end_edit()
        self.lang = lang
        self.update_lang_btn()
        self.fill()

    def show(self):
        """Ao abrir o passo 3."""
        self.fill()
        todo = [i for i in self.slots() if not self.cur()["tr"][i]]
        self.select(todo[0] if todo else max(0, self.cursor()))
        self.tree.focus_set()
        d = self.cur()
        if not any(d["tr"]):
            self.ed.say("Cole a tradução para começar.")
        elif todo:
            self.ed.say(f"{len(todo)} frase(s) sem tradução, em cinza.")
        else:
            self.ed.say("Todas as frases têm tradução. Confira e clique em Salvar.")

    def fill(self):
        tree = self.tree
        sel, top = tree.selection(), tree.yview()[0]
        tree.delete(*tree.get_children())
        self.hover_row = -1
        d = self.cur()
        for i in range(len(self.ed.rows)):
            tree.insert("", "end", iid=str(i))
            self.refresh_row(i)
        for k, line in enumerate(d["extra"]):
            tree.insert("", "end", iid=f"x{k}", values=("", "(sobrou do texto colado)", line, ""),
                        tags=("extra",))
        keep = [s for s in sel if tree.exists(s)]
        if keep:  # mantém a frase escolhida e a rolagem
            tree.selection_set(keep[0])
            tree.focus(keep[0])
        tree.yview_moveto(top)
        self.update_count()
        self.update_note()
        self.ed.win.after_idle(self.place_row_bar)

    def refresh_row(self, i):
        if not self.tree.exists(str(i)):
            return
        d, rows, now = self.cur(), self.ed.rows, self.ed.now_row
        orig = rows[i][1]
        can = (orig or "").strip() not in ("", lrc.INSTRUMENTAL)
        t = d["tr"][i]
        if i == now:
            tag = "now"
        elif can and not t:
            tag = "missing"
        elif 0 <= i < now:
            tag = "past"
        else:
            tag = ""
        n = "▶" if i == self.hover_row else str(i + 1)
        shown = t if t else ("—" if can else "")
        self.tree.item(str(i), values=(n, orig or lrc.INSTRUMENTAL, shown,
                                       "≈" if d["marks"][i] == "check" else ""),
                       tags=(tag,) if tag else ())

    def refresh_all(self):
        d = self.cur()
        n_items = len(self.tree.get_children())
        if n_items != len(self.ed.rows) + len(d["extra"]):
            self.fill()
            return
        for i in range(len(self.ed.rows)):
            self.refresh_row(i)

    def update_count(self):
        if self.ed.page != "tr":
            return
        d, slots = self.cur(), self.slots()
        done = sum(bool(d["tr"][i]) for i in slots)
        c = self.app.c
        txt = f"{done} de {len(slots)} frases traduzidas" if slots else ""
        if d["extra"]:
            txt += f"  ·  {len(d['extra'])} linha(s) sobrando"
        self.ed.count_lbl.config(text=txt, fg=c["accent_text"] if slots and done == len(slots)
                                 and not d["extra"] else c["sub"])

    # ------------------------------------------------------------ seleção e mouse
    def cursor(self):
        """Frase escolhida (-1 se nenhuma ou se for uma linha que sobrou)."""
        sel = self.tree.selection()
        return int(sel[0]) if sel and not sel[0].startswith("x") else -1

    def select(self, i):
        if 0 <= i < len(self.ed.rows):
            iid = str(i)
            self.tree.selection_set(iid)
            self.tree.focus(iid)
            self.tree.see(iid)

    def move_cursor(self, d):
        if self.ed.win.focus_get() is self.tree:
            return
        self.select(max(0, min(len(self.ed.rows) - 1, self.cursor() + d)))

    def on_select(self):
        self.end_edit()
        self.place_row_bar()

    def set_hover(self, i):
        if i == self.hover_row:
            return
        old, self.hover_row = self.hover_row, i
        for k in (old, i):
            if 0 <= k < len(self.ed.rows):
                self.refresh_row(k)

    def on_hover(self, e):
        row = self.tree.identify_row(e.y)
        i = int(row) if row and not row.startswith("x") else -1
        self.set_hover(i)
        self.tree.configure(cursor="hand2" if i >= 0 and self.tree.identify_column(e.x) == "#1" else "")

    def on_click(self, e):
        row = self.tree.identify_row(e.y)
        if row and not row.startswith("x") and self.tree.identify_column(e.x) == "#1":
            self.tree.focus_set()
            self.select(int(row))
            self.listen()
            return "break"

    def on_double(self, e):
        row = self.tree.identify_row(e.y)
        if row and not row.startswith("x") and self.tree.identify_column(e.x) != "#1":
            self.select(int(row))
            self.start_edit(int(row))
            return "break"

    def on_right_click(self, e):
        row = self.tree.identify_row(e.y)
        if not row:
            return
        menu = self.app.themed_menu(self.ed.win)
        if row.startswith("x"):
            k = int(row[1:])
            menu.add_command(label="Descartar esta linha", command=lambda: self.drop_extra(k))
            menu.tk_popup(e.x_root, e.y_root)
            return
        i = int(row)
        self.select(i)
        menu.add_command(label="Ouvir a partir desta frase", command=self.listen)
        menu.add_command(label="Editar a tradução", command=lambda: self.start_edit(i))
        menu.add_separator()
        menu.add_command(label="Empurrar as traduções para baixo (linha vazia aqui)", command=self.push_down)
        menu.add_command(label="Puxar as traduções para cima (tira a desta frase)", command=self.pull_up)
        menu.add_command(label="Juntar com a tradução de baixo", command=self.join_next)
        menu.add_command(label="Apagar a tradução desta frase", command=self.clear_current)
        menu.tk_popup(e.x_root, e.y_root)

    def on_scroll(self):
        if self.edit_entry is not None:
            self.end_edit()
        self.place_row_bar()

    def place_row_bar(self):
        bar = getattr(self, "row_bar", None)
        if bar is None or not self.ed.alive():
            return
        i = self.cursor()
        box = (self.tree.bbox(str(i)) if self.ed.page == "tr" and self.edit_entry is None
               and 0 <= i < len(self.ed.rows) else "")
        if not box or i not in self.slots():
            bar.place_forget()
            return
        bar.config(bg=self.app.c["sel"])
        bar.update_idletasks()
        x, y, w, h = box
        bar.place(x=x + w - bar.winfo_reqwidth() - 10, y=y + (h - bar.winfo_reqheight()) // 2)
        bar.lift()

    def listen(self):
        ed, i = self.ed, self.cursor()
        if not 0 <= i < len(ed.rows):
            return
        t = ed.rows[i][0]
        if t is None:
            prev = [r[0] for r in ed.rows[:i] if r[0] is not None]
            if not prev:
                ed.say("Esta frase ainda não tem tempo (marque no passo 2).")
                return
            t = prev[-1]
        self.app.editor_play(ed.target, max(0.0, t - ed.offset))

    # ------------------------------------------------------------ editar uma tradução
    def edit_current(self):
        i = self.cursor()
        if 0 <= i < len(self.ed.rows):
            self.start_edit(i)

    def start_edit(self, i):
        self.end_edit()
        if i not in self.slots():
            self.ed.say("Esta frase não tem texto (trecho instrumental): não recebe tradução.")
            return
        iid = str(i)
        self.tree.see(iid)
        self.tree.update_idletasks()
        box = self.tree.bbox(iid, "tr")
        if not box:
            return
        x, y, w, h = box
        c = self.app.c
        e = tk.Entry(self.tree, relief="flat", bd=0, font=(self.app.ff, 12), bg=c["pill"], fg=c["fg"],
                     insertbackground=c["fg"], highlightthickness=1, highlightbackground=c["accent"],
                     highlightcolor=c["accent"], selectbackground=c["accent"],
                     selectforeground="#000000")
        e.insert(0, self.cur()["tr"][i])
        e.place(x=x, y=y + 3, width=max(120, w - 6), height=h - 6)
        e.select_range(0, "end")
        e.icursor("end")
        e.focus_set()
        for seq in ("<Return>", "<KP_Enter>"):
            e.bind(seq, lambda ev: (self.end_edit(True), "break")[1])
        e.bind("<Escape>", lambda ev: (self.end_edit(False), "break")[1])
        e.bind("<FocusOut>", lambda ev: self.end_edit(True))
        self.edit_entry, self.edit_row = e, i
        self.row_bar.place_forget()
        self.ed.say("Enter confirma, Esc cancela.")

    def end_edit(self, apply=True):
        e, i = self.edit_entry, self.edit_row
        if e is None:
            return
        self.edit_entry, self.edit_row = None, -1
        msg = ""
        if apply and 0 <= i < len(self.ed.rows):
            txt = " ".join(lrc.CTRL_RE.sub("", e.get()).split())
            d = self.cur()
            if txt != d["tr"][i]:
                self.snapshot()
                d["tr"][i], d["marks"][i] = txt, ""
                also = tl.fill_repeats(self.texts(), d["tr"], i)
                for k in also:
                    d["marks"][k] = ""
                msg = f"Tradução da frase {i + 1} alterada."
                if also:
                    msg += " Também usada nas frases iguais: " + ", ".join(str(k + 1) for k in also[:8]) + "."
                self.dirty.add(self.lang)
        try:
            e.destroy()
        except tk.TclError:
            pass
        if self.ed.alive():
            self.refresh_all()
            self.update_count()
            self.tree.focus_set()
            self.place_row_bar()
            self.ed.say(msg)

    # ------------------------------------------------------------ empurrar / puxar / juntar
    def slot_at(self, i):
        """Posição da frase i na lista de frases que recebem tradução (ou None)."""
        slots = self.slots()
        return (slots, slots.index(i)) if i in slots else (slots, None)

    def push_down(self):
        i = self.cursor()
        slots, pos = self.slot_at(i)
        if pos is None:
            return
        self.end_edit()
        self.snapshot()
        d = self.cur()
        idx = slots[pos:]
        vals = [""] + [d["tr"][k] for k in idx]
        marks = [""] + [d["marks"][k] for k in idx]
        if vals[-1] or d["extra"]:
            d["extra"].insert(0, vals[-1])
        for k, v, m in zip(idx, vals, marks):
            d["tr"][k], d["marks"][k] = v, m
        self.changed(f"Traduções empurradas para baixo a partir da frase {i + 1}.")

    def pull_up(self, i=None, quiet=False):
        if i is None:
            i = self.cursor()
        slots, pos = self.slot_at(i)
        if pos is None:
            return
        if not quiet:
            self.end_edit()
            self.snapshot()
        d = self.cur()
        idx = slots[pos:]
        vals = [d["tr"][k] for k in idx[1:]] + [d["extra"].pop(0) if d["extra"] else ""]
        marks = [d["marks"][k] for k in idx[1:]] + [""]
        for k, v, m in zip(idx, vals, marks):
            d["tr"][k], d["marks"][k] = v, m
        if not quiet:
            self.changed(f"Traduções puxadas para cima a partir da frase {i + 1}.")

    def join_next(self):
        i = self.cursor()
        slots, pos = self.slot_at(i)
        if pos is None:
            return
        self.end_edit()
        d = self.cur()
        if pos + 1 < len(slots):
            nxt = d["tr"][slots[pos + 1]]
        elif d["extra"]:
            nxt = d["extra"][0]
        else:
            self.ed.say("Não há tradução embaixo para juntar.")
            return
        self.snapshot()
        d["tr"][i] = " ".join(x for x in (d["tr"][i], nxt) if x)
        d["marks"][i] = ""
        if pos + 1 < len(slots):
            self.pull_up(slots[pos + 1], quiet=True)
        else:
            d["extra"].pop(0)
        self.changed(f"Frase {i + 1}: juntada com a tradução de baixo.")

    def clear_current(self):
        sel = self.tree.selection()
        if sel and sel[0].startswith("x"):
            self.drop_extra(int(sel[0][1:]))
            return
        i = self.cursor()
        d = self.cur()
        if 0 <= i < len(self.ed.rows) and (d["tr"][i] or d["marks"][i]):
            self.snapshot()
            d["tr"][i], d["marks"][i] = "", ""
            self.changed(f"Tradução da frase {i + 1} apagada (Ctrl+Z desfaz).")

    def drop_extra(self, k):
        d = self.cur()
        if 0 <= k < len(d["extra"]):
            self.snapshot()
            d["extra"].pop(k)
            self.changed("Linha descartada.")

    # ------------------------------------------------------------ colar
    def open_paste(self):
        ed, c = self.ed, self.app.c
        if not ed.rows:
            ed.say("Escreva ou cole a letra primeiro (passo 1).")
            return
        if self.paste_win is not None and self.paste_win.winfo_exists():
            self.paste_win.lift()
            return
        self.end_edit()
        w = self.paste_win = tk.Toplevel(ed.win)
        w.title("Colar tradução")
        w.configure(bg=c["panel"])
        w.transient(ed.win)
        w.minsize(760, 460)
        label, button = ed.label, ed.button
        name = lrc.LANG_NAMES.get(self.lang, self.lang)

        foot = tk.Frame(w, bg=c["panel"])
        foot.pack(side="bottom", fill="x", padx=18, pady=14)
        button(foot, "Aplicar", lambda: self.apply_paste(w, tr_box, orig_box), kind="accent",
               padx=20).pack(side="right")
        button(foot, "Cancelar", w.destroy).pack(side="right", padx=8)
        msg = label(foot, "", size=10)
        msg.pack(side="left", fill="x", expand=True)

        cols = tk.Frame(w, bg=c["panel"])
        cols.pack(fill="both", expand=True, padx=18, pady=(16, 0))
        cols.columnconfigure(0, weight=1, uniform="col")
        cols.columnconfigure(1, weight=1, uniform="col")
        cols.rowconfigure(2, weight=1)
        boxes = []
        for col, (title, hint) in enumerate((
                (f"TRADUÇÃO ({name.upper()})", "Uma linha por frase, na ordem da música."),
                ("LETRA ORIGINAL (OPCIONAL)", "Cole a letra original do mesmo site de onde veio a "
                                              "tradução para alinhar automaticamente: assim o refrão "
                                              "escrito uma vez só e as frases quebradas de outro "
                                              "jeito também se encaixam."))):
            label(cols, title, bold=True).grid(row=0, column=col, sticky="w", padx=(0 if col == 0 else 10, 0))
            h = label(cols, hint, size=9, justify="left")
            h.grid(row=1, column=col, sticky="new", padx=(0 if col == 0 else 10, 0), pady=(2, 6))
            h.bind("<Configure>", lambda e, h=h: h.config(wraplength=max(150, e.width - 4)))
            frame = tk.Frame(cols, bg=c["bg"])
            frame.grid(row=2, column=col, sticky="nsew", padx=(0 if col == 0 else 10, 0))
            box = tk.Text(frame, wrap="none", undo=True, relief="flat", bd=0, highlightthickness=0,
                          padx=10, pady=8, font=(self.app.ff, 11), bg=c["bg"], fg=c["fg"],
                          insertbackground=c["fg"], selectbackground=c["sel"], selectforeground=c["fg"])
            vs = ttk.Scrollbar(frame, orient="vertical", style="Spot.Vertical.TScrollbar", command=box.yview)
            box.configure(yscrollcommand=vs.set)
            box.pack(side="left", fill="both", expand=True)
            vs.pack(side="right", fill="y")
            boxes.append(box)
        tr_box, orig_box = boxes

        def count(_e=None):
            a = len(tl.clean_pasted(tr_box.get("1.0", "end-1c")))
            b = len(tl.clean_pasted(orig_box.get("1.0", "end-1c")))
            parts = [f"Tradução: {a} linha(s)"]
            if b:
                parts.append(f"original: {b} linha(s)")
                if a != b:
                    parts.append("as contagens não batem")
            parts.append(f"a letra tem {len(self.slots())} frase(s)")
            msg.config(text="  ·  ".join(parts) if a or b else "")

        for box in boxes:
            box.bind("<<Modified>>", lambda e: (e.widget.edit_modified(False), w.after_idle(count)))
        w.bind("<Escape>", lambda e: w.destroy())
        ww, hh = 900, 560
        x = ed.win.winfo_rootx() + (ed.win.winfo_width() - ww) // 2
        y = ed.win.winfo_rooty() + (ed.win.winfo_height() - hh) // 3
        w.geometry(f"{ww}x{hh}+{max(0, x)}+{max(0, y)}")
        tr_box.focus_set()

    def apply_paste(self, win, tr_box, orig_box):
        tr_lines = tl.clean_pasted(tr_box.get("1.0", "end-1c"))
        orig_lines = tl.clean_pasted(orig_box.get("1.0", "end-1c"))
        if not tr_lines:
            messagebox.showinfo("Colar tradução", "Cole a tradução na caixa da esquerda.", parent=win)
            return
        d = self.cur()
        if any(d["tr"]) and not messagebox.askyesno(
                "Colar tradução", "Esta letra já tem tradução neste idioma. Substituir pela colada?",
                parent=win):
            return
        if orig_lines and len(orig_lines) != len(tr_lines) and not messagebox.askyesno(
                "Colar tradução",
                f"O original colado tem {len(orig_lines)} linha(s) e a tradução {len(tr_lines)}.\n\n"
                "Cada linha do original é ligada à linha da tradução na mesma posição, então o "
                "resultado pode sair desencontrado. Continuar mesmo assim?", parent=win):
            return
        texts = self.texts()
        self.snapshot()
        if orig_lines:
            tr, marks = tl.align(texts, orig_lines, tr_lines)
            d["tr"], d["extra"] = tr, []
            d["marks"] = ["check" if m == "check" else "" for m in marks]
            slots = self.slots()
            done = sum(bool(tr[i]) for i in slots)
            check = sum(m == "check" for m in marks)
            msg = f"Alinhado automaticamente: {done} de {len(slots)} frases."
            if check:
                msg += f" {check} marcada(s) com ≈ para conferir."
        else:
            tr, extra = tl.assign_simple(texts, tr_lines)
            d["tr"], d["marks"], d["extra"] = tr, [""] * len(texts), extra
            slots = self.slots()
            done = sum(bool(tr[i]) for i in slots)
            msg = f"{done} de {len(slots)} frases receberam tradução, na ordem."
            if extra:
                msg += f" Sobraram {len(extra)} linha(s), no fim da lista."
            msg += " Confira se as linhas não ficaram desencontradas."
        self.notes.pop(self.lang, None)
        win.destroy()
        self.dirty.add(self.lang)
        self.fill()
        todo = [i for i in self.slots() if not d["tr"][i] or d["marks"][i]]
        self.select(todo[0] if todo else 0)
        self.tree.focus_set()
        self.ed.say(msg)
