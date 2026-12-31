//! Settings in %APPDATA%\Monster Dive; the Gemini key only in the Windows Credential Manager.
use serde_json::{json, Value};
use std::path::PathBuf;
use windows::{core::{HSTRING, PCWSTR, PWSTR}, Win32::Security::Credentials::*};

pub fn dir() -> PathBuf {
    std::env::var_os("APPDATA").map(PathBuf::from).unwrap_or_else(std::env::temp_dir).join("Monster Dive")
}

pub fn get(name: &str) -> String {
    std::fs::read(dir().join("settings.json")).ok()
        .and_then(|b| serde_json::from_slice::<Value>(&b).ok())
        .and_then(|v| v[name].as_str().map(str::to_string))
        .unwrap_or_default()
}

pub fn set(name: &str, value: &str) {
    let path = dir().join("settings.json");
    let mut all = std::fs::read(&path).ok().and_then(|b| serde_json::from_slice::<Value>(&b).ok()).filter(Value::is_object).unwrap_or(json!({}));
    all[name] = json!(value);
    let _ = std::fs::create_dir_all(dir());
    let _ = std::fs::write(path, serde_json::to_vec_pretty(&all).unwrap_or_default());
}

const KEY_NAME: &str = "Monster Dive/GEMINI_API_KEY";

pub fn key() -> Option<String> {
    unsafe {
        let mut found: *mut CREDENTIALW = std::ptr::null_mut();
        CredReadW(&HSTRING::from(KEY_NAME), CRED_TYPE_GENERIC, 0, &mut found).ok()?;
        let c = &*found;
        let bytes = std::slice::from_raw_parts(c.CredentialBlob, c.CredentialBlobSize as usize).to_vec();
        CredFree(found as *const _);
        String::from_utf8(bytes).ok().filter(|k| !k.is_empty())
    }
}

pub fn save_key(key: &str) -> bool {
    let mut name: Vec<u16> = KEY_NAME.encode_utf16().chain([0]).collect();
    let mut blob = key.trim().as_bytes().to_vec();
    unsafe {
        if blob.is_empty() {
            return CredDeleteW(PCWSTR(name.as_ptr()), CRED_TYPE_GENERIC, 0).is_ok();
        }
        let c = CREDENTIALW {
            Type: CRED_TYPE_GENERIC,
            TargetName: PWSTR(name.as_mut_ptr()),
            CredentialBlobSize: blob.len() as u32,
            CredentialBlob: blob.as_mut_ptr(),
            Persist: CRED_PERSIST_LOCAL_MACHINE,
            ..Default::default()
        };
        CredWriteW(&c, 0).is_ok()
    }
}
