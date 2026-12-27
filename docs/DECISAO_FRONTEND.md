# Nova interface do PC: decisão

**Decidido em 27/12/2026: Tauri 2 + React + TypeScript, com o núcleo em Rust.** O app novo fica em `desktop/`.
O app em Tkinter continua em uso até o novo cobrir tudo o que está em [FUNCIONALIDADES.md](FUNCIONALIDADES.md).

| Decisão | Escolha |
|---|---|
| Tecnologia | Tauri 2 + React. A primeira recomendação era pywebview; mudou porque a prioridade passou a ser gastar pouca memória e processador |
| Núcleo | Refeito em Rust aos poucos. Tauri com o Python embutido não economizaria nada |
| Áudio | Tocado pelo Rust, para a interface poder ser suspensa com a janela minimizada |
| Servidor do celular | Continua em Python e vai para Rust por último |
| Visual | Parecido com o Spotify na organização, com identidade própria: âmbar sobre cinza-escuro neutro. Mesmo desenho do ícone |
| Nome | Em aberto. Provisório num lugar só |
| Slint (nativo, mais leve) | Avaliado e descartado: visual mais trabalhoso |

O que segue é a pesquisa que levou à troca do Tkinter.

## Por que trocar

O Tkinter já está custando trabalho neste projeto:

- Os ícones são rasterizados à mão, em 459 linhas (`spotify2/icons.py`), e slider e botões também foram feitos do zero (`widgets.py`).
- Encolher botões quando falta largura, algo que o CSS resolve com poucas regras, tem código próprio em duas telas.
- A animação das linhas ao arrastar foi descartada porque exigiria reescrever a lista.
- Capas, cantos arredondados, transparência e fundo colorido pela capa são a base do visual do Spotify, e no Tkinter cada um exige desenho manual.

A troca também é viável, porque o código está bem separado:

- **Continua:** cerca de 2.550 linhas de Python sem interface (banco, letras, tradução, LRCLIB, servidor, integração com o Windows).
- **É refeito:** as cerca de 5.500 linhas de `spotify2/app/`. A maior parte é tela, mas há regras misturadas (fila, numeração, duplicadas, editor) que precisam ser extraídas.

Trocar a tecnologia não melhora o visual sozinha. Parte do incômodo é de organização: numeração, duplicadas e edição ocupam a tela principal junto com o player. O redesenho precisa separar **ouvir** de **organizar**.

## Comparação

| | Web + Python (pywebview) | Flutter no Windows | Tauri ou Electron | PySide6 / QML |
|---|---|---|---|---|
| Liberdade visual | Muito alta | Muito alta | Muito alta | Alta |
| Aproveita o Python | Direto, no mesmo programa | Por API, em processo separado | Por API, em processo separado | Direto |
| Aproveita o app do celular | Não | Parte (modelos, letra, tema) | Não | Não |
| O que falta instalar | Só pacotes; o Node 24 já está no PC | Visual Studio com C++ | Nada: o Rust (Tauri) e o Node já estão no PC | Só o pacote |
| Principal risco | Integração com o Windows dentro da janela web | Plugins de áudio e mídia no Windows | Dois programas para empacotar e manter juntos | Outra linguagem de tela, com menos exemplos de players |

### Por que não Flutter, se o celular já usa?

Foi a alternativa mais forte, mas o ganho é menor do que parece:

