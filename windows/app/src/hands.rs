//! The tools: what Dive can do on this PC. Every result says what was really seen.
use crate::{filedrag, system, ui};
use anyhow::{anyhow, bail, ensure, Result};
use buadive_cursor::{self as cursor, AppCatalog, ScreenResolution, ScreenshotScope, WindowAction};
use buadive_uia::{is_browser_process, UiNode, UiSnapshot, UiaEngine, WindowInfo};
use dive_core::{live::{Hands, Out}, policy, sites, trace};
use futures_util::{future::BoxFuture, FutureExt};
use parking_lot::Mutex;
use serde_json::{json, Value};
use std::{path::{Path, PathBuf}, sync::Arc, time::{Duration, Instant, UNIX_EPOCH}};
use windows::Win32::{Foundation::*, Graphics::Gdi::*, UI::WindowsAndMessaging::*};

#[derive(Clone)]
struct Item {
    name: String,
    role: String,
    center: (i32, i32),
}

struct Inner {
    engine: UiaEngine,
    apps: AppCatalog,
    /// The numbers of the last look.
    seen: Mutex<Vec<Item>>,
    /// The screen area the 0-1000 grid stands for: left, top, width, height.
    area: Mutex<(i32, i32, i32, i32)>,
    opened: Mutex<Option<Instant>>,
}

#[derive(Clone)]
pub struct PcHands(Arc<Inner>);

impl Hands for PcHands {
    fn run(&self, name: String, args: Value) -> BoxFuture<'static, Out> {
        let me = self.clone();
        async move { me.one(&name, args).await }.boxed()
    }
}

async fn block<T: Send + 'static>(f: impl FnOnce() -> Result<T> + Send + 'static) -> Result<T> {
    tokio::task::spawn_blocking(f).await.map_err(|e| anyhow!("{e}"))?
}
/// Waits until the user lets go of Alt, Ctrl, Shift and Win: typing into a held key makes shortcuts.
fn hands_off() {
    use windows::Win32::UI::Input::KeyboardAndMouse::*;
    for _ in 0..60 {
        let held = [VK_MENU, VK_CONTROL, VK_SHIFT, VK_LWIN, VK_RWIN, VK_SPACE].iter().any(|k| unsafe { GetAsyncKeyState(k.0 as i32) } < 0);
        if !held {
            return;
        }
        std::thread::sleep(Duration::from_millis(50));
    }
}
async fn pause(ms: u64) {
    tokio::time::sleep(Duration::from_millis(ms)).await;
}
fn short(s: &str, n: usize) -> String {
    let one = s.split_whitespace().collect::<Vec<_>>().join(" ");
    if one.chars().count() <= n { one } else { one.chars().take(n).collect::<String>() + "…" }
}
fn is_box(n: &UiNode) -> bool {
    matches!(n.role.as_str(), "edit" | "combo" | "doc")
}
fn risky(n: &UiNode) -> Option<String> {
    if is_box(n) {
        return None;
    }
    [n.name.as_str(), n.help.as_deref().unwrap_or("")].into_iter().find(|l| policy::is_consequential(l)).map(|l| short(l, 60))
}
fn front() -> isize {
    unsafe { GetForegroundWindow().0 as isize }
}
fn monitor(hwnd: isize) -> MONITORINFO {
    unsafe {
        let mut i = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
        let _ = GetMonitorInfoW(MonitorFromWindow(HWND(hwnd as *mut _), MONITOR_DEFAULTTONEAREST), &mut i);
        i
    }
}
fn root_at(x: i32, y: i32) -> isize {
    unsafe { GetAncestor(WindowFromPoint(POINT { x, y }), GA_ROOT).0 as isize }
}

impl PcHands {
    pub fn new() -> Result<Self> {
        Ok(PcHands(Arc::new(Inner {
            engine: UiaEngine::start()?,
            apps: AppCatalog::new_indexed(),
            seen: Mutex::new(vec![]),
            area: Mutex::new((0, 0, 1, 1)),
            opened: Mutex::new(None),
        })))
    }

