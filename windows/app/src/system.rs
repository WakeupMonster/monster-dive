//! PC settings, and the video or song that is playing.
use serde_json::Value;
use std::{os::windows::process::CommandExt, process::Command, time::Duration};
use windows::{
    core::w,
    Foundation::TimeSpan,
    Media::Control::{GlobalSystemMediaTransportControlsSession as Playing, GlobalSystemMediaTransportControlsSessionManager as Manager,
        GlobalSystemMediaTransportControlsSessionPlaybackStatus as Status},
    Win32::{
        Foundation::{LPARAM, WPARAM},
        Media::Audio::{eConsole, eRender, Endpoints::IAudioEndpointVolume, IMMDeviceEnumerator, MMDeviceEnumerator},
        System::{Com::*, Power::{GetSystemPowerStatus, SYSTEM_POWER_STATUS}, Shutdown::LockWorkStation},
        UI::WindowsAndMessaging::{SendMessageTimeoutW, HWND_BROADCAST, SMTO_ABORTIFHUNG, WM_SETTINGCHANGE},
    },
};

const NO_WINDOW: u32 = 0x0800_0000;

/// Only fixed scripts and numbers go in here, never the model's text.
fn powershell(script: &str) -> anyhow::Result<String> {
    let o = Command::new("powershell.exe").args(["-NoProfile", "-NonInteractive", "-Command", script]).creation_flags(NO_WINDOW).output()?;
    anyhow::ensure!(o.status.success(), "{}", String::from_utf8_lossy(&o.stderr).lines().next().unwrap_or("Windows refused"));
    Ok(String::from_utf8_lossy(&o.stdout).trim().to_string())
}

fn volume() -> windows::core::Result<IAudioEndpointVolume> {
    unsafe {
        let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
        let all: IMMDeviceEnumerator = CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)?;
        all.GetDefaultAudioEndpoint(eRender, eConsole)?.Activate(CLSCTX_ALL, None)
    }
}

