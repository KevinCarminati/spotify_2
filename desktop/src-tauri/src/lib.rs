//! Núcleo do app do PC: liga a interface (Tauri) à biblioteca, às capas e ao motor de áudio.
mod albums;
mod artwork;
mod beat;
mod covers;
mod db;
mod finder;
mod web;
mod editor;
mod equalizer;
mod fade;
#[cfg(feature = "inspecao")]
mod inspecao;
mod library;
mod history;
mod link;
mod loudness;
mod mini;
mod lrclib;
mod lyrics;
mod mp4;
mod organize;
mod phone;
mod player;
mod queue;
#[cfg(windows)]
mod taskbar;
mod track;

use db::{Db, Edit, Rename, Res};
use editor::{Doc, Translation};
use library::{Folders, Library, Playlist};
use link::Link;
use player::{Cmd, Engine, Event, Saved, State};
use serde::{Deserialize, Serialize};
use souvlaki::{
    MediaControlEvent, MediaControls, MediaMetadata, MediaPlayback, MediaPosition, PlatformConfig,
    SeekDirection,
};
use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{channel, Receiver, RecvTimeoutError, Sender};
use std::sync::{Arc, Mutex, OnceLock, RwLock};
use std::time::{Duration, Instant};
use tauri::http::{Response, StatusCode};
use tauri::{AppHandle, Emitter, Manager, WebviewWindow, WindowEvent};
use tauri_plugin_dialog::DialogExt;
use track::Track;

/// O mesmo nome está em tauri.conf.json.
pub const APP_NAME: &str = "Gambify";

type Lib = Arc<RwLock<Library>>;

struct Core {
    /// ordem das travas: `db` antes de `lib`
    db: Mutex<Option<Db>>,
    /// por que não dá para gravar, se for o caso
    read_only: Option<String>,
    lib: Lib,
    tx: Mutex<Sender<Cmd>>,
    jobs: Mutex<Sender<Task>>,
    /// busca de álbuns na internet: andamento e o que falta conferir
    finder: Mutex<finder::State>,
    finder_stop: AtomicBool,
    /// acorda a medição de volume
    measure: Mutex<Sender<()>>,
    prefs: RwLock<Prefs>,
    unsaved: AtomicBool,
    /// músicas já procuradas pela busca automática de letra, e no que deu
    searched: Mutex<HashMap<String, String>>,
    checked: Mutex<Instant>,
    /// a biblioteca mudou com a interface suspensa
    stale: AtomicBool,
    dir: PathBuf,
    /// interface suspensa (janela minimizada): não manda eventos
    asleep: AtomicBool,
    /// ligação com o celular, ou por que ela não pôde ser criada
    link: OnceLock<Res<Arc<Link>>>,
    /// o celular mudou algo: falta reler
    phone_changed: AtomicBool,
    last: Mutex<Option<State>>,
    #[cfg(windows)]
    taskbar: Mutex<Option<usize>>,
}

impl Core {
    fn folders(&self) -> Folders {
        self.prefs.read().unwrap().folders()
    }
    fn send(&self, cmd: Cmd) {
        let _ = self.tx.lock().unwrap().send(cmd);
    }
    fn measure(&self) {
        let _ = self.measure.lock().unwrap().send(());
    }
}

#[derive(Clone, Serialize)]
struct Snapshot {
    name: &'static str,
    folder: String,
    tracks: Vec<Track>,
    order: Vec<String>,
    playlists: Vec<Playlist>,
}

fn snapshot(core: &Core) -> Snapshot {
    let lib = core.lib.read().unwrap();
    Snapshot {
        name: APP_NAME,
        folder: lib.folder.clone(),
        tracks: lib.tracks.values().cloned().collect(),
        order: lib.order.clone(),
        playlists: lib.playlists.clone(),
    }
}

#[tauri::command]
fn load(core: tauri::State<Core>) -> Snapshot {
    core.send(Cmd::Sync);
    snapshot(&core)
}

/// Motivo de o app não poder gravar, para avisar ao abrir.
#[tauri::command]
fn read_only(core: tauri::State<Core>) -> Option<String> {
    core.read_only.clone()
}

#[tauri::command]
fn player(core: tauri::State<Core>, cmd: Cmd) {
    core.send(cmd);
}

/// Cor marcante da capa, para tingir a interface. Sem capa: nada (a interface tem a sua cor).
#[tauri::command(async)]
fn cover_color(core: tauri::State<Core>, id: String) -> Option<[u8; 3]> {
    covers::color(&thumb_of(&core, &id, covers::SIZES[0])?)
}

fn thumb_of(core: &Core, id: &str, size: u32) -> Option<PathBuf> {
    let dir = core.dir.join("miniaturas");
    let album = |art: &str| covers::art_thumb(&dir, art, &artwork::path(&core.dir.join("capas"), art)?, size);
    if let Some(art) = id.strip_prefix('@') {
        return album(art);
    }
    let (path, art) = core.lib.read().unwrap().tracks.get(id).map(|t| (t.path.clone(), t.art.clone()))?;
    covers::thumb(&dir, id, &path, size).or_else(|| album(&art?))
}

// ---------------------------------------------------------------- álbuns
#[tauri::command(async)]
fn albums(core: tauri::State<Core>) -> Res<Vec<albums::Album>> {
    with_db(&core, |db| albums::all(db, &core.lib.read().unwrap()))
}

#[tauri::command(async)]
fn album_set(app: AppHandle, core: tauri::State<Core>, edit: albums::Edit) -> Res<String> {
    if let albums::Art::Use(art) = &edit.art {
        artwork::path(&core.dir.join("capas"), art).ok_or("a capa escolhida não está mais guardada; escolha de novo")?;
    }
    let id = with_db(&core, |db| db.album_set(&edit))?;
    clean_art(&core);
    reload(&app)?;
    Ok(id)
}

#[tauri::command(async)]
fn album_remove(app: AppHandle, core: tauri::State<Core>, tracks: Vec<String>) -> Res<()> {
    with_db(&core, |db| db.album_remove(&tracks))?;
    clean_art(&core);
    reload(&app)
}

/// Escolher uma imagem do PC para a capa. A original só é lida. None = desistiu.
#[tauri::command(async)]
fn album_art_pick(app: AppHandle, core: tauri::State<Core>, window: WebviewWindow) -> Res<Option<artwork::Accepted>> {
    let dialog = app.dialog().file().set_parent(&window).set_title("Escolher a capa do álbum");
    let Some(file) = dialog.add_filter("Imagens", &["jpg", "jpeg", "png"]).blocking_pick_file() else { return Ok(None) };
    let file = file.into_path().map_err(|e| e.to_string())?;
    artwork::accept(&core.dir.join("capas"), &artwork::read(&file)?).map(Some)
}

/// Só nos testes automáticos: a janela de escolher arquivo não dá para simular.
#[cfg(feature = "inspecao")]
#[tauri::command(async)]
fn album_art_test(core: tauri::State<Core>, path: PathBuf) -> Res<artwork::Accepted> {
    artwork::accept(&core.dir.join("capas"), &artwork::read(&path)?)
}
#[cfg(not(feature = "inspecao"))]
#[tauri::command]
fn album_art_test() {}

/// Desistiu da capa escolhida: ela não fica guardada.
#[tauri::command(async)]
fn album_art_drop(core: tauri::State<Core>) {
    clean_art(&core);
}

fn clean_art(core: &Core) {
    if let Ok(mut used) = with_db(core, |db| db.arts()) {
        used.extend(core.finder.lock().unwrap().arts().cloned()); // as que esperam a conferência
        artwork::clean(&core.dir.join("capas"), &core.dir.join("miniaturas"), &used);
    }
}

// ---------------------------------------------------------------- busca de álbuns na internet
fn read_finder(dir: &std::path::Path) -> finder::State {
    let mut s: finder::State = std::fs::read(dir.join("albuns_achados.json")).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default();
    if s.active() {
        s.ended = true; // o app fechou no meio: o que já foi achado espera a conferência
    }
    s
}

/// Muda o andamento, guarda e avisa a tela.
fn finder_step(app: &AppHandle, change: &mut dyn FnMut(&mut finder::State)) {
    let core = app.state::<Core>();
    let now = {
        let mut s = core.finder.lock().unwrap();
        change(&mut s);
        s.clone()
    };
    if let Err(e) = save_json(&core.dir.join("albuns_achados.json"), &now) {
        eprintln!("busca de álbuns: {e}");
    }
    if !core.asleep.load(Ordering::Relaxed) {
        let _ = app.emit("album-search", ());
    }
}

