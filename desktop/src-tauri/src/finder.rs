//! Procura os álbuns das músicas que não têm um. Nada é guardado na biblioteca aqui: o que for achado
//! espera o usuário conferir. O andamento fica num arquivo, para não se perder se o app fechar.
use crate::albums::{key, Item};
use crate::track::Track;
use crate::web::{is_code, Fail, Web};
use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::{HashMap, HashSet};
use std::sync::LazyLock;
use std::time::Duration;

/// O MusicBrainz pede no máximo um pedido por segundo.
const PACE: Duration = Duration::from_millis(1200);
/// Esperas depois de uma recusa.
const WAITS: [u64; 5] = [3, 6, 12, 24, 45];
/// Músicas seguidas sem resposta: o serviço está fora do ar.
const GIVE_UP: usize = 3;
const OPTIONS: usize = 4;

/// Um álbum possível.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Found {
    /// código no MusicBrainz
    pub group: String,
    pub name: String,
    pub artist: String,
    pub year: Option<u32>,
    /// lançada sozinha
    pub single: bool,
    pub art: Option<String>,
    pub songs: Vec<Item>,
}

/// Música com mais de um álbum possível: quem escolhe é o usuário.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Ask {
    pub id: String,
    pub options: Vec<Found>,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct State {
    pub done: usize,
    pub total: usize,
    /// parou ou terminou: falta conferir
    pub ended: bool,
    pub error: Option<String>,
    pub found: Vec<Found>,
    pub asks: Vec<Ask>,
    /// já procuradas sem resultado, nesta busca e nas anteriores
    pub missed: HashSet<String>,
}

impl State {
    pub fn arts(&self) -> impl Iterator<Item = &String> {
        self.found.iter().chain(self.asks.iter().flat_map(|a| &a.options)).filter_map(|f| f.art.as_ref())
    }
    /// Há algo para mostrar: procurando, ou esperando a conferência.
    pub fn active(&self) -> bool {
        self.total > 0
    }
    /// Guarda só o que já foi procurado, para a próxima busca começar pelas outras.
    pub fn close(&mut self) {
        *self = State { missed: std::mem::take(&mut self.missed), ..Default::default() };
    }
}

// ---------------------------------------------------------------- nomes
/// Artistas de uma música. Aqui pode separar demais: serve só para comparar.
pub fn people(text: &str) -> Vec<String> {
    static CUT: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?i)\s*[,;&/]\s*|\s+(?:feat|ft)\.?\s+|\s+(?:x|and|e|vs\.?)\s+").unwrap());
    let mut out: Vec<String> = CUT.split(text).map(str::trim).filter(|s| !s.is_empty()).map(String::from).collect();
    if out.len() > 1 {
        out.push(text.trim().into()); // "Tyler, The Creator" também é um nome inteiro
    }
    out
}
/// Título sem "(Official Video)", "(feat. Fulano)" e afins.
fn title(text: &str) -> String {
    static EXTRA: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?i)\s*[(\[][^)\]]*\b(?:official|oficial|video|vídeo|audio|áudio|lyrics?|letra|visuali[sz]er|clipe|prod|feat|ft|explicit|clean|hd|hq|4k|no)\b[^)\]]*[)\]]").unwrap()
    });
    static FEAT: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?i)\s+(?:feat|ft)\.?\s.*$").unwrap());
    let t = EXTRA.replace_all(text, "").replace('_', " ");
    let t = FEAT.replace(&t, "").trim().to_string();
    if t.is_empty() { text.trim().into() } else { t }
}
fn query(t: &Track) -> String {
    let safe = |s: &str| s.chars().filter(|c| !c.is_control() && !matches!(c, '"' | '\\')).take(150).collect::<String>();
    let by: Vec<String> = people(&t.artist).iter().take(3).map(|a| format!("artist:\"{}\"", safe(a))).collect();
    format!("recording:\"{}\" AND ({})", safe(&title(&t.title)), by.join(" OR "))
}

// ---------------------------------------------------------------- respostas
#[derive(Clone, Debug)]
struct Candidate {
    found: Found,
    release: String,
    date: String,
    n: Option<u32>,
    /// álbum ou EP
    long: bool,
}

