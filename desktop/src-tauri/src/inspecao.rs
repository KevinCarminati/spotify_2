//! Ponte para os testes automáticos (`--features inspecao`, nunca na versão normal): recebe
//! {"id","method","params"} por linha em 127.0.0.1 e repassa ao protocolo de depuração do WebView2.
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Write};
use std::net::TcpListener;
use std::sync::{Arc, Mutex};
use tauri::WebviewWindow;
use webview2_com::CallDevToolsProtocolMethodCompletedHandler;
use windows::core::HSTRING;

pub fn start(window: WebviewWindow) {
    std::thread::spawn(move || {
        let listener = TcpListener::bind("127.0.0.1:9333").expect("porta 9333 ocupada");
        for stream in listener.incoming().flatten() {
            let out = Arc::new(Mutex::new(stream.try_clone().unwrap()));
            for line in BufReader::new(stream).lines().map_while(Result::ok) {
                let Ok(req) = serde_json::from_str::<Value>(&line) else { continue };
                let out = out.clone();
                let _ = window.with_webview(move |w| unsafe {
                    let id = req["id"].clone();
                    let done = CallDevToolsProtocolMethodCompletedHandler::create(Box::new(move |_, res| {
                        let result: Value = serde_json::from_str(&res).unwrap_or_default();
                        let _ = writeln!(out.lock().unwrap(), "{}", json!({ "id": id, "result": result }));
                        Ok(())
                    }));
                    let method = HSTRING::from(req["method"].as_str().unwrap_or_default());
                    let params = HSTRING::from(req["params"].to_string());
                    let _ = w
                        .controller()
                        .CoreWebView2()
                        .and_then(|v| v.CallDevToolsProtocolMethod(&method, &params, &done));
                });
            }
        }
    });
}
