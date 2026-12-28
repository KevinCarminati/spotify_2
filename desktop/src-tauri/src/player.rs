//! Motor de áudio, numa thread própria. A interface só manda comandos e recebe eventos, então a
//! música continua mesmo com a interface suspensa.
//!
//! Consumo: parado, a thread dorme (sem verificação periódica) e a placa de som é liberada
//! alguns segundos depois da pausa.
use crate::beat::{self, Beats};
use crate::history::{Heard, Meter};
use crate::covers;
use crate::equalizer::{Equalized, Equalizer, BANDS};
use crate::fade::{Faded, Leave, Timed};
use crate::loudness::{Level, Leveled};
use crate::library::Library;
use crate::mp4;
use crate::queue::{Item, Queue, Repeat};
use rodio::mixer::{mixer, Mixer};
use rodio::{Decoder, DeviceSinkBuilder, MixerDeviceSink, Player as Sink, Source};
use serde::{Deserialize, Serialize};
use std::fs::File;
use std::io::{BufReader, Seek};
use std::path::Path;
use std::sync::mpsc::{Receiver, RecvTimeoutError, Sender};
use std::sync::{Arc, RwLock};
use std::time::{Duration, Instant};

const RELEASE_AFTER: Duration = Duration::from_secs(5);
const SAVE_EVERY: Duration = Duration::from_secs(10);
/// quanto antes do fim a próxima música é aberta, para entrar sem pausa
const AHEAD: f64 = 10.0;
/// a transição ocupa no máximo esta parte de cada música
const FADE_PART: f64 = 1.0 / 6.0;
const FADE_MIN: f64 = 0.5;
/// no corte no tempo, quanto antes a próxima fica pronta para entrar: mais que uma volta do motor
const READY: f64 = 0.35;
/// se a análise não ficar pronta até aqui, a troca é a normal
const GIVE_UP: f64 = 3.0;

#[derive(Debug, Deserialize)]
#[serde(tag = "cmd", rename_all = "camelCase")]
pub enum Cmd {
    Play { ids: Vec<String>, start: usize, view: String },
    Toggle,
    Resume,
    Pause,
    Next,
    Prev,
    Seek { pos: f64 },
    Volume { value: f32 },
    Mute,
    Shuffle,
    Repeat,
    PlayNext { ids: Vec<String> },
    QueueRemove { key: u32 },
    QueueJump { key: u32 },
    /// Editor de letra: toca esta música a partir de `pos`, sem mexer na fila se ela já estiver lá.
    Listen { id: String, pos: f64 },
    /// Retrospectiva: toca esta música em volta, sem entrar no histórico, e guarda onde se estava.
    Guest { id: String },
    /// Retrospectiva fechada: volta para a música e o ponto de antes.
    GuestEnd,
    /// Editor aberto: no fim da música, para em vez de passar para a próxima.
    Hold { on: bool },
    /// Nivelar o volume entre as músicas (Configurações).
    #[serde(skip)]
    Level { on: bool },
    /// Transição suave, em segundos (0 = desligada), ou corte no tempo.
    #[serde(skip)]
    Fade { secs: f64, cut: bool },
    #[serde(skip)]
    Equalizer { on: bool, bands: [f32; BANDS] },
    /// Repetidas que saíram: `keep` toma o lugar delas na fila.
    #[serde(skip)]
    Replace { gone: Vec<String>, keep: String },
    /// Músicas apagadas: saem da fila; se a atual saiu, toca a próxima.
    #[serde(skip)]
    Forget { gone: Vec<String> },
    /// Repete os eventos com o estado atual (a interface acabou de abrir ou voltou).
    #[serde(skip)]
    Sync,
    #[serde(skip)]
    DeviceLost,
    #[serde(skip)]
    Quit(Sender<()>),
}

#[derive(Clone, Debug, Serialize)]
pub struct State {
    pub id: Option<String>,
    pub key: Option<u32>,
    pub playing: bool,
    pub pos: f64,
    pub duration: f64,
    pub volume: f32,
    pub muted: bool,
    pub shuffle: bool,
    pub repeat: Repeat,
    pub view: String,
}

#[derive(Clone, Debug, Serialize)]
pub struct Upcoming {
    pub items: Vec<Item>,
    pub total: usize,
}

pub enum Event {
    State(State),
    Queue(Upcoming),
    Error(String),
}

/// O que é lembrado ao fechar.
#[derive(Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct Saved {
    pub volume: f32,
    pub muted: bool,
    pub shuffle: bool,
    pub repeat: Repeat,
    pub view: String,
    pub queue: Vec<String>,
    pub index: usize,
    pub pos: f64,
    /// quando foi guardado (segundos desde 1970)
    pub updated: f64,
}

impl Default for Saved {
    fn default() -> Self {
        Saved {
            volume: 0.7,
            muted: false,
            shuffle: false,
            repeat: Repeat::Off,
            view: String::new(),
            queue: vec![],
            index: 0,
            pos: 0.0,
            updated: 0.0,
        }
    }
}

struct Output {
    sink: Sink,
    /// na transição, a música que está acabando
    leaving: Option<Sink>,
    /// onde as músicas se juntam, antes do equalizador
    mixer: Mixer,
    _device: MixerDeviceSink,
}

impl Output {
    fn sinks(&self) -> impl Iterator<Item = &Sink> {
        std::iter::once(&self.sink).chain(&self.leaving)
    }
}

/// O que tocava antes da retrospectiva.
struct Away {
    queue: Queue,
    view: String,
    meter: Meter,
    pos: f64,
    duration: f64,
    playing: bool,
}

