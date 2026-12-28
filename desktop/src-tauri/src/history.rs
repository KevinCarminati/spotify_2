//! O que foi ouvido, no PC e no celular: é daqui que saem "Seu som" e a retrospectiva.
//!
//! Uma linha por música tocada, gravada depois de 30 segundos ouvidos. O nome e o artista vão junto:
//! apagar a música não a tira do histórico. `seq` marca a ordem em que as linhas ficaram prontas; é
//! por ela que o celular sabe o que ainda não recebeu. Enquanto a música toca, `seq` é NULL.
use crate::db::{new_id, seconds, Db, Res};
use rusqlite::{params, Connection, TransactionBehavior};
use serde::{Deserialize, Serialize};
use std::time::Duration;

/// A partir de quantos segundos conta como tocada.
const COUNTS: f64 = 30.0;
/// Uma volta do player leva 0,1 s; mais que isto é o PC que dormiu com a música tocando.
const MAX_STEP: Duration = Duration::from_secs(2);
/// Quantas linhas vão de cada vez para o celular.
pub const PAGE: usize = 4000;

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Heard {
    pub id: String,
    pub track: String,
    /// quando começou (segundos desde 1970) e quantos segundos foram ouvidos de verdade
    pub at: f64,
    pub secs: f64,
    pub title: String,
    pub artist: String,
    pub duration: f64,
    /// "pc" ou "phone"
    pub device: String,
}

impl Heard {
    pub fn new(track: String, title: String, artist: String, duration: f64) -> Self {
        Heard { id: new_id(), track, at: seconds(), secs: 0.0, title, artist, duration, device: "pc".into() }
    }
    /// As músicas com menos de 30 segundos contam se tocarem quase inteiras.
    fn counts(&self) -> bool {
        self.secs >= if self.duration > 0.0 { COUNTS.min(self.duration * 0.8) } else { COUNTS }
    }
    fn valid(&self) -> bool {
        let id = |s: &str| crate::phone::is_id(s);
        id(&self.id) && id(&self.track) && matches!(self.device.as_str(), "pc" | "phone")
            && self.at > 1.5e9 && self.at < seconds() + 2.0 * 86400.0
            && self.secs > 0.0 && self.secs < 86400.0 && self.duration >= 0.0 && self.duration < 86400.0
            && self.title.len() <= 1000 && self.artist.len() <= 1000
    }
}

/// Soma o tempo tocado da música atual.
#[derive(Default)]
pub struct Meter(Option<(u32, Heard)>);

impl Meter {
    /// Tocou por `d` a música da posição `key` da fila. Devolve a anterior, se ela acabou de sair.
    pub fn add(&mut self, key: u32, d: Duration, new: impl FnOnce() -> Heard) -> Option<Heard> {
        let old = if self.0.as_ref().is_some_and(|(k, _)| *k != key) { self.done() } else { None };
        self.0.get_or_insert_with(|| (key, new())).1.secs += d.min(MAX_STEP).as_secs_f64();
        old
    }
    /// A atual, se já conta.
    pub fn now(&self) -> Option<Heard> {
        self.0.as_ref().map(|(_, h)| h).filter(|h| h.counts()).cloned()
    }
    pub fn done(&mut self) -> Option<Heard> {
        self.0.take().map(|(_, h)| h).filter(Heard::counts)
    }
    /// A música repetida que tocava saiu; `keep` ficou no lugar.
    pub fn replace(&mut self, gone: &[String], keep: &str) {
        if let Some((_, h)) = self.0.as_mut().filter(|(_, h)| gone.contains(&h.track)) {
            h.track = keep.into();
        }
    }
}

/// O que "Seu som" precisa para um mês.
#[derive(Debug, Serialize)]
pub struct Span {
    /// do mês anterior e do mês, em ordem
    plays: Vec<Heard>,
    /// músicas tocadas pela primeira vez no mês
    new: Vec<String>,
    /// quando o histórico começou
    oldest: Option<f64>,
}

/// Quanto cada música já tocou, para as listas automáticas.
#[derive(Debug, Serialize)]
pub struct Stat {
    track: String,
    title: String,
    artist: String,
    /// vezes e segundos desde a data pedida
    recent: i64,
    secs: f64,
    /// vezes no histórico inteiro, e quando foi a última
    total: i64,
    last: f64,
}
#[derive(Debug, Serialize)]
pub struct Stats {
    songs: Vec<Stat>,
    oldest: Option<f64>,
}