pub fn system(action: &str, a: &Value) -> anyhow::Result<String> {
    let number = |k: &str| a[k].as_f64().map(|v| v.round() as i64);
    let target = |now: i64| -> anyhow::Result<i64> {
        match (number("value"), number("by")) {
            (_, Some(by)) if by != 0 => Ok((now + by).clamp(0, 100)),
            (Some(v), _) => Ok(v.clamp(0, 100)),
            _ => anyhow::bail!("give value (0-100) or by"),
        }
    };
    Ok(match action {
        "volume" => unsafe {
            let v = volume()?;
            let now = (v.GetMasterVolumeLevelScalar()? * 100.0).round() as i64;
            let to = target(now)?;
            v.SetMasterVolumeLevelScalar(to as f32 / 100.0, std::ptr::null())?;
            if to > 0 {
                v.SetMute(false, std::ptr::null())?;
            }
            format!("✓ volume was {now}, is now {}", (v.GetMasterVolumeLevelScalar()? * 100.0).round())
        },
        "mute" | "unmute" => unsafe {
            let v = volume()?;
            v.SetMute(action == "mute", std::ptr::null())?;
            format!("✓ sound is {}", if v.GetMute()?.as_bool() { "muted" } else { "on" })
        },
        "brightness" => {
            let read = "(Get-CimInstance -Namespace root/WMI -ClassName WmiMonitorBrightness -ErrorAction Stop | Select-Object -First 1).CurrentBrightness";
            let now: i64 = powershell(read).ok().and_then(|s| s.parse().ok())
                .ok_or_else(|| anyhow::anyhow!("this screen does not let Windows change its brightness (usual for a desktop monitor: use its buttons)"))?;
            let to = target(now)?;
            powershell(&format!("Get-CimInstance -Namespace root/WMI -ClassName WmiMonitorBrightnessMethods -ErrorAction Stop | Invoke-CimMethod -MethodName WmiSetBrightness -Arguments @{{Timeout=1;Brightness={to}}} | Out-Null"))?;
            format!("✓ brightness was {now}, is now {}", powershell(read)?)
        }
        "dark_mode" | "light_mode" => {
            let v = if action == "dark_mode" { "0" } else { "1" };
            for name in ["AppsUseLightTheme", "SystemUsesLightTheme"] {
                let ok = Command::new("reg.exe").creation_flags(NO_WINDOW)
                    .args(["add", r"HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "/v", name, "/t", "REG_DWORD", "/d", v, "/f"]).output()?.status.success();
                anyhow::ensure!(ok, "Windows did not save the setting");
            }
            unsafe { SendMessageTimeoutW(HWND_BROADCAST, WM_SETTINGCHANGE, WPARAM(0), LPARAM(w!("ImmersiveColorSet").as_ptr() as isize), SMTO_ABORTIFHUNG, 500, None) };
            format!("✓ {}", action.replace('_', " "))
        }
        "battery" => unsafe {
            let mut s = SYSTEM_POWER_STATUS::default();
            GetSystemPowerStatus(&mut s)?;
            if s.BatteryLifePercent > 100 { "this PC has no battery".into() }
            else { format!("battery {}%, {}", s.BatteryLifePercent, if s.ACLineStatus == 1 { "plugged in" } else { "on battery" }) }
        },
        "usage" => powershell("$c=(Get-CimInstance Win32_Processor | Measure-Object LoadPercentage -Average).Average; $o=Get-CimInstance Win32_OperatingSystem; \
            \"processor $c%, memory $([math]::Round(($o.TotalVisibleMemorySize-$o.FreePhysicalMemory)/1MB,1)) of $([math]::Round($o.TotalVisibleMemorySize/1MB,1)) GB used\"; \
            'most memory:'; Get-Process | Group-Object ProcessName | ForEach-Object { [pscustomobject]@{n=$_.Name;m=($_.Group | Measure-Object WorkingSet64 -Sum).Sum/1MB} } | \
            Sort-Object m -Descending | Select-Object -First 6 | ForEach-Object { \"$($_.n) $([math]::Round($_.m)) MB\" }")?,
        "lock_screen" => {
            unsafe { LockWorkStation()? };
            "✓ locking the PC".into()
        }
        other => anyhow::bail!("unknown action {other}"),
    })
}

fn playing() -> anyhow::Result<Playing> {
    let m = Manager::RequestAsync()?.get()?;
    // The one that is playing, else the one Windows shows in its media box.
    if let Ok(all) = m.GetSessions() {
        for s in all {
            if s.GetPlaybackInfo().and_then(|i| i.PlaybackStatus()).is_ok_and(|p| p == Status::Playing) {
                return Ok(s);
            }
        }
    }
    m.GetCurrentSession().map_err(|_| anyhow::anyhow!("nothing is playing that Windows knows of; look and press the player's own button"))
}

fn title(s: &Playing) -> String {
    s.TryGetMediaPropertiesAsync().and_then(|p| p.get()).and_then(|p| p.Title()).map(|t| t.to_string()).unwrap_or_default()
}

pub fn media(action: &str) -> anyhow::Result<String> {
    let s = playing()?;
    let status = || s.GetPlaybackInfo().and_then(|i| i.PlaybackStatus()).unwrap_or(Status::Closed);
    let name = title(&s);
    let was = status() == Status::Playing;
    let want = match action {
        "pause" => false,
        "play" => true,
        "play_pause" => !was,
        "next" | "previous" => {
            let ok = if action == "next" { s.TrySkipNextAsync()?.get()? } else { s.TrySkipPreviousAsync()?.get()? };
            std::thread::sleep(Duration::from_millis(900));
            let now = playing().map(|s| title(&s)).unwrap_or_default();
            return Ok(if ok && now != name { format!("✓ now playing \"{now}\"") } else { format!("✗ NOT DONE: the player did not change (still \"{now}\"). Look and press its own button.") });
        }
        other => anyhow::bail!("unknown action {other}"),
    };
    if was == want {
        return Ok(format!("it was already {}: \"{name}\"", if want { "playing" } else { "paused" }));
    }
    let _ = if want { s.TryPlayAsync()?.get()? } else { s.TryPauseAsync()?.get()? };
    for _ in 0..15 {
        std::thread::sleep(Duration::from_millis(100));
        if (status() == Status::Playing) == want {
            return Ok(format!("✓ {}: \"{name}\"", if want { "playing" } else { "paused" }));
        }
    }
    Ok("✗ NOT DONE: the player did not react. Look and press its own button.".into())
}

pub fn seek(a: &Value) -> anyhow::Result<String> {
    let s = playing()?;
    let at = || -> anyhow::Result<(f64, f64)> {
        let t = s.GetTimelineProperties()?;
        let mut now = t.Position()?.Duration as f64 / 1e7;
        // Windows reports the place of some moments ago; add the time since then.
        if s.GetPlaybackInfo()?.PlaybackStatus()? == Status::Playing {
            let updated = t.LastUpdatedTime()?.UniversalTime as f64 / 1e7 - 11_644_473_600.0;
            now += (dive_core::trace::now_ms() as f64 / 1000.0 - updated).clamp(0.0, 36_000.0);
        }
        Ok((now, t.EndTime()?.Duration as f64 / 1e7))
    };
    let clock = |t: f64| format!("{}:{:02}", t as i64 / 60, t as i64 % 60);
    let (now, end) = at()?;
    let to = match (a["to_seconds"].as_f64(), a["by_seconds"].as_f64()) {
        (Some(t), _) => t,
        (_, Some(by)) => now + by,
        _ => anyhow::bail!("give by_seconds or to_seconds"),
    }.max(0.0);
    let to = if end > 1.0 { to.min(end - 1.0) } else { to };
    let took = s.TryChangePlaybackPositionAsync(TimeSpan { Duration: (to * 1e7) as i64 }.Duration)?.get()?;
    std::thread::sleep(Duration::from_millis(900));
    let (after, _) = at()?;
    Ok(if took && (after - to).abs() < 6.0 { format!("✓ was at {}, now at {} of {}", clock(now), clock(after), clock(end)) }
        else { format!("✗ NOT DONE: the player is at {}. Click the video and use its keys (right / left arrow).", clock(after)) })
}
