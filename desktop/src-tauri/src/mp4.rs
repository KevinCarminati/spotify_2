//! M4A: quanto silêncio o próprio formato põe no começo e no fim da música. Está escrito no arquivo;
//! sem cortar, a troca de uma música para a outra teria uma pausa.
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::ops::Range;

/// Onde a música começa dentro do som guardado, e quanto dura, em segundos.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Edges {
    pub start: f64,
    pub length: f64,
}

type Part = Range<u64>;

/// O arquivo é uma árvore de blocos: tamanho, nome de 4 letras e conteúdo.
fn children(f: &mut File, of: Part) -> Vec<([u8; 4], Part)> {
    let (mut at, mut out) = (of.start, vec![]);
    while at + 8 <= of.end && out.len() < 1000 {
        let Some(h) = read::<8>(f, at) else { break };
        let (mut size, mut head) = (u32::from_be_bytes([h[0], h[1], h[2], h[3]]) as u64, 8);
        if size == 1 {
            let Some(big) = read::<8>(f, at + 8) else { break };
            (size, head) = (u64::from_be_bytes(big), 16);
        } else if size == 0 {
            size = of.end - at;
        }
        let Some(end) = at.checked_add(size).filter(|e| size >= head && *e <= of.end) else { break };
        out.push(([h[4], h[5], h[6], h[7]], at + head..end));
        at = end;
    }
    out
}

fn read<const N: usize>(f: &mut File, at: u64) -> Option<[u8; N]> {
    let mut b = [0; N];
    f.seek(SeekFrom::Start(at)).ok()?;
    f.read_exact(&mut b).ok()?;
    Some(b)
}
fn number(f: &mut File, at: u64) -> Option<u64> {
    read(f, at).map(|b| u32::from_be_bytes(b) as u64)
}
fn find(f: &mut File, of: &Part, path: &[&[u8; 4]]) -> Option<Part> {
    path.iter().try_fold(of.clone(), |part, name| children(f, part).into_iter().find(|c| c.0 == **name).map(|c| c.1))
}
/// Unidades por segundo. Na versão 1 do bloco, as datas antes dela ocupam o dobro.
fn scale(f: &mut File, header: &Part) -> Option<f64> {
    let at = if read::<1>(f, header.start)?[0] == 1 { 20 } else { 12 };
    number(f, header.start + at).filter(|n| *n > 0).map(|n| n as f64)
}

pub fn edges(f: &mut File) -> Option<Edges> {
    let size = f.metadata().ok()?.len();
    let moov = find(f, &(0..size), &[b"moov"])?;
    let song = children(f, moov.clone()).into_iter().filter(|c| &c.0 == b"trak").map(|c| c.1).find(|t| {
        find(f, t, &[b"mdia", b"hdlr"]).and_then(|h| read::<4>(f, h.start + 8)).is_some_and(|k| &k == b"soun")
    })?;
    let header = find(f, &song, &[b"mdia", b"mdhd"])?;
    let rate = scale(f, &header)?;
    let found = itunes(f, &moov, rate).or_else(|| edit(f, &moov, &song, rate))?;
    (found.length > 0.0 && (0.0..1.0).contains(&found.start)).then_some(found)
}

/// Marca do iTunes: " 00000000 atraso sobra total …", em amostras.
fn itunes(f: &mut File, moov: &Part, rate: f64) -> Option<Edges> {
    let meta = find(f, moov, &[b"udta", b"meta"])?;
    let tags = find(f, &(meta.start + 4..meta.end), &[b"ilst"])?;
    for (_, tag) in children(f, tags).into_iter().filter(|c| &c.0 == b"----") {
        let Some(name) = find(f, &tag, &[b"name"]) else { continue };
        if name.end - name.start != 12 || read::<8>(f, name.start + 4) != Some(*b"iTunSMPB") {
            continue;
        }
        let data = find(f, &tag, &[b"data"])?;
        let text = read::<44>(f, data.start + 8).filter(|_| data.end - data.start >= 52)?;
        let text = std::str::from_utf8(&text).ok()?;
        let n: Vec<u64> = text.split_whitespace().map_while(|x| u64::from_str_radix(x, 16).ok()).collect();
        return Some(Edges { start: *n.get(1)? as f64 / rate, length: *n.get(3)? as f64 / rate });
    }
    None
}

