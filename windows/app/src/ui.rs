//! What the user sees: Doctor Doom, the caption under him, the tray icon, the talk key,
//! small entry windows, and the Yes / No window before anything is sent, paid or deleted.
use crate::{audio, settings, Cmd};
use dive_core::trace;
use parking_lot::Mutex;
use serde_json::json;
use std::sync::atomic::{AtomicBool, AtomicIsize, AtomicU32, AtomicU8, Ordering::Relaxed};
use tokio::sync::mpsc::UnboundedSender;
use windows::{
    core::{w, HSTRING, PCWSTR},
    Win32::{
        Foundation::*,
        Graphics::Gdi::*,
        System::LibraryLoader::GetModuleHandleW,
        UI::{Controls::EM_SETCUEBANNER, HiDpi::GetDpiForSystem, Input::KeyboardAndMouse::*, Shell::*, WindowsAndMessaging::*},
    },
};

#[derive(Clone, Copy, PartialEq)]
#[repr(u8)]
pub enum Mood { Idle, Listening, Thinking, Working, Speaking, Error }

const GRID: [&[u8; 16]; 18] = [
    b"....gggggggg....", b"...gGGGGGGGGg...", b"..gGGGGGGGGGGg..", b".gGGmMMMMMMmGGg.", b".gGmMMMMMMMMmGg.", b".gGMMMMMMMMMMGg.",
    b".gGMEEMMMMEEMGg.", b".gGMMMMMMMMMMGg.", b".gGmMMMmmMMMmGg.", b".gGMMMMMMMMMMGg.", b".gGMMKKKKKKMMGg.", b".gGmMKMKMKMMmGg.",
    b".gGGmMMMMMMmGGg.", b"ggGGGmmmmmmGGGgg", b"gGGGGGGGGGGGGGGg", b"gGGGmmGGGGmmGGGg", b"gGGGGGGGGGGGGGGg", b".gggggggggggggg.",
];

static MOOD: AtomicU8 = AtomicU8::new(0);
static DOOM: AtomicIsize = AtomicIsize::new(0);
static BUBBLE: AtomicIsize = AtomicIsize::new(0);
static TICK: AtomicU32 = AtomicU32::new(0);
static KEY_DOWN: AtomicBool = AtomicBool::new(false);
static PRESSED_AT: Mutex<u64> = Mutex::new(0);
static CAPTION: Mutex<(String, u64)> = Mutex::new((String::new(), 0));
static MOVE: Mutex<Option<String>> = Mutex::new(None);
static TO: Mutex<Option<UnboundedSender<Cmd>>> = Mutex::new(None);
static TALK_KEY: Mutex<&str> = Mutex::new("Alt+Space");

const TRAY: u32 = WM_APP + 1;
const OPEN_KEY: u32 = WM_APP + 2;

pub fn mood(m: Mood) {
    MOOD.store(m as u8, Relaxed);
}
pub fn quiet_after_speaking(rest: Mood) {
    if MOOD.load(Relaxed) == Mood::Speaking as u8 && !audio::speaking() {
        mood(rest);
    }
}
pub fn caption(t: &str) {
    *CAPTION.lock() = (t.to_string(), trace::now_ms());
}
pub fn move_to(place: &str) {
    *MOVE.lock() = Some(place.to_lowercase());
}
pub fn talk_key() -> &'static str {
    *TALK_KEY.lock()
}
pub fn ask_for_key() {
    unsafe {
        let _ = PostMessageW(HWND(DOOM.load(Relaxed) as *mut _), OPEN_KEY, WPARAM(0), LPARAM(0));
    }
}
fn tell(c: Cmd) {
    if let Some(t) = TO.lock().as_ref() {
        let _ = t.send(c);
    }
}

