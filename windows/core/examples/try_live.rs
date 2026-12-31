//! Talks to the real Gemini with a pretend computer. Key from GEMINI_API_KEY (never printed).
//! try_live text "open youtube"            types a request
//! try_live free a.wav b.wav ...           hands-free, one 16 kHz mono wav after the other
use dive_core::{live::*, prompt::Persona, trace};
use futures_util::{future::BoxFuture, FutureExt};
use serde_json::Value;
use std::{sync::Arc, time::Duration};
use tokio::sync::mpsc::unbounded_channel;

struct Pretend;
impl Hands for Pretend {
    fn run(&self, name: String, _args: Value) -> BoxFuture<'static, Out> {
        async move {
            Out::text(match name.as_str() {
                "look" => "front window: Chrome, \"YouTube\"\n#1 field \"Search\"\n#2 link \"lofi hip hop radio 24/7\" 1.2M views\n#3 link \"Deep focus mix\" 3 hours",
                "stop_listening" => "ok, the microphone turns off after your goodbye",
                _ => "✓ SEEN ON SCREEN: done",
            })
        }.boxed()
    }
}

#[tokio::main]
async fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let key = std::env::var("GEMINI_API_KEY").expect("GEMINI_API_KEY");
    let (tx, rx) = unbounded_channel();
    let (show, mut shown) = unbounded_channel();
    let config = Config { key, model: DEFAULT_MODEL.into(), voice: DEFAULT_VOICE.into(), persona: Persona { call_me: "Sir".into(), language: "auto".into() } };
    tokio::spawn(run(config, Arc::new(Pretend), rx, show));
    let feeder = tx.clone();
    let free = args.first().is_some_and(|a| a == "free");
    tokio::spawn(async move {
        if !free {
            let _ = feeder.send(In::Text(args[1..].join(" ")));
            return;
        }
        let _ = feeder.send(In::HandsFree);
        for f in &args[1..] {
            eprintln!("--- {f}");
            let bytes = std::fs::read(f).expect("wav");
            let quiet = vec![0u8; 16000 * 2 * 7];
            for chunk in bytes[44..].chunks(3200).chain(quiet.chunks(3200)) {
                let _ = feeder.send(In::Audio(chunk.to_vec()));
                tokio::time::sleep(Duration::from_millis(100)).await;
            }
        }
        let _ = feeder.send(In::Close);
    });
    let mut voice = 0usize;
    let mut turns = 0;
    loop {
        match tokio::time::timeout(Duration::from_secs(50), shown.recv()).await {
            Ok(Some(Show::Audio(a))) => voice += a.len(),
            Ok(Some(Show::TurnDone)) if !free => {
                turns += 1;
                if voice > 0 || turns > 6 { break }
            }
            Ok(Some(Show::StopAsked)) => { eprintln!("STOP ASKED"); break }
            Ok(Some(Show::Closed(why))) => { eprintln!("closed: {why:?}"); break }
            Ok(Some(_)) => {}
            _ => { eprintln!("nothing more came"); break }
        }
    }
    trace::log("voice", serde_json::json!({"seconds": voice as f64 / 48000.0}));
}
