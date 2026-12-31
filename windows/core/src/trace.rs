//! One line of JSON for everything that happens, so a failure can be read back later.
//! Stays on this computer. Keys and audio are never written.
use parking_lot::Mutex;
use serde_json::{json, Value};
use std::{fs, io::Write, path::PathBuf, sync::OnceLock, time::{SystemTime, UNIX_EPOCH}};

static FILE: OnceLock<Mutex<Option<fs::File>>> = OnceLock::new();

pub fn start(dir: PathBuf) {
    let _ = fs::create_dir_all(&dir);
    let path = dir.join("trace.jsonl");
    // One old file is kept.
    if fs::metadata(&path).is_ok_and(|m| m.len() > 5_000_000) {
        let _ = fs::rename(&path, dir.join("trace.old.jsonl"));
    }
    let _ = FILE.set(Mutex::new(fs::OpenOptions::new().create(true).append(true).open(path).ok()));
}

pub fn now_ms() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0)
}

pub fn log(event: &str, data: Value) {
    let mut row = json!({"t": now_ms(), "e": event});
    if let (Some(row), Value::Object(d)) = (row.as_object_mut(), data) {
        row.extend(d);
    }
    match FILE.get() {
        Some(f) => {
            if let Some(f) = f.lock().as_mut() {
                let _ = writeln!(f, "{row}");
            }
        }
        None => eprintln!("{row}"),
    }
}
