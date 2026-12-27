//! Tela Organizar: acha músicas repetidas e nomes para corrigir. Aqui só se lê; quem muda é o
//! `lib.rs`, com a confirmação do usuário. A exceção é `discard`, que manda para a Lixeira.
use crate::db::{fingerprint, Res};
use crate::library::Playlist;
use crate::lyrics::{companions, lyrics_path};
use crate::track::{file_name, is_audio, norm, parse_name, Track};
use lofty::prelude::*;
use lofty::{config::ParseOptions, probe::Probe};
use regex::Regex;
use serde::Serialize;
use std::cmp::Reverse;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::LazyLock;
use unicode_normalization::UnicodeNormalization;

/// diferença de duração, em segundos, entre cópias da mesma música
const SAME: f64 = 1.0;
/// quando só a duração combina, precisa ser quase exata: com 1 s, qualquer biblioteca tem centenas de pares
const EXACT: f64 = 0.15;

#[derive(Serialize)]
pub struct Dupe {
    pub id: String,
    /// "MP3 320 kbps"
    quality: String,
    size: u64,
    /// pasta e nome do arquivo
    file: String,
    lists: Vec<String>,
    lyrics: bool,
}

#[derive(Serialize)]
pub struct Group {
    /// repetidas com certeza; senão, o usuário precisa ouvir
    pub sure: bool,
    pub why: &'static str,
    /// a sugerida para ficar vem primeiro
    pub items: Vec<Dupe>,
}

#[derive(Debug, Serialize)]
pub struct Name {
    pub id: String,
    file: String,
    /// nome sugerido; igual ao atual quando não há sugestão
    pub artist: String,
    pub title: String,
    /// None = sem sugestão
    pub new_file: Option<String>,
    pub why: String,
    /// já vem marcada
    pub on: bool,
}

// ---------------------------------------------------------------- textos
static JUNK: LazyLock<Regex> = LazyLock::new(|| {
    let word = "official|oficial|music|lyrics?|letra|v[ií]deo|videoclipe?|clipe?|[áa]udio|visuali[sz]er|hd|hq|4k|legendad[oa]";
    Regex::new(&format!(r"(?i)[(\[]\s*(?:(?:{word})\s*)+[)\]]|\b(?:128|192|256|320)\s?kbps\b")).unwrap()
});
static BRACKETS: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)\([^)]*\)|\[[^\]]*\]|\s(?:feat|ft)\.?\s.*$|\s-\s.*$").unwrap());
static ARTISTS: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)\s*[,;&]\s*|\s+(?:featuring|feat\.?|ft\.?|x)\s+").unwrap());

/// Só letras e números, sem acento nem maiúsculas (como `dup_key` no Python).
fn key(s: &str) -> String {
    let k: String = s.to_lowercase().nfkd().filter(|c| c.is_alphanumeric()).collect();
    if k.is_empty() { s.trim().to_lowercase() } else { k }
}

fn tidy(s: &str) -> String {
    let s = s.replace('_', " ");
    JUNK.replace_all(&s, " ").split_whitespace().collect::<Vec<_>>().join(" ")
}

fn artists(s: &str) -> HashSet<String> {
    ARTISTS.split(s).filter(|a| !a.trim().is_empty()).map(key).collect()
}

/// Uma ou duas letras de diferença. Se só mudam os números, são partes ("Parte 1" e "Parte 2").
fn near(a: &str, b: &str) -> bool {
    let (x, y): (Vec<char>, Vec<char>) = (a.chars().collect(), b.chars().collect());
    if x.len().min(y.len()) < 5 || x.len().abs_diff(y.len()) > 2 {
        return false;
    }
    let letters = |v: &[char]| v.iter().filter(|c| !c.is_numeric()).collect::<String>();
    if letters(&x) == letters(&y) {
        return false;
    }
    let mut row: Vec<usize> = (0..=y.len()).collect();
    for (i, c) in x.iter().enumerate() {
        let mut diagonal = row[0];
        row[0] = i + 1;
        for (j, d) in y.iter().enumerate() {
            let next = (diagonal + (c != d) as usize).min(row[j] + 1).min(row[j + 1] + 1);
            diagonal = std::mem::replace(&mut row[j + 1], next);
        }
    }
    row[y.len()] <= 2
}

// ---------------------------------------------------------------- repetidas
struct Song<'a> {
    t: &'a Track,
    key: String,
    /// título sem "(Remix)", "feat."…
    base: String,
    artists: HashSet<String>,
    size: u64,
    print: Option<(i64, String)>,
}

