# Funcionalidades do aplicativo

Inventário do que o app faz hoje (27/12/2026), levantado do código e das notas de desenvolvimento.
Serve de lista de conferência para a nova interface: nada daqui pode sumir sem ser uma decisão.
A escolha da tecnologia está em [DECISAO_FRONTEND.md](DECISAO_FRONTEND.md).

**Coluna "Na nova interface"**
- **Manter**: mesmo comportamento, só muda o visual.
- **Melhorar**: continua existindo, com a mudança indicada (são propostas, ainda não decididas).

## Visão geral

| Parte | O que é | Onde está |
|---|---|---|
| App do PC | Player e organizador de arquivos, em Tkinter | `spotify2/app/` |
| Núcleo | Banco, letras, tradução, LRCLIB, nomes de arquivo. Sem interface | `spotify2/*.py` |
| Servidor | API HTTP para o celular, em FastAPI | `spotify2/servidor.py` |
| App do celular | Android, em Flutter | `celular/` |

Formatos de áudio: MP3, WAV, OGG e FLAC. O app não baixa músicas: ele toca e organiza arquivos que já estão no PC.

---

## 1. Biblioteca e arquivos (PC)

| ID | Funcionalidade | Na nova interface |
|---|---|---|
| BIB-01 | Escolher a pasta das músicas. Lê só a pasta, sem as subpastas | Melhorar: aceitar subpastas e mais de uma pasta |
| BIB-02 | Artista e título vêm do nome do arquivo (`0001 - Artista - Título.mp3`), não das tags | Melhorar: usar também as tags (álbum, ano) |
| BIB-03 | Recarregar a pasta | Manter |
| BIB-04 | Lista com número novo, título, artista, duração e número atual. As durações são preenchidas aos poucos | Melhorar: capa em cada linha; colunas de numeração só no modo Organizar |
| BIB-05 | Busca por título, artista e número (todas as palavras digitadas). Filtra só a lista aberta | Melhorar: busca global em músicas, artistas e playlists |
| BIB-06 | Ordenar por título, artista, duração ou número clicando no cabeçalho; clicar de novo inverte. Reordena a lista de verdade | Melhorar: separar "ver ordenado" de "mudar a ordem" |
| BIB-07 | Aplicar numeração: renomeia todos os arquivos conforme a ordem, com número inicial e quantidade de dígitos. Confere conflitos, pede confirmação e volta atrás se falhar | **Não vai existir** (decidido em 27/12/2026): as playlists cuidam da ordem. Os números que já estão nos arquivos ficam como estão, escondidos |
| BIB-08 | Desfazer a última numeração | Não vai existir (só servia à numeração) |
| BIB-09 | Números que vão mudar aparecem em amarelo, com o total no cabeçalho | Não vai existir (só servia à numeração) |
| BIB-10 | Editar nome (artista e título) com prévia. Renomeia o arquivo, a letra e as traduções, mesmo com a música tocando | Manter |
| BIB-11 | Achar duplicadas pelo nome ou pela duração (±1 s), em grupos | Manter, na tela Organizar |
| BIB-12 | Reconhecer arquivos renomeados ou movidos pelo Explorer (tamanho + trecho do conteúdo; depois, pelo nome) | Manter |
| BIB-13 | Apagar dos dois lados: música, letra e traduções vão para a Lixeira do Windows, e a música sai das playlists e do celular | Manter |

A ordem feita arrastando na Biblioteca só é gravada ao aplicar a numeração. Recarregar ou fechar antes disso perde a ordem.

## 2. Playlists e favoritas (PC)

| ID | Funcionalidade | Na nova interface |
|---|---|---|
| PLA-01 | Criar, renomear e excluir playlists. Os arquivos não são apagados | Manter |
| PLA-02 | Adicionar músicas selecionadas a uma playlist (existente ou nova), sem repetir | Melhorar: também arrastando até a barra lateral |
| PLA-03 | Adicionar arquivos de qualquer pasta a uma playlist | Manter |
| PLA-04 | Remover da playlist (Delete) | Manter |
| PLA-05 | Favoritar e desfavoritar, uma ou várias. As favoritas têm ♥ na lista | Melhorar: coração clicável na linha e no player |
| PLA-06 | Contagem de músicas de cada lista na barra lateral | Melhorar: capa da playlist e barra lateral que recolhe |
| PLA-07 | Playlists usam um ID fixo por música: renomear o arquivo não tira a música da playlist | Manter |
| PLA-08 | Mudanças feitas no celular aparecem em até 2 s com o app aberto. Se os dois lados mudarem ao mesmo tempo, as versões são juntadas | Manter |

## 3. Seleção e ordem (PC)

| ID | Funcionalidade | Na nova interface |
|---|---|---|
| ORD-01 | Seleção múltipla com Ctrl e Shift | Manter |
| ORD-02 | Arrastar uma ou várias músicas, com etiqueta no cursor, rolagem automática nas bordas e Esc para cancelar | Melhorar: linhas deslizando (no Tkinter foi descartado por exigir uma lista própria) |
| ORD-03 | Mover com Alt+↑/↓, para o topo, para o fim ou para uma posição | Manter |
| ORD-04 | Desfazer mudanças de ordem (Ctrl+Z, até 50 passos) | Manter |
| ORD-05 | Com busca ativa, não deixa reordenar | Manter |

