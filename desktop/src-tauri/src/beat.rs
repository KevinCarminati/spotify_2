//! Corte no tempo: acha a batida, o primeiro som e o ponto em que cada música cala, e diz quando a
//! próxima deve entrar. Sem biblioteca; o método veio do protótipo (_testes/automix/analise.mjs).
use crate::loudness::{stamp, Background, Stamp};
use crate::player;
use rodio::Source;
use std::collections::HashMap;
use std::f64::consts::PI;
use std::path::{Path, PathBuf};
use std::sync::mpsc::{channel, Sender};
use std::sync::{Arc, Mutex};

const RATE: usize = 12800;
const HOP: usize = 128;
const FPS: f64 = (RATE / HOP) as f64;
const SIZE: usize = 1024;
const BANDS: usize = 20;
/// arquivos mais longos que isto (um set, um podcast) ficam com a troca normal
const LONGEST: f64 = 20.0 * 60.0;

/// Tempos em segundos, a partir do começo do arquivo.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Beat {
    pub bpm: f64,
    /// uma batida qualquer; as outras saem da velocidade
    pub first: f64,
    /// qual batida, a partir de `first`, é o primeiro tempo do compasso (0 a 3)
    pub one: i64,
    /// a mesma batida serve do começo ao fim
    pub firm: bool,
    /// primeiro som
    pub start: f64,
    /// a música calou de vez: depois só há eco e silêncio
    pub quiet: f64,
    pub end: f64,
}

/// Quando `b`, a partir do primeiro som dela, começa no relógio de `a`: depois que `a` cala, com a
/// primeira batida de uma na contagem da outra, de preferência no primeiro tempo do compasso.
pub fn entry(a: &Beat, b: &Beat) -> f64 {
    if !a.firm || !b.firm {
        return a.quiet + 0.1;
    }
    let (pa, pb) = (60.0 / a.bpm, 60.0 / b.bpm);
    let k = ((b.start - 0.03 - b.first) / pb).ceil();
    let before = b.first + k * pb - b.start; // o que soa antes da primeira batida
    let from = ((a.quiet - 0.04 + before - a.first) / pa).ceil();
    let cost = |i: i64| {
        let same = (from as i64 + i - a.one).rem_euclid(4) == (k as i64 - b.one).rem_euclid(4);
        i as f64 + if same { 0.0 } else { 1.2 }
    };
    let best = (0..4).min_by(|x, y| cost(*x).total_cmp(&cost(*y))).unwrap();
    a.first + (from + best as f64) * pa - before
}

// ---------------------------------------------------------------- em segundo plano
type Found = Arc<Mutex<HashMap<PathBuf, (Stamp, Option<Beat>)>>>;

/// Analisa as músicas pedidas, uma por vez, numa thread que dorme quando não há pedido.
#[derive(Default)]
pub struct Beats {
    found: Found,
    ask: Option<Sender<PathBuf>>,
}

impl Beats {
    pub fn want(&mut self, path: PathBuf) {
        let ask = self.ask.get_or_insert_with(|| {
            let (tx, rx) = channel::<PathBuf>();
            let found = self.found.clone();
            let work = move || {
                for path in rx {
                    let Some(at) = stamp(&path) else { continue };
                    if found.lock().unwrap().get(&path).is_some_and(|(s, _)| *s == at) {
                        continue;
                    }
                    let beat = measure(&path);
                    found.lock().unwrap().insert(path, (at, beat));
                }
            };
            let _ = std::thread::Builder::new().name("batida".into()).spawn(work);
            tx
        });
        let _ = ask.send(path);
    }
    /// None: ainda não analisada. Some(None): não deu para analisar.
    pub fn get(&self, path: &Path) -> Option<Option<Beat>> {
        self.found.lock().unwrap().get(path).map(|(_, b)| *b)
    }
}

pub fn measure(path: &Path) -> Option<Beat> {
    let _slow = Background::enter();
    let (song, duration) = player::open(path, 0.0).ok()?;
    if duration > LONGEST {
        return None;
    }
    let (channels, rate) = (song.channels().get() as usize, song.sample_rate().get() as f64);
    analyze(&resample(song, channels, rate))
}

