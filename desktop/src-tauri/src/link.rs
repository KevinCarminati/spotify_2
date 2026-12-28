//! Ligação segura com o celular, só na rede de casa. Quem é quem:
//! - o PC tem um certificado próprio. O QR code do pareamento leva a impressão digital dele, então o
//!   celular confere que fala com este PC sem depender da rede;
//! - no pareamento, o celular recebe o certificado dele. Daí em diante o PC recusa, ainda na
//!   conexão, quem não o apresentar;
//! - tudo passa por TLS 1.3. Achar o aparelho na rede (`Finder`) só diz onde ele está, nunca quem é.
//!
//! A porta fica fechada. Só abre quando o usuário clica em Sincronizar aqui (ou mostra o QR code) e
//! fecha no fim: a sincronização pede um clique em cada aparelho. O que o celular pode pedir está em
//! `phone.rs`.
use crate::db::{seconds, Res};
use crate::phone::{self, Host};
use http_body_util::BodyExt;
use hyper::body::Incoming;
use hyper::{Request, Response, StatusCode};
use hyper_util::rt::{TokioIo, TokioTimer};
use rustls::client::danger::HandshakeSignatureValid;
use rustls::crypto::{aws_lc_rs, verify_tls13_signature, CryptoProvider};
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer, UnixTime};
use rustls::server::danger::{ClientCertVerified, ClientCertVerifier};
use rustls::server::NoServerSessionStorage;
use rustls::{DigitallySignedStruct, DistinguishedName, Error as TlsError, ServerConfig, SignatureScheme};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, Weak};
use std::time::{Duration, Instant};
use tokio::net::{TcpListener, UdpSocket};
use tokio::sync::{watch, Semaphore};

const PAIR_TIME: Duration = Duration::from_secs(120);
const PAIR_TRIES: u32 = 5;
/// depois do clique no PC, quanto esperar pelo toque no celular
const WAIT_TIME: Duration = Duration::from_secs(120);
/// sem notícia do celular por este tempo e sem conexão aberta: ele sumiu
const SILENCE: Duration = Duration::from_secs(45);
const HANDSHAKE: Duration = Duration::from_secs(10);
const MAX_CONNECTIONS: usize = 8;
/// pergunta "onde está este PC?" na rede: marca + começo da impressão digital procurada
const FIND: &[u8] = b"onde-esta-o-pc/1 ";

#[derive(Clone, Serialize, Deserialize)]
pub struct Phone {
    pub name: String,
    /// quando foi pareado (segundos desde 1970)
    pub since: f64,
    /// SHA-256 do certificado
    print: String,
}

/// Playlist -> músicas, na ordem feita no celular.
pub type Orders = std::collections::HashMap<String, Vec<String>>;

#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(default)]
struct Conf {
    port: u16,
    /// certificado e chave do PC, em hexadecimal; a chave, protegida pelo Windows
    cert: String,
    key: String,
    phone: Option<Phone>,
    /// última sincronização completa e a revisão do banco nela
    last: Option<f64>,
    rev: i64,
    /// playlists com ordem própria no celular, como estavam na última sincronização
    orders: Orders,
}

struct Pairing {
    code: [u8; 32], // SHA-256 do código, para comparar em tempo constante
    until: Instant,
    tries: u32,
}

/// Andamento de uma sincronização, para a tela.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Progress {
    /// "receive" (músicas para o PC), "send" (para o celular), "lists" ou "ask" (a pergunta antes de
    /// apagar está na tela do celular)
    pub step: String,
    pub done: u32,
    pub total: u32,
}

/// O que a tela mostra sobre a ligação.
#[derive(Clone, Serialize)]
pub struct Status {
    pub phone: Option<Phone>,
    pub last: Option<f64>,
    pub progress: Option<Progress>,
    /// o usuário clicou aqui; falta tocar no celular
    pub waiting: bool,
    /// resumo da última sincronização desde que o app abriu
    pub summary: Vec<String>,
    pub orders: Orders,
    pub error: Option<String>,
}

pub struct Link {
    file: PathBuf,
    conf: Mutex<Conf>,
    pairing: Mutex<Option<Pairing>>,
    run: Mutex<Run>,
    /// a porta deve estar aberta
    want: watch::Sender<bool>,
    /// conexões do celular abertas agora
    live: AtomicUsize,
    host: Arc<dyn Host>,
    tls: Arc<ServerConfig>,
    print: [u8; 32],
    bind: Ipv4Addr,
}