Menu do botão direito na música: Tocar, Tocar a seguir, Favoritar, Editar nome, Mover (topo, fim, posição), Adicionar à playlist, Remover da playlist e Apagar dos dois lados.

## 4. Player (PC)

| ID | Funcionalidade | Na nova interface |
|---|---|---|
| PLY-01 | Tocar, pausar, próxima e anterior. "Anterior" volta ao começo depois de 3 s | Manter |
| PLY-02 | Barra de progresso com avanço ao soltar, tempo atual e total | Manter |
| PLY-03 | Volume de 0 a 100% e mudo | Manter |
| PLY-04 | Aleatório: sorteia a próxima, sem repetir só a atual | Melhorar: fila embaralhada, para não repetir antes de tocar todas (o celular já faz assim) |
| PLY-05 | Repetir: desligado, a lista ou a música | Manter |
| PLY-06 | Tocar a seguir: encaixa músicas depois da atual, sem mexer na playlist | Manter |
| PLY-07 | Fila formada pela lista aberta (só as músicas visíveis, se houver busca). Não há tela para ver a fila | Melhorar: painel da fila, com arrastar e remover |
| PLY-08 | Botão ▶ ao passar o mouse na linha; duplo clique ou Enter também toca | Manter |
| PLY-09 | A música tocando fica em destaque na lista | Melhorar: equalizador animado |
| PLY-10 | Arquivo que não abre é pulado | Melhorar: avisar qual foi |
| PLY-11 | Continua de onde parou: lista, fila, música, tempo, aleatório e repetir voltam ao abrir, em pausa. Gravado a cada 10 s | Manter |
| PLY-12 | Capa do arquivo: o servidor já lê e o celular mostra, mas o app do PC não | Melhorar: capa no player, nas listas e no painel "Tocando agora" |

## 5. Letras (PC)

| ID | Funcionalidade | Na nova interface |
|---|---|---|
| LET-01 | Painel de letra (Ctrl+L) no lugar da lista, com a frase atual em destaque e centralizada | Melhorar: modo tela cheia com fundo na cor da capa |
| LET-02 | Clicar numa frase pula para ela | Manter |
| LET-03 | Letra guardada ao lado da música, em `.lrc`. Aceita letra sem tempos | Manter |
| LET-04 | Importar `.lrc` ou `.txt` | Manter |
| LET-05 | Buscar no LRCLIB, com prévia que acompanha a música e ✓ quando a duração bate | Manter |
| LET-06 | Modo da busca: desligada, manual ou automática (só salva se houver certeza) | Manter, em Configurações |
| LET-07 | Aviso reforçado antes de substituir uma letra editada à mão | Manter |
| LET-08 | Tradução embaixo de cada frase, em 8 idiomas, com a escolha lembrada | Manter |

### Editor de letra

| ID | Funcionalidade | Na nova interface |
|---|---|---|
| EDI-01 | Passo 1, escrever: digitar ou colar texto ou um `.lrc`. Mantém os tempos das frases que não mudaram | Manter |
| EDI-02 | Passo 2, marcar tempos: Espaço marca a frase no ritmo da música, com mini player | Manter |
| EDI-03 | Ajuste de ±0,1 s, apagar tempo, editar a frase na linha e ouvir a partir dela | Manter |
| EDI-04 | Adiantar ou atrasar a letra inteira | Manter |
| EDI-05 | Passo 3, tradução: colar a tradução, com alinhamento automático se colar também o original. Marca com ≈ as frases a conferir | Manter |
| EDI-06 | Empurrar, puxar, juntar e desfazer linhas da tradução | Manter |
| EDI-07 | Exportar `.lrc` e perguntar antes de fechar sem salvar | Manter |

## 6. Integração com o Windows

| ID | Funcionalidade | Na nova interface |
|---|---|---|
| WIN-01 | Teclas de mídia do teclado, mesmo em segundo plano | Melhorar: aparecer também no controle de mídia do Windows, com capa |
| WIN-02 | Anterior, tocar e próxima na miniatura da barra de tarefas | Manter |
| WIN-03 | Tema escuro e claro, inclusive na barra de título | Só o escuro (decidido em 27/12/2026) |
| WIN-04 | Tamanho da janela, volume e tema lembrados. Tamanho mínimo de 980×600 | Manter |
| WIN-05 | Ícone próprio, trocável com um `icone.ico` ao lado do programa | Manter |
| WIN-06 | Distribuição em um `.exe` único | Manter |

### Atalhos