struct Finding(AppHandle);
impl finder::Job for Finding {
    fn stopped(&self) -> bool {
        self.0.state::<Core>().finder_stop.load(Ordering::Relaxed)
    }
    fn accept(&self, image: &[u8]) -> Option<String> {
        artwork::accept(&self.0.state::<Core>().dir.join("capas"), image).map(|a| a.art).ok()
    }
    fn step(&self, change: &mut dyn FnMut(&mut finder::State)) {
        finder_step(&self.0, change);
    }
    fn wait(&self, time: Duration) {
        #[cfg(feature = "inspecao")]
        let time = if std::env::var_os("ALBUNS_FALSOS").is_some() { Duration::from_millis(300) } else { time };
        let end = Instant::now() + time;
        while !self.stopped() && Instant::now() < end {
            std::thread::sleep(Duration::from_millis(50));
        }
    }
}

fn web() -> Box<dyn web::Web> {
    #[cfg(feature = "inspecao")]
    if let Some(f) = std::env::var_os("ALBUNS_FALSOS") {
        return Box::new(web::Canned(serde_json::from_slice(&std::fs::read(f).unwrap()).unwrap()));
    }
    Box::new(web::Net)
}

/// Músicas que dá para procurar: sem álbum, e com título e artista.
fn searchable(core: &Core) -> Res<Vec<Track>> {
    with_db(core, |db| {
        let free = db.album_free()?;
        let lib = core.lib.read().unwrap();
        let mut seen = HashSet::new();
        let all = lib.order.iter().chain(lib.playlists.iter().flat_map(|p| &p.tracks)).filter(|id| seen.insert(*id));
        let songs = all.filter_map(|id| lib.tracks.get(id)).filter(|t| free(&t.id) && t.tags.is_none() && !t.title.is_empty() && !t.artist.is_empty());
        Ok(songs.cloned().collect())
    })
}

#[derive(Serialize)]
struct SearchView {
    #[serde(flatten)]
    state: finder::State,
    /// quantas nunca foram procuradas, e quantas já foram, sem resultado
    fresh: usize,
    again: usize,
}

#[tauri::command(async)]
fn album_search(core: tauri::State<Core>) -> Res<SearchView> {
    let songs = searchable(&core)?;
    let state = core.finder.lock().unwrap().clone();
    let again = songs.iter().filter(|t| state.missed.contains(&t.id)).count();
    Ok(SearchView { fresh: songs.len() - again, again, state })
}

/// Só quando o usuário clica. Primeiro as que nunca foram procuradas; sem nenhuma, todas de novo.
#[tauri::command(async)]
fn album_search_start(app: AppHandle, core: tauri::State<Core>) -> Res<()> {
    let mut songs = searchable(&core)?;
    if songs.is_empty() {
        return Err("todas as músicas já têm álbum".into());
    }
    {
        let mut s = core.finder.lock().unwrap();
        if s.active() {
            return Err(if s.ended { "confira primeiro o que já foi achado" } else { "a busca já está em andamento" }.into());
        }
        if songs.iter().any(|t| !s.missed.contains(&t.id)) {
            songs.retain(|t| !s.missed.contains(&t.id));
        } else {
            s.missed.clear();
        }
        s.total = songs.len();
        core.finder_stop.store(false, Ordering::Relaxed);
    }
    finder_step(&app, &mut |_| {});
    std::thread::Builder::new()
        .name("albuns".into())
        .spawn(move || finder::run(songs, &*web(), &Finding(app)))
        .map(drop)
        .map_err(|e| e.to_string())
}

#[tauri::command]
fn album_search_stop(core: tauri::State<Core>) {
    core.finder_stop.store(true, Ordering::Relaxed);
}

/// Guarda os álbuns marcados e as escolhas (música → álbum). O resto conta como procurado.
#[tauri::command(async)]
fn album_search_save(app: AppHandle, core: tauri::State<Core>, keep: HashSet<String>, picks: HashMap<String, String>) -> Res<usize> {
    let s = core.finder.lock().unwrap().clone();
    if !s.active() || !s.ended {
        return Err("a busca ainda não terminou".into());
    }
    let mut all: Vec<finder::Found> = s.found.iter().filter(|f| keep.contains(&f.group)).cloned().collect();
    for a in &s.asks {
        all.extend(a.options.iter().filter(|o| picks.get(&a.id) == Some(&o.group)).cloned());
    }
    let count = with_db(&core, |db| db.album_add(&all))?;
    let saved: HashSet<&String> = all.iter().flat_map(|f| f.songs.iter().map(|x| &x.id)).collect();
    let refused: Vec<String> = s.found.iter().flat_map(|f| f.songs.iter().map(|x| &x.id)).chain(s.asks.iter().map(|a| &a.id)).filter(|id| !saved.contains(id)).cloned().collect();
    finder_step(&app, &mut |s| {
        s.missed.extend(refused.iter().cloned());
        s.close();
    });
    clean_art(&core);
    reload(&app)?;
    Ok(count)
}

/// Descarta o que foi achado, sem guardar nada.
#[tauri::command(async)]
fn album_search_drop(app: AppHandle, core: tauri::State<Core>) -> Res<()> {
    if !core.finder.lock().unwrap().ended {
        return Err("a busca ainda não terminou".into());
    }
    finder_step(&app, &mut |s| s.close());
    clean_art(&core);
    Ok(())
}

#[tauri::command(async)]
fn album_forget(app: AppHandle, core: tauri::State<Core>) -> Res<()> {
    with_db(&core, |db| db.album_forget())?;
    finder_step(&app, &mut |s| s.missed.clear());
    clean_art(&core);
    reload(&app)
}

/// Histórico de um mês e do anterior, para "Seu som".
#[tauri::command(async)]
fn heard(core: tauri::State<Core>, before: f64, from: f64, to: f64) -> Res<history::Span> {
    with_db(&core, |db| db.span(before, from, to))
}

#[tauri::command(async)]
fn heard_stats(core: tauri::State<Core>, since: f64) -> Res<history::Stats> {
    with_db(&core, |db| db.stats(since))
}

/// Lê duração e presença de capa das músicas novas aos poucos, sem atrasar a abertura.
fn scan_info(app: &AppHandle) {
    let core = app.state::<Core>();
    let paths: Vec<_> = {
        let lib = core.lib.read().unwrap();
        let inside: HashSet<_> = lib.order.iter().collect();
        let others = lib.tracks.keys().filter(|id| !inside.contains(id));
        let all = lib.order.iter().chain(others).map(|id| &lib.tracks[id]);
        all.filter(|t| !t.missing && !t.scanned).map(|t| (t.id.clone(), t.path.clone())).collect()
    };
    // o que não mudou desde a última leitura não precisa ser aberto
    let mut kept = if paths.is_empty() { HashMap::new() } else { with_db(&core, |db| db.scans()).unwrap_or_default() };
    let mut fresh = Vec::new();
    let mut out = Vec::new();
    let mut sent = Instant::now();
    let last = paths.len().saturating_sub(1);
    for (i, (id, path)) in paths.into_iter().enumerate() {
        let at = loudness::stamp(&path);
        let info = match kept.remove(&id) {
            Some((then, info)) if Some(then) == at => info,
            _ => {
                let info = covers::info(&path);
                // sem duração, o arquivo não abriu (pode estar em uso): tenta de novo na próxima vez
                if let Some(at) = at.filter(|at| info.duration > 0.0 && loudness::stamp(&path) == Some(*at)) {
                    fresh.push((id.clone(), at, info.clone()));
                }
                info
            }
        };
        if let Some(t) = core.lib.write().unwrap().tracks.get_mut(&id).filter(|t| t.path == path) {
            (t.duration, t.cover, t.scanned) = (info.duration, info.cover, true);
            t.tags = info.tags;
        }
        out.push((id, info.duration, info.cover));
        // poucos avisos: cada um redesenha a lista
        if i == last || sent.elapsed() > Duration::from_millis(400) {
            if core.asleep.load(Ordering::Relaxed) {
                core.stale.store(true, Ordering::Relaxed);
            } else {
                let _ = app.emit("info", &out);
            }
            out.clear();
            if !fresh.is_empty() {
                if let Err(e) = with_db(&core, |db| db.save_scans(&fresh)) {
                    eprintln!("{e}");
                }
                fresh.clear();
            }
            sent = Instant::now();
        }
    }
    let _ = app.emit("albums", ()); // os arquivos novos podem dizer o álbum
    core.measure();
}

// ---------------------------------------------------------------- volume nivelado
/// Mede o volume das músicas que faltam, uma de cada vez, em segundo plano. Só trabalha se o PC ou
/// o celular estiverem com a opção ligada; cada música é medida uma vez (de novo se o arquivo mudar).
fn measure_all(app: AppHandle, wake: Receiver<()>) {
    let core = app.state::<Core>();
    while wake.recv().is_ok() {
        while wake.try_recv().is_ok() {}
        let wanted = || core.prefs.read().unwrap().measures();
        if !wanted() {
            continue;
        }
        let all: Vec<Track> = core.lib.read().unwrap().tracks.values().filter(|t| !t.missing).cloned().collect();
        for t in all {
            if !wanted() {
                break;
            }
            let Some(at) = loudness::stamp(&t.path) else { continue };
            if t.loudness.is_some_and(|(s, _)| s == at) {
                continue;
            }
            let l = loudness::measure(&t.path);
            if loudness::stamp(&t.path) != Some(at) {
                continue; // o arquivo mudou ou saiu do lugar durante a medição: fica para a próxima
            }
            if let Err(e) = with_db(&core, |db| db.save_loudness(&t.id, at, l)) {
                eprintln!("{e}");
            }
            if let Some(t) = core.lib.write().unwrap().tracks.get_mut(&t.id) {
                t.loudness = Some((at, l));
            }
        }
    }
}

