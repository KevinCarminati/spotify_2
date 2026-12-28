//! O que o celular pode pedir (já reconhecido pela `link.rs`): ler a biblioteca, copiar músicas e
//! letras nos dois sentidos, corrigir nomes, mudar playlists e apagar. Nada além disso: tudo é por
//! ID, só mexe em músicas do banco, e o que ele manda é conferido antes de entrar.
use crate::db::{fingerprint, seconds, Change, Db, Rename, Res};
use crate::history::{Heard, PAGE};
use crate::library::Library;
use crate::link::{Link, Orders, Progress};
use crate::track::{is_audio, norm, Track};
use crate::{albums, covers, lyrics, organize, track};
use bytes::Bytes;
use http_body_util::{combinators::BoxBody, BodyExt, Full, Limited, StreamBody};
use hyper::body::{Frame, Incoming};
use hyper::{Method, Request, Response, StatusCode};
use serde::de::DeserializeOwned;
use serde::Deserialize;
use serde_json::{json, Value};
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::{Arc, RwLock};
use std::time::Duration;

const MAX_JSON: usize = 8 * 1024 * 1024;
const MAX_FILE: u64 = 1024 * 1024 * 1024;
/// espaço que precisa sobrar no disco
const MIN_FREE: u64 = 1024 * 1024 * 1024;
const CLICK: &str = "clique em Sincronizar também no PC";
/// maior ajuste de tempo de uma letra, em segundos
const MAX_OFFSET: f64 = 600.0;
const STALLED: Duration = Duration::from_secs(30);

/// O app, visto daqui.
pub trait Host: Send + Sync {
    fn db(&self, f: &mut dyn FnMut(&mut Db) -> Res<()>) -> Res<()>;
    fn lib(&self) -> &RwLock<Library>;
    /// onde entram as músicas vindas do celular
    fn folder(&self) -> Option<PathBuf>;
    /// o celular mudou algo no banco ou nos arquivos
    fn changed(&self, erased: Vec<String>);
    /// pareamento ou andamento mudaram
    fn link_changed(&self);
    /// arquivo de uma capa de álbum guardada pelo app
    fn art(&self, art: &str) -> Option<PathBuf>;
    /// o celular está com "Nivelar o volume" ligado (ou não)
    fn level(&self, on: bool);
}

pub type Body = BoxBody<Bytes, std::io::Error>;
type Fail = (StatusCode, String);
type Answer = Result<Response<Body>, Fail>;

fn full(data: impl Into<Bytes>) -> Body {
    Full::new(data.into()).map_err(|e| match e {}).boxed()
}
pub fn json(code: StatusCode, v: &Value) -> Response<Body> {
    let r = Response::builder().status(code).header("Content-Type", "application/json");
    r.body(full(v.to_string())).unwrap()
}
pub fn fail(code: StatusCode, why: &str) -> Response<Body> {
    json(code, &json!({ "detail": why }))
}
fn bad(why: &str) -> Fail {
    (StatusCode::BAD_REQUEST, why.into())
}
fn not_found() -> Fail {
    (StatusCode::NOT_FOUND, "música não encontrada".into())
}
/// O banco ocupado ou um arquivo em uso: dá para tentar de novo.
fn busy(e: String) -> Fail {
    (StatusCode::CONFLICT, e)
}
fn ok(v: Value) -> Answer {
    Ok(json(StatusCode::OK, &v))
}

