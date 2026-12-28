use super::*;

const A: &str = "00000000000000aa";
const B: &str = "00000000000000bb";
const LIST: &str = "00000000000000c1";

fn db(name: &str) -> (Db, PathBuf) {
    let dir = std::env::temp_dir().join(format!("s2-celular-{name}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("biblioteca.db");
    let con = rusqlite::Connection::open(&path).unwrap();
    con.execute_batch(include_str!("../tests/esquema.sql")).unwrap();
    con.execute("INSERT INTO playlists VALUES (?, 'Rap', 'playlist', 0, 0)", [LIST]).unwrap();
    drop(con);
    (Db::open(&path).unwrap(), dir)
}
fn change(op: &str, list: &str, name: &str, tracks: &[&str]) -> Change {
    Change { op: op.into(), list: list.into(), name: Some(name.into()), tracks: tracks.iter().map(|t| t.to_string()).collect() }
}

#[test]
fn nomes_de_arquivo_seguros() {
    let n = |s: &str| safe_name(s).map(|(a, b)| format!("{a}.{b}"));
    assert_eq!(n("Artista - Música.MP3").as_deref(), Some("Artista - Música.mp3"));
    assert_eq!(n(r"..\..\Windows\sistema.mp3").as_deref(), Some("sistema.mp3"));
    assert_eq!(n("../../etc/x.flac").as_deref(), Some("x.flac"));
    assert_eq!(n("a:b|c?.ogg").as_deref(), Some("a b c.ogg"));
    for (bad, want) in [("con.mp3", "Música do celular.mp3"), ("LPT1.x.mp3", "Música do celular.mp3"), (" . .mp3", "Música do celular.mp3"), (".tmp_x.mp3", "tmp_x.mp3")] {
        assert_eq!(n(bad).as_deref(), Some(want), "{bad}");
    }
    for bad in ["virus.exe", "x.mp3.exe", "semextensao", "", "x.lnk", "x.mp3 "] {
        assert_eq!(n(bad), None, "{bad}");
    }
    assert!(n(&format!("{}.mp3", "x".repeat(500))).unwrap().len() < 160);
    assert_eq!(percent("M%C3%BAsica%20a").as_deref(), Some("Música a"));
    assert!(percent("%C3").is_none() && percent("%zz").is_none() && percent("%").is_none());
    assert!(is_id(A) && !is_id("../../../../../../") && !is_id("00000000000000AA") && !is_id("abc"));
}

#[test]
fn so_entra_musica_de_verdade() {
    let base = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/audio");
    for ext in ["mp3", "flac", "ogg", "wav", "m4a"] {
        assert!(looks_like_audio(&base.join(format!("tom.{ext}")), ext), "{ext}");
    }
    assert!(!looks_like_audio(&base.join("tom.wav"), "mp3"), "extensão trocada");
    let dir = db("falso").1;
    for (name, data) in [("exe.mp3", &b"MZ\x90\0\x03\0\0\0\x04\0\0\0\xff\xff"[..]), ("id3.mp3", b"ID3\x03\0\0\0\0\0\0lixo lixo"), ("curto.mp3", b"ID3")] {
        std::fs::write(dir.join(name), data).unwrap();
        assert!(!looks_like_audio(&dir.join(name), "mp3"), "{name}");
    }
}

#[test]
fn musica_volta_com_o_mesmo_id() {
    let (mut d, dir) = db("volta");
    let p = dir.join("um.mp3");
    std::fs::write(&p, "um").unwrap();
    let (size, hash) = fingerprint(&p).unwrap();
    d.receive(A, &p, size, &hash, 1.0).unwrap();
    assert_eq!(d.find_print(size, &hash).unwrap().as_deref(), Some(A));
    d.apply_changes(&[change("add", LIST, "", &[A])]).unwrap();
    let rev = d.revision();
    assert_eq!(d.changes_since(rev).unwrap(), 0);
    d.erase(&[A.into()], |p| std::fs::remove_file(p).map_err(|e| e.to_string())).unwrap();
    assert_eq!((d.deleted("erased").unwrap(), d.changes_since(rev).unwrap()), (vec![A.to_string()], 2));
    std::fs::write(&p, "um").unwrap();
    d.receive(A, &p, size, &hash, 2.0).unwrap(); // o usuário escolheu manter
    assert!(d.deleted("erased").unwrap().is_empty() && d.path_of(A).unwrap().is_some());
    assert!(d.path_taken(&dir.join("UM.mp3"), B).unwrap() && !d.path_taken(&p, A).unwrap());
    assert!(d.receive(B, &p, size, &hash, 3.0).is_err(), "o caminho já é de outra");
}

#[test]
fn mudancas_das_playlists() {
    let (mut d, dir) = db("listas");
    for (id, n) in [(A, "a"), (B, "b")] {
        let p = dir.join(n);
        std::fs::write(&p, n).unwrap();
        d.receive(id, &p, 1, n, 0.0).unwrap();
    }
    let new = "00000000000000c2";
    let n = d
        .apply_changes(&[
            change("add", LIST, "", &[B, A, B, "00000000000000ff"]),
            change("remove", LIST, "", &[B]),
            change("create", new, "rap", &[]),
            change("rename", new, "Rap", &[]), // já existe
            change("add", crate::db::FAVORITES, "", &[A]),
            change("rename", crate::db::FAVORITES, "x", &[]),
            change("delete", crate::db::FAVORITES, "", &[]),
            change("add", "00000000000000dd", "", &[A]), // não existe
            change("add", "'; DROP TABLE tracks; --", "", &[A]),
            change("formatar", LIST, "", &[]),
        ])
        .unwrap();
    assert_eq!(n, 5);
    let l = d.playlists().unwrap();
    let show: Vec<_> = l.iter().map(|p| format!("{}={}", p.name, p.tracks.join(","))).collect();
    assert_eq!(show, [format!("Favoritas={A}"), format!("Rap={A}"), "Rap (celular)=".into()]);
    assert_eq!(d.undo().unwrap(), None, "não entra no Desfazer do PC");
    let rev = d.revision();
    assert_eq!(d.apply_changes(&[change("remove", LIST, "", &[B])]).unwrap(), 0);
    assert_eq!(d.revision(), rev, "sem mudança, a revisão não anda");
    d.apply_changes(&[change("delete", LIST, "", &[])]).unwrap();
    assert_eq!(d.deleted("playlist").unwrap(), [LIST]);
    d.apply_changes(&[change("create", LIST, "Rap", &[]), change("add", LIST, "", &[A])]).unwrap(); // o usuário manteve
    assert!(d.deleted("playlist").unwrap().is_empty());
}
