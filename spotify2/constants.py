"""Constantes do app: extensões, caminhos de configuração e paletas de cores."""
import os
import re

# pasta do projeto (onde fica o organizador_musicas.py)
ROOT_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

AUDIO_EXTS = {".mp3", ".wav", ".ogg", ".flac"}
PREFIX_RE = re.compile(r"^\s*(\d+)\s*-\s*(.*)$")
CONFIG_DIR = os.path.join(os.path.expanduser("~"), ".organizador_musicas")
CONFIG_FILE = os.path.join(CONFIG_DIR, "config.json")
LIBRARY = "__biblioteca__"
FAVORITES = "__favoritas__"
DUPLICATES = "__duplicadas__"
APP_NAME = "Spotify 2"

PALETTES = {
    "dark": dict(
        side="#000000", panel="#121212", bg="#121212",
        pill="#2a2a2a", pill_h="#3a3a3a", hover="#1f1f1f", sel="#2f2f2f",
        fg="#ffffff", sub="#b3b3b3", accent="#1db954", accent_h="#1ed760",
        accent_text="#1db954",  # verde usado como cor de texto
        track="#4d4d4d", hdr="#1f4d34", changed="#f5c542",
    ),
    "light": dict(
        side="#e6e6e6", panel="#ffffff", bg="#ffffff",
        pill="#ececec", pill_h="#dcdcdc", hover="#f4f4f4", sel="#e3e3e3",
        fg="#121212", sub="#6a6a6a", accent="#1db954", accent_h="#18a34a",
        accent_text="#117a37",  # o verde normal some no branco (contraste 2,3:1); este tem 5,4:1
        track="#cfcfcf", hdr="#b7e8cb", changed="#b7791f",
    ),
}