/// Um canal só, a 12.800 amostras por segundo, sem o que passa de 6 kHz.
fn resample(song: impl Iterator<Item = f32>, channels: usize, rate: f64) -> Vec<f32> {
    const TAPS: usize = 48;
    const PHASES: usize = 256;
    let step = rate / RATE as f64;
    let cut = 0.94 / step.max(1.0); // fração da metade da taxa de entrada
    let half = (TAPS as f64 / 2.0 * step.max(1.0)).ceil() as usize;
    // filtro pronto para cada posição entre duas amostras
    let table: Vec<Vec<f32>> = (0..PHASES)
        .map(|p| {
            let at = p as f64 / PHASES as f64;
            let mut t: Vec<f64> = (0..half * 2)
                .map(|i| {
                    let x = i as f64 - (half as f64 - 1.0) - at;
                    let sinc = if x.abs() < 1e-9 { 1.0 } else { (PI * x * cut).sin() / (PI * x * cut) };
                    sinc * (0.5 + 0.5 * (PI * x / (half as f64 + 1.0)).cos())
                })
                .collect();
            let sum: f64 = t.iter().sum();
            t.iter_mut().for_each(|v| *v /= sum);
            t.into_iter().map(|v| v as f32).collect()
        })
        .collect();
    let mut mono = vec![0f32; half - 1];
    let (mut sum, mut n) = (0f32, 0);
    let mut out = vec![];
    let (mut dropped, mut next) = (0usize, 0f64);
    let mut flush = |mono: &mut Vec<f32>| {
        loop {
            let (whole, part) = (next.floor(), next.fract());
            let at = whole as usize - dropped;
            if at + half * 2 > mono.len() {
                break;
            }
            let filter = &table[(part * PHASES as f64) as usize];
            out.push(mono[at..at + half * 2].iter().zip(filter).map(|(x, f)| x * f).sum());
            next = out.len() as f64 * step;
        }
        let gone = (next.floor() as usize - dropped).min(mono.len());
        mono.drain(..gone);
        dropped += gone;
    };
    for x in song {
        sum += x;
        n += 1;
        if n == channels {
            mono.push(sum / channels as f32);
            (sum, n) = (0.0, 0);
            if mono.len() >= 1 << 16 {
                flush(&mut mono);
            }
        }
    }
    mono.extend(std::iter::repeat_n(0.0, half));
    flush(&mut mono);
    out
}

// ---------------------------------------------------------------- a conta
fn fft(re: &mut [f64], im: &mut [f64]) {
    let n = re.len();
    let mut j = 0;
    for i in 1..n {
        let mut b = n >> 1;
        while j & b != 0 {
            j ^= b;
            b >>= 1;
        }
        j ^= b;
        if i < j {
            re.swap(i, j);
            im.swap(i, j);
        }
    }
    let mut len = 2;
    while len <= n {
        let half = len / 2;
        for k in 0..half {
            let (s, c) = (-2.0 * PI * k as f64 / len as f64).sin_cos();
            for i in (k..n).step_by(len) {
                let j = i + half;
                let (x, y) = (re[j] * c - im[j] * s, re[j] * s + im[j] * c);
                (re[j], im[j]) = (re[i] - x, im[i] - y);
                re[i] += x;
                im[i] += y;
            }
        }
        len *= 2;
    }
}

/// Energia em 20 faixas, 100 vezes por segundo.
fn bands(x: &[f32]) -> Vec<[f32; BANDS]> {
    let count = (x.len() - SIZE) / HOP;
    let window: Vec<f64> = (0..SIZE).map(|i| 0.5 - 0.5 * (2.0 * PI * i as f64 / SIZE as f64).cos()).collect();
    let mut edge: Vec<usize> = (0..=BANDS)
        .map(|i| (40.0 * 150f64.powf(i as f64 / BANDS as f64) / (RATE as f64 / SIZE as f64)).round() as usize)
        .collect();
    for i in 1..=BANDS {
        edge[i] = edge[i].max(edge[i - 1] + 1);
    }
    let mut all = vec![[0f32; BANDS]; count];
    let (mut re, mut im) = (vec![0.0; SIZE], vec![0.0; SIZE]);
    for t in (0..count).step_by(2) {
        // dois quadros numa conta só
        for i in 0..SIZE {
            re[i] = x[t * HOP + i] as f64 * window[i];
            im[i] = x[(t + 1) * HOP + i] as f64 * window[i];
        }
        fft(&mut re, &mut im);
        for b in 0..BANDS {
            let (mut p, mut q) = (0.0, 0.0);
            for k in edge[b]..edge[b + 1] {
                let m = SIZE - k;
                p += ((re[k] + re[m]).powi(2) + (im[k] - im[m]).powi(2)) / 4.0;
                q += ((im[k] + im[m]).powi(2) + (re[k] - re[m]).powi(2)) / 4.0;
            }
            all[t][b] = (1.0 + 40.0 * p.sqrt()).ln() as f32;
            if t + 1 < count {
                all[t + 1][b] = (1.0 + 40.0 * q.sqrt()).ln() as f32;
            }
        }
    }
    all
}

