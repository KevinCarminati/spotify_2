//! Capas guardadas pelo app: uma imagem por álbum, em `capas/`. O que chega é tratado como suspeito:
//! só JPEG ou PNG de verdade, aberto com limites, e o que fica no disco é sempre uma cópia nova.
use crate::db::Res;
use image::metadata::Orientation;
use image::{codecs::jpeg::JpegEncoder, imageops::FilterType, DynamicImage, ImageDecoder, ImageFormat, ImageReader, Limits, Rgb, RgbImage};
use serde::Serialize;
use sha1::{Digest, Sha1};
use std::collections::HashSet;
use std::io::{Cursor, Read};
use std::path::{Path, PathBuf};

const MAX_FILE: u64 = 15 * 1024 * 1024;
const MAX_SIDE: u32 = 8000;
const SIDE: u32 = 800;
const QUALITY: u8 = 85;

/// Uma capa aceita, e quanto ela diminuiu.
#[derive(Debug, Serialize)]
pub struct Accepted {
    pub art: String,
    /// largura, altura e bytes
    from: (u32, u32, usize),
    to: (u32, u32, usize),
}

pub fn valid(art: &str) -> bool {
    art.len() == 16 && art.bytes().all(|b| b.is_ascii_hexdigit())
}
pub fn path(dir: &Path, art: &str) -> Option<PathBuf> {
    valid(art).then(|| dir.join(format!("{art}.jpg"))).filter(|p| p.is_file())
}

pub fn read(file: &Path) -> Res<Vec<u8>> {
    let open = |e: std::io::Error| format!("não foi possível abrir a imagem ({e})");
    let mut data = vec![];
    std::fs::File::open(file).map_err(open)?.take(MAX_FILE + 1).read_to_end(&mut data).map_err(open)?;
    Ok(data)
}

/// Confere, corta no quadrado do meio, reduz e grava a cópia. Imagem menor que o limite não é aumentada.
pub fn accept(dir: &Path, data: &[u8]) -> Res<Accepted> {
    if data.len() as u64 > MAX_FILE {
        return Err("a imagem passa de 15 MB".into());
    }
    let format = match data {
        [0xff, 0xd8, 0xff, ..] => ImageFormat::Jpeg,
        [0x89, b'P', b'N', b'G', b'\r', b'\n', 0x1a, b'\n', ..] => ImageFormat::Png,
        _ => return Err("o conteúdo não é uma imagem JPEG ou PNG".into()),
    };
    let broken = |_| "a imagem está estragada ou é grande demais".to_string();
    let mut reader = ImageReader::with_format(Cursor::new(data), format);
    let mut limits = Limits::default();
    limits.max_image_width = Some(MAX_SIDE);
    limits.max_image_height = Some(MAX_SIDE);
    limits.max_alloc = Some(400 * 1024 * 1024);
    reader.limits(limits);
    let mut dec = reader.into_decoder().map_err(broken)?;
    let turn = dec.orientation().unwrap_or(Orientation::NoTransforms);
    let mut img = DynamicImage::from_decoder(dec).map_err(broken)?;
    img.apply_orientation(turn); // foto tirada com o celular de lado
    let (w, h) = (img.width(), img.height());
    let side = w.min(h);
    if side < 16 {
        return Err("a imagem é pequena demais".into());
    }
    let img = img.crop_imm((w - side) / 2, (h - side) / 2, side, side);
    let to = side.min(SIDE);
    let img = if to < side { img.resize_exact(to, to, FilterType::Lanczos3) } else { img };
    // JPEG não tem transparência: o fundo vira branco
    let mut flat = RgbImage::new(to, to);
    for (x, y, p) in img.to_rgba8().enumerate_pixels() {
        let a = p[3] as u32;
        flat.put_pixel(x, y, Rgb([0, 1, 2].map(|i| ((p[i] as u32 * a + 255 * (255 - a)) / 255) as u8)));
    }
    let mut out = vec![];
    flat.write_with_encoder(JpegEncoder::new_with_quality(&mut out, QUALITY)).map_err(broken)?;
    let art: String = Sha1::digest(&out)[..8].iter().map(|b| format!("{b:02x}")).collect();
    let save = || {
        std::fs::create_dir_all(dir)?;
        let tmp = dir.join(format!("{art}.{:x}.tmp", rand::random::<u32>()));
        std::fs::write(&tmp, &out)?;
        std::fs::rename(&tmp, dir.join(format!("{art}.jpg")))
    };
    save().map_err(|e: std::io::Error| format!("não foi possível guardar a capa ({e})"))?;
    Ok(Accepted { art, from: (w, h, data.len()), to: (to, to, out.len()) })
}

