//! Equalizador: muda o som na hora de tocar, depois de as músicas se juntarem e antes da placa de
//! som. Desligado, ou com tudo no zero, o som passa igual, amostra por amostra. O volume geral não muda: o
//! que passaria do máximo é segurado só naquele instante (`Limiter`). O volume do app vem antes daqui, então,
//! abaixo de 100%, quase sempre há folga.
use rodio::Source;
use std::collections::VecDeque;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::Arc;

pub const BANDS: usize = 5;
/// Onde cada faixa mexe, em Hz, e a largura dela. A primeira vale para tudo abaixo e a última, para tudo
/// acima. Na tela elas se chamam 60 Hz, 250 Hz, 1 kHz, 3 kHz e 10 kHz (Equalizer.tsx). Escolhidas com o
/// usuário, ouvindo.
const SHAPE: [(f64, f64); BANDS] = [(90.0, 0.0), (250.0, 1.0), (1000.0, 0.9), (3000.0, 0.8), (9000.0, 0.0)];
/// O pico mais alto que sai com o equalizador ligado.
const CEILING: f32 = 0.97;
/// O máximo que cada faixa sobe ou desce, em dB.
const LIMIT: f32 = 12.0;
/// De quantas em quantas amostras o som anda na direção de um ajuste novo.
const STEP: u32 = 8;

/// Os ajustes, em dB.
type Gains = [f32; BANDS];

/// O controle, que a thread do player muda enquanto a placa de som toca.
#[derive(Clone, Default)]
pub struct Equalizer(Arc<[AtomicU32; BANDS]>);

