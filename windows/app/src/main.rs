//! Monster Dive for Windows: talk to your PC in Hindi, English or Hinglish.
#![cfg_attr(windows, windows_subsystem = "windows")]

#[cfg(windows)]
mod audio;
#[cfg(windows)]
mod filedrag;
#[cfg(windows)]
mod hands;
#[cfg(windows)]
mod settings;
#[cfg(windows)]
mod system;
#[cfg(windows)]
mod ui;

#[cfg(not(windows))]
fn main() {
    println!("This app runs on Windows. Build it with windows/build.sh");
}

pub enum Cmd {
    Press,
    /// How long the key was held, in ms.
    Release(u64),
    Toggle,
    Text(String),
    Quit,
}

#[cfg(windows)]
fn main() -> anyhow::Result<()> {
    use windows::{core::w, Win32::{Foundation::{GetLastError, ERROR_ALREADY_EXISTS}, System::Threading::CreateMutexW, UI::HiDpi::*}};
    // Real pixels everywhere, or clicks land in the wrong place on a scaled screen.
    let _ = unsafe { SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2) };
    dive_core::trace::start(settings::dir().join("logs"));
    let args: Vec<String> = std::env::args().skip(1).collect();
    let runtime = tokio::runtime::Builder::new_multi_thread().worker_threads(3).enable_all().build()?;

    // One tool from a command line, for testing: MonsterDive.exe --tool look "{}"
    if args.first().is_some_and(|a| a == "--tool") {
        let name = args.get(1).cloned().unwrap_or_default();
        let given = args.get(2).and_then(|a| serde_json::from_str(a).ok()).unwrap_or(serde_json::json!({}));
        let out = runtime.block_on(async { Ok::<_, anyhow::Error>(hands::PcHands::new()?.one(&name, given).await) })?;
        std::fs::write(settings::dir().join("logs").join("tool.txt"), &out.text)?;
        return Ok(());
    }

    let _only = unsafe { CreateMutexW(None, true, w!("MonsterDiveOneCopy"))? };
    if unsafe { GetLastError() } == ERROR_ALREADY_EXISTS {
        return Ok(());
    }
    dive_core::trace::log("start", serde_json::json!({"version": env!("CARGO_PKG_VERSION")}));
    audio::start();
    let (tx, rx) = tokio::sync::mpsc::unbounded_channel();
    runtime.spawn(engine(rx));
    ui::run(tx)?;
    dive_core::trace::log("quit", serde_json::json!({}));
    runtime.shutdown_timeout(std::time::Duration::from_millis(500));
    Ok(())
}