pub struct Engine {
    lib: Arc<RwLock<Library>>,
    tx: Sender<Cmd>,
    emit: Box<dyn Fn(Event) + Send>,
    save: Box<dyn Fn(&Saved) + Send>,
    /// música ouvida, para o histórico; o `bool` diz se ela já terminou
    hear: Box<dyn Fn(Heard, bool) + Send>,
    meter: Meter,
    counted: Instant,
    queue: Queue,
    out: Option<Output>,
    /// a música atual está carregada no `out`
    loaded: bool,
    playing: bool,
    /// a próxima, já na fila da placa de som, a duração e o ajuste de volume dela
    ahead: Option<(Item, f64, Level, Leave)>,
    /// não abriu: quem avisa é a troca normal
    skip_ahead: Option<u32>,
    /// posição em que a música foi carregada (o rodio conta a partir daí)
    base: f64,
    duration: f64,
    volume: f32,
    muted: bool,
    /// nivelar o volume entre as músicas
    pub leveling: bool,
    /// ajuste da música carregada
    level: Level,
    /// transição suave, em segundos; 0 = desligada
    pub fade: f64,
    /// corte no tempo: a próxima entra na batida, assim que a atual cala
    pub cut: bool,
    beats: Beats,
    /// as duas músicas que já foram mandadas analisar
    asked: Option<(u32, u32)>,
    /// para a música carregada sair aos poucos
    leave: Leave,
    /// em que segundo do arquivo o `leave` começou a contar
    origin: f64,
    pub equalizer: Equalizer,
    view: String,
    paused_at: Instant,
    saved_at: Instant,
    hold: bool,
    away: Option<Away>,
}

impl Engine {
    pub fn new(
        lib: Arc<RwLock<Library>>,
        tx: Sender<Cmd>,
        saved: Saved,
        emit: Box<dyn Fn(Event) + Send>,
        save: Box<dyn Fn(&Saved) + Send>,
        hear: Box<dyn Fn(Heard, bool) + Send>,
    ) -> Self {
        let mut queue = Queue::default();
        queue.set(saved.queue, saved.index);
        queue.shuffle = saved.shuffle; // a ordem salva já é a embaralhada
        queue.repeat = saved.repeat;
        let mut e = Engine {
            lib,
            tx,
            emit,
            save,
            hear,
            meter: Meter::default(),
            counted: Instant::now(),
            queue,
            out: None,
            loaded: false,
            playing: false,
            ahead: None,
            skip_ahead: None,
            base: saved.pos.max(0.0),
            duration: 0.0,
            volume: saved.volume.clamp(0.0, 1.0),
            muted: saved.muted,
            leveling: false,
            level: Level::new(1.0),
            fade: 0.0,
            cut: false,
            beats: Beats::default(),
            asked: None,
            leave: Leave::default(),
            origin: 0.0,
            equalizer: Equalizer::default(),
            view: saved.view,
            paused_at: Instant::now(),
            saved_at: Instant::now(),
            hold: false,
            away: None,
        };
        e.duration = e.current_path().map_or(0.0, |p| covers::info(&p).duration);
        e
    }

    pub fn run(mut self, rx: Receiver<Cmd>) {
        loop {
            // tocando: confere o fim da música 10 vezes por segundo. Em pausa: só acorda para
            // liberar a placa de som. Parado: dorme até chegar um comando.
            let cmd = if self.playing {
                rx.recv_timeout(Duration::from_millis(100))
            } else if self.out.is_some() {
                rx.recv_timeout(RELEASE_AFTER.saturating_sub(self.paused_at.elapsed()))
            } else {
                rx.recv().map_err(|_| RecvTimeoutError::Disconnected)
            };
            self.count();
            self.crossed(); // antes do comando: ele vale para a música que está tocando agora
            match cmd {
                Ok(Cmd::Quit(done)) => {
                    self.back(false);
                    self.heard();
                    self.save_now();
                    self.out = None;
                    let _ = done.send(());
                    return;
                }
                Ok(cmd) => {
                    self.handle(cmd);
                    self.check_ahead();
                }
                Err(RecvTimeoutError::Timeout) => self.tick(),
                Err(RecvTimeoutError::Disconnected) => return,
            }
        }
    }

    /// Soma o tempo tocado desde a última volta. No editor de letra não conta: a mesma frase toca
    /// muitas vezes.
    fn count(&mut self) {
        let now = Instant::now();
        let step = now - std::mem::replace(&mut self.counted, now);
        let Some(item) = self.queue.current().filter(|_| self.playing && !self.hold && self.away.is_none()) else { return };
        let (lib, duration) = (&self.lib, self.duration);
        let old = self.meter.add(item.key, step, || {
            let lib = lib.read().unwrap();
            let (title, artist) = lib.tracks.get(&item.id).map(|t| (t.title.clone(), t.artist.clone())).unwrap_or_default();
            Heard::new(item.id.clone(), title, artist, duration)
        });
        if let Some(h) = old {
            (self.hear)(h, true);
        }
    }

    /// Volta ao que tocava antes da retrospectiva. `resume`: continua tocando, se tocava.
    fn back(&mut self, resume: bool) {
        let Some(a) = self.away.take() else { return };
        self.unload();
        (self.queue, self.view, self.meter) = (a.queue, a.view, a.meter);
        (self.base, self.duration, self.playing) = (a.pos, a.duration, false);
        self.paused_at = Instant::now();
        if a.playing && resume {
            self.resume();
        }
        self.save_now();
        self.emit_queue();
    }

    /// A música acabou, foi trocada ou recomeçou.
    fn heard(&mut self) {
        if let Some(h) = self.meter.done() {
            (self.hear)(h, true);
        }
    }

