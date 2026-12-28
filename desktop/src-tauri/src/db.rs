//! Banco da biblioteca (`biblioteca.db`), o mesmo do app em Python e do servidor do celular.
//! Segue as regras de `spotify2/biblioteca.py`:
//! - cada gravação trava o banco (`BEGIN IMMEDIATE`) e aumenta a revisão (`meta.rev`), que também
//!   vai em cada música/playlist mudada: é o que o celular usa para sincronizar;
//! - mudar playlists atualiza `lists_rev`, e o app em Python aberto recarrega as listas;
//! - músicas são guardadas por ID, então um arquivo fora do lugar nunca sai das listas sozinho.
use crate::library::Playlist;
use crate::track::{is_audio, norm, parse_name};
use rusqlite::{backup::Backup, params, Connection, OptionalExtension, TransactionBehavior};
use serde::Deserialize;
use sha1::{Digest, Sha1};
use std::collections::{HashMap, HashSet};
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

const SCHEMA: &str = "1";
pub const FAVORITES: &str = "favoritas";
const FP_BYTES: u64 = 16384;
const NAME_MAX: usize = 120;
const UNDO_MAX: usize = 50;

pub type Res<T> = Result<T, String>;
fn msg(e: rusqlite::Error) -> String {
    match e.sqlite_error_code() {
        Some(rusqlite::ErrorCode::DatabaseBusy) => "o banco está ocupado; tente de novo".into(),
        _ => format!("não foi possível gravar no banco ({e})"),
    }
}

#[derive(Debug, Deserialize)]
#[serde(tag = "op", rename_all = "camelCase")]
pub enum Edit {
    Create { name: String, tracks: Vec<String> },
    Rename { list: String, name: String },
    Delete { list: String },
    Add { list: String, tracks: Vec<String> },
    Remove { list: String, tracks: Vec<String> },
    /// põe as músicas (na ordem dada) antes de `before`; sem `before`, no fim
    Move { list: String, tracks: Vec<String>, before: Option<String> },
    /// a lista inteira numa ordem nova; `base` é a ordem que a interface estava vendo
    Order { list: String, base: Vec<String>, tracks: Vec<String> },
}

#[derive(Clone, Debug, PartialEq)]
struct Snap {
    name: String,
    kind: String,
    pos: i64,
    items: Vec<String>,
}

/// Arquivo que mudou (ou vai mudar) de nome.
#[derive(Clone, Debug, PartialEq)]
pub struct Rename {
    pub id: String,
    pub from: PathBuf,
    pub to: PathBuf,
}

enum Step {
    List(Undo),
    Names(Vec<Rename>),
}

/// Mudança feita no celular numa playlist ou nas favoritas.
#[derive(Debug, Deserialize)]
pub struct Change {
    pub op: String,
    pub list: String,
    #[serde(default)]
    pub name: Option<String>,
    #[serde(default)]
    pub tracks: Vec<String>,
}

/// O que foi desfeito.
#[derive(Debug, PartialEq)]
pub struct Undone {
    pub label: String,
    /// arquivos que voltaram ao nome antigo
    pub files: Vec<Rename>,
}

struct Undo {
    list: String,
    label: String,
    before: Option<Snap>,
    after: Option<Snap>,
}

#[derive(Debug, Default, PartialEq)]
pub struct Done {
    pub list: String,
    /// quantas músicas entraram ou saíram
    pub count: usize,
}

pub struct Db {
    pub(crate) con: Connection,
    seen: String,
    undo: Vec<Step>,
    session: String,
}

impl Db {
    /// Abre um banco que já existe. Recusa versões que este app não conhece.
    pub fn open(path: &Path) -> Res<Self> {
        let con = Connection::open(path).map_err(msg)?;
        con.busy_timeout(Duration::from_secs(10)).map_err(msg)?;
        con.pragma_update(None, "journal_mode", "WAL").map_err(msg)?;
        con.pragma_update(None, "foreign_keys", "ON").map_err(msg)?;
        let mut db = Db { con, seen: String::new(), undo: vec![], session: String::new() };
        match db.meta("schema") {
            Some(v) if v == SCHEMA => {}
            v => return Err(format!("versão do banco desconhecida ({})", v.unwrap_or_default())),
        }
        db.seen = db.rev();
        Ok(db)
    }

    /// Cópia de segurança do dia, antes de qualquer gravação. Guarda as 7 últimas.
    pub fn backup(&self, dir: &Path) -> Res<()> {
        let day: String =
            self.con.query_row("SELECT date('now','localtime')", [], |r| r.get(0)).map_err(msg)?;
        std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
        let file = dir.join(format!("biblioteca-{day}.db"));
        if file.is_file() {
            return Ok(());
        }
        let tmp = dir.join("copiando.tmp");
        let _ = std::fs::remove_file(&tmp);
        {
            let mut to = Connection::open(&tmp).map_err(msg)?;
            let b = Backup::new(&self.con, &mut to).map_err(msg)?;
            b.run_to_completion(256, Duration::from_millis(5), None).map_err(msg)?;
        }
        std::fs::rename(&tmp, &file).map_err(|e| e.to_string())?;
        let mut old: Vec<PathBuf> = std::fs::read_dir(dir)
            .map_err(|e| e.to_string())?
            .flatten()
            .map(|e| e.path())
            .filter(|p| {
                let n = p.file_name().unwrap_or_default().to_string_lossy().into_owned();
                n.starts_with("biblioteca-") && n.ends_with(".db")
            })
            .collect();
        old.sort();
        for p in old.iter().rev().skip(7) {
            let _ = std::fs::remove_file(p);
        }
        Ok(())
    }

    pub fn meta(&self, key: &str) -> Option<String> {
        self.con.query_row("SELECT value FROM meta WHERE key = ?", [key], |r| r.get(0)).ok()
    }

    fn rev(&self) -> String {
        self.meta("rev").unwrap_or_default()
    }

    /// Outro programa (celular, app em Python) mudou algo desde a última vez.
    pub fn changed_outside(&mut self) -> bool {
        let now = self.rev();
        let changed = now != self.seen;
        self.seen = now;
        changed
    }

    // ------------------------------------------------------------- músicas
    /// (id, caminho, quando entrou na biblioteca)
    pub fn tracks(&self) -> Res<Vec<(String, PathBuf, f64)>> {
        let mut st = self.con.prepare("SELECT id, path, added FROM tracks").map_err(msg)?;
        let get = |r: &rusqlite::Row| {
            Ok((r.get(0)?, PathBuf::from(r.get::<_, String>(1)?), r.get::<_, Option<f64>>(2)?.unwrap_or(0.0)))
        };
        let rows = st.query_map([], get).map_err(msg)?;
        rows.collect::<Result<_, _>>().map_err(msg)
    }

