//! Consulta de álbuns (MusicBrainz) e de capas (Cover Art Archive). Só sai daqui o título e o artista
//! da música. Endereços fixos, só HTTPS, respostas com tamanho e tempo limitados; as capas são
//! encaminhadas para o archive.org, e cada desvio é conferido antes de seguir.
use serde_json::Value;
use std::sync::LazyLock;
use std::time::Duration;

const ALBUMS: &str = "https://musicbrainz.org/ws/2";
const COVERS: &str = "https://coverartarchive.org/release-group";
const USER_AGENT: &str = "Gambify/1.0 (player de musica local)";
const MAX_JSON: u64 = 8 * 1024 * 1024;
const MAX_IMAGE: u64 = 15 * 1024 * 1024;
const MAX_HOPS: usize = 5;

#[derive(Debug, PartialEq)]
pub enum Fail {
    /// o serviço recusou por excesso de pedidos: vale tentar daqui a pouco
    Busy,
    /// sem internet, ou o serviço fora do ar
    Offline,
    /// resposta que não serve
    Bad(String),
}

/// De onde vêm as respostas (os testes usam uma simulada).
pub trait Web: Send {
    fn recordings(&self, query: &str) -> Result<Value, Fail>;
    fn release(&self, id: &str) -> Result<Value, Fail>;
    /// None: o álbum não tem capa lá
    fn cover(&self, group: &str) -> Result<Option<Vec<u8>>, Fail>;
}

pub struct Net;

static AGENT: LazyLock<ureq::Agent> = LazyLock::new(|| {
    use ureq::tls::{RootCerts, TlsConfig, TlsProvider};
    let tls = TlsConfig::builder().provider(TlsProvider::NativeTls).root_certs(RootCerts::PlatformVerifier).build();
    ureq::Agent::config_builder()
        .https_only(true)
        .max_redirects(0) // quem segue os desvios é `cover`, conferindo cada um
        .max_redirects_will_error(false)
        .timeout_global(Some(Duration::from_secs(30)))
        .user_agent(USER_AGENT)
        .tls_config(tls)
        .build()
        .into()
});

fn fail(e: ureq::Error) -> Fail {
    match e {
        ureq::Error::StatusCode(429 | 503) => Fail::Busy,
        ureq::Error::StatusCode(500..) => Fail::Offline,
        ureq::Error::StatusCode(c) => Fail::Bad(format!("erro {c}")),
        ureq::Error::BodyExceedsLimit(_) => Fail::Bad("resposta grande demais".into()),
        _ => Fail::Offline,
    }
}

/// Os códigos do MusicBrainz são UUID: nada mais entra num endereço.
pub fn is_code(s: &str) -> bool {
    s.len() == 36 && s.bytes().enumerate().all(|(i, b)| if matches!(i, 8 | 13 | 18 | 23) { b == b'-' } else { b.is_ascii_hexdigit() })
}

fn json(req: ureq::RequestBuilder<ureq::typestate::WithoutBody>) -> Result<Value, Fail> {
    let mut r = req.query("fmt", "json").header("Accept", "application/json").call().map_err(fail)?;
    if r.status() != 200 {
        return Err(Fail::Bad(format!("resposta {}", r.status())));
    }
    let data = r.body_mut().with_config().limit(MAX_JSON).read_to_vec().map_err(fail)?;
    serde_json::from_slice(&data).map_err(|_| Fail::Bad("resposta inválida".into()))
}

/// Para onde a capa foi encaminhada, se for um lugar permitido.
fn next_hop(location: &str) -> Option<String> {
    let rest = location.strip_prefix("https://").or_else(|| location.strip_prefix("http://"))?;
    let end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
    let host = rest[..end].to_ascii_lowercase();
    let plain = host.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'-')); // sem porta, usuário ou truque
    let ours = host == "coverartarchive.org" || host == "archive.org" || host.ends_with(".archive.org");
    let clean = rest.bytes().all(|b| b.is_ascii_graphic() && b != b'\\');
    (plain && ours && clean).then(|| format!("https://{host}{}", &rest[end..]))
}

impl Web for Net {
    fn recordings(&self, query: &str) -> Result<Value, Fail> {
        json(AGENT.get(format!("{ALBUMS}/recording")).query("query", query).query("limit", "100"))
    }
    fn release(&self, id: &str) -> Result<Value, Fail> {
        if !is_code(id) {
            return Err(Fail::Bad("código inválido".into()));
        }
        json(AGENT.get(format!("{ALBUMS}/release/{id}")).query("inc", "recordings"))
    }
    fn cover(&self, group: &str) -> Result<Option<Vec<u8>>, Fail> {
        if !is_code(group) {
            return Err(Fail::Bad("código inválido".into()));
        }
        let mut url = format!("{COVERS}/{group}/front-1200");
        for _ in 0..MAX_HOPS {
            let mut r = match AGENT.get(&url).call() {
                Ok(r) => r,
                Err(ureq::Error::StatusCode(404)) => return Ok(None),
                Err(e) => return Err(fail(e)),
            };
            if r.status().is_redirection() {
                let to = r.headers().get("location").and_then(|l| l.to_str().ok()).and_then(next_hop);
                url = to.ok_or_else(|| Fail::Bad("a capa foi encaminhada para outro site".into()))?;
                continue;
            }
            return r.body_mut().with_config().limit(MAX_IMAGE).read_to_vec().map(Some).map_err(fail);
        }
        Err(Fail::Bad("desvios demais".into()))
    }
}

/// Só nos testes automáticos: as respostas vêm de um arquivo, sem internet.
#[cfg(feature = "inspecao")]
pub struct Canned(pub Value);
#[cfg(feature = "inspecao")]
impl Web for Canned {
    fn recordings(&self, query: &str) -> Result<Value, Fail> {
        let title = query.split('"').nth(1).unwrap_or_default();
        Ok(self.0["recordings"][title].clone())
    }
    fn release(&self, id: &str) -> Result<Value, Fail> {
        Ok(self.0["releases"][id].clone())
    }
    fn cover(&self, group: &str) -> Result<Option<Vec<u8>>, Fail> {
        Ok(self.0["covers"][group].as_str().and_then(|p| std::fs::read(p).ok()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn so_segue_para_o_archive_org() {
        let ok = |s: &str| next_hop(s).unwrap_or_default();
        assert_eq!(ok("https://archive.org/download/mbid-1/a.jpg"), "https://archive.org/download/mbid-1/a.jpg");
        assert_eq!(ok("http://ia800.us.archive.org/1/a.jpg?x=1"), "https://ia800.us.archive.org/1/a.jpg?x=1", "sempre com HTTPS");
        for bad in [
            "https://evil.com/a.jpg", "https://archive.org.evil.com/a", "https://evilarchive.org/a", "https://archive.org@evil.com/a",
            "https://evil.com\\@archive.org/a", "https://archive.org:8080/a", "https://127.0.0.1/a", "file:///C:/a.jpg", "//archive.org/a",
            "/outro", "", "https://", "https://archive.org/a b", "javascript:alert(1)", "https://evil.com#.archive.org",
        ] {
            assert_eq!(next_hop(bad), None, "{bad}");
        }
        assert!(is_code("aabbccdd-0011-2233-4455-66778899aabb") && !is_code("../../../../../../../../../../../../etc") && !is_code(""));
        assert_eq!(Net.release("../x"), Err(Fail::Bad("código inválido".into())));
        assert_eq!(Net.cover("x/../y"), Err(Fail::Bad("código inválido".into())));
    }
}