    fn tick(&mut self) {
        if !self.playing {
            self.unload();
            return;
        }
        if self.out.as_ref().is_some_and(|o| o.sink.empty()) {
            if self.hold {
                self.halt();
                self.emit_state();
            } else {
                self.advance(true, false);
            }
        } else {
            if self.saved_at.elapsed() > SAVE_EVERY {
                self.save_now();
            }
            if let Some(o) = self.out.as_mut().filter(|o| o.leaving.as_ref().is_some_and(|s| s.empty())) {
                o.leaving = None;
            }
            if !self.blend() && !self.cut() {
                self.look_ahead();
            }
        }
    }

    // ------------------------------------------------------------- transição suave
    /// Perto do fim, começa a próxima por cima da atual. false: esta troca é a sem pausa.
    fn blend(&mut self) -> bool {
        if self.fade <= 0.0 || self.ahead.is_some() || self.hold || !self.loaded || self.duration <= 0.0 {
            return false;
        }
        let Some((next, path, length)) = self.apart() else { return false };
        let short = if length > 0.0 { length.min(self.duration) } else { self.duration };
        let time = self.fade.min(short * FADE_PART);
        if time < FADE_MIN {
            return false;
        }
        let left = self.duration - self.pos();
        if left > time {
            return true; // ainda não é hora
        }
        let Ok((source, duration)) = open(&path, 0.0) else {
            self.skip_ahead = Some(next.key); // quem avisa é a troca normal
            return false;
        };
        let left = left.max(0.05);
        let old = std::mem::take(&mut self.leave);
        let (level, gain) = (Level::new(self.level_of(&next.id)), self.gain());
        let out = self.out.as_mut().unwrap();
        let sink = Sink::connect_new(&out.mixer);
        sink.set_volume(gain);
        sink.append(Leveled::new(Faded::new(source, left, self.leave.clone()), level.clone()));
        old.after(left);
        out.leaving = Some(std::mem::replace(&mut out.sink, sink));
        self.level = level;
        self.passed(duration, 0.0, 0.0);
        true
    }

    /// A próxima, o arquivo e a duração dela, se a troca puder ser mexida. Repetindo a mesma, ou
    /// seguindo o álbum, não: uma música foi feita para emendar na outra.
    fn apart(&self) -> Option<(Item, std::path::PathBuf, f64)> {
        let next = self.queue.peek().filter(|i| self.skip_ahead != Some(i.key))?;
        let now = self.queue.current()?;
        let lib = self.lib.read().unwrap();
        let (a, b) = (lib.tracks.get(&now.id)?, lib.tracks.get(&next.id)?);
        let apart = now.key != next.key && !a.leads_to(b, self.queue.shuffle);
        apart.then(|| (next.clone(), b.path.clone(), b.duration))
    }

    // ------------------------------------------------------------- corte no tempo
    /// Quando a atual cala, a próxima entra na contagem dela, já no primeiro som. false: esta troca é a
    /// sem pausa.
    fn cut(&mut self) -> bool {
        if !self.cut || self.fade > 0.0 || self.ahead.is_some() || self.hold || !self.loaded {
            return false;
        }
        let Some((next, path, _)) = self.apart() else { return false };
        let (Some(key), Some(now)) = (self.queue.current().map(|i| i.key), self.current_path()) else { return false };
        if self.asked != Some((key, next.key)) {
            self.asked = Some((key, next.key));
            self.beats.want(now.clone());
            self.beats.want(path.clone());
        }
        let (Some(a), Some(b)) = (self.beats.get(&now), self.beats.get(&path)) else {
            return self.duration - self.pos() > GIVE_UP; // ainda analisando
        };
        let (Some(a), Some(b)) = (a, b) else { return false };
        let at = beat::entry(&a, &b);
        let here = self.origin + self.leave.played();
        if at.min(a.end) - here > READY {
            return true; // ainda não é hora
        }
        let Ok((mut source, duration)) = open(&path, 0.0) else {
            self.skip_ahead = Some(next.key);
            return false;
        };
        // conta as amostras em vez de avançar no arquivo: num MP3, avançar pode cair um pouco fora
        let skip = (b.start * source.sample_rate().get() as f64).round() as usize * source.channels().get() as usize;
        source.by_ref().take(skip).for_each(drop);
        let old = std::mem::take(&mut self.leave);
        let (level, gain) = (Level::new(self.level_of(&next.id)), self.gain());
        let out = self.out.as_mut().unwrap();
        let (sink, sound) = Sink::new();
        sink.set_volume(gain);
        let wait = (at - self.origin - old.played()).max(0.0);
        let music = Leveled::new(Faded::new(source, 0.0, self.leave.clone()), level.clone());
        sink.append(Timed::new(music, old, at - self.origin));
        out.mixer.add(sound); // só agora: ligado vazio, o rodio lê os primeiros 10 ms no formato errado
        // a atual fica até o fim: depois deste ponto só resta o eco dela
        out.leaving = Some(std::mem::replace(&mut out.sink, sink));
        self.level = level;
        self.passed(duration, b.start, b.start - wait);
        true
    }

    /// A fila acompanha: a próxima já está tocando, desde o segundo `origin` dela. `base`: o mesmo,
    /// descontando a espera, que o rodio conta como tempo tocado.
    fn passed(&mut self, duration: f64, origin: f64, base: f64) {
        self.heard();
        self.queue.next(true, false);
        (self.duration, self.origin, self.base) = (duration, origin, base);
        self.save_now();
        self.emit_state();
        self.emit_queue();
    }