/// Quantas músicas já foram medidas, e o total.
#[tauri::command(async)]
fn level_progress(core: tauri::State<Core>) -> (usize, usize) {
    let lib = core.lib.read().unwrap();
    let here = lib.tracks.values().filter(|t| !t.missing);
    here.fold((0, 0), |(done, all), t| (done + t.loudness.is_some() as usize, all + 1))
}

// ---------------------------------------------------------------- mudanças nas listas
#[derive(Serialize)]
struct Edited {
    list: String,
    count: usize,
}

/// Roda `f` com o banco, se der para gravar nele.
fn with_db<T>(core: &Core, f: impl FnOnce(&mut Db) -> Res<T>) -> Res<T> {
    if let Some(why) = &core.read_only {
        return Err(why.clone());
    }
    match core.db.lock().unwrap().as_mut() {
        Some(db) => f(db),
        None => Err("o banco das músicas ainda não existe; abra o app antigo uma vez para criá-lo".into()),
    }
}

/// Manda as listas atuais do banco para a memória e a interface.
fn refresh_lists(app: &AppHandle, core: &Core) -> Res<()> {
    let lists = with_db(core, |db| db.playlists())?;
    core.lib.write().unwrap().playlists = lists.clone();
    let _ = app.emit("playlists", lists);
    Ok(())
}

/// Lê tudo de novo (pasta e banco).
fn reload(app: &AppHandle) -> Res<()> {
    let core = app.state::<Core>();
    let new = with_db(&core, |db| Library::read(db, &core.folders(), true, Some(&core.lib.read().unwrap())))?;
    *core.lib.write().unwrap() = new;
    if core.asleep.load(Ordering::Relaxed) {
        core.stale.store(true, Ordering::Relaxed);
    } else {
        let _ = app.emit("library", snapshot(&core));
    }
    scan_info(app);
    Ok(())
}

#[tauri::command(async)]
fn edit(app: AppHandle, core: tauri::State<Core>, edit: Edit) -> Res<Edited> {
    let done = with_db(&core, |db| db.edit(edit))?;
    refresh_lists(&app, &core)?;
    Ok(Edited { list: done.list, count: done.count })
}

#[tauri::command(async)]
fn undo(app: AppHandle, core: tauri::State<Core>) -> Res<Option<String>> {
    let what = with_db(&core, |db| db.undo())?;
    match &what {
        Some(u) if !u.files.is_empty() => renamed(&app, &core, &u.files)?,
        _ => refresh_lists(&app, &core)?,
    }
    Ok(what.map(|u| u.label))
}

#[tauri::command(async)]
fn rescan(app: AppHandle) -> Res<()> {
    reload(&app)
}

/// Escolher arquivos de qualquer pasta e pôr na playlist. None = desistiu.
#[tauri::command(async)]
fn add_files(app: AppHandle, core: tauri::State<Core>, window: WebviewWindow, list: String) -> Res<Option<usize>> {
    let folder = core.lib.read().unwrap().folder.clone();
    let mut dialog = app.dialog().file().set_parent(&window).set_title("Adicionar músicas à playlist");
    if !folder.is_empty() {
        dialog = dialog.set_directory(folder);
    }
    let Some(files) = dialog.add_filter("Músicas", &track::AUDIO_EXTS).blocking_pick_files() else {
        return Ok(None);
    };
    let paths: Vec<PathBuf> =
        files.into_iter().filter_map(|f| f.into_path().ok()).filter(|p| track::is_audio(p)).collect();
    let done = with_db(&core, |db| {
        let tracks = db.register(&paths)?;
        db.edit(Edit::Add { list, tracks })
    })?;
    reload(&app)?;
    Ok(Some(done.count))
}

// ---------------------------------------------------------------- letras
/// Preferências do app novo (app-novo/config.json).
#[derive(Clone, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Prefs {
    /// busca online de letras: "off", "manual" ou "auto"
    lyrics_search: String,
    /// idioma da tradução mostrada; "" = nenhuma
    translation: String,
    /// pastas das músicas; None = ainda não definidas (primeira vez)
    folders: Option<Vec<PathBuf>>,
    subfolders: bool,
    /// onde entram as músicas vindas do celular; None = a primeira pasta
    phone_folder: Option<PathBuf>,
    /// pares de músicas que não são repetidas, embora pareçam
    distinct: HashSet<(String, String)>,
    /// nivelar o volume entre as músicas
    level: bool,
    /// o celular está com essa opção ligada: as medidas dele saem daqui
    phone_level: bool,
    /// transição suave e equalizador
    sound: Sound,
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Sound {
    fade: bool,
    /// corte no tempo; não vale junto com a transição suave
    cut: bool,
    /// segundos de transição
    secs: f64,
    eq: bool,
    /// nome do ajuste pronto (Equalizer.tsx); "" = o do usuário
    preset: String,
    /// o que está valendo, em dB por faixa
    bands: [f32; equalizer::BANDS],
    /// o último ajuste feito à mão, para voltar a ele
    mine: Option<[f32; equalizer::BANDS]>,
}

impl Default for Sound {
    fn default() -> Self {
        Sound { fade: false, cut: false, secs: 6.0, eq: false, preset: "Normal".into(), bands: Default::default(), mine: None }
    }
}

impl Sound {
    fn fade(&self) -> f64 {
        if self.fade { self.secs.clamp(1.0, 12.0) } else { 0.0 }
    }
}

impl Default for Prefs {
    fn default() -> Self {
        Prefs { lyrics_search: "manual".into(), translation: String::new(), folders: None, subfolders: true, phone_folder: None, distinct: HashSet::new(), level: false, phone_level: false, sound: Sound::default() }
    }
}

impl Prefs {
    /// Onde entram as músicas do celular: sempre uma das pastas da lista, para aparecerem na biblioteca.
    fn phone_folder(&self) -> Option<PathBuf> {
        let all = self.folders.clone().unwrap_or_default();
        let chosen = self.phone_folder.clone().filter(|p| all.contains(p));
        chosen.or_else(|| all.first().cloned()).filter(|p| p.is_dir())
    }
    fn measures(&self) -> bool {
        self.level || self.phone_level
    }
    fn folders(&self) -> Folders {
        Folders { list: self.folders.clone().unwrap_or_default(), sub: self.subfolders }
    }
}

fn read_prefs(dir: &std::path::Path) -> Prefs {
    if let Some(p) = std::fs::read(dir.join("config.json")).ok().and_then(|b| serde_json::from_slice(&b).ok()) {
        return p;
    }
    // primeira vez: as escolhas feitas no app em Python
    let old = std::fs::read(library::data_dir().join("config.json")).unwrap_or_default();
    let old: serde_json::Value = serde_json::from_slice(&old).unwrap_or_default();
    let base = Prefs::default();
    Prefs {
        lyrics_search: old["lyrics_search"].as_str().map_or(base.lyrics_search, String::from),
        translation: old["lyrics_translation"].as_str().map_or(base.translation, String::from),
        ..Prefs::default()
    }
}

#[tauri::command]
fn prefs(core: tauri::State<Core>) -> Prefs {
    core.prefs.read().unwrap().clone()
}

#[tauri::command]
fn set_prefs(app: AppHandle, core: tauri::State<Core>, prefs: Prefs) -> Res<()> {
    let all = {
        let mut p = core.prefs.write().unwrap();
        (p.lyrics_search, p.translation) = (prefs.lyrics_search, prefs.translation); // as pastas têm comandos próprios
        p.level = prefs.level;
        p.clone()
    };
    core.send(Cmd::Level { on: all.level });
    core.measure();
    let id = core.last.lock().unwrap().as_ref().and_then(|s| s.id.clone());
    if let Some(id) = id {
        find_lyrics(&app, id);
    }
    save_prefs(&core.dir, &all)
}

/// `keep`: false enquanto o usuário ainda arrasta, para ouvir sem gravar a cada passo.
#[tauri::command]
fn set_sound(core: tauri::State<Core>, sound: Sound, keep: bool) -> Res<()> {
    core.send(Cmd::Fade { secs: sound.fade(), cut: sound.cut });
    core.send(Cmd::Equalizer { on: sound.eq, bands: sound.bands });
    if !keep {
        return Ok(());
    }
    let all = {
        let mut p = core.prefs.write().unwrap();
        p.sound = sound;
        p.clone()
    };
    save_prefs(&core.dir, &all)
}

