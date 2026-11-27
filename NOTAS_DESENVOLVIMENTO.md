# Spotify 2: notas de desenvolvimento

Registro do que foi alterado no projeto e do que falta fazer. Atualize este arquivo a cada mudança.

## O projeto
Player de músicas local (Tkinter + pygame-ce + mutagen) com organização de arquivos por numeração, playlists, favoritas, duplicadas, tema claro/escuro e letras sincronizadas.

- Executar: `.venv\Scripts\python.exe organizador_musicas.py`
- Gerar o .exe: `.venv\Scripts\python.exe -m PyInstaller --noconfirm "Spotify 2.spec"` → `dist\Spotify 2.exe` (arquivo único, ~20 MB; última geração em 18/11/2026, com os ícones novos e a barra responsiva). Os outros dois `.spec` são versões antigas. Todos apontam para `organizador_musicas.py`, que continua sendo o ponto de entrada.
- Configuração do usuário: `~/.organizador_musicas/config.json`
- Não há git no projeto. Recomendado: `git init`.
- `organizador_musicas.py.bak` é o arquivo único original, de antes da divisão. Pode ser apagado quando tudo estiver confirmado.

## Estrutura atual
```
organizador_musicas.py        ponto de entrada (chama set_app_id() e App().mainloop())
spotify2/
├── constants.py              extensões, caminhos do config, paletas, ROOT_DIR
├── utils.py                  norm, fmt_time, mix, hex_rgb, atomic_write
├── track.py                  Track (nome "NNNN - Artista - Título.ext") + safe_rename
├── icons.py                  ícones desenhados em código (app, player, botões e barra lateral: ui_icon)
├── widgets.py                Slider, RoundBtn, IconBtn, PillBtn
├── windows.py                set_app_id + TaskbarButtons (miniatura da barra de tarefas)
├── lrc.py                    formato LRC: lyrics_path, parse, read_text, load, save_text, companion_pairs,
│                             format_lrc, format_time, split_line, header_tag, is_hand_edited
├── lrclib.py                 busca no LRCLIB: search, rank, confident_match, to_lrc
└── app/
    ├── main.py               class App(...mixins..., tk.Tk): __init__, ícone, on_close
    ├── session.py            config.json, restaurar sessão, load_paused
    ├── theme.py              tema, estilos, make_btn/paint_btn, reg(), bold(), retheme_window()
    ├── layout.py             build_ui/sidebar/main/player, cabeçalho
    ├── library.py            pasta, numeração, desfazer renomeação
    ├── views.py              show_view, barra lateral, linhas, busca, durações
    ├── reorder.py            arrastar e soltar, mover (atalhos/menu), ordenar, desfazer
    ├── playlists.py          playlists e favoritas
    ├── editing.py            "Editar nome" (rename_track)
    ├── duplicates.py         busca de duplicadas
    ├── player.py             tocar/pausar/próxima/volume/progresso
    ├── lyrics.py             painel de letras (LyricsMixin)
    ├── karaoke.py            classe Karaoke: destaque/animação/centralização da letra num tk.Text
    ├── lyrics_search.py      janela de busca online + modo automático (LyricsSearchMixin)
    ├── lyrics_editor.py      editor de letra e sincronização (LyricsEditorMixin + classe LyricsEditor)
    └── system.py             atalhos, teclas de mídia, barra de tarefas
```
Padrão do projeto: a `App` é formada por mixins, um por assunto. Funcionalidade nova entra num mixin novo em `spotify2/app/`, que é adicionado às bases da `App` em `main.py`. Widgets temáveis são registrados com `self.reg(widget, bg="chave", fg="chave")` ou `fn=...`, para serem repintados ao trocar o tema.

## Histórico de mudanças

### 1. Divisão do arquivo único (2441 linhas) em pacote
- O código foi recortado automaticamente do original. Conferido: todas as linhas usadas uma vez, mesmos métodos na `App`, nenhum duplicado.
- O `icone.ico` opcional continua sendo procurado na pasta do projeto (`ROOT_DIR`) e na pasta do executável.