    // ------------------------------------------------------------- troca sem pausa
    /// Perto do fim, põe a próxima na fila da placa de som: ela começa na amostra seguinte à última.
    fn look_ahead(&mut self) {
        if self.ahead.is_some() || self.hold || !self.loaded || self.duration <= 0.0 || self.duration - self.pos() > AHEAD {
            return;
        }
        let Some(next) = self.queue.peek().filter(|i| self.skip_ahead != Some(i.key)).cloned() else { return };
        let path = self.lib.read().unwrap().tracks.get(&next.id).map(|t| t.path.clone());
        match path.map(|p| open(&p, 0.0)) {
            Some(Ok((source, duration))) => {
                let level = Level::new(self.level_of(&next.id));
                let leave = Leave::default();
                self.out.as_ref().unwrap().sink.append(Leveled::new(Faded::new(source, 0.0, leave.clone()), level.clone()));
                self.ahead = Some((next, duration, level, leave));
            }
            _ => self.skip_ahead = Some(next.key),
        }
    }

    /// A placa de som já passou para a próxima? Então a fila acompanha.
    fn crossed(&mut self) {
        if self.ahead.is_none() || self.out.as_ref().is_none_or(|o| o.sink.len() > 1) {
            return;
        }
        let (_, duration, level, leave) = self.ahead.take().unwrap();
        self.level = level;
        self.leave = leave;
        self.passed(duration, 0.0, 0.0);
    }

    /// A fila mudou depois de a próxima ser aberta: recarrega a atual do mesmo ponto, sem ela.
    fn check_ahead(&mut self) {
        let Some((item, ..)) = &self.ahead else { return };
        if !self.hold && self.queue.peek() == Some(item) {
            return;
        }
        let pos = self.pos();
        if !self.playing {
            self.unload();
        } else if let Err(e) = self.start(pos) {
            self.halt();
            (self.emit)(Event::Error(format!("Não deu para tocar: {e}")));
            self.emit_state();
        }
    }

    fn current_path(&self) -> Option<std::path::PathBuf> {
        let id = &self.queue.current()?.id;
        Some(self.lib.read().unwrap().tracks.get(id)?.path.clone())
    }

    fn pos(&self) -> f64 {
        let p = match &self.out {
            Some(o) if self.loaded => self.base + o.sink.get_pos().as_secs_f64(),
            _ => self.base,
        };
        if self.duration > 0.0 { p.clamp(0.0, self.duration) } else { p.max(0.0) }
    }

    fn gain(&self) -> f32 {
        if self.muted { 0.0 } else { self.volume }
    }

    /// Quanto mudar o volume desta música para ficar igual ao das outras.
    fn level_of(&self, id: &str) -> f32 {
        if !self.leveling {
            return 1.0;
        }
        self.lib.read().unwrap().tracks.get(id).and_then(|t| t.loudness).map_or(1.0, |(_, l)| l.gain())
    }

    /// Ligou ou desligou: vale já para a que está tocando.
    fn apply_level(&self) {
        if let Some(i) = self.queue.current() {
            self.level.set(self.level_of(&i.id));
        }
        if let Some((i, _, level, _)) = &self.ahead {
            level.set(self.level_of(&i.id));
        }
    }

    /// Solta o arquivo e a placa de som, guardando a posição.
    fn unload(&mut self) {
        self.base = self.pos();
        self.ahead = None;
        self.loaded = false;
        self.out = None;
    }

    /// Carrega e toca a música atual a partir de `pos`.
    fn start(&mut self, pos: f64) -> Result<(), String> {
        let path = self.current_path().ok_or("música não encontrada no banco")?;
        let (source, duration) = open(&path, pos)?;
        if self.out.is_none() {
            let tx = self.tx.clone();
            let mut device = DeviceSinkBuilder::from_default_device()
                .map(|b| b.with_error_callback(move |_| drop(tx.send(Cmd::DeviceLost))))
                .and_then(|b| b.open_stream())
                .map_err(|e| format!("nenhuma saída de som disponível ({e})"))?;
            device.log_on_drop(false);
            let (mixer, all) = mixer(device.config().channel_count(), device.config().sample_rate());
            device.mixer().add(Equalized::new(all, self.equalizer.clone()));
            self.out = Some(Output { sink: Sink::connect_new(&mixer), leaving: None, mixer, _device: device });
        }
        let gain = self.gain();
        self.level = Level::new(self.queue.current().map_or(1.0, |i| self.level_of(&i.id)));
        self.leave = Leave::default();
        let out = self.out.as_mut().unwrap();
        out.leaving = None;
        // um Sink novo a cada música: trocar e avançar não esperam a anterior esvaziar
        out.sink = Sink::connect_new(&out.mixer);
        out.sink.set_volume(gain);
        out.sink.append(Leveled::new(Faded::new(source, 0.0, self.leave.clone()), self.level.clone()));
        (self.ahead, self.skip_ahead) = (None, None);
        self.duration = duration;
        self.base = pos;
        self.origin = pos;
        self.loaded = true;
        self.playing = true;
        Ok(())
    }

    /// Toca a música atual; se não der, avisa e tenta as próximas.
    fn play_current(&mut self) {
        self.heard();
        for _ in 0..self.queue.items.len() {
            let Err(e) = self.start(0.0) else {
                self.save_now();
                return;
            };
            let name = self.queue.current().and_then(|i| {
                self.lib.read().unwrap().tracks.get(&i.id).map(|t| t.title.clone())
            });
            (self.emit)(Event::Error(format!("Não deu para tocar “{}”: {e}", name.unwrap_or_default())));
            if e.starts_with("nenhuma saída") || !self.queue.next(true, true) {
                break;
            }
        }
        self.halt();
    }

    fn halt(&mut self) {
        self.heard();
        self.playing = false;
        self.unload();
        self.base = 0.0;
        self.save_now();
    }

    fn advance(&mut self, auto: bool, skip: bool) {
        if self.queue.next(auto, skip) {
            self.play_current();
        } else {
            self.halt();
        }
        self.emit_state();
        self.emit_queue();
    }

