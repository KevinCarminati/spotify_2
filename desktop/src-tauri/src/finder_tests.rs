use super::*;
use serde_json::json;
use std::cell::{Cell, RefCell};

fn code(n: u32) -> String {
    format!("{n:08x}-0000-0000-0000-000000000000")
}
fn song(id: &str, artist: &str, title: &str) -> Track {
    Track::new(id.into(), format!("Z:\\{artist} - {title}.mp3").into())
}
/// Um lançamento dentro da resposta: (grupo, nome, artista, tipo, extra, situação, data, faixa).
fn rel(g: u32, name: &str, by: &str, kind: &str, extra: &[&str], status: &str, date: &str, n: &str) -> Value {
    json!({"id": code(1000 + g), "title": name, "status": status, "date": date, "artist-credit": [{"name": by}],
        "release-group": {"id": code(g), "title": name, "primary-type": kind, "secondary-types": extra}, "media": [{"track": [{"number": n}]}]})
}
fn rec(title: &str, by: &[&str], releases: Vec<Value>) -> Value {
    json!({"title": title, "artist-credit": by.iter().map(|b| json!({"name": b})).collect::<Vec<_>>(), "releases": releases})
}

#[derive(Default)]
struct Fake {
    answers: Vec<(&'static str, Value)>,
    releases: HashMap<String, Value>,
    covers: HashMap<String, Vec<u8>>,
    log: RefCell<Vec<String>>,
    busy: Cell<usize>,
    down: Cell<bool>,
}
// só é usada numa thread
unsafe impl Send for Fake {}
impl Fake {
    fn note(&self, s: String) -> Result<(), Fail> {
        if self.down.get() {
            return Err(Fail::Offline);
        }
        if self.busy.get() > 0 {
            self.busy.set(self.busy.get() - 1);
            return Err(Fail::Busy);
        }
        self.log.borrow_mut().push(s);
        Ok(())
    }
}
impl Web for Fake {
    fn recordings(&self, q: &str) -> Result<Value, Fail> {
        self.note(q.into())?;
        Ok(self.answers.iter().find(|a| q.starts_with(&format!("recording:\"{}\"", a.0))).map_or(json!({}), |a| a.1.clone()))
    }
    fn release(&self, id: &str) -> Result<Value, Fail> {
        self.note(format!("release {id}"))?;
        Ok(self.releases.get(id).cloned().unwrap_or_default())
    }
    fn cover(&self, g: &str) -> Result<Option<Vec<u8>>, Fail> {
        self.note(format!("cover {g}"))?;
        Ok(self.covers.get(g).cloned())
    }
}
#[derive(Default)]
struct Here {
    state: RefCell<State>,
    waited: Cell<u64>,
    stop_at: Option<usize>,
}
impl Job for Here {
    fn stopped(&self) -> bool {
        self.stop_at.is_some_and(|n| self.state.borrow().done >= n)
    }
    fn accept(&self, i: &[u8]) -> Option<String> {
        (i != b"falsa").then(|| String::from_utf8_lossy(i).into())
    }
    fn step(&self, change: &mut dyn FnMut(&mut State)) {
        change(&mut self.state.borrow_mut());
    }
    fn wait(&self, t: Duration) {
        self.waited.set(self.waited.get() + t.as_millis() as u64);
    }
}
fn show(s: &State) -> String {
    let ids = |f: &Found| f.songs.iter().map(|x| format!("{}{}", x.id, x.n.map_or("-".into(), |n| n.to_string()))).collect::<Vec<_>>().join(",");
    s.found.iter().map(|f| format!("{}[{}]", f.name, ids(f))).collect::<Vec<_>>().join(" ")
}

#[test]
fn nomes() {
    assert_eq!(title("FAMILY_MATTERS (Official Video)"), "FAMILY MATTERS");
    assert_eq!(title("Ran To Atlanta (NO MOLLY SANTANA)"), "Ran To Atlanta");
    assert_eq!(title("Alright (Remix)"), "Alright (Remix)", "remix é outra música");
    assert_eq!((title("Song ft. Fulano"), title("(Official Video)")), ("Song".into(), "(Official Video)".into()));
    assert_eq!(people("Central Cee x Dave"), ["Central Cee", "Dave", "Central Cee x Dave"]);
    assert_eq!(people("¥$, Kanye West and Ty Dolla $ign").len(), 4);
    assert_eq!(query(&song("a", "Travis Scott, Playboi Carti", "FE!N")), "recording:\"FE!N\" AND (artist:\"Travis Scott\" OR artist:\"Playboi Carti\" OR artist:\"Travis Scott, Playboi Carti\")");
    let q = query(&song("a", "A\" OR artist:\"B", "x\\\"y"));
    assert_eq!(q.matches('"').count() % 2, 0, "aspas no nome não mudam a consulta: {q}");
}

#[test]
fn escolhe_o_album_certo() {
    let t = song("a", "Kendrick Lamar", "Not Like Us");
    let c = |v: Vec<Value>| candidates(&json!({ "recordings": v }), &t).iter().map(|c| format!("{}/{}", c.found.name, c.found.year.unwrap_or(0))).collect::<Vec<_>>();
    let k = "Kendrick Lamar";
    let junk = vec![
        rel(1, "Bravo Hits", "Various Artists", "Album", &["Compilation"], "Official", "2024", "5"),
        rel(2, "u&iverse", "MiLKY-P", "Album", &[], "Official", "2024", "15"),
        rel(3, "Ao vivo", k, "Album", &["Live"], "Official", "2024", "1"),
        rel(4, "Pirata", k, "Album", &[], "Bootleg", "2024", "1"),
        json!({"id": "../../x", "status": "Official", "release-group": {"id": "../../y", "title": "Z", "primary-type": "Album"}}),
        json!(null),
    ];
    assert!(c(vec![rec("Not Like Us", &[k], junk.clone())]).is_empty(), "coletânea, outro artista, ao vivo, pirata e lixo");
    let mut all = junk;
    all.push(rel(5, "Not Like Us", k, "Single", &[], "Official", "2024-05-04", "1"));
    assert_eq!(c(vec![rec("Not Like Us", &[k], all.clone())]), ["Not Like Us/2024"], "só saiu como single");
    all.push(rel(6, "O Álbum", k, "Album", &[], "Official", "2025-01-01", "B3"));
    all.push(rel(6, "O Álbum", k, "Album", &[], "Official", "2025-06-01", "9"));
    let got = candidates(&json!({"recordings": [rec("NOT LIKE US", &[k], all)]}), &t);
    assert_eq!((got.len(), got[0].n, got[0].found.year), (1, Some(9), Some(2025)), "o álbum ganha do single, e o vinil não numera");
    assert!(c(vec![rec("Not Like Us (Remix)", &[k], vec![rel(7, "R", k, "Album", &[], "Official", "2024", "1")])]).is_empty());
    for odd in [json!({}), json!([]), json!({"recordings": 3}), json!({"recordings": [{"title": 5, "releases": {}}]})] {
        assert!(candidates(&odd, &t).is_empty());
    }
}

#[test]
fn poupa_pedidos_pergunta_e_junta() {
    let ts = "Travis Scott";
    let web = Fake {
        answers: vec![
            ("HYAENA", json!({"recordings": [rec("HYAENA", &[ts], vec![rel(1, "UTOPIA", ts, "Album", &[], "Official", "2023-07-28", "1")])]})),
            ("Dior", json!({"recordings": [rec("Dior", &["Pop Smoke"], vec![
                rel(2, "Meet the Woo", "Pop Smoke", "Album", &["Mixtape/Street"], "Official", "2019", "2"),
                rel(3, "Shoot for the Stars", "Pop Smoke", "Album", &[], "Official", "2020", "19")])]})),
            ("Hawk Em", json!({"recordings": [rec("Hawk Em", &["Pop Smoke"], vec![rel(2, "Meet the Woo", "Pop Smoke", "Album", &["Mixtape/Street"], "Official", "2019", "5")])]})),
            ("Duas", json!({"recordings": [rec("Duas", &["X"], vec![rel(8, "Um", "X", "Album", &[], "Official", "2001", "1"), rel(9, "Dois", "X", "Album", &[], "Official", "2002", "1")])]})),
        ],
        releases: HashMap::from([(code(1001), json!({"media": [{"tracks": [{"title": "HYAENA"}, {"title": "THANK GOD"}, {"title": "MY EYES"}, {"title": "FE!N"}]}, {"tracks": [{"title": "Perdida"}]}]}))]),
        covers: HashMap::from([(code(1), b"capa1".to_vec()), (code(2), b"falsa".to_vec())]),
        busy: Cell::new(2),
        ..Default::default()
    };
    let songs = vec![song("a", ts, "HYAENA"), song("b", "Pop Smoke", "Dior"), song("c", ts, "MY EYES"), song("d", "Travis Scott, Playboi Carti", "FE!N"),
        song("e", "Pop Smoke", "Hawk Em"), song("f", "Ninguém", "Nada"), song("g", "X", "Duas"), song("h", ts, "Perdida")];
    let here = Here::default();
    run(songs, &web, &here);
    let s = here.state.borrow();
    assert_eq!(show(&s), "UTOPIA[a1,c3,d4] Meet the Woo[e5,b2]", "Dior vai para o álbum que já tem outra música");
    assert_eq!((s.asks.len(), s.asks[0].id.as_str(), s.asks[0].options.len()), (1, "g", 2));
    assert_eq!((s.found[0].art.as_deref(), s.found[1].art.as_deref()), (Some("capa1"), None), "a imagem falsa é recusada, e o álbum fica sem capa");
    assert_eq!((s.done, s.ended, s.error.is_none(), s.missed.len()), (8, true, true, 2));
    let log = web.log.borrow();
    assert!(!log.iter().any(|l| l.contains("MY EYES") || l.contains("FE!N")), "já vieram com o álbum: {log:?}");
    assert!(here.waited.get() >= log.len() as u64 * 1200 + 9000, "um pedido por vez, e espera depois das recusas");
}

#[test]
fn parar_e_ficar_sem_internet() {
    let one = |t: &'static str| (t, json!({"recordings": [rec(t, &["X"], vec![rel(1, "Um", "X", "Album", &[], "Official", "2001", "1")])]}));
    let songs = || vec![song("a", "X", "A"), song("b", "Y", "B"), song("c", "Z", "C")];
    let web = Fake { answers: vec![one("A")], ..Default::default() };
    let here = Here { stop_at: Some(1), ..Default::default() };
    run(songs(), &web, &here);
    assert_eq!((show(&here.state.borrow()), here.state.borrow().ended, here.state.borrow().missed.len()), ("Um[a1]".into(), true, 0));

    let web = Fake { down: Cell::new(true), ..Default::default() };
    let here = Here::default();
    run(songs(), &web, &here);
    let s = here.state.borrow();
    assert!(s.error.as_ref().unwrap().contains("Sem conexão") && s.missed.is_empty() && s.ended, "as que não foram procuradas ficam para a próxima");
    let web = Fake { busy: Cell::new(1000), ..Default::default() };
    let here = Here::default();
    run(songs(), &web, &here);
    assert!(here.state.borrow().error.as_ref().unwrap().contains("recusando"));
}