impl Song<'_> {
    /// (certeza, motivo), se as duas podem ser a mesma música
    fn relate(&self, o: &Self) -> Option<(bool, &'static str)> {
        if self.print.is_some() && self.print == o.print {
            return Some((true, "Arquivos idênticos"));
        }
        let gap = if self.t.duration > 0.0 && o.t.duration > 0.0 {
            (self.t.duration - o.t.duration).abs()
        } else {
            f64::MAX
        };
        let nameless = self.artists.is_empty() || o.artists.is_empty();
        let artist = nameless || !self.artists.is_disjoint(&o.artists);
        let same = gap <= SAME;
        if self.key == o.key {
            return match (artist, same) {
                (true, true) => Some((true, "Mesmo nome e mesma duração")),
                (true, false) => Some((false, "Mesmo nome, durações diferentes")),
                (false, true) => Some((false, "Mesmo título e mesma duração, artistas diferentes")),
                _ => None,
            };
        }
        if artist && same && (self.base == o.base || near(&self.key, &o.key)) {
            return Some((false, "Nomes parecidos e mesma duração"));
        }
        if artist && self.base == o.base {
            return Some((false, "Nomes parecidos"));
        }
        (nameless && gap <= EXACT).then_some((false, LENGTH))
    }
}
const LENGTH: &str = "Mesma duração, nomes diferentes";

fn root(up: &mut [usize], mut i: usize) -> usize {
    while up[i] != i {
        up[i] = up[up[i]];
        i = up[i];
    }
    i
}

fn quality(path: &Path) -> (bool, u32, String) {
    let ext = path.extension().unwrap_or_default().to_string_lossy().to_uppercase();
    let lossless = matches!(ext.as_str(), "FLAC" | "WAV");
    let rate = Probe::open(path).and_then(|p| p.read()).ok().and_then(|f| f.properties().audio_bitrate()).unwrap_or(0);
    let text = if lossless || rate == 0 { ext } else { format!("{ext} {rate} kbps") };
    (lossless, rate, text)
}