/// Só o que passa da média de um segundo em volta.
fn stand_out(v: &[f64]) -> Vec<f64> {
    let mut sum = vec![0.0; v.len() + 1];
    for (i, x) in v.iter().enumerate() {
        sum[i + 1] = sum[i] + x;
    }
    let near = |i: usize| (i.saturating_sub(50), (i + 51).min(v.len()));
    v.iter().enumerate().map(|(i, x)| { let (a, z) = near(i); (x - (sum[z] - sum[a]) / (z - a) as f64).max(0.0) }).collect()
}

/// Dobra os ataques no tamanho de uma batida.
fn fold(v: &[f64], period: f64, phase: f64, n: usize, a: usize, z: usize) -> Vec<f64> {
    let mut h = vec![0.0; n];
    for (i, x) in v.iter().enumerate().take(z).skip(a).filter(|(_, x)| **x > 0.0) {
        let at = ((i as f64 - phase) / period).rem_euclid(1.0) * n as f64;
        h[(at as usize).min(n - 1)] += x;
    }
    h
}

/// Onde a dobra é mais alta.
fn top(h: &[f64]) -> usize {
    let (mut best, mut most) = (0, -1.0);
    for i in 0..h.len() {
        let s = h[i] + 0.6 * (h[(i + 1) % h.len()] + h[(i + h.len() - 1) % h.len()]);
        if s > most {
            (best, most) = (i, s);
        }
    }
    best
}

struct Grid {
    bpm: f64,
    period: f64,
    phase: f64,
    /// parte da música em que a grade serve
    fits: f64,
    /// quanto os ataques se juntam na batida
    pulse: f64,
}

/// O melhor ajuste perto desta velocidade.
fn grid(hits: &[f64], near: f64) -> Grid {
    let strong: Vec<(f64, f64)> = hits.iter().enumerate().filter(|(_, x)| **x > 0.0).map(|(i, x)| (i as f64, *x)).collect();
    let total: f64 = strong.iter().map(|s| s.1).sum();
    let focus = |bpm: f64| {
        let turn = 4.0 * PI * bpm / (60.0 * FPS);
        let (c, s) = strong.iter().fold((0.0, 0.0), |(c, s), (i, x)| { let (b, a) = (turn * i).sin_cos(); (c + x * a, s + x * b) });
        c.hypot(s) / total
    };
    let mut best = (0.0, near);
    for (reach, step) in [(1.2, 0.03), (0.04, 0.005)] {
        let middle = best.1;
        for i in 0..=(2.0 * reach / step + 1e-6) as usize {
            let bpm = middle - reach + i as f64 * step;
            let f = focus(bpm);
            if f > best.0 {
                best = (f, bpm);
            }
        }
    }
    let mut bpm = best.1;
    if (bpm - bpm.round()).abs() < 0.06 {
        bpm = bpm.round();
    }
    let period = 60.0 * FPS / bpm;
    let h = fold(hits, period, 0.0, 48, 0, hits.len());
    let phase = (top(&h) as f64 + 0.5) / 48.0 * period;
    let (mut good, mut n) = (0, 0);
    for a in (0..).step_by(1000).take_while(|a| a + 2000 <= hits.len()) {
        let q = fold(hits, period, phase, 24, a, a + 2000);
        if q.iter().sum::<f64>() < 1.0 {
            continue;
        }
        let mut e = (top(&q) as f64 + 0.5) / 24.0;
        if e > 0.5 {
            e -= 1.0;
        }
        n += 1;
        good += ((e * 60.0 / bpm).abs() < 0.045) as i32;
    }
    let mean = h.iter().sum::<f64>() / 48.0;
    Grid { bpm, period, phase, fits: good as f64 / n.max(1) as f64, pulse: h.iter().cloned().fold(0.0, f64::max) / mean }
}