    pub async fn one(&self, name: &str, a: Value) -> Out {
        let s = |k: &str| a[k].as_str().unwrap_or("").trim().to_string();
        let b = |k: &str| a[k].as_bool().unwrap_or(false);
        let n = |k: &str| a[k].as_f64();
        let r: Result<String> = match name {
            "look" => return self.look(b("picture")).await.unwrap_or_else(|e| Out::text(format!("error: {e}"))),
            "stop_listening" => Ok("ok, the microphone turns off after your goodbye".into()),
            "open_app" => self.open_app(&s("name")).await,
            "open_url" => self.open_url(&s("url"), b("new_tab")).await,
            "search" => self.search(&s("site"), &s("query"), b("new_tab")).await,
            "click" => self.click(&s("target"), b("double"), b("right")).await,
            "click_at" => match (n("x"), n("y")) {
                (Some(x), Some(y)) => self.click_at(x, y, b("double"), b("right")).await,
                _ => Err(anyhow!("give x and y")),
            },
            "type_text" => self.type_text(a["text"].as_str().unwrap_or(""), &s("into"), b("submit")).await,
            "press_keys" => self.press(&s("keys")).await,
            "scroll" => self.scroll(&s("direction"), n("amount").unwrap_or(1.0)).await,
            "drag" => match (n("from_x"), n("from_y"), n("to_x"), n("to_y")) {
                (Some(x), Some(y), Some(x2), Some(y2)) => self.drag(self.point(x, y), self.point(x2, y2)).await,
                _ => Err(anyhow!("give from_x, from_y, to_x and to_y")),
            },
            "read_page" => self.read_page(&s("url")).await,
            "switch_tab" => self.switch_tab(&s("name"), a["number"].as_i64()).await,
            "find_files" => block(move || list_files(&a)).await,
            "open_files" => self.open_files(a.clone()).await,
            "drag_files" => self.drag_files(a.clone()).await,
            "window" => self.window(&s("action"), &s("app")).await,
            "system" => { let action = s("action"); block(move || system::system(&action, &a)).await }
            "media" => { let action = s("action"); block(move || system::media(&action)).await }
            "seek_video" => block(move || system::seek(&a)).await,
            "move_character" => { ui::move_to(&s("position")); Ok("✓ moved".into()) }
            other => Err(anyhow!("there is no tool {other}")),
        };
        Out::text(r.unwrap_or_else(|e| format!("error: {e}")))
    }

    fn point(&self, x: f64, y: f64) -> (i32, i32) {
        let (l, t, w, h) = *self.0.area.lock();
        (l + (x.clamp(0.0, 1000.0) * w as f64 / 1000.0) as i32, t + (y.clamp(0.0, 1000.0) * h as f64 / 1000.0) as i32)
    }

    async fn snap(&self, max: usize) -> Result<UiSnapshot> {
        self.0.engine.snapshot_foreground(max).await
    }

    async fn now_in_front(&self) -> String {
        self.0.engine.foreground_window_info().await.map(|w| format!("in front now: \"{}\"", short(&w.title, 70))).unwrap_or_default()
    }

    /// The user's yes for something that sends, pays or deletes.
    async fn allowed(&self, what: String) -> Result<()> {
        let window = front();
        ui::caption("Waiting for your Yes or No…");
        let yes = block(move || Ok(ui::confirm(&what))).await?;
        ensure!(yes, "NOT DONE: the user pressed No. Stop here and do not try another way.");
        let _ = cursor::focus_window_by_hwnd(window);
        pause(250).await;
        ensure!(front() == window, "NOT DONE: the window changed while the user answered. Look again.");
        Ok(())
    }

    /// Waits until a window or page that was just opened has something on it.
    async fn settle(&self) {
        for _ in 0..8 {
            if self.0.opened.lock().is_none_or(|t| t.elapsed() > Duration::from_secs(5)) {
                return;
            }
            if self.snap(60).await.is_ok_and(|s| s.nodes.iter().filter(|n| n.is_interactive()).count() > 14) {
                return;
            }
            pause(400).await;
        }
    }

    async fn look(&self, picture: bool) -> Result<Out> {
        self.settle().await;
        let s = self.snap(220).await?;
        let r = monitor(s.window.hwnd).rcMonitor;
        *self.0.area.lock() = (r.left, r.top, (r.right - r.left).max(1), (r.bottom - r.top).max(1));
        let (l, t, w, h) = *self.0.area.lock();
        let mut text = format!("front window: {} \"{}\"\n", s.window.process_name, short(&s.window.title, 90));
        let others: Vec<String> = s.open_windows.iter().filter(|o| o.hwnd != s.window.hwnd).take(8).map(|o| format!("\"{}\"", short(&o.title, 40))).collect();
        if !others.is_empty() {
            text += &format!("other windows: {}\n", others.join(", "));
        }
        if !s.browser_tabs.is_empty() {
            let tabs: Vec<String> = s.browser_tabs.iter().take(20).map(|t| format!("{}\"{}\"", if t.is_selected { "*" } else { "" }, short(&t.title, 34))).collect();
            text += &format!("tabs: {}\n", tabs.join(", "));
        }
        let mut seen = vec![];
        for n in &s.nodes {
            let (x, y) = n.center();
            if (n.name.trim().is_empty() && !n.is_interactive()) || n.rect.is_empty() || x < l || y < t || x > l + w || y > t + h {
                continue;
            }
            seen.push(Item { name: n.name.clone(), role: n.role.clone(), center: (x, y) });
            let value = n.value.as_deref().filter(|v| !v.is_empty() && !n.is_protected && *v != n.name).map(|v| format!(" = \"{}\"", short(v, 60))).unwrap_or_default();
            let help = n.help.as_deref().filter(|_| n.name.trim().is_empty()).map(|v| format!(" ({})", short(v, 40))).unwrap_or_default();
            let state = n.state.as_deref().map(|v| format!(" [{v}]")).unwrap_or_default();
            text += &format!("#{} {} \"{}\"{help}{value}{state}{} ({},{})\n", seen.len(), n.role, short(&n.name, 80),
                if n.has_focus { " <- cursor is here" } else { "" }, (x - l) * 1000 / w, (y - t) * 1000 / h);
            if seen.len() >= 170 {
                text += "(more below: scroll)\n";
                break;
            }
        }
        let thin = s.nodes.iter().filter(|n| n.is_interactive()).count() < 8;
        *self.0.seen.lock() = seen;
        let jpeg = if picture || thin {
            block(|| cursor::capture_screenshot(ScreenResolution::P720, ScreenshotScope::Screen, &[])).await
                .map_err(|e| trace::log("picture_error", json!({"error": e.to_string()}))).ok()
        } else {
            None
        };
        if let Some(j) = &jpeg {
            *self.0.area.lock() = (j.orig_left, j.orig_top, j.orig_width.max(1), j.orig_height.max(1));
        }
        Ok(Out { text, jpeg: jpeg.map(|j| j.base64_data) })
    }

