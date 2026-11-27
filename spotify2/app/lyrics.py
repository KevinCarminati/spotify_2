"""Painel de letras: mostra a letra da música e destaca a frase que está tocando."""
import os
import shutil
import tkinter as tk
from tkinter import filedialog, messagebox, ttk

from .. import lrc
from ..constants import AUDIO_EXTS
from ..track import Track
from ..utils import norm
from .karaoke import Karaoke

LYRICS_PT = 18   # todas as frases no mesmo tamanho: mudar o tamanho refaz a quebra de linha


class LyricsMixin:
    """Painel que ocupa o lugar da lista de músicas (ícone de letras no player ou Ctrl+L)."""

    def build_lyrics(self, body):
        self.lyr_open = False
        self.lyr_job = None      # id do after() que atualiza o painel
        self.lyr_key = None      # música cuja letra está carregada (caminho normalizado)
        self.lyr_target = None   # caminho dessa música
        self.lyr = None          # lrc.Lyrics ou None
        self.lyr_auto_state = {}  # busca automática por música: (situação, detalhe)

        pan = self.reg(tk.Frame(body), bg="bg")
        self.lyr_panel = pan
        top = self.reg(tk.Frame(pan), bg="bg")
        top.pack(fill="x", padx=24, pady=(18, 6))
        self.lyr_title = self.reg(tk.Label(top, text="", anchor="w", font=(self.ff, 20, "bold")),
                                  bg="bg", fg="fg")
        self.lyr_title.pack(fill="x")
        self.lyr_status = self.reg(tk.Label(top, text="", anchor="w", font=(self.ff, 10)),
                                   bg="bg", fg="sub")
        self.lyr_status.pack(fill="x")
        # botões numa linha própria, para caberem mesmo com a janela no tamanho mínimo
        bar = self.lyr_bar = self.reg(tk.Frame(top), bg="bg")
        bar.pack(fill="x", pady=(10, 0))
        self.lyr_full = {}       # botão -> texto completo (ver fit_lyrics_bar)
        self.lyr_fit_job = None
        self.make_btn(bar, "Fechar", self.hide_lyrics, icon="close").pack(side="right")
        self.lyr_search_btn = self.make_btn(bar, "Buscar letra", self.open_lyrics_search,
                                            kind="accent", icon="search")
        self.lyr_edit_btn = self.make_btn(bar, "Editar", self.open_lyrics_editor, icon="edit")
        self.lyr_edit_btn.pack(side="left", padx=(0, 6))
        self.lyr_import_btn = self.make_btn(bar, "Importar…", self.import_lyrics, icon="file")
        self.lyr_import_btn.pack(side="left", padx=(0, 6))
        self.lyr_tr_btn = self.make_btn(bar, "", self.popup_translation, icon="translate", caret=True)
        self.lyr_tr_btn.pack(side="left", padx=(0, 6))
        self.update_translation_btn()
        self.lyr_mode_btn = self.make_btn(bar, "", self.popup_lyrics_mode, icon="globe", caret=True)
        self.lyr_mode_btn.pack(side="left")
        for b, tip in ((self.lyr_search_btn, "Buscar letra"), (self.lyr_edit_btn, "Editar a letra"),
                       (self.lyr_import_btn, "Importar letra (.lrc ou .txt)"),
                       (self.lyr_mode_btn, "Busca online de letras")):
            b.tooltip = tip
            self.lyr_full[b] = b.tx.cget("text")
        self.update_lyrics_buttons()
        bar.bind("<Configure>", lambda e: self.schedule_fit_lyrics_bar())

        tf = self.reg(tk.Frame(pan), bg="bg")
        tf.pack(fill="both", expand=True, padx=(12, 8), pady=(6, 8))
        self.lyr_text = tk.Text(tf, wrap="word", relief="flat", bd=0, highlightthickness=0,
                                padx=24, pady=16, cursor="arrow", takefocus=0,
                                font=(self.ff, LYRICS_PT, "bold"), spacing1=6, spacing3=6)
        vs = ttk.Scrollbar(tf, orient="vertical", style="Spot.Vertical.TScrollbar",
                           command=self.lyr_text.yview)
        self.lyr_text.configure(yscrollcommand=vs.set, state="disabled")
        self.lyr_text.pack(side="left", fill="both", expand=True)
        vs.pack(side="right", fill="y")
        self.lyr_view = Karaoke(self, self.lyr_text)
        self.reg(self.lyr_text, fn=self.lyr_view.paint)
        self.lyr_text.bind("<Button-1>", self.on_lyrics_click)

    # ------------------------------------------------------------ botões que encolhem
    # ordem em que os botões perdem o texto quando falta largura: (botão, texto curto)
    def lyr_shrink_order(self):
        lang = self.translation_lang()
        return (((self.lyr_tr_btn, lang.upper() if lang else ""), (self.lyr_mode_btn, "")),
                ((self.lyr_import_btn, ""),),
                ((self.lyr_edit_btn, ""), (self.lyr_search_btn, "")))

    def set_lyr_btn(self, btn, text):
        """Troca o texto completo de um botão do painel e reajusta a barra."""
        self.lyr_full[btn] = text
        btn.set(text)
        self.schedule_fit_lyrics_bar()

    def schedule_fit_lyrics_bar(self):
        if getattr(self, "lyr_fit_job", None) is None and hasattr(self, "lyr_tr_btn"):
            self.lyr_fit_job = self.after_idle(self.fit_lyrics_bar)

    def fit_lyrics_bar(self):
        """Como fit_actions: todos com texto se couberem; senão, encurta na ordem acima."""
        bar = self.lyr_bar
        avail = bar.winfo_width()
        if avail >= 50:
            for b, text in self.lyr_full.items():
                if b.tx.cget("text") != text:
                    b.set(text)
            for group in self.lyr_shrink_order():
                bar.update_idletasks()
                if bar.winfo_reqwidth() <= avail:
                    break
                for b, short in group:
                    b.set(short)
            bar.update_idletasks()
        self.lyr_fit_job = None

    # ------------------------------------------------------------ abrir/fechar
    def toggle_lyrics(self):
        if self.lyr_open:
            self.hide_lyrics()
        else:
            self.show_lyrics()

    def show_lyrics(self):
        if self.lyr_open:
            return
        self.hide_settings()
        self.lyr_open = True
        self.main_area.grid_remove()
        self.lyr_panel.grid(row=0, column=1, sticky="nsew")
        self.lyr_btn.active = True
        self.lyr_btn.draw()
        self.lyr_key = None  # força recarregar a letra
        self.lyrics_tick()

    def hide_lyrics(self):
        if not self.lyr_open:
            return
        self.lyr_open = False
        self.lyr_view.stop()
        if self.lyr_job:
            self.after_cancel(self.lyr_job)
            self.lyr_job = None
        self.lyr_panel.grid_remove()
        self.main_area.grid()
        self.lyr_btn.active = False
        self.lyr_btn.draw()

    # ------------------------------------------------------------ conteúdo
    def lyrics_target(self):
        """A música tocando; se nada estiver tocando, a primeira selecionada na lista."""
        if self.state != "stopped" and 0 <= self.qi < len(self.queue):
            return self.queue[self.qi]
        idx = self.selected_indices()
        return self.items[idx[0]].path if idx and idx[0] < len(self.items) else None

    def lyrics_tick(self):
        self.lyr_job = None
        if not self.lyr_open:
            return
        try:
            target = self.lyrics_target()
            if (norm(target) if target else None) != self.lyr_key:
                self.load_lyrics(target)
            self.update_lyrics_line()
        except Exception as e:
            print("Erro no painel de letras:", e)
        self.lyr_job = self.after(100, self.lyrics_tick)

    def load_lyrics(self, target):
        self.lyr_key = norm(target) if target else None
        self.lyr_target = target
        self.lyr = None
        if not target:
            self.render_lyrics("Letra", "", "Toque uma música (ou selecione uma na lista) "
                                            "para ver a letra.")
            return
        t = Track(target)
        try:
            self.lyr = lrc.load(target)
        except Exception as e:
            self.render_lyrics(t.song, t.artist, f"Não foi possível ler a letra:\n{e}")
            return
        if self.lyr is None:
            self.auto_lyrics(target)  # só faz algo no modo "Automática"
            self.render_lyrics(t.song, t.artist, self.no_lyrics_message(target))
            return
        kind = "letra sincronizada" if self.lyr.synced else "letra sem marcação de tempo"
        trans, note = self.panel_translation(target, self.lyr)
        parts = [p for p in (t.artist, kind, note) if p]
        self.render_lyrics(t.song, "  •  ".join(parts), trans=trans)

    def render_lyrics(self, title, status, message=None, trans=None):
        self.lyr_title.config(text=title)
        self.lyr_status.config(text=status)
        self.lyr_view.show(self.lyr, message or "", trans)

    def lyrics_playing(self, target=None):
        """True se a letra na tela (ou `target`) é da música que está tocando (ou pausada)."""
        target = target or self.lyr_target
        return (self.state != "stopped" and target is not None
                and self.playing_path == norm(target))

    def update_lyrics_line(self):
        self.lyr_view.update(self.current_pos() if self.lyrics_playing() else None)

    def on_lyrics_click(self, e):
        """Clicar numa frase pula a música para ela."""
        i = self.lyr_view.line_at(e)
        if i is not None and self.lyrics_playing() and self.length > 0:
            self.seek_seconds(self.lyr_view.line_start(i))
            self.lyr_view.redraw()
        return "break"  # não seleciona texto

    # ------------------------------------------------------------ arquivos
    def import_lyrics(self):
        target = self.lyr_target or self.lyrics_target()
        if not target:
            messagebox.showinfo("Letra", "Toque ou selecione uma música primeiro.")
            return
        src = filedialog.askopenfilename(
            title="Importar letra", initialdir=os.path.dirname(target),
            filetypes=[("Letras", "*.lrc *.txt"), ("Todos", "*.*")])
        if not src:
            return
        try:
            text = lrc.read_text(src)
        except Exception as e:
            messagebox.showerror("Letra", f"Não foi possível ler o arquivo:\n{e}")
            return
        if lrc.parse(text) is None:
            messagebox.showerror("Letra", "O arquivo não tem nenhuma linha de letra.")
            return
        dst = lrc.lyrics_path(target)
        if norm(src) != norm(dst):
            if not self.confirm_replace_lyrics(target, "Letra",
                                               f"Substituir por “{os.path.basename(src)}”?"):
                return
            try:
                lrc.save_text(target, text)
            except OSError as e:
                messagebox.showerror("Letra", f"Não foi possível salvar a letra:\n{e}")
                return
        self.lyr_key = None  # recarrega no próximo tick

    def confirm_replace_lyrics(self, target, title, question, parent=None):
        """Antes de gravar uma letra por cima de outra: True se não houver letra ou se o
        usuário confirmar. Letras feitas no editor ganham um aviso mais forte (e o "Não"
        vem selecionado), para não perder as marcações de tempo por engano."""
        if not os.path.exists(lrc.lyrics_path(target)):
            return True
        if lrc.is_hand_edited(target):
            return messagebox.askyesno(
                title, "A letra atual desta música foi editada por você no editor de letra "
                       "(“Editar”).\n\nSe substituir, o texto e as marcações de tempo que você "
                       f"fez serão perdidos.\n\n{question}",
                icon="warning", default="no", parent=parent or self)
        return messagebox.askyesno(title, f"Esta música já tem uma letra.\n{question}",
                                   parent=parent or self)

    def move_lyrics(self, old, new):
        """Depois de renomear uma música, leva a letra (.lrc) e as traduções (.pt.lrc...)
        junto. Se outro arquivo de áudio ainda usar o nome antigo (ex.: a mesma música em
        .mp3 e .flac), copia."""
        stem = os.path.splitext(old)[0]
        shared = any(os.path.exists(stem + ext) for ext in AUDIO_EXTS)
        for src, dst in zip(lrc.companion_paths(old), lrc.companion_paths(new)):
            if norm(src) == norm(dst) or not os.path.isfile(src):
                continue
            if os.path.exists(dst):
                messagebox.showwarning("Letra", "Já existe um arquivo de letra com o nome:\n"
                                                f"{os.path.basename(dst)}\n\n"
                                                "O arquivo antigo ficou com o nome anterior.")
                continue
            try:
                if shared:
                    shutil.copy2(src, dst)
                else:
                    os.rename(src, dst)
            except OSError as e:
                messagebox.showwarning("Letra", "A música foi renomeada, mas este arquivo de letra "
                                                f"não:\n{os.path.basename(src)}\n\n{e}")
