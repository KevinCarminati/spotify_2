//! Volume nivelado: mede o volume percebido de cada música (EBU R128 / ITU-R BS.1770) e diz quanto
//! mudar ao tocar. Só lê os arquivos; a medida fica no banco do app.
use crate::db::{Db, Res};
use crate::player;
use rodio::Source;
use rusqlite::params;
use std::collections::HashMap;
use std::path::Path;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::Arc;
use std::time::UNIX_EPOCH;

/// Volume em que todas tocam, em LUFS. O celular usa o mesmo (celular/lib/core/player.dart).
const TARGET: f64 = -14.0;
/// Pico mais alto depois de aumentar uma música baixa, em dB: a folga evita distorção.
const CEILING: f64 = -1.0;

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Loudness {
    /// None: silêncio, ou arquivo que não abre
    pub lufs: Option<f64>,
    /// maior amostra (1,0 = o máximo do formato)
    pub peak: f64,
}

impl Loudness {
    /// Por quanto multiplicar o som desta música.
    pub fn gain(&self) -> f32 {
        let Some(lufs) = self.lufs else { return 1.0 };
        let mut db = TARGET - lufs;
        if db > 0.0 {
            let room = CEILING - 20.0 * self.peak.max(1e-6).log10();
            db = db.min(room).max(0.0);
        }
        10f64.powf(db / 20.0) as f32
    }
}

/// Muda quando o conteúdo do arquivo muda: (tamanho, data). None: não está lá.
pub type Stamp = (i64, i64);
pub fn stamp(path: &Path) -> Option<Stamp> {
    let m = path.metadata().ok()?;
    let when = m.modified().ok()?.duration_since(UNIX_EPOCH).ok()?;
    Some((m.len() as i64, when.as_secs() as i64))
}

pub fn measure(path: &Path) -> Loudness {
    let _slow = Background::enter();
    let Ok((dec, _)) = player::open(path, 0.0) else { return Loudness { lufs: None, peak: 0.0 } };
    let (channels, rate) = (dec.channels().get() as usize, dec.sample_rate().get());
    analyze(dec, channels, rate)
}

/// Enquanto existir, esta thread só usa o processador e o disco que os outros programas deixarem.
pub struct Background;
impl Background {
    pub fn enter() -> Self {
        #[cfg(windows)]
        unsafe {
            use windows::Win32::System::Threading::{GetCurrentThread, SetThreadPriority, THREAD_MODE_BACKGROUND_BEGIN};
            let _ = SetThreadPriority(GetCurrentThread(), THREAD_MODE_BACKGROUND_BEGIN);
        }
        Background
    }
}
impl Drop for Background {
    fn drop(&mut self) {
        #[cfg(windows)]
        unsafe {
            use windows::Win32::System::Threading::{GetCurrentThread, SetThreadPriority, THREAD_MODE_BACKGROUND_END};
            let _ = SetThreadPriority(GetCurrentThread(), THREAD_MODE_BACKGROUND_END);
        }
    }
}

// ---------------------------------------------------------------- medição
/// Filtro de segunda ordem, com a memória de cada canal.
struct Filter {
    b: [f64; 3],
    a: [f64; 2],
    mem: Vec<[f64; 2]>,
}

impl Filter {
    fn run(&mut self, channel: usize, x: f64) -> f64 {
        let m = &mut self.mem[channel];
        let y = self.b[0] * x + m[0];
        m[0] = self.b[1] * x - self.a[0] * y + m[1];
        m[1] = self.b[2] * x - self.a[1] * y;
        y
    }
}

/// Os dois filtros da norma, que imitam o ouvido: reforçam os agudos e cortam os graves mais fundos.
fn filters(channels: usize, rate: f64) -> [Filter; 2] {
    let mem = vec![[0.0; 2]; channels];
    let k = (std::f64::consts::PI * 1681.974450955533 / rate).tan();
    let q = 0.7071752369554196;
    let high = 10f64.powf(3.999843853973347 / 20.0);
    let mid = high.powf(0.4996667741545416);
    let a0 = 1.0 + k / q + k * k;
    let shelf = Filter {
        b: [(high + mid * k / q + k * k) / a0, 2.0 * (k * k - high) / a0, (high - mid * k / q + k * k) / a0],
        a: [2.0 * (k * k - 1.0) / a0, (1.0 - k / q + k * k) / a0],
        mem: mem.clone(),
    };
    let k = (std::f64::consts::PI * 38.13547087602444 / rate).tan();
    let q = 0.5003270373238773;
    let a0 = 1.0 + k / q + k * k;
    let pass = Filter { b: [1.0, -2.0, 1.0], a: [2.0 * (k * k - 1.0) / a0, (1.0 - k / q + k * k) / a0], mem };
    [shelf, pass]
}

fn weight(channel: usize, channels: usize) -> f64 {
    match (channels, channel) {
        (1, _) => 2.0,       // mono sai nas duas caixas
        (6, 3) => 0.0,       // o canal só de graves não entra na conta
        (6, _) if channel > 3 => 1.41,
        _ => 1.0,
    }
}