/// O que o PC responde ao celular.
#[derive(Debug, Default, Serialize)]
pub struct Trade {
    /// identifica este histórico: outro valor quer dizer outro PC ou outro banco
    pub db: String,
    /// o celular precisa recomeçar do zero (nada foi gravado)
    pub reset: bool,
    pub plays: Vec<Heard>,
    /// até onde ele já recebeu
    pub next: i64,
    pub more: bool,
}

const SAVE: &str = "INSERT INTO plays (id, track_id, at, secs, title, artist, duration, device, seq) \
    VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, CASE WHEN ?9 THEN (SELECT COALESCE(MAX(seq), 0) + 1 FROM plays) END) \
    ON CONFLICT (id) DO UPDATE SET secs = excluded.secs, track_id = excluded.track_id, seq = excluded.seq \
    WHERE plays.seq IS NULL";

fn save(con: &Connection, h: &Heard, done: bool) -> rusqlite::Result<usize> {
    let secs = (h.secs * 10.0).round() / 10.0;
    con.prepare_cached(SAVE)?.execute(params![h.id, h.track, h.at, secs, h.title, h.artist, h.duration, h.device, done])
}
/// Colunas a partir da segunda: id, track_id, at, secs, title, artist, duration, device.
fn heard(r: &rusqlite::Row) -> rusqlite::Result<Heard> {
    Ok(Heard {
        id: r.get(1)?, track: r.get(2)?, at: r.get(3)?, secs: r.get(4)?, title: r.get(5)?,
        artist: r.get(6)?, duration: r.get(7)?, device: r.get(8)?,
    })
}
fn text(e: rusqlite::Error) -> String {
    format!("histórico: {e}")
}

impl Db {
    /// Cria a tabela na primeira vez e fecha o que ficou aberto se o app caiu. Só depois da cópia de
    /// segurança. A versão do banco não muda: o app em Python ignora esta tabela.
    pub fn open_history(&mut self) -> Res<()> {
        self.con
            .execute_batch(
                "CREATE TABLE IF NOT EXISTS plays (id TEXT PRIMARY KEY, track_id TEXT NOT NULL, at REAL NOT NULL, \
                 secs REAL NOT NULL, title TEXT NOT NULL, artist TEXT NOT NULL, duration REAL NOT NULL, \
                 device TEXT NOT NULL, seq INTEGER UNIQUE); \
                 CREATE INDEX IF NOT EXISTS plays_at ON plays (at);",
            )
            .map_err(text)?;
        self.con.execute("INSERT OR IGNORE INTO meta (key, value) VALUES ('plays_id', ?)", [new_id()]).map_err(text)?;
        let open: Vec<String> = {
            let mut st = self.con.prepare("SELECT id FROM plays WHERE seq IS NULL ORDER BY at").map_err(text)?;
            let rows = st.query_map([], |r| r.get(0)).map_err(text)?;
            rows.collect::<Result<_, _>>().map_err(text)?
        };
        for id in open {
            self.con
                .execute("UPDATE plays SET seq = (SELECT COALESCE(MAX(seq), 0) + 1 FROM plays) WHERE id = ?", [id])
                .map_err(text)?;
        }
        Ok(())
    }

    /// Não aumenta a revisão: ouvir música não é uma mudança "para enviar".
    pub fn hear(&mut self, h: &Heard, done: bool) -> Res<()> {
        save(&self.con, h, done).map(drop).map_err(text)
    }

    /// O mês que começa em `from` e vai até `to`, e o anterior, que começa em `before`.
    pub fn span(&self, before: f64, from: f64, to: f64) -> Res<Span> {
        let mut st = self
            .con
            .prepare_cached(
                "SELECT seq, id, track_id, at, secs, title, artist, duration, device FROM plays \
                 WHERE at >= ? AND at < ? ORDER BY at",
            )
            .map_err(text)?;
        let plays = st.query_map([before, to], heard).map_err(text)?.collect::<Result<_, _>>().map_err(text)?;
        let mut st = self
            .con
            .prepare_cached("SELECT track_id FROM plays GROUP BY track_id HAVING MIN(at) >= ? AND MIN(at) < ?")
            .map_err(text)?;
        let new = st.query_map([from, to], |r| r.get(0)).map_err(text)?.collect::<Result<_, _>>().map_err(text)?;
        let oldest = self.con.query_row("SELECT MIN(at) FROM plays", [], |r| r.get(0)).map_err(text)?;
        Ok(Span { plays, new, oldest })
    }

