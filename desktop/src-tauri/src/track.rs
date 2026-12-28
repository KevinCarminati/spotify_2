//! Música: título, artista e número tirados do nome do arquivo ("0001 - Artista - Título.mp3"),
//! com as mesmas regras do app em Python (spotify2/track.py).
use crate::covers::Tags;
use crate::loudness::{Loudness, Stamp};
use serde::Serialize;
use std::path::{Path, PathBuf};

pub const AUDIO_EXTS: [&str; 5] = ["mp3", "wav", "ogg", "flac", "m4a"];

#[derive(Clone, Debug, Serialize)]
pub struct Track {
    pub id: String,
    #[serde(skip)]
    pub path: PathBuf,
    pub num: String,
    pub title: String,
    pub artist: String,
    pub duration: f64,
    pub cover: bool,
    pub missing: bool,
    /// duração e capa já foram lidas do arquivo
    #[serde(skip)]
    pub scanned: bool,
    /// volume medido, para nivelar; None = ainda não medida
    #[serde(skip)]
    pub loudness: Option<(Stamp, Loudness)>,
    /// capa do álbum, guardada pelo app; vale para a música sem capa própria
    pub art: Option<String>,
    /// álbum escrito no arquivo
    #[serde(skip)]
    pub tags: Option<Tags>,
    /// álbum definido no app, e o número da faixa; vale mais que o do arquivo
    #[serde(skip)]
    pub album: Option<(String, Option<u32>)>,
}

impl Track {
    pub fn new(id: String, path: PathBuf) -> Self {
        let missing = !path.is_file();
        Self::known(id, path, missing)
    }

    /// Quando já se sabe se o arquivo está lá.
    pub fn known(id: String, path: PathBuf, missing: bool) -> Self {
        let stem = path.file_stem().unwrap_or_default().to_string_lossy().into_owned();
        let (num, artist, title) = parse_name(&stem);
        Track { id, path, num, title, artist, duration: 0.0, cover: false, missing, scanned: false, loudness: None, art: None, tags: None, album: None }
    }

    /// `next` é a continuação desta no mesmo álbum? Sem o número das faixas, vale a ordem em que tocam.
    pub fn leads_to(&self, next: &Track, shuffle: bool) -> bool {
        let place = |t: &Track| match (&t.album, &t.tags) {
            (Some((id, n)), _) => Some((id.clone(), *n)),
            (None, Some(g)) => Some((format!("arquivo:{}|{}", g.album.to_lowercase(), g.artist.to_lowercase()), g.n)),
            _ => None,
        };
        let (Some((a, n)), Some((b, m))) = (place(self), place(next)) else { return false };
        a == b && n.zip(m).map_or(!shuffle, |(n, m)| m == n + 1)
    }

    pub fn order_key(&self) -> (u64, String) {
        let full = if self.artist.is_empty() {
            self.title.clone()
        } else {
            format!("{} - {}", self.artist, self.title)
        };
        (self.num.parse().unwrap_or(u64::MAX), full.to_lowercase())
    }
}

/// (número, artista, título)
pub fn parse_name(stem: &str) -> (String, String, String) {
    let s = stem.trim_start();
    let digits = s.chars().take_while(char::is_ascii_digit).count();
    let (num, title) = match s[digits..].trim_start().strip_prefix('-') {
        Some(rest) if digits > 0 => (s[..digits].to_string(), rest.trim()),
        _ => (String::new(), stem.trim()),
    };
    match title.split_once(" - ") {
        Some((a, t)) => (num, a.trim().to_string(), t.trim().to_string()),
        None => (num, String::new(), title.to_string()),
    }
}