    /// The control a name or #number means, as it is on the screen right now.
    async fn find(&self, target: &str) -> Result<(isize, UiNode)> {
        let s = self.snap(260).await?;
        let node = if let Some(i) = target.trim().strip_prefix('#').and_then(|d| d.trim().parse::<usize>().ok()) {
            let old = self.0.seen.lock().get(i.wrapping_sub(1)).cloned().ok_or_else(|| anyhow!("there is no {target} in the last look; look again"))?;
            let far = |n: &UiNode| { let c = n.center(); (c.0 - old.center.0).abs() + (c.1 - old.center.1).abs() };
            // The page may have moved since the look: the same name wins, the nearest one of them.
            s.nodes.iter().filter(|n| n.role == old.role && n.name == old.name && (!old.name.trim().is_empty() || far(n) < 24)).min_by_key(|n| far(n)).cloned()
                .ok_or_else(|| anyhow!("{target} \"{}\" is not on the screen any more; look again", short(&old.name, 40)))?
        } else {
            s.find_node(None, Some(target)).cloned().ok_or_else(|| anyhow!("no \"{target}\" on the screen; look and use a #number"))?
        };
        Ok((s.window.hwnd, node))
    }

    async fn click(&self, target: &str, double: bool, right: bool) -> Result<String> {
        ensure!(!target.is_empty(), "what should be clicked?");
        let (mut window, mut node) = self.find(target).await?;
        ensure!(node.is_enabled, "\"{}\" is greyed out right now", short(&node.name, 50));
        if let Some(label) = risky(&node).filter(|_| !right) {
            let page = self.now_in_front().await;
            self.allowed(format!("Dive wants to press \"{label}\"\n({page})")).await?;
            // It may have moved while the user was reading.
            let name = node.name.clone();
            (window, node) = self.find(target).await?;
            ensure!(node.name == name, "the button changed while the user answered; look again");
        }
        let (x, y) = node.center();
        let name = short(&node.name, 60);
        if let Err(e) = block(move || { hands_off(); cursor::mouse_click(window, x, y, right, double) }).await {
            // Something lies over it: press it through Windows' own accessibility.
            ensure!(!right && !double, "{e}");
            self.0.engine.invoke(&node.id).await.map_err(|_| e)?;
        }
        pause(350).await;
        Ok(format!("clicked {} \"{name}\"; {}. NOT CONFIRMED: look to see what it did", node.role, self.now_in_front().await))
    }

    async fn click_at(&self, gx: f64, gy: f64, double: bool, right: bool) -> Result<String> {
        let (x, y) = self.point(gx, gy);
        if !right {
            let s = self.snap(260).await?;
            let under: Vec<&UiNode> = s.nodes.iter().filter(|n| n.is_interactive() && n.rect.contains_point(x, y)).collect();
            let what = under.iter().find_map(|n| risky(n)).or_else(|| {
                // A button nobody can read, on a page about money or messages.
                let page = s.window.title.to_lowercase();
                let unnamed = under.iter().min_by_key(|n| n.rect.area()).is_none_or(|n| n.name.trim().is_empty() && !is_box(n));
                (unnamed && ["checkout", "payment", "pay ", "order", "whatsapp", "gmail", "messenger"].iter().any(|w| page.contains(w)))
                    .then(|| "a button without a name".to_string())
            });
            if let Some(what) = what {
                let page = self.now_in_front().await;
                self.allowed(format!("Dive wants to press \"{what}\"\n({page})")).await?;
            }
        }
        block(move || { hands_off(); cursor::mouse_click(root_at(x, y), x, y, right, double) }).await?;
        pause(350).await;
        Ok(format!("clicked at that point; {}. NOT CONFIRMED: look to see what it did", self.now_in_front().await))
    }