    fn resume(&mut self) {
        if self.playing || self.queue.current().is_none() {
            return;
        }
        if self.loaded && self.out.is_some() {
            self.out.as_ref().unwrap().sinks().for_each(Sink::play);
            self.playing = true;
        } else if let Err(e) = self.start(self.base) {
            (self.emit)(Event::Error(format!("Não deu para tocar: {e}")));
        }
    }

    fn pause(&mut self) {
        if !self.playing {
            return;
        }
        if let Some(o) = &self.out {
            o.sinks().for_each(Sink::pause);
        }
        self.playing = false;
        self.paused_at = Instant::now();
        self.save_now();
    }

    fn handle(&mut self, cmd: Cmd) {
        match cmd {
            Cmd::Guest { id } => {
                self.back(false);
                self.save_now();
                let (pos, duration, playing) = (self.pos(), self.duration, self.playing);
                let mut alone = Queue::default();
                alone.repeat = Repeat::One;
                alone.set(vec![id], 0);
                self.away = Some(Away {
                    queue: std::mem::replace(&mut self.queue, alone),
                    view: std::mem::take(&mut self.view),
                    meter: std::mem::take(&mut self.meter),
                    pos, duration, playing,
                });
                if let Err(e) = self.start(0.0) {
                    self.back(true);
                    (self.emit)(Event::Error(format!("Não deu para tocar a música do ano: {e}")));
                }
                self.emit_queue();
            }
            Cmd::GuestEnd => self.back(true),
            Cmd::Play { ids, start, view } => {
                self.back(false);
                self.queue.set(ids, start);
                self.view = view;
                self.play_current();
                self.emit_queue();
            }
            Cmd::Toggle if self.playing => self.pause(),
            Cmd::Toggle | Cmd::Resume => self.resume(),
            Cmd::Pause => self.pause(),
            Cmd::Next => return self.advance(false, false),
            Cmd::Prev => {
                if self.pos() <= 3.0 {
                    self.queue.prev();
                    self.emit_queue();
                }
                self.play_current();
            }
            Cmd::Seek { pos } => {
                let pos = pos.clamp(0.0, (self.duration - 0.2).max(0.0));
                if self.playing {
                    if let Err(e) = self.start(pos) {
                        (self.emit)(Event::Error(format!("Não deu para avançar: {e}")));
                    }
                } else {
                    self.unload();
                    self.base = pos;
                }
            }
            Cmd::Volume { value } => {
                self.volume = value.clamp(0.0, 1.0);
                self.muted = false;
                self.apply_gain();
            }
            Cmd::Mute => {
                if self.volume <= 0.0 {
                    self.volume = 0.5;
                    self.muted = false;
                } else {
                    self.muted = !self.muted;
                }
                self.apply_gain();
            }
            Cmd::Shuffle => {
                self.queue.set_shuffle(!self.queue.shuffle);
                self.emit_queue();
            }
            Cmd::Repeat => {
                self.queue.repeat = match self.queue.repeat {
                    Repeat::Off => Repeat::All,
                    Repeat::All => Repeat::One,
                    Repeat::One => Repeat::Off,
                }
            }
            Cmd::PlayNext { ids } => {
                let empty = self.queue.items.is_empty();
                self.queue.play_next(ids);
                if empty {
                    self.play_current();
                }
                self.emit_queue();
            }
            Cmd::QueueRemove { key } => {
                self.queue.remove(key);
                self.emit_queue();
            }
            Cmd::QueueJump { key } => {
                if self.queue.jump(key) {
                    self.play_current();
                    self.emit_queue();
                }
            }
            Cmd::Listen { id, pos } => {
                self.back(false);
                if self.queue.current().is_none_or(|i| i.id != id) {
                    let key = self.queue.items.iter().find(|i| i.id == id).map(|i| i.key);
                    if !key.is_some_and(|k| self.queue.jump(k)) {
                        self.queue.set(vec![id], 0);
                        self.view.clear();
                    }
                    self.emit_queue();
                }
                if let Err(e) = self.start(pos.max(0.0)) {
                    self.halt();
                    (self.emit)(Event::Error(format!("Não deu para tocar: {e}")));
                }
            }
            Cmd::Hold { on } => self.hold = on,
            Cmd::Level { on } => {
                self.leveling = on;
                self.apply_level();
            }
            Cmd::Fade { secs, cut } => (self.fade, self.cut) = (secs, cut),
            Cmd::Equalizer { on, bands } => return self.equalizer.set(on, bands),
            Cmd::Replace { gone, keep } => {
                let current = self.queue.current().is_some_and(|i| gone.contains(&i.id));
                self.meter.replace(&gone, &keep);
                if let Some(a) = &mut self.away {
                    a.meter.replace(&gone, &keep);
                    a.queue.items.iter_mut().filter(|i| gone.contains(&i.id)).for_each(|i| i.id.clone_from(&keep));
                }
                for i in self.queue.items.iter_mut().filter(|i| gone.contains(&i.id)) {
                    i.id.clone_from(&keep);
                }
                if current {
                    let playing = self.playing;
                    self.unload(); // guarda a posição e solta o arquivo que saiu
                    self.playing = false;
                    self.duration = self.current_path().map_or(0.0, |p| covers::info(&p).duration);
                    self.base = self.pos();
                    if playing {
                        self.resume();
                    }
                }
                self.save_now();
                self.emit_queue();
            }
            Cmd::Forget { gone } => {
                if let Some(a) = &mut self.away {
                    if let Some(more) = a.queue.forget(&gone) {
                        (a.pos, a.playing, a.meter) = (0.0, a.playing && more, Meter::default());
                    }
                }
                if let Some(more) = self.queue.forget(&gone) {
                    let playing = self.playing;
                    self.halt();
                    self.duration = self.current_path().map_or(0.0, |p| covers::info(&p).duration);
                    if playing && more {
                        self.play_current();
                    }
                }
                self.save_now();
                self.emit_queue();
            }
            Cmd::Sync => self.emit_queue(),
            Cmd::DeviceLost => {
                // fone desconectado, por exemplo: continua na nova saída padrão
                let playing = self.playing;
                self.unload();
                self.playing = false;
                if playing {
                    std::thread::sleep(Duration::from_millis(400));
                    self.resume();
                }
            }
            Cmd::Quit(_) => {}
        }
        self.emit_state();
    }

