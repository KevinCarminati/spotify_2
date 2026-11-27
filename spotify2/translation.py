"""Tradução de letras colada pelo usuário: limpar o texto colado e ligar cada linha da
tradução a uma frase da letra (que já tem os tempos).

Dois jeitos:
- simples (só a tradução): as linhas vão, na ordem, para as frases que têm texto;
- automático (tradução + letra original copiada do mesmo site): cada frase da letra é
  comparada com as linhas do original colado (ignorando maiúsculas, acentos e pontuação)
  e recebe a tradução da linha que bateu. Isso resolve refrão escrito uma vez só no site
  e frases quebradas de jeitos diferentes.
"""
import difflib
import re
import unicodedata

from .lrc import CTRL_RE, INSTRUMENTAL

MAX_CHARS = 200_000        # texto colado maior que isso é cortado
MATCH_MIN = 0.74           # semelhança mínima para aceitar uma linha (0 a 1)
SURE = 0.90                # abaixo disso a frase fica marcada como "confira"
SECTION_RE = re.compile(r"^\[[^\]]*\]$")  # "[Refrão]", "[Verso 1]": títulos de trecho, não letra


def clean_pasted(text):
    """Texto colado -> linhas de letra (sem linhas vazias, títulos de trecho ou controle)."""
    text = CTRL_RE.sub("", (text or "")[:MAX_CHARS].replace("\r\n", "\n").replace("\r", "\n"))
    out = []
    for raw in text.split("\n"):
        line = " ".join(raw.split())
        if line and not SECTION_RE.match(line) and line != INSTRUMENTAL:
            out.append(line)
    return out


def norm_text(s):
    """Para comparar frases: minúsculas, sem acentos, só letras/números e espaços simples."""
    s = unicodedata.normalize("NFKD", s.casefold())
    s = "".join(ch for ch in s if not unicodedata.combining(ch))
    s = s.replace("’", "'").replace("'", "")  # don't = dont
    s = "".join(ch if ch.isalnum() else " " for ch in s)
    return " ".join(s.split())


def similarity(a, b):
    if not a or not b:
        return 0.0
    if a == b:
        return 1.0
    return difflib.SequenceMatcher(None, a, b, autojunk=False).ratio()


def translatable(texts):
    """Índices das frases que recebem tradução (as que têm texto; ♪ não)."""
    return [i for i, t in enumerate(texts) if (t or "").strip() not in ("", INSTRUMENTAL)]


def assign_simple(texts, translation_lines):
    """Uma linha de tradução para cada frase com texto, na ordem.
    Devolve (traduções por frase, linhas que sobraram)."""
    out = [""] * len(texts)
    slots = translatable(texts)
    for i, line in zip(slots, translation_lines):
        out[i] = line
    return out, list(translation_lines[len(slots):])


def align(texts, original_lines, translation_lines):
    """Alinhamento automático.

    texts: frases da letra (com os tempos, no app); original_lines/translation_lines:
    o original e a tradução colados (linha i do original = linha i da tradução).
    Devolve (traduções, marcas) com um item por frase. marcas: "" (bateu bem), "check"
    (bateu, mas é bom conferir) ou "missing" (não achou)."""
    n_pairs = min(len(original_lines), len(translation_lines))
    src = [norm_text(x) for x in original_lines[:n_pairs]]
    tr = translation_lines[:n_pairs]
    # candidatos: cada linha colada e cada par de linhas vizinhas (frase quebrada em duas)
    cands = [(src[j], j, 1) for j in range(n_pairs) if src[j]]
    cands += [(src[j] + " " + src[j + 1], j, 2) for j in range(n_pairs - 1) if src[j] and src[j + 1]]

    n = len(texts)
    norm_rows = [norm_text(t or "") for t in texts]
    slots = translatable(texts)
    out, marks = [""] * n, [""] * n
    for i in slots:
        marks[i] = "missing"
    cache = {}
    last_j = -1  # onde parou a última frase encontrada: desempata linhas repetidas no site

    def best_for(key):
        if key not in cache:
            scored = [(similarity(key, c), j, k) for c, j, k in cands]
            cache[key] = sorted(scored, key=lambda x: -x[0])
        return cache[key]

    skip = set()
    for pos, i in enumerate(slots):
        if i in skip:
            continue
        key = norm_rows[i]
        if not key:
            continue
        ranked = best_for(key)
        score = ranked[0][0] if ranked else 0.0
        # a frase pode ser a metade de uma linha do site (o site juntou duas frases)
        nxt = slots[pos + 1] if pos + 1 < len(slots) else None
        joined = None
        if nxt is not None and score < SURE and norm_rows[nxt]:
            alone = best_for(norm_rows[nxt])
            alone = alone[0][0] if alone else 0.0
            jr = [r for r in best_for(key + " " + norm_rows[nxt]) if r[2] == 1]
            # só junta se as duas frases juntas baterem melhor do que cada uma sozinha
            if jr and jr[0][0] >= MATCH_MIN and jr[0][0] > max(score, alone) + 0.05:
                joined = jr
        if joined:
            s, j, _ = pick(joined, last_j)
            out[i] = tr[j]
            marks[i] = "" if s >= SURE else "check"
            marks[nxt] = "check"  # a tradução da linha toda ficou na primeira frase
            skip.add(nxt)
            last_j = j
            continue
        if score < MATCH_MIN:
            continue
        s, j, k = pick(ranked, last_j)
        out[i] = tr[j] if k == 1 else tr[j] + " " + tr[j + 1]
        marks[i] = "" if s >= SURE else "check"
        last_j = j + k - 1
    return out, marks


def pick(ranked, last_j):
    """Entre os candidatos com a melhor nota (ex.: o mesmo verso repetido no site), prefere
    o que vem logo depois da última linha usada."""
    top = ranked[0][0]
    ties = [r for r in ranked if r[0] >= top - 1e-9]
    after = [r for r in ties if r[1] > last_j]
    return min(after or ties, key=lambda r: (r[1] - last_j) % 100000)


def fill_repeats(texts, translations, i):
    """Depois de traduzir a frase i, preenche as frases iguais a ela ainda sem tradução
    (o refrão que se repete). Devolve os índices preenchidos."""
    key = norm_text(texts[i] or "")
    if not key or not translations[i]:
        return []
    done = []
    for k, t in enumerate(texts):
        if k != i and not translations[k] and norm_text(t or "") == key:
            translations[k] = translations[i]
            done.append(k)
    return done


def remap(old_texts, new_texts, values, empty=""):
    """Depois de mexer no texto da letra, cada frase que continuou (ou só teve o texto
    corrigido no mesmo lugar) leva junto o seu valor (a tradução). Mesmo critério de
    lyrics_editor.keep_times."""
    out = [empty] * len(new_texts)
    sm = difflib.SequenceMatcher(None, old_texts, new_texts, autojunk=False)
    for op, i1, i2, j1, j2 in sm.get_opcodes():
        if op == "equal" or (op == "replace" and i2 - i1 == j2 - j1):
            for k in range(j2 - j1):
                if i1 + k < len(values):
                    out[j1 + k] = values[i1 + k]
    return out