    async fn type_text(&self, text: &str, into: &str, submit: bool) -> Result<String> {
        if !into.is_empty() {
            let (_, node) = self.find(into).await?;
            ensure!(is_box(&node) || node.role == "group" || node.role == "custom", "\"{}\" is a {}, not a text field; look and choose the field", short(&node.name, 40), node.role);
            let (window, (x, y)) = (root_at(node.center().0, node.center().1), node.center());
            block(move || cursor::mouse_click(window, x, y, false, false)).await?;
            pause(200).await;
        }
        let field = self.0.engine.query_focused().await.ok().flatten();
        ensure!(!field.as_ref().is_some_and(|f| f.is_protected), "this is a password field. The user types passwords, not you. Tell them.");
        let w = self.0.engine.foreground_window_info().await?;
        let shell = policy::is_shell(&w.process_name, &w.title);
        let message = field.as_ref().is_some_and(|f| policy::is_message_field(&f.name));
        let enters = submit || text.contains('\n');
        if shell && enters {
            self.allowed(format!("Dive wants to run this command:\n\n{}", text.chars().take(600).collect::<String>())).await?;
        }
        let (t, soft) = (text.to_string(), message);
        block(move || {
            hands_off();
            if soft {
                // In a chat, Enter sends: a new line is Shift+Enter.
                for (i, line) in t.split('\n').enumerate() {
                    if i > 0 {
                        cursor::send_hotkey("shift+enter")?;
                    }
                    cursor::type_unicode_text(line)?;
                }
                Ok(())
            } else {
                cursor::type_unicode_text(&t)
            }
        }).await?;
        pause(200).await;
        let after = self.0.engine.query_focused().await.ok().flatten();
        let squash = |s: &str| s.split_whitespace().collect::<String>();
        let shown = after.as_ref().and_then(|f| f.value.as_deref()).is_some_and(|v| !text.trim().is_empty() && squash(v).contains(&squash(text)));
        let mut said = if shown { "✓ SEEN ON SCREEN: the text is in the field".to_string() } else { "typed, NOT CONFIRMED (the field does not show its text to Dive; look)".to_string() };
        if submit {
            if message || (field.is_none() && !is_browser_process(&w.process_name)) {
                let label = field.as_ref().map(|f| short(&f.name, 40)).unwrap_or_else(|| "this window".into());
                self.allowed(format!("Send this? ({label}, {})\n\n{}", short(&w.title, 60), text.chars().take(600).collect::<String>())).await?;
            }
            block(|| cursor::send_hotkey("enter")).await?;
            *self.0.opened.lock() = Some(Instant::now());
            pause(500).await;
            said += &format!("; pressed Enter; {}", self.now_in_front().await);
        }
        Ok(said)
    }

    async fn press(&self, keys: &str) -> Result<String> {
        let keys = keys.to_lowercase().replace("command", "ctrl").replace("cmd", "ctrl").replace("option", "alt").replace("return", "enter").replace(' ', "");
        let keys = if keys.is_empty() { "space".to_string() } else { keys };
        let w = self.0.engine.foreground_window_info().await?;
        if policy::risky_keys(&keys) {
            self.allowed(format!("Dive wants to press {keys} in \"{}\"\n(this can send or delete)", short(&w.title, 60))).await?;
        } else if keys == "enter" || keys == "space" {
            let f = self.0.engine.query_focused().await.ok().flatten();
            let why = match &f {
                _ if keys == "enter" && policy::is_shell(&w.process_name, &w.title) => Some("run the command that is typed there".to_string()),
                Some(f) if keys == "enter" && policy::is_message_field(&f.name) => Some(format!("send what is typed in \"{}\": {}", short(&f.name, 40), short(f.value.as_deref().unwrap_or(""), 300))),
                Some(f) => risky(f).map(|l| format!("press \"{l}\"")),
                None if keys == "enter" => Some("press Enter (Dive can't see what it will do)".to_string()),
                None => None,
            };
            if let Some(why) = why {
                self.allowed(format!("In \"{}\", Dive wants to {why}", short(&w.title, 60))).await?;
            }
        }
        let k = keys.clone();
        block(move || { hands_off(); cursor::send_hotkey(&k) }).await?;
        pause(300).await;
        Ok(format!("pressed {keys}; {}", self.now_in_front().await))
    }

    async fn scroll(&self, direction: &str, amount: f64) -> Result<String> {
        let w = self.0.engine.foreground_window_info().await?;
        let (x, y) = w.rect.center();
        let direction = if direction.is_empty() { "down".to_string() } else { direction.to_lowercase() };
        let ticks = (amount * 7.0).round().clamp(1.0, 40.0) as i32;
        let d = direction.clone();
        block(move || {
            let mut left = ticks;
            while left > 0 {
                cursor::mouse_scroll(w.hwnd, (x, y), &d, left.min(12))?;
                left -= 12;
            }
            Ok(())
        }).await?;
        pause(350).await;
        Ok(format!("scrolled {direction}"))
    }

    async fn drag(&self, from: (i32, i32), to: (i32, i32)) -> Result<String> {
        block(move || cursor::mouse_drag(root_at(from.0, from.1), from.0, from.1, to.0, to.1)).await?;
        pause(300).await;
        Ok("dragged. NOT CONFIRMED: look to see where it is now".into())
    }

    async fn read_page(&self, url: &str) -> Result<String> {
        if !url.is_empty() {
            self.open_url(url, true).await?;
            pause(1500).await;
        }
        self.settle().await;
        let s = self.snap(700).await?;
        let mut out = format!("\"{}\"\n", short(&s.window.title, 90));
        let mut last = String::new();
        for n in &s.nodes {
            let t = short(&n.name, 300);
            if t.is_empty() || t == last || n.is_protected {
                continue;
            }
            out += &t;
            out.push('\n');
            last = t;
            if out.len() > 14_000 {
                out += "(cut here: scroll and read again for more)";
                break;
            }
        }
        Ok(out)
    }

    // MARK: apps, sites, tabs