    fn apply_gain(&self) {
        if let Some(o) = &self.out {
            o.sinks().for_each(|s| s.set_volume(self.gain()));
        }
    }

    fn emit_state(&self) {
        let cur = self.queue.current();
        (self.emit)(Event::State(State {
            id: cur.map(|i| i.id.clone()),
            key: cur.map(|i| i.key),
            playing: self.playing,
            pos: self.pos(),
            duration: self.duration,
            volume: self.volume,
            muted: self.muted,
            shuffle: self.queue.shuffle,
            repeat: self.queue.repeat,
            view: self.view.clone(),
        }));
    }

    /// Só o começo do que vem a seguir: a fila pode ter milhares de músicas.
    fn emit_queue(&self) {
        let rest = self.queue.items.get(self.queue.pos + 1..).unwrap_or_default();
        (self.emit)(Event::Queue(Upcoming {
            items: rest.iter().take(100).cloned().collect(),
            total: rest.len(),
        }));
    }

    fn save_now(&mut self) {
        self.saved_at = Instant::now();
        if self.away.is_some() {
            return; // o que vale guardar é o que tocava antes, já guardado
        }
        if let Some(h) = self.meter.now() {
            (self.hear)(h, false);
        }
        (self.save)(&Saved {
            volume: self.volume,
            muted: self.muted,
            shuffle: self.queue.shuffle,
            repeat: self.queue.repeat,
            view: self.view.clone(),
            queue: self.queue.items.iter().map(|i| i.id.clone()).collect(),
            index: self.queue.pos,
            pos: (self.pos() * 10.0).round() / 10.0,
            updated: crate::db::seconds(),
        });
    }
}

/// Abre o arquivo já na posição pedida. O `File` do Rust permite que outros renomeiem ou apaguem
/// o arquivo enquanto ele toca (FILE_SHARE_DELETE), ao contrário do pygame.
pub fn open(path: &Path, pos: f64) -> Result<(Song, f64), String> {
    let mut file = File::open(path).map_err(|_| "arquivo não encontrado".to_string())?;
    let len = file.metadata().map_err(|e| e.to_string())?.len();
    let ext = path.extension().unwrap_or_default().to_string_lossy().to_lowercase();
    let edges = if ext == "m4a" { mp4::edges(&mut file) } else { None };
    file.rewind().map_err(|e| e.to_string())?;
    let mut dec = Decoder::builder()
        .with_data(BufReader::with_capacity(64 * 1024, file))
        .with_byte_len(len)
        .with_seekable(true)
        .with_hint(&ext)
        .build()
        .map_err(|_| "formato não reconhecido ou arquivo estragado".to_string())?;
    let mut duration = edges.map_or_else(|| covers::info(path).duration, |e| e.length);
    if duration <= 0.0 {
        duration = dec.total_duration().map_or(0.0, |d| d.as_secs_f64());
    }
    let (rate, channels) = (dec.sample_rate().get() as f64, dec.channels().get() as u64);
    let start = edges.map_or(0.0, |e| e.start);
    if pos > 0.0 {
        dec.try_seek(Duration::from_secs_f64(start + pos)).map_err(|e| format!("{e:?}"))?;
    } else {
        let skip = (start * rate).round() as u64 * channels;
        dec.by_ref().take(skip as usize).for_each(drop);
    }
    let left = edges.map(|e| ((e.length - pos).max(0.0) * rate).round() as u64 * channels);
    Ok((Song { dec, left }, duration))
}

/// O som de um arquivo, sem o silêncio que o formato põe no fim.
pub struct Song {
    dec: Decoder<BufReader<File>>,
    /// quantas amostras faltam, quando o arquivo diz
    left: Option<u64>,
}

impl Iterator for Song {
    type Item = f32;
    fn next(&mut self) -> Option<f32> {
        if let Some(n) = &mut self.left {
            *n = n.checked_sub(1)?;
        }
        self.dec.next()
    }
}

