//! Mini player: a mesma janela do app, pequena, sem moldura e por cima das outras.
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::sync::Mutex;
use tauri::{LogicalSize, Manager, PhysicalPosition, PhysicalSize, WebviewWindow};

/// Os mesmos números estão no style.css (.mini).
const SIZE: LogicalSize<f64> = LogicalSize { width: 380.0, height: 96.0 };
/// O menor tamanho da janela normal.
pub const MIN: LogicalSize<f64> = LogicalSize { width: 860.0, height: 560.0 };
const MARGIN: f64 = 24.0;

/// Guardado entre uma abertura e outra.
#[derive(Clone, Copy, Serialize, Deserialize)]
struct Prefs {
    /// onde o usuário deixou o mini player
    at: Option<(i32, i32)>,
    /// sempre por cima
    pin: bool,
}

/// Como a janela normal estava.
struct Normal {
    at: PhysicalPosition<i32>,
    size: PhysicalSize<u32>,
    maximized: bool,
}

pub struct Mini {
    file: PathBuf,
    prefs: Mutex<Prefs>,
    /// Some: o mini player está aberto
    normal: Mutex<Option<Normal>>,
}

impl Mini {
    pub fn new(file: PathBuf) -> Self {
        let saved = std::fs::read(&file).ok().and_then(|b| serde_json::from_slice(&b).ok());
        Mini { file, prefs: Mutex::new(saved.unwrap_or(Prefs { at: None, pin: true })), normal: Mutex::new(None) }
    }
    /// Guarda onde o mini player está, ao voltar para o app ou ao fechar.
    pub fn keep(&self, at: tauri::Result<PhysicalPosition<i32>>, minimized: tauri::Result<bool>) {
        if self.normal.lock().unwrap().is_none() {
            return;
        }
        if let (Ok(at), Ok(false)) = (at, minimized) {
            self.prefs.lock().unwrap().at = Some((at.x, at.y));
            self.save();
        }
    }
    fn save(&self) {
        let prefs = *self.prefs.lock().unwrap();
        if let Err(e) = crate::save_json(&self.file, &prefs) {
            eprintln!("mini player: {e}");
        }
    }
}

/// O retângulo (x, y, largura, altura) está todo dentro de um dos monitores?
fn inside(r: (i32, i32, i32, i32), monitors: &[(i32, i32, i32, i32)]) -> bool {
    monitors.iter().any(|m| r.0 >= m.0 && r.1 >= m.1 && r.0 + r.2 <= m.0 + m.2 && r.1 + r.3 <= m.1 + m.3)
}

/// Onde abrir: no último lugar, se ele ainda aparece em algum monitor; senão, no canto de baixo.
fn place(window: &WebviewWindow, last: Option<(i32, i32)>) -> tauri::Result<Option<PhysicalPosition<i32>>> {
    let rect = |m: &tauri::Monitor| {
        let a = m.work_area();
        (a.position.x, a.position.y, a.size.width as i32, a.size.height as i32)
    };
    if let Some((x, y)) = last {
        let fits = window.available_monitors()?.iter().any(|m| {
            let s: PhysicalSize<i32> = SIZE.to_physical(m.scale_factor());
            inside((x, y, s.width, s.height), &[rect(m)])
        });
        if fits {
            return Ok(Some(PhysicalPosition { x, y }));
        }
    }
    Ok(window.current_monitor()?.map(|m| {
        let (s, gap): (PhysicalSize<i32>, _) = (SIZE.to_physical(m.scale_factor()), (MARGIN * m.scale_factor()) as i32);
        let (x, y, w, h) = rect(&m);
        PhysicalPosition { x: x + w - s.width - gap, y: y + h - s.height - gap }
    }))
}

fn open(window: &WebviewWindow, mini: &Mini) -> tauri::Result<()> {
    if window.is_fullscreen()? {
        window.set_fullscreen(false)?;
    }
    let maximized = window.is_maximized()?;
    if maximized {
        window.unmaximize()?;
    }
    let normal = Normal { at: window.outer_position()?, size: window.inner_size()?, maximized };
    let prefs = *mini.prefs.lock().unwrap();
    let to = place(window, prefs.at)?;
    *mini.normal.lock().unwrap() = Some(normal);
    window.set_min_size(None::<LogicalSize<f64>>)?;
    window.set_resizable(false)?;
    window.set_decorations(false)?;
    window.set_always_on_top(prefs.pin)?;
    if let Some(to) = to {
        window.set_position(to)?; // antes do tamanho: o outro monitor pode ter outra escala
        window.set_size(SIZE)?;
        window.set_position(to)?;
    } else {
        window.set_size(SIZE)?;
    }
    Ok(())
}

fn close(window: &WebviewWindow, normal: Normal) -> tauri::Result<()> {
    window.set_always_on_top(false)?;
    window.set_decorations(true)?;
    window.set_resizable(true)?;
    window.set_position(normal.at)?;
    window.set_size(normal.size)?;
    window.set_position(normal.at)?;
    window.set_min_size(Some(MIN))?;
    if normal.maximized {
        window.maximize()?;
    }
    window.set_focus()
}

/// Abre ou fecha o mini player. Devolve se ele fica sempre por cima.
#[tauri::command]
pub fn mini(window: WebviewWindow, on: bool) -> Result<bool, String> {
    let mini = window.state::<Mini>();
    let was = mini.normal.lock().unwrap().is_some();
    let pin = mini.prefs.lock().unwrap().pin;
    if on == was {
        return Ok(pin);
    }
    let done = if on {
        open(&window, &mini).inspect_err(|_| {
            // não ficou pela metade: volta ao que era
            if let Some(n) = mini.normal.lock().unwrap().take() {
                let _ = close(&window, n);
            }
        })
    } else {
        mini.keep(window.outer_position(), window.is_minimized());
        let normal = mini.normal.lock().unwrap().take();
        normal.map_or(Ok(()), |n| close(&window, n))
    };
    done.map(|_| pin).map_err(|e| format!("o mini player falhou: {e}"))
}

#[tauri::command]
pub fn mini_pin(window: WebviewWindow, on: bool) -> Result<(), String> {
    let mini = window.state::<Mini>();
    mini.prefs.lock().unwrap().pin = on;
    mini.save();
    window.set_always_on_top(on).map_err(|e| e.to_string())
}

/// O usuário começou a arrastar: daqui em diante, quem move a janela é o Windows.
#[tauri::command]
pub fn mini_drag(window: WebviewWindow) {
    let _ = window.start_dragging();
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn so_volta_para_um_lugar_que_aparece() {
        let two = [(0, 0, 1920, 1040), (-1280, 0, 1280, 984)];
        assert!(inside((1516, 920, 380, 96), &two));
        assert!(inside((-1200, 10, 380, 96), &two));
        assert!(!inside((-1200, 10, 380, 96), &two[..1]), "o segundo monitor foi desligado");
        assert!(!inside((1700, 920, 380, 96), &two), "sairia pela direita");
        assert!(!inside((-32000, -32000, 380, 96), &two), "minimizada");
    }
}
