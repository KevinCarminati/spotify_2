#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Organizador de Músicas + Player com Playlists  (visual estilo Spotify, dark/light)
-------------------------------------------------------------------------------
Instalação:   pip install pygame mutagen
Execução:     python organizador_musicas.py

- Biblioteca: arraste as linhas / use os botões para reordenar. Os números novos
  aparecem na hora; "Aplicar numeração" renomeia TODOS os arquivos de uma vez.
- Playlists: salvas em ~/.organizador_musicas/config.json (os caminhos são
  atualizados automaticamente quando você renumera a biblioteca).
- Botão no topo direito alterna entre modo escuro e claro (lembrado ao reabrir).
- Letras: ícone de balão no player (ou Ctrl+L). A letra fica ao lado da música, com o mesmo
  nome e extensão .lrc, e é renomeada junto com ela.

O código fica no pacote spotify2/ (a janela principal está em spotify2/app/).
"""
from spotify2.app import App
from spotify2.windows import set_app_id


if __name__ == "__main__":
    set_app_id()
    App().mainloop()