/// Nome do arquivo com outro artista e título, mantendo o número do começo (`build_filename` no
/// Python). Recusa o que o app leria de outro jeito depois.
pub fn file_name(t: &Track, artist: &str, title: &str) -> Result<String, String> {
    let clean = |s: &str| {
        let s: String = s.chars().filter(|c| !c.is_control() && !r#"<>:"/\|?*"#.contains(*c)).collect();
        s.split_whitespace().collect::<Vec<_>>().join(" ")
    };
    let (artist, title) = (clean(artist), clean(title));
    if title.is_empty() {
        return Err("digite o título da música".into());
    }
    let song = if artist.is_empty() { title.clone() } else { format!("{artist} - {title}") };
    let stem = if t.num.is_empty() { song } else { format!("{} - {song}", t.num) };
    if parse_name(&stem) != (t.num.clone(), artist, title) {
        return Err("o traço entre espaços separa o artista do título; use só o que o app coloca".into());
    }
    let name = match t.path.extension() {
        Some(e) => format!("{stem}.{}", e.to_string_lossy()),
        None => stem,
    };
    if name.encode_utf16().count() > 200 {
        return Err("o nome ficou comprido demais".into());
    }
    Ok(name)
}

pub fn is_audio(path: &Path) -> bool {
    path.extension()
        .map(|e| e.to_string_lossy().to_lowercase())
        .is_some_and(|e| AUDIO_EXTS.contains(&e.as_str()))
}

/// Caminho normalizado para comparar. Tem que dar exatamente o mesmo que `utils.norm` no Python
/// (é a coluna `pkey` do banco), por isso usa a mesma função do Windows para as minúsculas: a do
/// Rust difere em alguns caracteres.
pub fn norm(path: &Path) -> String {
    let s = path.to_string_lossy().replace('/', "\\");
    #[cfg(windows)]
    unsafe {
        use windows::Win32::Foundation::LPARAM;
        use windows::Win32::Globalization::{LCMapStringEx, LCMAP_LOWERCASE};
        let wide: Vec<u16> = s.encode_utf16().collect();
        let mut out = vec![0u16; wide.len()];
        let name = windows::core::w!("");
        let n = LCMapStringEx(name, LCMAP_LOWERCASE, &wide, Some(&mut out), None, None, LPARAM(0));
        if n > 0 {
            return String::from_utf16_lossy(&out[..n as usize]);
        }
    }
    s.to_lowercase()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn caminho_como_no_python() {
        // valores gerados com spotify2.utils.norm
        for line in include_str!("../tests/norm.txt").lines() {
            let (from, to) = line.split_once('\t').unwrap();
            assert_eq!(norm(Path::new(from)), to);
        }
    }

    #[test]
    fn continuacao_do_album() {
        let t = |album: Option<(&str, Option<u32>)>, tag: Option<(&str, Option<u32>)>| {
            let mut t = Track::known("x".into(), "a.mp3".into(), false);
            t.album = album.map(|(a, n)| (a.into(), n));
            t.tags = tag.map(|(a, n)| Tags { album: a.into(), artist: "Z".into(), year: None, n });
            t
        };
        let tag = |a, n| t(None, Some((a, n)));
        assert!(tag("GNX", Some(3)).leads_to(&tag("gnx", Some(4)), true));
        assert!(!tag("GNX", Some(3)).leads_to(&tag("GNX", Some(5)), false), "pulou uma faixa");
        assert!(!tag("GNX", Some(1)).leads_to(&tag("DAMN", Some(2)), false));
        let hand = |n| t(Some(("id1", n)), Some(("GNX", Some(9))));
        assert!(hand(Some(1)).leads_to(&hand(Some(2)), false), "vale o que foi definido no app");
        assert!(hand(None).leads_to(&hand(None), false) && !hand(None).leads_to(&hand(None), true));
        assert!(!t(None, None).leads_to(&t(None, None), false), "sem álbum, não há continuação");
    }

    #[test]
    fn nomes_como_no_python() {
        let p = |s| {
            let (n, a, t) = parse_name(s);
            format!("{n}|{a}|{t}")
        };
        assert_eq!(p("0001 - Playboi Carti - POP OUT"), "0001|Playboi Carti|POP OUT");
        assert_eq!(p("Artista - Nome - Ao Vivo"), "|Artista|Nome - Ao Vivo");
        assert_eq!(p("12-Só título"), "12||Só título");
        assert_eq!(p("20 Min"), "||20 Min");
        assert_eq!(p("0034 - ¥$, Ye - FRIED"), "0034|¥$, Ye|FRIED");
    }

    #[test]
    fn nome_do_arquivo() {
        let n = |file: &str, a, t| file_name(&Track::new("x".into(), file.into()), a, t).unwrap_or_else(|_| "erro".into());
        assert_eq!(n("0016 - Playboi carti - 2024.MP3", "Playboi Carti", " 20:24? "), "0016 - Playboi Carti - 2024.MP3");
        assert_eq!(n("a.flac", "", "Só  título"), "Só título.flac");
        assert_eq!(n("a.mp3", "A", "Nome - Ao Vivo"), "A - Nome - Ao Vivo.mp3");
        for (a, t) in [("A", " ?"), ("A - B", "C"), ("", "20 - Min"), ("", "A - B"), ("A", &"x".repeat(200))] {
            assert_eq!(n("a.mp3", a, t), "erro", "{a}|{t}");
        }
    }
}
