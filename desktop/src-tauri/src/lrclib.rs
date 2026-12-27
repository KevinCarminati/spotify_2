//! Busca de letras no LRCLIB (https://lrclib.net), aberto e gratuito. Mesmas regras de
//! `spotify2/lrclib.py`: só HTTPS, só o texto da busca é enviado, resposta limitada e conferida.
use crate::lyrics::{clean, parse, Line};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::HashSet;
use std::sync::LazyLock;
use std::time::Duration;
use unicode_normalization::UnicodeNormalization;

const API: &str = "https://lrclib.net/api/search";
const USER_AGENT: &str = "PlayerDeMusica/1.0 (player de musica local)";
const MAX_RESPONSE: u64 = 4 * 1024 * 1024;
const MAX_LYRICS: usize = 200_000;
const TOLERANCE: f64 = 2.0;

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Found {
    pub track: String,
    pub artist: String,
    pub album: String,
    pub duration: f64,
    pub instrumental: bool,
    pub synced: Option<String>,
    pub plain: Option<String>,
}

/// Um resultado pronto para a interface.
#[derive(Serialize)]
pub struct Shown {
    #[serde(flatten)]
    pub found: Found,
    /// a duração bate com a do arquivo
    pub same: bool,
    pub lines: Vec<Line>,
}

static AGENT: LazyLock<ureq::Agent> = LazyLock::new(|| {
    use ureq::tls::{RootCerts, TlsConfig, TlsProvider};
    // certificados do próprio Windows
    let tls = TlsConfig::builder().provider(TlsProvider::NativeTls).root_certs(RootCerts::PlatformVerifier).build();
    ureq::Agent::config_builder()
        .https_only(true)
        .timeout_global(Some(Duration::from_secs(10)))
        .user_agent(USER_AGENT)
        .tls_config(tls)
        .build()
        .into()
});

pub fn search(query: Option<&str>, track: Option<&str>, artist: Option<&str>) -> Result<Vec<Found>, String> {
    let mut req = AGENT.get(API).header("Accept", "application/json");
    let mut any = false;
    for (k, v) in [("q", query), ("track_name", track), ("artist_name", artist)] {
        let v: String = v.unwrap_or_default().trim().chars().take(200).collect();
        if !v.is_empty() {
            req = req.query(k, &v);
            any = true;
        }
    }
    if !any {
        return Err("digite o nome da música para buscar".into());
    }
    let mut resp = req.call().map_err(|e| match e {
        ureq::Error::StatusCode(c) => format!("o site de letras respondeu com erro {c}"),
        ureq::Error::Timeout(_) => "o site de letras demorou demais para responder".into(),
        _ => "sem conexão com a internet, ou o site de letras está fora do ar".to_string(),
    })?;
    let data = resp.body_mut().with_config().limit(MAX_RESPONSE).read_to_vec();
    let data = data.map_err(|_| "não foi possível ler a resposta do site de letras")?;
    read(&data)
}

fn read(data: &[u8]) -> Result<Vec<Found>, String> {
    let json: Value = serde_json::from_slice(data).map_err(|_| "resposta inválida do site de letras")?;
    let list = json.as_array().ok_or("resposta inválida do site de letras")?;
    let line = |v: &Value| -> String {
        let s = clean(v.as_str().unwrap_or_default());
        s.split_whitespace().collect::<Vec<_>>().join(" ").chars().take(300).collect()
    };
    let lyrics = |v: &Value| -> Option<String> {
        let s = v.as_str().filter(|s| s.len() <= MAX_LYRICS * 4)?;
        Some(clean(s).trim().to_string()).filter(|s| !s.is_empty())
    };
    let found = list.iter().take(30).filter(|it| it.is_object()).map(|it| Found {
        track: line(if it["trackName"].is_string() { &it["trackName"] } else { &it["name"] }),
        artist: line(&it["artistName"]),
        album: Some(line(&it["albumName"])).filter(|a| a != "null" && a != "-").unwrap_or_default(),
        duration: it["duration"].as_f64().filter(|d| *d > 0.0 && *d < 86400.0).unwrap_or(0.0),
        instrumental: it["instrumental"] == true,
        synced: lyrics(&it["syncedLyrics"]),
        plain: lyrics(&it["plainLyrics"]),
    });
    Ok(found.filter(|f| !f.track.is_empty()).collect())
}