/// A Yes / No window on top of everything. No is the default, and no answer in 60 s is No.
/// The tools run one at a time, so nothing can press it while it waits.
pub fn confirm(what: &str) -> bool {
    let title = "Monster Dive: is this OK?";
    let text = format!("{what}\n\nPress Yes to let Dive do it.");
    trace::log("confirm_shown", json!({"what": what}));
    let guard = std::thread::spawn(move || unsafe {
        let mut seen = None;
        for i in 0..620 {
            std::thread::sleep(std::time::Duration::from_millis(100));
            match (FindWindowW(w!("#32770"), &HSTRING::from(title)).ok(), seen) {
                (Some(h), None) => {
                    seen = Some(h.0 as isize);
                    buadive_cursor::set_confirm_dialog_hwnd(h.0 as isize);
                }
                (None, Some(_)) => return,
                (None, None) if i > 50 => return,
                _ => {}
            }
        }
        if let Some(h) = seen {
            let _ = PostMessageW(HWND(h as *mut _), WM_COMMAND, WPARAM(IDNO.0 as usize), LPARAM(0));
        }
    });
    let r = unsafe {
        MessageBoxW(None, &HSTRING::from(text), &HSTRING::from(title),
            MB_YESNO | MB_ICONWARNING | MB_DEFBUTTON2 | MB_TOPMOST | MB_SETFOREGROUND)
    };
    let _ = guard.join();
    buadive_cursor::set_confirm_dialog_hwnd(0);
    trace::log("confirm_answer", json!({"yes": r == IDYES}));
    r == IDYES
}

fn scale() -> i32 {
    (unsafe { GetDpiForSystem() } as i32 * 4 / 96).max(3)
}

fn eye(mood: u8, tick: u32, x: usize) -> (u8, u8, u8) {
    let glow = |a: f32| ((102.0 * a) as u8, (255.0 * a) as u8, (128.0 * a) as u8);
    match mood {
        m if m == Mood::Error as u8 => (255, 64, 51),
        m if m == Mood::Idle as u8 => if tick % 32 == 0 { (0, 0, 0) } else { glow(0.8) },
        m if m == Mood::Listening as u8 => glow(0.5 + 0.5 * audio::LEVEL.load(Relaxed) as f32 / 1000.0),
        m if m == Mood::Thinking as u8 => {
            let scan = [5usize, 6, 9, 10, 9, 6][(tick as usize / 2) % 6];
            glow(if x.abs_diff(scan) <= 1 { 1.0 } else { 0.35 })
        }
        _ => glow(1.0),
    }
}

/// Draws Doom straight into the window's own see-through picture.
unsafe fn draw(h: HWND) {
    unsafe {
        let (cell, mood, tick) = (scale(), MOOD.load(Relaxed), TICK.load(Relaxed));
        let (w, ht) = (16 * cell, 18 * cell);
        let dc = CreateCompatibleDC(None);
        let mut info = BITMAPINFO::default();
        info.bmiHeader = BITMAPINFOHEADER { biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32, biWidth: w, biHeight: -ht, biPlanes: 1, biBitCount: 32, ..Default::default() };
        let mut bits = std::ptr::null_mut();
        let Ok(bitmap) = CreateDIBSection(dc, &info, DIB_RGB_COLORS, &mut bits, None, 0) else {
            let _ = DeleteDC(dc);
            return;
        };
        let px = std::slice::from_raw_parts_mut(bits as *mut u32, (w * ht) as usize);
        for y in 0..ht {
            for x in 0..w {
                let (gx, gy) = ((x / cell) as usize, (y / cell) as usize);
                let (r, g, b) = match GRID[gy][gx] {
                    b'G' => (46, 107, 59),
                    b'g' => (26, 66, 36),
                    b'M' => (189, 196, 204),
                    b'm' => (120, 133, 143),
                    b'E' => eye(mood, tick, gx),
                    // The mouth flickers while it talks.
                    b'K' if mood == Mood::Speaking as u8 && tick % 4 < 2 => (92, 230, 115),
                    b'K' => (20, 20, 23),
                    _ => { px[(y * w + x) as usize] = 0; continue }
                };
                px[(y * w + x) as usize] = 0xff00_0000 | (r as u32) << 16 | (g as u32) << 8 | b as u32;
            }
        }
        let old = SelectObject(dc, bitmap);
        let size = SIZE { cx: w, cy: ht };
        let blend = BLENDFUNCTION { BlendOp: AC_SRC_OVER as u8, SourceConstantAlpha: 255, AlphaFormat: AC_SRC_ALPHA as u8, ..Default::default() };
        let _ = UpdateLayeredWindow(h, None, None, Some(&size), dc, Some(&POINT::default()), COLORREF(0), Some(&blend), ULW_ALPHA);
        SelectObject(dc, old);
        let _ = DeleteObject(bitmap);
        let _ = DeleteDC(dc);
    }
}