/// Quanto o ajuste muda cada frequência, para desenhar a curva.
#[tauri::command]
fn equalizer_curve(bands: [f32; equalizer::BANDS]) -> Vec<f32> {
    equalizer::curve(bands, 80)
}

fn save_prefs(dir: &std::path::Path, prefs: &Prefs) -> Res<()> {
    save_json(&dir.join("config.json"), prefs).map_err(|e| format!("não foi possível guardar a escolha ({e})"))
}

// ---------------------------------------------------------------- configurações
#[derive(Serialize)]
struct FolderInfo {
    path: PathBuf,
    name: String,
    count: usize,
    exists: bool,
}

#[derive(Serialize)]
struct LostTrack {
    title: String,
    artist: String,
    path: PathBuf,
    /// playlists em que ela está
    lists: Vec<String>,
}

#[derive(Serialize)]
struct Settings {
    folders: Vec<FolderInfo>,
    subfolders: bool,
    missing: Vec<LostTrack>,
    /// quando foi a última cópia de segurança (segundos desde 1970)
    backup: Option<f64>,
    version: &'static str,
}

#[tauri::command(async)]
fn settings(core: tauri::State<Core>) -> Settings {
    let folders = core.folders();
    let lib = core.lib.read().unwrap();
    let mut counts: HashMap<&PathBuf, usize> = HashMap::new();
    for f in lib.tracks.values().filter(|t| !t.missing).filter_map(|t| folders.of(&t.path)) {
        *counts.entry(f).or_default() += 1;
    }
    let info = |f: &PathBuf| FolderInfo {
        name: f.file_name().map_or_else(|| f.to_string_lossy().into_owned(), |n| n.to_string_lossy().into_owned()),
        count: counts.get(f).copied().unwrap_or(0),
        exists: f.is_dir(),
        path: f.clone(),
    };
    let mut missing: Vec<LostTrack> = lib
        .tracks
        .values()
        .filter(|t| t.missing)
        .map(|t| LostTrack {
            title: t.title.clone(),
            artist: t.artist.clone(),
            path: t.path.clone(),
            lists: lib.playlists.iter().filter(|p| p.tracks.contains(&t.id)).map(|p| p.name.clone()).collect(),
        })
        .collect();
    missing.sort_by_key(|t| (t.artist.to_lowercase(), t.title.to_lowercase()));
    let copies = std::fs::read_dir(core.dir.join("backup")).into_iter().flatten().flatten();
    let newest = copies.filter_map(|e| e.metadata().ok()?.modified().ok()).max();
    Settings {
        folders: folders.list.iter().map(info).collect(),
        subfolders: folders.sub,
        missing,
        backup: newest.and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map(|d| d.as_secs_f64()),
        version: env!("CARGO_PKG_VERSION"),
    }
}

fn set_folders(app: &AppHandle, core: &Core, folders: Folders) -> Res<()> {
    with_db(core, |_| Ok(()))?; // sem poder gravar no banco, as músicas novas não entrariam
    let all = {
        let mut p = core.prefs.write().unwrap();
        (p.folders, p.subfolders) = (Some(folders.list), folders.sub);
        p.clone()
    };
    save_prefs(&core.dir, &all)?;
    reload(app)
}

/// Escolher mais uma pasta. false = desistiu.
#[tauri::command(async)]
fn folder_add(app: AppHandle, core: tauri::State<Core>, window: WebviewWindow) -> Res<bool> {
    let mut folders = core.folders();
    let mut dialog = app.dialog().file().set_parent(&window).set_title("Adicionar pasta de músicas");
    if let Some(dir) = folders.list.first().filter(|d| d.is_dir()) {
        dialog = dialog.set_directory(dir);
    }
    let Some(dir) = dialog.blocking_pick_folder() else { return Ok(false) };
    let dir = dir.into_path().map_err(|e| e.to_string())?;
    if let Some(f) = folders.has(&dir) {
        return Err(if track::norm(f) == track::norm(&dir) {
            "essa pasta já está na lista".into()
        } else {
            format!("essa pasta já está incluída, dentro de “{}”", f.display())
        });
    }
    folders.list.push(dir);
    set_folders(&app, &core, folders)?;
    Ok(true)
}

/// Tira a pasta da lista: as músicas saem de "Todas as músicas" e continuam nas playlists.
#[tauri::command(async)]
fn folder_remove(app: AppHandle, core: tauri::State<Core>, path: PathBuf) -> Res<()> {
    let mut folders = core.folders();
    folders.list.retain(|f| *f != path);
    set_folders(&app, &core, folders)
}

#[tauri::command(async)]
fn folder_sub(app: AppHandle, core: tauri::State<Core>, on: bool) -> Res<()> {
    let folders = Folders { sub: on, ..core.folders() };
    set_folders(&app, &core, folders)
}

#[tauri::command]
fn open_backups(core: tauri::State<Core>) -> Res<()> {
    let dir = core.dir.join("backup");
    let open = std::process::Command::new("explorer").arg(dir).spawn();
    open.map(drop).map_err(|e| format!("não foi possível abrir a pasta ({e})"))
}

// ---------------------------------------------------------------- organizar
#[derive(Serialize)]
struct Organize {
    groups: Vec<organize::Group>,
    names: Vec<organize::Name>,
}

/// Procura repetidas e nomes para corrigir em "Todas as músicas" e nas playlists.
#[tauri::command(async)]
fn organize(core: tauri::State<Core>) -> Organize {
    let (mut tracks, lists) = {
        let lib = core.lib.read().unwrap();
        let ids: HashSet<&String> = lib.order.iter().chain(lib.playlists.iter().flat_map(|p| &p.tracks)).collect();
        let tracks = ids.into_iter().filter_map(|id| lib.tracks.get(id)).filter(|t| !t.missing);
        (tracks.cloned().collect::<Vec<Track>>(), lib.playlists.clone())
    };
    tracks.sort_by(|a, b| a.id.cmp(&b.id));
    for t in tracks.iter_mut().filter(|t| !t.scanned) {
        t.duration = covers::info(&t.path).duration; // o app acabou de abrir e ainda não leu esta
    }
    let distinct = core.prefs.read().unwrap().distinct.clone();
    Organize { groups: organize::duplicates(&tracks, &lists, &distinct), names: organize::names(&tracks) }
}

/// "Não são repetidas" (ou desfaz, com `on` falso).
#[tauri::command(async)]
fn set_distinct(core: tauri::State<Core>, ids: Vec<String>, on: bool) -> Res<()> {
    let all = {
        let mut p = core.prefs.write().unwrap();
        for (i, a) in ids.iter().enumerate() {
            for b in &ids[i + 1..] {
                let pair = organize::pair(a, b);
                if on { p.distinct.insert(pair) } else { p.distinct.remove(&pair) };
            }
        }
        p.clone()
    };
    save_prefs(&core.dir, &all)
}

/// Fica só com `keep`: as outras vão para a Lixeira, e ela toma o lugar delas.
#[tauri::command(async)]
fn keep_only(app: AppHandle, core: tauri::State<Core>, keep: String, gone: Vec<String>) -> Res<()> {
    with_db(&core, |db| {
        db.replace(&keep, &gone, organize::discard)?;
        db.album_follow(&keep, &gone)
    })?;
    core.send(Cmd::Replace { gone, keep });
    reload(&app)
}

/// "Apagar dos dois lados": Lixeira do Windows, e some das listas e do celular.
#[tauri::command(async)]
fn erase(app: AppHandle, core: tauri::State<Core>, ids: Vec<String>) -> Res<Changed> {
    let (gone, failed) = with_db(&core, |db| db.erase(&ids, |p| organize::trash(&[p.to_path_buf()])))?;
    let count = gone.len();
    if count > 0 {
        core.send(Cmd::Forget { gone });
        reload(&app)?;
    }
    Ok(Changed { count, failed })
}

#[derive(Deserialize)]
struct NewName {
    id: String,
    artist: String,
    title: String,
}

/// Quantas músicas mudaram e, das outras, o motivo.
#[derive(Serialize)]
struct Changed {
    count: usize,
    failed: Vec<String>,
}

/// Como o arquivo vai se chamar, ou por que não dá.
#[tauri::command]
fn name_check(core: tauri::State<Core>, name: NewName) -> Res<String> {
    track::file_name(&song(&core, &name.id)?, &name.artist, &name.title)
}

#[tauri::command(async)]
fn rename_songs(app: AppHandle, core: tauri::State<Core>, names: Vec<NewName>) -> Res<Changed> {
    let mut moves = vec![];
    for n in names {
        let t = song(&core, &n.id)?;
        let to = t.path.with_file_name(track::file_name(&t, &n.artist, &n.title)?);
        if to != t.path {
            moves.push(Rename { id: n.id, from: t.path, to });
        }
    }
    let (done, failed) = with_db(&core, |db| db.rename(moves))?;
    if !done.is_empty() {
        renamed(&app, &core, &done)?;
    }
    Ok(Changed { count: done.len(), failed })
}