- As telas do celular são feitas para toque e uma coluna. A tela do PC (tabela, painéis, arrastar, editor de letra) seria nova de qualquer jeito.
- `audio_service`, usado no player, [não lista o Windows](https://pub.dev/packages/audio_service). O leitor de QR [também não](https://pub.dev/packages/mobile_scanner), embora o PC não precise dele.
- O áudio no Windows dependeria do [`just_audio_media_kit`](https://pub.dev/packages/just_audio_media_kit), sem versão nova há mais de um ano, com a troca sem pausa marcada como muito experimental.
- Compilar para Windows exige o [Visual Studio com C++](https://docs.flutter.dev/platform-integration/windows/setup).

Escolha Flutter se a prioridade for ter uma linguagem só nas duas telas. O Namida mostra que dá para fazer um player completo assim no Windows.

## Arquitetura

```
desktop/
├── src/          interface React: telas e animações
└── src-tauri/    núcleo em Rust: banco, capas, fila, áudio, integração com o Windows
servidor do celular (Python, processo separado, mesmo banco)
```

- O próprio Spotify usa interface web no PC, [feita em React](https://engineering.atspotify.com/2021/4/building-the-future-of-our-desktop-apps).
- A interface conversa com o Rust por comandos internos do Tauri, sem abrir porta na rede.
- Regras desde o início: capas em miniatura, listas que desenham só o visível e nada de animação contínua com a janela escondida.

## O que o protótipo precisa provar

Feito em 27/12/2026, no app final compilado, com perfis de teste (61 músicas e 5.000 músicas).

| Risco | Resultado |
|---|---|
| MP3, FLAC, OGG e WAV tocam e avançam | Sim, com precisão melhor que 0,1 s |
| Controle de mídia do Windows (é por ele que chegam as teclas de mídia) | Sim: título, artista, capa, tocar, pausar e próxima |
| Botões na miniatura da barra de tarefas | Respondem ao comando do Windows; falta conferir com o mouse |
| Renomear a música que está tocando | Sim, sem parar a música |
| Usar o banco atual sem risco | Sim: grava no mesmo banco que o celular e o app atual, com uma cópia de segurança por dia |
| Lista com 5.000 músicas | Rola a cerca de 80 quadros por segundo; busca em 24 ms |

Consumo (memória privada somando os processos do WebView2; processador em % de **um** núcleo):

| Situação | 61 músicas | 5.000 músicas |
|---|---|---|
| Aberto, parado | 93 MB, ~1% | 113 MB, ~0% |
| Aberto, tocando | 99 MB, ~3% | 127 MB, ~3% |
| Minimizado, tocando | 93 MB, ~2% | 128 MB, ~3% |

O Rust usa de 6 a 14 MB disso; o resto é o WebView2. Suspender a interface ao minimizar economiza pouca memória. Rolar as 5.000 músicas de ponta a ponta leva a memória a 195 MB por um tempo.

## Ordem sugerida

1. **Protótipo**: os testes acima. Já é a base do app final.
2. **Ouvir**: barra lateral, listas, busca, player, capas, fila, favoritas e playlists.
3. **Letras**: painel, tradução e busca online.
4. **Organizar**: duplicadas e editar nome. Sem numeração: as playlists cuidam da ordem.
5. **Editor de letra** e **Configurações**, com servidor e QR code.
6. **Sincronização com o celular** em Rust, pela rede. O formato ainda vai ser decidido.
7. **Troca**: conferir a lista de funcionalidades, gerar o instalador e aposentar o Tkinter.

## Referências de interface e funcionalidades

| Projeto | Tecnologia | O que aproveitar |
|---|---|---|
| [Spotify (redesenho do PC, 2023)](https://newsroom.spotify.com/?p=23515) | React | Três áreas: biblioteca à esquerda (recolhe para ícones), conteúdo no meio, "Tocando agora" à direita. Laterais redimensionáveis e músicas arrastadas até a playlist |
| [WaveFlow](https://github.com/InstaZDLL/WaveFlow) | Tauri + React | **A referência mais próxima**: arquivos locais em três painéis. Cor vinda da capa, letra imersiva, mini player e edição com prévia e desfazer |
| [Feishin](https://github.com/jeffvli/feishin) | Electron | Player em tela cheia, páginas de artista e álbum, letra sincronizada |
| [Musicat](https://github.com/basharovV/musicat) | Tauri + Svelte | Arquivos continuam na pasta original, pasta vigiada, playlists inteligentes |
| [Namida](https://github.com/namidaco/namida) | Flutter | Barra de progresso em forma de onda, cores da capa, equalizador, transição suave |
| [Spotube](https://github.com/team-spotube/spotube) | Kotlin | Letra sincronizada e visual enxuto em PC e celular |

Usar como inspiração de organização e comportamento, sem copiar código (WaveFlow, Feishin e Spotube têm licenças GPL ou AGPL), logo ou ícones.

## Sobre a qualidade do áudio

- O Spotify gratuito vai até cerca de [160 kbit/s](https://support.spotify.com/us/article/audio-quality/). O Premium vai até 320 kbit/s e, desde 2025, tem opção [sem perdas](https://newsroom.spotify.com/2025-09-10/lossless-listening-arrives-on-spotify-premium-with-a-richer-more-detailed-listening-experience/) (FLAC de até 24 bits/44,1 kHz).
- No seu app, a qualidade é a do arquivo: um MP3 de 320 supera o gratuito, mas não o FLAC. Um MP3 de 128 convertido para FLAC não melhora.
- Hoje o som passa pelo pygame com a configuração padrão, de 44,1 kHz e 16 bits. Arquivos acima disso são reduzidos ao tocar.