impl Found {
    fn same(&self, length: f64) -> bool {
        length > 0.0 && self.duration > 0.0 && (self.duration - length).abs() <= TOLERANCE
    }
    fn text(&self) -> Option<&String> {
        self.synced.as_ref().or(self.plain.as_ref())
    }
    pub fn to_lrc(&self) -> String {
        let tag = |v: &str| v.replace('[', "(").replace(']', ")");
        let mut head = vec![format!("[ar:{}]", tag(&self.artist)), format!("[ti:{}]", tag(&self.track))];
        if !self.album.is_empty() {
            head.push(format!("[al:{}]", tag(&self.album)));
        }
        if self.duration > 0.0 {
            let s = self.duration.round() as u64;
            head.push(format!("[length:{:02}:{:02}]", s / 60, s % 60));
        }
        head.push("[re:LRCLIB]".into());
        format!("{}\n\n{}\n", head.join("\n"), self.text().map_or("", |s| s))
    }
}

/// Só os que têm letra: duração igual primeiro, depois as sincronizadas.
pub fn ranked(found: Vec<Found>, length: f64) -> Vec<Shown> {
    let mut out: Vec<Shown> = found
        .into_iter()
        .filter_map(|f| {
            let lines = parse(f.text()?)?.lines;
            Some(Shown { same: f.same(length), lines, found: f })
        })
        .collect();
    let far = |s: &Shown| if length > 0.0 && s.found.duration > 0.0 { (s.found.duration - length).abs() } else { 0.0 };
    out.sort_by(|a, b| {
        (!a.same, a.found.synced.is_none()).cmp(&(!b.same, b.found.synced.is_none())).then(far(a).total_cmp(&far(b)))
    });
    out
}

fn simplify(s: &str) -> String {
    s.to_lowercase().nfkd().filter(|c| c.is_alphanumeric()).collect()
}

/// Para a busca automática: só se não houver dúvida (título, artista e duração iguais, um só artista).
pub fn sure(found: Vec<Found>, artist: &str, title: &str, length: f64) -> Option<Found> {
    let (t, a) = (simplify(title), simplify(artist));
    let ok = |f: &Found| {
        f.text().is_some() && !f.instrumental && f.same(length) && simplify(&f.track) == t
            && (a.is_empty() || simplify(&f.artist) == a)
    };
    let found: Vec<Found> = found.into_iter().filter(ok).collect();
    if found.iter().map(|f| simplify(&f.artist)).collect::<HashSet<_>>().len() != 1 {
        return None;
    }
    found.into_iter().min_by(|x, y| {
        x.synced.is_none().cmp(&y.synced.is_none())
            .then((x.duration - length).abs().total_cmp(&(y.duration - length).abs()))
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample() -> Vec<Found> {
        read(r#"[
            {"trackName":"Canção","artistName":"Fulano","duration":200,"plainLyrics":"só texto"},
            {"trackName":"Canção","artistName":"Fulano","duration":201.5,"albumName":"D\nois [x]","syncedLyrics":"[00:01.00]um\u0000"},
            {"trackName":"CANCAO!","artistName":"fulano","duration":260,"syncedLyrics":"[00:01.00]ao vivo"},
            {"trackName":"Outra","artistName":"X","duration":200,"instrumental":true},
            {"trackName":null,"plainLyrics":"x"}, 7]"#.as_bytes()).unwrap()
    }

    #[test]
    fn ordem_e_escolha_sem_duvida() {
        assert_eq!(sample().len(), 4);
        let r = ranked(sample(), 200.4);
        let order: Vec<_> = r.iter().map(|s| (s.found.duration, s.same)).collect();
        assert_eq!(order, [(201.5, true), (200.0, true), (260.0, false)], "sem letra não aparece");
        let f = sure(sample(), "FULANO", "Cançao", 200.4).unwrap();
        assert_eq!(f.to_lrc(), "[ar:Fulano]\n[ti:Canção]\n[al:D ois (x)]\n[length:03:22]\n[re:LRCLIB]\n\n[00:01.00]um\n");
        assert!(sure(sample(), "Fulano", "Canção", 230.0).is_none(), "duração não bate");
        let mut two = sample();
        two[0].artist = "Beltrano".into();
        assert!(sure(two, "", "Canção", 200.4).is_none(), "dois artistas possíveis");
        assert!(read(b"{}").is_err() && read(b"nada").is_err());
    }
}
#[cfg(test)]
#[test]
#[ignore = "usa a internet"]
fn internet() {
    let r = AGENT.get(API).query("q", "test").call();
    println!("{:?}", r.as_ref().map(|r| r.status()));
    assert!(r.is_ok());
}
