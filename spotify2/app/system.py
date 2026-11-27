"""Atalhos de teclado, foco, teclas de mídia e botões da barra de tarefas."""
import os
import queue
import tkinter as tk
from tkinter import ttk

from ..windows import TaskbarButtons


class SystemMixin:
    """Integração com teclado e sistema operacional."""

    def guarded(self, fn):
        """Atalho que não atrapalha quando você está digitando em uma caixa de texto."""
        def handler(_e=None):
            try:
                w = self.focus_get()
            except Exception:
                w = None
            if isinstance(w, (tk.Entry, tk.Text, ttk.Entry)):
                return None
            fn()
            return "break"
        return handler

    def grab_focus(self):
        try:
            self.focus_force()
            self.tree.focus_set()
        except Exception:
            pass

    def start_media_keys(self):
        """Teclas de mídia (play/pause, próxima, anterior, parar). Funcionam até com a
        janela em segundo plano. Somente no Windows."""
        if os.name != "nt":
            return
        try:
            import ctypes
            import threading
            from ctypes import wintypes
        except Exception:
            return
        actions = {1: ("play", 0xB3), 2: ("next", 0xB0), 3: ("prev", 0xB1), 4: ("stop", 0xB2)}

        def loop():
            user32 = ctypes.windll.user32
            for hid, (_, vk) in actions.items():
                user32.RegisterHotKey(None, hid, 0x4000, vk)  # 0x4000 = MOD_NOREPEAT
            msg = wintypes.MSG()
            while user32.GetMessageW(ctypes.byref(msg), None, 0, 0) > 0:
                if msg.message == 0x0312 and msg.wParam in actions:  # WM_HOTKEY
                    self.media_q.put(actions[msg.wParam][0])

        threading.Thread(target=loop, daemon=True).start()

    def start_taskbar_buttons(self):
        """Anterior / play-pause / próxima na miniatura da barra de tarefas (Windows)."""
        if os.name != "nt":
            return
        try:
            import ctypes
            self.update_idletasks()
            hwnd = ctypes.windll.user32.GetParent(self.winfo_id())
            self.taskbar = TaskbarButtons(hwnd, self.media_q.put)
            # garantia extra, caso a mensagem do Windows chegue antes do esperado
            self.after(1500, lambda: self.media_q.put("tb_init"))
        except Exception as e:
            self.taskbar = None
            print("Botões da barra de tarefas indisponíveis:", e)

    def poll_media(self):
        try:
            while True:
                cmd = self.media_q.get_nowait()
                if cmd == "play":
                    self.toggle_pause()
                elif cmd == "next":
                    self.next_track(auto=False)
                elif cmd == "prev":
                    self.prev_track()
                elif cmd == "stop":
                    self.stop()
                elif cmd == "tb_init" and self.taskbar:
                    self.taskbar.add_buttons(self.state == "playing")
        except queue.Empty:
            pass
        except Exception as e:
            print("Erro nas teclas de mídia:", e)
        self.after(100, self.poll_media)