### 2. Bugs corrigidos na divisão
- `load_paused` religava o som mesmo com o mudo ativo (ao renomear a música tocando).
- Renomear a playlist que está tocando não atualizava `queue_view`, e o botão verde mostrava ▶ e recomeçava a lista.
- "Aplicar numeração"/"Desfazer" deixavam a fila com caminhos antigos (erro "Não foi possível tocar…" ao apertar "próxima"). Agora `update_playlist_paths` também atualiza `self.queue`.

### 3. Letras, etapa 1: painel + arquivos .lrc
- Botão de letras no player (hoje um ícone de balão, ver seção 9) ou Ctrl+L abre o painel no lugar da lista (`self.main_area`). Trocar de lista na barra lateral fecha o painel.
- A frase atual fica destacada e centralizada, e clicar numa frase faz seek. Letras sem tempos aparecem como texto simples.
- Se nada estiver tocando, o painel mostra a letra da música selecionada.
- **A letra fica ao lado da música**, com o mesmo nome e extensão `.lrc` (decisão do usuário).
- "Aplicar numeração" e "Desfazer" renomeiam os `.lrc` na mesma operação `safe_rename` (`lrc.companion_pairs`). "Editar nome" usa `move_lyrics`, que copia em vez de mover se outro áudio com o mesmo nome base ainda existir.
- "📄 Importar letra…" (hoje "📄 Importar…", ver seção 5) aceita `.lrc` ou `.txt` e salva como `.lrc` ao lado da música. Pergunta antes de substituir. Também serve de "associar letra" após renomear pelo Explorer.
- Segurança: limite de 1 MB, decodificação UTF-8 com alternativa cp1252, remoção de caracteres de controle, gravação sempre em UTF-8.
- `utils.atomic_write` (temporário seguido de `os.replace`) é usado nas letras e no `config.json`.