    async fn windows(&self) -> Vec<WindowInfo> {
        self.0.engine.list_windows().await.unwrap_or_default().into_iter().filter(|w| !w.title.trim().is_empty() && !buadive_uia::is_self_window(w)).collect()
    }

    /// An open window of the app the user named.
    async fn window_of(&self, app: &str) -> Option<WindowInfo> {
        let q = app.trim().to_lowercase();
        let flat = q.replace(' ', "");
        if flat.is_empty() {
            return None;
        }
        let known = match q.as_str() {
            "edge" | "microsoft edge" => "msedge",
            "chrome" | "google chrome" => "chrome",
            "vscode" | "vs code" | "visual studio code" => "code",
            "file explorer" | "files" | "explorer" => "explorer",
            "word" => "winword",
            "powerpoint" => "powerpnt",
            _ => flat.as_str(),
        };
        self.windows().await.into_iter().find(|w| {
            let p = w.process_name.to_lowercase();
            let p = p.trim_end_matches(".exe").to_string();
            let last = w.title.rsplit(['-', '\u{2013}', '\u{2014}']).next().unwrap_or("").trim().to_lowercase();
            p == known || p.starts_with(&format!("{known}.")) || last == q || (w.title.to_lowercase() == q)
        })
    }

    async fn wait_front(&self, before: isize) -> String {
        *self.0.opened.lock() = Some(Instant::now());
        for _ in 0..25 {
            pause(200).await;
            if front() != before && front() != 0 {
                pause(300).await;
                return format!("✓ SEEN ON SCREEN: {}", self.now_in_front().await);
            }
        }
        format!("asked Windows to open it, NOT CONFIRMED yet: {}", self.now_in_front().await)
    }

    /// Puts a window in front and checks that it really is there: typing must never land in another one.
    async fn bring(&self, hwnd: isize) -> Result<()> {
        for _ in 0..3 {
            let _ = cursor::focus_window_by_hwnd(hwnd);
            for _ in 0..6 {
                pause(100).await;
                if front() == hwnd {
                    return Ok(());
                }
            }
        }
        bail!("NOT DONE: Windows did not put that window in front ({}). Nothing was typed or dropped.", self.now_in_front().await)
    }

    async fn open_app(&self, name: &str) -> Result<String> {
        ensure!(!name.is_empty(), "which app?");
        ensure!(!name.contains(['\\', '/', ':', '%']), "give the app's name, not a path");
        if let Some(w) = self.window_of(name).await {
            self.bring(w.hwnd).await?;
            pause(200).await;
            return Ok(format!("✓ it was open already; {}", self.now_in_front().await));
        }
        let before = front();
        let apps = self.0.apps.clone();
        let q = name.to_string();
        let started = block(move || {
            // The best match must really be that name: a wrong app is worse than none.
            let known = !apps.launch_targets(&q).is_empty() && apps.search(Some(&q), 1).first().is_none_or(|a| {
                let (n, l) = (a.name.to_lowercase(), q.to_lowercase());
                n.contains(&l) || l.contains(&n) || sites::distance(&n, &l) <= 0.34
            });
            if known { apps.launch_app(&q, None).map(Some) } else { Ok(None) }
        }).await;
        if let Ok(Some(_)) = started {
            *self.0.opened.lock() = Some(Instant::now());
            // Only a window of that app counts, not just any new window in front.
            for _ in 0..30 {
                pause(200).await;
                if let Some(w) = self.window_of(name).await {
                    self.bring(w.hwnd).await?;
                    return Ok(format!("✓ SEEN ON SCREEN: {}", self.now_in_front().await));
                }
            }
            let changed = if front() != before { "another window came to the front" } else { "nothing new came to the front" };
            return Ok(format!("asked Windows to open {name}, NOT CONFIRMED: {changed}; {}. Look before you type.", self.now_in_front().await));
        }
        let site = if name.eq_ignore_ascii_case("whatsapp") { "whatsapp web" } else { name };
        if sites::home(site).is_some() {
            return self.open_url(site, false).await;
        }
        bail!("no app called \"{name}\" on this PC")
    }

    async fn open_url(&self, url: &str, new_tab: bool) -> Result<String> {
        ensure!(!url.is_empty(), "which address?");
        let home = sites::home(url);
        if let (Some(_), false) = (home, new_tab) {
            if let Ok(done) = self.switch_tab(&sites::key(url).replace("whatsapp web", "whatsapp"), None).await {
                return Ok(done);
            }
        }
        let full = match home {
            Some(h) => h.to_string(),
            None if url.starts_with("https://") || url.starts_with("http://") => url.to_string(),
            None => { ensure!(url.contains('.') && !url.contains(':'), "\"{url}\" is not a web address; use search"); format!("https://{url}") }
        };
        let before = self.0.engine.foreground_window_info().await.map(|w| w.title).unwrap_or_default();
        block(move || AppCatalog::open_url(&full)).await?;
        *self.0.opened.lock() = Some(Instant::now());
        for _ in 0..30 {
            pause(250).await;
            let w = self.0.engine.foreground_window_info().await?;
            if is_browser_process(&w.process_name) && w.title != before && !["new tab", "untitled"].iter().any(|t| w.title.to_lowercase().starts_with(t)) {
                return Ok(format!("✓ SEEN ON SCREEN: \"{}\"", short(&w.title, 80)));
            }
        }
        Ok(format!("the page is opening, NOT CONFIRMED yet; {}", self.now_in_front().await))
    }