fn work_area(h: HWND) -> RECT {
    unsafe {
        let mut i = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
        let _ = GetMonitorInfoW(MonitorFromWindow(h, MONITOR_DEFAULTTONEAREST), &mut i);
        i.rcWork
    }
}

unsafe fn place(h: HWND, at: &str) {
    unsafe {
        let (a, w, ht) = (work_area(h), 16 * scale(), 18 * scale());
        let mut now = RECT::default();
        let _ = GetWindowRect(h, &mut now);
        let edge = 24;
        let mid = at.contains("cent") || at.contains("mid");
        let x = if at.contains("left") { a.left + edge } else if at.contains("right") { a.right - w - edge }
            else if mid || at.contains("top") || at.contains("bottom") { (a.left + a.right - w) / 2 } else { now.left };
        let y = if at.contains("top") { a.top + edge } else if at.contains("bottom") { a.bottom - ht - 90 }
            else if mid || at.contains("left") || at.contains("right") { (a.top + a.bottom - ht) / 2 } else { now.top };
        let _ = SetWindowPos(h, HWND_TOPMOST, x, y, 0, 0, SWP_NOSIZE | SWP_NOACTIVATE);
    }
}

unsafe fn update_bubble(doom: HWND) {
    unsafe {
        let b = HWND(BUBBLE.load(Relaxed) as *mut _);
        let (text, since) = CAPTION.lock().clone();
        let show = !text.is_empty() && trace::now_ms() - since < 6000;
        if !show {
            let _ = ShowWindow(b, SW_HIDE);
            return;
        }
        let k = scale();
        let (mut d, a) = (RECT::default(), work_area(doom));
        let _ = GetWindowRect(doom, &mut d);
        let dc = GetDC(b);
        let font = bubble_font();
        let old = SelectObject(dc, font);
        let mut r = RECT { left: 0, top: 0, right: 75 * k, bottom: 0 };
        let mut t: Vec<u16> = text.encode_utf16().collect();
        DrawTextW(dc, &mut t, &mut r, DT_CALCRECT | DT_WORDBREAK | DT_CENTER | DT_NOPREFIX);
        SelectObject(dc, old);
        let _ = DeleteObject(font);
        ReleaseDC(b, dc);
        let (w, h) = (r.right + 6 * k, r.bottom + 3 * k);
        let x = ((d.left + d.right - w) / 2).clamp(a.left + 4, (a.right - w - 4).max(a.left + 4));
        let y = if d.bottom + h + k < a.bottom { d.bottom + k } else { d.top - h - k };
        let _ = SetWindowPos(b, HWND_TOPMOST, x, y, w, h, SWP_NOACTIVATE | SWP_SHOWWINDOW);
        let _ = InvalidateRect(b, None, true);
    }
}

unsafe fn bubble_font() -> HFONT {
    unsafe {
        CreateFontW(-(scale() * 7 / 2), 0, 0, 0, 500, 0, 0, 0, DEFAULT_CHARSET.0 as u32, OUT_DEFAULT_PRECIS.0 as u32, CLIP_DEFAULT_PRECIS.0 as u32,
            CLEARTYPE_QUALITY.0 as u32, DEFAULT_PITCH.0 as u32, w!("Segoe UI"))
    }
}