/// A batida que mais serve do começo ao fim. None: nada que se repita.
fn tempo(hits: &[f64]) -> Option<Grid> {
    let count = hits.len();
    let power = hits.iter().map(|x| x * x).sum::<f64>() / count as f64;
    if power <= 0.0 || (count as f64) < 60.0 * FPS / 66.0 * 4.0 + 2.0 {
        return None;
    }
    let repeats = |lag: f64| {
        let (a, f) = (lag as usize, lag.fract());
        let s: f64 = (0..count - a - 1).map(|i| hits[i] * (hits[i + a] * (1.0 - f) + hits[i + a + 1] * f)).sum();
        s / (count as f64 - lag)
    };
    let mut list: Vec<(f64, f64)> = (0..240)
        .map(|i| 66.0 + i as f64 * 0.5)
        .map(|bpm| {
            let lag = 60.0 * FPS / bpm;
            let common = (-0.5 * ((bpm / 118.0).log2() / 0.55).powi(2)).exp();
            (bpm, (repeats(lag) + 0.6 * repeats(2.0 * lag) + 0.6 * repeats(4.0 * lag)) / power * common)
        })
        .collect();
    list.sort_by(|a, b| b.1.total_cmp(&a.1));
    let mut base: Vec<f64> = vec![];
    for (bpm, _) in list {
        if base.len() < 4 && base.iter().all(|x| (x / bpm - 1.0).abs() > 0.03) {
            base.push(bpm);
        }
    }
    let mut all: Vec<f64> = vec![];
    for b in base {
        for k in [1.0, 1.5, 4.0 / 3.0, 2.0 / 3.0, 0.75] {
            let v = b * k;
            if (66.0..=186.0).contains(&v) && all.iter().all(|x| (x / v - 1.0).abs() > 0.012) {
                all.push(v);
            }
        }
    }
    let score = |g: &Grid| g.fits * g.pulse.sqrt();
    // empate: vale a primeira
    all.into_iter().map(|b| grid(hits, b)).reduce(|a, b| if score(&b) > score(&a) { b } else { a })
}

/// O primeiro tempo do compasso: é nele que a música costuma mudar.
fn downbeat(energy: &[[f32; BANDS]], g: &Grid) -> i64 {
    let n = ((energy.len() as f64 - g.phase) / g.period).max(0.0) as usize;
    let beats: Vec<[f64; BANDS]> = (0..n)
        .map(|k| {
            let a = (g.phase + k as f64 * g.period) as usize;
            let z = ((a as f64 + g.period) as usize).min(energy.len());
            std::array::from_fn(|b| energy[a..z].iter().map(|e| e[b] as f64).sum::<f64>() / (z - a).max(1) as f64)
        })
        .collect();
    let mut change: Vec<(usize, f64)> = (0..n)
        .map(|k| {
            if k < 4 || k + 4 > n {
                return (k, 0.0);
            }
            let s: f64 = (0..BANDS).map(|b| (0..4).map(|j| beats[k - 1 - j][b] - beats[k + j][b]).sum::<f64>().powi(2)).sum();
            (k, s.sqrt() / 4.0)
        })
        .collect();
    change.sort_by(|a, b| b.1.total_cmp(&a.1));
    let mut votes = [0.0; 4];
    for (k, v) in &change[..(n as f64 * 0.12).ceil() as usize] {
        votes[k % 4] += v;
    }
    (0..4).rev().max_by(|a, b| votes[*a].total_cmp(&votes[*b])).unwrap() as i64
}