impl Equalizer {
    pub fn set(&self, on: bool, bands: [f32; BANDS]) {
        let bands = if on { bands.map(|b| if b.is_finite() { b.clamp(-LIMIT, LIMIT) } else { 0.0 }) } else { [0.0; BANDS] };
        for (slot, v) in self.0.iter().zip(bands) {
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
    let (hz, width) = SHAPE[band];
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
        let alpha = sin / (2.0 * width);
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

/// Segura só os picos que passariam do máximo. Olha uns milésimos adiante, para abaixar antes de o
/// pico chegar, e solta devagar. O som sai atrasado esse tanto.
struct Limiter {
    /// quantos quadros (uma amostra de cada canal) olha adiante
    ahead: usize,
    /// quanto volta do volume a cada quadro
    release: f32,
    /// o som guardado, em roda
    kept: Vec<f32>,
    /// o que cada quadro guardado pede, e os menores deles, em ordem
    lowest: VecDeque<(u64, f32)>,
    /// os últimos volumes, e a soma deles: a média faz a descida ser suave
    recent: VecDeque<f32>,
    sum: f64,
    gain: f32,
    frame: u64,
}

impl Limiter {
    fn new(channels: usize, rate: f64) -> Self {
        let ahead = (rate * 0.005) as usize;
        Limiter {
            ahead,
            release: (1.0 - (-1.0 / (rate * 0.15)).exp()) as f32,
            kept: vec![0.0; ahead * channels],
            lowest: VecDeque::with_capacity(ahead + 1),
            recent: std::iter::repeat_n(1.0, ahead).collect(),
            sum: ahead as f64,
            gain: 1.0,
            frame: 0,
        }
    }
    /// Troca o quadro novo pelo que entrou há `ahead` quadros, já com o volume certo.
    fn pass(&mut self, frame: &mut [f32]) {
        let peak = frame.iter().fold(0.0f32, |m, x| m.max(x.abs()));
        let want = if peak > CEILING { CEILING / peak } else { 1.0 };
        while self.lowest.back().is_some_and(|l| l.1 >= want) {
            self.lowest.pop_back();
        }
        self.lowest.push_back((self.frame, want));
        // vale do quadro que vai sair até este que acabou de entrar
        while self.lowest[0].0 + (self.ahead as u64) < self.frame {
            self.lowest.pop_front();
        }
        self.gain = (self.gain + (1.0 - self.gain) * self.release).min(self.lowest[0].1);
        self.sum += self.gain as f64 - self.recent.pop_front().unwrap() as f64;
        self.recent.push_back(self.gain);
        // só com 1 em todos o som sai intacto; a soma em ponto flutuante poderia errar por um fio
        let volume = if self.recent.len() as f64 - self.sum < 1e-6 { 1.0 } else { (self.sum / self.ahead as f64) as f32 };
        let at = (self.frame as usize % self.ahead) * frame.len();
        for (new, old) in frame.iter_mut().zip(&mut self.kept[at..]) {
            std::mem::swap(new, old);
            *new = (*new * volume).clamp(-1.0, 1.0);
        }
        self.frame += 1;
    }
}

/// O som de tudo o que está tocando, com o ajuste. Nunca acaba: sem música, é silêncio.
pub struct Equalized<S> {
    source: S,
    control: Equalizer,
    now: Gains,
    filters: [Filter; BANDS],
    /// a memória de cada filtro, por canal
    mem: Vec<[[f64; 2]; BANDS]>,
    limiter: Limiter,
    /// quanto do som ajustado sai: 0 = só o original, 1 = só o ajustado. No meio, durante a troca.
    blend: f32,
    /// quanto `blend` anda a cada quadro
    turn: f32,
    active: bool,
    /// um quadro pronto, e a próxima amostra dele a sair
    frame: Vec<f32>,
    dry: Vec<f32>,
    at: usize,
    count: u32,
}

impl<S: Source> Equalized<S> {
    pub fn new(source: S, control: Equalizer) -> Self {
        let now = control.get(); // já começa no ajuste escolhido
        let (channels, rate) = (source.channels().get() as usize, source.sample_rate().get() as f64);
        let mut e = Equalized {
            source,
            control,
            now,
            filters: [Filter { b: [1.0, 0.0, 0.0], a: [0.0; 2] }; BANDS],
            mem: vec![[[0.0; 2]; BANDS]; channels],
            limiter: Limiter::new(channels, rate),
            blend: 0.0,
            turn: (1.0 / (rate * 0.01)) as f32,
            active: false,
            frame: vec![0.0; channels],
            dry: vec![0.0; channels],
            at: channels,
            count: 0,
        };
        e.prepare();
        e.blend = e.active as u8 as f32;
        e
    }
    fn prepare(&mut self) {
        let rate = self.source.sample_rate().get() as f64;
        self.filters = std::array::from_fn(|i| filter(i, self.now[i] as f64, rate));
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
    fn advance(&mut self) {
        if self.count == 0 {
            self.follow();
        }
        self.count = (self.count + 1) % STEP;
        for x in &mut self.dry {
            *x = self.source.next().unwrap_or(0.0);
        }
        self.frame.copy_from_slice(&self.dry);
        if self.active {
            for (x, mem) in self.frame.iter_mut().zip(&mut self.mem) {
                let mut y = *x as f64;
                for (f, m) in self.filters.iter().zip(mem) {
                    let out = f.b[0] * y + m[0];
                    m[0] = f.b[1] * y - f.a[0] * out + m[1];
                    m[1] = f.b[2] * y - f.a[1] * out;
                    y = out;
                }
                *x = y as f32;
            }
        }
        // mesmo desligado, o som passa por aqui: ao ligar, o atrasado já está pronto
        self.limiter.pass(&mut self.frame);
        let to = self.active as u8 as f32;
        self.blend += (to - self.blend).clamp(-self.turn, self.turn);
        if self.blend < 1.0 {
            for (x, dry) in self.frame.iter_mut().zip(&self.dry) {
                *x = if self.blend <= 0.0 { *dry } else { dry + (*x - dry) * self.blend };
            }
        }
    }
}

impl<S: Source> Iterator for Equalized<S> {
    type Item = f32;
    fn next(&mut self) -> Option<f32> {
        if self.at == self.frame.len() {
            self.advance();
            self.at = 0;
        }
        self.at += 1;
        Some(self.frame[self.at - 1])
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
        (0..n).flat_map(|i| [1.0, 0.5].map(|a| (a * 0.2 * (std::f64::consts::TAU * hz * i as f64 / RATE as f64).sin()) as f32)).collect()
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
        let (low, high) = (change(&e, 25.0), change(&e, 5000.0));
        for c in 0..2 {
            assert!((low[c] - 6.0).abs() < 0.3, "grave 6 dB mais alto: {low:?}");
            assert!(high[c].abs() < 0.1, "o resto fica no volume de antes: {high:?}");
        }
        e.set(true, [0.0, 0.0, -9.0, 0.0, 0.0]);
        assert!((change(&e, 1000.0)[0] + 9.0).abs() < 0.3);
        assert!(change(&e, 60.0)[0].abs() < 0.7 && change(&e, 14000.0)[0].abs() < 0.7);
        // a curva da tela é a do som
        let c = curve([5.0, 1.0, -2.0, 2.0, 5.0], 101);
        e.set(true, [5.0, 1.0, -2.0, 2.0, 5.0]);
        assert!((change(&e, 25.0 * (18000.0f64 / 25.0).sqrt())[0] - c[50] as f64).abs() < 0.3);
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
        assert!(jump(&out) < jump(&s) * 5.5, // 12 + 12 dB nas duas faixas de baixo são umas 4 vezes
             "{} {}", jump(&out), jump(&s));
        assert_eq!(out[RATE as usize * 5..], s[RATE as usize * 5..], "desligou: igual ao original de novo");
    }

    /// Uma música no volume máximo, com o grave lá em cima: nada passa do teto, e o volume volta depois.
    #[test]
    fn segura_os_picos_sem_abaixar_o_resto() {
        let e = Equalizer::default();
        e.set(true, [6.0, 0.0, 0.0, 0.0, 0.0]);
        let (loud, soft): (Vec<f32>, Vec<f32>) = (tone(50.0, 1.0).iter().map(|x| x * 4.9).collect(), tone(50.0, 2.0).iter().map(|x| x * 0.5).collect());
        let s = [soft.clone(), loud, soft].concat();
        let out: Vec<f32> = play(&e, &s).take(s.len()).collect();
        let top = |v: &[f32]| v.iter().fold(0.0f32, |m, x| m.max(x.abs()));
        let sec = RATE as usize * 2;
        assert!(top(&out) <= CEILING + 1e-3, "{}", top(&out));
        assert!(top(&out[sec * 2 + sec / 4..sec * 3 - sec / 10]) > 0.93, "o trecho alto continua alto");
        let (before, after) = (top(&out[sec..sec * 3 / 2]), top(&out[sec * 4..sec * 5 - sec / 10]));
        assert!((before / 0.1 - 1.9).abs() < 0.1 && (before - after).abs() < 0.002, "o trecho baixo sobe os 6 dB inteiros: {before} {after}");
        // sem aumentar nada, o equalizador ligado não segura o que já cabia
        e.set(true, [0.0, 0.0, 0.0, 0.0, -0.5]);
        assert!(change(&e, 200.0)[0].abs() < 0.05);
    }

    #[test]
    fn valores_estranhos_nao_quebram() {
        let e = Equalizer::default();
        e.set(true, [f32::NAN, f32::INFINITY, 99.0, -99.0, 0.0]);
        assert_eq!(e.get()[..BANDS], [0.0, 0.0, 12.0, -12.0, 0.0]);
        assert!(play(&e, &tone(1000.0, 0.5)).take(RATE as usize).all(|x| x.is_finite() && x.abs() <= 1.0));
    }
}
