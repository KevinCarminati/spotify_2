"""Aba "Configurações": abre no lugar da lista, como o painel de letras.

Organizada em seções (cartões) numa área com rolagem. Seções: "Biblioteca" e "Celular"
(servidor). Tema, backup e acessibilidade entram aqui depois.
"""
import os
import threading
import tkinter as tk
from tkinter import messagebox, ttk

from .. import servidor
from ..constants import CONFIG_DIR

SETTINGS = "__configuracoes__"  # nome da linha na barra lateral
HIDDEN_TOKEN = "•" * 16


class SettingsMixin:
    """Painel de configurações."""

    def build_settings(self, body):
        self.settings_open = False
        self.srv_job = None
        self.srv_show_token = False
        self.srv_by_app = False  # o servidor ligou sozinho ao abrir o app: desliga ao fechar
        pan = self.reg(tk.Frame(body), bg="bg")
        self.settings_panel = pan
        top = self.reg(tk.Frame(pan), bg="bg")
        top.pack(fill="x", padx=24, pady=(18, 10))
        self.make_btn(top, "Fechar", self.hide_settings, icon="close").pack(side="right")
        self.reg(tk.Label(top, text="Configurações", anchor="w", font=(self.ff, 20, "bold")),
                 bg="bg", fg="fg").pack(side="left", fill="x")
        inner = self.settings_scroll_area(pan)

        # ----------------------------------------------------------- Biblioteca
        card = self.settings_card(inner, "Biblioteca")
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

        # -------------------------------------------------------------- Celular
        card = self.settings_card(inner, "Celular")
        self.srv_lbl = self.settings_row(card, "Servidor", "",
                                         ("Ligar", "play", self.toggle_server))
        self.srv_btn = self.srv_lbl.btns[0]
        self.srv_app_lbl = self.settings_row(card, "Ligar ao abrir o app", "",
                                             ("Desativar", "close", self.toggle_start_with_app))
        self.srv_win_lbl = self.settings_row(card, "Iniciar com o Windows", "",
                                             ("Ativar", "check", self.toggle_windows_startup))
        self.srv_url_lbl = self.settings_row(card, "Endereço", "",
                                             ("Copiar", "duplicate", self.copy_server_url))
        self.srv_url_btn = self.srv_url_lbl.btns[0]
        self.srv_tok_lbl = self.settings_row(
            card, "Senha de acesso", HIDDEN_TOKEN,
            ("Mostrar", "search", self.toggle_token),
            ("Copiar", "duplicate", self.copy_token),
            ("Gerar nova", "refresh", self.regenerate_token))
        self.srv_tok_btn, self.srv_tok_copy = self.srv_tok_lbl.btns[:2]
        self.settings_row(card, "Conectar o app do celular",
                          "No app, toque em \"Ler QR code\" e aponte a câmera para o código.",
                          ("Mostrar QR code", "search", self.show_qr))
        self.srv_up_lbl = self.settings_row(
            card, "Músicas vindas do celular", "",
            ("Escolher pasta", "folder", self.choose_upload_folder),
            ("Usar a da biblioteca", "undo", self.reset_upload_folder))
        self.settings_note(
            card, "Para ouvir no celular de qualquer lugar: instale o Tailscale no PC e no "
                  "celular, entre com a mesma conta e ligue o servidor. No celular, com o "
                  "Tailscale ligado, conecte o app pelo QR code (ou abra o endereço acima no "
                  "navegador e digite a senha). "
                  "Ligado pelo botão ou com o Windows, o servidor continua ligado com o app "
                  "fechado (o PC precisa ficar ligado e sem suspender). Só aparelhos da sua conta do Tailscale chegam até ele. "
                  "Conectado, o celular sincroniza com o PC: as músicas, as letras e as "
                  "mudanças nas playlists feitas no celular vêm para cá (o PC fica sendo o "
                  "backup), e o que é novo no PC vai para o celular.")

    # ------------------------------------------------------------- blocos
    def settings_scroll_area(self, pan):
        """Área com rolagem: os cartões ficam dentro de um Frame num Canvas."""
        wrap = self.reg(tk.Frame(pan), bg="bg")
        wrap.pack(fill="both", expand=True, pady=(0, 8))
        cv = tk.Canvas(wrap, highlightthickness=0, bd=0)
        self.reg(cv, bg="bg")
        sb = ttk.Scrollbar(wrap, orient="vertical", style="Spot.Vertical.TScrollbar",
                           command=cv.yview)
        cv.configure(yscrollcommand=sb.set)
        inner = self.reg(tk.Frame(cv), bg="bg")
        win = cv.create_window(0, 0, window=inner, anchor="nw")

        def fit(_=None):
            cv.configure(scrollregion=(0, 0, cv.winfo_width(), inner.winfo_reqheight()))
            if inner.winfo_reqheight() > cv.winfo_height():
                sb.pack(side="right", fill="y", padx=(0, 8))
            else:
                sb.pack_forget()
                cv.yview_moveto(0)

        cv.bind("<Configure>", lambda e: (cv.itemconfigure(win, width=e.width), fit()))
        inner.bind("<Configure>", fit)
        cv.pack(side="left", fill="both", expand=True)

        def wheel(e):  # a roda do mouse funciona em qualquer ponto da aba
            if not (self.settings_open and sb.winfo_ismapped()):
                return
            if str(e.widget).startswith(str(pan)):
                cv.yview_scroll(int(-e.delta / 120) * 3, "units")
        self.bind_all("<MouseWheel>", wheel, add="+")
        return inner

    def settings_card(self, parent, title):
        card = self.reg(tk.Frame(parent), bg="hover")
        card.pack(fill="x", padx=24, pady=(0, 14))
        self.reg(tk.Label(card, text=title, anchor="w", font=self.bold(13)),
                 bg="hover", fg="fg").pack(fill="x", padx=18, pady=(14, 4))
        return card

    def settings_row(self, card, title, value, *buttons):
        """Linha com título, valor e botões à direita. Devolve o rótulo do valor (para
        atualizar); os botões ficam em `rotulo.btns`, na ordem dada."""
        row = self.reg(tk.Frame(card), bg="hover")
        row.pack(fill="x", padx=18, pady=6)
        btns = []
        for text, icon, cmd in reversed(buttons):
            b = self.make_btn(row, text, cmd, icon=icon, padx=11)
            b.pack(side="right", padx=(8, 0))
            btns.insert(0, b)
        info = self.reg(tk.Frame(row), bg="hover")
        info.pack(side="left", fill="x", expand=True)
        self.reg(tk.Label(info, text=title, anchor="w", font=self.bold(10)),
                 bg="hover", fg="fg").pack(fill="x")
        lbl = self.reg(tk.Label(info, text=value, anchor="w", justify="left", font=(self.ff, 9)),
                       bg="hover", fg="sub")
        lbl.pack(fill="x")
        lbl.btns = btns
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
        self.poll_server()

    def hide_settings(self):
        if not self.settings_open:
            return
        self.settings_open = False
        if self.srv_job:
            self.after_cancel(self.srv_job)
            self.srv_job = None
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

    # ------------------------------------------------------------ servidor
    def poll_server(self):
        """Atualiza a situação do servidor a cada 2 s enquanto a aba está aberta."""
        self.srv_job = None
        if not self.settings_open:
            return
        self.refresh_server()
        self.srv_job = self.after(2000, self.poll_server)

    def refresh_server(self):
        st = servidor.status()
        self.srv_state = st
        if st["running"] and st.get("waiting"):
            self.srv_lbl.config(text="Esperando o Tailscale ficar pronto…")
            self.srv_btn.set("Desligar", "close")
            self.srv_url_lbl.config(text="Aparece aqui quando o servidor estiver ligado.")
        elif st["running"]:
            self.srv_lbl.config(text=f"Ligado (PID {st['pid']}).")
            self.srv_btn.set("Desligar", "close")
            self.srv_url_lbl.config(text=st.get("url") or "—")
        else:
            self.srv_lbl.config(text="Desligado." + (f" {st['error']}" if st.get("error") else ""))
            self.srv_btn.set("Ligar", "play")
            self.srv_url_lbl.config(text="Aparece aqui quando o servidor estiver ligado.")
        try:
            token = servidor.load_conf()["token"]
        except Exception as e:
            token = f"erro: {e}"
        self.srv_tok_lbl.config(text=token if self.srv_show_token else HIDDEN_TOKEN)
        self.refresh_autostart()

    def refresh_autostart(self):
        try:
            on_app = servidor.start_with_app()
        except Exception:
            on_app = False
        self.srv_app_lbl.config(text=(
            "Ativado: ao abrir este app, o servidor liga sozinho (se já não estiver ligado) e "
            "desliga ao fechar o app."
            if on_app else "Desativado: ligue o servidor pelo botão acima."))
        self.srv_app_lbl.btns[0].set(*(("Desativar", "close") if on_app else ("Ativar", "check")))
        on_win = servidor.windows_startup()
        self.srv_win_lbl.config(text=(
            "Ativado: o servidor liga ao entrar no Windows, mesmo sem abrir o app."
            if on_win else "Desativado: o servidor só liga pelo app."))
        self.srv_win_lbl.btns[0].set(*(("Desativar", "close") if on_win else ("Ativar", "check")))
        try:
            up = servidor.upload_folder_setting()
        except Exception:
            up = ""
        self.srv_up_lbl.config(text=(
            f"{up}\nAs músicas adicionadas no celular são copiadas para esta pasta ao sincronizar."
            if up else
            "A pasta da biblioteca: as músicas adicionadas no celular aparecem na Biblioteca "
            "(no fim, sem número) ao sincronizar."))
        reset = self.srv_up_lbl.btns[1]  # "Usar a da biblioteca" só aparece com outra pasta
        if up:
            reset.pack(side="right", padx=(8, 0), before=self.srv_up_lbl.btns[0])
        else:
            reset.pack_forget()

    def choose_upload_folder(self):
        from tkinter import filedialog
        path = filedialog.askdirectory(
            title="Pasta para as músicas vindas do celular", parent=self,
            initialdir=servidor.upload_folder_setting() or self.folder or os.path.expanduser("~"))
        if not path:
            return
        if self.folder and os.path.normcase(os.path.normpath(path)) == os.path.normcase(self.folder):
            path = ""  # a própria pasta da biblioteca: é o padrão
        try:
            servidor.set_upload_folder(path)
        except Exception as e:
            messagebox.showerror("Celular", f"Não foi possível salvar a opção:\n{e}", parent=self)
        self.refresh_autostart()

    def reset_upload_folder(self):
        try:
            servidor.set_upload_folder("")
        except Exception as e:
            messagebox.showerror("Celular", f"Não foi possível salvar a opção:\n{e}", parent=self)
        self.refresh_autostart()

    def toggle_start_with_app(self):
        try:
            servidor.set_start_with_app(not servidor.start_with_app())
        except Exception as e:
            messagebox.showerror("Servidor", f"Não foi possível salvar a opção:\n{e}", parent=self)
        self.refresh_autostart()

    def toggle_windows_startup(self):
        try:
            servidor.set_windows_startup(not servidor.windows_startup())
        except Exception as e:
            messagebox.showerror("Servidor", f"Não foi possível mudar a inicialização:\n{e}",
                                 parent=self)
        self.refresh_autostart()

    def autostart_server(self):
        """Ao abrir o app (numa thread): liga o servidor se a opção estiver ativada."""
        try:
            self.srv_by_app = servidor.autostart()
        except Exception as e:
            print("Não foi possível ligar o servidor do celular:", e)

    def stop_server_on_close(self):
        """Ao fechar o app: desliga o servidor só se ele ligou sozinho ao abrir o app
        (ligado pelo botão ou com o Windows, continua ligado)."""
        if self.srv_by_app and servidor.status()["running"]:
            servidor.stop_process()

    def toggle_server(self):
        self.srv_by_app = False  # ligado/desligado pelo botão: continua ligado ao fechar o app
        if servidor.status()["running"]:
            err = servidor.stop_process()
            if err:
                messagebox.showerror("Servidor", f"Não foi possível desligar:\n{err}", parent=self)
        else:
            self.srv_lbl.config(text="Ligando… (procurando o Tailscale)")
            self.srv_btn.set("Ligando…", "refresh")

            def start():
                try:
                    servidor.load_conf()  # cria a senha antes, para aparecer na hora
                    servidor.start_process()
                except Exception as e:
                    msg = str(e)
                    self.after(0, lambda: messagebox.showerror(
                        "Servidor", f"Não foi possível ligar:\n{msg}", parent=self))
            threading.Thread(target=start, daemon=True).start()
        if self.srv_job:
            self.after_cancel(self.srv_job)
        self.srv_job = self.after(1500, self.poll_server)

    def copy_text(self, text, btn):
        """Copia e mostra "Copiado" no próprio botão por 1,5 s."""
        self.clipboard_clear()
        self.clipboard_append(text)
        btn.set("Copiado", "check")
        self.after(1500, lambda: btn.set("Copiar", "duplicate"))

    def copy_server_url(self):
        url = (getattr(self, "srv_state", None) or {}).get("url")
        if not url:
            messagebox.showinfo("Servidor", "Ligue o servidor primeiro.", parent=self)
            return
        self.copy_text(url, self.srv_url_btn)

    def toggle_token(self):
        self.srv_show_token = not self.srv_show_token
        self.srv_tok_btn.set("Esconder" if self.srv_show_token else "Mostrar", "search")
        self.refresh_server()

    def copy_token(self):
        self.copy_text(servidor.load_conf()["token"], self.srv_tok_copy)

    def show_qr(self):
        """Janela com o QR code (endereço + senha) para o app do celular ler."""
        url = (getattr(self, "srv_state", None) or {}).get("url")
        if not url:
            messagebox.showinfo("Conectar o celular", "Ligue o servidor primeiro.", parent=self)
            return
        try:
            import segno
            qr = segno.make(servidor.connect_uri(url, servidor.load_conf()["token"]), error="m")
        except Exception as e:
            messagebox.showerror("Conectar o celular", f"Não foi possível gerar o QR code:\n{e}",
                                 parent=self)
            return
        old = getattr(self, "qr_win", None)
        if old is not None and old.winfo_exists():
            old.destroy()
        c = self.c
        win = self.qr_win = tk.Toplevel(self)
        win.title("Conectar o celular")
        win.configure(bg=c["panel"])
        win.transient(self)
        win.resizable(False, False)
        # QR preto no branco com margem (sempre, nos dois temas: a câmera precisa do contraste).
        # É uma imagem, então a troca de tema não mexe nas cores.
        rows = [[bool(v) for v in row] for row in qr.matrix]
        border, scale = 4, 7
        size = (len(rows) + 2 * border) * scale
        img = tk.PhotoImage(width=size, height=size)
        img.put("#ffffff", to=(0, 0, size, size))
        for y, row in enumerate(rows):
            for x, dark in enumerate(row):
                if dark:
                    x0, y0 = (x + border) * scale, (y + border) * scale
                    img.put("#000000", to=(x0, y0, x0 + scale, y0 + scale))
        win.qr_img = img  # mantém a referência (senão a imagem some)
        tk.Label(win, text="Leia com o app do celular", font=self.bold(13), bg=c["panel"],
                 fg=c["fg"]).pack(padx=24, pady=(18, 4))
        tk.Label(win, text=url, font=(self.ff, 9), bg=c["panel"], fg=c["sub"]).pack(padx=24)
        tk.Label(win, image=img, bd=0, bg=c["panel"]).pack(padx=24, pady=14)
        tk.Label(win, text="O código contém a senha de acesso: não mostre para outras pessoas.",
                 font=(self.ff, 9), bg=c["panel"], fg=c["sub"], wraplength=size).pack(padx=24)
        self.make_btn(win, "Fechar", win.destroy, icon="close").pack(pady=(10, 18))
        win.bind("<Escape>", lambda e: win.destroy())
        win.update_idletasks()
        x = self.winfo_rootx() + (self.winfo_width() - win.winfo_width()) // 2
        y = self.winfo_rooty() + (self.winfo_height() - win.winfo_height()) // 2
        win.geometry(f"+{max(0, x)}+{max(0, y)}")
        win.focus_set()

    def regenerate_token(self):
        if not messagebox.askyesno(
                "Gerar nova senha", "Gerar uma nova senha de acesso?\n\nO celular vai precisar "
                "entrar de novo, e o servidor será reiniciado se estiver ligado.", parent=self):
            return
        servidor.new_token()
        old = getattr(self, "qr_win", None)
        if old is not None and old.winfo_exists():  # o QR aberto tinha a senha antiga
            old.destroy()
        if servidor.status()["running"]:  # o servidor guarda a senha ao ligar
            servidor.stop_process()
            self.after(800, lambda: servidor.start_process())
        self.refresh_server()