    pub fn stats(&self, since: f64) -> Res<Stats> {
        // com MAX(at), o SQLite pega o título e o artista da vez mais recente
        let mut st = self
            .con
            .prepare_cached(
                "SELECT track_id, title, artist, SUM(at >= ?1), SUM(CASE WHEN at >= ?1 THEN secs ELSE 0.0 END), COUNT(*), MAX(at) \
                 FROM plays GROUP BY track_id",
            )
            .map_err(text)?;
        let get = |r: &rusqlite::Row| {
            Ok(Stat { track: r.get(0)?, title: r.get(1)?, artist: r.get(2)?, recent: r.get(3)?, secs: r.get(4)?, total: r.get(5)?, last: r.get(6)? })
        };
        let songs = st.query_map([since], get).map_err(text)?.collect::<Result<_, _>>().map_err(text)?;
        let oldest = self.con.query_row("SELECT MIN(at) FROM plays", [], |r| r.get(0)).map_err(text)?;
        Ok(Stats { songs, oldest })
    }

    /// Recebe o que o celular ouviu e devolve o que ele ainda não tem, depois de `since`.
    pub fn trade(&mut self, db: &str, since: i64, plays: &[Heard], page: usize) -> Res<Trade> {
        let mine = self.meta("plays_id").ok_or("o histórico não está disponível")?;
        let tx = self.con.transaction_with_behavior(TransactionBehavior::Immediate).map_err(text)?;
        let last = |con: &Connection| con.query_row("SELECT COALESCE(MAX(seq), 0) FROM plays", [], |r| r.get::<_, i64>(0));
        let before = last(&tx).map_err(text)?;
        if db != mine || since < 0 || since > before {
            return Ok(Trade { db: mine, reset: true, ..Default::default() });
        }
        let mut out: Vec<(i64, Heard)> = {
            let mut st = tx
                .prepare_cached(
                    "SELECT seq, id, track_id, at, secs, title, artist, duration, device FROM plays \
                     WHERE seq > ? ORDER BY seq LIMIT ?",
                )
                .map_err(text)?;
            let rows = st.query_map(params![since, page as i64 + 1], |r| Ok((r.get(0)?, heard(r)?))).map_err(text)?;
            rows.collect::<Result<_, _>>().map_err(text)?
        };
        let more = out.len() > page;
        out.truncate(page);
        for h in plays.iter().filter(|h| h.valid()) {
            save(&tx, h, true).map_err(text)?;
        }
        // sem mais páginas, o que acabou de chegar já é conhecido do celular
        let next = if more { out.last().map_or(since, |x| x.0) } else { last(&tx).map_err(text)? };
        tx.commit().map_err(text)?;
        Ok(Trade { db: mine, reset: false, plays: out.into_iter().map(|x| x.1).collect(), next, more })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn heard(n: u32, secs: f64) -> Heard {
        let mut h = Heard::new(format!("{n:016x}"), format!("M{n}"), "A".into(), 200.0);
        (h.id, h.secs) = (format!("{:016x}", 1000 + n), secs);
        h
    }
    fn db(name: &str) -> (Db, std::path::PathBuf) {
        let dir = std::env::temp_dir().join(format!("s2-ouvidas-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("biblioteca.db");
        Connection::open(&path).unwrap().execute_batch(include_str!("../tests/esquema.sql")).unwrap();
        let mut d = Db::open(&path).unwrap();
        d.open_history().unwrap();
        (d, path)
    }
    fn rows(d: &Db) -> Vec<(String, f64, Option<i64>)> {
        let mut st = d.con.prepare("SELECT title, secs, seq FROM plays ORDER BY at, id").unwrap();
        let r = st.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?))).unwrap();
        r.map(Result::unwrap).collect()
    }

    #[test]
    fn conta_depois_de_30_segundos() {
        let step = Duration::from_millis(500);
        let song = |dur| move || Heard::new("a".into(), "T".into(), "A".into(), dur);
        let mut m = Meter::default();
        for _ in 0..59 {
            assert_eq!(m.add(1, step, song(200.0)), None);
        }
        assert_eq!(m.now(), None);
        m.add(1, step, song(200.0));
        assert_eq!(m.now().unwrap().secs, 30.0);
        m.add(1, Duration::from_secs(9000), song(200.0));
        assert_eq!(m.now().unwrap().secs, 32.0, "o PC dormiu: não vira horas de música");
        let id = m.now().unwrap().id;
        m.replace(&["a".into()], "b");
        let old = m.add(2, step, song(200.0)).unwrap();
        assert_eq!((old.id, old.track.as_str()), (id, "b"), "trocou de música: a anterior fecha");
        assert_eq!((m.done(), m.done()), (None, None), "pulada logo no começo não conta");
        for _ in 0..16 {
            m.add(3, step, song(10.0));
        }
        assert_eq!(m.done().unwrap().secs, 8.0, "música curta, tocada quase inteira");
    }