#[derive(Default)]
struct Run {
    progress: Option<Progress>,
    heard: Option<Instant>,
    cancelled: bool,
    /// até quando o celular pode começar
    waiting: Option<Instant>,
    /// acabou, mas a última resposta ainda precisa chegar ao celular
    closing: Option<Instant>,
    summary: Vec<String>,
    open: bool,
    error: Option<String>,
}

pub fn hex(b: &[u8]) -> String {
    b.iter().map(|b| format!("{b:02x}")).collect()
}
fn unhex(s: &str) -> Option<Vec<u8>> {
    (s.len() % 2 == 0 && s.is_ascii()).then(|| ())?;
    (0..s.len()).step_by(2).map(|i| u8::from_str_radix(&s[i..i + 2], 16).ok()).collect()
}
fn same(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && a.iter().zip(b).fold(0, |x, (a, b)| x | (a ^ b)) == 0
}

// ---------------------------------------------------------------- chave guardada
/// Protege a chave com a conta do Windows (DPAPI): outra conta ou outro PC não consegue abrir.
#[cfg(windows)]
fn protect(data: &[u8], on: bool) -> Res<Vec<u8>> {
    use windows::Win32::Foundation::{LocalFree, HLOCAL};
    use windows::Win32::Security::Cryptography::{
        CryptProtectData, CryptUnprotectData, CRYPTPROTECT_UI_FORBIDDEN, CRYPT_INTEGER_BLOB,
    };
    let blob = |d: &[u8]| CRYPT_INTEGER_BLOB { cbData: d.len() as u32, pbData: d.as_ptr() as *mut u8 };
    let (from, salt) = (blob(data), blob(b"sincronizar-com-o-celular"));
    let mut to = CRYPT_INTEGER_BLOB::default();
    unsafe {
        let done = if on {
            CryptProtectData(&from, None, Some(&salt), None, None, CRYPTPROTECT_UI_FORBIDDEN, &mut to)
        } else {
            CryptUnprotectData(&from, None, Some(&salt), None, None, CRYPTPROTECT_UI_FORBIDDEN, &mut to)
        };
        done.map_err(|e| format!("o Windows não abriu a chave guardada ({e})"))?;
        let out = std::slice::from_raw_parts(to.pbData, to.cbData as usize).to_vec();
        let _ = LocalFree(Some(HLOCAL(to.pbData as *mut _)));
        Ok(out)
    }
}
#[cfg(not(windows))]
fn protect(_: &[u8], _: bool) -> Res<Vec<u8>> {
    Err("só no Windows".into())
}

/// (certificado, chave), os dois em DER.
fn new_identity(name: &str) -> Res<(Vec<u8>, Vec<u8>)> {
    let made = rcgen::generate_simple_self_signed(vec![name.to_string()]).map_err(|e| e.to_string())?;
    Ok((made.cert.der().to_vec(), made.signing_key.serialize_der()))
}

// ---------------------------------------------------------------- quem pode conectar
struct Guard {
    link: Weak<Link>,
    crypto: Arc<CryptoProvider>,
}

impl std::fmt::Debug for Guard {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("Guard")
    }
}

impl ClientCertVerifier for Guard {
    fn client_auth_mandatory(&self) -> bool {
        // sem certificado, só para parear (e só enquanto o QR code está na tela)
        !self.link.upgrade().is_some_and(|l| l.is_pairing())
    }
    fn root_hint_subjects(&self) -> &[DistinguishedName] {
        &[]
    }
    fn verify_client_cert(&self, cert: &CertificateDer<'_>, _: &[CertificateDer<'_>], _: UnixTime) -> Result<ClientCertVerified, TlsError> {
        match self.link.upgrade() {
            Some(l) if l.knows(cert) => Ok(ClientCertVerified::assertion()),
            _ => Err(TlsError::General("aparelho desconhecido".into())),
        }
    }
    fn verify_tls12_signature(&self, _: &[u8], _: &CertificateDer<'_>, _: &DigitallySignedStruct) -> Result<HandshakeSignatureValid, TlsError> {
        Err(TlsError::General("só TLS 1.3".into()))
    }
    fn verify_tls13_signature(&self, m: &[u8], cert: &CertificateDer<'_>, s: &DigitallySignedStruct) -> Result<HandshakeSignatureValid, TlsError> {
        verify_tls13_signature(m, cert, s, &self.crypto.signature_verification_algorithms)
    }
    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.crypto.signature_verification_algorithms.supported_schemes()
    }
}

