//! Botões Anterior / Tocar / Próxima na miniatura da barra de tarefas.
use crate::player::Cmd;
use image::{codecs::png::PngEncoder, ExtendedColorType, ImageEncoder};
use std::sync::mpsc::Sender;
use windows::core::w;
use windows::Win32::Foundation::{HWND, LPARAM, LRESULT, WPARAM};
use windows::Win32::System::Com::{CoCreateInstance, CLSCTX_INPROC_SERVER};
use windows::Win32::UI::Shell::*;
use windows::Win32::UI::WindowsAndMessaging::*;

const IDS: [u32; 3] = [5001, 5002, 5003];

pub struct Taskbar {
    list: ITaskbarList3,
    hwnd: HWND,
    created: u32,
    icons: [HICON; 4],
    playing: bool,
    added: bool,
    tx: Sender<Cmd>,
}

/// Instala os botões. Chamar na thread da janela; o objeto vive até a janela ser destruída.
pub fn install(hwnd: HWND, tx: Sender<Cmd>) -> windows::core::Result<*mut Taskbar> {
    unsafe {
        let list: ITaskbarList3 = CoCreateInstance(&TaskbarList, None, CLSCTX_INPROC_SERVER)?;
        list.HrInit()?;
        let created = RegisterWindowMessageW(w!("TaskbarButtonCreated"));
        let icons = [icon(Shape::Prev)?, icon(Shape::Play)?, icon(Shape::Next)?, icon(Shape::Pause)?];
        let t = Taskbar { list, hwnd, created, icons, playing: false, added: false, tx };
        let ptr = Box::into_raw(Box::new(t));
        let _ = SetWindowSubclass(hwnd, Some(proc), 1, ptr as usize);
        (*ptr).add(); // se a janela já estiver na barra; senão, vai no TaskbarButtonCreated
        Ok(ptr)
    }
}

impl Taskbar {
    fn buttons(&self) -> [THUMBBUTTON; 3] {
        let play = if self.playing { (self.icons[3], "Pausar") } else { (self.icons[1], "Tocar") };
        let looks = [(self.icons[0], "Anterior"), play, (self.icons[2], "Próxima")];
        let mut i = 0;
        looks.map(|(icon, tip)| {
            let mut b = THUMBBUTTON {
                dwMask: THB_ICON | THB_TOOLTIP | THB_FLAGS,
                iId: IDS[i],
                hIcon: icon,
                dwFlags: THBF_ENABLED,
                ..Default::default()
            };
            for (d, s) in b.szTip.iter_mut().zip(tip.encode_utf16()) {
                *d = s;
            }
            i += 1;
            b
        })
    }

    fn add(&mut self) {
        self.added = unsafe { self.list.ThumbBarAddButtons(self.hwnd, &self.buttons()) }.is_ok();
    }

    /// Chamar na thread da janela.
    pub fn set_playing(&mut self, playing: bool) {
        if playing != self.playing {
            self.playing = playing;
            if self.added {
                let _ = unsafe { self.list.ThumbBarUpdateButtons(self.hwnd, &self.buttons()) };
            }
        }
    }
}

unsafe extern "system" fn proc(
    hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM, _id: usize, data: usize,
) -> LRESULT {
    let t = data as *mut Taskbar;
    unsafe {
        if msg == (*t).created {
            (*t).add(); // também quando o Explorer reinicia
        } else if msg == WM_COMMAND && (wp.0 >> 16) as u32 == THBN_CLICKED {
            let cmd = match (wp.0 & 0xffff) as u32 {
                5001 => Cmd::Prev,
                5002 => Cmd::Toggle,
                _ => Cmd::Next,
            };
            let _ = (*t).tx.send(cmd);
            return LRESULT(0);
        } else if msg == WM_NCDESTROY {
            let _ = RemoveWindowSubclass(hwnd, Some(proc), 1);
        }
        DefSubclassProc(hwnd, msg, wp, lp)
    }
}

#[derive(Clone, Copy)]
enum Shape {
    Prev,
    Play,
    Next,
    Pause,
}

/// Desenha o ícone (branco, 32×32, com 4×4 amostras por ponto) e entrega ao Windows como PNG.
fn icon(shape: Shape) -> windows::core::Result<HICON> {
    let tri = |x: f32, y: f32, x0: f32, x1: f32| {
        let t = (x - x0) / (x1 - x0);
        (0.0..=1.0).contains(&t) && (y - 16.0).abs() <= 9.0 * (1.0 - t)
    };
    let bar = |x: f32, y: f32, x0: f32, w: f32| (x0..x0 + w).contains(&x) && (y - 16.0).abs() <= 9.0;
    let hit = |x: f32, y: f32| match shape {
        Shape::Play => tri(x, y, 9.0, 25.0),
        Shape::Pause => bar(x, y, 9.0, 5.0) || bar(x, y, 18.0, 5.0),
        Shape::Next => tri(x, y, 7.0, 21.0) || bar(x, y, 21.5, 3.5),
        Shape::Prev => tri(x, y, 25.0, 11.0) || bar(x, y, 7.0, 3.5),
    };
    let mut px = Vec::with_capacity(32 * 32 * 4);
    for i in 0..32 * 32 {
        let (x, y) = ((i % 32) as f32, (i / 32) as f32);
        let n = (0..16)
            .filter(|s| hit(x + (s % 4) as f32 / 4.0 + 0.125, y + (s / 4) as f32 / 4.0 + 0.125))
            .count();
        px.extend([255, 255, 255, (n * 255 / 16) as u8]);
    }
    let mut png = Vec::new();
    PngEncoder::new(&mut png)
        .write_image(&px, 32, 32, ExtendedColorType::Rgba8)
        .expect("PNG em memória");
    unsafe { CreateIconFromResourceEx(&png, true, 0x00030000, 32, 32, LR_DEFAULTCOLOR) }
}