fn clean(v: &Value) -> String {
    let s: String = v.as_str().unwrap_or_default().chars().filter(|c| !c.is_control()).collect();
    s.split_whitespace().collect::<Vec<_>>().join(" ").replace('’', "'").chars().take(200).collect()
}
fn list(v: &Value) -> impl Iterator<Item = &Value> {
    v.as_array().into_iter().flatten()
}
fn credit(v: &Value) -> Vec<String> {
    list(v).map(|c| clean(&c["name"])).filter(|n| !n.is_empty()).collect()
}

/// Os álbuns oficiais desta música, do mesmo artista: sem coletâneas, remixes nem gravações ao vivo.
fn candidates(answer: &Value, t: &Track) -> Vec<Candidate> {
    let want = key(&title(&t.title));
    let me: HashSet<String> = people(&t.artist).iter().map(|a| key(a)).collect();
    let mut out: HashMap<String, Candidate> = HashMap::new();
    for r in list(&answer["recordings"]) {
        let by = credit(&r["artist-credit"]);
        if key(&title(&clean(&r["title"]))) != want {
            continue;
        }
        for l in list(&r["releases"]) {
            let g = &l["release-group"];
            let own = credit(&l["artist-credit"]);
            let own = if own.is_empty() { by.clone() } else { own };
            let kind = g["primary-type"].as_str().unwrap_or_default();
            let plain = list(&g["secondary-types"]).all(|s| s == "Mixtape/Street");
            let (id, release) = (g["id"].as_str().unwrap_or_default(), l["id"].as_str().unwrap_or_default());
            let ours = own.iter().any(|a| me.contains(&key(a)));
            if l["status"] != "Official" || !matches!(kind, "Album" | "EP" | "Single") || !plain || !ours || !is_code(id) || !is_code(release) {
                continue;
            }
            let name = clean(if g["title"].is_string() { &g["title"] } else { &l["title"] });
            if name.is_empty() {
                continue;
            }
            let date = l["date"].as_str().filter(|d| d.len() >= 4).unwrap_or("9999").to_string();
            let m = &l["media"][0];
            // disco e vinil contam as faixas de outro jeito; a posição vale para todos
            let n = m["track"][0]["number"].as_str().and_then(|n| n.parse().ok()).filter(|n| (1..1000).contains(n));
            let c = Candidate {
                found: Found {
                    group: id.into(), name, artist: own.join(", "), single: kind == "Single", art: None, songs: vec![],
                    year: date[..4.min(date.len())].parse().ok().filter(|y| (1900..=2200).contains(y)),
                },
                release: release.into(), date, n, long: kind != "Single",
            };
            // de cada álbum, o primeiro lançamento que numere a faixa
            match out.get_mut(id) {
                Some(o) => {
                    let first = c.date < o.date;
                    if (c.n.is_some(), std::cmp::Reverse(&c.date)) > (o.n.is_some(), std::cmp::Reverse(&o.date)) {
                        let year = if first { c.found.year } else { o.found.year };
                        *o = c;
                        o.found.year = year;
                    } else if first {
                        o.found.year = c.found.year;
                    }
                }
                None => drop(out.insert(id.into(), c)),
            }
        }
    }
    let mut all: Vec<Candidate> = out.into_values().collect();
    if all.iter().any(|c| c.long) {
        all.retain(|c| c.long); // o single do álbum não é outra opção
    }
    all.sort_by(|a, b| (&a.date, &a.found.group).cmp(&(&b.date, &b.found.group)));
    all.truncate(if all.iter().any(|c| c.long) { OPTIONS } else { 1 });
    all
}

/// Faixas de um lançamento: título → número.
fn tracks(answer: &Value) -> HashMap<String, u32> {
    let mut out = HashMap::new();
    for m in list(&answer["media"]).take(1) {
        for (i, t) in list(&m["tracks"]).enumerate().take(500) {
            out.entry(key(&title(&clean(&t["title"])))).or_insert(i as u32 + 1);
        }
    }
    out
}

// ---------------------------------------------------------------- a busca
/// O que a busca precisa do app.
pub trait Job {
    fn stopped(&self) -> bool;
    /// confere a imagem e guarda; None = recusada
    fn accept(&self, image: &[u8]) -> Option<String>;
    /// guarda o andamento e avisa a tela
    fn step(&self, change: &mut dyn FnMut(&mut State));
    fn wait(&self, time: Duration);
}