unsafe extern "system" fn bubble_proc(h: HWND, m: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    unsafe {
        if m == WM_PAINT {
            let mut ps = PAINTSTRUCT::default();
            let dc = BeginPaint(h, &mut ps);
            let mut r = RECT::default();
            let _ = GetClientRect(h, &mut r);
            let brush = CreateSolidBrush(COLORREF(0x0022_1a18));
            FillRect(dc, &r, brush);
            let _ = DeleteObject(brush);
            SetBkMode(dc, TRANSPARENT);
            SetTextColor(dc, COLORREF(0x00f2_f2f2));
            let font = bubble_font();
            let old = SelectObject(dc, font);
            let mut t: Vec<u16> = CAPTION.lock().0.encode_utf16().collect();
            let k = scale();
            let mut inner = RECT { left: 3 * k, top: 3 * k / 2, right: r.right - 3 * k, bottom: r.bottom };
            DrawTextW(dc, &mut t, &mut inner, DT_WORDBREAK | DT_CENTER | DT_NOPREFIX);
            SelectObject(dc, old);
            let _ = DeleteObject(font);
            let _ = EndPaint(h, &ps);
            return LRESULT(0);
        }
        DefWindowProcW(h, m, wp, lp)
    }
}

unsafe fn menu(h: HWND) {
    unsafe {
        let Ok(m) = CreatePopupMenu() else { return };
        let talk = HSTRING::from(format!("Talk / stop  ({})", talk_key()));
        let _ = AppendMenuW(m, MF_STRING, 1, &talk);
        let _ = AppendMenuW(m, MF_STRING, 2, w!("Type a request…"));
        let _ = AppendMenuW(m, MF_SEPARATOR, 0, None);
        let _ = AppendMenuW(m, MF_STRING, 3, w!("Gemini API key…"));
        let _ = AppendMenuW(m, MF_STRING, 4, w!("What should I call you…"));
        let _ = AppendMenuW(m, MF_STRING, 5, w!("Open the log folder"));
        let _ = AppendMenuW(m, MF_SEPARATOR, 0, None);
        let _ = AppendMenuW(m, MF_STRING, 9, w!("Quit"));
        let mut p = POINT::default();
        let _ = GetCursorPos(&mut p);
        let _ = SetForegroundWindow(h);
        let picked = TrackPopupMenu(m, TPM_RETURNCMD | TPM_NONOTIFY, p.x, p.y, 0, h, None);
        let _ = DestroyMenu(m);
        match picked.0 {
            1 => tell(Cmd::Toggle),
            2 => if let Some(t) = entry("Type a request", "Type what Dive should do", "", false).filter(|t| !t.is_empty()) { tell(Cmd::Text(t)) },
            3 => edit_key(),
            4 => if let Some(t) = entry("What should I call you?", "Sir", &settings::get("call_me"), false) { settings::set("call_me", &t) },
            5 => { ShellExecuteW(None, w!("open"), &HSTRING::from(settings::dir().as_os_str()), None, None, SW_SHOWNORMAL); }
            9 => { let _ = DestroyWindow(h); }
            _ => {}
        }
    }
}

fn edit_key() {
    let Some(k) = entry("Gemini API key", "Paste your key (free at aistudio.google.com/apikey)", "", true) else { return };
    if k.is_empty() {
        return;
    }
    caption(if settings::save_key(&k) { "Key saved. Press the talk key and speak." } else { "Windows could not save the key." });
}

static ENTRY: Mutex<Option<Option<String>>> = Mutex::new(None);

unsafe extern "system" fn entry_proc(h: HWND, m: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    unsafe {
        match m {
            WM_COMMAND if wp.0 & 0xffff == 1 => {
                let mut t = [0u16; 2048];
                let n = GetDlgItem(h, 10).map(|e| GetWindowTextW(e, &mut t)).unwrap_or(0);
                *ENTRY.lock() = Some(Some(String::from_utf16_lossy(&t[..n as usize]).trim().to_string()));
                LRESULT(0)
            }
            WM_CLOSE => {
                *ENTRY.lock() = Some(None);
                LRESULT(0)
            }
            WM_COMMAND if wp.0 & 0xffff == 2 => {
                *ENTRY.lock() = Some(None);
                LRESULT(0)
            }
            _ => DefWindowProcW(h, m, wp, lp),
        }
    }
}

