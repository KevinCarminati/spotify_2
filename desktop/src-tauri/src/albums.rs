//! Álbuns: os que o usuário definiu, guardados no banco do app, e os que já vêm escritos nos
//! arquivos. Nada é gravado nas músicas.
use crate::covers::Tags;
use crate::db::{new_id, Db, Res};
use crate::finder::Found;
use crate::library::Library;
use rusqlite::{params, Connection, OptionalExtension, TransactionBehavior};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use unicode_normalization::UnicodeNormalization;

const NAME_MAX: usize = 200;

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Item {
    pub id: String,
    /// número da faixa
    pub n: Option<u32>,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Album {
    /// "file:…" = só está escrito nos arquivos
    pub id: String,
    pub name: String,
    pub artist: String,
    pub year: Option<u32>,
    /// definido ou corrigido pelo usuário: a busca não mexe
    pub hand: bool,
    /// tem algo que veio da internet
    pub web: bool,
    /// capa guardada pelo app (`artwork.rs`)
    pub art: Option<String>,
    pub songs: Vec<Item>,
}

/// O que veio da janela "Definir álbum".
#[derive(Debug, Deserialize)]
pub struct Edit {
    /// álbum que está sendo corrigido
    pub id: Option<String>,
    pub songs: Vec<Item>,
    pub name: String,
    pub artist: String,
    pub year: Option<u32>,
    pub art: Art,
}
#[derive(Debug, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Art {
    Keep,
    Remove,
    Use(String),
}

/// Compara nomes sem diferença de maiúsculas, acentos e pontuação.
pub fn key(s: &str) -> String {
    let low = s.to_lowercase();
    let k: String = low.nfkd().filter(|c| c.is_alphanumeric()).collect();
    if k.is_empty() { low.trim().into() } else { k } // "¥$"
}
fn same(a: (&str, &str), b: (&str, &str)) -> bool {
    key(a.0) == key(b.0) && key(a.1) == key(b.1)
}
fn text(e: rusqlite::Error) -> String {
    format!("não foi possível gravar o álbum ({e})")
}

impl Db {
    /// Como as do histórico: só depois da cópia de segurança, e o app em Python as ignora.
    /// `album_id` vazio = o usuário tirou a música do álbum que está escrito no arquivo.
    /// `art` vazio = o usuário tirou a capa; NULL = nunca teve.
    pub fn open_albums(&mut self) -> Res<()> {
        self.con
            .execute_batch(
                "CREATE TABLE IF NOT EXISTS albums (id TEXT PRIMARY KEY, name TEXT NOT NULL, artist TEXT NOT NULL, \
                 year INTEGER, hand INTEGER NOT NULL, art TEXT); \
                 CREATE TABLE IF NOT EXISTS album_tracks (track_id TEXT PRIMARY KEY, album_id TEXT NOT NULL, n INTEGER); \
                 CREATE INDEX IF NOT EXISTS album_tracks_album ON album_tracks (album_id);",
            )
            .map_err(text)?;
        // o que veio da internet, para "Esquecer os álbuns achados" (não existia na primeira versão)
        for (table, column) in [("albums", "web_art"), ("album_tracks", "web")] {
            let sql = format!("SELECT COUNT(*) FROM pragma_table_info('{table}') WHERE name = '{column}'");
            if self.con.query_row(&sql, [], |r| r.get::<_, i64>(0)).map_err(text)? == 0 {
                self.con.execute_batch(&format!("ALTER TABLE {table} ADD COLUMN {column} INTEGER NOT NULL DEFAULT 0")).map_err(text)?;
            }
        }
        Ok(())
    }

    fn albums(&self) -> Res<Vec<Album>> {
        let mut st = self.con.prepare_cached(
            "SELECT id, name, artist, year, hand, art, web_art OR EXISTS (SELECT 1 FROM album_tracks t WHERE t.album_id = albums.id AND t.web) FROM albums",
        ).map_err(text)?;
        let get = |r: &rusqlite::Row| {
            Ok(Album { id: r.get(0)?, name: r.get(1)?, artist: r.get(2)?, year: r.get(3)?, hand: r.get(4)?, art: r.get(5)?, web: r.get(6)?, songs: vec![] })
        };
        let mut all = st.query_map([], get).map_err(text)?.collect::<Result<Vec<_>, _>>().map_err(text)?;
        all.iter_mut().for_each(|a| a.art = a.art.take().filter(|x| !x.is_empty()));
        Ok(all)
    }
    /// música → (álbum, faixa)
    pub fn album_songs(&self) -> Res<HashMap<String, (String, Option<u32>)>> {
        let mut st = self.con.prepare_cached("SELECT track_id, album_id, n FROM album_tracks").map_err(text)?;
        let rows = st.query_map([], |r| Ok((r.get(0)?, (r.get(1)?, r.get(2)?)))).map_err(text)?.collect::<Result<_, _>>();
        rows.map_err(text)
    }

