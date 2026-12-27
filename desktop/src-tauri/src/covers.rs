//! Capas embutidas nas músicas: sempre em miniatura, guardada em disco. A imagem original nunca
//! vai para a interface (uma capa de 3000×3000 ocupa uns 36 MB depois de aberta).
use image::{codecs::jpeg::JpegEncoder, imageops::FilterType, DynamicImage, ImageReader, Limits};
use lofty::prelude::*;
use lofty::{config::ParseOptions, probe::Probe};
use std::io::Cursor;
use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;

pub const SIZES: [u32; 2] = [96, 480];

pub struct Info {
    pub duration: f64,
    pub cover: bool,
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
        },
        Err(_) => Info { duration: 0.0, cover: false },
    }
}

fn thumb_path(dir: &Path, id: &str, path: &Path, size: u32) -> Option<PathBuf> {
    // a data entra no nome: trocar a capa do arquivo gera outra miniatura
    let changed = path.metadata().ok()?.modified().ok()?.duration_since(UNIX_EPOCH).ok()?.as_secs();
    Some(dir.join(format!("{id}-{changed}-{size}.jpg")))
}

/// Caminho da miniatura, criando os dois tamanhos na primeira vez.
pub fn thumb(dir: &Path, id: &str, path: &Path, size: u32) -> Option<PathBuf> {
    let file = thumb_path(dir, id, path, size)?;
    if file.is_file() {
        return Some(file);
    }
    let mut reader = ImageReader::new(Cursor::new(picture(path)?)).with_guessed_format().ok()?;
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
        let dst = thumb_path(dir, id, path, s)?;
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
