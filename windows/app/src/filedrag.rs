//! Real file drag and drop: a small tile at the pointer starts a Windows drag with the files,
//! the pointer moves to the place, and Windows says whether the app took them.
use std::{path::PathBuf, time::Duration};
use windows::{
    core::{w, HSTRING, PCWSTR},
    Win32::{
        Foundation::*,
        Graphics::Gdi::{GetStockObject, BLACK_BRUSH, HBRUSH},
        System::{Com::IDataObject, LibraryLoader::GetModuleHandleW, Ole::*},
        UI::{Input::KeyboardAndMouse::*, Shell::*, WindowsAndMessaging::*},
    },
};

unsafe extern "system" fn tile(h: HWND, m: u32, w: WPARAM, l: LPARAM) -> LRESULT {
    unsafe { DefWindowProcW(h, m, w, l) }
}

fn mouse(x: i32, y: i32, flags: MOUSE_EVENT_FLAGS) {
    unsafe {
        let (l, t) = (GetSystemMetrics(SM_XVIRTUALSCREEN), GetSystemMetrics(SM_YVIRTUALSCREEN));
        let (w, h) = (GetSystemMetrics(SM_CXVIRTUALSCREEN).max(2), GetSystemMetrics(SM_CYVIRTUALSCREEN).max(2));
        let grid = |v: i32, size: i32| ((v as i64 * 65536 + 32768) / size as i64) as i32;
        let i = INPUT {
            r#type: INPUT_MOUSE,
            Anonymous: INPUT_0 { mi: MOUSEINPUT { dx: grid(x - l, w), dy: grid(y - t, h), mouseData: 0,
                dwFlags: MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK | MOUSEEVENTF_MOVE | flags, time: 0, dwExtraInfo: 0 } },
        };
        SendInput(&[i], std::mem::size_of::<INPUT>() as i32);
    }
}

/// Blocks until the drop is over. Ok(true) = the app took the files.
pub fn drop_files(files: &[PathBuf], x: i32, y: i32) -> anyhow::Result<bool> {
    let files = files.to_vec();
    // OLE wants a fresh single-threaded apartment.
    std::thread::spawn(move || unsafe {
        OleInitialize(None)?;
        let r = run(&files, x, y);
        OleUninitialize();
        r
    }).join().map_err(|_| anyhow::anyhow!("the drag stopped"))?
}

unsafe fn run(files: &[PathBuf], x: i32, y: i32) -> anyhow::Result<bool> {
    unsafe {
        let mut ids = vec![];
        for f in files {
            let id = ILCreateFromPathW(&HSTRING::from(f.as_os_str()));
            anyhow::ensure!(!id.is_null(), "file not found: {}", f.display());
            ids.push(id as *const Common::ITEMIDLIST);
        }
        let items = SHCreateShellItemArrayFromIDLists(&ids)?;
        let data: IDataObject = items.BindToHandler(None, &BHID_DataObject)?;
        for id in &ids {
            ILFree(Some(*id));
        }
        let mut home = POINT::default();
        let _ = GetCursorPos(&mut home);
        let class = w!("MonsterDiveTile");
        let instance = GetModuleHandleW(None)?;
        RegisterClassW(&WNDCLASSW { lpfnWndProc: Some(tile), hInstance: instance.into(), lpszClassName: class,
            hbrBackground: HBRUSH(GetStockObject(BLACK_BRUSH).0), ..Default::default() });
        // Start a little away from the place, so the app sees the files come in.
        let (sx, sy) = (x - 60, y - 60);
        let hwnd = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, class, PCWSTR::null(), WS_POPUP,
            sx - 14, sy - 14, 28, 28, None, None, instance, None)?;
        let _ = ShowWindow(hwnd, SW_SHOWNOACTIVATE);
        mouse(sx, sy, MOUSE_EVENT_FLAGS(0));
        std::thread::sleep(Duration::from_millis(40));
        mouse(sx, sy, MOUSEEVENTF_LEFTDOWN);
        let mut msg = MSG::default();
        let mut pressed = false;
        for _ in 0..40 {
            while PeekMessageW(&mut msg, None, 0, 0, PM_REMOVE).as_bool() {
                pressed |= msg.message == WM_LBUTTONDOWN;
                DispatchMessageW(&msg);
            }
            if pressed {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        let raw = hwnd.0 as isize;
        let mover = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(120));
            let _ = ShowWindow(HWND(raw as *mut _), SW_HIDE);
            for i in 1..=24 {
                mouse(sx + (x - sx) * i / 24, sy + (y - sy) * i / 24, MOUSE_EVENT_FLAGS(0));
                std::thread::sleep(Duration::from_millis(12));
            }
            // Editors and web pages open their drop place only after a moment.
            for i in 0..10 {
                mouse(x + i % 2, y, MOUSE_EVENT_FLAGS(0));
                std::thread::sleep(Duration::from_millis(60));
            }
            mouse(x, y, MOUSEEVENTF_LEFTUP);
        });
        let result = if pressed { SHDoDragDrop(hwnd, &data, None, DROPEFFECT_COPY | DROPEFFECT_LINK) } else { Ok(DROPEFFECT_NONE) };
        let _ = mover.join();
        let _ = DestroyWindow(hwnd);
        let _ = SetCursorPos(home.x, home.y);
        anyhow::ensure!(pressed, "the drag did not start");
        Ok(result? != DROPEFFECT_NONE)
    }
}
