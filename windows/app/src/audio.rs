//! Microphone to 16 kHz, voice from 24 kHz, whatever the devices use.
use cpal::{traits::{DeviceTrait, HostTrait, StreamTrait}, FromSample, Sample, SampleFormat, SizedSample};
use dive_core::{live::In, trace};
use parking_lot::Mutex;
use serde_json::json;
use std::{collections::VecDeque, sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering::Relaxed}, time::Duration};
use tokio::sync::mpsc::UnboundedSender;

static MIC: AtomicBool = AtomicBool::new(false);
static SPEAKER: AtomicBool = AtomicBool::new(false);
static MIC_LOST: AtomicBool = AtomicBool::new(false);
static SPEAKER_LOST: AtomicBool = AtomicBool::new(false);
/// Loudness of the microphone, 0 to 1000, for the eyes.
pub static LEVEL: AtomicU32 = AtomicU32::new(0);
static LAST_SOUND: AtomicU64 = AtomicU64::new(0);
static TO: Mutex<Option<UnboundedSender<In>>> = Mutex::new(None);
static VOICE: Mutex<VecDeque<f32>> = Mutex::new(VecDeque::new());

pub fn connect(to: Option<UnboundedSender<In>>) {
    SPEAKER.store(to.is_some(), Relaxed);
    *TO.lock() = to;
}
pub fn mic(on: bool) {
    MIC.store(on, Relaxed);
    if !on {
        LEVEL.store(0, Relaxed);
    }
}
pub fn say(pcm: &[u8]) {
    VOICE.lock().extend(pcm.chunks_exact(2).map(|b| i16::from_le_bytes([b[0], b[1]]) as f32 / 32768.0));
}
pub fn hush() {
    VOICE.lock().clear();
}
/// Dive is speaking (or its last word is still in the room).
pub fn speaking() -> bool {
    !VOICE.lock().is_empty() || trace::now_ms().saturating_sub(LAST_SOUND.load(Relaxed)) < 350
}

/// The devices live on one thread: their streams cannot move to another.
pub fn start() {
    std::thread::spawn(|| {
        let (mut input, mut output) = (None, None);
        loop {
            if MIC_LOST.swap(false, Relaxed) {
                input = None;
            }
            if SPEAKER_LOST.swap(false, Relaxed) {
                output = None;
            }
            match (MIC.load(Relaxed), input.is_some()) {
                (true, false) => {
                    input = open_mic().map_err(|e| trace::log("mic_error", json!({"error": e.to_string()}))).ok();
                    if input.is_none() {
                        crate::ui::caption("I can't open the microphone. Windows Settings > Privacy > Microphone.");
                        std::thread::sleep(Duration::from_secs(2));
                    }
                }
                (false, true) => input = None,
                _ => {}
            }
            match (SPEAKER.load(Relaxed), output.is_some()) {
                (true, false) => {
                    output = open_speaker().map_err(|e| trace::log("speaker_error", json!({"error": e.to_string()}))).ok();
                    if output.is_none() {
                        std::thread::sleep(Duration::from_secs(2));
                    }
                }
                (false, true) if VOICE.lock().is_empty() => output = None,
                _ => {}
            }
            std::thread::sleep(Duration::from_millis(15));
        }
    });
}

fn open_mic() -> anyhow::Result<cpal::Stream> {
    let device = cpal::default_host().default_input_device().ok_or_else(|| anyhow::anyhow!("no microphone"))?;
    let config = device.default_input_config()?;
    trace::log("mic_open", json!({"rate": config.sample_rate().0, "channels": config.channels(), "format": config.sample_format().to_string()}));
    let c = config.config();
    let stream = match config.sample_format() {
        SampleFormat::F32 => mic_stream::<f32>(&device, &c)?,
        SampleFormat::I16 => mic_stream::<i16>(&device, &c)?,
        SampleFormat::I32 => mic_stream::<i32>(&device, &c)?,
        SampleFormat::U16 => mic_stream::<u16>(&device, &c)?,
        f => anyhow::bail!("microphone format {f}"),
    };
    stream.play()?;
    Ok(stream)
}