pub fn is_id(s: &str) -> bool {
    s.len() == 16 && s.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

fn with<T>(host: &dyn Host, f: impl FnOnce(&mut Db) -> Res<T>) -> Result<T, Fail> {
    let (mut f, mut out) = (Some(f), None);
    host.db(&mut |db| {
        out = Some(f.take().unwrap()(db)?);
        Ok(())
    })
    .map_err(busy)?;
    out.ok_or_else(|| busy("o banco não respondeu".into()))
}

/// A música, com o arquivo no lugar.
fn song(host: &dyn Host, id: &str) -> Result<Track, Fail> {
    if !is_id(id) {
        return Err(bad("ID inválido"));
    }
    let path = with(host, |db| db.path_of(id))?.ok_or_else(not_found)?;
    Some(Track::new(id.into(), path)).filter(|t| !t.missing).ok_or_else(not_found)
}

pub async fn handle(link: &Link, host: Arc<dyn Host>, req: Request<Incoming>) -> Response<Body> {
    let path = req.uri().path().to_string();
    let parts: Vec<&str> = path.trim_matches('/').split('/').collect();
    if link.is_cancelled() && parts != ["v1", "begin"] {
        return fail(StatusCode::GONE, "a sincronização foi cancelada no PC");
    }
    if !link.is_running() && parts != ["v1", "begin"] {
        return fail(StatusCode::CONFLICT, CLICK);
    }
    route(link, host, &parts, req).await.unwrap_or_else(|(code, why)| fail(code, &why))
}

async fn route(link: &Link, host: Arc<dyn Host>, parts: &[&str], req: Request<Incoming>) -> Answer {
    let h = &*host;
    match (req.method().clone(), parts) {
        (Method::POST, ["v1", "begin"]) => {
            if !link.begin() {
                return Err(busy(CLICK.into()));
            }
            ok(json!({ "api": 1 }))
        }
        (Method::POST, ["v1", "progress"]) => {
            let p: Progress = read(req).await?;
            if !matches!(p.step.as_str(), "receive" | "send" | "lists" | "ask") {
                return Err(bad("andamento inválido"));
            }
            link.progress(p);
            ok(json!({}))
        }
        (Method::POST, ["v1", "done"]) => {
            #[derive(Deserialize)]
            struct Done {
                /// revisão da última leitura: o que mudou no PC depois dela fica para a próxima
                rev: i64,
                /// o que mudou, em frases, para o PC mostrar também
                #[serde(default)]
                summary: Vec<String>,
                /// não muda nada aqui: fica guardada para "Usar a ordem do celular"
                #[serde(default)]
                orders: Orders,
                /// None: app do celular mais antigo
                level: Option<bool>,
            }
            let mut d: Done = read(req).await?;
            d.orders.retain(|list, ids| is_id(list) && ids.iter().all(|id| is_id(id)));
            let now = with(h, |db| Ok(db.revision()))?;
            link.finish(d.rev.clamp(0, now), d.summary, d.orders).map_err(busy)?;
            if let Some(on) = d.level {
                h.level(on);
            }
            ok(json!({}))
        }
        (Method::GET, ["v1", "library"]) => library(h),
        (Method::POST, ["v1", "match"]) => {
            #[derive(Deserialize)]
            struct Ask {
                tracks: Vec<Item>,
            }
            #[derive(Deserialize)]
            struct Item {
                id: String,
                size: i64,
                hash: String,
            }
            let ask: Ask = read(req).await?;
            let ids = with(h, |db| {
                let mut out = serde_json::Map::new();
                for t in ask.tracks.iter().filter(|t| is_id(&t.id)) {
                    let here = db.path_of(&t.id)?.is_some_and(|p| p.is_file());
                    if let Some(id) = if here { Some(t.id.clone()) } else { db.find_print(t.size, &t.hash)? } {
                        out.insert(t.id.clone(), id.into());
                    }
                }
                Ok(out)
            })?;
            ok(json!({ "ids": ids }))
        }
        (Method::POST, ["v1", "playlists"]) => {
            #[derive(Deserialize)]
            struct Ask {
                changes: Vec<Change>,
            }
            let ask: Ask = read(req).await?;
            let count = with(h, |db| db.apply_changes(&ask.changes))?;
            if count > 0 {
                h.changed(vec![]);
            }
            ok(json!({ "applied": count }))
        }
        (Method::POST, ["v1", "plays"]) => {
            #[derive(Deserialize)]
            struct Ask {
                db: String,
                since: i64,
                plays: Vec<Heard>,
            }
            let ask: Ask = read(req).await?;
            let t = with(h, |db| db.trade(&ask.db, ask.since, &ask.plays, PAGE))?;
            ok(serde_json::to_value(t).map_err(|e| bad(&e.to_string()))?)
        }
        (Method::GET, ["v1", "tracks", id, "file"]) => {
            let from = range_start(&req)?;
            send_file(&song(h, id)?.path, from)
        }
        (Method::PUT, ["v1", "tracks", id, "file"]) => receive_file(host.clone(), id, req).await,
        (Method::GET, ["v1", "tracks", id, "cover"]) => match covers::picture(&song(h, id)?.path) {
            Some(data) => Ok(Response::builder().header("Content-Type", "application/octet-stream").body(full(data)).unwrap()),
            None => Err((StatusCode::NOT_FOUND, "esta música não tem capa".into())),
        },
        (Method::GET, ["v1", "covers", art]) => {
            let file = h.art(art).ok_or((StatusCode::NOT_FOUND, "capa não encontrada".to_string()))?;
            send_file(&file, 0)
        }
        (Method::GET, ["v1", "tracks", id, "lyrics"]) => {
            let all = lyrics_json(&song(h, id)?.path).map_err(|e| (StatusCode::UNPROCESSABLE_ENTITY, e))?;
            ok(all.ok_or((StatusCode::NOT_FOUND, "esta música não tem letra".to_string()))?)
        }
        (Method::PUT, ["v1", "tracks", id, "lyrics"]) => {
            #[derive(Deserialize)]
            struct Ask {
                lrc: String,
                /// trocada de propósito no celular; senão, a do PC nunca é substituída
                #[serde(default)]
                replace: bool,
            }
            let t = song(h, id)?;
            let ask: Ask = read(req).await?;
            let old = lyrics::lyrics_path(&t.path);
            if old.is_file() {
                let same = lyrics::read_text(&old).is_ok_and(|o| o.trim() == lyrics::clean(&ask.lrc).trim());
                if same || !ask.replace {
                    return ok(json!({ "saved": same }));
                }
                if lyrics::parse(&lyrics::clean(&ask.lrc)).is_none() {
                    return Err(bad("letra vazia"));
                }
                organize::recycle(&[old]).map_err(busy)?; // a antiga dá para recuperar
            }
            lyrics::save(&t.path, &ask.lrc).map_err(|e| bad(&e))?;
            h.changed(vec![]);
            ok(json!({ "saved": true }))
        }
        (Method::PUT, ["v1", "tracks", id, "offset"]) => {
            #[derive(Deserialize)]
            struct Ask {
                /// o ajuste final, não a diferença: mandar duas vezes dá no mesmo
                seconds: f64,
            }
            let t = song(h, id)?;
            let ask: Ask = read(req).await?;
            if !(ask.seconds.abs() <= MAX_OFFSET) {
                return Err(bad("ajuste de tempo inválido"));
            }
            if !lyrics::lyrics_path(&t.path).is_file() {
                return Err((StatusCode::NOT_FOUND, "esta música não tem letra".into()));
            }
            lyrics::set_offset(&t.path, ask.seconds).map_err(busy)?;
            h.changed(vec![]);
            ok(json!({ "saved": true }))
        }
        (Method::PUT, ["v1", "tracks", id, "name"]) => {
            #[derive(Deserialize)]
            struct Ask {
                artist: String,
                title: String,
            }
            let t = song(h, id)?;
            let ask: Ask = read(req).await?;
            let to = t.path.with_file_name(track::file_name(&t, &ask.artist, &ask.title).map_err(|e| bad(&e))?);
            if to != t.path {
                let failed = with(h, |db| Ok(db.rename_files(vec![Rename { id: t.id, from: t.path, to }])?.1))?;
                if let Some(why) = failed.into_iter().next() {
                    return Err(busy(why));
                }
                h.changed(vec![]);
            }
            ok(json!({}))
        }
        (Method::DELETE, ["v1", "tracks", id]) => {
            if !is_id(id) {
                return Err(bad("ID inválido"));
            }
            let (gone, failed) = with(h, |db| db.erase(&[id.to_string()], |p| organize::trash(&[p.to_path_buf()])))?;
            if let Some(why) = failed.into_iter().next() {
                return Err(busy(why));
            }
            let erased = !gone.is_empty();
            if erased {
                h.changed(gone);
            }
            ok(json!({ "erased": erased }))
        }
        _ => Err((StatusCode::NOT_FOUND, "pedido desconhecido".into())),
    }
}

async fn read<T: DeserializeOwned>(req: Request<Incoming>) -> Result<T, Fail> {
    let body = tokio::time::timeout(STALLED, Limited::new(req.into_body(), MAX_JSON).collect()).await;
    let data = body.map_err(|_| bad("o envio parou"))?.map_err(|_| (StatusCode::PAYLOAD_TOO_LARGE, "pedido grande demais".to_string()))?;
    serde_json::from_slice(&data.to_bytes()).map_err(|_| bad("pedido inválido"))
}

// ---------------------------------------------------------------- leitura
fn library(h: &dyn Host) -> Answer {
    let (rev, rows, lists, session, erased, deleted, albums) = with(h, |db| {
        let session: Value = db.meta("session_pc").and_then(|s| serde_json::from_str(&s).ok()).unwrap_or_default();
        Ok((db.revision(), db.for_phone()?, db.playlists()?, session, db.deleted("erased")?, db.deleted("playlist")?, albums::all(db, &h.lib().read().unwrap()).ok()))
    })?;
    let lib = h.lib().read().unwrap();
    let mut listed = lyrics::Listed::default();
    let tracks: Vec<Value> = rows
        .into_iter()
        .map(|(id, path, size, hash, gone)| {
            let known = lib.tracks.get(&id).filter(|t| t.path == path);
            let t = known.cloned().unwrap_or_else(|| Track::new(id, path));
            let (duration, cover) = if t.scanned || t.missing {
                (t.duration, t.cover)
            } else {
                let i = covers::info(&t.path);
                (i.duration, i.cover)
            };
            let text = (!t.missing).then(|| listed.facts(&t.path));
            json!({
                "id": t.id, "title": t.title, "artist": t.artist, "num": t.num, "missing": t.missing, "gone": gone && t.missing,
                "ext": t.path.extension().unwrap_or_default().to_string_lossy().to_lowercase(),
                "size": size, "hash": hash, "duration": duration, "cover": cover,
                "lyrics": text.as_ref().is_some_and(|x| x.lyrics),
                "lyricsStamp": text.as_ref().map_or(0, |x| x.stamp),
                "lufs": t.loudness.and_then(|(_, l)| l.lufs),
                "translations": text.map_or(vec![], |x| x.languages),
            })
        })
        .collect();
    let source = match session["queue_view"].as_str() {
        Some("__biblioteca__") | None => "Todas as músicas",
        Some("__favoritas__") => "Favoritas",
        Some(name) => name,
    };
    let lists: Vec<Value> = lists
        .iter()
        .map(|p| json!({ "id": p.id, "name": p.name, "kind": if p.favorites { "favorites" } else { "playlist" }, "tracks": p.tracks }))
        .collect();
    let mut session = session.clone();
    if session.is_object() {
        session["source"] = source.into();
    }
    ok(json!({
        "rev": rev, "tracks": tracks, "library": lib.order, "playlists": lists, "session": session,
        "albums": albums, "erased": erased, "deletedPlaylists": deleted,
    }))
}

/// Mesmo formato do servidor em Python: as traduções acompanham as linhas da letra.
fn lyrics_json(audio: &Path) -> Res<Option<Value>> {
    let Some(l) = lyrics::load(audio)? else { return Ok(None) };
    let mut translations = serde_json::Map::new();
    for lang in lyrics::languages(audio) {
        let mut with = l.clone();
        let Ok(note) = lyrics::translate(audio, lang, &mut with) else { continue };
        let lines: Vec<&str> = with.lines.iter().map(|l| l.tr.as_str()).collect();
        if lines.iter().any(|l| !l.is_empty()) {
            let name = lyrics::LANGS.iter().find(|x| x.0 == lang).map_or(lang, |x| x.1);
            translations.insert(lang.into(), json!({ "name": name, "lines": lines, "stale": note.is_some() }));
        }
    }
    let lines: Vec<Value> = l.lines.iter().map(|x| json!({ "t": x.t.unwrap_or(0.0), "text": x.text })).collect();
    Ok(Some(json!({ "synced": l.synced, "offset": l.offset, "lines": lines, "translations": translations, "edited": lyrics::hand_edited(audio) })))
}

/// "Range: bytes=N-": continua uma cópia que parou no meio.
fn range_start(req: &Request<Incoming>) -> Result<u64, Fail> {
    let Some(r) = req.headers().get("Range") else { return Ok(0) };
    let start = r.to_str().ok().and_then(|r| r.strip_prefix("bytes=")?.strip_suffix('-')?.parse().ok());
    start.ok_or_else(|| (StatusCode::RANGE_NOT_SATISFIABLE, "trecho inválido".into()))
}

fn send_file(path: &Path, from: u64) -> Answer {
    let gone = |e: std::io::Error| busy(format!("não foi possível ler o arquivo ({e})"));
    let mut file = std::fs::File::open(path).map_err(gone)?;
    let size = file.metadata().map_err(gone)?.len();
    if from > size {
        return Err((StatusCode::RANGE_NOT_SATISFIABLE, "trecho inválido".into()));
    }
    file.seek(SeekFrom::Start(from)).map_err(gone)?;
    let mut left = size - from;
    let frames = std::iter::from_fn(move || {
        if left == 0 {
            return None;
        }
        let mut buf = vec![0; left.min(128 * 1024) as usize];
        Some(match file.read(&mut buf) {
            Ok(0) => {
                left = 0;
                Err(std::io::Error::other("o arquivo mudou durante a cópia"))
            }
            Ok(n) => {
                buf.truncate(n);
                left -= n as u64;
                Ok(Frame::data(Bytes::from(buf)))
            }
            Err(e) => {
                left = 0;
                Err(e)
            }
        })
    });
    let r = Response::builder()
        .status(if from > 0 { StatusCode::PARTIAL_CONTENT } else { StatusCode::OK })
        .header("Content-Type", "application/octet-stream")
        .header("Content-Length", size - from)
        .header("Content-Range", format!("bytes {from}-{}/{size}", size.max(1) - 1));
    let body = StreamBody::new(futures_util::stream::iter(frames));
    Ok(r.body(BodyExt::boxed(body)).unwrap())
}

// ---------------------------------------------------------------- música vinda do celular
/// Nome de arquivo seguro: só o nome, sem pastas nem caracteres proibidos no Windows.
fn safe_name(name: &str) -> Option<(String, String)> {
    let base = name.rsplit(['/', '\\']).next().unwrap_or_default();
    let (stem, ext) = base.rsplit_once('.')?;
    let ext = ext.to_lowercase();
    track::AUDIO_EXTS.contains(&ext.as_str()).then_some(())?;
    let clean: String = stem.chars().map(|c| if c.is_control() || r#"<>:"/\|?*"#.contains(c) { ' ' } else { c }).collect();
    let clean: String = clean.split_whitespace().collect::<Vec<_>>().join(" ").chars().take(150).collect();
    let clean = clean.trim_matches([' ', '.']);
    let low = clean.to_lowercase();
    let low = low.split('.').next().unwrap_or_default().trim();
    let numbered = |p: &str| low.strip_prefix(p).is_some_and(|n| n.len() == 1 && n.chars().all(|c| c.is_ascii_digit()));
    let reserved = matches!(low, "con" | "prn" | "aux" | "nul") || numbered("com") || numbered("lpt");
    let stem = if clean.is_empty() || reserved || clean.starts_with(".tmp_") { "Música do celular" } else { clean };
    Some((stem.to_string(), ext))
}

/// O conteúdo é mesmo uma música deste formato? Confere o começo do arquivo e lê a duração.
fn looks_like_audio(path: &Path, ext: &str) -> bool {
    let mut head = [0u8; 12];
    let read = std::fs::File::open(path).and_then(|mut f| f.read_exact(&mut head));
    let id3 = head.starts_with(b"ID3");
    let sign = match ext {
        "mp3" => id3 || (head[0] == 0xff && head[1] & 0xe0 == 0xe0),
        "wav" => head.starts_with(b"RIFF") && &head[8..] == b"WAVE",
        "ogg" => head.starts_with(b"OggS"),
        "flac" => id3 || head.starts_with(b"fLaC"),
        "m4a" => &head[4..8] == b"ftyp",
        _ => false,
    };
    read.is_ok() && sign && covers::info(path).duration > 0.0
}

fn free_space(dir: &Path) -> u64 {
    #[cfg(windows)]
    unsafe {
        use windows::core::HSTRING;
        use windows::Win32::Storage::FileSystem::GetDiskFreeSpaceExW;
        let mut free = 0u64;
        let _ = GetDiskFreeSpaceExW(&HSTRING::from(dir), Some(&mut free), None, None);
        free
    }
    #[cfg(not(windows))]
    {
        let _ = dir;
        u64::MAX
    }
}

/// O arquivo recebido, apagado se não chegar a entrar na biblioteca.
struct Temp(PathBuf);
impl Drop for Temp {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.0);
    }
}

