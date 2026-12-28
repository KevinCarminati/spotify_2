//! Equalizador: muda o som na hora de tocar, depois de as músicas se juntarem e antes da placa de
//! som. Desligado, ou com tudo no zero, o som passa igual, amostra por amostra.
use rodio::Source;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::Arc;

pub const BANDS: usize = 5;
/// O centro de cada faixa, em Hz: as mais comuns nos celulares. As mesmas do Equalizer.tsx e do
/// celular (celular/lib/core/equalizer.dart).
const FREQS: [f64; BANDS] = [60.0, 230.0, 910.0, 3600.0, 14000.0];
/// O máximo que cada faixa sobe ou desce, em dB.
const LIMIT: f32 = 12.0;
/// De quantas em quantas amostras o som anda na direção de um ajuste novo.
const STEP: u32 = 8;

/// Os ajustes, em dB: as faixas e, no fim, quanto abaixar tudo para não distorcer.
type Gains = [f32; BANDS + 1];

/// O controle, que a thread do player muda enquanto a placa de som toca.
#[derive(Clone, Default)]
pub struct Equalizer(Arc<[AtomicU32; BANDS + 1]>);

impl Equalizer {
    pub fn set(&self, on: bool, bands: [f32; BANDS]) {
        let bands = if on { bands.map(|b| if b.is_finite() { b.clamp(-LIMIT, LIMIT) } else { 0.0 }) } else { [0.0; BANDS] };
        let top = curve(bands, 200).into_iter().fold(0.0, f32::max);
        for (slot, v) in self.0.iter().zip(bands.into_iter().chain([-top])) {
            slot.store(v.to_bits(), Ordering::Relaxed);
        }
    }
    fn get(&self) -> Gains {
        std::array::from_fn(|i| f32::from_bits(self.0[i].load(Ordering::Relaxed)))
    }
}

/// Um filtro de segunda ordem (Robert Bristow-Johnson, "Audio EQ Cookbook").
#[derive(Clone, Copy)]
struct Filter {
    b: [f64; 3],
    a: [f64; 2],
}

fn filter(band: usize, db: f64, rate: f64) -> Filter {
    let amp = 10f64.powf(db / 40.0);
    // as pontas mexem em tudo o que está além delas; o joelho fica um pouco para dentro
    let hz = match band {
        0 => FREQS[0] * 1.6,
        4 => FREQS[4] * 0.6,
        _ => FREQS[band],
    };
    let w = std::f64::consts::TAU * hz.min(rate * 0.45) / rate;
    let (sin, cos) = w.sin_cos();
    let (b, a) = if band == 0 || band == BANDS - 1 {
        let way = if band == 0 { 1.0 } else { -1.0 };
        let s = amp.sqrt() * sin * std::f64::consts::SQRT_2;
        (
            [
                amp * ((amp + 1.0) - way * (amp - 1.0) * cos + s),
                way * 2.0 * amp * ((amp - 1.0) - way * (amp + 1.0) * cos),
                amp * ((amp + 1.0) - way * (amp - 1.0) * cos - s),
            ],
            [
                (amp + 1.0) + way * (amp - 1.0) * cos + s,
                way * -2.0 * ((amp - 1.0) + way * (amp + 1.0) * cos),
                (amp + 1.0) + way * (amp - 1.0) * cos - s,
            ],
        )
    } else {
        let alpha = sin / (2.0 * 0.7);
        ([1.0 + alpha * amp, -2.0 * cos, 1.0 - alpha * amp], [1.0 + alpha / amp, -2.0 * cos, 1.0 - alpha / amp])
    };
    Filter { b: b.map(|x| x / a[0]), a: [a[1] / a[0], a[2] / a[0]] }
}