impl Source for Song {
    fn current_span_len(&self) -> Option<usize> {
        let n = self.dec.current_span_len();
        match self.left {
            Some(left) => Some(n.map_or(left as usize, |n| n.min(left as usize))),
            None => n,
        }
    }
    fn channels(&self) -> rodio::ChannelCount {
        self.dec.channels()
    }
    fn sample_rate(&self) -> rodio::SampleRate {
        self.dec.sample_rate()
    }
    fn total_duration(&self) -> Option<Duration> {
        self.dec.total_duration()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::track::Track;
    use std::path::PathBuf;
    use std::sync::mpsc;

    /// Áudios gerados com o ffmpeg (tests/audio): um tom que muda de 440 para 1760 Hz aos 5 s.
    fn sample(ext: &str) -> PathBuf {
        let dir = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/audio");
        dir.join(format!("tom.{ext}"))
    }

    /// Frequência aproximada, contando passagens por zero em 0,5 s do canal esquerdo.
    fn hz(dec: &mut Song) -> f32 {
        let (ch, rate) = (dec.channels().get() as usize, dec.sample_rate().get() as usize);
        let s: Vec<f32> = dec.take(rate * ch / 2).step_by(ch).collect();
        assert_eq!(s.len(), rate / 2);
        s.windows(2).filter(|w| w[0] <= 0.0 && w[1] > 0.0).count() as f32 * 2.0
    }

    /// O que sai na placa de som quando uma música emenda na outra: nem silêncio, nem trecho a menos.
    #[test]
    fn emenda_sem_pausa() {
        for (a, b) in [("wav", "wav"), ("flac", "flac"), ("mp3", "mp3"), ("ogg", "ogg"), ("mp3", "flac"), ("m4a", "m4a"), ("m4a", "mp3"), ("flac", "m4a")] {
            let (sink, out) = Sink::new();
            let (first, second) = (open(&sample(a), 9.0).unwrap().0, open(&sample(b), 0.0).unwrap().0);
            let (ch, rate) = (first.channels().get() as usize, first.sample_rate().get() as usize);
            sink.append(first);
            sink.append(second);
            assert_eq!(sink.len(), 2);
            let s: Vec<f32> = out.take(rate * ch * 2).step_by(ch).collect();
            assert_eq!(sink.len(), 1, "{a}→{b}: passou para a segunda, e a contagem mostra");
            let (mut quiet, mut worst) = (0, 0);
            for x in &s[rate / 10..] {
                quiet = if x.abs() < 0.001 { quiet + 1 } else { 0 };
                worst = worst.max(quiet);
            }
            let ms = worst as f32 * 1000.0 / rate as f32;
            assert!(ms < 3.0, "{a}→{b}: {ms} ms de silêncio");
        }
    }

    #[test]
    fn formatos_tocam_e_avancam() {
        for ext in ["mp3", "flac", "ogg", "wav", "m4a"] {
            let (mut d, dur) = open(&sample(ext), 1.0).unwrap();
            assert!((dur - 10.0).abs() < 0.2, "{ext}: duração {dur}");
            let f = hz(&mut d);
            assert!((f - 440.0).abs() < 15.0, "{ext} em 1 s: {f} Hz");
            let f = hz(&mut open(&sample(ext), 7.0).unwrap().0);
            assert!((f - 1760.0).abs() < 25.0, "{ext} em 7 s: {f} Hz");
        }
    }

    #[test]
    fn precisao_do_avanco() {
        for ext in ["mp3", "flac", "ogg", "wav", "m4a"] {
            // a partir de 4,8 s, a troca de tom tem que aparecer 0,2 s depois
            let (d, _) = open(&sample(ext), 4.8).unwrap();
            let (ch, rate) = (d.channels().get() as usize, d.sample_rate().get() as usize);
            let s: Vec<f32> = d.take(rate * ch).step_by(ch).collect();
            let w = rate / 50;
            let at = s
                .chunks(w)
                .position(|c| c.windows(2).filter(|w| w[0] <= 0.0 && w[1] > 0.0).count() > 22)
                .unwrap() as f32 / 50.0;
            assert!((at - 0.2).abs() <= 0.06, "{ext}: troca de tom em {at} s, esperado 0,2");
        }
    }

    /// O corte no tempo conta com isto: depois de avançar, o som é mesmo o daquele segundo.
    #[test]
    #[ignore = "usa as músicas de teste"]
    fn avancar_num_mp3_de_verdade() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../outras");
        let songs = std::fs::read_dir(dir).unwrap().map(|e| e.unwrap().path()).filter(|p| p.extension().is_some_and(|e| e == "mp3"));
        for path in songs.step_by(4) {
            let whole = open(&path, 0.0).unwrap().0;
            let (ch, rate) = (whole.channels().get() as usize, whole.sample_rate().get() as usize);
            let whole: Vec<f32> = whole.step_by(ch).collect();
            for pos in [47.3, 95.77] {
                let part: Vec<f32> = open(&path, pos).unwrap().0.step_by(ch).skip(rate / 2).take(4000).collect();
                let at = (pos * rate as f64) as i64 + rate as i64 / 2;
                let miss = |k: i64| part.iter().zip(&whole[(at + k) as usize..]).step_by(3).map(|(a, b)| (a - b).powi(2)).sum::<f32>();
                let best = (-4000..4000).min_by(|a, b| miss(*a).total_cmp(&miss(*b))).unwrap();
                println!("{:>6.1} ms em {pos} s: {}", best as f64 * 1000.0 / rate as f64, path.file_name().unwrap().to_string_lossy());
            }
        }
    }

