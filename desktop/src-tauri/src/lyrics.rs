//! Letras (`Música.lrc`) e traduções (`Música.pt.lrc`), ao lado de cada música. Lê e grava os
//! mesmos arquivos que `spotify2/lrc.py`.
use crate::track::{is_audio, norm};
use regex::Regex;
use serde::Serialize;
use sha1::{Digest, Sha1};
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::LazyLock;

const MAX_BYTES: u64 = 1024 * 1024;
pub const LANGS: [(&str, &str); 8] = [
    ("pt", "Português"), ("en", "Inglês"), ("es", "Espanhol"), ("fr", "Francês"),
    ("it", "Italiano"), ("de", "Alemão"), ("ja", "Japonês"), ("ko", "Coreano"),
];
/// marca das letras feitas à mão no editor do app em Python
const EDITOR_TAG: &str = "Spotify 2 - editor";

static TIME: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^\[([0-9]{1,3}):([0-9]{1,2})(?:[.:]([0-9]{1,3}))?\]").unwrap());
static META: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)^\[(ar|ti|al|au|by|re|ve|tool|lang|length|offset|#)\s*:(.*)\]$").unwrap());
static WORD: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"<[0-9]{1,3}:[0-9]{1,2}(?:[.:][0-9]{1,3})?>").unwrap());

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Line {
    /// segundos; None na letra sem tempos
    pub t: Option<f64>,
    pub text: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub tr: String,
}

#[derive(Clone, Debug, Serialize)]
pub struct Lyrics {
    pub synced: bool,
    /// segundos; positivo = a letra aparece antes
    pub offset: f64,
    pub lines: Vec<Line>,
}

pub fn lyrics_path(audio: &Path) -> PathBuf {
    audio.with_extension("lrc")
}
pub fn translation_path(audio: &Path, lang: &str) -> PathBuf {
    audio.with_extension(format!("{lang}.lrc"))
}
/// A letra e as traduções que uma música pode ter.
pub fn companions(audio: &Path) -> Vec<PathBuf> {
    let langs = LANGS.iter().map(|(k, _)| translation_path(audio, k));
    std::iter::once(lyrics_path(audio)).chain(langs).collect()
}
/// Os arquivos de letra das pastas, listados uma vez: com muitas músicas, perguntar ao disco por cada
/// letra e tradução possível demora, e quase nenhuma existe.
#[derive(Default)]
pub struct Listed(HashMap<PathBuf, Option<HashSet<String>>>);

/// O que o celular precisa saber da letra de uma música.
pub struct Facts {
    pub lyrics: bool,
    pub stamp: u64,
    pub languages: Vec<&'static str>,
}

impl Listed {
    /// Pode haver este arquivo? Sem conseguir listar a pasta: talvez.
    fn maybe(&mut self, path: &Path) -> bool {
        let dir = path.parent().unwrap_or(path);
        if !self.0.contains_key(dir) {
            let names = std::fs::read_dir(dir).ok().map(|all| {
                let names = all.flatten().map(|f| norm(Path::new(&f.file_name())));
                names.filter(|n| n.ends_with(".lrc")).collect()
            });
            self.0.insert(dir.to_path_buf(), names);
        }
        let name = Path::new(path.file_name().unwrap_or_default());
        self.0[dir].as_ref().is_none_or(|names| names.contains(&norm(name)))
    }

    pub fn facts(&mut self, audio: &Path) -> Facts {
        let all: Vec<_> = companions(audio).into_iter().map(|p| self.maybe(&p).then_some(p)).collect();
        let there = |p: &Option<PathBuf>| p.as_ref().is_some_and(|p| p.is_file());
        Facts {
            lyrics: there(&all[0]),
            stamp: stamp_of(&all),
            languages: LANGS.iter().zip(&all[1..]).filter(|(_, p)| there(p)).map(|(l, _)| l.0).collect(),
        }
    }
}

/// Idiomas com tradução guardada.
pub fn languages(audio: &Path) -> Vec<&'static str> {
    LANGS.iter().map(|l| l.0).filter(|k| translation_path(audio, k).is_file()).collect()
}