/// O jeito padrão do formato, usado pelo ffmpeg: "toque deste ponto, por tanto tempo".
fn edit(f: &mut File, moov: &Part, song: &Part, rate: f64) -> Option<Edges> {
    let header = find(f, moov, &[b"mvhd"])?;
    let units = scale(f, &header)?;
    let list = find(f, song, &[b"edts", b"elst"])?;
    let long = read::<1>(f, list.start)?[0] == 1;
    let count = number(f, list.start + 4)?;
    // com mais de um trecho, só o primeiro pode ser um intervalo vazio (-1)
    let step = if long { 20 } else { 12 };
    let mut real = vec![];
    for i in 0..count.min(3) {
        let at = list.start + 8 + i * step;
        let (length, start) = if long {
            (u64::from_be_bytes(read(f, at)?), i64::from_be_bytes(read(f, at + 8)?))
        } else {
            (number(f, at)?, i32::from_be_bytes(read(f, at + 4)?) as i64)
        };
        if start >= 0 {
            real.push(Edges { start: start as f64 / rate, length: length as f64 / units });
        }
    }
    (real.len() == 1).then(|| real[0])
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;

    fn sample(name: &str) -> std::path::PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/audio").join(name)
    }
    fn block(name: &[u8; 4], data: &[u8]) -> Vec<u8> {
        [&(data.len() as u32 + 8).to_be_bytes()[..], name, data].concat()
    }

    #[test]
    fn le_as_bordas() {
        let e = edges(&mut File::open(sample("tom.m4a")).unwrap()).unwrap();
        assert!((e.start - 1024.0 / 22050.0).abs() < 1e-6 && (e.length - 10.0).abs() < 0.002, "{e:?}");
        assert_eq!(edges(&mut File::open(sample("tom.mp3")).unwrap()), None);

        let dir = std::env::temp_dir().join(format!("s2-mp4-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let of = |name: &str, data: &[u8]| {
            std::fs::write(dir.join(name), data).unwrap();
            edges(&mut File::open(dir.join(name)).unwrap())
        };
        let mut mdhd = vec![0; 24];
        mdhd[12..16].copy_from_slice(&44100u32.to_be_bytes());
        let mdia = [block(b"mdhd", &mdhd), block(b"hdlr", b"\0\0\0\0\0\0\0\0soun\0\0\0\0")].concat();
        let trak = block(b"trak", &block(b"mdia", &mdia));
        let text = b"\0\0\0\x01\0\0\0\0 00000000 00000840 000001CA 0000000000AC4400 00000000";
        let tag = [block(b"mean", b"\0\0\0\0com.apple.iTunes"), block(b"name", b"\0\0\0\0iTunSMPB"), block(b"data", text)].concat();
        let meta = [&b"\0\0\0\0"[..], &block(b"ilst", &block(b"----", &tag))].concat();
        let moov = block(b"moov", &[trak.clone(), block(b"udta", &block(b"meta", &meta))].concat());
        let e = of("itunes.m4a", &moov).unwrap();
        assert_eq!((e.start * 44100.0, e.length), (2112.0, 256.0), "marca do iTunes");
        assert_eq!(of("sem.m4a", &block(b"moov", &trak)), None, "sem nada escrito, não corta");
        // arquivo cortado ou estragado, em qualquer ponto: não trava
        let real = std::fs::read(sample("tom.m4a")).unwrap();
        for cut in (0..3000).step_by(7) {
            let _ = of("cortado.m4a", &real[..cut]);
            let mut bad = real[..4000].to_vec();
            bad[cut] = 0xff;
            let _ = of("estragado.m4a", &bad);
        }
        std::fs::remove_dir_all(dir).unwrap();
    }
}
