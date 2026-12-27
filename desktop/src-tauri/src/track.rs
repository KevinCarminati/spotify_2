//! Música: título, artista e número tirados do nome do arquivo ("0001 - Artista - Título.mp3"),
//! com as mesmas regras do app em Python (spotify2/track.py).
use serde::Serialize;
use std::path::{Path, PathBuf};

pub const AUDIO_EXTS: [&str; 4] = ["mp3", "wav", "ogg", "flac"];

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
}

impl Track {
    pub fn new(id: String, path: PathBuf) -> Self {
        let stem = path.file_stem().unwrap_or_default().to_string_lossy().into_owned();
        let (num, artist, title) = parse_name(&stem);
        let missing = !path.is_file();
        Track { id, path, num, title, artist, duration: 0.0, cover: false, missing, scanned: false }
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
}