/// Quanto o conjunto muda cada frequência, em dB: `n` pontos, de 25 Hz a 18 kHz.
pub fn curve(bands: [f32; BANDS], n: usize) -> Vec<f32> {
    const RATE: f64 = 48000.0;
    let filters: [Filter; BANDS] = std::array::from_fn(|i| filter(i, bands[i] as f64, RATE));
    let point = |i: usize| {
        let hz = 25.0 * (18000.0f64 / 25.0).powf(i as f64 / (n - 1) as f64);
        let w = std::f64::consts::TAU * hz / RATE;
        // |b0 + b1·z + b2·z²| com z = e^(-jw)
        let size = |c: [f64; 3]| {
            let re = c[0] + c[1] * w.cos() + c[2] * (2.0 * w).cos();
            let im = c[1] * w.sin() + c[2] * (2.0 * w).sin();
            re.hypot(im)
        };
        let gain: f64 = filters.iter().map(|f| size(f.b) / size([1.0, f.a[0], f.a[1]])).product();
        (20.0 * gain.log10()) as f32
    };
    (0..n).map(point).collect()
}

/// O som de tudo o que está tocando, com o ajuste. Nunca acaba: sem música, é silêncio.
pub struct Equalized<S> {
    source: S,
    control: Equalizer,
    now: Gains,
    filters: [Filter; BANDS],
    /// a memória de cada filtro, por canal
    mem: Vec<[[f64; 2]; BANDS]>,
    volume: f64,
    channel: usize,
    count: u32,
    active: bool,
}

impl<S: Source> Equalized<S> {
    pub fn new(source: S, control: Equalizer) -> Self {
        let now = control.get(); // já começa no ajuste escolhido
        let mem = vec![[[0.0; 2]; BANDS]; source.channels().get() as usize];
        let mut e = Equalized { source, control, now, filters: [Filter { b: [1.0, 0.0, 0.0], a: [0.0; 2] }; BANDS], mem, volume: 1.0, channel: 0, count: 0, active: false };
        e.prepare();
        e
    }
    fn prepare(&mut self) {
        let rate = self.source.sample_rate().get() as f64;
        self.filters = std::array::from_fn(|i| filter(i, self.now[i] as f64, rate));
        self.volume = 10f64.powf(self.now[BANDS] as f64 / 20.0);
        self.active = self.now.iter().any(|g| *g != 0.0);
        if !self.active {
            self.mem.fill([[0.0; 2]; BANDS]);
        }
    }
    /// Anda aos poucos até o ajuste novo, para não estalar.
    fn follow(&mut self) {
        let to = self.control.get();
        if self.now == to {
            return;
        }
        for (now, to) in self.now.iter_mut().zip(to) {
            *now += (to - *now) * 0.005; // uns 30 ms
            if (to - *now).abs() < 0.01 {
                *now = to;
            }
        }
        self.prepare();
    }
}

impl<S: Source> Iterator for Equalized<S> {
    type Item = f32;
    fn next(&mut self) -> Option<f32> {
        let x = self.source.next().unwrap_or(0.0);
        if self.channel == 0 {
            if self.count == 0 {
                self.follow();
            }
            self.count = (self.count + 1) % STEP;
        }
        let mem = &mut self.mem[self.channel];
        self.channel = (self.channel + 1) % self.source.channels().get() as usize;
        if !self.active {
            return Some(x);
        }
        let mut y = x as f64 * self.volume;
        for (f, m) in self.filters.iter().zip(mem) {
            let out = f.b[0] * y + m[0];
            m[0] = f.b[1] * y - f.a[0] * out + m[1];
            m[1] = f.b[2] * y - f.a[1] * out;
            y = out;
        }
        Some(y as f32)
    }
}