    #[test]
    fn renomear_enquanto_toca() {
        let dir = std::env::temp_dir().join(format!("s2-ren-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let (a, b) = (dir.join("0001 - A - Um.mp3"), dir.join("0002 - A - Um.mp3"));
        std::fs::copy(sample("mp3"), &a).unwrap();
        let (mut d, _) = open(&a, 0.0).unwrap();
        assert!(d.by_ref().take(1000).count() == 1000);
        std::fs::rename(&a, &b).expect("o Windows recusou renomear o arquivo aberto");
        assert!(d.count() > 200_000, "continua lendo até o fim depois de renomear");
        std::fs::remove_dir_all(dir).unwrap();
    }

    /// Motor completo na placa de som de verdade, mudo. `cargo test -- --ignored`
    #[test]
    #[ignore = "usa a placa de som"]
    fn motor_completo() {
        let mut lib = Library::default();
        for ext in ["mp3", "flac"] {
            lib.tracks.insert(ext.into(), Track::new(ext.into(), sample(ext)));
        }
        lib.tracks.insert("ruim".into(), Track::new("ruim".into(), "Z:\\nada.mp3".into()));
        let (tx, rx) = mpsc::channel();
        let (etx, erx) = mpsc::channel();
        let saved = Saved { muted: true, ..Default::default() };
        let kept = Arc::new(std::sync::Mutex::new(None));
        let keep = kept.clone();
        let e = Engine::new(
            Arc::new(RwLock::new(lib)),
            tx.clone(),
            saved,
            Box::new(move |ev| drop(etx.send(ev))),
            Box::new(move |s: &Saved| *keep.lock().unwrap() = Some(s.clone())),
            Box::new(|_, _| {}),
        );
        std::thread::spawn(move || e.run(rx));
        let state = || loop {
            if let Event::State(s) = erx.recv_timeout(Duration::from_secs(5)).unwrap() {
                return s;
            }
        };
        let ids = ["ruim", "mp3", "flac"].map(String::from).to_vec();
        tx.send(Cmd::Play { ids, start: 0, view: "x".into() }).unwrap();
        let s = state();
        assert_eq!((s.id.as_deref(), s.playing), (Some("mp3"), true), "pula a que não abre");
        tx.send(Cmd::Seek { pos: 9.0 }).unwrap();
        assert!((state().pos - 9.0).abs() < 0.2);
        let t = Instant::now();
        let s = state();
        assert_eq!(s.id.as_deref(), Some("flac"), "passa sozinha para a próxima");
        let took = t.elapsed().as_secs_f32();
        assert!((0.7..1.3).contains(&took), "acabou em {took} s");
        std::thread::sleep(Duration::from_millis(700));
        tx.send(Cmd::Pause).unwrap();
        let s = state();
        assert!(!s.playing && (0.4..1.2).contains(&s.pos), "{s:?}");
        std::thread::sleep(RELEASE_AFTER + Duration::from_millis(500)); // solta a placa de som
        tx.send(Cmd::Toggle).unwrap();
        let r = state();
        assert!(r.playing && (r.pos - s.pos).abs() < 0.2, "volta do mesmo ponto: {r:?}");
        // com transição: a próxima entra antes de a atual acabar, e pausar para as duas
        tx.send(Cmd::Equalizer { on: true, bands: [6.0, 0.0, 0.0, 0.0, 3.0] }).unwrap();
        tx.send(Cmd::Fade { secs: 12.0, cut: false }).unwrap();
        state();
        let ids = ["mp3", "flac"].map(String::from).to_vec();
        tx.send(Cmd::Play { ids, start: 0, view: "x".into() }).unwrap();
        state();
        tx.send(Cmd::Seek { pos: 7.0 }).unwrap();
        let t = Instant::now();
        assert_eq!(state().id.as_deref(), Some("mp3"));
        let s = state();
        let took = t.elapsed().as_secs_f64();
        assert_eq!((s.id.as_deref(), s.playing), (Some("flac"), true));
        let want = 3.0 - 10.0 * FADE_PART; // a música tem 10 s: a transição é mais curta que a pedida
        assert!((took - want).abs() < 0.35, "começou em {took} s, esperado {want}");
        std::thread::sleep(Duration::from_millis(500));
        tx.send(Cmd::Pause).unwrap();
        let s = state();
        assert!(!s.playing && (0.3..0.9).contains(&s.pos), "{s:?}");
        tx.send(Cmd::Toggle).unwrap();
        assert!(state().playing);
        // corte no tempo: o tom não tem batida, então só pula o silêncio e entra depois do fim
        tx.send(Cmd::Fade { secs: 0.0, cut: true }).unwrap();
        state();
        let ids = ["mp3", "flac"].map(String::from).to_vec();
        tx.send(Cmd::Play { ids, start: 0, view: "x".into() }).unwrap();
        state();
        tx.send(Cmd::Seek { pos: 6.0 }).unwrap();
        let t = Instant::now();
        assert_eq!(state().id.as_deref(), Some("mp3"));
        let s = state();
        let took = t.elapsed().as_secs_f64();
        assert_eq!((s.id.as_deref(), s.playing), (Some("flac"), true));
        assert!((3.4..4.1).contains(&took), "corte: trocou em {took} s");
        std::thread::sleep(Duration::from_millis(1500));
        tx.send(Cmd::Pause).unwrap();
        let p = state().pos;
        assert!((0.8..1.7).contains(&p), "corte: posição {p}");
        // retrospectiva: a do ano toca em volta e, ao fechar, tudo volta ao que era
        tx.send(Cmd::Toggle).unwrap();
        let before = state();
        assert!(before.playing);
        let guest = || Cmd::Guest { id: "mp3".into() };
        tx.send(guest()).unwrap();
        let g = state();
        assert_eq!((g.id.as_deref(), g.playing, g.view.as_str()), (Some("mp3"), true, ""));
        std::thread::sleep(Duration::from_millis(900));
        tx.send(Cmd::GuestEnd).unwrap();
        let s = state();
        assert_eq!((s.id, s.key, s.playing, s.view), (before.id, before.key, true, "x".into()));
        assert!((s.pos - before.pos).abs() < 0.3, "volta ao mesmo ponto: {} e {}", s.pos, before.pos);
        tx.send(Cmd::Pause).unwrap();
        let p = state().pos;
        tx.send(guest()).unwrap();
        assert!(state().playing);
        tx.send(Cmd::GuestEnd).unwrap();
        let s = state();
        assert!(!s.playing && (s.pos - p).abs() < 0.05, "estava em pausa: continua em pausa");
        tx.send(Cmd::Guest { id: "ruim".into() }).unwrap();
        let s = state();
        assert!(s.id.as_deref() == Some("flac") && !s.playing, "a do ano não abre: fica como estava");
        tx.send(guest()).unwrap();
        state();
        let (q, w) = mpsc::channel();
        tx.send(Cmd::Quit(q)).unwrap();
        w.recv_timeout(Duration::from_secs(3)).unwrap();
        let last = kept.lock().unwrap().clone().unwrap();
        assert_eq!((last.queue.len(), last.view.as_str()), (2, "x"), "fechou no meio da retrospectiva: guarda a fila de antes");
    }
}