/// A small window with one text field. None = closed without OK.
fn entry(title: &str, hint: &str, start: &str, secret: bool) -> Option<String> {
    unsafe {
        let instance = GetModuleHandleW(None).ok()?;
        let class = w!("MonsterDiveEntry");
        RegisterClassW(&WNDCLASSW { lpfnWndProc: Some(entry_proc), hInstance: instance.into(), lpszClassName: class,
            hbrBackground: HBRUSH((COLOR_WINDOW.0 + 1) as isize as *mut _), hCursor: LoadCursorW(None, IDC_ARROW).ok()?, ..Default::default() });
        let k = scale();
        let (w, h) = (110 * k, 33 * k);
        let a = work_area(HWND(DOOM.load(Relaxed) as *mut _));
        let win = CreateWindowExW(WS_EX_TOPMOST | WS_EX_DLGMODALFRAME, class, &HSTRING::from(title), WS_CAPTION | WS_SYSMENU,
            (a.left + a.right - w) / 2, (a.top + a.bottom - h) / 2, w, h, None, None, instance, None).ok()?;
        let style = WS_CHILD | WS_VISIBLE | WS_TABSTOP;
        let secret_style = if secret { ES_PASSWORD } else { 0 };
        let edit = CreateWindowExW(WS_EX_CLIENTEDGE, w!("EDIT"), &HSTRING::from(start), style | WINDOW_STYLE((ES_AUTOHSCROLL | secret_style) as u32),
            4 * k, 4 * k, 78 * k, 8 * k, win, HMENU(10 as *mut _), instance, None).ok()?;
        let ok = CreateWindowExW(Default::default(), w!("BUTTON"), w!("OK"), style | WINDOW_STYLE(BS_DEFPUSHBUTTON as u32),
            85 * k, 4 * k, 19 * k, 8 * k, win, HMENU(1 as *mut _), instance, None).ok()?;
        let font = bubble_font();
        for c in [edit, ok] {
            SendMessageW(c, WM_SETFONT, WPARAM(font.0 as usize), LPARAM(1));
        }
        let cue: Vec<u16> = hint.encode_utf16().chain([0]).collect();
        SendMessageW(edit, EM_SETCUEBANNER, WPARAM(1), LPARAM(cue.as_ptr() as isize));
        let _ = ShowWindow(win, SW_SHOW);
        let _ = SetForegroundWindow(win);
        let _ = SetFocus(edit);
        *ENTRY.lock() = None;
        let mut msg = MSG::default();
        let mut quit = false;
        while ENTRY.lock().is_none() {
            if !GetMessageW(&mut msg, None, 0, 0).as_bool() {
                quit = true;
                break;
            }
            if !IsDialogMessageW(win, &msg).as_bool() {
                let _ = TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
        }
        let _ = DestroyWindow(win);
        let _ = DeleteObject(font);
        if quit {
            PostQuitMessage(0);
        }
        ENTRY.lock().take().flatten()
    }
}

unsafe extern "system" fn doom_proc(h: HWND, m: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    unsafe {
        match m {
            WM_NCHITTEST => return LRESULT(HTCAPTION as isize), // drag him anywhere
            WM_NCLBUTTONDBLCLK => tell(Cmd::Toggle),
            WM_NCRBUTTONUP => menu(h),
            TRAY if lp.0 as u32 == WM_LBUTTONUP => tell(Cmd::Toggle),
            TRAY if lp.0 as u32 == WM_RBUTTONUP => menu(h),
            OPEN_KEY => edit_key(),
            WM_HOTKEY => {
                KEY_DOWN.store(true, Relaxed);
                // A key nobody uses: without it, letting go of Alt opens the front app's menu.
                keybd_event(0xE8, 0, KEYBD_EVENT_FLAGS(0), 0);
                keybd_event(0xE8, 0, KEYEVENTF_KEYUP, 0);
                *PRESSED_AT.lock() = trace::now_ms();
                tell(Cmd::Press);
            }
            WM_TIMER => {
                if KEY_DOWN.load(Relaxed) && GetAsyncKeyState(VK_SPACE.0 as i32) >= 0 {
                    KEY_DOWN.store(false, Relaxed);
                    tell(Cmd::Release(trace::now_ms() - *PRESSED_AT.lock()));
                }
                let tick = TICK.fetch_add(1, Relaxed);
                if tick % 2 == 0 {
                    draw(h);
                    update_bubble(h);
                }
                if let Some(p) = MOVE.lock().take() {
                    place(h, &p);
                }
                if tick % 50 == 0 {
                    let _ = SetWindowPos(h, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
                }
            }
            WM_DESTROY => {
                tell(Cmd::Quit);
                PostQuitMessage(0);
            }
            _ => return DefWindowProcW(h, m, wp, lp),
        }
        LRESULT(0)
    }
}

/// Runs the windows until Quit. Must be called on the main thread.
pub fn run(to: UnboundedSender<Cmd>) -> anyhow::Result<()> {
    *TO.lock() = Some(to);
    unsafe {
        let instance = GetModuleHandleW(None)?;
        let icon = LoadIconW(instance, PCWSTR(1 as *const u16)).unwrap_or_default();
        for (class, f) in [(w!("MonsterDiveDoom"), doom_proc as unsafe extern "system" fn(HWND, u32, WPARAM, LPARAM) -> LRESULT), (w!("MonsterDiveBubble"), bubble_proc)] {
            RegisterClassW(&WNDCLASSW { style: CS_DBLCLKS, lpfnWndProc: Some(f), hInstance: instance.into(), lpszClassName: class, hIcon: icon,
                hCursor: LoadCursorW(None, IDC_HAND)?, ..Default::default() });
        }
        let quiet = WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_LAYERED;
        let h = CreateWindowExW(quiet, w!("MonsterDiveDoom"), w!("Monster Dive"), WS_POPUP, 0, 0, 16 * scale(), 18 * scale(), None, None, instance, None)?;
        let b = CreateWindowExW(quiet | WS_EX_TRANSPARENT, w!("MonsterDiveBubble"), w!("Monster Dive caption"), WS_POPUP, 0, 0, 10, 10, None, None, instance, None)?;
        SetLayeredWindowAttributes(b, COLORREF(0), 235, LWA_ALPHA)?;
        // Not in the pictures the model gets.
        let _ = SetWindowDisplayAffinity(h, WDA_EXCLUDEFROMCAPTURE);
        let _ = SetWindowDisplayAffinity(b, WDA_EXCLUDEFROMCAPTURE);
        DOOM.store(h.0 as isize, Relaxed);
        BUBBLE.store(b.0 as isize, Relaxed);
        place(h, "bottom right");
        draw(h);
        let _ = ShowWindow(h, SW_SHOWNOACTIVATE);

        // Another program (PowerToys Run) may own Alt+Space.
        for (mods, name) in [(MOD_ALT, "Alt+Space"), (MOD_CONTROL | MOD_ALT, "Ctrl+Alt+Space"), (MOD_CONTROL | MOD_SHIFT, "Ctrl+Shift+Space")] {
            if RegisterHotKey(h, 1, mods | MOD_NOREPEAT, VK_SPACE.0 as u32).is_ok() {
                *TALK_KEY.lock() = name;
                break;
            }
        }
        trace::log("talk_key", json!({"key": talk_key()}));

        let mut tray = NOTIFYICONDATAW { cbSize: std::mem::size_of::<NOTIFYICONDATAW>() as u32, hWnd: h, uID: 1,
            uFlags: NIF_ICON | NIF_MESSAGE | NIF_TIP, uCallbackMessage: TRAY, hIcon: icon, ..Default::default() };
        for (to, from) in tray.szTip.iter_mut().zip(format!("Monster Dive: {}", talk_key()).encode_utf16()) {
            *to = from;
        }
        let _ = Shell_NotifyIconW(NIM_ADD, &tray);
        SetTimer(h, 1, 50, None);

        if settings::key().is_none() {
            caption("Welcome! First, your Gemini API key.");
            ask_for_key();
        } else {
            caption(&format!("Tap {} and talk. Tap again to stop.", talk_key()));
        }

        let mut msg = MSG::default();
        while GetMessageW(&mut msg, None, 0, 0).as_bool() {
            let _ = TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        let _ = Shell_NotifyIconW(NIM_DELETE, &tray);
    }
    Ok(())
}