/// Arquivos mudaram de nome pelo app: atualiza a memória, a interface e o controle de mídia.
fn renamed(app: &AppHandle, core: &Core, files: &[Rename]) -> Res<()> {
    {
        let mut lib = core.lib.write().unwrap();
        for m in files {
            if let Some(t) = lib.tracks.get_mut(&m.id) {
                t.path.clone_from(&m.to); // assim a duração e a capa já lidas continuam valendo
            }
        }
    }
    reload(app)?;
    *core.last.lock().unwrap() = None; // o título da música atual pode ter mudado
    core.send(Cmd::Sync);
    Ok(())
}

#[derive(Serialize)]
struct LyricsView {
    #[serde(flatten)]
    lyrics: Option<lyrics::Lyrics>,
    /// idiomas com tradução guardada: [código, nome]
    langs: Vec<(&'static str, &'static str)>,
    note: Option<&'static str>,
    /// feita à mão no editor
    edited: bool,
    /// busca automática: "searching", "none", "unsure" ou a mensagem de erro
    auto: Option<String>,
}

fn song(core: &Core, id: &str) -> Res<Track> {
    core.lib.read().unwrap().tracks.get(id).cloned().ok_or_else(|| "música não encontrada".into())
}

#[tauri::command(async)]
fn lyrics_of(core: tauri::State<Core>, id: String) -> Res<LyricsView> {
    let path = song(&core, &id)?.path;
    let mut lyr = lyrics::load(&path)?;
    let have = lyrics::languages(&path);
    let lang = core.prefs.read().unwrap().translation.clone();
    let mut note = None;
    if let Some(l) = lyr.as_mut().filter(|_| have.contains(&lang.as_str())) {
        note = lyrics::translate(&path, &lang, l)?;
    }
    Ok(LyricsView {
        edited: lyr.is_some() && lyrics::hand_edited(&path),
        lyrics: lyr,
        langs: lyrics::LANGS.into_iter().filter(|l| have.contains(&l.0)).collect(),
        note,
        auto: core.searched.lock().unwrap().get(&id).cloned(),
    })
}

/// Busca no LRCLIB: a primeira pelo título e artista da música; depois, pelo texto digitado.
#[tauri::command(async)]
fn lyrics_search(core: tauri::State<Core>, id: String, query: Option<String>) -> Res<Vec<lrclib::Shown>> {
    if core.prefs.read().unwrap().lyrics_search == "off" {
        return Err("a busca online está desativada".into());
    }
    let t = song(&core, &id)?;
    let found = match &query {
        Some(q) => lrclib::search(Some(q), None, None)?,
        None => {
            let found = lrclib::search(None, Some(&t.title), Some(&t.artist))?;
            if found.is_empty() { lrclib::search(Some(&format!("{} {}", t.artist, t.title)), None, None)? } else { found }
        }
    };
    Ok(lrclib::ranked(found, t.duration))
}

#[tauri::command(async)]
fn lyrics_use(app: AppHandle, core: tauri::State<Core>, id: String, found: lrclib::Found) -> Res<()> {
    lyrics_write(app, core, id, found.to_lrc())
}

#[tauri::command(async)]
fn lyrics_write(app: AppHandle, core: tauri::State<Core>, id: String, text: String) -> Res<()> {
    let t = song(&core, &id)?;
    if !t.path.is_file() {
        return Err("o arquivo desta música não foi encontrado".into());
    }
    lyrics::save(&t.path, &text)?;
    core.searched.lock().unwrap().remove(&id);
    let _ = app.emit("lyrics", id);
    Ok(())
}

/// Escolher um arquivo de letra. Só lê: quem grava é `lyrics_write`, depois da confirmação.
#[tauri::command(async)]
fn lyrics_pick(app: AppHandle, core: tauri::State<Core>, window: WebviewWindow, id: String) -> Res<Option<(String, String)>> {
    let path = song(&core, &id)?.path;
    let mut dialog = app.dialog().file().set_parent(&window).set_title("Importar letra");
    if let Some(dir) = path.parent().filter(|d| d.is_dir()) {
        dialog = dialog.set_directory(dir);
    }
    let Some(file) = dialog.add_filter("Letras", &["lrc", "txt"]).blocking_pick_file() else { return Ok(None) };
    let file = file.into_path().map_err(|e| e.to_string())?;
    let text = lyrics::read_text(&file)?;
    if lyrics::parse(&text).is_none() {
        return Err("o arquivo não tem nenhuma linha de letra".into());
    }
    Ok(Some((file.file_name().unwrap_or_default().to_string_lossy().into_owned(), text)))
}

/// Modo automático: procura a letra da música que começou a tocar, se ela não tiver, e só guarda
/// quando não há dúvida. Cada música é procurada uma vez por execução.
fn find_lyrics(app: &AppHandle, id: String) {
    let core = app.state::<Core>();
    if core.prefs.read().unwrap().lyrics_search != "auto" {
        return;
    }
    let Ok(t) = song(&core, &id) else { return };
    if !t.path.is_file() || lyrics::lyrics_path(&t.path).exists() {
        return;
    }
    if core.searched.lock().unwrap().contains_key(&id) {
        return;
    }
    core.searched.lock().unwrap().insert(id.clone(), "searching".into());
    let app = app.clone();
    std::thread::spawn(move || {
        let core = app.state::<Core>();
        let length = if t.duration > 0.0 { t.duration } else { covers::info(&t.path).duration };
        let result = match lrclib::search(None, Some(&t.title), Some(&t.artist)) {
            Err(e) => Some(e),
            Ok(found) if found.is_empty() => Some("none".into()),
            Ok(found) => match lrclib::sure(found, &t.artist, &t.title, length) {
                None => Some("unsure".into()),
                // pode ter ganhado uma letra enquanto a busca corria
                Some(_) if lyrics::lyrics_path(&t.path).exists() => None,
                Some(f) => lyrics::save(&t.path, &f.to_lrc()).err(),
            },
        };
        match result {
            Some(r) => core.searched.lock().unwrap().insert(id.clone(), r),
            None => core.searched.lock().unwrap().remove(&id),
        };
        if !core.asleep.load(Ordering::Relaxed) {
            let _ = app.emit("lyrics", id);
        }
    });
}

// ---------------------------------------------------------------- editor de letra
#[tauri::command(async)]
fn editor_open(core: tauri::State<Core>, id: String) -> Res<Doc> {
    let t = song(&core, &id)?;
    editor::open(&t.path, &t.artist, &t.title)
}

#[tauri::command(async)]
fn editor_text(doc: Doc, text: String) -> Doc {
    editor::retext(doc, &text)
}

#[tauri::command(async)]
fn editor_paste(texts: Vec<String>, translation: String, original: String) -> Res<Translation> {
    editor::paste(&texts, &translation, &original)
}

#[tauri::command(async)]
fn editor_save(app: AppHandle, core: tauri::State<Core>, id: String, doc: Doc, original: bool, changed: HashSet<String>) -> Res<()> {
    let t = song(&core, &id)?;
    if !t.path.is_file() {
        return Err("o arquivo da música não está mais no lugar; use “Exportar .lrc” para não perder a letra".into());
    }
    doc.save(&t.path, original, &changed)?;
    core.searched.lock().unwrap().remove(&id);
    let _ = app.emit("lyrics", id);
    Ok(())
}

/// Guarda uma cópia da letra em outro lugar. None = desistiu.
#[tauri::command(async)]
fn editor_export(app: AppHandle, core: tauri::State<Core>, window: WebviewWindow, id: String, doc: Doc) -> Res<Option<String>> {
    let text = doc.lrc()?;
    let to = lyrics::lyrics_path(&song(&core, &id)?.path);
    let name = to.file_name().unwrap_or_default().to_string_lossy().into_owned();
    let mut dialog = app.dialog().file().set_parent(&window).set_title("Exportar letra").set_file_name(name);
    if let Some(dir) = to.parent().filter(|d| d.is_dir()) {
        dialog = dialog.set_directory(dir);
    }
    let Some(file) = dialog.add_filter("Letra", &["lrc"]).blocking_save_file() else { return Ok(None) };
    let file = file.into_path().map_err(|e| e.to_string())?;
    lyrics::write_atomic(&file, &text)?;
    if track::norm(&file) == track::norm(&to) {
        let _ = app.emit("lyrics", id);
    }
    Ok(Some(file.file_name().unwrap_or_default().to_string_lossy().into_owned()))
}