    /// Capa do álbum de cada música.
    pub fn album_art(&self) -> Res<HashMap<String, String>> {
        let mut st = self
            .con
            .prepare_cached("SELECT t.track_id, a.art FROM album_tracks t JOIN albums a ON a.id = t.album_id WHERE a.art <> ''")
            .map_err(text)?;
        let rows = st.query_map([], |r| Ok((r.get(0)?, r.get(1)?))).map_err(text)?.collect::<Result<_, _>>();
        rows.map_err(text)
    }
    /// Capas em uso: as outras podem ser apagadas.
    pub fn arts(&self) -> Res<HashSet<String>> {
        Ok(self.albums()?.into_iter().filter_map(|a| a.art).collect())
    }

    /// Define ou corrige um álbum. Devolve o ID dele: com o nome e o artista de outro, os dois se juntam.
    pub fn album_set(&mut self, e: &Edit) -> Res<String> {
        let clean = |s: &str| s.split_whitespace().collect::<Vec<_>>().join(" ").chars().take(NAME_MAX).collect::<String>();
        let (name, artist) = (clean(&e.name), clean(&e.artist));
        if name.is_empty() {
            return Err("digite o nome do álbum".into());
        }
        if artist.is_empty() {
            return Err("digite o artista do álbum".into());
        }
        if e.year.is_some_and(|y| !(1000..=9999).contains(&y)) {
            return Err("o ano precisa ter quatro números".into());
        }
        let all = self.albums()?;
        let own = e.id.as_ref().filter(|id| all.iter().any(|a| a.id == **id));
        if own.is_none() && e.songs.is_empty() {
            return Err("escolha as músicas do álbum".into());
        }
        let twin = all.iter().find(|a| Some(&a.id) != own && same((&a.name, &a.artist), (&name, &artist))).map(|a| a.id.clone());
        let id = twin.clone().or_else(|| own.cloned()).unwrap_or_else(new_id);
        let tx = self.con.transaction_with_behavior(TransactionBehavior::Immediate).map_err(text)?;
        let put = || -> rusqlite::Result<()> {
            tx.execute(
                "INSERT INTO albums (id, name, artist, year, hand) VALUES (?1, ?2, ?3, ?4, 1) ON CONFLICT (id) DO UPDATE \
                 SET name = excluded.name, artist = excluded.artist, year = COALESCE(excluded.year, CASE WHEN ?5 THEN year END), hand = 1, web_art = 0",
                params![id, name, artist, e.year, twin.is_some()],
            )?;
            if let (Some(own), Some(_)) = (own, &twin) {
                tx.execute("UPDATE albums SET art = (SELECT art FROM albums WHERE id = ?1) WHERE id = ?2 AND COALESCE(art, '') = ''", [own, &id])?;
                tx.execute("UPDATE album_tracks SET album_id = ?2 WHERE album_id = ?1", [own, &id])?;
            }
            tx.execute("UPDATE album_tracks SET web = 0 WHERE album_id = ?", [&id])?; // corrigido à mão: não é mais só um achado
            for s in &e.songs {
                let known: Option<i64> = tx.query_row("SELECT 1 FROM tracks WHERE id = ?", [&s.id], |r| r.get(0)).optional()?;
                if known.is_some() {
                    tx.execute("INSERT OR REPLACE INTO album_tracks (track_id, album_id, n) VALUES (?, ?, ?)", params![s.id, id, s.n])?;
                }
            }
            match &e.art {
                Art::Keep => {}
                Art::Remove => drop(tx.execute("UPDATE albums SET art = '' WHERE id = ?", [&id])?),
                Art::Use(art) => drop(tx.execute("UPDATE albums SET art = ? WHERE id = ?", [art, &id])?),
            }
            drop_empty(&tx)
        };
        put().map_err(text)?;
        tx.commit().map_err(text)?;
        Ok(id)
    }