    async fn search(&self, site: &str, query: &str, new_tab: bool) -> Result<String> {
        ensure!(!query.is_empty(), "search for what?");
        let key = sites::key(site);
        if ["here", "this page", "this tab", "current", "current page"].contains(&key.as_str()) {
            let s = self.snap(260).await?;
            let field = s.nodes.iter().find(|n| is_box(n) && n.role != "doc" && { let l = n.name.to_lowercase(); (l.contains("search") || l.contains("खोज")) && !l.contains("address") })
                .ok_or_else(|| anyhow!("this page shows no search box. Look, then press its search icon."))?;
            let (w, (x, y)) = (s.window.hwnd, field.center());
            let q = query.to_string();
            block(move || {
                cursor::mouse_click(w, x, y, false, false)?;
                std::thread::sleep(Duration::from_millis(250));
                cursor::send_hotkey("ctrl+a")?;
                cursor::type_unicode_text(&q)?;
                std::thread::sleep(Duration::from_millis(150));
                cursor::send_hotkey("enter")
            }).await?;
            *self.0.opened.lock() = Some(Instant::now());
            pause(900).await;
            return Ok(format!("searched with the page's own box; {}", self.now_in_front().await));
        }
        let url = sites::search(site, query);
        // The site is open already: use its tab instead of a new one.
        if !new_tab && sites::home(&key).is_some() && !["google", "maps", "flights"].contains(&key.as_str()) && self.switch_tab(&key, None).await.is_ok() {
            let w = self.0.engine.foreground_window_info().await?;
            if is_browser_process(&w.process_name) {
                let u = url.clone();
                block(move || {
                    cursor::send_hotkey("ctrl+l")?;
                    std::thread::sleep(Duration::from_millis(150));
                    cursor::type_unicode_text(&u)?;
                    std::thread::sleep(Duration::from_millis(80));
                    cursor::send_hotkey("delete")?; // the browser's own suggestion after the address
                    cursor::send_hotkey("enter")
                }).await?;
                *self.0.opened.lock() = Some(Instant::now());
                pause(1200).await;
                return Ok(format!("searched in the tab that was open; {}", self.now_in_front().await));
            }
        }
        self.open_url(&url, true).await
    }

    async fn switch_tab(&self, name: &str, number: Option<i64>) -> Result<String> {
        let mut browsers: Vec<WindowInfo> = self.windows().await.into_iter().filter(|w| is_browser_process(&w.process_name)).collect();
        ensure!(!browsers.is_empty(), "no browser is open");
        let f = front();
        browsers.sort_by_key(|w| w.hwnd != f);
        if let Some(n) = number.filter(|n| *n != 0) {
            let w = &browsers[0];
            let tabs = self.0.engine.list_browser_tabs(w.hwnd).await?;
            let i = if n < 0 { tabs.len() as i64 + n } else { n - 1 };
            let tab = usize::try_from(i).ok().and_then(|i| tabs.get(i)).ok_or_else(|| anyhow!("that window has only {} tabs", tabs.len()))?;
            self.bring(w.hwnd).await?;
            if (1..=8).contains(&n) || n == -1 {
                let key = if n == -1 { "ctrl+9".to_string() } else { format!("ctrl+{n}") };
                block(move || cursor::send_hotkey(&key)).await?;
            } else {
                self.0.engine.activate_browser_tab(w.hwnd, vec![tab.title.clone()]).await?;
            }
            pause(350).await;
            return Ok(format!("✓ tab {n}; {}", self.now_in_front().await));
        }
        ensure!(!name.is_empty(), "which tab?");
        for w in &browsers {
            if let Some(tab) = self.0.engine.activate_browser_tab(w.hwnd, vec![name.to_string()]).await? {
                self.bring(w.hwnd).await?;
                pause(250).await;
                return Ok(format!("✓ switched to the tab \"{}\"", short(&tab.title, 70)));
            }
        }
        bail!("no open tab is called \"{name}\"")
    }