| Tecla | Ação |
|---|---|
| Espaço | Tocar ou pausar |
| Ctrl+→ / Ctrl+← | Próxima / anterior |
| Ctrl+L | Abrir ou fechar a letra |
| Ctrl+F | Buscar na lista |
| Enter | Tocar a selecionada |
| Delete | Remover da playlist |
| F2 | Editar nome |
| Alt+↑ / Alt+↓ | Mover na lista |
| Ctrl+Z | Desfazer mudança de ordem |
| Esc | Limpar a busca ou cancelar o arrasto |

Atalhos do editor (passo 2): Espaço ou Enter marca, Backspace desfaz, ↑↓ escolhe, − e + ajustam, Delete apaga o tempo, P toca ou pausa, ← → anda 5 s, F2 edita, Ctrl+S salva.

## 7. Configurações e servidor (PC)

| ID | Funcionalidade | Na nova interface |
|---|---|---|
| CFG-01 | Trocar a pasta, abrir a pasta dos dados e procurar arquivos movidos | Manter |
| CFG-02 | Ligar e desligar o servidor do celular. Só escuta no endereço do Tailscale | A decidir: o usuário quer sincronizar pela rede, de outro jeito |
| CFG-03 | Ligar o servidor ao abrir o app e/ou com o Windows | Manter |
| CFG-04 | Endereço e senha: mostrar, copiar e gerar nova. A senha fica criptografada | Manter |
| CFG-05 | QR code para conectar o celular | Manter |
| CFG-06 | Escolher a pasta das músicas vindas do celular | Manter |
| CFG-07 | Página simples no navegador para ouvir de qualquer aparelho da rede | Melhorar: pode ser substituída pela nova interface |

## 8. App do celular (Android)

Continua em Flutter. A troca de interface do PC não mexe nele.

| ID | Funcionalidade |
|---|---|
| CEL-01 | Conectar ao PC por QR code ou digitando, ou usar só no celular |
| CEL-02 | Abas Início, Buscar e Sua biblioteca, mini player e player em tela cheia |
| CEL-03 | Continuar de onde parou no PC |
| CEL-04 | Tocar em segundo plano, com controles na notificação e na tela de bloqueio |
| CEL-05 | Ouvir sem conexão: cache automático com limite, playlists escolhidas ou tudo. Opção de baixar só no Wi-Fi |
| CEL-06 | Adicionar músicas do celular, por arquivos ou por uma pasta vigiada |
| CEL-07 | Criar, renomear e apagar playlists; curtir músicas |
| CEL-08 | Letra sincronizada com tradução; busca no LRCLIB, manual ou automática |
| CEL-09 | Sincronizar músicas, letras e playlists nos dois sentidos |
| CEL-10 | Apagar dos dois lados |
| CEL-11 | Esquecer o PC e ficar com as músicas já baixadas |
| CEL-12 | Registro de erros para copiar |

Vários itens do celular ainda esperam o seu teste no aparelho. A lista está em "Testes pendentes do usuário", nas notas de desenvolvimento.

## 9. Dados e compatibilidade

A nova interface precisa ler e gravar exatamente isto, para não perder nada e para o celular continuar funcionando:

- `~/.organizador_musicas/biblioteca.db`: IDs das músicas, playlists, favoritas e sessão (SQLite).
- `~/.organizador_musicas/config.json`: pasta, tema, volume, janela e opções de letra.
- `~/.organizador_musicas/servidor.json`: porta, senha criptografada e opções do servidor.
- `Música.lrc` e `Música.pt.lrc`, ao lado de cada música.
- API do servidor na versão 3, usada pelo celular.

## 10. Problemas encontrados no levantamento

| Problema | Efeito | Onde |
|---|---|---|
| Favoritas esconde os arquivos não encontrados e, ao reordenar ou remover uma música, grava só o que está visível | Favoritas cujo arquivo está temporariamente fora do lugar (HD externo desconectado, por exemplo) saem da lista de vez | `show_view` em `spotify2/app/views.py` e `save_playlist` em `spotify2/app/playlists.py` |
| No aleatório, "Anterior" vai para a posição anterior da lista, não para a última música ouvida | Não dá para voltar à música que acabou de tocar | `prev_track` em `spotify2/app/player.py` |

Os dois foram reproduzidos chamando as funções do app com dados de teste, sem abrir a janela. Ainda não foram corrigidos.

## 11. Ideias novas, vindas das referências

Nada aqui existe hoje nem está decidido.

| Prioridade sugerida | Ideia | Inspiração |
|---|---|---|
| Alta | Barra lateral recolhível e painel "Tocando agora" à direita, os dois redimensionáveis | Spotify |
| Alta | Painel da fila | Spotify |
| Alta | Cores tiradas da capa | WaveFlow, Namida |
| Média | Página inicial com recentes e mais ouvidas (exige guardar o histórico) | Spotify |
| Média | Páginas de artista e de álbum | Feishin |
| Média | Mini player sempre visível | WaveFlow, Musicat |
| Média | Troca de música sem pausa e transição suave entre faixas | Namida, Musicat |
| Baixa | Equalizador e volume nivelado entre músicas | Namida |
| Baixa | Playlists automáticas por regra | Feishin, Musicat |
| Baixa | Editor de tags | Musicat, WaveFlow |