/// Guarda a imagem da retrospectiva onde o usuário escolher. None = desistiu.
#[tauri::command(async)]
fn save_image(app: AppHandle, window: WebviewWindow, name: String, data: Vec<u8>) -> Res<Option<String>> {
    if !data.starts_with(b"\x89PNG\r\n\x1a\n") {
        return Err("a imagem não ficou pronta".into());
    }
    let mut dialog = app.dialog().file().set_parent(&window).set_title("Salvar imagem").set_file_name(name);
    if let Ok(dir) = app.path().picture_dir() {
        dialog = dialog.set_directory(dir);
    }
    let Some(file) = dialog.add_filter("Imagem", &["png"]).blocking_save_file() else { return Ok(None) };
    let file = file.into_path().map_err(|e| e.to_string())?;
    std::fs::write(&file, data).map_err(|e| format!("não deu para salvar a imagem ({e})"))?;
    Ok(Some(file.file_name().unwrap_or_default().to_string_lossy().into_owned()))
}

/// Há mudanças não salvas no editor: fechar o app pergunta antes.
#[tauri::command]
fn editor_dirty(core: tauri::State<Core>, dirty: bool) {
    core.unsaved.store(dirty, Ordering::Relaxed);
}

#[tauri::command]
fn quit(window: WebviewWindow) {
    let _ = window.destroy();
}

#[tauri::command]
fn fullscreen(window: WebviewWindow, on: bool) {
    let _ = window.set_fullscreen(on);
}

/// Voltando ao app: se algum arquivo saiu do lugar (renomeado pelo Explorer, por exemplo), procura.
fn check_files(app: &AppHandle) {
    let core = app.state::<Core>();
    {
        let mut last = core.checked.lock().unwrap();
        if last.elapsed() < Duration::from_secs(5) {
            return;
        }
        *last = Instant::now();
    }
    let app = app.clone();
    std::thread::spawn(move || {
        let core = app.state::<Core>();
        let paths: Vec<PathBuf> =
            core.lib.read().unwrap().tracks.values().filter(|t| !t.missing).map(|t| t.path.clone()).collect();
        if paths.iter().any(|p| !p.is_file()) {
            if let Err(e) = reload(&app) {
                eprintln!("arquivos: {e}");
            }
        }
    });
}

enum Task {
    Session(Saved),
    Heard(history::Heard, bool),
    Stop(Sender<()>),
}

/// Guarda a sessão no banco (o celular continua de onde o PC parou) e, a cada 2 s, vê se o celular
/// ou o app em Python mudaram algo.
fn watch(app: AppHandle, jobs: Receiver<Task>) {
    let core = app.state::<Core>();
    let mut last = None;
    loop {
        match jobs.recv_timeout(Duration::from_secs(2)) {
            Ok(Task::Session(s)) => {
                let json = session_json(&s, &core.lib.read().unwrap());
                if let Err(e) = with_db(&core, |db| db.save_session(json)) {
                    eprintln!("sessão: {e}");
                }
            }
            Ok(Task::Heard(h, done)) => {
                if let Err(e) = with_db(&core, |db| db.hear(&h, done)) {
                    eprintln!("{e}");
                }
            }
            Ok(Task::Stop(done)) => {
                let _ = done.send(());
                return;
            }
            Err(RecvTimeoutError::Timeout) => {}
            Err(RecvTimeoutError::Disconnected) => return,
        }
        let phone = core.phone_changed.swap(false, Ordering::Relaxed);
        if with_db(&core, |db| Ok(db.changed_outside())) == Ok(true) || phone {
            let err = reload(&app).err();
            if err.is_some() && err != last {
                eprintln!("recarregar: {}", err.as_deref().unwrap_or_default());
            }
            last = err;
        }
    }
}

/// Formato do app em Python (as listas vão pelo nome).
fn session_json(s: &Saved, lib: &Library) -> serde_json::Value {
    let view = match lib.playlists.iter().find(|p| p.id == s.view) {
        Some(p) if p.favorites => "__favoritas__",
        Some(p) => &p.name,
        None => "__biblioteca__",
    };
    serde_json::json!({
        "view": view, "queue_view": view, "shuffle": s.shuffle, "repeat": s.repeat as u8,
        "queue": s.queue, "current": s.queue.get(s.index), "pos": s.pos,
    })
}

// ---------------------------------------------------------------- celular
/// O app, para a ligação com o celular.
struct Desk {
    app: AppHandle,
    lib: Lib,
}

impl phone::Host for Desk {
    fn db(&self, f: &mut dyn FnMut(&mut Db) -> Res<()>) -> Res<()> {
        with_db(&self.app.state::<Core>(), f)
    }
    fn lib(&self) -> &RwLock<Library> {
        &self.lib
    }
    fn folder(&self) -> Option<PathBuf> {
        self.app.state::<Core>().prefs.read().unwrap().phone_folder()
    }
    fn changed(&self, erased: Vec<String>) {
        let core = self.app.state::<Core>();
        if !erased.is_empty() {
            core.send(Cmd::Forget { gone: erased });
        }
        core.phone_changed.store(true, Ordering::Relaxed); // relê junto, daqui a pouco (`watch`)
    }
    fn art(&self, art: &str) -> Option<PathBuf> {
        artwork::path(&self.app.state::<Core>().dir.join("capas"), art)
    }
    fn link_changed(&self) {
        let _ = self.app.emit("link", ());
    }
    fn level(&self, on: bool) {
        phone_level(&self.app.state::<Core>(), on);
    }
}

/// O celular ligou ou desligou "Nivelar o volume": é este PC que mede as músicas para ele.
fn phone_level(core: &Core, on: bool) {
    let all = {
        let mut p = core.prefs.write().unwrap();
        if p.phone_level == on {
            return;
        }
        p.phone_level = on;
        p.clone()
    };
    if let Err(e) = save_prefs(&core.dir, &all) {
        eprintln!("{e}");
    }
    core.measure();
}

/// Endereço em que a ligação escuta. Nos testes, só neste PC.
fn link_address() -> std::net::Ipv4Addr {
    #[cfg(feature = "inspecao")]
    if std::env::var_os("SINCRONIZAR_LOCAL").is_some() {
        return std::net::Ipv4Addr::LOCALHOST;
    }
    std::net::Ipv4Addr::UNSPECIFIED
}

fn start_link(app: &AppHandle, dir: &std::path::Path, lib: Lib) {
    let core = app.state::<Core>();
    if core.read_only.is_some() || core.db.lock().unwrap().is_none() {
        let _ = core.link.set(Err("o app não pode gravar no banco agora".into()));
        return;
    }
    if let Some(folder) = core.prefs.read().unwrap().phone_folder() {
        phone::clean_leftovers(&folder);
    }
    let made = Link::new(dir, Arc::new(Desk { app: app.clone(), lib }), link_address());
    if let Ok(link) = &made {
        let link = link.clone();
        // à parte da interface: copiar arquivos não pode travar a tela
        let run = move || match tokio::runtime::Builder::new_multi_thread().worker_threads(2).enable_all().build() {
            Ok(rt) => rt.block_on(link.run()),
            Err(e) => eprintln!("celular: {e}"),
        };
        let _ = std::thread::Builder::new().name("celular".into()).spawn(run);
    }
    let _ = core.link.set(made);
}

fn link(core: &Core) -> Res<Arc<Link>> {
    core.link.get().cloned().unwrap_or_else(|| Err("o app ainda está abrindo".into()))
}

#[derive(Serialize)]
struct LinkInfo {
    #[serde(flatten)]
    status: link::Status,
    /// mudanças do PC que ainda não foram para o celular
    pending: i64,
    folder: Option<PathBuf>,
}

#[tauri::command(async)]
fn link_info(core: tauri::State<Core>) -> Res<LinkInfo> {
    let link = link(&core)?;
    let status = link.status();
    let pending = if status.last.is_some() { with_db(&core, |db| db.changes_since(link.synced_rev()))? } else { 0 };
    let folder = core.prefs.read().unwrap().phone_folder();
    Ok(LinkInfo { status, pending, folder })
}

#[derive(Serialize)]
struct Pairing {
    /// QR code: linhas de quadradinhos
    code: Vec<Vec<bool>>,
    seconds: u64,
    /// só nos testes automáticos
    #[cfg(feature = "inspecao")]
    text: String,
}

#[tauri::command(async)]
fn link_pair(core: tauri::State<Core>) -> Res<Pairing> {
    let (text, seconds) = link(&core)?.pair_start()?;
    Ok(Pairing {
        code: link::qr(&text)?,
        seconds,
        #[cfg(feature = "inspecao")]
        text,
    })
}

#[tauri::command(async)]
fn link_pair_stop(core: tauri::State<Core>) -> Res<()> {
    link(&core).map(|l| l.pair_stop())
}

#[tauri::command(async)]
fn link_forget(core: tauri::State<Core>) -> Res<()> {
    link(&core)?.forget()?;
    phone_level(&core, false);
    Ok(())
}

/// Clique em Sincronizar no PC: espera o toque no celular.
#[tauri::command(async)]
fn link_start(core: tauri::State<Core>) -> Res<()> {
    link(&core)?.start()
}

#[tauri::command(async)]
fn link_cancel(core: tauri::State<Core>) -> Res<()> {
    link(&core).map(|l| l.cancel())
}

