//! Regras do editor de letra, as mesmas de `spotify2/app/lyrics_editor.py` e
//! `spotify2/translation.py`. A tela só guarda o documento; quem interpreta e grava é este módulo.
use crate::lyrics::{self, clean, content_hash, split, tag, words, write_atomic, LANGS};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::hash::Hash;
use std::path::Path;
use unicode_normalization::{char::is_combining_mark, UnicodeNormalization};

const EDITOR_TAG: &str = "Spotify 2 - editor";
const TRANSLATION_TAG: &str = "Spotify 2 - tradução";
const MAX_CHARS: usize = 200_000;
/// semelhança mínima para aceitar uma linha colada; abaixo de SURE, pede para conferir
const MATCH_MIN: f64 = 0.74;
const SURE: f64 = 0.90;

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Row {
    pub t: Option<f64>,
    /// "" = trecho instrumental (♪)
    pub text: String,
    /// linha em branco antes (separação de estrofe)
    pub blank: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Translation {
    /// uma por frase
    pub tr: Vec<String>,
    /// frases para conferir
    pub check: Vec<bool>,
    /// linhas coladas que sobraram
    pub extra: Vec<String>,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Doc {
    pub rows: Vec<Row>,
    /// segundos; positivo = a letra aparece antes
    pub offset: f64,
    pub headers: Vec<(String, String)>,
    pub trans: BTreeMap<String, Translation>,
    /// avisos sobre as traduções guardadas, por idioma
    #[serde(default)]
    pub notes: BTreeMap<String, String>,
}

// ---------------------------------------------------------------- comparação (difflib do Python)
/// Trecho igual mais longo: (início em a, início em b, tamanho).
fn longest<T: Eq + Hash>(a: &[T], b2j: &HashMap<&T, Vec<usize>>, r: (usize, usize, usize, usize)) -> (usize, usize, usize) {
    let (alo, ahi, blo, bhi) = r;
    let mut best = (alo, blo, 0);
    let mut len: HashMap<usize, usize> = HashMap::new();
    for (i, x) in a.iter().enumerate().take(ahi).skip(alo) {
        let mut new = HashMap::new();
        for &j in b2j.get(x).into_iter().flatten().filter(|j| (blo..bhi).contains(*j)) {
            let k = if j > 0 { len.get(&(j - 1)).copied().unwrap_or(0) } else { 0 } + 1;
            new.insert(j, k);
            if k > best.2 {
                best = (i + 1 - k, j + 1 - k, k);
            }
        }
        len = new;
    }
    best
}

fn blocks<T: Eq + Hash>(a: &[T], b: &[T]) -> Vec<(usize, usize, usize)> {
    let mut b2j: HashMap<&T, Vec<usize>> = HashMap::new();
    for (j, x) in b.iter().enumerate() {
        b2j.entry(x).or_default().push(j);
    }
    let mut todo = vec![(0, a.len(), 0, b.len())];
    let mut out = vec![];
    while let Some((alo, ahi, blo, bhi)) = todo.pop() {
        let (i, j, k) = longest(a, &b2j, (alo, ahi, blo, bhi));
        if k > 0 {
            out.push((i, j, k));
            if alo < i && blo < j {
                todo.push((alo, i, blo, j));
            }
            if i + k < ahi && j + k < bhi {
                todo.push((i + k, ahi, j + k, bhi));
            }
        }
    }
    out.sort();
    out
}

fn similarity(a: &[char], b: &[char]) -> f64 {
    if a.is_empty() || b.is_empty() {
        return 0.0;
    }
    let same: usize = blocks(a, b).iter().map(|x| x.2).sum();
    2.0 * same as f64 / (a.len() + b.len()) as f64
}

/// Para cada frase nova, de qual frase antiga ela veio: as que não mudaram e as que só tiveram o
/// texto corrigido no mesmo lugar.
fn origins(old: &[&str], new: &[&str]) -> Vec<Option<usize>> {
    let mut out = vec![None; new.len()];
    let (mut i, mut j) = (0, 0);
    let end = (old.len(), new.len(), 0);
    for (a, b, k) in blocks(old, new).into_iter().chain([end]) {
        if a - i == b - j {
            (0..a - i).for_each(|d| out[j + d] = Some(i + d));
        }
        (0..k).for_each(|d| out[b + d] = Some(a + d));
        (i, j) = (a + k, b + k);
    }
    out
}

// ---------------------------------------------------------------- texto <-> frases
/// Texto digitado (ou um .lrc colado) → frases, ajuste geral e cabeçalho.
pub fn read(text: &str) -> (Vec<Row>, Option<f64>, Vec<(String, String)>) {
    let (mut rows, mut offset, mut headers, mut blank) = (Vec::<Row>::new(), None, vec![], false);
    for raw in clean(text).split('\n') {
        let line = raw.trim();
        if line.is_empty() {
            blank = true;
            continue;
        }
        if let Some((k, v)) = tag(line) {
            if k == "offset" {
                offset = v.parse::<i64>().ok().map(|ms| ms as f64 / 1000.0).or(offset);
            } else {
                headers.push((k, v));
            }
            continue;
        }
        let (times, rest) = split(line);
        let text = Some(words(rest)).filter(|t| t != "♪").unwrap_or_default();
        let times = if times.is_empty() { vec![None] } else { times.into_iter().map(Some).collect() };
        for (i, t) in times.into_iter().enumerate() {
            rows.push(Row { t, text: text.clone(), blank: blank && !rows.is_empty() && i == 0 });
        }
        blank = false;
    }
    if rows.iter().all(|r| r.t.is_some()) {
        rows.sort_by(|a, b| a.t.unwrap().total_cmp(&b.t.unwrap())); // refrões com vários tempos
    }
    (rows, offset, headers)
}

/// Ordem das frases no arquivo salvo: numa letra sincronizada, só as que têm tempo, por tempo.
fn order(rows: &[Row]) -> Vec<usize> {
    let mut timed: Vec<usize> = (0..rows.len()).filter(|&i| rows[i].t.is_some()).collect();
    if timed.is_empty() {
        return (0..rows.len()).collect();
    }
    timed.sort_by(|&a, &b| rows[a].t.unwrap().total_cmp(&rows[b].t.unwrap()));
    timed
}

pub fn open(audio: &Path, artist: &str, title: &str) -> Result<Doc, String> {
    let path = lyrics::lyrics_path(audio);
    let text = if path.is_file() { lyrics::read_text(&path)? } else { String::new() };
    let (rows, offset, mut headers) = read(&text);
    if headers.is_empty() {
        if !artist.is_empty() {
            headers.push(("ar".into(), artist.into()));
        }
        headers.push(("ti".into(), title.into()));
    }
    let mut doc = Doc { rows, offset: offset.unwrap_or(0.0), headers, ..Default::default() };
    if doc.rows.is_empty() {
        return Ok(doc);
    }
    let order = order(&doc.rows);
    for lang in lyrics::languages(audio) {
        let mut phrases: Vec<lyrics::Line> = order
            .iter()
            .map(|&i| lyrics::Line { t: doc.rows[i].t, text: doc.rows[i].text.clone(), tr: String::new() })
            .collect();
        let stale = match lyrics::match_translation(audio, lang, phrases.iter_mut().collect()) {
            Ok(stale) => stale,
            Err(e) => {
                doc.notes.insert(lang.into(), format!("Não foi possível ler a tradução guardada: {e}."));
                continue;
            }
        };
        let mut t = Translation { tr: vec![String::new(); doc.rows.len()], check: vec![false; doc.rows.len()], extra: vec![] };
        for (&i, p) in order.iter().zip(phrases) {
            t.tr[i] = p.tr;
        }
        if stale {
            let got = t.tr.iter().filter(|x| !x.is_empty()).count();
            let what = if got > 0 {
                format!("{got} frases foram recuperadas pelo tempo: confira e salve de novo.")
            } else {
                "Nenhuma frase pôde ser recuperada: cole a tradução de novo.".into()
            };
            doc.notes.insert(lang.into(), format!("A tradução guardada é de outra versão da letra. {what}"));
        }
        doc.trans.insert(lang.into(), t);
    }
    Ok(doc)
}

/// O texto mudou no passo 1: cada frase leva junto o seu tempo e a sua tradução.
pub fn retext(mut doc: Doc, text: &str) -> Doc {
    let (mut rows, offset, headers) = read(text);
    let from = {
        let old: Vec<&str> = doc.rows.iter().map(|r| r.text.as_str()).collect();
        origins(&old, &rows.iter().map(|r| r.text.as_str()).collect::<Vec<_>>())
    };
    if rows.iter().all(|r| r.t.is_none()) {
        for (r, f) in rows.iter_mut().zip(&from) {
            r.t = f.and_then(|i| doc.rows[i].t);
        }
    }
    for t in doc.trans.values_mut() {
        t.tr = from.iter().map(|f| f.and_then(|i| t.tr.get(i).cloned()).unwrap_or_default()).collect();
        t.check = from.iter().map(|f| f.and_then(|i| t.check.get(i).copied()).unwrap_or(false)).collect();
    }
    doc.rows = rows;
    doc.offset = offset.unwrap_or(doc.offset);
    if !headers.is_empty() {
        doc.headers = headers;
    }
    doc
}

// ---------------------------------------------------------------- gravar
fn stamp(sec: f64) -> String {
    let cs = (sec.max(0.0) * 100.0).round_ties_even() as u64;
    format!("{:02}:{:02}.{:02}", cs / 6000, cs / 100 % 60, cs % 100)
}
fn one_line(s: &str) -> String {
    clean(s).replace('\n', " ").trim().to_string()
}
fn header(k: &str, v: &str) -> String {
    format!("[{k}:{}]", one_line(&v.replace('[', "(").replace(']', ")")))
}
fn shift(offset: f64) -> Option<String> {
    let ms = (offset * 1000.0).round() as i64;
    (ms != 0).then(|| format!("[offset:{ms:+}]"))
}

impl Doc {
    fn synced(&self) -> bool {
        self.rows.iter().any(|r| r.t.is_some())
    }

    pub fn lrc(&self) -> Result<String, String> {
        if self.rows.is_empty() {
            return Err("a letra está vazia".into());
        }
        let mut out: Vec<String> =
            self.headers.iter().filter(|h| h.0 != "re" && h.0 != "offset").map(|(k, v)| header(k, v)).collect();
        out.push(header("re", EDITOR_TAG));
        out.extend(shift(self.offset).filter(|_| self.synced()));
        out.push(String::new());
        let head = out.len();
        for r in self.rows.iter().filter(|r| r.t.is_some() || !self.synced()) {
            if r.blank && out.len() > head {
                out.push(String::new());
            }
            let text = one_line(&r.text);
            out.push(match r.t {
                Some(t) => format!("[{}]{text}", stamp(t)),
                // sem tempos, uma linha vazia sumiria: o trecho instrumental precisa do ♪
                None if text.is_empty() => "♪".into(),
                None => text,
            });
        }
        Ok(out.join("\n") + "\n")
    }

    /// None = sem nenhuma frase traduzida
    fn translation(&self, lang: &str) -> Option<String> {
        let t = self.trans.get(lang)?;
        let order = order(&self.rows);
        let tr: Vec<String> = order.iter().map(|&i| one_line(t.tr.get(i).map_or("", |s| s))).collect();
        if tr.iter().all(String::is_empty) {
            return None;
        }
        let keep = ["ar", "ti", "al", "length"];
        let mut out: Vec<String> =
            self.headers.iter().filter(|h| keep.contains(&h.0.as_str())).map(|(k, v)| header(k, v)).collect();
        out.push(format!("[lang:{lang}]"));
        out.push(format!("[re:{TRANSLATION_TAG}]"));
        out.push(format!("[#:original {}]", content_hash(order.iter().map(|&i| self.rows[i].text.as_str()))));
        out.extend(shift(self.offset).filter(|_| self.synced()));
        out.push(String::new());
        out.extend(order.iter().zip(tr).map(|(&i, tr)| match self.rows[i].t {
            Some(t) => format!("[{}]{tr}", stamp(t)),
            None => tr,
        }));
        Ok::<_, ()>(out.join("\n") + "\n").ok()
    }

    /// Grava a letra (se `original` mudou) e as traduções mudadas. Se a letra mudou, todas as
    /// traduções são regravadas, porque a ordem e a marca do original mudam junto.
    pub fn save(&self, audio: &Path, original: bool, changed: &HashSet<String>) -> Result<(), String> {
        if original {
            lyrics::save(audio, &self.lrc()?)?;
        }
        for (lang, _) in LANGS.iter().filter(|(k, _)| self.trans.contains_key(*k) && (original || changed.contains(*k))) {
            let path = lyrics::translation_path(audio, lang);
            match self.translation(lang) {
                Some(text) => write_atomic(&path, &text)?,
                // só apaga o arquivo se a pessoa esvaziou a tradução
                None if changed.contains(*lang) && path.is_file() => {
                    std::fs::remove_file(&path).map_err(|e| format!("não foi possível apagar a tradução ({e})"))?
                }
                None => {}
            }
        }
        Ok(())
    }
}

// ---------------------------------------------------------------- colar a tradução
fn pasted(text: &str) -> Vec<String> {
    let text = clean(&text.chars().take(MAX_CHARS).collect::<String>());
    let title = |l: &str| l.starts_with('[') && l.find(']') == Some(l.len() - 1); // "[Refrão]"
    text.split('\n')
        .map(|l| l.split_whitespace().collect::<Vec<_>>().join(" "))
        .filter(|l| !l.is_empty() && l != "♪" && !title(l))
        .collect()
}

/// Para comparar: minúsculas, sem acentos nem pontuação.
fn simple(s: &str) -> Vec<char> {
    let s: String = s.to_lowercase().replace('ß', "ss").nfkd().filter(|c| !is_combining_mark(*c)).collect();
    let s: String = s
        .chars()
        .filter(|c| !matches!(c, '’' | '\''))
        .map(|c| if c.is_alphanumeric() { c } else { ' ' })
        .collect();
    s.split_whitespace().collect::<Vec<_>>().join(" ").chars().collect()
}

/// Só a tradução: uma linha por frase, na ordem. Com a letra original do mesmo site: compara as
/// frases, o que resolve refrão escrito uma vez só e frases quebradas de outro jeito.
pub fn paste(texts: &[String], translation: &str, original: &str) -> Result<Translation, String> {
    let (tr, orig) = (pasted(translation), pasted(original));
    if tr.is_empty() {
        return Err("cole a tradução na primeira caixa".into());
    }
    let slots: Vec<usize> = (0..texts.len()).filter(|&i| !matches!(texts[i].trim(), "" | "♪")).collect();
    let n = texts.len();
    let mut out = Translation { tr: vec![String::new(); n], check: vec![false; n], extra: vec![] };
    if orig.is_empty() {
        for (&i, l) in slots.iter().zip(&tr) {
            out.tr[i] = l.clone();
        }
        out.extra = tr.into_iter().skip(slots.len()).collect();
        return Ok(out);
    }

    let pairs = orig.len().min(tr.len());
    let src: Vec<Vec<char>> = orig[..pairs].iter().map(|l| simple(l)).collect();
    let join = |a: &[char], b: &[char]| [a, &[' '], b].concat();
    // candidatos: cada linha colada e cada par de vizinhas (frase quebrada em duas no site)
    let mut cands: Vec<(Vec<char>, usize, usize)> =
        (0..pairs).filter(|&j| !src[j].is_empty()).map(|j| (src[j].clone(), j, 1)).collect();
    cands.extend(
        (1..pairs).filter(|&j| !src[j - 1].is_empty() && !src[j].is_empty()).map(|j| (join(&src[j - 1], &src[j]), j - 1, 2)),
    );
    type Ranked = Vec<(f64, usize, usize)>;
    let mut cache: HashMap<Vec<char>, Ranked> = HashMap::new();
    let mut best = |key: &[char]| -> Ranked {
        cache
            .entry(key.to_vec())
            .or_insert_with(|| {
                let mut r: Ranked = cands.iter().map(|(c, j, k)| (similarity(key, c), *j, *k)).collect();
                r.sort_by(|a, b| b.0.total_cmp(&a.0));
                r
            })
            .clone()
    };
    // no empate (o mesmo verso repetido no site), a que vem logo depois da última usada
    let pick = |r: &Ranked, last: i64| {
        let ties: Vec<_> = r.iter().filter(|x| x.0 >= r[0].0 - 1e-9).copied().collect();
        let after: Vec<_> = ties.iter().filter(|x| x.1 as i64 > last).copied().collect();
        let from = if after.is_empty() { ties } else { after };
        from.into_iter().min_by_key(|x| (x.1 as i64 - last).rem_euclid(100_000)).unwrap()
    };
    let keys: Vec<Vec<char>> = texts.iter().map(|t| simple(t)).collect();
    let mut last = -1i64;
    let mut skip = None;
    for (p, &i) in slots.iter().enumerate() {
        if skip == Some(i) || keys[i].is_empty() {
            continue;
        }
        let ranked = best(&keys[i]);
        let score = ranked.first().map_or(0.0, |r| r.0);
        // a frase pode ser a metade de uma linha do site
        if let Some(&next) = slots.get(p + 1).filter(|&&x| score < SURE && !keys[x].is_empty()) {
            let alone = best(&keys[next]).first().map_or(0.0, |r| r.0);
            let both: Ranked = best(&join(&keys[i], &keys[next])).into_iter().filter(|r| r.2 == 1).collect();
            if both.first().is_some_and(|r| r.0 >= MATCH_MIN && r.0 > score.max(alone) + 0.05) {
                let (s, j, _) = pick(&both, last);
                out.tr[i] = tr[j].clone();
                out.check[i] = s < SURE;
                out.check[next] = true; // a tradução da linha toda ficou na primeira
                skip = Some(next);
                last = j as i64;
                continue;
            }
        }
        if score < MATCH_MIN {
            continue;
        }
        let (s, j, k) = pick(&ranked, last);
        out.tr[i] = tr[j..j + k].join(" ");
        out.check[i] = s < SURE;
        last = (j + k - 1) as i64;
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{from_value, json, Value};

    /// Compara com o Python (tests/editor.json, gerado por _testes/desktop/editor.py).
    #[test]
    fn igual_ao_python() {
        let all: Value = serde_json::from_str(include_str!("../tests/editor.json")).unwrap();
        let rows = |v: &Value| -> Vec<Row> { from_value(v.clone()).unwrap() };
        for c in all["texto"].as_array().unwrap() {
            let (r, offset, headers) = read(c["text"].as_str().unwrap());
            assert_eq!(r, rows(&c["rows"]), "{}", c["text"]);
            assert_eq!(json!(offset), c["offset"]);
            assert_eq!(json!(headers), c["headers"]);
        }
        for c in all["muda"].as_array().unwrap() {
            let old: Vec<Row> = rows(&c["old"]);
            let t = Translation { tr: from_value(c["tr"].clone()).unwrap(), check: vec![false; old.len()], extra: vec![] };
            let doc = Doc { rows: old, trans: [("pt".to_string(), t)].into(), ..Default::default() };
            let new = retext(doc, c["text"].as_str().unwrap());
            assert_eq!(new.rows, rows(&c["rows"]), "{}", c["text"]);
            assert_eq!(json!(new.trans["pt"].tr), c["tr2"], "{}", c["text"]);
        }
        for c in all["cola"].as_array().unwrap() {
            let texts: Vec<String> = from_value(c["texts"].clone()).unwrap();
            let p = paste(&texts, c["trans"].as_str().unwrap(), c["orig"].as_str().unwrap()).unwrap();
            assert_eq!(json!([p.tr, p.check, p.extra]), c["out"], "{}", c["orig"]);
        }
        for c in all["grava"].as_array().unwrap() {
            let doc: Doc = from_value(c["doc"].clone()).unwrap();
            assert_eq!(doc.lrc().unwrap(), c["lrc"].as_str().unwrap());
            assert_eq!(json!(doc.translation("pt")), c["pt"]);
        }
        assert!(["texto", "muda", "cola", "grava"].iter().all(|k| all[k].as_array().unwrap().len() >= 4));
    }

    #[test]
    fn grava_so_o_que_mudou() {
        let d = std::env::temp_dir().join(format!("s2-ed-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        let a = d.join("m.mp3");
        std::fs::write(lyrics::lyrics_path(&a), "[re:LRCLIB]\n[00:01.00]Um\n[00:02.00]Dois\n").unwrap();
        let mut doc = open(&a, "X", "Y").unwrap();
        let none = HashSet::new();
        let pt: HashSet<String> = ["pt".to_string()].into();
        doc.trans.insert("pt".into(), Translation { tr: vec!["One".into(), String::new()], check: vec![false; 2], extra: vec![] });
        doc.save(&a, false, &pt).unwrap();
        assert!(!lyrics::hand_edited(&a), "só a tradução mudou: a letra não vira editada à mão");
        doc = open(&a, "X", "Y").unwrap();
        assert_eq!((doc.trans["pt"].tr[0].as_str(), doc.notes.len()), ("One", 0));
        doc.rows[0].text = "Um!".into();
        doc.save(&a, true, &none).unwrap();
        assert!(lyrics::hand_edited(&a));
        assert!(open(&a, "", "").unwrap().notes.is_empty(), "a tradução acompanha a letra nova");
        doc.trans.get_mut("pt").unwrap().tr = vec![String::new(); 2];
        doc.save(&a, false, &pt).unwrap();
        assert!(lyrics::languages(&a).is_empty(), "tradução esvaziada sai do disco");
        assert!(Doc::default().save(&a, true, &none).is_err());
        std::fs::remove_dir_all(d).unwrap();
    }
}