    /// Dá um ID às músicas que o banco ainda não conhece. Devolve os IDs, na ordem recebida.
    pub fn register(&mut self, paths: &[PathBuf]) -> Res<Vec<String>> {
        let mut known: HashMap<String, String> = {
            let mut st = self.con.prepare("SELECT pkey, id FROM tracks").map_err(msg)?;
            let rows = st.query_map([], |r| Ok((r.get(0)?, r.get(1)?))).map_err(msg)?;
            rows.collect::<Result<_, _>>().map_err(msg)?
        };
        let new: Vec<_> = paths.iter().filter(|p| !known.contains_key(&norm(p))).collect();
        if !new.is_empty() {
            let prints: Vec<_> = new.iter().map(|p| fingerprint(p)).collect(); // fora da trava
            let now = seconds();
            let mut added = vec![];
            self.write(|con, rev| {
                for (p, print) in new.iter().zip(&prints) {
                    let (id, key) = (new_id(), norm(p));
                    let (size, fp) = print.clone().unzip();
                    con.execute(
                        "INSERT INTO tracks (id, path, pkey, size, fp, missing, added, rev) \
                         VALUES (?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT (pkey) DO NOTHING",
                        params![id, p.to_string_lossy(), key, size, fp, size.is_none(), now, rev],
                    )?;
                    // outro programa pode ter registrado antes: vale o ID que está no banco
                    let id = con.query_row("SELECT id FROM tracks WHERE pkey = ?", [&key], |r| r.get(0))?;
                    added.push((key, id));
                }
                Ok(true)
            })?;
            known.extend(added);
        }
        Ok(paths.iter().map(|p| known[&norm(p)].clone()).collect())
    }

    /// Arquivos renomeados ou movidos pelo Explorer (relocate_missing no Python): procura nos
    /// arquivos das pastas escolhidas (`files`) e nas pastas das músicas conhecidas, pelo conteúdo e, se não achar, pelo nome, desde que seja único. Precisa
    /// rodar antes de `register`, senão o arquivo renomeado viraria uma música nova.
    /// Devolve (caminho antigo, caminho novo) das que achou.
    pub fn relocate(&mut self, files: &[PathBuf]) -> Res<Vec<(PathBuf, PathBuf)>> {
        struct Row {
            id: String,
            path: PathBuf,
            key: String,
            print: (Option<i64>, Option<String>),
            missing: bool,
        }
        let rows: Vec<Row> = {
            let mut st =
                self.con.prepare("SELECT id, path, pkey, size, fp, missing FROM tracks").map_err(msg)?;
            let rows = st
                .query_map([], |r| {
                    Ok(Row {
                        id: r.get(0)?,
                        path: PathBuf::from(r.get::<_, String>(1)?),
                        key: r.get(2)?,
                        print: (r.get(3)?, r.get(4)?),
                        missing: r.get(5)?,
                    })
                })
                .map_err(msg)?;
            rows.collect::<Result<_, _>>().map_err(msg)?
        };
        // quem apareceu na listagem das pastas existe; só falta perguntar pelos outros
        let listed: HashSet<String> = files.iter().map(|p| norm(p)).collect();
        let (gone, here): (Vec<&Row>, Vec<&Row>) =
            rows.iter().partition(|r| !listed.contains(&r.key) && !r.path.exists());
        let back: Vec<&str> = here.iter().filter(|r| r.missing).map(|r| r.id.as_str()).collect();

        let mut found: Vec<(&str, PathBuf)> = vec![];
        if !gone.is_empty() {
            let known: HashSet<&str> = rows.iter().map(|r| r.key.as_str()).collect();
            let dirs: HashSet<PathBuf> =
                rows.iter().filter_map(|r| r.path.parent().map(Path::to_path_buf)).collect();
            let title = |p: &Path| {
                let stem = p.file_stem().unwrap_or_default().to_string_lossy().into_owned();
                let (_, artist, song) = parse_name(&stem);
                let ext = p.extension().unwrap_or_default().to_string_lossy().to_lowercase();
                (artist.to_lowercase(), song.to_lowercase(), ext)
            };
            let mut seen = HashSet::new();
            let mut by_print: HashMap<(i64, String), Vec<PathBuf>> = HashMap::new();
            let mut by_title: HashMap<_, Vec<PathBuf>> = HashMap::new();
            for p in dirs.iter().flat_map(|d| audio_files(d, false)).chain(files.iter().cloned()) {
                let key = norm(&p);
                if known.contains(key.as_str()) || !seen.insert(key) {
                    continue;
                }
                if let Some(print) = fingerprint(&p) {
                    by_print.entry(print).or_default().push(p.clone());
                }
                by_title.entry(title(&p)).or_default().push(p);
            }
            let mut same: HashMap<_, usize> = HashMap::new(); // quantas sumidas têm cada título
            for r in &gone {
                *same.entry(title(&r.path)).or_default() += 1;
            }
            let mut used = HashSet::new();
            for r in &gone {
                let only = |v: Option<&Vec<PathBuf>>| v.filter(|v| v.len() == 1).map(|v| v[0].clone());
                let print = r.print.0.zip(r.print.1.clone());
                let hit = only(print.and_then(|k| by_print.get(&k))).or_else(|| {
                    let t = title(&r.path);
                    if same[&t] == 1 { only(by_title.get(&t)) } else { None }
                });
                if let Some(p) = hit.filter(|p| used.insert(norm(p))) {
                    found.push((&r.id, p));
                }
            }
        }
        let moved: HashSet<&str> = found.iter().map(|f| f.0).collect();
        let lost: Vec<&str> =
            gone.iter().filter(|r| !r.missing && !moved.contains(r.id.as_str())).map(|r| r.id.as_str()).collect();
        if back.is_empty() && found.is_empty() && lost.is_empty() {
            return Ok(vec![]);
        }
        self.write(|con, rev| {
            for id in &back {
                con.execute("UPDATE tracks SET missing = 0, rev = ? WHERE id = ?", params![rev, id])?;
            }
            for id in &lost {
                con.execute("UPDATE tracks SET missing = 1, rev = ? WHERE id = ?", params![rev, id])?;
            }
            for (id, p) in &found {
                con.execute(
                    "UPDATE OR IGNORE tracks SET path = ?, pkey = ?, missing = 0, rev = ? WHERE id = ?",
                    params![p.to_string_lossy(), norm(p), rev, id],
                )?;
            }
            if !found.is_empty() {
                set_meta(con, "lists_rev", &rev.to_string())?; // os caminhos das listas mudaram
            }
            Ok(true)
        })?;
        let old: HashMap<&str, &PathBuf> = rows.iter().map(|r| (r.id.as_str(), &r.path)).collect();
        Ok(found.into_iter().map(|(id, p)| (old[id].clone(), p)).collect())
    }

    // ------------------------------------------------------------- celular
    pub fn revision(&self) -> i64 {
        self.rev().parse().unwrap_or(0)
    }

    pub fn path_of(&self, id: &str) -> Res<Option<PathBuf>> {
        let p = self.con.query_row("SELECT path FROM tracks WHERE id = ?", [id], |r| r.get::<_, String>(0));
        Ok(p.optional().map_err(msg)?.map(PathBuf::from))
    }

    /// (id, caminho, tamanho, impressão digital, o app procurou e não achou)
    #[allow(clippy::type_complexity)]
    pub fn for_phone(&self) -> Res<Vec<(String, PathBuf, Option<i64>, Option<String>, bool)>> {
        let mut st = self.con.prepare("SELECT id, path, size, fp, missing FROM tracks").map_err(msg)?;
        let get = |r: &rusqlite::Row| Ok((r.get(0)?, PathBuf::from(r.get::<_, String>(1)?), r.get(2)?, r.get(3)?, r.get(4)?));
        let rows = st.query_map([], get).map_err(msg)?;
        rows.collect::<Result<_, _>>().map_err(msg)
    }