fn analyze(samples: impl Iterator<Item = f32>, channels: usize, rate: u32) -> Loudness {
    let [mut shelf, mut pass] = filters(channels, rate as f64);
    let step = rate as usize / 10; // blocos de 0,4 s, um a cada 0,1 s
    let (mut steps, mut sum, mut frames, mut channel, mut peak) = (vec![], 0.0, 0, 0, 0f32);
    for x in samples {
        peak = peak.max(x.abs());
        let y = pass.run(channel, shelf.run(channel, x as f64));
        sum += weight(channel, channels) * y * y;
        channel += 1;
        if channel == channels {
            channel = 0;
            frames += 1;
            if frames == step {
                steps.push(sum / step as f64);
                (sum, frames) = (0.0, 0);
            }
        }
    }
    let lufs = |power: f64| -0.691 + 10.0 * power.log10();
    let mean = |b: &[f64]| b.iter().sum::<f64>() / b.len() as f64;
    // o silêncio e os trechos bem mais baixos que o resto não contam
    let mut blocks: Vec<f64> = steps.windows(4).map(mean).filter(|p| lufs(*p) > -70.0).collect();
    if !blocks.is_empty() {
        let floor = lufs(mean(&blocks)) - 10.0;
        blocks.retain(|p| lufs(*p) > floor);
    }
    Loudness { lufs: (!blocks.is_empty()).then(|| lufs(mean(&blocks))), peak: peak as f64 }
}

// ---------------------------------------------------------------- na hora de tocar
/// O ajuste de uma música que está tocando; dá para mudar no meio.
#[derive(Clone)]
pub struct Level(Arc<AtomicU32>);

impl Level {
    pub fn new(gain: f32) -> Self {
        Level(Arc::new(AtomicU32::new(gain.to_bits())))
    }
    pub fn set(&self, gain: f32) {
        self.0.store(gain.to_bits(), Ordering::Relaxed);
    }
    fn get(&self) -> f32 {
        f32::from_bits(self.0.load(Ordering::Relaxed))
    }
}

/// Aplica o ajuste no som da própria música, e não no volume do player: na troca sem pausa, cada
/// uma leva o seu.
pub struct Leveled<S> {
    source: S,
    level: Level,
    now: f32,
}

impl<S> Leveled<S> {
    pub fn new(source: S, level: Level) -> Self {
        Leveled { source, now: level.get(), level }
    }
}

impl<S: Source> Iterator for Leveled<S> {
    type Item = f32;
    fn next(&mut self) -> Option<f32> {
        let x = self.source.next()?;
        let to = self.level.get();
        if self.now != to {
            // aos poucos (uns 30 ms), para não estalar
            self.now += (to - self.now) * 0.001;
            if (to - self.now).abs() < 0.0005 {
                self.now = to;
            }
        }
        Some(x * self.now)
    }
    fn size_hint(&self) -> (usize, Option<usize>) {
        self.source.size_hint()
    }
}

impl<S: Source> Source for Leveled<S> {
    fn current_span_len(&self) -> Option<usize> {
        self.source.current_span_len()
    }
    fn channels(&self) -> rodio::ChannelCount {
        self.source.channels()
    }
    fn sample_rate(&self) -> rodio::SampleRate {
        self.source.sample_rate()
    }
    fn total_duration(&self) -> Option<std::time::Duration> {
        self.source.total_duration()
    }
    fn try_seek(&mut self, pos: std::time::Duration) -> Result<(), rodio::source::SeekError> {
        self.source.try_seek(pos)
    }
}

// ---------------------------------------------------------------- banco
fn text(e: rusqlite::Error) -> String {
    format!("volume das músicas: {e}")
}

impl Db {
    /// Como a do histórico: só depois da cópia de segurança, e o app em Python a ignora.
    pub fn open_loudness(&mut self) -> Res<()> {
        self.con
            .execute_batch(
                "CREATE TABLE IF NOT EXISTS loudness (track_id TEXT PRIMARY KEY, size INTEGER NOT NULL, \
                 changed INTEGER NOT NULL, lufs REAL, peak REAL NOT NULL);",
            )
            .map_err(text)
    }

    pub fn loudness(&self) -> Res<HashMap<String, (Stamp, Loudness)>> {
        let mut st = self.con.prepare_cached("SELECT track_id, size, changed, lufs, peak FROM loudness").map_err(text)?;
        let get = |r: &rusqlite::Row| Ok((r.get(0)?, ((r.get(1)?, r.get(2)?), Loudness { lufs: r.get(3)?, peak: r.get(4)? })));
        let rows = st.query_map([], get).map_err(text)?.collect::<Result<_, _>>().map_err(text)?;
        Ok(rows)
    }