/// Grupos de repetidas. `distinct`: pares que o usuário disse que não são a mesma música.
pub fn duplicates(tracks: &[Track], lists: &[Playlist], distinct: &HashSet<(String, String)>) -> Vec<Group> {
    let mut songs: Vec<Song> = tracks
        .iter()
        .map(|t| {
            let title = tidy(&t.title);
            Song {
                key: key(&title),
                base: key(BRACKETS.replace_all(&title, " ").trim()),
                artists: artists(&t.artist),
                size: t.path.metadata().map_or(0, |m| m.len()),
                print: None,
                t,
            }
        })
        .collect();

    // o conteúdo só é lido quando o tamanho é igual
    let mut sizes: HashMap<u64, usize> = HashMap::new();
    songs.iter().for_each(|s| *sizes.entry(s.size).or_default() += 1);
    for s in songs.iter_mut().filter(|s| s.size > 0 && sizes[&s.size] > 1) {
        s.print = fingerprint(&s.t.path);
    }

    // só compara as que têm algo em comum: tamanho, título ou duração
    let mut pairs: BTreeMap<(usize, usize), (bool, &'static str)> = BTreeMap::new();
    let pair_id = |a: usize, b: usize| pair(&tracks[a].id, &tracks[b].id);
    let mut compare = |a: usize, b: usize| {
        if let Some(r) = songs[a].relate(&songs[b]).filter(|_| !distinct.contains(&pair_id(a, b))) {
            pairs.insert((a.min(b), a.max(b)), r);
        }
    };
    let mut boxes: HashMap<(u8, String), Vec<usize>> = HashMap::new();
    for (i, s) in songs.iter().enumerate() {
        boxes.entry((0, s.key.clone())).or_default().push(i);
        boxes.entry((1, s.base.clone())).or_default().push(i);
        if let Some((n, h)) = &s.print {
            boxes.entry((2, format!("{n}{h}"))).or_default().push(i);
        }
    }
    for b in boxes.values() {
        b.iter().enumerate().for_each(|(n, i)| b[n + 1..].iter().for_each(|j| compare(*i, *j)));
    }
    let mut timed: Vec<usize> = (0..songs.len()).filter(|i| songs[*i].t.duration > 0.0).collect();
    timed.sort_by(|a, b| songs[*a].t.duration.total_cmp(&songs[*b].t.duration));
    for (n, i) in timed.iter().enumerate() {
        let close = timed[n + 1..].iter().take_while(|j| songs[**j].t.duration - songs[*i].t.duration <= SAME);
        close.for_each(|j| compare(*i, *j));
    }

    let mut up: Vec<usize> = (0..songs.len()).collect();
    for ((a, b), _) in pairs.iter().filter(|p| p.1 .0) {
        let (a, b) = (root(&mut up, *a), root(&mut up, *b));
        up[a] = b;
    }
    let mut sets: BTreeMap<usize, Vec<usize>> = BTreeMap::new();
    for i in pairs.keys().flat_map(|(a, b)| [*a, *b]).collect::<HashSet<_>>() {
        sets.entry(root(&mut up, i)).or_default().push(i);
    }

    // a melhor de cada grupo: sem perdas, mais kbps, em mais playlists, com letra, com capa
    let info: HashMap<usize, _> = sets.values().flatten().map(|&i| (i, quality(&songs[i].t.path))).collect();
    let within = |i: usize| -> Vec<String> {
        let name = |p: &Playlist| if p.favorites { "Favoritas".into() } else { p.name.clone() };
        lists.iter().filter(|p| p.tracks.contains(&tracks[i].id)).map(name).collect()
    };
    let has_lyrics = |i: usize| lyrics_path(&tracks[i].path).is_file();
    let sorted = |mut v: Vec<usize>| {
        v.sort_by_cached_key(|&i| {
            let q = &info[&i];
            (Reverse((q.0, q.1, within(i).len(), has_lyrics(i), tracks[i].cover)), norm(&tracks[i].path))
        });
        v
    };
    for v in sets.values_mut() {
        *v = sorted(std::mem::take(v));
    }

    let mut out: Vec<(bool, &'static str, Vec<usize>)> = vec![];
    for v in sets.values().filter(|v| v.len() > 1) {
        let whys: HashSet<_> = pairs.iter().filter(|((a, b), r)| r.0 && v.contains(a) && v.contains(b)).map(|p| p.1 .1).collect();
        let why = if whys.len() == 1 { whys.into_iter().next().unwrap() } else { "Mesma música" };
        out.push((true, why, v.clone()));
    }
    // nas dúvidas, cada grupo de repetidas entra só com a melhor
    let mut doubts: BTreeMap<(usize, usize), &'static str> = BTreeMap::new();
    for ((a, b), (_, why)) in pairs.iter().filter(|p| !p.1 .0) {
        let (a, b) = (root(&mut up, *a), root(&mut up, *b));
        let refused = || sets[&a].iter().any(|x| sets[&b].iter().any(|y| distinct.contains(&pair_id(*x, *y))));
        if a != b && !refused() {
            let w = doubts.entry((a.min(b), a.max(b))).or_insert(why);
            if *w == LENGTH {
                *w = why;
            }
        }
    }
    let mut join: Vec<usize> = (0..songs.len()).collect();
    for ((a, b), _) in doubts.iter().filter(|d| *d.1 != LENGTH) {
        let (a, b) = (root(&mut join, *a), root(&mut join, *b));
        join[a] = b;
    }
    let mut similar: BTreeMap<usize, (HashSet<&'static str>, HashSet<usize>)> = BTreeMap::new();
    let mut by_length = vec![];
    for ((a, b), why) in &doubts {
        if *why != LENGTH {
            let g = similar.entry(root(&mut join, *a)).or_default();
            g.0.insert(why);
            g.1.extend([sets[a][0], sets[b][0]]);
        } else if root(&mut join, *a) != root(&mut join, *b) {
            by_length.push((false, LENGTH, sorted(vec![sets[a][0], sets[b][0]])));
        }
    }
    for (whys, v) in similar.into_values() {
        let why = if whys.len() == 1 { whys.into_iter().next().unwrap() } else { "Nomes parecidos" };
        out.push((false, why, sorted(v.into_iter().collect())));
    }
    out.extend(by_length);
    out.sort_by_cached_key(|(sure, why, v)| (!sure, *why == LENGTH, songs[v[0]].key.clone()));

    let copy = |i: usize| Dupe {
        id: tracks[i].id.clone(),
        quality: info[&i].2.clone(),
        size: songs[i].size,
        file: short(&tracks[i].path),
        lists: within(i),
        lyrics: has_lyrics(i),
    };
    out.into_iter().map(|(sure, why, v)| Group { sure, why, items: v.into_iter().map(copy).collect() }).collect()
}

/// Par de IDs, sempre na mesma ordem.
pub fn pair(a: &str, b: &str) -> (String, String) {
    (a.min(b).to_string(), a.max(b).to_string())
}

fn file_of(path: &Path) -> String {
    path.file_name().unwrap_or_default().to_string_lossy().into_owned()
}
fn short(path: &Path) -> String {
    match path.parent().and_then(Path::file_name) {
        Some(dir) => format!("{}\\{}", dir.to_string_lossy(), file_of(path)),
        None => file_of(path),
    }
}

// ---------------------------------------------------------------- nomes
fn tags(path: &Path) -> Option<(String, String)> {
    let f = Probe::open(path).ok()?.options(ParseOptions::new().read_properties(false)).read().ok()?;
    let tag = f.primary_tag().or_else(|| f.first_tag())?;
    Some((tidy(&tag.artist()?), tidy(&tag.title()?))).filter(|(a, t)| !a.is_empty() && !t.is_empty())
}

/// Nomes para corrigir: artista escrito de mais de um jeito, sobras de site e sem artista.
pub fn names(tracks: &[Track]) -> Vec<Name> {
    // o jeito mais usado de escrever cada artista
    let mut ways: HashMap<String, HashMap<String, usize>> = HashMap::new();
    for t in tracks {
        let clean = tidy(&t.artist);
        for a in ARTISTS.split(&clean).filter(|a| !a.is_empty()) {
            *ways.entry(key(a)).or_default().entry(a.to_string()).or_default() += 1;
        }
    }
    let best: HashMap<String, String> = ways
        .into_iter()
        .map(|(k, w)| {
            let capitals = |s: &str| s.split(' ').filter(|w| w.chars().next().is_some_and(char::is_uppercase)).count();
            let shouting = |s: &str| !s.chars().any(char::is_lowercase);
            let top = w.into_iter().max_by_key(|(s, n)| (*n, !shouting(s), capitals(s), Reverse(s.clone())));
            (k, top.unwrap().0)
        })
        .collect();

    let mut out = vec![];
    for t in tracks {
        let (mut artist, mut title) = (tidy(&t.artist), tidy(&t.title));
        let mut why = vec![];
        if artist != t.artist || title != t.title {
            why.push("Sobras no nome");
        }
        let mut on = true;
        if artist.is_empty() {
            let (_, a, s) = parse_name(&title.replace(" – ", " - ").replace(" — ", " - "));
            if !a.is_empty() && !s.is_empty() {
                (artist, title) = (a, s);
                why.push("Artista e título estavam juntos");
            } else if let Some(found) = tags(&t.path) {
                (artist, title) = found;
                why.push("Sem artista; sugestão tirada dos dados do arquivo");
            } else {
                why.push("Sem artista");
            }
            on = false; // é palpite: o usuário confere antes
        } else {
            let mut fixed = String::new();
            let mut at = 0;
            let ends = ARTISTS.find_iter(&artist).map(|m| (m.start(), m.end())).chain([(artist.len(), artist.len())]);
            for (start, end) in ends {
                let one = &artist[at..start];
                fixed += best.get(&key(one)).map_or(one, |b| b);
                fixed += &artist[start..end];
                at = end;
            }
            if fixed != artist {
                artist = fixed;
                why.push("Artista escrito de mais de um jeito");
            }
        }
        if why.is_empty() {
            continue;
        }
        let changed = artist != t.artist || title != t.title;
        let new_file = if changed { file_name(t, &artist, &title).ok() } else { None };
        if new_file.is_none() {
            if !t.artist.is_empty() {
                continue; // sem um nome válido para sugerir
            }
            (artist, title) = (t.artist.clone(), t.title.clone());
        }
        on &= new_file.is_some();
        out.push(Name { id: t.id.clone(), file: file_of(&t.path), artist, title, new_file, why: why.join(" · "), on });
    }
    out.sort_by_cached_key(|n| (!n.on, n.new_file.is_none(), n.artist.to_lowercase(), n.title.to_lowercase()));
    out
}

// ---------------------------------------------------------------- Lixeira
/// Manda as repetidas para a Lixeira, com a letra e as traduções. Se a que fica não tiver letra,
/// herda a da primeira que tiver. Erro = nada mudou.
pub fn discard(keep: &Path, gone: &[PathBuf]) -> Res<()> {
    let mut copied = vec![];
    let undo = |copied: &[PathBuf]| copied.iter().for_each(|p| drop(std::fs::remove_file(p)));
    if !lyrics_path(keep).is_file() {
        if let Some(from) = gone.iter().find(|g| lyrics_path(g).is_file()) {
            for (from, to) in companions(from).into_iter().zip(companions(keep)) {
                if from.is_file() && !to.exists() {
                    copied.push(to.clone());
                    if let Err(e) = std::fs::copy(&from, &to) {
                        undo(&copied);
                        return Err(format!("não foi possível copiar a letra ({e})"));
                    }
                }
            }
        }
    }
    trash(gone).inspect_err(|_| undo(&copied))
}

/// Manda as músicas para a Lixeira, com a letra e as traduções.
pub fn trash(gone: &[PathBuf]) -> Res<()> {
    let leaving: HashSet<String> = gone.iter().map(|p| norm(p)).collect();
    let mut files = vec![];
    for g in gone {
        files.push(g.clone());
        // outra música com o mesmo nome (.mp3 e .flac) usa a mesma letra: ela fica
        let stem = g.with_extension("");
        let shared = std::fs::read_dir(g.parent().unwrap_or(g)).into_iter().flatten().flatten().any(|e| {
            let p = e.path();
            is_audio(&p) && !leaving.contains(&norm(&p)) && norm(&p.with_extension("")) == norm(&stem)
        });
        if !shared {
            files.extend(companions(g).into_iter().filter(|p| p.is_file()));
        }
    }
    let mut seen = HashSet::new();
    files.retain(|p| seen.insert(norm(p)));
    recycle(&files)
}

/// Lixeira do Windows. Com SPOTIFY2_SEM_LIXEIRA=1 (testes), apaga direto, como no Python.
pub fn recycle(files: &[PathBuf]) -> Res<()> {
    if std::env::var_os("SPOTIFY2_SEM_LIXEIRA").is_some_and(|v| v == "1") {
        return files.iter().try_for_each(std::fs::remove_file).map_err(|e| format!("não foi possível apagar ({e})"));
    }
    #[cfg(windows)]
    {
        use std::os::windows::ffi::OsStrExt;
        use windows::Win32::UI::Shell::{
            SHFileOperationW, FOF_ALLOWUNDO, FOF_NOCONFIRMATION, FOF_NOERRORUI, FOF_SILENT, FOF_WANTNUKEWARNING,
            FO_DELETE, SHFILEOPSTRUCTW,
        };
        let mut list: Vec<u16> = files.iter().flat_map(|p| p.as_os_str().encode_wide().chain([0])).collect();
        list.push(0);
        let mut op = SHFILEOPSTRUCTW {
            wFunc: FO_DELETE,
            pFrom: windows::core::PCWSTR(list.as_ptr()),
            // WANTNUKEWARNING: num disco sem Lixeira, o Windows pergunta em vez de apagar de vez
            fFlags: (FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_SILENT | FOF_NOERRORUI | FOF_WANTNUKEWARNING).0 as u16,
            ..Default::default()
        };
        let code = unsafe { SHFileOperationW(&mut op) };
        if code == 0 && !op.fAnyOperationsAborted.as_bool() && !files.iter().any(|p| p.exists()) {
            return Ok(());
        }
        Err(format!("não foi possível mandar para a Lixeira (código {code})"))
    }
    #[cfg(not(windows))]
    Err("sem Lixeira neste sistema".into())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dir(name: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("s2-org-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        d
    }
    fn songs(d: &Path, list: &[(&str, f64)]) -> Vec<Track> {
        list.iter()
            .enumerate()
            .map(|(i, (name, dur))| {
                let p = d.join(name);
                if !p.exists() {
                    std::fs::write(&p, "x".repeat(i + 1)).unwrap(); // tamanhos diferentes
                }
                let mut t = Track::new(i.to_string(), p);
                t.duration = *dur;
                t
            })
            .collect()
    }
    fn show(g: &[Group]) -> Vec<String> {
        g.iter()
            .map(|g| {
                let mut ids: Vec<_> = g.items.iter().map(|c| c.id.as_str()).collect();
                ids.sort();
                format!("{}{} {}", if g.sure { "=" } else { "?" }, ids.join(","), g.why)
            })
            .collect()
    }

    #[test]
    fn acha_repetidas() {
        let d = dir("dup");
        let t = songs(&d, &[
            ("0001 - Kendrick Lamar - Not Like Us.mp3", 274.0),
            ("Kendrick lamar - Not like us (Official Video).flac", 274.4),
            ("A - Intro.mp3", 60.0),
            ("B - Intro.mp3", 90.0),
            ("Ye - Carnival.mp3", 200.0),
            ("Ye - Carnival (Remix).mp3", 240.0),
            ("Playboi Carti - BACKR00MS.mp3", 150.0),
            ("Playboi Carti - BACKROOMS.mp3", 150.5),
            ("C - Parte 1.mp3", 180.0),
            ("C - Parte 2.mp3", 180.0),
            ("The Weeknd - Timeless.mp3", 256.05),
            ("faixa 07.mp3", 256.1),
            ("D - Outra.mp3", 256.9),
        ]);
        let mut no = HashSet::new();
        assert_eq!(show(&duplicates(&t, &[], &no)), [
            "=0,1 Mesmo nome e mesma duração",
            "?6,7 Nomes parecidos e mesma duração",
            "?4,5 Nomes parecidos",
            "?10,11 Mesma duração, nomes diferentes",
        ]);
        assert_eq!(duplicates(&t, &[], &no)[0].items[0].id, "1", "a sem perdas é a sugerida");
        no.extend([pair("1", "0"), pair("4", "5")]);
        assert_eq!(show(&duplicates(&t, &[], &no)).len(), 2, "“não são repetidas” não volta");
    }

    #[test]
    fn arquivos_identicos_com_nomes_diferentes() {
        let d = dir("igual");
        for n in ["A - Um.mp3", "B - Dois.mp3", "C - Tres.mp3"] {
            std::fs::write(d.join(n), if n.starts_with('C') { "outro tam" } else { "conteudos" }).unwrap();
        }
        let t = songs(&d, &[("A - Um.mp3", 0.0), ("B - Dois.mp3", 0.0), ("C - Tres.mp3", 0.0)]);
        assert_eq!(show(&duplicates(&t, &[], &HashSet::new())), ["=0,1 Arquivos idênticos"]);
    }

    #[test]
    fn sugere_nomes() {
        let d = dir("nomes");
        let t = songs(&d, &[
            ("0001 - Playboi Carti - POP OUT.mp3", 1.0),
            ("0002 - Travis Scott, Playboi Carti - FE!N.mp3", 1.0),
            ("0016 - Playboi carti, Travis Scott - 2024.mp3", 1.0),
            ("Drake - FAMILY_MATTERS (Official Video).mp3", 1.0),
            ("Ye – Carnival.mp3", 1.0),
            ("faixa 07.mp3", 1.0),
            ("Tyler, The Creator - EARFQUAKE (Live Video 2019).mp3", 1.0),
        ]);
        let got: Vec<_> = names(&t).into_iter().map(|n| (n.id, n.new_file.unwrap_or_default(), n.on)).collect();
        let want = [
            ("3", "Drake - FAMILY MATTERS.mp3", true),
            ("2", "0016 - Playboi Carti, Travis Scott - 2024.mp3", true),
            ("4", "Ye - Carnival.mp3", false),
            ("5", "", false),
        ];
        assert_eq!(got, want.map(|(a, b, c)| (a.to_string(), b.to_string(), c)));
    }

    #[test]
    fn descartar_leva_a_letra() {
        std::env::set_var("SPOTIFY2_SEM_LIXEIRA", "1");
        let d = dir("lixo");
        let p = |n: &str| d.join(n);
        let w = |n: &str| std::fs::write(p(n), n).unwrap();
        for n in ["fica.flac", "sai.mp3", "sai.lrc", "sai.pt.lrc", "x.mp3", "x.flac", "x.lrc"] {
            w(n);
        }
        discard(&p("fica.flac"), &[p("sai.mp3")]).unwrap();
        assert_eq!(std::fs::read_to_string(p("fica.lrc")).unwrap(), "sai.lrc");
        assert!(p("fica.pt.lrc").exists() && !p("sai.mp3").exists() && !p("sai.lrc").exists());
        discard(&p("x.flac"), &[p("x.mp3")]).unwrap();
        assert!(p("x.lrc").exists() && !p("x.mp3").exists(), "a letra é das duas: fica");
        w("com.mp3");
        w("com.lrc");
        assert!(discard(&p("nova.mp3"), &[p("com.mp3"), p("nao-existe.mp3")]).is_err());
        assert!(!p("nova.lrc").exists(), "falhou: a letra copiada não fica para trás");
    }
}