    /// IDs apagados de propósito: `kind` é "erased" (músicas) ou "playlist".
    pub fn deleted(&self, kind: &str) -> Res<Vec<String>> {
        let mut st = self.con.prepare("SELECT id FROM deleted WHERE kind = ?").map_err(msg)?;
        let rows = st.query_map([kind], |r| r.get(0)).map_err(msg)?;
        rows.collect::<Result<_, _>>().map_err(msg)
    }

    /// Música com o arquivo no lugar e a mesma impressão digital.
    pub fn find_print(&self, size: i64, hash: &str) -> Res<Option<String>> {
        let mut st = self.con.prepare("SELECT id, path FROM tracks WHERE size = ? AND fp = ? AND missing = 0").map_err(msg)?;
        let rows = st.query_map(params![size, hash], |r| Ok((r.get(0)?, r.get::<_, String>(1)?))).map_err(msg)?;
        let all: Vec<(String, String)> = rows.collect::<Result<_, _>>().map_err(msg)?;
        Ok(all.into_iter().find(|(_, p)| Path::new(p).is_file()).map(|x| x.0))
    }

    /// Outra música do banco já usa este caminho.
    pub fn path_taken(&self, path: &Path, except: &str) -> Res<bool> {
        let mut st = self.con.prepare("SELECT 1 FROM tracks WHERE pkey = ? AND id != ?").map_err(msg)?;
        st.exists([norm(path).as_str(), except]).map_err(msg)
    }

    /// Música que chegou do celular, com o ID que ela tem lá. Se ela já existia aqui (o arquivo tinha
    /// sumido, ou foi apagada e o usuário escolheu manter), volta com o mesmo ID.
    pub fn receive(&mut self, id: &str, path: &Path, size: i64, hash: &str, now: f64) -> Res<()> {
        self.write(|con, rev| {
            con.execute(
                "INSERT INTO tracks (id, path, pkey, size, fp, missing, added, rev) VALUES (?, ?, ?, ?, ?, 0, ?, ?) \
                 ON CONFLICT (id) DO UPDATE SET path = excluded.path, pkey = excluded.pkey, size = excluded.size, \
                 fp = excluded.fp, missing = 0, rev = excluded.rev",
                params![id, path.to_string_lossy(), norm(path), size, hash, now, rev],
            )?;
            con.execute("DELETE FROM deleted WHERE kind = 'erased' AND id = ?", [id])?;
            set_meta(con, "uploads_rev", &rev.to_string())?;
            set_meta(con, "lists_rev", &rev.to_string())?;
            Ok(true)
        })
    }

    /// Aplica as mudanças do celular, na ordem (`apply_changes` no Python): o que entrou lá entra
    /// aqui sem repetir, o que saiu lá sai. A ordem das músicas não muda. Não entra no "Desfazer".
    pub fn apply_changes(&mut self, changes: &[Change]) -> Res<usize> {
        let mut applied = 0;
        self.write(|con, rev| {
            for c in changes.iter().filter(|c| c.list == FAVORITES || crate::phone::is_id(&c.list)) {
                let find = |con: &Connection| snap(con, &c.list);
                let mut now = find(con)?;
                if now.is_none() && c.list == FAVORITES && c.op == "add" {
                    con.execute("INSERT INTO playlists (id, name, kind, pos, rev) VALUES (?, 'Favoritas', 'favorites', -1, ?)", params![c.list, rev])?;
                    now = find(con)?;
                }
                let name = c.name.clone().unwrap_or_default();
                match (c.op.as_str(), now) {
                    ("create", None) if c.list != FAVORITES => {
                        let pos: i64 = con.query_row("SELECT COALESCE(MAX(pos), -1) + 1 FROM playlists", [], |r| r.get(0))?;
                        let name = phone_name(con, &name, &c.list)?.unwrap_or_else(|| "Nova playlist".into());
                        con.execute("INSERT INTO playlists (id, name, kind, pos, rev) VALUES (?, ?, 'playlist', ?, ?)", params![c.list, name, pos, rev])?;
                        con.execute("DELETE FROM deleted WHERE kind = 'playlist' AND id = ?", [&c.list])?;
                    }
                    ("rename", Some(l)) if l.kind == "playlist" => match phone_name(con, &name, &c.list)? {
                        Some(n) if n != l.name => drop(con.execute("UPDATE playlists SET name = ?, rev = ? WHERE id = ?", params![n, rev, c.list])?),
                        _ => continue,
                    },
                    ("delete", Some(l)) if l.kind == "playlist" => delete_list(con, &c.list, rev)?,
                    ("add", Some(l)) => {
                        let mut seen: HashSet<&String> = l.items.iter().collect();
                        let mut st = con.prepare("SELECT 1 FROM tracks WHERE id = ?")?;
                        let mut all = l.items.clone();
                        for t in &c.tracks {
                            if seen.insert(t) && st.exists([t])? {
                                all.push(t.clone());
                            }
                        }
                        if all.len() == l.items.len() {
                            continue;
                        }
                        set_items(con, &c.list, &all, rev)?;
                    }
                    ("remove", Some(l)) => {
                        let left: Vec<String> = l.items.iter().filter(|t| !c.tracks.contains(t)).cloned().collect();
                        if left.len() == l.items.len() {
                            continue;
                        }
                        set_items(con, &c.list, &left, rev)?;
                    }
                    _ => continue, // playlist apagada aqui, ou pedido que não existe
                }
                applied += 1;
            }
            set_meta(con, "lists_rev", &rev.to_string())?;
            Ok(applied > 0)
        })?;
        Ok(applied)
    }

    /// Quantas músicas e playlists mudaram depois da revisão `rev`.
    pub fn changes_since(&self, rev: i64) -> Res<i64> {
        let sql = "SELECT (SELECT count(*) FROM tracks WHERE rev > ?1 AND missing = 0) + \
                   (SELECT count(*) FROM playlists WHERE rev > ?1) + (SELECT count(*) FROM deleted WHERE rev > ?1 AND kind != 'track')";
        self.con.query_row(sql, [rev], |r| r.get(0)).map_err(msg)
    }

    // ----------------------------------------------------------- playlists
    pub fn playlists(&self) -> Res<Vec<Playlist>> {
        let run = || -> rusqlite::Result<Vec<Playlist>> {
            let mut st = self.con.prepare("SELECT id, name, kind FROM playlists ORDER BY pos, name")?;
            let rows = st.query_map([], |r| {
                Ok(Playlist {
                    id: r.get(0)?,
                    name: r.get(1)?,
                    favorites: r.get::<_, String>(2)? == "favorites",
                    tracks: vec![],
                })
            })?;
            let mut lists = rows.collect::<Result<Vec<_>, _>>()?;
            for l in &mut lists {
                l.tracks = items(&self.con, &l.id)?;
            }
            Ok(lists)
        };
        run().map_err(msg)
    }