/// Primeiro som e fim de verdade, em décimos de segundo. None: só silêncio.
fn edges(x: &[f32]) -> Option<(usize, usize)> {
    let level: Vec<f64> = x.chunks_exact(RATE / 10).map(|c| {
        10.0 * (c.iter().map(|v| (*v as f64).powi(2)).sum::<f64>() / c.len() as f64 + 1e-10).log10()
    }).collect();
    let mut sorted = level.clone();
    sorted.sort_by(f64::total_cmp);
    let usual = *sorted.get(level.len() / 2)?;
    if usual < -80.0 {
        return None;
    }
    let start = level.iter().position(|v| *v > usual - 30.0)?;
    let n = level.len();
    // o último trecho forte
    let mut quiet = (0..n).rev().find(|i| level[*i] > usual - 18.0 && level.get(i.wrapping_sub(1)).is_none_or(|b| *b > usual - 24.0))? + 1;
    // um som novo depois dele, mesmo baixo (uma fala, uma nota), ainda é a música
    for i in (quiet + 1..n).rev() {
        let before = level[i.saturating_sub(5)..i].iter().cloned().fold(f64::MAX, f64::min);
        if level[i] > usual - 34.0 && level[i] - before > 5.0 {
            let (mut peak, mut z) = (level[i], i);
            while z < n && level[z] > (usual - 34.0).max(peak - 12.0) {
                peak = peak.max(level[z]);
                z += 1;
            }
            quiet = quiet.max(z);
            break;
        }
    }
    Some((start, quiet))
}