    async fn window(&self, action: &str, app: &str) -> Result<String> {
        let action = action.to_lowercase().replace([' ', '-'], "_");
        if action == "minimize_all" {
            block(|| cursor::send_hotkey("win+d")).await?;
            return Ok("✓ showing the desktop".into());
        }
        let hwnd = if app.is_empty() { front() } else {
            match self.window_of(app).await {
                Some(w) => w.hwnd,
                None if action != "close" && action != "minimize" => { self.open_app(app).await?; self.window_of(app).await.map(|w| w.hwnd).unwrap_or_else(front) }
                None => bail!("{app} has no open window"),
            }
        };
        let simple = match action.as_str() {
            "focus" => Some(WindowAction::Focus),
            "minimize" => Some(WindowAction::Minimize),
            "maximize" | "full" => Some(WindowAction::Maximize),
            "restore" => Some(WindowAction::Restore),
            "close" => Some(WindowAction::Close),
            _ => None,
        };
        if let Some(s) = simple {
            cursor::manage_window_hwnd(hwnd, s)?;
            pause(300).await;
            return Ok(format!("{action} done; {}", self.now_in_front().await));
        }
        let a = monitor(hwnd).rcWork;
        let (w, h) = (a.right - a.left, a.bottom - a.top);
        let (x, y, cw, ch) = match action.as_str() {
            "left_half" => (0, 0, w / 2, h),
            "right_half" => (w / 2, 0, w / 2, h),
            "top_half" => (0, 0, w, h / 2),
            "bottom_half" => (0, h / 2, w, h / 2),
            "top_left" => (0, 0, w / 2, h / 2),
            "top_right" => (w / 2, 0, w / 2, h / 2),
            "bottom_left" => (0, h / 2, w / 2, h / 2),
            "bottom_right" => (w / 2, h / 2, w / 2, h / 2),
            "center" => (w / 6, h / 10, w * 2 / 3, h * 4 / 5),
            other => bail!("unknown window action {other}"),
        };
        cursor::manage_window_hwnd(hwnd, WindowAction::Restore)?;
        pause(150).await;
        unsafe {
            let hw = HWND(hwnd as *mut _);
            // Windows 11 windows have an invisible 7-pixel edge on three sides.
            SetWindowPos(hw, HWND_TOP, a.left + x - 7, a.top + y, cw + 14, ch + 7, SWP_SHOWWINDOW)?;
            let mut r = RECT::default();
            GetWindowRect(hw, &mut r)?;
            let near = (r.left - (a.left + x - 7)).abs() < 40 && (r.top - (a.top + y)).abs() < 40;
            Ok(if near { format!("✓ {}", action.replace('_', " ")) } else { "✗ NOT DONE: this window does not let itself be moved there".into() })
        }
    }

    // MARK: files

    async fn open_files(&self, a: Value) -> Result<String> {
        let before = front();
        let only_folder = a["names"].as_array().is_none_or(Vec::is_empty) && a["kind"].as_str().unwrap_or("").is_empty() && a["newest"].as_i64().unwrap_or(0) == 0;
        let (folder, files) = block(move || pick(&a)).await?;
        if only_folder {
            let p = folder.to_string_lossy().into_owned();
            block(move || AppCatalog::open_path(&p)).await?;
            return Ok(format!("{}: {}", folder.display(), self.wait_front(before).await));
        }
        ensure!(files.len() <= 10, "that is {} files; open at most 10 at once", files.len());
        for f in files.iter().filter(|f| policy::is_program(&f.to_string_lossy())) {
            self.allowed(format!("Dive wants to start this program:\n{}", f.display())).await?;
        }
        let names: Vec<String> = files.iter().map(|f| file_name(f)).collect();
        block(move || { for f in &files { AppCatalog::open_path(&f.to_string_lossy())?; } Ok(()) }).await?;
        Ok(format!("{}: {}", names.join(", "), self.wait_front(before).await))
    }

    async fn drag_files(&self, a: Value) -> Result<String> {
        let (app, x, y) = (a["app"].as_str().unwrap_or("").to_string(), a["x"].as_f64(), a["y"].as_f64());
        let (_, files) = block(move || pick(&a)).await?;
        ensure!(files.len() <= 40, "that is {} files; drag at most 40 at once", files.len());
        if !app.is_empty() {
            let w = self.window_of(&app).await.ok_or_else(|| anyhow!("{app} has no open window; open it first"))?;
            self.bring(w.hwnd).await?;
        }
        let w = self.0.engine.foreground_window_info().await?;
        let (px, py) = match (x, y) { (Some(x), Some(y)) => self.point(x, y), _ => w.rect.center() };
        let count = files.len();
        let took = block(move || filedrag::drop_files(&files, px, py)).await?;
        pause(500).await;
        Ok(if took { format!("✓ \"{}\" took {count} file(s). Look to see where they are.", short(&w.title, 60)) }
            else { format!("✗ NOT DONE: \"{}\" did not take the files at that place. Look with picture true and give x and y of the place that takes files.", short(&w.title, 60)) })
    }
}

fn file_name(p: &Path) -> String {
    p.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default()
}

fn children(dir: &Path) -> Vec<PathBuf> {
    std::fs::read_dir(dir).map(|d| d.flatten().map(|e| e.path()).filter(|p| { let n = file_name(p); !n.starts_with('.') && !n.eq_ignore_ascii_case("AppData") && !n.eq_ignore_ascii_case("desktop.ini") }).collect()).unwrap_or_default()
}

/// The user's own folders; with OneDrive on, Desktop and Documents live inside it.
fn roots() -> Vec<PathBuf> {
    let home = AppCatalog::resolve_known_path("home");
    let bases: Vec<PathBuf> = std::iter::once(home.clone()).chain(std::env::var_os("OneDrive").map(PathBuf::from)).collect();
    ["Downloads", "Desktop", "Documents", "Videos", "Pictures", "Music"].iter()
        .flat_map(|n| bases.iter().map(move |b| b.join(n))).filter(|p| p.is_dir()).chain(std::iter::once(home)).collect()
}

