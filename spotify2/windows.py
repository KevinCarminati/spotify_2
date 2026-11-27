"""Integração com o Windows: AppUserModelID e botões da miniatura da barra de tarefas."""
import os


def set_app_id():
    """Faz o Windows tratar o programa como um app próprio na barra de tarefas
    (assim o ícone e o agrupamento ficam corretos)."""
    if os.name != "nt":
        return
    try:
        import ctypes
        ctypes.windll.shell32.SetCurrentProcessExplicitAppUserModelID("Spotify2.Player")
    except Exception:
        pass


class TaskbarButtons:
    """Botões Anterior / Play-Pause / Próxima na miniatura da barra de tarefas (Windows).
    Usa a interface COM ITaskbarList3 via ctypes, sem dependências extras."""
    ID_PREV, ID_PLAY, ID_NEXT = 5001, 5002, 5003

    def __init__(self, hwnd, push):
        import ctypes
        from ctypes import wintypes
        self.ct, self.wt = ctypes, wintypes
        self.hwnd, self.push = hwnd, push
        self.done = False
        self.obj = None
        self.icons = {}
        self.user32 = user32 = ctypes.WinDLL("user32")
        self.gdi32 = ctypes.WinDLL("gdi32")
        self.ole32 = ctypes.WinDLL("ole32")

        class THUMBBUTTON(ctypes.Structure):
            _fields_ = [("dwMask", wintypes.DWORD), ("iId", wintypes.UINT),
                        ("iBitmap", wintypes.UINT), ("hIcon", wintypes.HICON),
                        ("szTip", wintypes.WCHAR * 260), ("dwFlags", wintypes.DWORD)]
        self.THUMBBUTTON = THUMBBUTTON

        user32.RegisterWindowMessageW.argtypes = [wintypes.LPCWSTR]
        user32.RegisterWindowMessageW.restype = wintypes.UINT
        self.msg_created = user32.RegisterWindowMessageW("TaskbarButtonCreated")
        try:  # deixa a mensagem passar mesmo se o app estiver como administrador
            user32.ChangeWindowMessageFilterEx.argtypes = [
                wintypes.HWND, wintypes.UINT, wintypes.DWORD, ctypes.c_void_p]
            user32.ChangeWindowMessageFilterEx(hwnd, self.msg_created, 1, None)
        except Exception:
            pass

        proto = ctypes.WINFUNCTYPE(ctypes.c_ssize_t, wintypes.HWND, wintypes.UINT,
                                   wintypes.WPARAM, wintypes.LPARAM)
        user32.CallWindowProcW.restype = ctypes.c_ssize_t
        user32.CallWindowProcW.argtypes = [ctypes.c_void_p, wintypes.HWND, wintypes.UINT,
                                           wintypes.WPARAM, wintypes.LPARAM]
        self._setter = getattr(user32, "SetWindowLongPtrW", None) or user32.SetWindowLongW
        self._setter.restype = ctypes.c_void_p
        self._setter.argtypes = [wintypes.HWND, ctypes.c_int, ctypes.c_void_p]
        commands = {self.ID_PREV: "prev", self.ID_PLAY: "play", self.ID_NEXT: "next"}

        def proc(h, msg, wparam, lparam):
            try:
                if msg == self.msg_created:
                    self.push("tb_init")
                elif msg == 0x0111 and (wparam >> 16) == 0x1800:  # WM_COMMAND + THBN_CLICKED
                    cmd = commands.get(wparam & 0xFFFF)
                    if cmd:
                        self.push(cmd)
                        return 0
            except Exception:
                pass
            return user32.CallWindowProcW(self._old, h, msg, wparam, lparam)

        self._proc = proto(proc)  # precisa ficar guardado para não ser coletado
        self._old = self._setter(hwnd, -4, ctypes.cast(self._proc, ctypes.c_void_p))  # GWLP_WNDPROC
        if not self._old:
            raise OSError("não foi possível instalar o tratador de mensagens da janela")

    def release(self):
        try:
            self._setter(self.hwnd, -4, self._old)
        except Exception:
            pass

    # --- COM -----------------------------------------------------------------
    def _method(self, index, *argtypes):
        ct = self.ct
        proto = ct.WINFUNCTYPE(ct.c_long, ct.c_void_p, *argtypes)
        return proto(self.vt[index])

    def _create_com(self):
        import uuid
        ct, wt = self.ct, self.wt

        class GUID(ct.Structure):
            _fields_ = [("Data1", wt.DWORD), ("Data2", wt.WORD), ("Data3", wt.WORD),
                        ("Data4", ct.c_ubyte * 8)]

        def guid(text):
            return GUID.from_buffer_copy(uuid.UUID(text).bytes_le)

        ole = self.ole32
        ole.CoInitialize(None)
        ole.CoCreateInstance.restype = ct.c_long
        ole.CoCreateInstance.argtypes = [ct.POINTER(GUID), ct.c_void_p, wt.DWORD,
                                         ct.POINTER(GUID), ct.POINTER(ct.c_void_p)]
        clsid = guid("56FDF344-FD6D-11d0-958A-006097C9A090")  # CLSID_TaskbarList
        iid = guid("EA1AFB91-9E28-4B86-90E9-9E9F8A5EEFAF")    # IID_ITaskbarList3
        ptr = ct.c_void_p()
        hr = ole.CoCreateInstance(ct.byref(clsid), None, 1, ct.byref(iid), ct.byref(ptr))
        if hr < 0 or not ptr.value:
            raise OSError(f"CoCreateInstance falhou (0x{hr & 0xFFFFFFFF:08X})")
        self.obj = ptr
        vt_addr = ct.cast(ptr, ct.POINTER(ct.c_void_p))[0]
        self.vt = ct.cast(vt_addr, ct.POINTER(ct.c_void_p))
        hr = self._method(3)(self.obj)  # HrInit
        if hr < 0:
            raise OSError(f"HrInit falhou (0x{hr & 0xFFFFFFFF:08X})")

    # --- ícones desenhados em código (branco com contorno escuro) -----------------
    def _icon(self, name):
        ct, wt = self.ct, self.wt
        S = 32

        def bar(x, y, xa, xb):
            return xa <= x <= xb and 6 <= y <= 25

        def tri_right(x, y, x0, x1):  # base em x0, ponta em x1
            return x0 <= x <= x1 and abs(y - 15.5) <= 10 * (x1 - x) / (x1 - x0)

        def tri_left(x, y, x0, x1):   # ponta em x0, base em x1
            return x0 <= x <= x1 and abs(y - 15.5) <= 10 * (x - x0) / (x1 - x0)

        shapes = {
            "play": lambda x, y: tri_right(x, y, 10, 26),
            "pause": lambda x, y: bar(x, y, 9, 14) or bar(x, y, 18, 23),
            "prev": lambda x, y: bar(x, y, 7, 10) or tri_left(x, y, 12, 26),
            "next": lambda x, y: bar(x, y, 21, 24) or tri_right(x, y, 5, 19),
        }
        f = shapes[name]
        inside = [[bool(f(x, y)) for x in range(S)] for y in range(S)]
        buf = bytearray(S * S * 4)  # pixels BGRA
        for y in range(S):
            for x in range(S):
                if inside[y][x]:
                    px = b"\xff\xff\xff\xff"
                elif any(0 <= y + dy < S and 0 <= x + dx < S and inside[y + dy][x + dx]
                         for dy in (-1, 0, 1) for dx in (-1, 0, 1)):
                    px = b"\x28\x28\x28\xff"
                else:
                    continue
                i = (y * S + x) * 4
                buf[i:i + 4] = px

        gdi, user = self.gdi32, self.user32
        gdi.CreateBitmap.restype = wt.HBITMAP
        gdi.CreateBitmap.argtypes = [ct.c_int, ct.c_int, wt.UINT, wt.UINT, ct.c_char_p]
        gdi.DeleteObject.argtypes = [wt.HGDIOBJ]
        color = gdi.CreateBitmap(S, S, 1, 32, bytes(buf))
        mask = gdi.CreateBitmap(S, S, 1, 1, bytes(S * S // 8))

        class ICONINFO(ct.Structure):
            _fields_ = [("fIcon", wt.BOOL), ("xHotspot", wt.DWORD), ("yHotspot", wt.DWORD),
                        ("hbmMask", wt.HBITMAP), ("hbmColor", wt.HBITMAP)]

        user.CreateIconIndirect.restype = wt.HICON
        user.CreateIconIndirect.argtypes = [ct.POINTER(ICONINFO)]
        hicon = user.CreateIconIndirect(ct.byref(ICONINFO(True, 0, 0, mask, color)))
        gdi.DeleteObject(color)
        gdi.DeleteObject(mask)
        if not hicon:
            raise OSError("não foi possível criar o ícone")
        return hicon

    def _btn(self, bid, icon, tip):
        b = self.THUMBBUTTON()
        b.dwMask = 0x2 | 0x4 | 0x8  # ícone | dica | flags
        b.iId = bid
        b.hIcon = self.icons[icon]
        b.szTip = tip
        b.dwFlags = 0
        return b

    def _play_btn(self, playing):
        return self._btn(self.ID_PLAY, "pause" if playing else "play",
                         "Pausar" if playing else "Reproduzir")

    # --- uso ------------------------------------------------------------------------
    def add_buttons(self, playing):
        if self.done:
            return
        ct, wt = self.ct, self.wt
        try:
            if self.obj is None:
                self._create_com()
            for key in ("prev", "play", "pause", "next"):
                if key not in self.icons:
                    self.icons[key] = self._icon(key)
            arr = (self.THUMBBUTTON * 3)(self._btn(self.ID_PREV, "prev", "Anterior"),
                                         self._play_btn(playing),
                                         self._btn(self.ID_NEXT, "next", "Próxima"))
            add = self._method(15, wt.HWND, wt.UINT, ct.POINTER(self.THUMBBUTTON))
            self.done = add(self.obj, self.hwnd, 3, arr) >= 0  # ThumbBarAddButtons
        except Exception as e:
            print("Botões da miniatura da barra de tarefas indisponíveis:", e)

    def update_play(self, playing):
        if not self.done:
            return
        ct, wt = self.ct, self.wt
        try:
            arr = (self.THUMBBUTTON * 1)(self._play_btn(playing))
            upd = self._method(16, wt.HWND, wt.UINT, ct.POINTER(self.THUMBBUTTON))
            upd(self.obj, self.hwnd, 1, arr)  # ThumbBarUpdateButtons
        except Exception:
            pass
