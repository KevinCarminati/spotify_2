//! Troca de música: o fim de uma se mistura com o começo da próxima (transição suave), ou a próxima
//! entra numa hora exata da atual (corte no tempo).
use rodio::Source;
use std::sync::atomic::{AtomicU32, AtomicU64, Ordering};
use std::sync::Arc;

/// Uma música que está tocando, vista de fora: o pedido de "termine em tantos segundos" e quanto já tocou.
#[derive(Clone, Default)]
pub struct Leave(Arc<(AtomicU32, AtomicU64)>);

impl Leave {
    pub fn after(&self, secs: f64) {
        self.0 .0.store((secs.max(0.01) as f32).to_bits(), Ordering::Relaxed);
    }
    /// Segundos que já saíram para a placa de som, contados amostra por amostra.
    pub fn played(&self) -> f64 {
        f64::from_bits(self.0 .1.load(Ordering::Relaxed))
    }
}

pub struct Faded<S> {
    source: S,
    leave: Leave,
    /// (amostras que já passaram, total): entrando
    enter: Option<(u32, u32)>,
    exit: Option<(u32, u32)>,
    count: u64,
    /// segundos por amostra
    step: f64,
}

impl<S: Source> Faded<S> {
    /// `enter`: em quantos segundos chega ao volume normal; 0 = já começa nele.
    pub fn new(source: S, enter: f64, leave: Leave) -> Self {
        let step = 1.0 / (source.sample_rate().get() as f64 * source.channels().get() as f64);
        let mut f = Faded { source, leave, enter: None, exit: None, count: 0, step };
        f.enter = (enter > 0.0).then(|| (0, f.samples(enter)));
        f
    }
    fn samples(&self, secs: f64) -> u32 {
        let channels = self.source.channels().get() as f64;
        ((secs * self.source.sample_rate().get() as f64).round() * channels).max(1.0) as u32
    }
}

impl<S: Source> Iterator for Faded<S> {
    type Item = f32;
    fn next(&mut self) -> Option<f32> {
        let mut x = self.source.next()?;
        self.count += 1;
        self.leave.0 .1.store((self.count as f64 * self.step).to_bits(), Ordering::Relaxed);
        // seno e cosseno: a soma das duas músicas fica com o volume de uma
        let part = |(done, all): (u32, u32)| done as f32 / all as f32 * std::f32::consts::FRAC_PI_2;
        if let Some(at) = &mut self.enter {
            x *= part(*at).sin();
            at.0 += 1;
            if at.0 >= at.1 {
                self.enter = None;
            }
        }
        if self.exit.is_none() {
            let secs = f32::from_bits(self.leave.0 .0.load(Ordering::Relaxed));
            if secs > 0.0 {
                self.exit = Some((0, self.samples(secs as f64)));
            }
        }
        if let Some(at) = &mut self.exit {
            if at.0 >= at.1 {
                return None;
            }
            x *= part(*at).cos();
            at.0 += 1;
        }
        Some(x)
    }
}

impl<S: Source> Source for Faded<S> {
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
}

/// Espera outra música chegar a um ponto exato antes de começar. Quanto falta é visto na hora em que a
/// placa de som pede a primeira amostra: assim a entrada não depende da pressa de quem mandou tocar.
pub struct Timed<S> {
    source: S,
    /// a outra música, e em que segundo tocado dela esta começa
    after: Option<(Leave, f64)>,
    silence: u64,
}

impl<S: Source> Timed<S> {
    pub fn new(source: S, other: Leave, at: f64) -> Self {
        Timed { source, after: Some((other, at)), silence: 0 }
    }
}

impl<S: Source> Iterator for Timed<S> {
    type Item = f32;
    fn next(&mut self) -> Option<f32> {
        if let Some((other, at)) = self.after.take() {
            let frames = ((at - other.played()).max(0.0) * self.source.sample_rate().get() as f64).round();
            self.silence = frames as u64 * self.source.channels().get() as u64;
        }
        if self.silence > 0 {
            self.silence -= 1;
            return Some(0.0);
        }
        self.source.next()
    }
}

impl<S: Source> Source for Timed<S> {
    fn current_span_len(&self) -> Option<usize> {
        // no silêncio o formato é o da música, mas o trecho dela ainda não começou
        if self.after.is_some() || self.silence > 0 { None } else { self.source.current_span_len() }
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
}

#[cfg(test)]
mod tests {
    use super::*;
    use rodio::buffer::SamplesBuffer;

    /// Como no app: dois tocadores na mesma placa, com taxas diferentes, e a ordem de tocar chegando em
    /// horas quaisquer. A segunda tem que começar sempre no mesmo ponto da primeira.
    #[test]
    fn entra_na_hora_exata() {
        use rodio::mixer::mixer;
        const OUT: usize = 48000;
        let flat = |rate: u32, secs: usize, v: f32| SamplesBuffer::new(2.try_into().unwrap(), rate.try_into().unwrap(), vec![v; rate as usize * 2 * secs]);
        for (ra, rb) in [(48000, 48000), (44100, 44100), (44100, 48000), (48000, 44100)] {
            for early in [0.31, 0.12, 0.0503, 0.011] {
                let (mix, mut out) = mixer(2.try_into().unwrap(), (OUT as u32).try_into().unwrap());
                let ((a, a_out), (b, b_out)) = (rodio::Player::new(), rodio::Player::new());
                let leave = Leave::default();
                a.append(Faded::new(flat(ra, 3, 0.25), 0.0, leave.clone()));
                mix.add(a_out);
                let before = ((2.0 - early) * OUT as f64) as usize * 2;
                let mut heard: Vec<f32> = out.by_ref().take(before).collect();
                b.append(Timed::new(Faded::new(flat(rb, 1, 0.5), 0.0, Leave::default()), leave, 2.0));
                mix.add(b_out);
                heard.extend(out.take(OUT));
                let first = heard.iter().position(|x| *x > 0.2).unwrap();
                let at = heard.iter().position(|x| *x > 0.5).unwrap();
                let ms = ((at - first) as f64 / 2.0 / OUT as f64 - 2.0) * 1000.0;
                assert!(ms.abs() < 1.0, "{ra}→{rb}, {early} s antes: {ms:.2} ms fora");
            }
        }
    }

    #[test]
    fn entra_e_sai_sem_mudar_o_volume_da_soma() {
        const RATE: usize = 1000;
        let ones = || SamplesBuffer::new(1.try_into().unwrap(), 1000.try_into().unwrap(), vec![1.0f32; RATE * 5]);
        let leave = Leave::default();
        let mut old = Faded::new(ones(), 0.0, leave.clone());
        assert!(old.by_ref().take(RATE).all(|x| x == 1.0), "sem pedido, passa igual");
        leave.after(2.0);
        let old: Vec<f32> = old.collect();
        assert_eq!(old.len(), RATE * 2, "acaba na hora pedida");
        let new: Vec<f32> = Faded::new(ones(), 2.0, Leave::default()).collect();
        assert!(new[0] == 0.0 && new[RATE * 2..].iter().all(|x| *x == 1.0));
        assert!(old.iter().zip(&new).all(|(a, b)| (a * a + b * b - 1.0).abs() < 1e-3));
        assert!(old.windows(2).all(|w| w[1] <= w[0]) && new.windows(2).all(|w| w[1] >= w[0]));
    }
}
