//! Capas embutidas nas músicas: sempre em miniatura, guardada em disco. A imagem original nunca
//! vai para a interface (uma capa de 3000×3000 ocupa uns 36 MB depois de aberta).
use crate::db::{Db, Res};
use crate::loudness::Stamp;
use image::{codecs::jpeg::JpegEncoder, imageops::FilterType, DynamicImage, ImageReader, Limits};
use lofty::prelude::*;
use lofty::tag::ItemKey;
use lofty::{config::ParseOptions, probe::Probe};
use rusqlite::params;
use std::collections::HashMap;
use std::io::Cursor;
use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;

pub const SIZES: [u32; 2] = [96, 480];

#[derive(Clone, Debug, PartialEq)]
pub struct Info {
    pub duration: f64,
    pub cover: bool,
    pub tags: Option<Tags>,
}

/// O álbum, quando está escrito no arquivo.
#[derive(Clone, Debug, PartialEq)]
pub struct Tags {
    pub album: String,
    /// artista do álbum; vazio se não disser
    pub artist: String,
    pub year: Option<u32>,
    pub n: Option<u32>,
}

fn tags(f: &lofty::file::TaggedFile) -> Option<Tags> {
    let get = |k: ItemKey| f.tags().iter().find_map(|t| t.get_string(k)).map(str::trim).filter(|s| !s.is_empty());
    // "2020-05-01" e "3/12": só o primeiro número interessa
    let number = |s: &str| s.split(|c: char| !c.is_ascii_digit()).next().and_then(|n| n.parse::<u32>().ok()).filter(|n| *n > 0);
    Some(Tags {
        album: get(ItemKey::AlbumTitle)?.to_string(),
        artist: get(ItemKey::AlbumArtist).unwrap_or_default().to_string(),
        year: get(ItemKey::RecordingDate).or_else(|| get(ItemKey::Year)).and_then(number).filter(|y| (1000..=9999).contains(y)),
        n: get(ItemKey::TrackNumber).and_then(number).filter(|n| *n < 10000),
    })
}

fn text(e: rusqlite::Error) -> String {
    format!("leitura das músicas: {e}")
}

/// O que já foi lido de cada arquivo, para não abrir todos de novo a cada vez que o app abre. Só vale
/// enquanto o arquivo tiver o mesmo tamanho e a mesma data.
impl Db {
    /// Como a do histórico: só depois da cópia de segurança, e o app em Python a ignora.
    pub fn open_scans(&mut self) -> Res<()> {
        self.con
            .execute_batch(
                "CREATE TABLE IF NOT EXISTS scans (track_id TEXT PRIMARY KEY, size INTEGER NOT NULL, changed INTEGER NOT NULL, \
                 duration REAL NOT NULL, cover INTEGER NOT NULL, album TEXT, artist TEXT, year INTEGER, n INTEGER);",
            )
            .map_err(text)
    }

    pub fn scans(&self) -> Res<HashMap<String, (Stamp, Info)>> {
        let mut st = self
            .con
            .prepare_cached("SELECT track_id, size, changed, duration, cover, album, artist, year, n FROM scans")
            .map_err(text)?;
        let get = |r: &rusqlite::Row| {
            let (artist, year, n) = (r.get::<_, Option<String>>(6)?.unwrap_or_default(), r.get(7)?, r.get(8)?);
            let tags = r.get::<_, Option<String>>(5)?.map(|album| Tags { album, artist, year, n });
            Ok((r.get(0)?, ((r.get(1)?, r.get(2)?), Info { duration: r.get(3)?, cover: r.get(4)?, tags })))
        };
        let rows = st.query_map([], get).map_err(text)?.collect::<Result<_, _>>();
        rows.map_err(text)
    }

    /// Não aumenta a revisão: não é uma mudança do usuário "para enviar".
    pub fn save_scans(&mut self, all: &[(String, Stamp, Info)]) -> Res<()> {
        let tx = self.con.transaction().map_err(text)?;
        for (id, at, i) in all {
            let t = i.tags.as_ref();
            tx.prepare_cached("INSERT OR REPLACE INTO scans VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)")
                .and_then(|mut st| {
                    st.execute(params![
                        id, at.0, at.1, i.duration, i.cover,
                        t.map(|t| &t.album), t.map(|t| &t.artist), t.and_then(|t| t.year), t.and_then(|t| t.n)
                    ])
                })
                .map_err(text)?;
        }
        tx.commit().map_err(text)
    }
}

/// A capa como está no arquivo.
pub fn picture(path: &Path) -> Option<Vec<u8>> {
    let file = Probe::open(path).ok()?.options(ParseOptions::new().read_properties(false)).read().ok()?;
    let data = file.tags().iter().flat_map(|t| t.pictures()).next()?.data().to_vec();
    Some(data)
}

/// Duração e se tem capa.
pub fn info(path: &Path) -> Info {
    match Probe::open(path).and_then(|p| p.read()) {
        Ok(f) => Info {
            duration: f.properties().duration().as_secs_f64(),
            cover: f.tags().iter().any(|t| !t.pictures().is_empty()),
            tags: tags(&f),
        },
        Err(_) => Info { duration: 0.0, cover: false, tags: None },
    }
}