/// Endereços deste PC nas redes locais; o da rede em uso vem primeiro.
fn addresses() -> Vec<(Ipv4Addr, Ipv4Addr)> {
    // não manda nada: só pergunta ao Windows por qual placa sairia
    let main = std::net::UdpSocket::bind("0.0.0.0:0").and_then(|s| s.connect("192.0.2.1:9").and_then(|_| s.local_addr()));
    let main = main.ok().map(|a| a.ip());
    let mut all: Vec<_> = if_addrs::get_if_addrs()
        .unwrap_or_default()
        .into_iter()
        .filter_map(|i| match i.addr {
            if_addrs::IfAddr::V4(v) if v.ip.is_private() => Some((v.ip, v.netmask)),
            _ => None,
        })
        .collect();
    all.sort_by_key(|a| Some(IpAddr::V4(a.0)) != main);
    all
}

/// O outro aparelho está na mesma rede local? (O Tailscale e a internet ficam de fora.)
fn is_near(peer: IpAddr, mine: &[(Ipv4Addr, Ipv4Addr)]) -> bool {
    let IpAddr::V4(p) = peer else { return false };
    p.is_private() && mine.iter().any(|(ip, mask)| u32::from(*ip) & u32::from(*mask) == u32::from(p) & u32::from(*mask))
}