    pub fn edit(&mut self, edit: Edit) -> Res<Done> {
        use Edit::*;
        let list = match &edit {
            Create { .. } => new_id(),
            Rename { list, .. } | Delete { list } | Add { list, .. } | Remove { list, .. }
            | Move { list, .. } | Order { list, .. } => list.clone(),
        };
        let mut done = Done { list: list.clone(), count: 0 };
        let mut problem = None;
        let mut undo = None;
        self.write(|con, rev| {
            let before = snap(con, &list)?;
            if before.is_none() && !matches!(edit, Create { .. }) {
                if list == FAVORITES && matches!(edit, Add { .. }) {
                    con.execute(
                        "INSERT INTO playlists (id, name, kind, pos, rev) VALUES (?, 'Favoritas', 'favorites', -1, ?)",
                        params![list, rev],
                    )?;
                } else {
                    problem = Some("essa playlist não existe mais".to_string());
                    return Ok(false);
                }
            }
            let is_list = before.as_ref().is_some_and(|b| b.kind == "playlist");
            let have = before.as_ref().map(|b| b.items.clone()).unwrap_or_default();
            let known = |ids: &[String]| -> rusqlite::Result<Vec<String>> {
                let mut st = con.prepare("SELECT 1 FROM tracks WHERE id = ?")?;
                let mut seen = HashSet::new();
                let mut out = vec![];
                for id in ids {
                    if st.exists([id])? && seen.insert(id) {
                        out.push(id.clone());
                    }
                }
                Ok(out)
            };
            let label = match &edit {
                Create { name, tracks } => {
                    let name = match free_name(con, name, "")? {
                        Ok(n) => n,
                        Err(e) => {
                            problem = Some(e);
                            return Ok(false);
                        }
                    };
                    let pos: i64 =
                        con.query_row("SELECT COALESCE(MAX(pos), -1) + 1 FROM playlists", [], |r| r.get(0))?;
                    con.execute(
                        "INSERT INTO playlists (id, name, kind, pos, rev) VALUES (?, ?, 'playlist', ?, ?)",
                        params![list, name, pos, rev],
                    )?;
                    let tracks = known(tracks)?;
                    done.count = tracks.len();
                    set_items(con, &list, &tracks, rev)?;
                    format!("Criar “{name}”")
                }
                Rename { name, .. } if is_list => {
                    match free_name(con, name, &list)? {
                        Ok(n) => con.execute(
                            "UPDATE playlists SET name = ?, rev = ? WHERE id = ?",
                            params![n, rev, list],
                        )?,
                        Err(e) => {
                            problem = Some(e);
                            return Ok(false);
                        }
                    };
                    "Renomear a playlist".into()
                }
                Delete { .. } if is_list => {
                    delete_list(con, &list, rev)?;
                    format!("Excluir “{}”", before.as_ref().unwrap().name)
                }
                Rename { .. } | Delete { .. } => {
                    problem = Some("as Favoritas não podem ser renomeadas nem excluídas".into());
                    return Ok(false);
                }
                Add { tracks, .. } => {
                    let has: HashSet<_> = have.iter().collect();
                    let new: Vec<_> = known(tracks)?.into_iter().filter(|t| !has.contains(t)).collect();
                    done.count = new.len();
                    set_items(con, &list, &[have.clone(), new].concat(), rev)?;
                    "Adicionar músicas".into()
                }
                Remove { tracks, .. } => {
                    let out: HashSet<_> = tracks.iter().collect();
                    let left: Vec<_> = have.iter().filter(|t| !out.contains(t)).cloned().collect();
                    done.count = have.len() - left.len();
                    set_items(con, &list, &left, rev)?;
                    "Tirar músicas".into()
                }
                Move { tracks, before: anchor, .. } => {
                    set_items(con, &list, &moved(&have, tracks, anchor.as_ref()), rev)?;
                    "Mover músicas".into()
                }
                Order { base, tracks, .. } => {
                    set_items(con, &list, &join3(base, tracks, &have), rev)?;
                    "Mudar a ordem".into()
                }
            };
            let after = snap(con, &list)?;
            if after == before {
                return Ok(false);
            }
            set_meta(con, "lists_rev", &rev.to_string())?;
            undo = Some(Undo { list: list.clone(), label, before, after });
            Ok(true)
        })?;
        if let Some(p) = problem {
            return Err(p);
        }
        if let Some(u) = undo {
            self.remember(Step::List(u));
        }
        Ok(done)
    }

    fn remember(&mut self, step: Step) {
        self.undo.push(step);
        if self.undo.len() > UNDO_MAX {
            self.undo.remove(0);
        }
    }

    // ------------------------------------------------------------- arquivos
    /// Renomeia arquivos (a letra e as traduções vão junto). Devolve os que mudaram e, dos outros,
    /// o motivo. Erro = nada mudou.
    pub fn rename(&mut self, moves: Vec<Rename>) -> Res<(Vec<Rename>, Vec<String>)> {
        let (done, failed) = self.rename_files(moves)?;
        if !done.is_empty() {
            self.remember(Step::Names(done.clone()));
        }
        Ok((done, failed))
    }

    pub fn rename_files(&mut self, moves: Vec<Rename>) -> Res<(Vec<Rename>, Vec<String>)> {
        let (mut done, mut failed) = (vec![], vec![]);
        for m in moves {
            match self.rename_one(&m) {
                Ok(()) => done.push(m),
                Err(why) => failed.push(format!("“{}”: {why}", m.from.file_name().unwrap_or_default().to_string_lossy())),
            }
        }
        if done.is_empty() {
            return Ok((done, failed));
        }
        let saved = self.write(|con, rev| {
            for m in &done {
                con.execute(
                    "UPDATE tracks SET path = ?, pkey = ?, missing = 0, rev = ? WHERE id = ?",
                    params![m.to.to_string_lossy(), norm(&m.to), rev, m.id],
                )?;
            }
            set_meta(con, "lists_rev", &rev.to_string())?; // os caminhos das listas mudaram
            Ok(true)
        });
        if let Err(e) = saved {
            for m in done.iter().rev() {
                if let Err(e) = std::fs::rename(&m.to, &m.from) {
                    eprintln!("voltar o nome de {}: {e}", m.to.display());
                }
            }
            return Err(e);
        }
        let pairs: Vec<_> = done.iter().map(|m| (m.from.clone(), m.to.clone())).collect();
        crate::lyrics::follow(&pairs);
        Ok((done, failed))
    }

    fn rename_one(&self, m: &Rename) -> Res<()> {
        let now: Option<String> = self
            .con
            .query_row("SELECT path FROM tracks WHERE id = ?", [&m.id], |r| r.get(0))
            .optional()
            .map_err(msg)?;
        if now.is_none_or(|p| norm(Path::new(&p)) != norm(&m.from)) || !m.from.is_file() {
            return Err("o arquivo não está mais no lugar".into());
        }
        // mudar só maiúsculas dá o mesmo caminho para o Windows
        let other = norm(&m.from) != norm(&m.to);
        let taken = "SELECT 1 FROM tracks WHERE pkey = ? AND id != ?";
        let taken = self.con.prepare(taken).and_then(|mut s| s.exists([&norm(&m.to), &m.id])).map_err(msg)?;
        if taken || (other && m.to.exists()) {
            return Err("já existe uma música com esse nome na pasta".into());
        }
        std::fs::rename(&m.from, &m.to).map_err(|e| format!("não foi possível renomear ({e})"))
    }