fn thumb_path(dir: &Path, id: &str, path: &Path, size: u32) -> Option<PathBuf> {
    // a data entra no nome: trocar a capa do arquivo gera outra miniatura
    let changed = path.metadata().ok()?.modified().ok()?.duration_since(UNIX_EPOCH).ok()?.as_secs();
    Some(dir.join(format!("{id}-{changed}-{size}.jpg")))
}

/// Caminho da miniatura, criando os dois tamanhos na primeira vez.
pub fn thumb(dir: &Path, id: &str, path: &Path, size: u32) -> Option<PathBuf> {
    make(dir, |s| thumb_path(dir, id, path, s), size, || picture(path))
}

/// Miniatura de uma capa guardada pelo app.
pub fn art_thumb(dir: &Path, art: &str, path: &Path, size: u32) -> Option<PathBuf> {
    make(dir, |s| Some(dir.join(format!("capa-{art}-{s}.jpg"))), size, || std::fs::read(path).ok())
}

fn make(dir: &Path, name: impl Fn(u32) -> Option<PathBuf>, size: u32, load: impl FnOnce() -> Option<Vec<u8>>) -> Option<PathBuf> {
    let file = name(size)?;
    if file.is_file() {
        return Some(file);
    }
    let mut reader = ImageReader::new(Cursor::new(load()?)).with_guessed_format().ok()?;
    let mut limits = Limits::default();
    limits.max_image_width = Some(8000);
    limits.max_image_height = Some(8000);
    limits.max_alloc = Some(256 * 1024 * 1024);
    reader.limits(limits);
    let mut img = reader.decode().ok()?;
    std::fs::create_dir_all(dir).ok()?;
    for s in SIZES.into_iter().rev() {
        img = img.resize_to_fill(s, s, FilterType::Triangle);
        let mut out = Vec::new();
        let rgb = DynamicImage::ImageRgb8(img.to_rgb8());
        rgb.write_with_encoder(JpegEncoder::new_with_quality(&mut out, 85)).ok()?;
        let dst = name(s)?;
        let tmp = dst.with_extension(format!("{:x}.tmp", rand::random::<u32>()));
        std::fs::write(&tmp, out).ok()?;
        std::fs::rename(&tmp, &dst).ok()?;
    }
    Some(file)
}

/// Cor mais marcante da capa: agrupa por matiz, com peso maior para cores vivas.
pub fn color(thumb: &Path) -> Option<[u8; 3]> {
    let img = image::open(thumb).ok()?.thumbnail(48, 48).to_rgb8();
    let mut bins = [[0f32; 4]; 12];
    let mut gray = [0f32; 4];
    for p in img.pixels() {
        let [r, g, b] = p.0.map(|v| v as f32 / 255.0);
        let (max, min) = (r.max(g).max(b), r.min(g).min(b));
        let d = max - min;
        let sat = if max > 0.0 { d / max } else { 0.0 };
        let hue = if d == 0.0 {
            0.0
        } else if max == r {
            ((g - b) / d).rem_euclid(6.0)
        } else if max == g {
            (b - r) / d + 2.0
        } else {
            (r - g) / d + 4.0
        };
        let w = sat * sat * max;
        let bin = &mut bins[((hue * 2.0) as usize).min(11)];
        for (slot, v) in [(&mut *bin, w), (&mut gray, 0.01)] {
            slot[0] += r * v;
            slot[1] += g * v;
            slot[2] += b * v;
            slot[3] += v;
        }
    }
    let best = bins.iter().max_by(|a, b| a[3].total_cmp(&b[3]))?;
    let c = if best[3] > img.pixels().len() as f32 * 0.01 { best } else { &gray };
    Some([0, 1, 2].map(|i| (c[i] / c[3] * 255.0) as u8))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn leitura_guardada_volta_igual() {
        let path = std::env::temp_dir().join(format!("s2-scans-{}.db", std::process::id()));
        let _ = std::fs::remove_file(&path);
        rusqlite::Connection::open(&path).unwrap().execute_batch(include_str!("../tests/esquema.sql")).unwrap();
        let mut db = Db::open(&path).unwrap();
        assert!(db.scans().is_err(), "sem a tabela, o app lê os arquivos");
        db.open_scans().unwrap();
        db.open_scans().unwrap();
        let rev = db.revision();
        let tags = |n| Some(Tags { album: "Álbum".into(), artist: String::new(), year: Some(1999), n });
        let song = |id: &str, at, duration, cover, tags| (id.to_string(), (10, at), Info { duration, cover, tags });
        let all = [song("a", 5, 61.25, true, tags(Some(3))), song("b", 6, 0.5, false, None), song("c", 7, 9.0, false, tags(None))];
        db.save_scans(&all).unwrap();
        let read = |db: &Db| db.scans().unwrap();
        assert_eq!(read(&db), all.iter().cloned().map(|(id, at, i)| (id, (at, i))).collect());
        db.save_scans(&[song("a", 8, 2.0, false, None)]).unwrap(); // o arquivo mudou
        assert_eq!((read(&db).len(), read(&db)["a"].clone()), (3, ((10, 8), Info { duration: 2.0, cover: false, tags: None })));
        assert_eq!(db.revision(), rev, "não é uma mudança para enviar");
        drop(db);
        let _ = std::fs::remove_file(&path);
    }
}