/// Pasta das músicas vindas do celular (uma das pastas da lista).
#[tauri::command(async)]
fn link_folder(core: tauri::State<Core>, path: PathBuf) -> Res<()> {
    let all = {
        let mut p = core.prefs.write().unwrap();
        if !p.folders.as_ref().is_some_and(|f| f.contains(&path)) {
            return Err("essa pasta não está na lista".into());
        }
        p.phone_folder = Some(path);
        p.clone()
    };
    save_prefs(&core.dir, &all)
}

// ---------------------------------------------------------------- eventos do player
fn on_event(app: &AppHandle, media: &mut Option<MediaControls>, ev: Event) {
    let core = app.state::<Core>();
    let awake = !core.asleep.load(Ordering::Relaxed);
    match ev {
        Event::State(s) => {
            let changed = {
                let mut last = core.last.lock().unwrap();
                let changed = last.as_ref().is_none_or(|l| l.id != s.id || l.duration != s.duration);
                *last = Some(s.clone());
                changed
            };
            if awake {
                let _ = app.emit("state", &s);
            }
            if s.playing {
                if let Some(id) = &s.id {
                    find_lyrics(app, id.clone());
                }
            }
            update_system(app, &core, media, &s, changed);
        }
        Event::Queue(q) if awake => drop(app.emit("queue", q)),
        Event::Queue(_) => {}
        Event::Error(e) => {
            eprintln!("{e}");
            if awake {
                let _ = app.emit("error", e);
            }
        }
    }
}

/// Controle de mídia do Windows e botões da barra de tarefas.
fn update_system(app: &AppHandle, core: &Core, media: &mut Option<MediaControls>, s: &State, changed: bool) {
    if let Some(m) = media {
        if changed {
            let track = s.id.as_ref().and_then(|id| core.lib.read().unwrap().tracks.get(id).cloned());
            if let Some(t) = track {
                let cover = thumb_of(core, &t.id, covers::SIZES[1])
                    .or_else(|| default_cover(core))
                    .map(|p| format!("file://{}", p.display()));
                let mut meta = MediaMetadata {
                    title: Some(&t.title),
                    artist: Some(&t.artist),
                    album: None,
                    cover_url: cover.as_deref(),
                    duration: Some(Duration::from_secs_f64(s.duration.max(0.0))),
                };
                if m.set_metadata(meta.clone()).is_err() {
                    meta.cover_url = None; // a capa não abriu: pelo menos título e artista
                    let _ = m.set_metadata(meta);
                }
            }
        }
        let progress = Some(MediaPosition(Duration::from_secs_f64(s.pos.max(0.0))));
        let _ = m.set_playback(match (&s.id, s.playing) {
            (None, _) => MediaPlayback::Stopped,
            (_, true) => MediaPlayback::Playing { progress },
            (_, false) => MediaPlayback::Paused { progress },
        });
    }
    #[cfg(windows)]
    if let Some(ptr) = *core.taskbar.lock().unwrap() {
        let playing = s.playing;
        let _ = app.run_on_main_thread(move || unsafe {
            (*(ptr as *mut taskbar::Taskbar)).set_playing(playing)
        });
    }
}

/// Sem capa, o controle de mídia mostra o ícone do app (senão ficaria a capa da música anterior).
fn default_cover(core: &Core) -> Option<PathBuf> {
    let path = core.dir.join("sem-capa.png");
    let icon = include_bytes!("../icons/128x128@2x.png");
    if std::fs::read(&path).ok().as_deref() != Some(icon) {
        std::fs::write(&path, icon).ok()?; // primeira vez, ou o ícone mudou de cor
    }
    Some(path)
}

fn media_controls(window: &WebviewWindow, tx: Sender<Cmd>) -> Option<MediaControls> {
    #[cfg(windows)]
    let hwnd = Some(window.hwnd().ok()?.0);
    #[cfg(not(windows))]
    let hwnd = None;
    let mut m = MediaControls::new(PlatformConfig { dbus_name: "player", display_name: APP_NAME, hwnd }).ok()?;
    let core_app = window.app_handle().clone();
    m.attach(move |e| {
        let jump = |delta: f64| {
            let pos = core_app.state::<Core>().last.lock().unwrap().as_ref().map_or(0.0, |s| s.pos);
            Cmd::Seek { pos: pos + delta }
        };
        let cmd = match e {
            MediaControlEvent::Play => Cmd::Resume,
            MediaControlEvent::Pause | MediaControlEvent::Stop => Cmd::Pause,
            MediaControlEvent::Toggle => Cmd::Toggle,
            MediaControlEvent::Next => Cmd::Next,
            MediaControlEvent::Previous => Cmd::Prev,
            MediaControlEvent::SetPosition(p) => Cmd::Seek { pos: p.0.as_secs_f64() },
            MediaControlEvent::Seek(SeekDirection::Forward) => jump(5.0),
            MediaControlEvent::Seek(SeekDirection::Backward) => jump(-5.0),
            _ => return,
        };
        let _ = tx.send(cmd);
    })
    .ok()?;
    Some(m)
}

// ---------------------------------------------------------------- economia com a janela minimizada
/// Minimizada: esconde e suspende o WebView2 (scripts parados, memória devolvida). O áudio é do
/// Rust e continua. Ao voltar, a interface recebe o estado atual.
fn set_asleep(window: &WebviewWindow, asleep: bool) {
    let core = window.state::<Core>();
    if core.asleep.swap(asleep, Ordering::Relaxed) == asleep {
        return;
    }
    #[cfg(windows)]
    let _ = window.with_webview(move |w| unsafe {
        use webview2_com::Microsoft::Web::WebView2::Win32::ICoreWebView2_3;
        use webview2_com::TrySuspendCompletedHandler;
        use windows::core::Interface;
        let c = w.controller();
        let _ = c.SetIsVisible(!asleep); // ao voltar a ser visível, o WebView2 acorda sozinho
        if asleep {
            if let Ok(v) = c.CoreWebView2().and_then(|v| v.cast::<ICoreWebView2_3>()) {
                let _ = v.TrySuspend(&TrySuspendCompletedHandler::create(Box::new(|_, _| Ok(()))));
            }
        }
    });
    if !asleep {
        if core.stale.swap(false, Ordering::Relaxed) {
            let _ = window.emit("library", snapshot(&core));
        }
        let _ = window.emit("album-search", ());
        core.send(Cmd::Sync);
    }
}

// ---------------------------------------------------------------- início
/// Continua de onde parou: o que foi usado por último, este app ou o em Python.
fn read_saved(dir: &std::path::Path, lib: &Library, session: serde_json::Value) -> Saved {
    let own = std::fs::read(dir.join("estado.json")).ok();
    let own = own.and_then(|b| serde_json::from_slice::<Saved>(&b).ok()).unwrap_or_default();
    let queue: Vec<String> = serde_json::from_value(session["queue"].clone()).unwrap_or_default();
    let index = queue.iter().position(|id| Some(id.as_str()) == session["current"].as_str());
    let (Some(index), true) = (index, session["updated"].as_f64().unwrap_or(0.0) > own.updated + 2.0) else {
        return own;
    };
    let from = session["queue_view"].as_str().unwrap_or_default();
    let view = match from {
        "__favoritas__" => db::FAVORITES.to_string(),
        name => lib.playlists.iter().find(|p| p.name == name).map_or("biblioteca".into(), |p| p.id.clone()),
    };
    Saved { queue, index, view, pos: session["pos"].as_f64().unwrap_or(0.0), ..own }
}

fn save_json(path: &std::path::Path, value: &impl Serialize) -> std::io::Result<()> {
    let tmp = path.with_extension("tmp");
    std::fs::write(&tmp, serde_json::to_vec(value)?)?;
    std::fs::rename(&tmp, path)
}

fn write_saved(dir: &std::path::Path, s: &Saved) {
    if let Err(e) = save_json(&dir.join("estado.json"), s) {
        eprintln!("não foi possível guardar o estado: {e}");
    }
}

/// Abre o banco e faz a cópia de segurança do dia. Sem a cópia, o app só lê: (banco, motivo).
fn open_database(dir: &std::path::Path) -> (Option<Db>, Option<String>) {
    let file = library::data_dir().join("biblioteca.db");
    if !file.is_file() {
        return (None, None);
    }
    match Db::open(&file) {
        Ok(mut db) => {
            let why = db.backup(&dir.join("backup")).err();
            if why.is_none() {
                if let Err(e) = db.open_history().and_then(|_| db.open_loudness()).and_then(|_| db.open_albums()).and_then(|_| db.open_scans()) {
                    eprintln!("{e}");
                }
            }
            (Some(db), why.map(|e| format!("só leitura: a cópia de segurança do banco falhou ({e})")))
        }
        Err(e) => {
            eprintln!("banco: {e}");
            (None, Some(format!("não foi possível abrir o banco: {e}")))
        }
    }
}