    #[test]
    fn mes_e_mes_anterior() {
        let (mut d, _) = db("mes");
        assert_eq!(d.span(0.0, 1.0, 2.0).unwrap().oldest, None);
        for (n, track, at) in [(1, 1, 50.0), (2, 1, 150.0), (3, 1, 250.0), (4, 2, 260.0), (5, 3, 300.0)] {
            let h = Heard { at, id: format!("{n:016x}"), ..heard(track, 40.0) };
            d.hear(&h, n != 4).unwrap();
        }
        let s = d.span(100.0, 200.0, 300.0).unwrap();
        assert_eq!(s.plays.iter().map(|p| p.at).collect::<Vec<_>>(), [150.0, 250.0, 260.0], "a que ainda toca também aparece");
        assert_eq!((s.new, s.oldest), (vec![format!("{:016x}", 2)], Some(50.0)));
        let s = d.stats(200.0).unwrap();
        let one = s.songs.iter().find(|x| x.title == "M1").unwrap();
        assert_eq!((one.recent, one.secs, one.total, one.last), (1, 40.0, 3, 250.0));
        assert_eq!((s.songs.len(), s.oldest), (3, Some(50.0)));
    }

    #[test]
    fn grava_enquanto_toca_e_troca_com_o_celular() {
        let (mut d, path) = db("troca");
        let rev = d.revision();
        d.hear(&heard(1, 30.0), false).unwrap();
        d.hear(&heard(1, 40.04), false).unwrap();
        assert_eq!(rows(&d), [("M1".into(), 40.0, None)]);
        drop(d); // caiu no meio da música: o que tocou não se perde
        let mut d = Db::open(&path).unwrap();
        d.open_history().unwrap();
        d.hear(&heard(2, 50.0), true).unwrap();
        d.hear(&heard(3, 31.0), false).unwrap();
        assert_eq!(rows(&d).iter().map(|r| r.2).collect::<Vec<_>>(), [Some(1), Some(2), None]);
        assert_eq!(d.revision(), rev);

        let me = d.trade("", 0, &[heard(9, 60.0)], 10).unwrap();
        assert!(me.reset && me.plays.is_empty() && rows(&d).len() == 3, "celular novo: primeiro acerta o começo");
        let phone = |n| Heard { device: "phone".into(), ..heard(n, 60.0) };
        let t = d.trade(&me.db, 0, &[phone(9), phone(8)], 10).unwrap();
        let names = |t: &Trade| t.plays.iter().map(|h| h.title.clone()).collect::<Vec<_>>();
        assert_eq!((names(&t), t.next, t.more), (vec!["M1".into(), "M2".into()], 4, false), "a que ainda toca espera");
        let again = d.trade(&me.db, 4, &[phone(9)], 10).unwrap();
        assert_eq!((again.plays.len(), again.next, rows(&d).len()), (0, 4, 5), "mandar de novo não repete");
        d.hear(&heard(3, 90.0), true).unwrap();
        assert_eq!(names(&d.trade(&me.db, 4, &[], 10).unwrap()), ["M3"]);
        let p = d.trade(&me.db, 0, &[], 2).unwrap();
        assert_eq!((p.plays.len(), p.next, p.more), (2, 2, true), "aos poucos");
        assert!(d.trade(&me.db, 99, &[], 10).unwrap().reset, "banco restaurado de uma cópia antiga");
        for bad in [
            Heard { id: "x".into(), ..phone(7) }, Heard { secs: -1.0, ..phone(7) }, Heard { at: 1e12, ..phone(7) },
            Heard { secs: f64::NAN, ..phone(7) }, Heard { device: "tv".into(), ..phone(7) }, Heard { title: "x".repeat(2000), ..phone(7) },
        ] {
            d.trade(&me.db, 5, &[bad], 10).unwrap();
        }
        assert_eq!(rows(&d).len(), 5, "lixo não entra");
    }
}