impl Link {
    /// Lê (ou cria) a identidade do PC. Nada é aberto na rede antes de `run`.
    pub fn new(dir: &Path, host: Arc<dyn Host>, bind: Ipv4Addr) -> Res<Arc<Link>> {
        let file = dir.join("sincronizar.json");
        let mut conf: Conf = std::fs::read(&file).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default();
        let old = unhex(&conf.cert).filter(|c| !c.is_empty()).zip(unhex(&conf.key).and_then(|k| protect(&k, false).ok()));
        let (cert, key) = match old {
            Some(id) => id,
            None => {
                // primeira vez, ou os dados vieram de outro PC: identidade nova, e o celular pareia de novo
                let id = new_identity("pc")?;
                conf = Conf { cert: hex(&id.0), key: hex(&protect(&id.1, true)?), last: conf.last, ..Conf::default() };
                id
            }
        };
        if conf.port == 0 {
            conf.port = new_port();
        }
        let print = Sha256::digest(&cert).into();
        let crypto = Arc::new(aws_lc_rs::default_provider());
        let mut problem = None;
        let link = Arc::new_cyclic(|me: &Weak<Link>| {
            let guard = Guard { link: me.clone(), crypto: crypto.clone() };
            let made = ServerConfig::builder_with_provider(crypto.clone())
                .with_protocol_versions(&[&rustls::version::TLS13])
                .map(|b| b.with_client_cert_verifier(Arc::new(guard)))
                .and_then(|b| b.with_single_cert(vec![CertificateDer::from(cert)], PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(key))));
            let mut tls = made.unwrap_or_else(|e| {
                problem = Some(e.to_string());
                // nunca é usado: `new` devolve o erro
                ServerConfig::builder_with_provider(crypto.clone())
                    .with_protocol_versions(&[&rustls::version::TLS13])
                    .unwrap()
                    .with_no_client_auth()
                    .with_cert_resolver(Arc::new(rustls::server::ResolvesServerCertUsingSni::new()))
            });
            // sem retomar conexões antigas: um celular esquecido não volta por esse caminho
            tls.session_storage = Arc::new(NoServerSessionStorage {});
            tls.send_tls13_tickets = 0;
            tls.max_early_data_size = 0;
            Link {
                file,
                want: watch::channel(false).0,
                live: AtomicUsize::new(0),
                conf: Mutex::new(conf),
                pairing: Mutex::default(),
                run: Mutex::default(),
                host,
                tls: Arc::new(tls),
                print,
                bind,
            }
        });
        if let Some(e) = problem {
            return Err(e);
        }
        link.save()?;
        Ok(link)
    }

    fn save(&self) -> Res<()> {
        let conf = self.conf.lock().unwrap().clone();
        let tmp = self.file.with_extension("tmp");
        let json = serde_json::to_vec(&conf).map_err(|e| e.to_string())?;
        std::fs::write(&tmp, json).and_then(|_| std::fs::rename(&tmp, &self.file)).map_err(|e| format!("não foi possível guardar ({e})"))
    }

    pub fn status(&self) -> Status {
        let conf = self.conf.lock().unwrap().clone();
        let run = self.run.lock().unwrap();
        Status { orders: conf.orders, phone: conf.phone, last: conf.last, progress: run.progress.clone(), waiting: run.waiting.is_some(), summary: run.summary.clone(), error: run.error.clone() }
    }

    /// Revisão do banco na última sincronização.
    pub fn synced_rev(&self) -> i64 {
        self.conf.lock().unwrap().rev
    }

    fn knows(&self, cert: &[u8]) -> bool {
        let print = hex(&Sha256::digest(cert));
        self.conf.lock().unwrap().phone.as_ref().is_some_and(|p| same(p.print.as_bytes(), print.as_bytes()))
    }

    // ------------------------------------------------------------- pareamento
    fn is_pairing(&self) -> bool {
        self.pairing.lock().unwrap().as_ref().is_some_and(|p| p.until > Instant::now() && p.tries < PAIR_TRIES)
    }

    fn refresh_want(&self) {
        let want = self.is_pairing() || {
            let run = self.run.lock().unwrap();
            let now = Instant::now();
            run.progress.is_some() || run.waiting.is_some_and(|t| t > now) || run.closing.is_some_and(|t| t > now)
        };
        self.want.send_if_modified(|w| std::mem::replace(w, want) != want);
    }

    /// Começa a parear. Devolve o texto do QR code e por quantos segundos ele vale.
    pub fn pair_start(&self) -> Res<(String, u64)> {
        let ips: Vec<String> = if self.bind.is_loopback() {
            vec![self.bind.to_string()]
        } else {
            addresses().iter().take(4).map(|a| a.0.to_string()).collect()
        };
        if ips.is_empty() {
            return Err("este PC não está em nenhuma rede local; conecte ao Wi-Fi ou ao cabo".into());
        }
        self.check_port()?;
        let code = hex(&rand::random::<[u8; 16]>());
        *self.pairing.lock().unwrap() =
            Some(Pairing { code: Sha256::digest(code.as_bytes()).into(), until: Instant::now() + PAIR_TIME, tries: 0 });
        self.refresh_want();
        let port = self.conf.lock().unwrap().port;
        Ok((format!("spotify2://parear?v=1&h={}&p={port}&f={}&c={code}", ips.join(","), hex(&self.print)), PAIR_TIME.as_secs()))
    }

    /// Outro programa pode ter ficado com a porta. Só dá para trocar aqui: o celular fica sabendo da
    /// porta pelo QR code.
    fn check_port(&self) -> Res<()> {
        if self.run.lock().unwrap().open {
            return Ok(());
        }
        let free = |p: u16| std::net::TcpListener::bind((self.bind, p)).is_ok() && std::net::UdpSocket::bind((self.bind, p)).is_ok();
        let port = self.conf.lock().unwrap().port;
        if free(port) {
            return Ok(());
        }
        let new = (0..20).map(|_| new_port()).find(|p| free(*p)).ok_or("nenhuma porta livre neste PC")?;
        self.conf.lock().unwrap().port = new;
        self.save()
    }

    pub fn pair_stop(&self) {
        *self.pairing.lock().unwrap() = None;
        self.refresh_want();
    }

    /// O celular mandou o código do QR code: devolve a identidade dele. Vale uma vez.
    fn pair(&self, code: &str, name: &str) -> Res<serde_json::Value> {
        {
            let mut open = self.pairing.lock().unwrap();
            let p = open.as_mut().filter(|p| p.until > Instant::now() && p.tries < PAIR_TRIES).ok_or("o código venceu; gere outro no PC")?;
            p.tries += 1;
            if !same(&Sha256::digest(code.as_bytes()), &p.code) {
                return Err("código errado".into());
            }
            *open = None;
        }
        let (cert, key) = new_identity("celular")?;
        let name: String = name.chars().filter(|c| !c.is_control()).take(40).collect();
        let name = if name.trim().is_empty() { "Celular".into() } else { name.trim().to_string() };
        {
            let mut conf = self.conf.lock().unwrap();
            conf.phone = Some(Phone { name, since: seconds(), print: hex(&Sha256::digest(&cert)) });
            (conf.last, conf.rev, conf.orders) = (None, 0, Orders::new());
        }
        self.save()?;
        self.run.lock().unwrap().waiting = Some(Instant::now() + WAIT_TIME); // mostrar o QR code vale como o clique
        self.refresh_want();
        self.host.link_changed();
        let pem = |tag: &str, der: &[u8]| pem::encode(&pem::Pem::new(tag, der));
        Ok(serde_json::json!({
            "pc": std::env::var("COMPUTERNAME").unwrap_or_else(|_| "PC".into()),
            "cert": pem("CERTIFICATE", &cert),
            "key": pem("PRIVATE KEY", &key),
        }))
    }

    /// O celular perde o acesso na hora, inclusive nas conexões abertas.
    pub fn forget(&self) -> Res<()> {
        {
            let mut conf = self.conf.lock().unwrap();
            conf.phone = None;
            (conf.last, conf.rev, conf.orders) = (None, 0, Orders::new());
        }
        {
            let mut run = self.run.lock().unwrap();
            *run = Run { open: run.open, ..Run::default() };
        }
        self.refresh_want();
        self.host.link_changed();
        self.save()
    }

    // ------------------------------------------------------------- andamento
    /// Clique em Sincronizar no PC: abre a porta e espera o toque no celular.
    pub fn start(&self) -> Res<()> {
        if self.conf.lock().unwrap().phone.is_none() {
            return Err("nenhum celular conectado".into());
        }
        {
            let mut run = self.run.lock().unwrap();
            if run.progress.is_none() {
                run.waiting = Some(Instant::now() + WAIT_TIME);
                run.summary.clear();
            }
        }
        self.refresh_want();
        self.host.link_changed();
        Ok(())
    }

    /// O celular quer começar. Só vale depois do clique no PC, ou se ele voltou no meio de uma
    /// sincronização (o Wi-Fi caiu). Devolve se pode.
    pub fn begin(&self) -> bool {
        let mut run = self.run.lock().unwrap();
        if run.progress.is_none() && run.waiting.take().is_none_or(|t| t <= Instant::now()) {
            return false;
        }
        run.waiting = None;
        run.closing = None;
        run.cancelled = false;
        run.heard = Some(Instant::now());
        run.progress = Some(Progress { step: "lists".into(), done: 0, total: 0 });
        drop(run);
        self.host.link_changed();
        true
    }

    pub fn is_running(&self) -> bool {
        self.run.lock().unwrap().progress.is_some()
    }

    pub fn progress(&self, p: Progress) {
        let mut run = self.run.lock().unwrap();
        let changed = run.progress.as_ref() != Some(&p);
        run.progress = Some(p);
        drop(run);
        if changed {
            self.host.link_changed();
        }
    }

    pub fn finish(&self, rev: i64, summary: Vec<String>, orders: Orders) -> Res<()> {
        {
            let mut run = self.run.lock().unwrap();
            run.progress = None;
            run.closing = Some(Instant::now() + Duration::from_secs(5));
            run.summary = summary.into_iter().take(12).map(|l| l.chars().filter(|c| !c.is_control()).take(200).collect()).collect();
        }
        {
            let mut conf = self.conf.lock().unwrap();
            (conf.last, conf.rev, conf.orders) = (Some(seconds()), rev, orders);
        }
        self.host.link_changed();
        self.save()
    }

    /// Cancelar pelo PC: para de esperar, ou recusa os próximos pedidos desta sincronização. A porta
    /// ainda fica um pouco aberta, para o celular saber o motivo.
    pub fn cancel(&self) {
        let mut run = self.run.lock().unwrap();
        run.waiting = None;
        if run.progress.take().is_some() {
            run.cancelled = true;
            run.closing = Some(Instant::now() + Duration::from_secs(30));
        }
        drop(run);
        self.refresh_want();
        self.host.link_changed();
    }

    pub fn is_cancelled(&self) -> bool {
        self.run.lock().unwrap().cancelled
    }

    /// O celular sumiu no meio (Wi-Fi caiu, app fechado): tira o andamento da tela.
    fn tidy(&self) {
        let mut run = self.run.lock().unwrap();
        // uma música grande passa desse tempo sem pedido novo, mas com a conexão aberta
        let gone = run.heard.is_none_or(|h| h.elapsed() > SILENCE) && self.live.load(Ordering::Relaxed) == 0;
        let lost = gone && run.progress.take().is_some();
        let late = run.waiting.is_some_and(|t| t <= Instant::now());
        if late {
            run.waiting = None;
        }
        drop(run);
        if lost || late {
            self.host.link_changed();
        }
        self.refresh_want(); // o QR code ou a espera podem ter vencido
    }

    // ------------------------------------------------------------- rede
    /// Abre e fecha a porta conforme a necessidade, até o app fechar.
    pub async fn run(self: Arc<Self>) {
        let mut want = self.want.subscribe();
        loop {
            if want.wait_for(|w| *w).await.is_err() {
                return;
            }
            let error = match self.open().await {
                Ok((tcp, udp)) => {
                    self.set_open(true, None);
                    tokio::select! {
                        _ = self.clone().accept(tcp) => {}
                        _ = self.answer(udp) => {}
                        _ = self.watch_time() => {}
                        _ = want.wait_for(|w| !*w) => {}
                    }
                    None
                }
                Err(e) => Some(format!("não foi possível abrir a porta para o celular ({e})")),
            };
            let failed = error.is_some();
            self.set_open(false, error);
            if failed {
                tokio::time::sleep(Duration::from_secs(2)).await; // a porta pode vagar
                self.tidy();
            }
        }
    }

    fn set_open(&self, open: bool, error: Option<String>) {
        let mut run = self.run.lock().unwrap();
        (run.open, run.error) = (open, error);
        drop(run);
        self.host.link_changed();
    }

    async fn open(&self) -> std::io::Result<(TcpListener, UdpSocket)> {
        let port = self.conf.lock().unwrap().port;
        Ok((TcpListener::bind((self.bind, port)).await?, UdpSocket::bind((self.bind, port)).await?))
    }

    async fn watch_time(&self) {
        loop {
            tokio::time::sleep(Duration::from_secs(1)).await;
            self.tidy();
        }
    }

    fn allowed(&self, peer: IpAddr) -> bool {
        if self.bind.is_loopback() { peer.is_loopback() } else { is_near(peer, &addresses()) }
    }

    /// Responde "estou aqui" só a quem já sabe qual PC procura, e só na mesma rede.
    async fn answer(&self, udp: UdpSocket) {
        let want = [FIND, &hex(&self.print).as_bytes()[..32]].concat();
        let mut buf = [0u8; 128];
        loop {
            match udp.recv_from(&mut buf).await {
                Ok((n, from)) if same(&buf[..n], &want) && self.allowed(from.ip()) => {
                    let _ = udp.send_to(b"aqui", from).await;
                }
                Ok(_) => {}
                // no Windows, a resposta que não chegou vira erro aqui
                Err(_) => tokio::time::sleep(Duration::from_millis(50)).await,
            }
        }
    }

    async fn accept(self: Arc<Self>, tcp: TcpListener) {
        let acceptor = tokio_rustls::TlsAcceptor::from(self.tls.clone());
        let slots = Arc::new(Semaphore::new(MAX_CONNECTIONS));
        let mut tasks = tokio::task::JoinSet::new(); // fechar a porta derruba as conexões
        loop {
            while tasks.try_join_next().is_some() {}
            let Ok((stream, peer)) = tcp.accept().await else {
                tokio::time::sleep(Duration::from_millis(100)).await;
                continue;
            };
            let Ok(slot) = slots.clone().try_acquire_owned() else { continue };
            if !self.allowed(peer.ip()) {
                continue;
            }
            let (me, acceptor) = (self.clone(), acceptor.clone());
            tasks.spawn(async move {
                let _slot = slot;
                me.serve(acceptor, stream, peer).await;
            });
        }
    }

    async fn serve(self: Arc<Self>, acceptor: tokio_rustls::TlsAcceptor, stream: tokio::net::TcpStream, peer: SocketAddr) {
        let _ = stream.set_nodelay(true);
        let tls = match tokio::time::timeout(HANDSHAKE, acceptor.accept(stream)).await {
            Ok(Ok(t)) => t,
            Ok(Err(e)) => return eprintln!("celular: conexão recusada de {peer} ({e})"),
            Err(_) => return,
        };
        let cert = tls.get_ref().1.peer_certificates().and_then(|c| c.first()).map(|c| c.to_vec());
        let me = self.clone();
        let service = hyper::service::service_fn(move |req| {
            let (me, cert) = (me.clone(), cert.clone());
            async move { Ok::<_, std::convert::Infallible>(me.route(cert.as_deref(), req).await) }
        });
        self.live.fetch_add(1, Ordering::Relaxed);
        let _live = Live(self.clone());
        let _ = hyper::server::conn::http1::Builder::new()
            .timer(TokioTimer::new())
            .header_read_timeout(Duration::from_secs(60))
            .max_buf_size(64 * 1024)
            .serve_connection(TokioIo::new(tls), service)
            .await;
    }

    async fn route(self: Arc<Self>, cert: Option<&[u8]>, req: Request<Incoming>) -> Response<phone::Body> {
        let Some(cert) = cert else {
            if req.method() == "POST" && req.uri().path() == "/v1/pair" {
                #[derive(Deserialize)]
                struct Ask {
                    code: String,
                    #[serde(default)]
                    name: String,
                }
                let ask = req.into_body();
                let body = http_body_util::Limited::new(ask, 4096).collect().await.map(|b| b.to_bytes());
                let ask = body.ok().and_then(|b| serde_json::from_slice::<Ask>(&b).ok());
                return match ask.ok_or_else(|| "pedido inválido".to_string()).and_then(|a| self.pair(&a.code, &a.name)) {
                    Ok(v) => phone::json(StatusCode::OK, &v),
                    Err(e) => phone::fail(StatusCode::FORBIDDEN, &e),
                };
            }
            return phone::fail(StatusCode::UNAUTHORIZED, "aparelho não pareado");
        };
        // confere a cada pedido: "Esquecer" vale também para uma conexão já aberta
        if !self.knows(cert) {
            return phone::fail(StatusCode::UNAUTHORIZED, "aparelho não pareado");
        }
        self.run.lock().unwrap().heard = Some(Instant::now());
        phone::handle(&self, self.host.clone(), req).await
    }
}