/// Cria a janela. Ela é feita aqui (e não na configuração) para os dados do WebView2 ficarem na
/// pasta do app. Ao reabrir logo depois de fechar ou de uma queda, o WebView2 anterior ainda pode
/// estar segurando essa pasta e a criação falha: tenta de novo por até 10 s.
fn create_window(app: &tauri::App, data: PathBuf) -> tauri::Result<WebviewWindow> {
    let start = Instant::now();
    loop {
        let made = tauri::WebviewWindowBuilder::new(app, "main", tauri::WebviewUrl::default())
            .title(APP_NAME)
            .inner_size(1240.0, 780.0)
            .min_inner_size(mini::MIN.width, mini::MIN.height)
            .center()
            .theme(Some(tauri::Theme::Dark))
            .background_color(tauri::window::Color(10, 10, 10, 255))
            .data_directory(data.clone())
            .build();
        match made {
            Err(e) if start.elapsed() < Duration::from_secs(10) => {
                eprintln!("janela: {e}; tentando de novo");
                std::thread::sleep(Duration::from_millis(300));
            }
            other => return other,
        }
    }
}

fn setup(app: &mut tauri::App) -> Result<(), Box<dyn std::error::Error>> {
    let dir = library::data_dir().join("app-novo"); // miniaturas, estado e cópias de segurança
    std::fs::create_dir_all(&dir)?;
    let (mut db, mut read_only) = open_database(&dir);
    let mut prefs = read_prefs(&dir);
    let mut lib = Library::default();
    let mut session = serde_json::Value::Null;
    if let Some(db) = &mut db {
        if prefs.folders.is_none() {
            match Folders::first(db) {
                Ok(f) => prefs.folders = Some(f.list),
                Err(e) => eprintln!("pastas: {e}"),
            }
            let _ = save_prefs(&dir, &prefs);
        }
        let read = Library::read(db, &prefs.folders(), read_only.is_none(), None).or_else(|e| {
            read_only = Some(format!("só leitura: {e}"));
            Library::read(db, &prefs.folders(), false, None)
        });
        match read {
            Ok(l) => lib = l,
            Err(e) => read_only = Some(e),
        }
        session = db.meta("session_pc").and_then(|s| serde_json::from_str(&s).ok()).unwrap_or_default();
    }
    let saved = read_saved(&dir, &lib, session);
    let (jobs, todo) = channel();
    let (measure, wake) = channel();
    let (leveling, sound) = (prefs.level, prefs.sound.clone());
    let lib = Arc::new(RwLock::new(lib));
    let (tx, rx) = channel();
    app.manage(Core {
        db: Mutex::new(db),
        read_only,
        lib: lib.clone(),
        tx: Mutex::new(tx.clone()),
        jobs: Mutex::new(jobs.clone()),
        finder: Mutex::new(read_finder(&dir)),
        finder_stop: AtomicBool::new(false),
        measure: Mutex::new(measure),
        stale: AtomicBool::new(false),
        prefs: RwLock::new(prefs),
        unsaved: AtomicBool::new(false),
        searched: Mutex::default(),
        checked: Mutex::new(Instant::now()),
        dir: dir.clone(),
        asleep: AtomicBool::new(false),
        link: OnceLock::new(),
        phone_changed: AtomicBool::new(false),
        last: Mutex::new(None),
        #[cfg(windows)]
        taskbar: Mutex::new(None),
    });

    app.manage(mini::Mini::new(dir.join("mini.json")));
    let window = create_window(app, dir.join("webview"))?;
    #[cfg(feature = "inspecao")]
    inspecao::start(window.clone());

    #[cfg(windows)]
    match taskbar::install(window.hwnd()?, tx.clone()) {
        Ok(t) => *app.state::<Core>().taskbar.lock().unwrap() = Some(t as usize),
        Err(e) => eprintln!("botões da barra de tarefas indisponíveis: {e}"),
    }
    let media = Mutex::new(media_controls(&window, tx.clone()));
    if media.lock().unwrap().is_none() {
        eprintln!("controle de mídia do Windows indisponível");
    }

    start_link(app.handle(), &dir, lib.clone());

    let handle = app.handle().clone();
    let plays = jobs.clone();
    let mut engine = Engine::new(
        lib,
        tx,
        saved,
        Box::new(move |ev| on_event(&handle, &mut media.lock().unwrap(), ev)),
        Box::new(move |s| {
            write_saved(&dir, s);
            let _ = jobs.send(Task::Session(s.clone()));
        }),
        Box::new(move |h, done| drop(plays.send(Task::Heard(h, done)))),
    );
    engine.leveling = leveling;
    (engine.fade, engine.cut) = (sound.fade(), sound.cut);
    engine.equalizer.set(sound.eq, sound.bands);
    std::thread::Builder::new().name("audio".into()).spawn(move || engine.run(rx))?;
    let handle = app.handle().clone();
    std::thread::spawn(move || {
        scan_info(&handle);
        watch(handle.clone(), todo);
    });
    let handle = app.handle().clone();
    std::thread::Builder::new().name("volume".into()).spawn(move || measure_all(handle, wake))?;
    Ok(())
}

fn serve_cover(app: &AppHandle, uri: &tauri::http::Uri) -> Response<Vec<u8>> {
    let core = app.state::<Core>();
    let mut parts = uri.path().trim_matches('/').split('/');
    let size = parts.next().and_then(|s| s.parse().ok()).filter(|s| covers::SIZES.contains(s));
    let data = size
        .zip(parts.next())
        .and_then(|(size, id)| thumb_of(&core, id, size))
        .and_then(|p| std::fs::read(p).ok());
    let reply = Response::builder();
    match data {
        Some(d) => reply.header("Content-Type", "image/jpeg").header("Cache-Control", "max-age=3600").body(d),
        None => reply.status(StatusCode::NOT_FOUND).body(vec![]),
    }
    .unwrap()
}

pub fn run() {
    // capas: dois ajudantes bastam, e assim nunca há muitas imagens grandes abertas juntas
    type Job = (AppHandle, tauri::http::Uri, tauri::UriSchemeResponder);
    let (jobs, work) = channel::<Job>();
    let work = Arc::new(Mutex::new(work));
    for _ in 0..2 {
        let work = work.clone();
        std::thread::spawn(move || loop {
            let job = work.lock().unwrap().recv();
            let Ok((app, uri, responder)) = job else { return };
            responder.respond(serve_cover(&app, &uri));
        });
    }
    let jobs = Mutex::new(jobs);

    tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|app, _, _| {
            if let Some(w) = app.get_webview_window("main") {
                let _ = w.unminimize();
                let _ = w.set_focus();
            }
        }))
        .plugin(tauri_plugin_dialog::init())
        .register_asynchronous_uri_scheme_protocol("capa", move |ctx, req, responder| {
            let _ = jobs.lock().unwrap().send((ctx.app_handle().clone(), req.uri().clone(), responder));
        })
        .invoke_handler(tauri::generate_handler![
            load, player, heard, heard_stats, cover_color, read_only, edit, undo, rescan, add_files, prefs, set_prefs, set_sound, equalizer_curve, level_progress,
            albums, album_set, album_remove, album_art_pick, album_art_test, album_art_drop,
            album_search, album_search_start, album_search_stop, album_search_save, album_search_drop, album_forget,
            lyrics_of, lyrics_search, lyrics_use, lyrics_write, lyrics_pick, fullscreen, mini::mini, mini::mini_pin, mini::mini_drag,
            editor_open, editor_text, editor_paste, editor_save, editor_export, editor_dirty, save_image, quit,
            settings, folder_add, folder_remove, folder_sub, open_backups,
            link_info, link_pair, link_pair_stop, link_forget, link_start, link_cancel, link_folder,
            organize, set_distinct, keep_only, erase, name_check, rename_songs
        ])
        .setup(setup)
        .on_window_event(|window, event| match event {
            WindowEvent::Resized(_) => {
                if let Some(w) = window.get_webview_window("main") {
                    set_asleep(&w, window.is_minimized().unwrap_or(false));
                }
            }
            WindowEvent::Focused(true) => check_files(window.app_handle()),
            WindowEvent::CloseRequested { api, .. } if window.state::<Core>().unsaved.load(Ordering::Relaxed) => {
                api.prevent_close();
                let _ = window.unminimize(); // a pergunta precisa aparecer
                let _ = window.emit("closing", ());
            }
            WindowEvent::CloseRequested { .. } => window.state::<mini::Mini>().keep(window.outer_position(), window.is_minimized()),
            WindowEvent::Destroyed => {
                let (tx, rx) = channel();
                window.state::<Core>().send(Cmd::Quit(tx));
                let _ = rx.recv_timeout(Duration::from_secs(2)); // guarda música e tempo
                let (tx, rx) = channel();
                let _ = window.state::<Core>().jobs.lock().unwrap().send(Task::Stop(tx));
                let _ = rx.recv_timeout(Duration::from_secs(2)); // e a sessão no banco
            }
            _ => {}
        })
        .run(tauri::generate_context!())
        .expect("erro ao iniciar o app");
}