    /// Repetidas: `keep` toma o lugar de `gone` nas playlists e favoritas, e `gone` sai do banco e do
    /// celular (como `erase_track` no Python). `files` recebe os caminhos e manda os arquivos para a
    /// Lixeira; se falhar, o banco não muda.
    pub fn replace(&mut self, keep: &str, gone: &[String], files: impl FnOnce(&Path, &[PathBuf]) -> Res<()>) -> Res<()> {
        let path = |id: &str| -> Res<PathBuf> {
            let p: Option<String> =
                self.con.query_row("SELECT path FROM tracks WHERE id = ?", [id], |r| r.get(0)).optional().map_err(msg)?;
            p.map(PathBuf::from).filter(|p| p.is_file()).ok_or_else(|| "o arquivo não está mais no lugar".into())
        };
        let (stays, leaving) = (path(keep)?, gone.iter().map(|id| path(id)).collect::<Res<Vec<_>>>()?);
        if gone.is_empty() || gone.iter().any(|g| g == keep) {
            return Err("escolha qual música fica".into());
        }
        files(&stays, &leaving)?;
        self.remove_tracks(Some(keep), gone)
    }

    /// "Apagar dos dois lados" (`erase_track` no Python): tira do banco, das listas e do celular.
    /// `file` manda cada arquivo que ainda existe para a Lixeira. Devolve os IDs apagados e, dos
    /// outros, o motivo.
    pub fn erase(&mut self, ids: &[String], file: impl Fn(&Path) -> Res<()>) -> Res<(Vec<String>, Vec<String>)> {
        let (mut done, mut failed) = (vec![], vec![]);
        for id in ids {
            let path: Option<String> =
                self.con.query_row("SELECT path FROM tracks WHERE id = ?", [id], |r| r.get(0)).optional().map_err(msg)?;
            let Some(path) = path.map(PathBuf::from) else { continue };
            match if path.is_file() { file(&path) } else { Ok(()) } {
                Ok(()) => done.push(id.clone()),
                Err(why) => failed.push(format!("“{}”: {why}", path.file_name().unwrap_or_default().to_string_lossy())),
            }
        }
        if !done.is_empty() {
            self.remove_tracks(None, &done)?;
        }
        Ok((done, failed))
    }

    /// Tira as músicas do banco e das listas; com `keep`, ela toma o lugar delas.
    fn remove_tracks(&mut self, keep: Option<&str>, gone: &[String]) -> Res<()> {
        self.write(|con, rev| {
            let lists: Vec<String> = {
                let mut st = con.prepare("SELECT DISTINCT playlist_id FROM items")?;
                let rows = st.query_map([], |r| r.get(0))?;
                rows.collect::<Result<_, _>>()?
            };
            for list in lists {
                let have = items(con, &list)?;
                let new = swap(&have, keep, gone);
                if new != have {
                    set_items(con, &list, &new, rev)?;
                }
            }
            for id in gone {
                con.execute("DELETE FROM tracks WHERE id = ?", [id])?;
                con.execute(
                    "INSERT INTO deleted (kind, id, rev) VALUES ('erased', ?, ?) \
                     ON CONFLICT (kind, id) DO UPDATE SET rev = excluded.rev",
                    params![id, rev],
                )?;
            }
            set_meta(con, "uploads_rev", &rev.to_string())?;
            set_meta(con, "lists_rev", &rev.to_string())?;
            Ok(true)
        })?;
        // desfazer uma mudança antiga não pode trazer de volta uma música que não existe mais
        for step in &mut self.undo {
            match step {
                Step::List(u) => {
                    for s in [&mut u.before, &mut u.after].into_iter().flatten() {
                        s.items = swap(&s.items, keep, gone);
                    }
                }
                Step::Names(m) => m.retain(|m| !gone.contains(&m.id)),
            }
        }
        self.undo.retain(|s| !matches!(s, Step::Names(m) if m.is_empty()));
        Ok(())
    }

    /// Desfaz a última mudança. Se a lista mudou por fora depois dela (pelo celular), só o que
    /// foi feito aqui volta atrás. Devolve o que foi desfeito.
    pub fn undo(&mut self) -> Res<Option<Undone>> {
        let u = match self.undo.pop() {
            None => return Ok(None),
            Some(Step::List(u)) => u,
            Some(Step::Names(moves)) => {
                let back = moves.iter().rev().map(|m| Rename { id: m.id.clone(), from: m.to.clone(), to: m.from.clone() });
                let (files, failed) = match self.rename_files(back.collect()) {
                    Ok(r) => r,
                    Err(e) => {
                        self.undo.push(Step::Names(moves)); // dá para tentar de novo
                        return Err(e);
                    }
                };
                return match failed.into_iter().next() {
                    Some(why) if files.is_empty() => Err(format!("não foi possível voltar o nome de {why}")),
                    _ => Ok(Some(Undone { label: "Corrigir nomes".into(), files })),
                };
            }
        };
        let saved = self.write(|con, rev| {
            let now = snap(con, &u.list)?;
            match (&u.before, now) {
                (None, Some(_)) => delete_list(con, &u.list, rev)?,
                (Some(b), None) if u.after.is_none() => {
                    let name = match free_name(con, &b.name, &u.list)? {
                        Ok(n) => n,
                        Err(_) => format!("{} (2)", b.name),
                    };
                    con.execute(
                        "INSERT INTO playlists (id, name, kind, pos, rev) VALUES (?, ?, ?, ?, ?)",
                        params![u.list, name, b.kind, b.pos, rev],
                    )?;
                    con.execute("DELETE FROM deleted WHERE kind = 'playlist' AND id = ?", [&u.list])?;
                    set_items(con, &u.list, &b.items, rev)?;
                }
                (Some(b), Some(now)) => {
                    let after = u.after.as_ref().unwrap_or(&now);
                    if now.name == after.name && b.name != after.name {
                        if let Ok(n) = free_name(con, &b.name, &u.list)? {
                            con.execute("UPDATE playlists SET name = ? WHERE id = ?", params![n, u.list])?;
                        }
                    }
                    set_items(con, &u.list, &join3(&after.items, &b.items, &now.items), rev)?;
                }
                _ => return Ok(false), // apagada por fora: não há o que desfazer
            }
            set_meta(con, "lists_rev", &rev.to_string())?;
            Ok(true)
        });
        if let Err(e) = saved {
            self.undo.push(Step::List(u)); // dá para tentar de novo
            return Err(e);
        }
        Ok(Some(Undone { label: u.label, files: vec![] }))
    }

    /// Sessão do PC, no formato do app em Python: o celular oferece "continuar de onde parou no
    /// PC". Não aumenta a revisão, porque muda o tempo todo enquanto toca.
    pub fn save_session(&mut self, mut s: serde_json::Value) -> Res<()> {
        let text = s.to_string();
        if text == self.session {
            return Ok(());
        }
        s["updated"] = (seconds() as i64).into();
        set_meta(&self.con, "session_pc", &s.to_string()).map_err(msg)?;
        self.session = text;
        Ok(())
    }

    /// Transação com a próxima revisão. `f` devolve false para desfazer tudo sem gravar.
    fn write(&mut self, f: impl FnOnce(&Connection, i64) -> rusqlite::Result<bool>) -> Res<()> {
        let outside = self.rev() != self.seen;
        let tx = self.con.transaction_with_behavior(TransactionBehavior::Immediate).map_err(msg)?;
        let old: Option<String> =
            tx.query_row("SELECT value FROM meta WHERE key = 'rev'", [], |r| r.get(0)).optional().map_err(msg)?;
        let rev = old.and_then(|v| v.parse::<i64>().ok()).unwrap_or(0) + 1;
        set_meta(&tx, "rev", &rev.to_string()).map_err(msg)?;
        if !f(&tx, rev).map_err(msg)? {
            return tx.rollback().map_err(msg);
        }
        tx.commit().map_err(msg)?;
        if !outside {
            self.seen = rev.to_string(); // senão, changed_outside ainda precisa avisar
        }
        Ok(())
    }
}