/// Joins the talk key, the microphone, the voice session and the character.
#[cfg(windows)]
async fn engine(mut commands: tokio::sync::mpsc::UnboundedReceiver<Cmd>) {
    use dive_core::live::{self, In, Show};
    use std::{sync::Arc, time::{Duration, Instant}};
    use tokio::sync::mpsc::{unbounded_channel, UnboundedReceiver, UnboundedSender};
    use ui::Mood;

    let hands: Arc<dyn live::Hands> = match hands::PcHands::new() {
        Ok(h) => Arc::new(h),
        Err(e) => {
            dive_core::trace::log("hands_error", serde_json::json!({"error": e.to_string()}));
            ui::mood(Mood::Error);
            ui::caption("I can't read this PC's screen. The log folder has the reason.");
            return;
        }
    };
    struct Session { to: UnboundedSender<In>, from: UnboundedReceiver<Show>, hands_free: bool, last: Instant, leaving: bool }

    fn open(hands: &Arc<dyn live::Hands>) -> Option<Session> {
        let Some(key) = settings::key() else {
            ui::ask_for_key();
            return None;
        };
        let or = |name: &str, usual: &str| { let v = settings::get(name); if v.is_empty() { usual.to_string() } else { v } };
        let config = live::Config {
            key,
            model: or("model", live::DEFAULT_MODEL),
            voice: or("voice", "Charon"),
            persona: dive_core::prompt::Persona { call_me: or("call_me", "Sir"), language: or("language", "auto") },
        };
        let (to, input) = unbounded_channel();
        let (show, from) = unbounded_channel();
        tokio::spawn(live::run(config, hands.clone(), input, show));
        audio::connect(Some(to.clone()));
        Some(Session { to, from, hands_free: false, last: Instant::now(), leaving: false })
    }
    fn close(s: &mut Option<Session>) {
        if let Some(s) = s.take() {
            let _ = s.to.send(In::Close);
        }
        audio::mic(false);
        audio::connect(None);
        ui::mood(Mood::Idle);
    }

    let mut session: Option<Session> = None;
    let mut tick = tokio::time::interval(Duration::from_millis(200));
    loop {
        tokio::select! {
            c = commands.recv() => match c {
                None | Some(Cmd::Quit) => { close(&mut session); return }
                Some(Cmd::Press) => {
                    if session.as_ref().is_some_and(|s| s.hands_free) {
                        audio::hush();
                        buadive_cursor::emergency_release_all_inputs();
                        close(&mut session);
                        ui::caption("Stopped.");
                        continue;
                    }
                    if session.is_none() { session = open(&hands); }
                    if let Some(s) = &mut session {
                        audio::hush();
                        let _ = s.to.send(In::KeyDown);
                        s.last = Instant::now();
                        audio::mic(true);
                        ui::mood(Mood::Listening);
                        ui::caption("Listening…");
                    }
                }
                Some(Cmd::Release(ms)) => if let Some(s) = &mut session {
                    let _ = s.to.send(In::KeyUp);
                    if ms < 400 {
                        let _ = s.to.send(In::HandsFree);
                        s.hands_free = true;
                    } else {
                        audio::mic(false);
                        ui::mood(Mood::Thinking);
                    }
                },
                Some(Cmd::Toggle) => {
                    if session.as_ref().is_some_and(|s| s.hands_free) {
                        audio::hush();
                        close(&mut session);
                        ui::caption("Stopped.");
                        continue;
                    }
                    if session.is_none() { session = open(&hands); }
                    if let Some(s) = &mut session {
                        let _ = s.to.send(In::HandsFree);
                        s.hands_free = true;
                        s.last = Instant::now();
                        audio::mic(true);
                        ui::mood(Mood::Listening);
                        ui::caption("Listening…");
                    }
                }
                Some(Cmd::Text(t)) => {
                    if session.is_none() { session = open(&hands); }
                    if let Some(s) = &mut session {
                        ui::caption(&t);
                        ui::mood(Mood::Thinking);
                        s.last = Instant::now();
                        let _ = s.to.send(In::Text(t));
                    }
                }
            },
            shown = async { match &mut session { Some(s) => s.from.recv().await, None => std::future::pending().await } } => {
                let Some(s) = &mut session else { continue };
                let rest = if s.hands_free { Mood::Listening } else { Mood::Idle };
                match shown {
                    Some(Show::Connecting) => {}
                    Some(Show::Ready) => {}
                    Some(Show::Audio(pcm)) => { ui::mood(Mood::Speaking); audio::say(&pcm); s.last = Instant::now(); }
                    Some(Show::Interrupted) => audio::hush(),
                    Some(Show::Heard(t)) => { ui::caption(&t); ui::mood(Mood::Thinking); }
                    Some(Show::Said(t)) => ui::caption(&t),
                    Some(Show::Tool(t)) => { ui::mood(Mood::Working); s.last = Instant::now(); ui::caption(&format!("{}…", t.replace('_', " "))); }
                    Some(Show::TurnDone) => if !audio::speaking() { ui::mood(rest) },
                    Some(Show::StopAsked) => { s.leaving = true; audio::mic(false); }
                    Some(Show::Closed(why)) => {
                        close(&mut session);
                        if let Some(why) = why {
                            ui::mood(Mood::Error);
                            ui::caption(&if why.to_lowercase().contains("api key") { "Gemini did not accept the key. Right-click me > Gemini API key.".to_string() } else { format!("Connection problem: {}", why.chars().take(140).collect::<String>()) });
                        }
                    }
                    None => close(&mut session),
                }
            }
            _ = tick.tick() => if let Some(s) = &mut session {
                ui::quiet_after_speaking(if s.hands_free { Mood::Listening } else { Mood::Idle });
                if s.leaving && !audio::speaking() { close(&mut session); continue }
                // Nobody asked for anything for 5 minutes: the microphone goes off by itself.
                if s.last.elapsed() > Duration::from_secs(300) {
                    close(&mut session);
                    ui::caption("Microphone off. Tap the talk key when you need me.");
                }
            }
        }
    }
}