#[cfg(test)]
fn stamp(audio: &Path) -> u64 {
    stamp_of(&companions(audio).into_iter().map(Some).collect::<Vec<_>>())
}
/// Muda quando a letra ou uma tradução é gravada, criada ou apagada. 0 = nada. `files`: na ordem de
/// `companions`; None = não existe.
fn stamp_of(files: &[Option<PathBuf>]) -> u64 {
    let time = |p: &PathBuf| p.metadata().ok()?.modified().ok()?.duration_since(std::time::UNIX_EPOCH).ok();
    let all = files.iter().enumerate().filter_map(|(i, p)| Some((i as u64 + 1) * time(p.as_ref()?)?.as_millis() as u64));
    all.fold(0, |a, b| (a ^ b).wrapping_mul(31)) % (1 << 52)
}

/// Tira caracteres de controle (menos tab e quebra de linha).
pub fn clean(s: &str) -> String {
    s.replace("\r\n", "\n").replace('\r', "\n").chars().filter(|c| !c.is_ascii_control() || matches!(c, '\t' | '\n')).collect()
}

fn decode(data: &[u8]) -> String {
    const HIGH: [char; 32] = [
        '€', '\u{fffd}', '‚', 'ƒ', '„', '…', '†', '‡', 'ˆ', '‰', 'Š', '‹', 'Œ', '\u{fffd}', 'Ž', '\u{fffd}',
        '\u{fffd}', '‘', '’', '“', '”', '•', '–', '—', '˜', '™', 'š', '›', 'œ', '\u{fffd}', 'ž', 'Ÿ',
    ];
    match std::str::from_utf8(data.strip_prefix(b"\xef\xbb\xbf").unwrap_or(data)) {
        Ok(s) => s.to_string(),
        // não é UTF-8: arquivo antigo, em Windows-1252
        Err(_) => data
            .iter()
            .map(|&b| if (0x80..0xa0).contains(&b) { HIGH[b as usize - 0x80] } else { b as char })
            .collect(),
    }
}

pub fn read_text(path: &Path) -> Result<String, String> {
    let size = path.metadata().map_err(|_| "arquivo não encontrado")?.len();
    if size > MAX_BYTES {
        return Err("arquivo grande demais para ser uma letra (limite de 1 MB)".into());
    }
    let data = std::fs::read(path).map_err(|e| format!("não foi possível ler o arquivo ({e})"))?;
    Ok(clean(&decode(&data)))
}

/// Tempos do começo da linha e o resto do texto.
pub fn split(line: &str) -> (Vec<f64>, &str) {
    let mut rest = line.trim();
    let mut times = vec![];
    while let Some(c) = TIME.captures(rest) {
        let n = |i| c.get(i).map_or(0.0, |m| m.as_str().parse::<f64>().unwrap_or(0.0));
        let frac = c.get(3).map_or(0.0, |m| n(3) / 10f64.powi(m.len() as i32));
        times.push(n(1) * 60.0 + n(2) + frac);
        rest = &rest[c[0].len()..];
    }
    (times, rest)
}
pub fn words(s: &str) -> String {
    WORD.replace_all(s, "").trim().to_string()
}
pub fn tag(line: &str) -> Option<(String, String)> {
    META.captures(line.trim()).map(|c| (c[1].to_lowercase(), c[2].trim().to_string()))
}

pub fn parse(text: &str) -> Option<Lyrics> {
    let line = |t, text| Line { t, text, tr: String::new() };
    let (mut timed, mut plain, mut offset) = (vec![], vec![], 0.0);
    for raw in text.split('\n') {
        let (times, rest) = split(raw);
        if !times.is_empty() {
            timed.extend(times.into_iter().map(|t| line(Some(t), words(rest))));
        } else if let Some((k, v)) = tag(raw) {
            if k == "offset" {
                offset = v.parse::<i64>().map_or(offset, |ms| ms as f64 / 1000.0);
            }
        } else {
            plain.push(line(None, words(raw)));
        }
    }
    if !timed.is_empty() {
        timed.sort_by(|a, b| a.t.unwrap().total_cmp(&b.t.unwrap()));
        return Some(Lyrics { synced: true, offset, lines: timed });
    }
    let first = plain.iter().position(|l| !l.text.is_empty())?;
    let last = plain.iter().rposition(|l| !l.text.is_empty())?;
    Some(Lyrics { synced: false, offset: 0.0, lines: plain[first..=last].to_vec() })
}

pub fn load(audio: &Path) -> Result<Option<Lyrics>, String> {
    let path = lyrics_path(audio);
    if !path.is_file() {
        return Ok(None);
    }
    Ok(parse(&read_text(&path)?))
}

/// Feita à mão no editor: pede mais cuidado antes de substituir.
pub fn hand_edited(audio: &Path) -> bool {
    let text = read_text(&lyrics_path(audio)).unwrap_or_default();
    text.lines().filter_map(tag).any(|(k, v)| k == "re" && v == EDITOR_TAG)
}