fn set_meta(con: &Connection, key: &str, value: &str) -> rusqlite::Result<()> {
    con.execute(
        "INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value",
        [key, value],
    )?;
    Ok(())
}

fn items(con: &Connection, list: &str) -> rusqlite::Result<Vec<String>> {
    let mut st = con.prepare_cached("SELECT track_id FROM items WHERE playlist_id = ? ORDER BY pos")?;
    let rows = st.query_map([list], |r| r.get(0))?;
    rows.collect()
}

fn set_items(con: &Connection, list: &str, ids: &[String], rev: i64) -> rusqlite::Result<()> {
    con.execute("DELETE FROM items WHERE playlist_id = ?", [list])?;
    let mut st = con.prepare_cached("INSERT INTO items (playlist_id, pos, track_id) VALUES (?, ?, ?)")?;
    for (i, id) in ids.iter().enumerate() {
        st.execute(params![list, i as i64, id])?;
    }
    con.execute("UPDATE playlists SET rev = ? WHERE id = ?", params![rev, list])?;
    Ok(())
}

fn delete_list(con: &Connection, list: &str, rev: i64) -> rusqlite::Result<()> {
    con.execute("DELETE FROM playlists WHERE id = ?", [list])?; // os itens vão junto (CASCADE)
    con.execute(
        "INSERT INTO deleted (kind, id, rev) VALUES ('playlist', ?, ?) \
         ON CONFLICT (kind, id) DO UPDATE SET rev = excluded.rev",
        params![list, rev],
    )?;
    Ok(())
}

fn snap(con: &Connection, list: &str) -> rusqlite::Result<Option<Snap>> {
    let row = con
        .query_row("SELECT name, kind, pos FROM playlists WHERE id = ?", [list], |r| {
            Ok(Snap { name: r.get(0)?, kind: r.get(1)?, pos: r.get(2)?, items: vec![] })
        })
        .optional()?;
    row.map(|mut s| {
        s.items = items(con, list)?;
        Ok(s)
    })
    .transpose()
}

/// Nome limpo e ainda livre (o app em Python acha as playlists pelo nome), ou o motivo da recusa.
fn free_name(con: &Connection, name: &str, except: &str) -> rusqlite::Result<Res<String>> {
    let clean: String = name.chars().map(|c| if c.is_control() { ' ' } else { c }).collect();
    let clean = clean.split_whitespace().collect::<Vec<_>>().join(" ");
    let clean: String = clean.chars().take(NAME_MAX).collect();
    if clean.is_empty() || clean.starts_with("__") {
        return Ok(Err("escolha outro nome".into()));
    }
    let taken = con
        .prepare("SELECT 1 FROM playlists WHERE kind = 'playlist' AND name = ? AND id != ?")?
        .exists([clean.as_str(), except])?;
    Ok(if taken { Err("já existe uma playlist com esse nome".into()) } else { Ok(clean) })
}

/// `keep` no lugar da primeira de `gone`; se já estava na lista (ou sem `keep`), elas só saem.
fn swap(have: &[String], keep: Option<&str>, gone: &[String]) -> Vec<String> {
    let mut there = keep.is_none_or(|k| have.iter().any(|t| t == k));
    let mut out = vec![];
    for t in have {
        if !gone.contains(t) {
            out.push(t.clone());
        } else if !std::mem::replace(&mut there, true) {
            out.extend(keep.map(String::from));
        }
    }
    out
}

/// Nome vindo do celular, limpo; se já houver uma playlist com ele, ganha "(celular)".
fn phone_name(con: &Connection, name: &str, id: &str) -> rusqlite::Result<Option<String>> {
    if let Ok(n) = free_name(con, name, id)? {
        return Ok(Some(n));
    }
    for extra in std::iter::once(" (celular)".to_string()).chain((2..100).map(|n| format!(" (celular {n})"))) {
        if name.trim().is_empty() || name.trim().starts_with("__") {
            break;
        }
        let short: String = name.trim().chars().take(NAME_MAX - extra.len()).collect();
        if let Ok(n) = free_name(con, &(short + &extra), id)? {
            return Ok(Some(n));
        }
    }
    Ok(None)
}

fn moved(have: &[String], tracks: &[String], before: Option<&String>) -> Vec<String> {
    let set: HashSet<_> = tracks.iter().collect();
    let has: HashSet<_> = have.iter().collect();
    let mut out: Vec<String> = have.iter().filter(|t| !set.contains(t)).cloned().collect();
    let at = before.and_then(|b| out.iter().position(|t| t == b)).unwrap_or(out.len());
    out.splice(at..at, tracks.iter().filter(|t| has.contains(t)).cloned());
    out
}

/// Junta uma lista mudada dos dois lados (`_join3` no Python): o que um lado tirou sai, o que um
/// lado pôs entra. Se só um mudou, vale ele inteiro; se os dois, a ordem é a de `theirs`.
fn join3(base: &[String], mine: &[String], theirs: &[String]) -> Vec<String> {
    if mine == base {
        return theirs.to_vec();
    }
    if theirs == base {
        return mine.to_vec();
    }
    let (b, m): (HashSet<_>, HashSet<_>) = (base.iter().collect(), mine.iter().collect());
    let mut out: Vec<String> =
        theirs.iter().filter(|t| !b.contains(t) || m.contains(t)).cloned().collect();
    let mut have: HashSet<String> = out.iter().cloned().collect();
    out.extend(mine.iter().filter(|t| !b.contains(t) && have.insert((*t).clone())).cloned());
    out
}

/// Músicas da pasta e, com `sub`, das que estão dentro dela (menos as ocultas e as do sistema).
pub fn audio_files(dir: &Path, sub: bool) -> Vec<PathBuf> {
    let mut out = vec![];
    let mut todo = vec![(dir.to_path_buf(), 0)];
    while let Some((dir, depth)) = todo.pop() {
        for e in std::fs::read_dir(dir).into_iter().flatten().flatten() {
            let name = e.file_name().to_string_lossy().into_owned();
            // o tipo não segue atalhos de pasta, então não há risco de andar em círculos
            if e.file_type().is_ok_and(|t| t.is_dir()) {
                if sub && depth < 12 && !name.starts_with(['.', '$']) && name != "System Volume Information" {
                    todo.push((e.path(), depth + 1));
                }
            } else if is_audio(&e.path()) && !name.starts_with(".tmp_") {
                out.push(e.path());
            }
        }
    }
    out
}

/// (tamanho, sha1 de 16 KB do meio do arquivo), igual à do Python e do celular.
pub fn fingerprint(path: &Path) -> Option<(i64, String)> {
    let mut f = std::fs::File::open(path).ok()?;
    let size = f.metadata().ok()?.len();
    f.seek(SeekFrom::Start((size / 2).saturating_sub(FP_BYTES / 2))).ok()?;
    let mut data = Vec::new();
    f.take(FP_BYTES).read_to_end(&mut data).ok()?;
    Some((size as i64, hex(&Sha1::digest(&data))))
}