fn analyze(x: &[f32]) -> Option<Beat> {
    let (start, quiet) = edges(x)?;
    let mut beat = Beat { bpm: 0.0, first: 0.0, one: 0, firm: false, start: start as f64 / 10.0, quiet: quiet as f64 / 10.0, end: x.len() as f64 / RATE as f64 };
    if x.len() < SIZE + HOP * 4 {
        return Some(beat);
    }
    let energy = bands(x);
    let (mut hits, mut low) = (vec![0.0; energy.len()], vec![0.0; energy.len()]);
    for t in 2..energy.len() {
        for b in 0..BANDS {
            let d = (energy[t][b] - energy[t - 2][b]).max(0.0) as f64;
            hits[t] += d;
            if b < 6 {
                low[t] += d;
            }
        }
    }
    let hits: Vec<f64> = stand_out(&hits).iter().zip(stand_out(&low)).map(|(a, b)| a + 1.5 * b).collect();
    if let Some(g) = tempo(&hits) {
        beat.firm = g.fits >= 0.695 && g.pulse >= 2.195;
        beat.first = (g.phase * HOP as f64 + SIZE as f64 / 2.0) / RATE as f64;
        beat.one = downbeat(&energy, &g);
        beat.bpm = g.bpm;
        if g.bpm < 85.0 {
            // contada pela metade: 75 e 150 são a mesma batida
            (beat.bpm, beat.one) = (g.bpm * 2.0, beat.one * 2 % 4);
        }
    }
    Some(beat)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Bumbo no 1 e no 3, ruído no 2 e no 4, acorde novo a cada compasso; silêncio no fim.
    fn song(bpm: f64, start: f64, sound: f64, all: f64) -> Vec<f32> {
        let mut x = vec![0f32; (all * RATE as f64) as usize];
        let beat = 60.0 / bpm;
        let mut seed = 7u32;
        let mut noise = || { seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); seed as f64 / u32::MAX as f64 * 2.0 - 1.0 };
        for k in 0.. {
            let t = start + k as f64 * beat;
            if t + beat > sound { break }
            for i in 0..RATE / 5 {
                let s = i as f64 / RATE as f64;
                let v = if k % 2 == 0 { 0.7 * (-s * 25.0).exp() * (2.0 * PI * (50.0 + 60.0 * (-s * 40.0).exp()) * s).sin() } else { 0.35 * (-s * 30.0).exp() * noise() };
                if let Some(x) = x.get_mut((t * RATE as f64) as usize + i) { *x += v as f32 }
            }
        }
        let chords = [[57, 60, 64], [53, 57, 60], [48, 52, 55], [55, 59, 62]];
        for (i, x) in x.iter_mut().enumerate().take((sound * RATE as f64) as usize).skip((start * RATE as f64) as usize) {
            let t = i as f64 / RATE as f64;
            for n in chords[((t - start) / beat / 4.0) as usize % 4] {
                *x += 0.05 * (2.0 * PI * 440.0 * 2f64.powf((n - 69) as f64 / 12.0) * t).sin() as f32;
            }
        }
        x
    }

    #[test]
    fn acha_a_batida_o_comeco_e_o_fim() {
        for (bpm, start) in [(92.0, 0.7), (140.0, 1.3), (101.5, 0.2), (148.0, 2.0)] {
            let b = analyze(&song(bpm, start, 80.0, 86.0)).unwrap();
            assert!(b.firm && (b.bpm - bpm).abs() < 0.05, "{bpm}: {b:?}");
            let off = (b.first - start) / (60.0 / bpm);
            assert!((off - off.round()).abs() * 60.0 / bpm < 0.03, "{bpm}: batida fora do lugar, {b:?}");
            assert_eq!((off.round() as i64 + b.one).rem_euclid(4), 0, "{bpm}: compasso, {b:?}");
            assert!((b.start - start).abs() <= 0.11 && (b.quiet - 80.0).abs() < 0.15 && (b.end - 86.0).abs() < 0.01, "{b:?}");
        }
    }

    #[test]
    fn a_proxima_entra_na_batida_depois_do_silencio() {
        let (a, b) = (analyze(&song(140.0, 0.5, 70.0, 75.0)).unwrap(), analyze(&song(120.0, 1.5, 70.0, 72.0)).unwrap());
        let t = entry(&a, &b);
        let first = t + 1.5 - b.start; // a primeira batida da segunda, no relógio da primeira
        let beats = (first - 0.5) / (60.0 / 140.0);
        assert!((beats - beats.round()).abs() * 60.0 / 140.0 < 0.03, "fora da batida: {beats}");
        assert_eq!(beats.round() as i64 % 4, 0, "no primeiro tempo do compasso");
        assert!(t >= a.quiet - 0.05 && t < a.quiet + 1.8, "{t} e cala em {}", a.quiet);
        let loose = Beat { firm: false, ..b };
        assert_eq!(entry(&a, &loose), a.quiet + 0.1, "sem batida clara, só pula o silêncio");
    }

    #[test]
    fn silencio_e_sons_curtos_nao_quebram() {
        assert_eq!(analyze(&vec![0.0; RATE * 30]), None);
        assert_eq!(analyze(&[]), None);
        for n in [RATE / 10, RATE / 2, RATE, RATE * 5] {
            assert!(analyze(&vec![0.3; n]).is_some_and(|b| !b.firm), "{n}");
        }
    }

    /// Todas as músicas de `outras/`, ao lado do que o protótipo achou. `cargo test --release --lib igual_ao -- --ignored --nocapture`
    #[test]
    #[ignore = "usa as músicas de teste"]
    fn igual_ao_prototipo() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../_testes/automix");
        let lines = std::fs::read_to_string(dir.join("musicas.jsonl")).unwrap();
        let (mut same, mut all, clock) = (0, 0, std::time::Instant::now());
        let mut both = vec![];
        for line in lines.lines() {
            let j: serde_json::Value = serde_json::from_str(line).unwrap();
            let v = |k: &str| j[k].as_f64().unwrap();
            let mut want = Beat { bpm: v("bpm"), first: v("batida"), one: v("um") as i64, firm: v("certo") >= 0.7 && v("pulso") >= 2.2, start: v("ini"), quiet: v("cala"), end: v("dur") };
            if want.bpm < 85.0 { (want.bpm, want.one) = (want.bpm * 2.0, want.one * 2 % 4) }
            let got = measure(&dir.join(j["f"].as_str().unwrap())).unwrap();
            all += 1;
            let ok = got.firm == want.firm && (got.quiet - want.quiet).abs() < 0.11 && (got.start - want.start).abs() < 0.11 && (!want.firm || ((got.bpm - want.bpm).abs() < 0.02 && got.one == want.one));
            same += ok as i32;
            if !ok { println!("{}\n  aqui      {got:?}\n  protótipo {want:?}", j["n"]) }
            both.push((j["f"].to_string(), got, want));
        }
        println!("{same} de {all} iguais; {:.2} s por música", clock.elapsed().as_secs_f64() / all as f64);
        both.sort_by(|a, b| a.0.cmp(&b.0));
        let mut off: Vec<f64> = both.windows(2).map(|w| (entry(&w[0].1, &w[1].1) - entry(&w[0].2, &w[1].2)).abs() * 1000.0).collect();
        off.sort_by(f64::total_cmp);
        println!("entrada da próxima, diferença do protótipo em ms: metade até {:.0}, 90% até {:.0}, pior {:.0}", off[off.len() / 2], off[off.len() * 9 / 10], off[off.len() - 1]);
        assert!(same * 10 >= all * 9);
    }
}