fn ask<T>(job: &dyn Job, f: impl Fn() -> Result<T, Fail>) -> Result<T, Fail> {
    for w in WAITS {
        job.wait(PACE);
        match f() {
            Err(Fail::Busy) if !job.stopped() => job.wait(Duration::from_secs(w)),
            other => return other,
        }
    }
    Err(Fail::Busy)
}

struct Search<'a> {
    job: &'a dyn Job,
    web: &'a dyn Web,
    /// capa de cada álbum já pedida
    arts: HashMap<String, Option<String>>,
}

impl Search<'_> {
    fn art(&mut self, group: &str) -> Option<String> {
        if let Some(a) = self.arts.get(group) {
            return a.clone();
        }
        let image = ask(self.job, || self.web.cover(group)).ok().flatten();
        let art = image.and_then(|i| self.job.accept(&i));
        self.arts.insert(group.into(), art.clone());
        art
    }
}

/// Junta as músicas do mesmo álbum.
fn add(found: &mut Vec<Found>, f: Found) {
    match found.iter_mut().find(|x| x.group == f.group) {
        Some(x) => x.songs.extend(f.songs),
        None => found.push(f),
    }
}

pub fn run(songs: Vec<Track>, web: &dyn Web, job: &dyn Job) {
    let mut s = Search { job, web, arts: HashMap::new() };
    let mut done: HashSet<String> = HashSet::new();
    let mut silent = 0;
    for t in &songs {
        if job.stopped() {
            break;
        }
        if done.contains(&t.id) {
            continue; // já veio junto com o álbum de outra
        }
        let answer = ask(job, || web.recordings(&query(t)));
        if job.stopped() {
            break;
        }
        let all = match answer {
            Ok(v) => candidates(&v, t),
            Err(Fail::Bad(_)) => vec![],
            Err(why) => {
                silent += 1;
                if silent == GIVE_UP || why == Fail::Offline {
                    let text = if why == Fail::Offline { "Sem conexão com a internet, ou o serviço de álbuns está fora do ar." } else { "O serviço de álbuns está recusando os pedidos. Tente de novo mais tarde." };
                    job.step(&mut |s| s.error = Some(text.into()));
                    break;
                }
                continue; // não conta como procurada: fica para a próxima busca
            }
        };
        silent = 0;
        done.insert(t.id.clone());
        let mut options: Vec<Found> = vec![];
        let mut one = None;
        for c in all {
            let art = s.art(&c.found.group);
            options.push(Found { art, songs: vec![Item { id: t.id.clone(), n: c.n }], ..c.found.clone() });
            one = Some(c);
        }
        if options.len() == 1 {
            let c = one.unwrap();
            let mut f = options.remove(0);
            // a lista de faixas do álbum reconhece as outras músicas dele, sem um pedido para cada uma
            let by = key(&c.found.artist);
            let theirs: HashSet<String> = people(&c.found.artist).iter().map(|a| key(a)).chain([by]).collect();
            let rest: Vec<&Track> = songs.iter().filter(|o| !done.contains(&o.id) && people(&o.artist).iter().any(|a| theirs.contains(&key(a)))).collect();
            if c.long && !rest.is_empty() && !job.stopped() {
                let names = ask(job, || web.release(&c.release)).map(|v| tracks(&v)).unwrap_or_default();
                for o in rest {
                    if let Some(n) = names.get(&key(&title(&o.title))) {
                        f.songs.push(Item { id: o.id.clone(), n: Some(*n) });
                        done.insert(o.id.clone());
                    }
                }
            }
            job.step(&mut |s| {
                s.done = done.len();
                add(&mut s.found, f.clone());
            });
        } else {
            job.step(&mut |s| {
                s.done = done.len();
                if options.is_empty() {
                    s.missed.insert(t.id.clone());
                } else {
                    s.asks.push(Ask { id: t.id.clone(), options: options.clone() });
                }
            });
        }
    }
    job.step(&mut |s| {
        settle(s);
        s.ended = true;
    });
}

/// Entre vários álbuns, um que já tem outras músicas do usuário é o mais provável.
fn settle(s: &mut State) {
    for a in std::mem::take(&mut s.asks) {
        let known: Vec<&Found> = a.options.iter().filter(|o| s.found.iter().any(|f| f.group == o.group)).collect();
        match known[..] {
            [one] => {
                let one = one.clone();
                add(&mut s.found, one);
            }
            _ => s.asks.push(a),
        }
    }
}

#[cfg(test)]
#[path = "finder_tests.rs"]
mod tests;