    /// Tira músicas do álbum em que estão.
    pub fn album_remove(&mut self, tracks: &[String]) -> Res<()> {
        let tx = self.con.transaction_with_behavior(TransactionBehavior::Immediate).map_err(text)?;
        for id in tracks {
            tx.execute("INSERT OR REPLACE INTO album_tracks (track_id, album_id) VALUES (?, '')", [id]).map_err(text)?;
        }
        drop_empty(&tx).map_err(text)?;
        tx.commit().map_err(text)
    }

    /// Músicas que a busca pode procurar: sem álbum, e que o usuário não tirou de um.
    pub fn album_free(&self) -> Res<impl Fn(&str) -> bool> {
        let taken = self.album_songs()?;
        Ok(move |id: &str| !taken.contains_key(id))
    }

    /// Guarda o que a busca achou e o usuário conferiu. Nunca mexe no que foi feito à mão: num álbum
    /// que já existe, só entram as músicas que não têm álbum e a capa que nunca houve.
    pub fn album_add(&mut self, all: &[Found]) -> Res<usize> {
        let have = self.albums()?;
        let tx = self.con.transaction_with_behavior(TransactionBehavior::Immediate).map_err(text)?;
        let mut count = 0;
        let mut put = || -> rusqlite::Result<()> {
            let mut new: Vec<(String, &Found)> = vec![];
            for f in all {
                let old = have.iter().find(|a| same((&a.name, &a.artist), (&f.name, &f.artist))).map(|a| a.id.clone());
                let old = old.or_else(|| new.iter().find(|n| same((&n.1.name, &n.1.artist), (&f.name, &f.artist))).map(|n| n.0.clone()));
                let id = old.unwrap_or_else(|| {
                    new.push((new_id(), f));
                    new.last().unwrap().0.clone()
                });
                tx.execute("INSERT OR IGNORE INTO albums (id, name, artist, year, hand) VALUES (?, ?, ?, ?, 0)", params![id, f.name, f.artist, f.year])?;
                tx.execute("UPDATE albums SET art = ?, web_art = 1 WHERE id = ? AND art IS NULL AND ?1 IS NOT NULL", params![f.art, id])?;
                for s in &f.songs {
                    count += tx.execute(
                        "INSERT OR IGNORE INTO album_tracks (track_id, album_id, n, web) SELECT id, ?, ?, 1 FROM tracks WHERE id = ?",
                        params![id, s.n, s.id],
                    )?;
                }
            }
            drop_empty(&tx)
        };
        put().map_err(text)?;
        tx.commit().map_err(text)?;
        Ok(count)
    }

    /// "Esquecer os álbuns achados": sai o que veio da internet; fica o que foi feito à mão.
    pub fn album_forget(&mut self) -> Res<()> {
        let tx = self.con.transaction_with_behavior(TransactionBehavior::Immediate).map_err(text)?;
        tx.execute_batch(
            "DELETE FROM album_tracks WHERE web = 1; UPDATE albums SET art = NULL, web_art = 0 WHERE web_art = 1; \
             DELETE FROM album_tracks WHERE album_id IN (SELECT id FROM albums WHERE hand = 0); DELETE FROM albums WHERE hand = 0;",
        )
        .map_err(text)?;
        drop_empty(&tx).map_err(text)?;
        tx.commit().map_err(text)
    }

    /// Repetidas: a que fica entra no álbum da que saiu, se não tiver um.
    pub fn album_follow(&mut self, keep: &str, gone: &[String]) -> Res<()> {
        for id in gone {
            let sql = "INSERT OR IGNORE INTO album_tracks (track_id, album_id, n, web) SELECT ?, album_id, n, web FROM album_tracks WHERE track_id = ? AND album_id <> ''";
            self.con.execute(sql, [keep, id]).map_err(text)?;
            self.con.execute("DELETE FROM album_tracks WHERE track_id = ?", [id]).map_err(text)?;
        }
        Ok(())
    }
}

fn drop_empty(con: &Connection) -> rusqlite::Result<()> {
    con.execute("DELETE FROM albums WHERE id NOT IN (SELECT album_id FROM album_tracks)", []).map(drop)
}