/// "Boom Plus Bold" finds "Doom + Board".
fn folder(spoken: &str) -> Result<PathBuf> {
    let s = spoken.trim().trim_matches('"');
    ensure!(!s.is_empty(), "which folder?");
    let p = PathBuf::from(s);
    if p.is_absolute() && p.is_dir() {
        let hidden = p.components().any(|c| { let c = c.as_os_str().to_string_lossy().to_lowercase(); c.starts_with('.') || c == "appdata" || c == "windows" });
        ensure!(!hidden, "that is not one of the user's own folders");
        return Ok(p);
    }
    let mut parts = s.split(['/', '\\']).map(str::trim).filter(|p| !p.is_empty());
    let first = parts.next().ok_or_else(|| anyhow!("which folder?"))?;
    let all = roots();
    let known = match first.to_lowercase().as_str() {
        "docs" => "documents".to_string(),
        "photos" => "pictures".to_string(),
        "download" => "downloads".to_string(),
        o => o.trim_end_matches(" folder").to_string(),
    };
    let best = |name: &str, among: Vec<PathBuf>| {
        among.into_iter().filter(|p| p.is_dir()).map(|p| (sites::distance(name, &file_name(&p)), p)).filter(|(d, _)| *d <= 0.34).min_by(|a, b| a.0.total_cmp(&b.0)).map(|(_, p)| p)
    };
    let mut at = all.iter().find(|r| file_name(r).to_lowercase() == known).cloned()
        .or_else(|| best(first, all.iter().flat_map(|r| children(r)).collect()))
        .or_else(|| best(first, all.iter().flat_map(|r| children(r)).filter(|p| p.is_dir()).take(400).flat_map(|r| children(&r)).collect()))
        .ok_or_else(|| anyhow!("no folder like \"{first}\" in Downloads, Desktop, Documents, Videos, Pictures or Music"))?;
    for part in parts {
        at = best(part, children(&at)).ok_or_else(|| anyhow!("no folder like \"{part}\" in {}", at.display()))?;
    }
    Ok(at)
}

fn is_kind(p: &Path, kind: &str) -> bool {
    let ext = p.extension().map(|e| e.to_string_lossy().to_lowercase()).unwrap_or_default();
    match kind {
        "" => true,
        "folder" => p.is_dir(),
        "video" | "videos" => ["mp4", "mov", "mkv", "avi", "webm", "m4v", "wmv"].contains(&ext.as_str()),
        "image" | "images" | "photo" | "photos" => ["jpg", "jpeg", "png", "webp", "gif", "heic", "bmp"].contains(&ext.as_str()),
        "audio" => ["mp3", "wav", "m4a", "aac", "flac", "ogg"].contains(&ext.as_str()),
        k => ext == k.trim_start_matches('.'),
    }
}

/// The folder and the files that the request means.
fn pick(a: &Value) -> Result<(PathBuf, Vec<PathBuf>)> {
    let dir = folder(a["folder"].as_str().unwrap_or(""))?;
    let kind = a["kind"].as_str().unwrap_or("").to_lowercase();
    let mut files: Vec<PathBuf> = children(&dir).into_iter().filter(|p| is_kind(p, &kind)).collect();
    let names: Vec<String> = a["names"].as_array().into_iter().flatten().filter_map(|n| n.as_str().map(str::to_string)).collect();
    if !names.is_empty() {
        let mut chosen = vec![];
        for n in &names {
            let stem = |p: &PathBuf| p.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
            let hit = files.iter().find(|p| file_name(p).eq_ignore_ascii_case(n)).or_else(|| {
                files.iter().map(|p| (sites::distance(n, &stem(p)).min(sites::distance(n, &file_name(p))), p)).filter(|(d, _)| *d <= 0.3).min_by(|a, b| a.0.total_cmp(&b.0)).map(|(_, p)| p)
            });
            chosen.push(hit.cloned().ok_or_else(|| anyhow!("no file like \"{n}\" in {}", dir.display()))?);
        }
        files = chosen;
    }
    let time = |p: &PathBuf| p.metadata().and_then(|m| m.modified()).ok().and_then(|t| t.duration_since(UNIX_EPOCH).ok()).map(|d| d.as_secs()).unwrap_or(0);
    if let Some(n) = a["newest"].as_u64().filter(|n| *n > 0) {
        files.sort_by_key(|p| std::cmp::Reverse(time(p)));
        files.truncate(n as usize);
    } else if names.is_empty() {
        files.sort_by_key(|p| file_name(p).to_lowercase());
    }
    let asked = !names.is_empty() || !kind.is_empty();
    ensure!(!files.is_empty() || !asked, "nothing like that in {}", dir.display());
    Ok((dir, files))
}

fn list_files(a: &Value) -> Result<String> {
    let (dir, files) = pick(a)?;
    let mut out = format!("{} ({} items)\n", dir.display(), files.len());
    for f in files.iter().take(60) {
        let size = f.metadata().map(|m| m.len()).unwrap_or(0);
        out += &if f.is_dir() { format!("[folder] {}\n", file_name(f)) } else { format!("{} ({:.1} MB)\n", file_name(f), size as f64 / 1e6) };
    }
    if files.len() > 60 {
        out += "(only the first 60 are shown)\n";
    }
    Ok(out)
}