/// Apaga as capas que nenhum álbum usa mais, e as miniaturas delas.
pub fn clean(dir: &Path, thumbs: &Path, used: &HashSet<String>) {
    for e in std::fs::read_dir(dir).into_iter().flatten().flatten() {
        let name = e.file_name().to_string_lossy().into_owned();
        let art = name.split('.').next().unwrap_or_default();
        if valid(art) && (name.ends_with(".tmp") || name.ends_with(".jpg") && !used.contains(art)) {
            let _ = std::fs::remove_file(e.path());
            for s in crate::covers::SIZES {
                let _ = std::fs::remove_file(thumbs.join(format!("capa-{art}-{s}.jpg")));
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dir(name: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("s2-capas-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        d
    }
    fn encode(img: &DynamicImage, f: ImageFormat) -> Vec<u8> {
        let mut out = Cursor::new(vec![]);
        img.write_to(&mut out, f).unwrap();
        out.into_inner()
    }

    #[test]
    fn confere_reduz_e_limpa() {
        let d = dir("aceita");
        let photo = DynamicImage::ImageRgb8(RgbImage::from_fn(1400, 1000, |x, y| Rgb([(x / 6) as u8, (y / 4) as u8, ((x * y) % 251) as u8])));
        let jpg = encode(&photo, ImageFormat::Jpeg);
        let a = accept(&d, &jpg).unwrap();
        assert_eq!((a.from.0, a.from.1, a.to.0, a.to.1), (1400, 1000, 800, 800));
        let saved = std::fs::read(path(&d, &a.art).unwrap()).unwrap();
        assert!(saved.len() == a.to.2 && saved.starts_with(&[0xff, 0xd8]) && saved != jpg);
        // a menor não aumenta, e o fundo transparente vira branco
        let clear = DynamicImage::new_rgba8(300, 200);
        let b = accept(&d, &encode(&clear, ImageFormat::Png)).unwrap();
        assert_eq!((b.to.0, b.to.1), (200, 200));
        assert!(image::open(path(&d, &b.art).unwrap()).unwrap().to_rgb8().get_pixel(5, 5).0.iter().all(|c| *c > 250));
        // o que vem junto com a imagem (texto, programa escondido) não passa para a cópia
        let mut extra = jpg.clone();
        extra.extend(b"MZ programa escondido");
        let c = accept(&d, &extra).unwrap();
        assert_eq!(c.art, a.art);
        assert!(!std::fs::read(path(&d, &c.art).unwrap()).unwrap().windows(8).any(|w| w == b"programa"));

        clean(&d, &d, &HashSet::from([b.art.clone()]));
        assert!(path(&d, &a.art).is_none() && path(&d, &b.art).is_some());
        assert!(path(&d, "../../segredo").is_none() && path(&d, "").is_none());
        std::fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn recusa_o_que_nao_e_imagem() {
        let d = dir("recusa");
        let png = encode(&DynamicImage::new_rgb8(100, 100), ImageFormat::Png);
        let mut huge = png.clone(); // diz ter 60000 x 60000, para esgotar a memória
        huge[16..24].copy_from_slice(&[0, 0, 0xea, 0x60, 0, 0, 0xea, 0x60]);
        let gif = b"GIF89a\x01\0\x01\0\0\0\0;".to_vec();
        let svg = b"<svg onload=alert(1)>".to_vec();
        for (name, data) in [("programa", b"MZ\x90\0".to_vec()), ("gif", gif), ("svg", svg), ("vazia", vec![]), ("cortada", png[..60].to_vec()), ("gigante", huge),
            ("pesada", vec![0xff; MAX_FILE as usize + 1]), ("minuscula", encode(&DynamicImage::new_rgb8(4, 4), ImageFormat::Png))] {
            assert!(accept(&d, &data).is_err(), "{name}");
        }
        assert!(!d.exists(), "nada foi gravado");
    }
}