/// Grava a letra ao lado da música, sem risco de deixá-la pela metade.
pub fn save(audio: &Path, text: &str) -> Result<(), String> {
    let text = clean(text);
    if text.len() as u64 > MAX_BYTES || parse(&text).is_none() {
        return Err("o arquivo não tem nenhuma linha de letra".into());
    }
    write_atomic(&lyrics_path(audio), &text)
}

/// Adianta (positivo) ou atrasa a letra inteira: só troca o `[offset:]`, o resto fica igual.
pub fn set_offset(audio: &Path, seconds: f64) -> Result<(), String> {
    let text = read_text(&lyrics_path(audio))?;
    if !parse(&text).is_some_and(|l| l.synced) {
        return Err("esta letra não tem tempos".into());
    }
    let mut lines: Vec<&str> = text.split('\n').filter(|l| tag(l).is_none_or(|(k, _)| k != "offset")).collect();
    let ms = (seconds * 1000.0).round() as i64;
    let mark = format!("[offset:{ms:+}]");
    if ms != 0 {
        lines.insert(lines.iter().take_while(|l| tag(l).is_some()).count(), &mark);
    }
    save(audio, &lines.join("\n"))
}

pub fn write_atomic(path: &Path, text: &str) -> Result<(), String> {
    let tmp = path.with_file_name(format!(".tmp_{:016x}", rand::random::<u64>()));
    std::fs::write(&tmp, text).and_then(|_| std::fs::rename(&tmp, path)).map_err(|e| {
        let _ = std::fs::remove_file(&tmp);
        format!("não foi possível gravar o arquivo ({e})")
    })
}

// ---------------------------------------------------------------- traduções
pub fn content_hash<'a>(texts: impl Iterator<Item = &'a str>) -> String {
    let texts: Vec<_> = texts.map(|t| if t.trim() == "♪" { "" } else { t.trim() }).collect();
    Sha1::digest(texts.join("\n").as_bytes()).iter().take(8).map(|b| format!("{b:02x}")).collect()
}

/// Lê a tradução guardada e põe em cada frase. Devolve se ela foi feita para outra versão da letra.
pub fn match_translation(audio: &Path, lang: &str, mut phrases: Vec<&mut Line>) -> Result<bool, String> {
    let synced = !phrases.is_empty() && phrases.iter().all(|l| l.t.is_some());
    let text = read_text(&translation_path(audio, lang))?;
    let lines: Vec<&str> = text.split('\n').collect();
    let head = lines.iter().take_while(|l| tag(l).is_some()).count();
    let mark = lines[..head]
        .iter()
        .filter_map(|l| tag(l))
        .find_map(|(k, v)| if k == "#" { v.strip_prefix("original ").map(|m| m.trim().to_string()) } else { None });
    let mut body = &lines[head..];
    if body.first().is_some_and(|l| l.trim().is_empty()) {
        body = &body[1..];
    }
    if body.last().is_some_and(|l| l.trim().is_empty()) {
        body = &body[..body.len() - 1];
    }
    let entries: Vec<(Option<f64>, String)> = body
        .iter()
        .map(|l| {
            let (times, rest) = split(l);
            (times.first().copied(), words(rest))
        })
        .collect();

    let stale = mark != Some(content_hash(phrases.iter().map(|l| l.text.as_str())));
    if !stale {
        for (l, (_, tr)) in phrases.iter_mut().zip(entries) {
            l.tr = tr;
        }
    } else if synced {
        // a letra mudou depois da tradução: recupera as frases com o mesmo tempo
        let cs = |t: f64| (t * 100.0).round() as i64;
        let mut by_time: HashMap<i64, Vec<String>> = HashMap::new();
        for (t, tr) in entries {
            if let (Some(t), false) = (t, tr.is_empty()) {
                by_time.entry(cs(t)).or_default().push(tr);
            }
        }
        for l in &mut phrases {
            if let Some(found) = l.t.and_then(|t| by_time.get_mut(&cs(t))) {
                l.tr = if found.len() > 1 { found.remove(0) } else { found[0].clone() };
            }
        }
    }
    Ok(stale)
}

