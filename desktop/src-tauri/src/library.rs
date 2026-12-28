//! A biblioteca em memória: o que a interface mostra e o player toca.
use crate::db::{audio_files, Db, Res};
use crate::track::Track;
use serde::Serialize;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};

#[derive(Clone, Debug, Serialize)]
pub struct Playlist {
    pub id: String,
    pub name: String,
    pub favorites: bool,
    pub tracks: Vec<String>,
}

/// Pastas das músicas, escolhidas nas Configurações.
#[derive(Clone, Default)]
pub struct Folders {
    pub list: Vec<PathBuf>,
    /// inclui as pastas dentro delas
    pub sub: bool,
}

fn plain(dir: &Path) -> String {
    crate::track::norm(dir).trim_end_matches('\\').to_string()
}

impl Folders {
    /// Qual das pastas contém este arquivo.
    pub fn of(&self, file: &Path) -> Option<&PathBuf> {
        self.list.iter().find(|f| self.holds(f, file.parent().unwrap_or(file)))
    }
    fn holds(&self, folder: &Path, dir: &Path) -> bool {
        let (f, d) = (plain(folder), plain(dir));
        f == d || (self.sub && d.starts_with(&(f + "\\")))
    }
    /// A pasta já está coberta por outra da lista.
    pub fn has(&self, dir: &Path) -> Option<&PathBuf> {
        self.list.iter().find(|f| self.holds(f, dir))
    }

    fn files(&self) -> Vec<PathBuf> {
        let mut seen = HashSet::new();
        let all = self.list.iter().flat_map(|f| audio_files(f, self.sub));
        all.filter(|p| seen.insert(crate::track::norm(p))).collect()
    }

    /// Primeira vez: a pasta do app em Python e as das músicas que já estão no banco, para nada
    /// sumir de "Todas as músicas".
    pub fn first(db: &Db) -> Res<Folders> {
        let mut out = Folders { list: vec![], sub: true };
        let main = db.meta("folder").filter(|f| !f.is_empty()).map(PathBuf::from);
        let mut known: HashMap<PathBuf, usize> = HashMap::new();
        for (_, path, _) in db.tracks()? {
            if let Some(dir) = path.parent() {
                *known.entry(dir.into()).or_default() += 1;
            }
        }
        // uma pasta que não existe mais, com uma música só, é resto antigo
        let mut dirs: Vec<PathBuf> = known.into_iter().filter(|(d, n)| *n > 1 || d.is_dir()).map(|x| x.0).collect();
        dirs.sort_by_key(|d| plain(d)); // a de fora vem antes das que estão dentro dela
        for dir in main.into_iter().chain(dirs) {
            if out.has(&dir).is_none() {
                out.list.push(dir);
            }
        }
        Ok(out)
    }
}

#[derive(Default)]
pub struct Library {
    /// a primeira das pastas, para abrir as janelas de escolher arquivo
    pub folder: String,
    pub tracks: HashMap<String, Track>,
    /// "Todas as músicas": as das pastas escolhidas, as adicionadas por último primeiro
    pub order: Vec<String>,
    pub playlists: Vec<Playlist>,
}

/// Pasta de dados: <perfil>/.organizador_musicas (a mesma do app em Python).
pub fn data_dir() -> PathBuf {
    let home = std::env::var_os("USERPROFILE").map(PathBuf::from).unwrap_or_default();
    home.join(".organizador_musicas")
}

impl Library {
    /// Lê as pastas e o banco. Com `writable`, antes reconhece arquivos renomeados por fora e dá um
    /// ID às músicas novas. `old`: aproveita durações e capas já lidas.
    pub fn read(db: &mut Db, folders: &Folders, writable: bool, old: Option<&Library>) -> Res<Library> {
        let mut listed = HashSet::new();
        if writable {
            let files = folders.files();
            listed = files.iter().map(|p| crate::track::norm(p)).collect();
            let moved = db.relocate(&files)?;
            crate::lyrics::follow(&moved); // a letra e a tradução vão junto
            db.register(&files)?;
        }
        let folder = folders.list.first().map(|f| f.to_string_lossy().into_owned()).unwrap_or_default();
        let mut lib = Library { folder, ..Default::default() };
        let mut added = HashMap::new();
        let mut art = db.album_art().unwrap_or_default();
        let mut album = db.album_songs().unwrap_or_default();
        let mut loudness = db.loudness().unwrap_or_default(); // sem a tabela: nada medido
        for (id, path, when) in db.tracks()? {
            let here = listed.contains(&crate::track::norm(&path)) || path.is_file();
            let mut t = Track::known(id.clone(), path, !here);
            t.loudness = loudness.remove(&id);
            t.art = art.remove(&id);
            t.album = album.remove(&id);
            if let Some(o) = old.and_then(|l| l.tracks.get(&id)).filter(|o| o.path == t.path && o.scanned) {
                (t.duration, t.cover, t.scanned) = (o.duration, o.cover, !t.missing);
                t.tags.clone_from(&o.tags);
            }
            added.insert(id.clone(), when);
            lib.tracks.insert(id, t);
        }
        let tracks = &lib.tracks;
        let mut order: Vec<String> =
            tracks.values().filter(|t| !t.missing && folders.of(&t.path).is_some()).map(|t| t.id.clone()).collect();
        // as que entraram juntas (no mesmo minuto) ficam por pasta e pelo número do arquivo
        order.sort_by_cached_key(|id| {
            let t = &tracks[id];
            let folder = t.path.parent().map(crate::track::norm);
            (std::cmp::Reverse((added[id] / 60.0) as i64), folder, t.order_key())
        });
        lib.order = order;
        lib.playlists = db.playlists()?;
        Ok(lib)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pastas_e_subpastas() {
        let base = std::env::temp_dir().join(format!("s2-pastas-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        for d in ["a/dentro/mais", "ab", "a/.oculta"] {
            std::fs::create_dir_all(base.join(d)).unwrap();
        }
        for f in ["a/1.mp3", "a/dentro/2.mp3", "a/dentro/mais/3.flac", "a/.oculta/4.mp3", "a/capa.jpg", "ab/5.mp3"] {
            std::fs::write(base.join(f), b"x").unwrap();
        }
        let names = |f: &Folders| {
            let mut n: Vec<_> = f.files().iter().map(|p| p.file_name().unwrap().to_string_lossy().into_owned()).collect();
            n.sort();
            n.join(" ")
        };
        let mut f = Folders { list: vec![base.join("a"), base.join("a/dentro")], sub: false };
        assert_eq!(names(&f), "1.mp3 2.mp3");
        assert!(f.of(&base.join("a/dentro/mais/3.flac")).is_none());
        f.sub = true;
        assert_eq!(names(&f), "1.mp3 2.mp3 3.flac", "sem repetir a que está nas duas");
        assert_eq!(f.of(&base.join("A/DENTRO/mais/3.flac")), Some(&base.join("a")));
        assert!(f.of(&base.join("ab/5.mp3")).is_none(), "“ab” não está dentro de “a”");
        assert!(Folders { list: vec!["D:\\".into()], sub: true }.of(Path::new("D:\\x\\y.mp3")).is_some());
        std::fs::remove_dir_all(base).unwrap();
    }
}