/// Todos os álbuns, com as músicas que estão em alguma lista, na ordem das faixas.
pub fn all(db: &Db, lib: &Library) -> Res<Vec<Album>> {
    let mut out = db.albums()?;
    let mut place = db.album_songs()?;
    let mut seen = HashSet::new();
    let shown = lib.order.iter().chain(lib.playlists.iter().flat_map(|p| &p.tracks)).filter(|id| seen.insert(*id));
    let mut files: HashMap<String, Album> = HashMap::new();
    for t in shown.filter_map(|id| lib.tracks.get(id)) {
        if let Some((album, n)) = place.remove(&t.id) {
            if let Some(a) = out.iter_mut().find(|a| a.id == album) {
                a.songs.push(Item { id: t.id.clone(), n });
            }
            continue;
        }
        let Some(Tags { album, artist, year, n }) = &t.tags else { continue };
        let by = if artist.is_empty() { &t.artist } else { artist };
        // o mesmo álbum pode ter sido definido à mão com outras músicas
        if let Some(a) = out.iter_mut().find(|a| same((&a.name, &a.artist), (album, by))) {
            a.songs.push(Item { id: t.id.clone(), n: *n });
            continue;
        }
        // sem artista do álbum, as participações dividiriam o álbum em vários
        let k = format!("{}|{}", key(album), key(artist));
        let a = files.entry(k.clone()).or_insert_with(|| Album {
            id: format!("file:{k}"), name: album.clone(), artist: by.clone(), year: *year, hand: false, web: false, art: None, songs: vec![],
        });
        a.year = a.year.or(*year);
        a.songs.push(Item { id: t.id.clone(), n: *n });
    }
    out.extend(files.into_values());
    out.retain(|a| !a.songs.is_empty());
    for a in &mut out {
        a.songs.sort_by_cached_key(|s| (s.n.unwrap_or(u32::MAX), lib.tracks[&s.id].order_key()));
    }
    out.sort_by_cached_key(|a| (key(&a.name), key(&a.artist)));
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::track::Track;

    fn db(name: &str) -> Db {
        let dir = std::env::temp_dir().join(format!("s2-albuns-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("biblioteca.db");
        let con = Connection::open(&path).unwrap();
        con.execute_batch(include_str!("../tests/esquema.sql")).unwrap();
        for id in ["a", "b", "c", "d", "e"] {
            con.execute("INSERT INTO tracks (id, path, pkey) VALUES (?1, ?1, ?1)", [id]).unwrap();
        }
        let mut d = Db::open(&path).unwrap();
        d.open_albums().unwrap();
        d.open_albums().unwrap();
        d
    }
    fn lib(tags: &[(&str, &str, &str, u32)]) -> Library {
        let mut l = Library::default();
        for id in ["a", "b", "c", "d", "e"] {
            let mut t = Track::new(id.into(), format!("Z:\\Artista - {id}.mp3").into());
            t.tags = tags.iter().find(|x| x.0 == id).map(|x| Tags { album: x.1.into(), artist: x.2.into(), year: Some(2020), n: Some(x.3) });
            l.tracks.insert(id.into(), t);
            l.order.push(id.into());
        }
        l
    }
    fn edit(id: Option<&str>, songs: &str, name: &str, artist: &str) -> Edit {
        let songs = songs.chars().map(|c| Item { id: c.into(), n: None }).collect();
        Edit { id: id.map(String::from), songs, name: name.into(), artist: artist.into(), year: Some(2024), art: Art::Keep }
    }
    fn show(d: &Db, l: &Library) -> String {
        let one = |a: &Album| format!("{}{}={}", a.name, if a.hand { "*" } else { "" }, a.songs.iter().map(|s| s.id.as_str()).collect::<String>());
        all(d, l).unwrap().iter().map(one).collect::<Vec<_>>().join(" ")
    }

    #[test]
    fn definir_corrigir_juntar_e_tirar() {
        let (mut d, l) = (db("mao"), lib(&[]));
        let rev = d.revision();
        let x = d.album_set(&edit(None, "ab", " Meu   Álbum ", "Eu")).unwrap();
        assert_eq!(show(&d, &l), "Meu Álbum*=ab");
        assert_eq!(d.album_set(&edit(None, "c", "meu album", "EU")).unwrap(), x, "mesmo nome e artista: é o mesmo álbum");
        let y = d.album_set(&edit(None, "cdZ", "Outro", "Eu")).unwrap();
        assert_eq!(show(&d, &l), "meu album*=ab Outro*=cd", "a música muda de álbum; a desconhecida não entra");
        d.album_set(&Edit { art: Art::Use("f00".into()), ..edit(Some(&x), "", "X", "Eu") }).unwrap();
        assert_eq!((d.album_art().unwrap()["a"].as_str(), d.arts().unwrap().len()), ("f00", 1));
        assert_eq!(d.album_set(&Edit { year: None, ..edit(Some(&x), "", "Outro", "Eu") }).unwrap(), y, "corrigir para o nome de outro junta os dois");
        let a = &all(&d, &l).unwrap()[0];
        assert_eq!((a.songs.len(), a.art.as_deref(), a.year), (4, Some("f00"), Some(2024)));
        d.album_set(&Edit { art: Art::Remove, year: None, ..edit(Some(&y), "", "Outro", "Eu") }).unwrap();
        assert_eq!((d.arts().unwrap().len(), all(&d, &l).unwrap()[0].year), (0, None));
        d.album_remove(&["a".into(), "b".into()]).unwrap();
        assert_eq!(show(&d, &l), "Outro*=cd");
        d.album_remove(&["c".into(), "d".into()]).unwrap();
        assert_eq!((show(&d, &l).as_str(), d.albums().unwrap().len()), ("", 0), "álbum vazio some");
        assert_eq!(d.revision(), rev);
        for bad in [edit(None, "a", " ", "Eu"), edit(None, "a", "X", ""), edit(None, "", "X", "Eu"), edit(Some("nada"), "", "X", "Eu"), Edit { year: Some(24), ..edit(None, "a", "X", "Eu") }] {
            assert!(d.album_set(&bad).is_err(), "{bad:?}");
        }
    }

    #[test]
    fn achados_nunca_mexem_no_que_foi_feito_a_mao() {
        let (mut d, l) = (db("achados"), lib(&[]));
        let found = |name: &str, songs: &str, art: Option<&str>| Found {
            group: name.into(), name: name.into(), artist: "Eu".into(), year: Some(1999), single: false, art: art.map(String::from),
            songs: songs.chars().map(|c| Item { id: c.into(), n: Some(7) }).collect(),
        };
        d.album_set(&Edit { art: Art::Remove, ..edit(None, "a", "Meu", "Eu") }).unwrap();
        d.album_remove(&["b".into()]).unwrap();
        assert!(!d.album_free().unwrap()("a") && !d.album_free().unwrap()("b") && d.album_free().unwrap()("c"), "a que ele tirou não é procurada");
        let n = d.album_add(&[found("MEU", "abc", Some("f1")), found("Novo", "aZd", Some("f2")), found("novo", "e", None)]).unwrap();
        assert_eq!((show(&d, &l).as_str(), n), ("Meu*=ca Novo=de", 3));
        let all_ = all(&d, &l).unwrap();
        assert_eq!((all_[0].year, all_[0].art.is_none(), all_[1].art.as_deref()), (Some(2024), true, Some("f2")), "nome, ano e capa dele ficam");
        d.album_forget().unwrap();
        assert_eq!((show(&d, &l).as_str(), d.arts().unwrap().len()), ("Meu*=a", 0));
        d.album_add(&[found("Novo", "de", Some("f2"))]).unwrap();
        let id = all(&d, &l).unwrap()[1].id.clone();
        d.album_set(&edit(Some(&id), "", "Corrigido", "Eu")).unwrap();
        d.album_forget().unwrap();
        assert_eq!((show(&d, &l).as_str(), d.arts().unwrap().len()), ("Corrigido*=de Meu*=a", 1), "corrigido por ele: continua, com a capa");
        // banco da primeira versão, sem as colunas novas
        d.con.execute_batch("ALTER TABLE albums DROP COLUMN web_art; ALTER TABLE album_tracks DROP COLUMN web;").unwrap();
        d.open_albums().unwrap();
        assert_eq!(show(&d, &l), "Corrigido*=de Meu*=a");
    }

    #[test]
    fn escritos_nos_arquivos() {
        let mut d = db("arquivo");
        let l = lib(&[("a", "Disco", "", 2), ("b", "DISCO", "", 1), ("c", "Disco", "Fulano", 1), ("d", "Outro", "¥$", 1)]);
        assert_eq!(show(&d, &l), "Disco=ba Disco=c Outro=d");
        d.album_remove(&["a".into()]).unwrap();
        assert_eq!(show(&d, &l), "DISCO=b Disco=c Outro=d", "o usuário tirou: o que está no arquivo não o põe de volta");
        d.album_set(&edit(None, "e", "Outro", "¥$")).unwrap();
        assert_eq!(show(&d, &l), "DISCO=b Disco=c Outro*=de", "mesmo álbum, metade à mão");
        d.album_follow("c", &["e".into()]).unwrap();
        assert_eq!(show(&d, &l), "DISCO=b Outro*=dc");
    }
}