/// Conta uma conexão enquanto existir, mesmo que ela seja derrubada no meio.
struct Live(Arc<Link>);
impl Drop for Live {
    fn drop(&mut self) {
        self.0.live.fetch_sub(1, Ordering::Relaxed);
    }
}

/// Fora da faixa que o Windows empresta aos outros programas: a nossa fica fechada quase sempre.
fn new_port() -> u16 {
    rand::random_range(30000..49000)
}

/// QR code como linhas de quadradinhos (true = escuro).
pub fn qr(text: &str) -> Res<Vec<Vec<bool>>> {
    let code = qrcode::QrCode::with_error_correction_level(text, qrcode::EcLevel::L).map_err(|e| e.to_string())?;
    let w = code.width();
    let cells: Vec<bool> = code.to_colors().into_iter().map(|c| c == qrcode::Color::Dark).collect();
    Ok(cells.chunks(w).map(<[bool]>::to_vec).collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn so_a_mesma_rede() {
        let ip = |s: &str| s.parse::<Ipv4Addr>().unwrap();
        let mine = [(ip("192.168.0.10"), ip("255.255.255.0")), (ip("10.1.2.3"), ip("255.0.0.0"))];
        for (peer, ok) in [
            ("192.168.0.77", true), ("10.200.0.1", true), ("192.168.1.77", false), ("100.74.160.72", false),
            ("8.8.8.8", false), ("127.0.0.1", false), ("172.16.0.1", false),
        ] {
            assert_eq!(is_near(peer.parse().unwrap(), &mine), ok, "{peer}");
        }
        assert!(!is_near("::1".parse().unwrap(), &mine));
    }

    #[test]
    fn chave_protegida_e_textos() {
        let secret = protect(b"segredo", true).unwrap();
        assert!(!secret.windows(7).any(|w| w == b"segredo"));
        assert_eq!(protect(&secret, false).unwrap(), b"segredo");
        assert!(protect(b"lixo", false).is_err());
        assert_eq!(unhex(&hex(&[0, 15, 255])).unwrap(), [0, 15, 255]);
        assert!(unhex("abc").is_none() && unhex("zz").is_none() && unhex("çç").is_none());
        assert!(same(b"ab", b"ab") && !same(b"ab", b"ac") && !same(b"ab", b"abc"));
        assert_eq!(qr("oi").unwrap().len(), 21);
    }
}