### 4. Letras, etapa 2: busca online (LRCLIB)
- API: `https://lrclib.net/api/search` (`q` ou `track_name`/`artist_name`). Gratuita, sem chave.
- Modos em `cfg["lyrics_search"]`: `off` (nenhuma requisição, botão some), `manual` (padrão) e `auto`. Seletor "🌐 Busca online: … ▾" no painel.
- Janela "🔍 Buscar letra": busca já preenchida com artista e título, lista de resultados (✓ verde = duração ±2 s igual à do arquivo, que aparece primeiro), prévia da letra, "Usar esta letra" ou duplo clique para salvar.
- Modo automático: disparado em `play_current` e ao abrir o painel numa música sem letra. Só salva se título, artista e duração baterem e houver um único artista (`confident_match`). Nunca sobrescreve. Busca cada música no máximo uma vez por sessão (`self.lyr_auto_state`).
- Segurança: só HTTPS (redirecionamento para HTTP recusado), tempo limite de 8 s, resposta de até 4 MB, campos validados e limpos, só o texto da busca é enviado, User-Agent genérico.
- A rede roda em thread (`run_bg`), e o resultado volta para a thread do Tk por `queue` + `after`.
- Bug corrigido em `lrc.py`: linhas como `[Refrão: Fulano]` eram descartadas como cabeçalho. `META_RE` agora só aceita as tags oficiais (ar, ti, al, au, by, re, ve, tool, lang, length, offset, #).
- O `.lrc` salvo leva um cabeçalho com `[ar:] [ti:] [al:] [length:] [re:Spotify 2 - LRCLIB]`.

### 5. Ajustes pedidos depois da etapa 2
- Painel de letras, cores no estilo karaokê (escolha do usuário depois de comparar com o Spotify, cujo esquema depende do fundo colorido pela capa): já cantadas bem apagadas (`mix(fg, bg, 0.65)`), a atual com contraste máximo (`fg`), as próximas em cinza médio (`sub`). Todas no mesmo tamanho (18): aumentar a frase atual fazia frases longas quebrarem em mais uma linha, o que o usuário não gostou. Troca de frase em ~250 ms com curva ease-out (reage na hora e desacelera; ease-in-out de 400 ms ficou "arrastado"): a nova acende, a anterior apaga (tag `leaving`) e a rolagem até centralizar é animada junto. Saltos (abrir o painel, clicar numa frase, avançar mais de 2 frases) vão direto. Medido: ~58 quadros/s, termina centralizado. Duração em `FADE_MS` no topo de `lyrics.py`.
- Ao redimensionar a janela, a frase atual volta para o centro (`<Configure>` do texto, com espera de 60 ms para não recentralizar a cada pixel).
- Os botões do painel foram para uma linha própria, abaixo do título, para caberem na largura mínima (980 px). Rótulos encurtados: "✎ Editar" e "📄 Importar…".
- Janela "Buscar letra": a barra de baixo ("Cancelar"/"Usar esta letra") é empacotada antes da lista (`side="bottom"`), então não some mais em janelas menores. A prévia da letra passou de fonte 10 para 13.

### 6. Letras, etapa 3: editor e sincronização
- Botão "✎ Editar" no painel abre a janela "Editar letra" (não modal: o player continua utilizável). Só um editor por vez; abrir para outra música pede para salvar o atual.
- **Aba 1, Texto**: colar ou digitar, uma frase por linha. Linha em branco = separação de estrofe (preservada no arquivo), linha só com "♪" = trecho instrumental (frase vazia com tempo). Dá para colar um .lrc inteiro: tempos, `[offset:]` e cabeçalhos são aproveitados.
- Ao voltar da aba Texto, as frases que não mudaram (ou só tiveram o texto corrigido no mesmo lugar) mantêm o tempo (`keep_times`, via `difflib`).
- **Aba 2, Sincronizar** ("toque para marcar"): Espaço/Enter grava `current_pos()` na frase selecionada e passa para a próxima. Se a música não estiver tocando, o primeiro toque começa a tocá-la (um pouco antes da última frase já marcada) sem marcar; se estiver pausada, só retoma.
- Atalhos da aba 2: Backspace desfaz a última marcação, ↑↓ escolhem a frase, −/+ ajustam ±0,1 s, Delete apaga o tempo, P toca/pausa, ←/→ voltam/avançam 5 s, duplo clique (ou "▶ Ouvir daqui") toca a partir de 1,5 s antes da frase. As teclas ficam no Toplevel e devolvem "break", para o Espaço não chegar ao `bind_all` de pausar; dentro da caixa de texto elas digitam normalmente.
- "Texto da frase": edita a frase selecionada (Enter aplica, Esc desfaz).
- "Atraso geral" em passos de 0,1 s: positivo = a letra aparece depois. Vira `[offset:]` com sinal invertido (no LRC, offset positivo = antes). Os toques gravam o tempo bruto; o atraso é aplicado por cima.
- A frase que está tocando fica verde na lista; frases sem tempo ficam em cinza com "—".
- Salvar (ou Ctrl+S) grava com `lrc.save_text` (atômico). Se houver frases sem tempo numa letra parcialmente marcada, avisa que elas ficam de fora. Se nenhuma tiver tempo, grava texto simples. Cabeçalhos existentes são mantidos e `[re:]` vira `Spotify 2 - editor` (marca de letra editada à mão).
- "Exportar .lrc…" grava o mesmo texto em qualquer lugar (`atomic_write`). Exportar para o próprio .lrc da música conta como salvar.
- Fechar com alterações pergunta se quer salvar. Se a música foi renomeada/apagada com o editor aberto, "Salvar" recusa e sugere exportar.
- Novos no mixin: `open_lyrics_editor`, `seek_seconds(sec)` e `editor_play(path, start)` (toca a música dentro da fila atual ou da lista aberta; se não estiver em nenhuma, toca só ela, com `queue_view = None`).
- Novos em `lrc.py`: `format_lrc(rows, offset, headers)`, `format_time`, `split_line`, `header_tag`, `clean_tag`.
- Os textos de ajuda do editor quebram linha conforme a largura da janela (`wrap()` em `lyrics_editor.py`).
- Testado com o app rodando (perfil temporário, .wav silencioso): marcar, desfazer, ajuste fino, atraso, editar frase, Espaço dentro da caixa de texto, salvar, reabrir no painel, preservação de tempos ao editar o texto, tamanhos mínimos das janelas.

### 7. Pendências resolvidas (itens 1 a 3 combinados com o usuário)
- **Duplicadas pela duração**: a leitura das durações fica em `try/finally`. Um erro no meio mostra a mensagem e o cursor sempre volta ao normal (antes ficava preso em "watch").
- **Aviso ao substituir letra editada à mão**: `LyricsMixin.confirm_replace_lyrics(target, title, question, parent)` é usado pela janela de busca e pelo "📄 Importar…". Se a letra atual tiver `[re:Spotify 2 - editor]` (`lrc.is_hand_edited`), o aviso diz que o texto e os tempos feitos no editor serão perdidos, com ícone de alerta e "Não" já selecionado. Letras sem essa marca continuam com a pergunta simples de antes. `EDITOR_TAG` foi para `lrc.py`.
- **Janelas avulsas acompanham o tema**: `apply_theme` chama `retheme_window` para cada `Toplevel` aberto. Cada cor de widget (e de tags de `Text`/`Treeview`) que for da paleta antiga vira a cor da mesma chave na paleta nova. As chaves `side`, `hdr`, `changed` e `track` ficam de fora: `side` escuro é `#000000`, igual ao texto fixo dos botões verdes. Conferido que as paletas não têm cores ambíguas. Vale para a busca, o editor e qualquer janela nova. O editor usa `self.app.c` ao repintar as abas.

### 8. Nitidez do texto e contraste do verde
- Investigado: a tela do usuário está em 100% (96 DPI) e o ClearType está ligado, então não é escala do Windows. O que parecia "serrilhado" era o negrito pesado da Segoe UI em tamanhos pequenos.
- `ThemeMixin.bold(size)`: até o tamanho 12 usa a família "Segoe UI Semibold" (`self.ffb`, definido em `main.py` se a fonte existir); acima disso, Segoe UI em negrito (títulos e letras continuam como antes). Todos os `(ff, N, "bold")` pequenos passaram a usar `bold()`. As versões "Segoe UI Variable" foram testadas e descartadas: o Tk não aplica o semibold delas (sai fino).
- Lista de músicas (e lista da busca de letras): primeiro foi para 11 normal; o usuário achou grande demais, e ficou em 10 semibold (`self.bold(10)`).
- Nova cor de paleta `accent_text` (verde usado como texto): igual ao `accent` no escuro e `#117a37` no claro (contraste 5,4:1; o `#1db954` no branco tinha 2,3:1). Usada em: música tocando na lista, logo "Spotify 2", ícones ativos (letras, aleatório, repetir), "Editar nome", frase atual do editor, ✓ da busca. Botões verdes continuam com `accent`.
- `retheme_window` diferencia opções de texto (`FG_OPTS`, vão para `accent_text`) de fundos/bordas (vão para `accent`), porque no tema escuro as duas cores são iguais.
- Bug corrigido: com a janela em 1180 px, a coluna "Nº ATUAL" ficava cortada (larguras iniciais somavam 905 px numa lista de 852). Título/Artista agora começam com 220/150 (mínimo 120/100) e se esticam; conferido em 980, 1180 e 1600 px.

### 9. Ícones de letras e volume
- Os emojis 🎤 e 🔊/🔉/🔇 do player viraram ícones desenhados em `icons.py` (mesmo rasterizador e estilo de aleatório/repetir): `lyrics`, `vol0` (mudo, com ✕), `vol1` (uma onda, volume < 50%) e `vol2` (duas ondas). `_Raster.arc()` foi adicionado para as ondas e os cantos do balão.
- Ícone de letras: um microfone foi testado e o usuário achou pouco intuitivo; linhas + nota foram descartadas por parecerem "playlist/fila". Ficou um balão de fala com uma nota dentro (convenção do Apple Music).
- `lyr_btn` e `vol_btn` agora são `IconBtn` (28 px), com 4 px entre eles (antes eram rótulos com padx 6 + 6 + 6). O ícone de letras ativo (painel aberto) fica verde com o ponto embaixo, como aleatório/repetir. `update_volume_ui` troca `vol_btn.name` e redesenha.
- `make_btn(kind="icon")` continua existindo: ainda é usado no "✕" que limpa a busca.

### 10. Barra de título escura nas janelas avulsas
- `set_titlebar(win=None)` agora aceita qualquer janela. Em `main.py`, `bind_class("Toplevel", "<Map>", ...)` aplica a barra de título do tema em toda janela avulsa quando ela aparece (busca, editor, "Editar nome" e futuras), e `apply_theme` atualiza as que estiverem abertas.
- Conferido lendo o atributo direto no Windows (`DwmGetWindowAttribute`, atributo 20): escuro no tema escuro, claro no claro, inclusive trocando o tema com o editor aberto.

### 11. Ícones desenhados nos botões, na barra lateral e na busca de letras
- Os símbolos de texto/emoji (⬆ ⬇ ⤒ ⤓ ↶ ＋ ⧉ − ✎ ✕ 📂 ✔ ↩ ⟳ 🔍 📄 🌐 ☀ ☾ ☰ ♥ ♪ ▾ ✓ ⏱) viraram ícones desenhados em `icons.py` (`_draw_ui` + `ui_icon(name, color, size=16, gap=0)`), com o mesmo rasterizador dos ícones do player. Grade de 16 unidades, traço de 1,6 px alinhado à grade para sair nítido.
- Ícones: plus, minus, close, check, caret, up, down, top, bottom, moveto, undo, refresh, playlist_add, duplicate, search, edit, file, globe, sun, moon, library, heart, note, folder, trash, clock. Para conferir: gerar uma folha ampliada a partir de `icons._ui_alpha(nome, 16, 0)`.
- `gap` deixa uma faixa transparente à direita do ícone (para `compound="left"` em `tk.Label`, que não tem espaçamento próprio). `_compose` ganhou o parâmetro `width`.
- Novo widget `PillBtn` (`widgets.py`): Frame com rótulos de ícone, texto e setinha de menu (`caret=True`). `make_btn(..., icon=, caret=)` agora cria um `PillBtn`; para trocar o texto use `.set(text, icon)` (não `.config(text=)`). Sem texto vira botão só de ícone com a mesma altura dos outros.
- Logo da barra lateral: o próprio ícone do app (disco verde com equalizador) ao lado de "Spotify 2".
- Janela "Buscar letra": o botão "Buscar" é um `PillBtn` (o `tk.Button` do Windows afastava o ícone do texto); o ✓ fica na coluna `#0` do Treeview (única que aceita imagem); a prévia mostra um relógio antes de "SINCRONIZADA". `lrclib.Result.kind` não tem mais o "⏱".
- Barra de ações com padx 11 (antes 14).
- **Barra de ações responsiva** (`fit_actions` em `layout.py`): a cada `<Configure>` da barra e a cada troca de lista (`show_view`), todos os botões voltam a ter texto e, enquanto `winfo_reqwidth()` passar da largura, perdem o texto em pares, na ordem de `SHRINK_ORDER` (Playlist/Duplicadas, Topo/Fim, Renomear/Excluir, Remover/Arquivos, Mover para…). Sem texto, o `PillBtn` mostra a dica `tooltip` após 450 ms com o mouse em cima (↑, ↓ e desfazer sempre têm dica). Conferido em 980, 1275 e 1600 px dentro de uma playlist: nada fica cortado.
- Ainda com símbolos de texto: menus de contexto, botões do editor de letra e "▲/▼" de ordenação.

### 12. Arrastar para reordenar (27/11/2026)
- Saíram da barra de ações os 5 botões de mover (↑, ↓, Topo, Fim, Mover para…). Fica só o ↶ (desfazer). `SHRINK_ORDER` perdeu os pares deles.
- Continuam: Alt+↑/↓ (`move_block`) e, no menu do botão direito, "Mover para o topo", "Mover para o fim" e "Mover para posição…" (úteis em listas longas).
- Arrastar (`reorder.py`): vira arrasto depois de 5 px (`DRAG_START_PX`); abaixo disso é clique (o clique no ▶ da coluna 1 continua tocando). As linhas trocam de lugar ao vivo (`detach` + `move` só das arrastadas, ao passar da metade da linha vizinha); `self.items` só muda ao soltar, com `push_undo` (Ctrl+Z desfaz).
- Arrasta a seleção inteira: apertar numa música de uma seleção múltipla devolve "break" para o Treeview não desfazer a seleção; se não arrastar, vira seleção única ao soltar. Com Ctrl/Shift não arrasta.
- Etiqueta "fantasma" (Toplevel sem borda, alpha 0,92) com nota + "Título — Artista" ou "N músicas" segue o cursor. Cursor "fleur".
- Rolagem automática a 36 px das bordas (`SCROLL_EDGE`), a cada 55 ms, 1/2/4 linhas conforme a distância (fora da lista = mais rápido).
- Esc cancela e devolve a ordem original. Bloqueado com busca ativa (`reorder_blocked`).
- Ao soltar, a seleção pisca em verde e volta à cor normal em 450 ms com ease-out (`flash_selection` anima o `style.map` de "selected" do `Spot.Treeview`). A posição da rolagem é mantida.
- Animação pixel a pixel (linhas deslizando) foi descartada: exigiria trocar o Treeview por uma lista própria em Canvas (virtualização, seleção, colunas, ordenação, tema), muito trabalho para pouco ganho.
- Testado com eventos simulados (perfil temporário, 40 .wav): arrastar 1 música, cancelar com Esc, arrastar 2 selecionadas, clique simples numa seleção múltipla, rolagem automática até o fim e desfazer. Falta testar com o mouse de verdade.

### 13. Prévia da busca de letras acompanha a música (27/11/2026)
- A lógica de karaokê do painel (cores, transição de 250 ms, centralização, recentralizar ao redimensionar) saiu de `lyrics.py` para a classe `Karaoke` em `app/karaoke.py`, usada pelo painel e pela prévia da janela "Buscar letra". API: `show(lyrics, msg)`, `update(pos ou None)`, `line_at(evento)`, `line_start(i)`, `redraw()`, `paint()`, `stop()`. `FADE_MS` agora fica em `karaoke.py`.
- Na janela "Buscar letra", a prévia usa o mesmo estilo do painel (negrito, cantadas apagadas, atual em destaque, próximas em cinza), em tamanho 14 (o painel usa 18) por ser mais estreita. Se a música da busca estiver tocando, a letra do resultado selecionado acompanha (verificação a cada 100 ms), o que ajuda a escolher o resultado com o tempo certo.
- Clicar numa frase da prévia toca a música a partir dela (`editor_play`, ou `seek_seconds` se já estiver tocando). Dica "Clique numa frase para ouvir a partir dela." embaixo, só em letras sincronizadas.
- O cabeçalho "SINCRONIZADA • álbum" virou um Label acima do texto (antes era a primeira linha do Text), para as linhas do Text baterem com as frases.
- A prévia é empacotada antes da lista (`before=tree`), para a lista é que encolher; janela aumentou para 1100×580 e a coluna Título para 200.
- `lyrics_playing(target=None)` aceita uma música específica.
- Testado (perfil temporário, busca simulada): clique na frase 3 tocou de 4,0 s, destaque avançou para as frases 4 e 5 nos tempos certos; painel principal continua acompanhando, clique pula e troca de tema funciona.

### 14. Editor de letra redesenhado (27/11/2026)
Pedido do usuário: a tela estava confusa. A lógica de dados (texto ↔ frases, `keep_times`, salvar/exportar/fechar) não mudou; a interface do `LyricsEditor` foi refeita. Algumas descrições da seção 6 ficaram desatualizadas, e esta seção vale no lugar delas.
- **Passos:** as abas viraram "1. Escrever letra" e "2. Marcar tempos". O contador "N de M frases marcadas" aparece à direita no passo 2 e fica verde quando todas estão marcadas.
- **Mini player:** tocar/pausar (ícone), "5 s" para voltar/avançar e uma barra de progresso clicável (`Slider`). Com a música parada, clicar na barra toca a partir daquele ponto.
- **Lista no estilo karaokê:** enquanto toca, as frases já cantadas ficam apagadas e a atual fica verde. No nº da frase, ● marca a frase escolhida (a próxima a marcar) e ▶ aparece ao passar o mouse. **Clicar no nº toca exatamente do tempo da frase:** "Ouvir daqui" não volta mais 1,5 s. O `PREROLL` continua só em "começar a marcar" com a música parada.
- **Ações na própria linha:** a frase escolhida mostra à direita −0,1 s, +0,1 s, apagar tempo (✕) e editar (lápis). Os três primeiros só aparecem em frases com tempo. A barra é um Frame com `place` sobre o Treeview, reposicionado ao selecionar, rolar e redimensionar. O botão direito tem as mesmas ações.
- **Editar texto:** duplo clique na frase (ou F2) abre uma caixa sobre a linha. Enter ou sair da caixa confirma, Esc cancela. A caixa "Texto da frase" de baixo saiu.
- **Botão principal grande:** "Tocar e começar a marcar" com a música parada, "Continuar e marcar" pausada e `Marcar "texto da frase"` tocando (texto cortado em 48 caracteres).
- **Atalhos:** embaixo ficam só "Espaço marca a frase · Backspace desfaz · ver todos os atalhos". O link abre uma janela com a lista (`SHORTCUTS`). Novos atalhos: F2 (editar texto) e ↑↓ mesmo com o foco fora da lista.
- **"Atraso geral" virou "Adiantar/atrasar a letra":** um botão no rodapé (só no passo 2) que mostra "Letra inteira: +0,3 s" quando o valor não é zero. Ele abre uma janelinha com explicação, "Mostrar antes", "Mostrar depois" e "Zerar". O sinal continua o mesmo de antes (positivo = a letra aparece depois).
- **Rodapé:** "⋯" (menu com "Exportar .lrc…"), Fechar e Salvar (verde). As mensagens de status ficam à esquerda.
- **Visual:** todos os botões viraram `PillBtn` com ícones desenhados. Ícones novos em `icons.py`: play, pause, rewind, forward e more.
- **Tema:** `retheme_window` agora redesenha `PillBtn`/`Slider`/`IconBtn` das janelas avulsas no fim da troca de cores (antes os ícones ficavam com a cor do tema antigo). O editor recolore as cores de karaokê da lista quando percebe que o tema mudou (`tick`).
- **Testado** (perfil temporário, .wav de 90 s, .lrc com 3 frases marcadas e 12 sem tempo): ouvir a frase 2 começou em 4,01 s, o destaque acompanhou, marcar avançou para a próxima, edição na linha, ±0,1 s, adiantar/atrasar (+0,3 s gravou offset −0,3), janela de atalhos, tema claro com o editor aberto e passo 1. Falta testar com mouse e teclado de verdade.

## Próximos passos

### Ideias futuras
- **Versão mobile com sincronização com o PC** (pedido do usuário em 18/11/2026): ter o app no celular e ouvir as músicas que estão no PC, sem precisar baixá-las no celular. Ainda não planejado. Pontos a decidir quando for começar:
  - Como o celular acessa as músicas: o PC funcionando como servidor (streaming pela rede de casa e, talvez, fora dela) ou cópia temporária/cache no celular.
  - O que sincronizar além do áudio: playlists, favoritas, ordem/numeração, letras (.lrc) e a sessão (música e tempo onde parou).
  - Tecnologia do app mobile (o Tkinter não roda em celular): por exemplo Flutter, React Native ou Kivy/BeeWare, que reaproveitam Python.
  - Segurança: autenticação entre celular e PC e acesso só pela rede local, a menos que o usuário queira acesso de fora.

### Combinado para depois
- **Trocar o nome do app** (pedido do usuário em 27/11/2026): "Spotify 2" fica muito na cara. Manter a mesma estética e o mesmo logo (disco verde com equalizador). **O nome ainda não foi escolhido.** Já foram sugeridos e **recusados**: Refrão, Pulso, Sintonia, Faixa, Onda, Acorde, Batida, Cadência e Vitrola; não repetir. Onde mudar:
  - `APP_NAME` em `constants.py` (janela, barra lateral, títulos) e a docstring de `spotify2/__init__.py`.
  - `Spotify 2.spec`: `name=` (nome do .exe) e `icon=['spotify2.ico']`. Dá para renomear o .spec e o .ico também; os .spec antigos podem ser apagados.
  - `windows.py`: `SetCurrentProcessExplicitAppUserModelID("Spotify2.Player")`. Ao mudar, o Windows trata como app novo (quem fixou na barra de tarefas precisa fixar de novo).
  - `lrclib.py`: `USER_AGENT` e `[re:Spotify 2 - LRCLIB]`.
  - `lrc.py`: `EDITOR_TAG = "Spotify 2 - editor"`. **Manter compatibilidade:** `is_hand_edited` deve reconhecer também a marca antiga, para continuar avisando antes de substituir letras já editadas.
  - Não muda: `~/.organizador_musicas` (config, playlists) e as letras. A pasta `spotify2/` e a do projeto podem ficar com o nome antigo (internas); renomear só se o usuário quiser.
- `git init` e remover os `.spec` antigos e o `organizador_musicas.py.bak`.

### Pendências menores
- Conferir com cliques reais as janelas de escolher arquivo e de confirmação, incluindo "Salvar alterações?" e "Exportar" do editor (nos testes foram simuladas).

## Como testar sem mexer nos dados do usuário
Rodar o app com o perfil apontando para uma pasta temporária (o config vai para `<pasta>/.organizador_musicas/`):
```
USERPROFILE=<pasta_temp> HOME=<pasta_temp> .venv/Scripts/python.exe -c "import organizador_musicas as m; app = m.App(); ...; app.mainloop()"
```
- Gerar `.wav` silenciosos com o módulo `wave` para ter músicas de teste.
- Pré-criar `config.json` com `{"folder": "<pasta das músicas>"}` para não abrir o diálogo de pasta.
- Agendar passos com `app.after(...)` e fechar com `app.on_close`.
- Diálogos podem ser simulados trocando, por exemplo, `spotify2.app.library.messagebox.askyesno` por `lambda *a, **k: True`.
- Para conferir visualmente: capturar a tela com PowerShell (`System.Drawing`, `Graphics.CopyFromScreen`) a partir de `app.winfo_rootx()/rooty()`. Para comparar nitidez de fonte ou ícones, ampliar 2x com `InterpolationMode NearestNeighbor`. O PIL não está instalado no `.venv`.
