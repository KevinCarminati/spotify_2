"""Aba "Configurações": abre no lugar da lista, como o painel de letras.

Organizada em seções (cartões). Por enquanto só a seção "Biblioteca"; tema, backup,
acessibilidade e o servidor do celular entram aqui depois.
"""
import os
import tkinter as tk
from tkinter import messagebox

from ..constants import CONFIG_DIR

SETTINGS = "__configuracoes__"  # nome da linha na barra lateral


class SettingsMixin:
    """Painel de configurações."""

    def build_settings(self, body):
        self.settings_open = False
        pan = self.reg(tk.Frame(body), bg="bg")
        self.settings_panel = pan
        top = self.reg(tk.Frame(pan), bg="bg")
        top.pack(fill="x", padx=24, pady=(18, 10))
        self.make_btn(top, "Fechar", self.hide_settings, icon="close").pack(side="right")
        self.reg(tk.Label(top, text="Configurações", anchor="w", font=(self.ff, 20, "bold")),
                 bg="bg", fg="fg").pack(side="left", fill="x")

        # ----------------------------------------------------------- Biblioteca
        card = self.settings_card(pan, "Biblioteca")
        self.set_folder_lbl = self.settings_row(
            card, "Pasta das músicas", "",
            ("Trocar pasta", "folder", self.settings_choose_folder))
        self.set_db_lbl = self.settings_row(
            card, "Banco de dados", "",
            ("Abrir pasta dos dados", "folder", self.open_data_folder))
        self.set_missing_lbl = self.settings_row(
            card, "Arquivos não encontrados", "",
            ("Procurar arquivos movidos", "search", self.settings_find_moved))
        self.settings_note(
            card, "Cada música tem um ID fixo. Se você renomear ou mover um arquivo pelo "
                  "Explorer, o app procura a música pelo conteúdo (na pasta da biblioteca e nas "
                  "pastas das playlists) e ela continua nas playlists e nas favoritas.")

    # ------------------------------------------------------------- blocos
    def settings_card(self, parent, title):
        card = self.reg(tk.Frame(parent), bg="hover")
        card.pack(fill="x", padx=24, pady=(0, 14))
        self.reg(tk.Label(card, text=title, anchor="w", font=self.bold(13)),
                 bg="hover", fg="fg").pack(fill="x", padx=18, pady=(14, 4))
        return card

    def settings_row(self, card, title, value, button=None):
        """Linha com título, valor (rótulo devolvido, para atualizar) e um botão à direita."""
        row = self.reg(tk.Frame(card), bg="hover")
        row.pack(fill="x", padx=18, pady=6)
        if button:
            text, icon, cmd = button
            self.make_btn(row, text, cmd, icon=icon, padx=11).pack(side="right", padx=(12, 0))
        info = self.reg(tk.Frame(row), bg="hover")
        info.pack(side="left", fill="x", expand=True)
        self.reg(tk.Label(info, text=title, anchor="w", font=self.bold(10)),
                 bg="hover", fg="fg").pack(fill="x")
        lbl = self.reg(tk.Label(info, text=value, anchor="w", justify="left", font=(self.ff, 9)),
                       bg="hover", fg="sub")
        lbl.pack(fill="x")
        # quebra o texto conforme a largura disponível
        info.bind("<Configure>", lambda e, l=lbl: l.config(wraplength=max(200, e.width - 4)))
        return lbl

    def settings_note(self, card, text):
        lbl = self.reg(tk.Label(card, text=text, anchor="w", justify="left", font=(self.ff, 9)),
                       bg="hover", fg="sub")
        lbl.pack(fill="x", padx=18, pady=(4, 16))
        card.bind("<Configure>", lambda e: lbl.config(wraplength=max(200, e.width - 40)), add="+")

    # ------------------------------------------------------- abrir/fechar
    def show_settings(self):
        self.hide_lyrics()
        if not self.settings_open:
            self.settings_open = True
            self.main_area.grid_remove()
            self.settings_panel.grid(row=0, column=1, sticky="nsew")
        self.refresh_settings()
        self.refresh_side()

    def hide_settings(self):
        if not self.settings_open:
            return
        self.settings_open = False
        self.settings_panel.grid_remove()
        self.main_area.grid()
        self.refresh_side()

    def refresh_settings(self, missing=None):
        self.set_folder_lbl.config(text=self.folder or "Nenhuma pasta escolhida")
        try:
            st = self.db.stats()
        except Exception as e:
            self.set_db_lbl.config(text=f"Erro ao ler o banco: {e}")
            return
        plural = lambda n, um, varios: f"{n} {um if n == 1 else varios}"
        self.set_db_lbl.config(text=(
            f"{plural(st['tracks'], 'música registrada', 'músicas registradas')} · "
            f"{plural(st['playlists'], 'playlist', 'playlists')} · "
            f"{plural(st['favorites'], 'favorita', 'favoritas')}\n{self.db.path}"))
        n = st["missing"] if missing is None else missing
        self.set_missing_lbl.config(
            text="Nenhum: todas as músicas das listas estão no lugar." if not n else
            f"{plural(n, 'música não foi encontrada', 'músicas não foram encontradas')}. "
            "Elas continuam nas listas, mas não tocam até o arquivo voltar.")

    # ------------------------------------------------------------- ações
    def settings_choose_folder(self):
        self.choose_folder()
        if self.settings_open:
            self.refresh_settings()

    def open_data_folder(self):
        try:
            os.startfile(CONFIG_DIR)
        except Exception as e:
            messagebox.showerror("Configurações", f"Não foi possível abrir a pasta:\n{e}")

    def settings_find_moved(self):
        found, missing = self.find_moved_files()
        self.refresh_settings(missing)
        if found:
            msg = f"{found} música(s) encontrada(s) com outro nome ou em outra pasta."
            self.show_view(self.current_view)  # recarrega a lista com os caminhos novos
            self.show_settings()
        else:
            msg = "Nenhum arquivo movido foi encontrado."
        if missing:
            msg += f"\n{missing} música(s) continuam faltando."
        messagebox.showinfo("Procurar arquivos movidos", msg, parent=self)