fn hex(b: &[u8]) -> String {
    b.iter().map(|b| format!("{b:02x}")).collect()
}
pub fn new_id() -> String {
    hex(&rand::random::<[u8; 8]>())
}
pub fn seconds() -> f64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0.0, |d| d.as_secs_f64())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ids(s: &str) -> Vec<String> {
        s.chars().map(String::from).collect()
    }

    /// Banco com o esquema do Python, 6 músicas (a-f) e a playlist p1 = abcde.
    fn db(name: &str) -> (Db, PathBuf) {
        let dir = std::env::temp_dir().join(format!("s2-db-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("biblioteca.db");
        let con = Connection::open(&path).unwrap();
        con.execute_batch(include_str!("../tests/esquema.sql")).unwrap();
        for id in ids("abcdef") {
            con.execute("INSERT INTO tracks (id, path, pkey) VALUES (?1, ?1, ?1)", [id]).unwrap();
        }
        con.execute("INSERT INTO playlists VALUES ('p1','Rap','playlist',0,0)", []).unwrap();
        set_items(&con, "p1", &ids("abcde"), 0).unwrap();
        (Db::open(&path).unwrap(), dir)
    }
    fn list(d: &Db, id: &str) -> String {
        items(&d.con, id).unwrap().concat()
    }
    fn s(x: &str) -> String {
        x.into()
    }

    #[test]
    fn mover_adicionar_tirar_e_desfazer() {
        let (mut d, _) = db("mover");
        let mv = |t, b: Option<&str>| Edit::Move { list: s("p1"), tracks: ids(t), before: b.map(s) };
        d.edit(mv("bd", Some("a"))).unwrap();
        assert_eq!(list(&d, "p1"), "bdace");
        d.edit(mv("d", None)).unwrap();
        assert_eq!(list(&d, "p1"), "baced");
        d.edit(mv("bz", Some("c"))).unwrap();
        assert_eq!(list(&d, "p1"), "abced", "música que não está na lista é ignorada");
        let r = d.edit(Edit::Add { list: s("p1"), tracks: ids("afzf") }).unwrap();
        assert_eq!((r.count, list(&d, "p1").as_str()), (1, "abcedf"));
        let r = d.edit(Edit::Remove { list: s("p1"), tracks: ids("ae") }).unwrap();
        assert_eq!((r.count, list(&d, "p1").as_str()), (2, "bcdf"));
        for want in ["abcedf", "abced", "baced", "bdace", "abcde"] {
            assert!(d.undo().unwrap().is_some());
            assert_eq!(list(&d, "p1"), want);
        }
        assert_eq!(d.undo().unwrap(), None);
    }

    #[test]
    fn sem_mudanca_nao_mexe_na_revisao() {
        let (mut d, _) = db("rev");
        let rev = d.rev();
        d.edit(Edit::Add { list: s("p1"), tracks: ids("ab") }).unwrap();
        d.edit(Edit::Move { list: s("p1"), tracks: ids("a"), before: Some(s("b")) }).unwrap();
        assert_eq!(d.rev(), rev);
        assert_eq!(d.undo().unwrap(), None);
    }

    #[test]
    fn criar_renomear_excluir_e_desfazer() {
        let (mut d, _) = db("criar");
        let new = d.edit(Edit::Create { name: s("  Noite \n 2 "), tracks: ids("ca") }).unwrap();
        assert_eq!((new.count, list(&d, &new.list).as_str()), (2, "ca"));
        for bad in ["Rap", "  ", "__x"] {
            assert!(d.edit(Edit::Create { name: s(bad), tracks: vec![] }).is_err(), "{bad}");
        }
        assert!(d.edit(Edit::Rename { list: new.list.clone(), name: s("Rap") }).is_err());
        d.edit(Edit::Rename { list: s("p1"), name: s("Trap") }).unwrap();
        d.edit(Edit::Delete { list: s("p1") }).unwrap();
        assert_eq!(d.playlists().unwrap().len(), 1);
        d.undo().unwrap();
        let p = d.playlists().unwrap();
        assert_eq!((p[0].id.as_str(), p[0].name.as_str(), p[0].tracks.concat().as_str()), ("p1", "Trap", "abcde"));
        let gone: i64 = d.con.query_row("SELECT count(*) FROM deleted", [], |r| r.get(0)).unwrap();
        assert_eq!(gone, 0, "voltou: o celular não pode apagar");
        d.undo().unwrap();
        assert_eq!(d.playlists().unwrap()[0].name, "Rap");
        d.undo().unwrap();
        assert_eq!(d.playlists().unwrap().len(), 1, "desfazer a criação");
    }

    #[test]
    fn favoritas_criadas_na_hora_e_protegidas() {
        let (mut d, _) = db("fav");
        d.edit(Edit::Add { list: s(FAVORITES), tracks: ids("c") }).unwrap();
        assert!(d.playlists().unwrap()[0].favorites);
        assert!(d.edit(Edit::Delete { list: s(FAVORITES) }).is_err());
        assert!(d.edit(Edit::Rename { list: s(FAVORITES), name: s("x") }).is_err());
        assert!(d.edit(Edit::Add { list: s("nada"), tracks: ids("c") }).is_err());
    }

    #[test]
    fn desfazer_preserva_o_que_o_celular_fez_depois() {
        let (mut d, dir) = db("celular");
        d.edit(Edit::Remove { list: s("p1"), tracks: ids("b") }).unwrap();
        assert!(!d.changed_outside(), "a própria gravação não é de fora");
        let mut phone = Db::open(&dir.join("biblioteca.db")).unwrap();
        phone.edit(Edit::Add { list: s("p1"), tracks: ids("f") }).unwrap();
        phone.edit(Edit::Remove { list: s("p1"), tracks: ids("e") }).unwrap();
        assert!(d.changed_outside());
        d.undo().unwrap();
        assert_eq!(list(&d, "p1"), "acdfb");
        phone.edit(Edit::Remove { list: s("p1"), tracks: ids("a") }).unwrap();
        d.edit(Edit::Order { list: s("p1"), base: ids("acdfb"), tracks: ids("bfdca") }).unwrap();
        assert_eq!(list(&d, "p1"), "cdfb", "ordem de quem gravou antes, sem trazer de volta o que saiu");
        assert!(d.changed_outside(), "gravar não esconde a mudança de fora");
    }

    #[test]
    fn arquivo_renomeado_continua_a_mesma_musica() {
        let (mut d, dir) = db("mudou");
        d.con.execute_batch("DELETE FROM items; DELETE FROM tracks;").unwrap();
        let f = |n: &str| dir.join(n);
        for (n, c) in [("0001 - A - Um.mp3", "um"), ("0002 - A - Dois.mp3", "dois"), ("0003 - A - Tres.mp3", "tres")] {
            std::fs::write(f(n), c).unwrap();
        }
        let id = d.register(&audio_files(&dir, false)).unwrap();
        assert_eq!(d.register(&audio_files(&dir, false)).unwrap(), id, "registrar de novo mantém os IDs");
        std::fs::rename(f("0001 - A - Um.mp3"), f("Outro nome.mp3")).unwrap(); // pelo conteúdo
        std::fs::remove_file(f("0002 - A - Dois.mp3")).unwrap(); // pelo nome (conteúdo novo)
        std::fs::write(f("0009 - A - Dois.mp3"), "outro conteudo").unwrap();
        std::fs::remove_file(f("0003 - A - Tres.mp3")).unwrap(); // sumiu
        assert_eq!(d.relocate(&[]).unwrap().len(), 2);
        let mut now: Vec<_> = d.tracks().unwrap().into_iter().map(|(i, p, _)| (p.file_name().unwrap().to_owned(), i)).collect();
        now.sort();
        assert_eq!(now.iter().map(|x| x.0.to_str().unwrap()).collect::<Vec<_>>(),
            ["0003 - A - Tres.mp3", "0009 - A - Dois.mp3", "Outro nome.mp3"]);
        assert_eq!([&now[2].1, &now[1].1, &now[0].1], [&id[0], &id[1], &id[2]]);
        let miss = |d: &Db| d.con.query_row("SELECT count(*) FROM tracks WHERE missing", [], |r| r.get::<_, i64>(0)).unwrap();
        assert_eq!(miss(&d), 1);
        std::fs::write(f("0003 - A - Tres.mp3"), "tres").unwrap();
        d.relocate(&[]).unwrap();
        assert_eq!(miss(&d), 0, "o arquivo voltou");
    }

    #[test]
    fn renomear_e_desfazer() {
        let (mut d, dir) = db("nomes");
        d.con.execute_batch("DELETE FROM items; DELETE FROM tracks;").unwrap();
        let f = |n: &str| dir.join(n);
        for n in ["1 - a - Um.mp3", "1 - a - Um.lrc", "2 - A - Dois.mp3", "3 - A - Tres.mp3"] {
            std::fs::write(f(n), n).unwrap();
        }
        let files = ["1 - a - Um.mp3", "2 - A - Dois.mp3", "3 - A - Tres.mp3"].map(f);
        let id = d.register(&files).unwrap();
        let mv = |i: usize, to: &str| Rename { id: id[i].clone(), from: files[i].clone(), to: f(to) };
        let real = || {
            let mut n: Vec<_> = audio_files(&dir, false).iter().map(|p| p.file_name().unwrap().to_string_lossy().into_owned()).collect();
            n.sort();
            n.join("|")
        };
        // só maiúsculas; nome novo; nome que já existe
        let (done, failed) = d.rename(vec![mv(0, "1 - A - Um.mp3"), mv(1, "2 - A - Dois!.mp3"), mv(2, "2 - A - Dois!.mp3")]).unwrap();
        assert_eq!((done.len(), failed.len()), (2, 1));
        assert_eq!(real(), "1 - A - Um.mp3|2 - A - Dois!.mp3|3 - A - Tres.mp3");
        assert_eq!(d.register(&audio_files(&dir, false)).unwrap().len(), 3);
        assert_eq!(d.tracks().unwrap().len(), 3, "continuam as mesmas músicas");
        assert!(d.relocate(&[]).unwrap().is_empty() && !d.changed_outside());
        assert_eq!(d.undo().unwrap().unwrap().files.len(), 2);
        assert_eq!(real(), "1 - a - Um.mp3|2 - A - Dois.mp3|3 - A - Tres.mp3");
        // a letra vai e volta
        d.rename(vec![mv(0, "1 - A - Novo.mp3")]).unwrap();
        assert!(f("1 - A - Novo.lrc").exists() && !f("1 - a - Um.lrc").exists());
        std::fs::remove_file(f("1 - A - Novo.mp3")).unwrap();
        assert!(d.undo().is_err(), "o arquivo sumiu");
        assert_eq!(d.undo().unwrap(), None, "e não trava o desfazer");
    }

    #[test]
    fn repetida_sai_e_a_outra_toma_o_lugar() {
        let (mut d, dir) = db("troca");
        for id in ids("abcdef") {
            std::fs::write(dir.join(&id), &id).unwrap();
            let p = dir.join(&id).to_string_lossy().into_owned();
            d.con.execute("UPDATE tracks SET path = ?, pkey = ? WHERE id = ?", [&p, &p, &id]).unwrap();
        }
        d.edit(Edit::Add { list: s(FAVORITES), tracks: ids("cf") }).unwrap();
        d.edit(Edit::Remove { list: s("p1"), tracks: ids("b") }).unwrap(); // p1 = acde
        assert!(d.replace("f", &ids("c"), |_, _| Err("não deu".into())).is_err());
        assert_eq!((list(&d, "p1"), list(&d, FAVORITES)), (s("acde"), s("cf")), "falhou: nada muda");
        assert!(d.replace("f", &ids("f"), |_, _| panic!()).is_err());
        d.replace("f", &ids("ce"), |k, g| {
            assert_eq!((k.to_path_buf(), g.len()), (dir.join("f"), 2));
            Ok(())
        })
        .unwrap();
        assert_eq!((list(&d, "p1"), list(&d, FAVORITES)), (s("afd"), s("f")));
        let erased: i64 = d.con.query_row("SELECT count(*) FROM deleted WHERE kind = 'erased'", [], |r| r.get(0)).unwrap();
        assert_eq!((erased, d.meta("uploads_rev")), (2, d.meta("rev")), "o celular apaga também");
        d.undo().unwrap();
        assert_eq!(list(&d, "p1"), "abfd", "desfazer não traz de volta a que saiu");
        d.undo().unwrap();
    }

    #[test]
    fn apagar_dos_dois_lados() {
        let (mut d, dir) = db("apagar");
        for id in ids("ab") {
            std::fs::write(dir.join(&id), &id).unwrap();
            let p = dir.join(&id).to_string_lossy().into_owned();
            d.con.execute("UPDATE tracks SET path = ?, pkey = ? WHERE id = ?", [&p, &p, &id]).unwrap();
        }
        d.edit(Edit::Remove { list: s("p1"), tracks: ids("ac") }).unwrap(); // p1 = bde
        // a: falha; b: apaga; e: o arquivo já não existe; z: desconhecida
        let file = |p: &Path| if p.ends_with("a") { Err("em uso".into()) } else { Ok(()) };
        let (done, failed) = d.erase(&ids("abez"), file).unwrap();
        assert_eq!((done, failed.len(), list(&d, "p1")), (ids("be"), 1, s("d")));
        let erased: i64 = d.con.query_row("SELECT count(*) FROM deleted WHERE kind = 'erased'", [], |r| r.get(0)).unwrap();
        assert_eq!((erased, d.tracks().unwrap().len()), (2, 4));
        d.undo().unwrap();
        assert_eq!(list(&d, "p1"), "acd", "desfazer uma mudança antiga não traz as apagadas");
    }

    #[test]
    fn backup_do_dia_e_versao_desconhecida() {
        let (d, dir) = db("backup");
        let b = dir.join("backup");
        std::fs::create_dir_all(&b).unwrap();
        for i in 1..=9 {
            std::fs::write(b.join(format!("biblioteca-2020-01-0{i}.db")), "x").unwrap();
        }
        d.backup(&b).unwrap();
        assert_eq!(std::fs::read_dir(&b).unwrap().count(), 7);
        d.con.execute("UPDATE meta SET value = '2' WHERE key = 'schema'", []).unwrap();
        assert!(Db::open(&dir.join("biblioteca.db")).is_err());
    }
}