fn mic_stream<T: SizedSample>(device: &cpal::Device, c: &cpal::StreamConfig) -> anyhow::Result<cpal::Stream>
where
    f32: FromSample<T>,
{
    let (channels, step) = (c.channels as usize, 16000.0 / c.sample_rate.0 as f64);
    // Each 16 kHz sample is the mean of the device samples that fall in it.
    let (mut phase, mut sum, mut count) = (0.0f64, 0.0f32, 0u32);
    let mut chunk: Vec<u8> = Vec::with_capacity(3200);
    let mut last = 0.0f32;
    Ok(device.build_input_stream(
        c,
        move |data: &[T], _: &_| {
            for frame in data.chunks_exact(channels) {
                sum += frame.iter().map(|s| f32::from_sample(*s)).sum::<f32>() / channels as f32;
                count += 1;
                phase += step;
                while phase >= 1.0 {
                    phase -= 1.0;
                    if count > 0 {
                        last = sum / count as f32;
                        (sum, count) = (0.0, 0);
                    }
                    chunk.extend(((last.clamp(-1.0, 1.0) * 32767.0) as i16).to_le_bytes());
                }
            }
            if chunk.len() >= 3200 {
                let n = (chunk.len() / 2) as f32;
                let loud = (chunk.chunks_exact(2).map(|b| (i16::from_le_bytes([b[0], b[1]]) as f32 / 32768.0).powi(2)).sum::<f32>() / n).sqrt();
                let pcm = std::mem::take(&mut chunk);
                // Its own voice from the speakers must not come back as a request.
                if MIC.load(Relaxed) && !speaking() {
                    LEVEL.store((loud * 4000.0).min(1000.0) as u32, Relaxed);
                    if let Some(to) = TO.lock().as_ref() {
                        let _ = to.send(In::Audio(pcm));
                    }
                }
            }
        },
        |e| {
            trace::log("mic_error", json!({"error": e.to_string()}));
            MIC_LOST.store(true, Relaxed);
        },
        None,
    )?)
}

fn open_speaker() -> anyhow::Result<cpal::Stream> {
    let device = cpal::default_host().default_output_device().ok_or_else(|| anyhow::anyhow!("no speaker"))?;
    let config = device.default_output_config()?;
    let c = config.config();
    let stream = match config.sample_format() {
        SampleFormat::F32 => speaker_stream::<f32>(&device, &c)?,
        SampleFormat::I16 => speaker_stream::<i16>(&device, &c)?,
        SampleFormat::I32 => speaker_stream::<i32>(&device, &c)?,
        SampleFormat::U16 => speaker_stream::<u16>(&device, &c)?,
        f => anyhow::bail!("speaker format {f}"),
    };
    stream.play()?;
    Ok(stream)
}

fn speaker_stream<T: SizedSample + FromSample<f32>>(device: &cpal::Device, c: &cpal::StreamConfig) -> anyhow::Result<cpal::Stream> {
    let (channels, step) = (c.channels as usize, 24000.0 / c.sample_rate.0 as f64);
    let (mut phase, mut a, mut b) = (0.0f64, 0.0f32, 0.0f32);
    Ok(device.build_output_stream(
        c,
        move |out: &mut [T], _: &_| {
            let mut voice = VOICE.lock();
            if !voice.is_empty() {
                LAST_SOUND.store(trace::now_ms(), Relaxed);
            }
            for frame in out.chunks_exact_mut(channels) {
                phase += step;
                while phase >= 1.0 {
                    phase -= 1.0;
                    a = b;
                    b = voice.pop_front().unwrap_or(0.0);
                }
                let v = T::from_sample(a + (b - a) * phase as f32);
                frame.fill(v);
            }
        },
        |e| {
            trace::log("speaker_error", json!({"error": e.to_string()}));
            SPEAKER_LOST.store(true, Relaxed);
        },
        None,
    )?)
}
