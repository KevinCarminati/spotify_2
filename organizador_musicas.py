#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Organizador de Músicas + Player com Playlists  (visual estilo Spotify, dark/light)
-------------------------------------------------------------------------------
Instalação:   pip install -r requirements.txt
Execução:     python organizador_musicas.py

- Biblioteca: arraste as linhas / use os botões para reordenar. Os números novos
  aparecem na hora; "Aplicar numeração" renomeia TODOS os arquivos de uma vez.
- Playlists, favoritas e sessão: salvas em ~/.organizador_musicas/biblioteca.db, com um ID
  fixo por música (renomear ou mover o arquivo não tira a música das playlists).
- Servidor do celular:  python organizador_musicas.py --servidor  (ou pelas Configurações).
- Botão no topo direito alterna entre modo escuro e claro (lembrado ao reabrir).
- Letras: ícone de balão no player (ou Ctrl+L). A letra fica ao lado da música, com o mesmo
  nome e extensão .lrc, e é renomeada junto com ela.

O código fica no pacote spotify2/ (a janela principal está em spotify2/app/).
"""
import sys


if __name__ == "__main__":
    if "--servidor" in sys.argv:  # servidor do celular, sem janela (ver spotify2/servidor.py)
        from spotify2.servidor import main
        sys.exit(main(sys.argv[1:]))
    from spotify2.app import App
    from spotify2.windows import set_app_id
    set_app_id()
    App().mainloop()