/// Recebe uma música. Mesmo recusando, ouve o envio até o fim: cortar a conexão no meio esconderia
/// do celular o motivo.
async fn receive_file(host: Arc<dyn Host>, id: &str, req: Request<Incoming>) -> Answer {
    let (head, mut body) = req.into_parts();
    let answer = store(&*host, id, &head.headers, &mut body).await;
    let mut left = MAX_FILE;
    while let Ok(Some(Ok(frame))) = tokio::time::timeout(STALLED, body.frame()).await {
        left = left.saturating_sub(frame.data_ref().map_or(0, |d| d.len() as u64));
        if left == 0 {
            break;
        }
    }
    answer
}

async fn store(h: &dyn Host, id: &str, head: &hyper::HeaderMap, body: &mut Incoming) -> Answer {
    if !is_id(id) {
        return Err(bad("ID inválido"));
    }
    let name = head.get("X-Name").and_then(|v| v.to_str().ok()).and_then(percent).unwrap_or_default();
    let (stem, ext) = safe_name(&name).ok_or((StatusCode::UNSUPPORTED_MEDIA_TYPE, "formato não aceito".to_string()))?;
    let size = head.get("Content-Length").and_then(|v| v.to_str().ok()?.parse::<u64>().ok());
    let size = size.filter(|s| (1..=MAX_FILE).contains(s)).ok_or((StatusCode::PAYLOAD_TOO_LARGE, "tamanho não aceito".to_string()))?;
    if with(h, |db| db.path_of(id))?.is_some_and(|p| p.is_file()) {
        return ok(json!({ "id": id, "new": false })); // já veio antes; a resposta é que se perdeu
    }
    let folder = h.folder().ok_or_else(|| busy("escolha a pasta das músicas nas Configurações do PC".into()))?;
    let full_disk = || (StatusCode::INSUFFICIENT_STORAGE, "o PC está quase sem espaço".to_string());
    if free_space(&folder) < size + MIN_FREE {
        return Err(full_disk());
    }
    let write = |e: std::io::Error| busy(format!("não foi possível gravar no PC ({e})"));
    let tmp = Temp(folder.join(format!(".tmp_{id}_{:08x}.{ext}", rand::random::<u32>())));
    let mut file = std::fs::File::create_new(&tmp.0).map_err(write)?;
    let mut got = 0u64;
    loop {
        let frame = tokio::time::timeout(STALLED, body.frame()).await.map_err(|_| bad("o envio parou"))?;
        let Some(frame) = frame else { break };
        let Ok(data) = frame.map_err(|_| bad("o envio foi interrompido"))?.into_data() else { continue };
        got += data.len() as u64;
        if got > size {
            return Err(bad("envio maior do que o combinado"));
        }
        file.write_all(&data).map_err(write)?;
    }
    if got != size {
        return Err(bad("envio incompleto"));
    }
    file.sync_all().map_err(write)?;
    drop(file);
    if !looks_like_audio(&tmp.0, &ext) {
        return Err((StatusCode::UNSUPPORTED_MEDIA_TYPE, "o arquivo não é uma música, ou está estragado".into()));
    }
    let (size, hash) = fingerprint(&tmp.0).ok_or_else(|| busy("não foi possível ler o arquivo recebido".into()))?;
    let (found, new) = with(h, |db| {
        if let Some(same) = db.find_print(size, &hash)? {
            return Ok((same, false)); // o PC já tinha esta música com outro ID
        }
        let mut to = folder.join(format!("{stem}.{ext}"));
        let mut n = 2;
        while to.exists() || lyrics::lyrics_path(&to).exists() || db.path_taken(&to, id)? {
            to = folder.join(format!("{stem} ({n}).{ext}"));
            n += 1;
        }
        std::fs::rename(&tmp.0, &to).map_err(|e| format!("não foi possível gravar no PC ({e})"))?;
        if let Err(e) = db.receive(id, &to, size, &hash, seconds()) {
            let _ = std::fs::remove_file(&to);
            return Err(e);
        }
        Ok((id.to_string(), true))
    })?;
    if new {
        h.changed(vec![]);
    }
    ok(json!({ "id": found, "new": new }))
}

/// "M%C3%BAsica" → "Música"
fn percent(s: &str) -> Option<String> {
    let mut out = vec![];
    let mut b = s.bytes();
    while let Some(c) = b.next() {
        out.push(if c == b'%' {
            let h = [b.next()?, b.next()?];
            u8::from_str_radix(std::str::from_utf8(&h).ok()?, 16).ok()?
        } else {
            c
        });
    }
    String::from_utf8(out).ok()
}

/// Restos de envios interrompidos por uma queda do app.
pub fn clean_leftovers(folder: &Path) {
    for e in std::fs::read_dir(folder).into_iter().flatten().flatten() {
        let name = e.file_name().to_string_lossy().into_owned();
        let ours = name.strip_prefix(".tmp_").and_then(|n| n.split_once('_')).is_some_and(|(id, _)| is_id(id));
        if ours && is_audio(&e.path()) && norm(&e.path()).ends_with(&name.to_lowercase()) {
            let _ = std::fs::remove_file(e.path());
        }
    }
}

#[cfg(test)]
#[path = "phone_tests.rs"]
mod tests;