impl<S: Source> Source for Equalized<S> {
    fn current_span_len(&self) -> Option<usize> {
        None
    }
    fn channels(&self) -> rodio::ChannelCount {
        self.source.channels()
    }
    fn sample_rate(&self) -> rodio::SampleRate {
        self.source.sample_rate()
    }
    fn total_duration(&self) -> Option<std::time::Duration> {
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rodio::buffer::SamplesBuffer;

    const RATE: u32 = 48000;
    fn tone(hz: f64, secs: f64) -> Vec<f32> {
        let n = (RATE as f64 * secs) as usize;
        // os dois canais diferentes, para pegar uma troca entre eles
        (0..n).flat_map(|i| [1.0, 0.5].map(|a| (a * 0.5 * (std::f64::consts::TAU * hz * i as f64 / RATE as f64).sin()) as f32)).collect()
    }
    fn play(control: &Equalizer, s: &[f32]) -> Equalized<SamplesBuffer> {
        Equalized::new(SamplesBuffer::new(2.try_into().unwrap(), RATE.try_into().unwrap(), s.to_vec()), control.clone())
    }
    /// Quantos dB o tom mudou em cada canal, depois de assentar.
    fn change(control: &Equalizer, hz: f64) -> [f64; 2] {
        let s = tone(hz, 1.0);
        let out: Vec<f32> = play(control, &s).take(s.len()).collect();
        [0, 1].map(|c| {
            let power = |v: &[f32]| v[s.len() / 2..].iter().skip(c).step_by(2).map(|x| (*x as f64).powi(2)).sum::<f64>();
            10.0 * (power(&out) / power(&s)).log10()
        })
    }

    #[test]
    fn desligado_ou_no_zero_nao_muda_nada() {
        let s = tone(440.0, 0.2);
        let e = Equalizer::default();
        for (on, bands) in [(false, [6.0, 3.0, -4.0, 0.0, 12.0]), (true, [0.0; BANDS])] {
            e.set(on, bands);
            let mut p = play(&e, &s);
            assert!(p.by_ref().take(s.len()).eq(s.iter().copied()), "igual, amostra por amostra");
            assert!(p.take(1000).all(|x| x == 0.0), "sem música, silêncio, e não acaba");
        }
    }

    #[test]
    fn muda_so_o_que_foi_pedido() {
        let e = Equalizer::default();
        e.set(true, [6.0, 0.0, 0.0, 0.0, 0.0]);
        let (low, high) = (change(&e, 30.0), change(&e, 5000.0));
        for c in 0..2 {
            assert!((low[c] - high[c] - 6.0).abs() < 0.3, "grave 6 dB acima do resto: {low:?} {high:?}");
            assert!(low[c].abs() < 0.3, "o mais alto fica no volume de antes, sem distorcer: {low:?}");
        }
        e.set(true, [0.0, 0.0, -9.0, 0.0, 0.0]);
        assert!((change(&e, 910.0)[0] + 9.0).abs() < 0.3);
        assert!(change(&e, 60.0)[0].abs() < 0.7 && change(&e, 14000.0)[0].abs() < 0.7);
        // a curva da tela é a do som
        let c = curve([5.0, 1.0, -2.0, 2.0, 5.0], 101);
        e.set(true, [5.0, 1.0, -2.0, 2.0, 5.0]);
        let (top, mid) = (c.iter().copied().fold(0.0, f32::max) as f64, c[50] as f64);
        assert!((change(&e, 25.0 * (18000.0f64 / 25.0).sqrt())[0] - (mid - top)).abs() < 0.3);
    }

    #[test]
    fn mudar_tocando_nao_estala_e_volta_ao_original() {
        let e = Equalizer::default();
        let s = tone(200.0, 3.0);
        let mut p = play(&e, &s);
        let mut out: Vec<f32> = p.by_ref().take(RATE as usize).collect();
        e.set(true, [12.0, 12.0, -12.0, 5.0, -12.0]);
        out.extend(p.by_ref().take(RATE as usize * 2));
        e.set(false, [0.0; BANDS]);
        out.extend(p.by_ref().take(RATE as usize * 3));
        let jump = |v: &[f32]| v.iter().zip(&v[2..]).map(|(a, b)| (a - b).abs()).fold(0.0, f32::max);
        assert!(jump(&out) < jump(&s) * 1.3, "{} {}", jump(&out), jump(&s));
        assert_eq!(out[RATE as usize * 5..], s[RATE as usize * 5..], "desligou: igual ao original de novo");
    }

    #[test]
    fn valores_estranhos_nao_quebram() {
        let e = Equalizer::default();
        e.set(true, [f32::NAN, f32::INFINITY, 99.0, -99.0, 0.0]);
        assert_eq!(e.get()[..BANDS], [0.0, 0.0, 12.0, -12.0, 0.0]);
        assert!(play(&e, &tone(1000.0, 0.5)).take(RATE as usize).all(|x| x.is_finite() && x.abs() <= 1.0));
    }
}