    /// Não aumenta a revisão: não é uma mudança do usuário "para enviar".
    pub fn save_loudness(&mut self, id: &str, at: Stamp, l: Loudness) -> Res<()> {
        self.con
            .execute("INSERT OR REPLACE INTO loudness VALUES (?, ?, ?, ?, ?)", params![id, at.0, at.1, l.lufs, l.peak])
            .map(drop)
            .map_err(text)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sine(hz: f64, amp: f64, channels: usize, rate: u32, secs: f64) -> Vec<f32> {
        let n = (rate as f64 * secs) as usize;
        (0..n)
            .flat_map(|i| {
                let x = amp * (std::f64::consts::TAU * hz * i as f64 / rate as f64).sin();
                std::iter::repeat_n(x as f32, channels)
            })
            .collect()
    }
    fn lufs(s: Vec<f32>, channels: usize, rate: u32) -> f64 {
        analyze(s.into_iter(), channels, rate).lufs.unwrap()
    }

    /// Casos de conferência da norma (EBU Tech 3341): 1 kHz estéreo a -23 dBFS mede -23 LUFS.
    #[test]
    fn mede_como_a_norma() {
        let amp = |db: f64| 10f64.powf(db / 20.0);
        for rate in [44100, 48000, 96000] {
            assert!((lufs(sine(1000.0, amp(-23.0), 2, rate, 10.0), 2, rate) + 23.0).abs() < 0.1, "{rate}");
        }
        assert!((lufs(sine(1000.0, amp(-23.0), 1, 48000, 10.0), 1, 48000) + 23.0).abs() < 0.1, "mono sai nas duas caixas");
        // partes baixas e silêncio não puxam a medida para baixo
        let mut s = sine(1000.0, amp(-36.0), 2, 48000, 10.0);
        s.extend(sine(1000.0, amp(-23.0), 2, 48000, 60.0));
        s.extend(sine(1000.0, amp(-36.0), 2, 48000, 10.0));
        s.extend(vec![0.0; 48000 * 2 * 20]);
        assert!((lufs(s, 2, 48000) + 23.0).abs() < 0.1);
        assert_eq!(analyze(vec![0.0f32; 96000].into_iter(), 2, 48000), Loudness { lufs: None, peak: 0.0 });
        assert_eq!(analyze(std::iter::empty(), 2, 48000).gain(), 1.0);
    }

    #[test]
    fn todos_os_formatos() {
        let base = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/audio");
        // valores do ffmpeg: -af ebur128=dualmono=true
        for (ext, want) in [("wav", -9.6), ("flac", -9.6), ("mp3", -10.0), ("ogg", -9.6), ("m4a", -9.6)] {
            let l = measure(&base.join(format!("tom.{ext}"))).lufs.unwrap();
            assert!((l - want).abs() < 0.1, "{ext}: {l}");
        }
        let lossless = measure(&base.join("alac.m4a")).lufs.unwrap(); // Apple Lossless, também em .m4a
        assert!((lossless + 9.6).abs() < 0.1, "{lossless}");
        assert_eq!(measure(&base.join("nada.mp3")).lufs, None);
    }

    #[test]
    fn quanto_mudar() {
        let g = |lufs, peak| 20.0 * Loudness { lufs: Some(lufs), peak }.gain().log10();
        assert!((g(-7.0, 1.0) + 7.0).abs() < 0.01, "alta abaixa");
        assert!((g(-20.0, 0.25) - 6.0).abs() < 0.01, "baixa com folga sobe tudo");
        assert!((g(-20.0, 0.5012) - 5.0).abs() < 0.01, "baixa com pico alto sobe até onde cabe");
        assert_eq!(g(-20.0, 1.0), 0.0, "sem folga fica como está");
    }

    #[test]
    fn desligar_volta_ao_som_original() {
        let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/audio/tom.wav");
        let raw: Vec<f32> = player::open(&path, 0.0).unwrap().0.collect();
        let level = Level::new(1.0);
        assert!(Leveled::new(player::open(&path, 0.0).unwrap().0, level.clone()).eq(raw.iter().copied()), "desligado: amostra por amostra igual");
        level.set(0.5);
        let mut s = Leveled::new(player::open(&path, 0.0).unwrap().0, level.clone());
        assert!(s.by_ref().take(20000).eq(raw[..20000].iter().map(|x| x * 0.5)));
        level.set(1.0); // desligou no meio da música
        let _ = s.by_ref().nth(19999);
        assert!(s.eq(raw[40000..].iter().copied()), "depois da passagem, igual ao original");
    }

    #[test]
    fn guarda_no_banco() {
        let dir = std::env::temp_dir().join(format!("s2-volume-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("biblioteca.db");
        rusqlite::Connection::open(&path).unwrap().execute_batch(include_str!("../tests/esquema.sql")).unwrap();
        let mut d = Db::open(&path).unwrap();
        assert!(d.loudness().is_err(), "banco sem a tabela");
        d.open_loudness().unwrap();
        let (rev, l) = (d.revision(), Loudness { lufs: Some(-9.5), peak: 0.9 });
        d.save_loudness("a", (1, 2), Loudness { lufs: None, peak: 0.0 }).unwrap();
        d.save_loudness("a", (3, 4), l).unwrap();
        d.open_loudness().unwrap();
        assert_eq!(d.loudness().unwrap(), HashMap::from([("a".to_string(), ((3, 4), l))]));
        assert_eq!(d.revision(), rev);
    }
}
