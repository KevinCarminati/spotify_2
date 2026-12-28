//! Transição suave: o fim de uma música se mistura com o começo da próxima.
use rodio::Source;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::Arc;

/// O pedido de "termine em tantos segundos" de uma música que está tocando.
#[derive(Clone, Default)]
pub struct Leave(Arc<AtomicU32>);

impl Leave {
    pub fn after(&self, secs: f64) {
        self.0.store((secs.max(0.01) as f32).to_bits(), Ordering::Relaxed);
    }
}

pub struct Faded<S> {
    source: S,
    leave: Leave,
    /// (amostras que já passaram, total): entrando
    enter: Option<(u32, u32)>,
    exit: Option<(u32, u32)>,
}

impl<S: Source> Faded<S> {
    /// `enter`: em quantos segundos chega ao volume normal; 0 = já começa nele.
    pub fn new(source: S, enter: f64, leave: Leave) -> Self {
        let mut f = Faded { source, leave, enter: None, exit: None };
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
            let secs = f32::from_bits(self.leave.0.load(Ordering::Relaxed));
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

#[cfg(test)]
mod tests {
    use super::*;
    use rodio::buffer::SamplesBuffer;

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