/// Põe a tradução na letra do painel. Devolve um aviso para mostrar, se houver.
pub fn translate(audio: &Path, lang: &str, lyr: &mut Lyrics) -> Result<Option<&'static str>, String> {
    // na letra sem tempos, as linhas em branco (estrofes) não contam como frase
    let synced = lyr.synced;
    let phrases = lyr.lines.iter_mut().filter(|l| synced || !l.text.is_empty()).collect();
    let stale = match_translation(audio, lang, phrases)?;
    let any = lyr.lines.iter().any(|l| !l.tr.is_empty());
    Ok(match (stale, any) {
        (true, true) => Some("A tradução pode estar desatualizada: a letra mudou depois dela."),
        (true, false) => Some("A tradução guardada é de outra versão desta letra."),
        _ => None,
    })
}

// ---------------------------------------------------------------- músicas renomeadas
/// Depois que músicas mudaram de nome ou de pasta, leva a letra e as traduções junto. Duas fases,
/// porque numa renumeração o nome novo de uma pode ser o antigo de outra. Nunca substitui uma
/// letra que já está no lugar novo. Devolve quantos arquivos acompanharam.
pub fn follow(moved: &[(PathBuf, PathBuf)]) -> usize {
    let mut seen = HashSet::new();
    let mut staged = vec![];
    for (old, new) in moved {
        // outra música ainda usa o nome antigo (ex.: a mesma em .mp3 e .flac): copia
        let stem = old.file_stem();
        let shared = std::fs::read_dir(old.parent().unwrap_or(old)).into_iter().flatten().flatten().any(|e| {
            let p = e.path();
            is_audio(&p) && p.file_stem() == stem
        });
        for (from, to) in companions(old).into_iter().zip(companions(new)) {
            if norm(&from) == norm(&to) || !from.is_file() || !seen.insert(norm(&from)) {
                continue;
            }
            let tmp = from.with_file_name(format!(".tmp_{:016x}", rand::random::<u64>()));
            let ok = if shared { std::fs::copy(&from, &tmp).map(drop) } else { std::fs::rename(&from, &tmp) };
            match ok {
                Ok(()) => staged.push((tmp, from, to, shared)),
                Err(e) => eprintln!("letra {}: {e}", from.display()),
            }
        }
    }
    let mut done = 0;
    let mut back = vec![];
    for (tmp, from, to, shared) in staged {
        // em outra unidade de disco, renomear não funciona: copia e apaga
        let put = || std::fs::rename(&tmp, &to).or_else(|_| std::fs::copy(&tmp, &to).and_then(|_| std::fs::remove_file(&tmp)));
        if !to.exists() && put().is_ok() {
            done += 1;
        } else {
            back.push((tmp, from, shared));
        }
    }
    for (tmp, from, shared) in back {
        if shared || from.exists() {
            if shared {
                let _ = std::fs::remove_file(&tmp);
            }
        } else if let Err(e) = std::fs::rename(&tmp, &from) {
            eprintln!("letra {}: {e} (ficou em {})", from.display(), tmp.display());
        }
    }
    done
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dir(name: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("s2-lrc-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    /// O número tem que ser o mesmo de sempre, senão o celular busca todas as letras de novo.
    #[test]
    fn listar_a_pasta_da_o_mesmo_que_perguntar() {
        let d = dir("listar");
        for f in ["A.mp3", "a.LRC", "A.pt.lrc", "B.mp3", "B.es.lrc", "C.x.mp3", "C.x.lrc", "C.lrc", "D.mp3"] {
            std::fs::write(d.join(f), "x").unwrap();
        }
        std::fs::create_dir(d.join("D.lrc")).unwrap();
        let mut listed = Listed::default();
        for (name, lyrics, langs) in [("A", true, 1), ("B", false, 1), ("C.x", true, 0), ("D", false, 0), ("sumiu/E", false, 0)] {
            let audio = d.join(format!("{name}.mp3"));
            let f = listed.facts(&audio);
            assert_eq!((f.lyrics, f.languages.len()), (lyrics, langs), "{name}");
            assert_eq!((f.lyrics, f.stamp, f.languages), (lyrics_path(&audio).is_file(), stamp(&audio), languages(&audio)), "{name}");
        }
        std::fs::remove_dir_all(&d).unwrap();
    }

    /// Mesmos resultados do Python para os casos de tests/letras (gerado por _testes/desktop/letras.py).
    #[test]
    fn le_como_o_python() {
        let base = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/letras");
        let want: serde_json::Value =
            serde_json::from_str(&std::fs::read_to_string(base.join("esperado.json")).unwrap()).unwrap();
        for (name, w) in want.as_object().unwrap() {
            let audio = base.join(format!("{name}.mp3"));
            let mut lyr = load(&audio).unwrap();
            if let Some(l) = lyr.as_mut().filter(|_| translation_path(&audio, "pt").is_file()) {
                let note = translate(&audio, "pt", l).unwrap();
                assert_eq!(note.is_some(), w["stale"], "{name}: aviso");
            }
            let got = lyr.map(|l| serde_json::json!({
                "synced": l.synced, "offset": l.offset,
                "lines": l.lines.iter().map(|x| serde_json::json!([x.t.map(|t| (t * 1000.0).round() as i64), x.text, x.tr])).collect::<Vec<_>>(),
            }));
            assert_eq!(serde_json::to_value(got).unwrap(), w["lyrics"], "{name}");
            assert_eq!(hand_edited(&audio), w["edited"], "{name}: editada");
        }
        assert!(want.as_object().unwrap().len() >= 8);
    }

    #[test]
    fn letra_acompanha_a_musica() {
        let d = dir("segue");
        let p = |n: &str| d.join(n);
        let w = |n: &str| std::fs::write(p(n), n).unwrap();
        let r = |n: &str| std::fs::read_to_string(p(n)).unwrap_or_default();
        // renumeração trocada: 1 A <-> 2 B, com as músicas já renomeadas pelo Explorer
        for n in ["1.mp3", "2.mp3", "1.lrc", "2.lrc", "1.pt.lrc", "1.remix.lrc", "x.flac", "x.lrc", "z.lrc", "y.lrc"] {
            w(n);
        }
        let mv = |a: &str, b: &str| (p(a), p(b));
        std::fs::remove_file(p("1.mp3")).unwrap();
        std::fs::remove_file(p("2.mp3")).unwrap();
        let n = follow(&[mv("1.mp3", "2.mp3"), mv("2.mp3", "1.mp3"), mv("x.mp3", "novo.mp3"), mv("z.mp3", "y.mp3")]);
        assert_eq!(n, 4);
        assert_eq!((r("1.lrc"), r("2.lrc"), r("2.pt.lrc")), ("2.lrc".into(), "1.lrc".into(), "1.pt.lrc".into()));
        assert_eq!(r("1.remix.lrc"), "1.remix.lrc", "não é tradução");
        assert_eq!((r("x.lrc"), r("novo.lrc")), ("x.lrc".into(), "x.lrc".into()), "x.flac ainda usa: copia");
        assert_eq!((r("y.lrc"), r("z.lrc")), ("y.lrc".into(), "z.lrc".into()), "não substitui");
        assert!(!std::fs::read_dir(&d).unwrap().flatten().any(|e| e.file_name().to_string_lossy().starts_with(".tmp")));
    }

    #[test]
    fn gravar_confere_o_texto() {
        let d = dir("grava");
        let a = d.join("m.mp3");
        assert!(save(&a, "[ar:X]\n\n").is_err());
        assert!(!lyrics_path(&a).exists());
        save(&a, "[00:01.00]Oi\u{7}\r\n[00:02]Tchau").unwrap();
        assert_eq!(std::fs::read(lyrics_path(&a)).unwrap(), b"[00:01.00]Oi\n[00:02]Tchau");
    }

    #[test]
    fn ajuste_de_tempo_so_troca_o_offset() {
        let d = dir("tempo");
        let a = d.join("m.mp3");
        let now = || std::fs::read_to_string(lyrics_path(&a)).unwrap();
        save(&a, "[ar:X]\n[re:Spotify 2 - editor]\n\n[00:01.00]Oi\n").unwrap();
        set_offset(&a, 0.5).unwrap();
        assert_eq!(now(), "[ar:X]\n[re:Spotify 2 - editor]\n[offset:+500]\n\n[00:01.00]Oi\n");
        assert!(hand_edited(&a));
        set_offset(&a, -1.2).unwrap();
        assert_eq!(load(&a).unwrap().unwrap().offset, -1.2);
        assert_eq!(now().matches("offset").count(), 1);
        set_offset(&a, 0.0).unwrap();
        assert_eq!(now(), "[ar:X]\n[re:Spotify 2 - editor]\n\n[00:01.00]Oi\n");
        save(&a, "[00:01.00]Sem cabeçalho").unwrap();
        set_offset(&a, 0.3).unwrap();
        assert_eq!(now(), "[offset:+300]\n[00:01.00]Sem cabeçalho");
        save(&a, "Sem tempos").unwrap();
        assert!(set_offset(&a, 0.5).is_err());
        assert_eq!(now(), "Sem tempos");
    }
}
