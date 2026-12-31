//! One Gemini Live session: microphone audio streams in, the model's voice and tool calls
//! stream out over a single WebSocket. Everything runs in one loop, so nothing needs a lock.
use crate::{ears, prompt, trace};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use futures_util::{future::BoxFuture, SinkExt, StreamExt};
use serde_json::{json, Value};
use std::{collections::{HashSet, VecDeque}, sync::Arc, time::{Duration, Instant}};
use tokio::sync::mpsc::{unbounded_channel, UnboundedReceiver, UnboundedSender};
use tokio_tungstenite::{connect_async_with_config, tungstenite::{protocol::WebSocketConfig, Message}};

pub const DEFAULT_MODEL: &str = "gemini-4-live";
pub const DEFAULT_VOICE: &str = "Kore";
const HOST: &str = "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent";

pub struct Config {
    pub key: String,
    pub model: String,
    pub voice: String,
    pub persona: prompt::Persona,
}

/// What a tool did, and a picture (JPEG, base64) when it took one.
#[derive(Default, Clone)]
pub struct Out {
    pub text: String,
    pub jpeg: Option<String>,
}
impl Out {
    pub fn text(t: impl Into<String>) -> Self {
        Out { text: t.into(), jpeg: None }
    }
    fn ok(&self) -> bool {
        !self.text.starts_with("error") && !self.text.starts_with("✗")
    }
}

/// The computer: runs one tool at a time.
pub trait Hands: Send + Sync + 'static {
    fn run(&self, name: String, args: Value) -> BoxFuture<'static, Out>;
}

pub enum In {
    /// 16 kHz mono 16-bit
    Audio(Vec<u8>),
    /// The talk key is held: everything said is for Dive.
    KeyDown,
    KeyUp,
    /// The microphone stays on; each sentence is checked.
    HandsFree,
    Text(String),
    Close,
}

#[derive(Debug, Clone, PartialEq)]
pub enum Show {
    Connecting,
    Ready,
    /// 24 kHz mono 16-bit
    Audio(Vec<u8>),
    Interrupted,
    Heard(String),
    Said(String),
    Tool(String),
    TurnDone,
    /// The user said bye and the goodbye was spoken.
    StopAsked,
    Closed(Option<String>),
}

#[derive(PartialEq, Clone, Copy, Debug)]
enum Ear {
    Yes,
    Unjudged,
    No,
}

enum Ev {
    Judge(u64),
    Slow(u64),
    Verdict(u64, Option<bool>),
    Flush(u64),
    Done(Vec<Value>, HashSet<String>, u64),
}

const NOT_FOR_YOU: &str = "not run: not for you. The user was talking to someone else. Stay silent.";

struct S {
    ear: Ear,
    hands_free: bool,
    keyed_until: Option<Instant>,
    key_down: bool,
    fresh_talk: bool,
    utterance: String,
    open: bool,
    noted: bool,
    last_heard: Instant,
    requests: Vec<String>,
    request_gen: u64,
    last_reply: String,
    round: u64,
    judging: bool,
    held_calls: Vec<Value>,
    held_audio: Vec<Vec<u8>>,
    held_said: String,
    may_speak: bool,
    turn_audio: bool,
    turn_calls: bool,
    said: String,
    heard: String,
    task_open: bool,
    cut_off: bool,
    pending: Vec<Value>,
    flush_gen: u64,
    batches: VecDeque<Vec<Value>>,
    running: Option<tokio::task::JoinHandle<()>>,
    done: HashSet<String>,
    stopping: bool,
    said_once: bool,
    out: Vec<Value>,
}

struct Ctx {
    show: UnboundedSender<Show>,
    ev: UnboundedSender<Ev>,
    hands: Arc<dyn Hands>,
    http: reqwest::Client,
    key: String,
}

fn setup(c: &Config, handle: &Option<String>) -> Value {
    let resume = handle.as_ref().map(|h| json!({"handle": h})).unwrap_or(json!({}));
    json!({"setup": {
        "model": format!("models/{}", c.model),
        "generationConfig": {"responseModalities": ["AUDIO"], "speechConfig": {"voiceConfig": {"prebuiltVoiceConfig": {"voiceName": c.voice}}}},
        "systemInstruction": {"parts": [{"text": prompt::instructions(&c.persona)}]},
        "inputAudioTranscription": {},
        "outputAudioTranscription": {},
        "realtimeInputConfig": {"automaticActivityDetection": {"silenceDurationMs": 450}},
        "contextWindowCompression": {"triggerTokens": 42000, "slidingWindow": {"targetTokens": 26000}},
        "tools": [{"functionDeclarations": prompt::tools()}],
        "sessionResumption": resume,
    }})
}

fn audio(pcm: &[u8]) -> Value {
    json!({"realtimeInput": {"audio": {"mimeType": "audio/pcm;rate=16000", "data": B64.encode(pcm)}}})
}

fn turn(text: &str) -> Value {
    json!({"clientContent": {"turns": [{"role": "user", "parts": [{"text": text}]}], "turnComplete": true}})
}

fn names(calls: &[Value]) -> Vec<String> {
    calls.iter().map(|c| c["name"].as_str().unwrap_or("").to_string()).collect()
}

fn answers(calls: &[Value], why: &str) -> Vec<Value> {
    calls.iter().map(|c| json!({"id": c["id"], "name": c["name"], "response": {"result": why}})).collect()
}

impl S {
    fn new() -> Self {
        S {
            ear: Ear::Yes, hands_free: false, keyed_until: None, key_down: false, fresh_talk: true, utterance: String::new(), open: false,
            noted: false, last_heard: Instant::now(), requests: vec![], request_gen: 0, last_reply: String::new(), round: 0, judging: false,
            held_calls: vec![], held_audio: vec![], held_said: String::new(), may_speak: true, turn_audio: false, turn_calls: false,
            said: String::new(), heard: String::new(), task_open: false, cut_off: false, pending: vec![], flush_gen: 0,
            batches: VecDeque::new(), running: None, done: HashSet::new(), stopping: false, said_once: false, out: vec![],
        }
    }

    fn refuse(&mut self, calls: Vec<Value>, why: &str) {
        if !calls.is_empty() {
            self.out.push(json!({"toolResponse": {"functionResponses": answers(&calls, why)}}));
        }
    }

    fn later(c: &Ctx, ms: u64, ev: Ev) {
        let tx = c.ev.clone();
        tokio::spawn(async move {
            tokio::time::sleep(Duration::from_millis(ms)).await;
            let _ = tx.send(ev);
        });
    }

    fn heard_chunk(&mut self, text: &str, c: &Ctx) {
        let gap = self.last_heard.elapsed() > Duration::from_millis(2500);
        if !self.open || gap {
            self.open = true;
            self.utterance.clear();
            self.noted = false;
            self.round += 1;
            self.judging = false;
            self.held_audio.clear();
            self.held_said.clear();
            let old = std::mem::take(&mut self.held_calls);
            self.refuse(old, "not run: the user kept talking. Listen to the new sentence.");
            let keyed = self.key_down || self.keyed_until.is_some_and(|t| Instant::now() < t);
            self.ear = if !self.hands_free || keyed || self.fresh_talk { Ear::Yes } else { Ear::Unjudged };
            self.fresh_talk = false;
        }
        self.last_heard = Instant::now();
        self.utterance += text;
        self.heard += text;
        if self.ear == Ear::Unjudged {
            // Words were added: an answer about the shorter sentence is void.
            self.round += 1;
            self.judging = false;
        }
        if self.ear != Ear::Yes && ears::names_dive(&self.utterance) {
            trace::log("wake_word", json!({"text": self.utterance}));
            self.accept(c);
        } else if self.ear == Ear::Yes {
            self.note();
        } else if self.ear == Ear::Unjudged {
            Self::later(c, 350, Ev::Judge(self.round));
        }
        self.may_speak = self.ear == Ear::Yes;
        let _ = c.show.send(Show::Heard(self.heard.clone()));
    }

    fn note(&mut self) {
        let t = self.utterance.trim().to_string();
        if t.is_empty() {
            return;
        }
        match self.requests.last_mut() {
            Some(last) if self.noted => *last = t,
            _ => {
                self.requests.push(t);
                self.noted = true;
                self.request_gen += 1;
            }
        }
        let extra = self.requests.len().saturating_sub(4);
        self.requests.drain(..extra);
        self.done.clear();
        self.cut_off = false;
        self.stopping = false;
        self.said_once = false;
    }

    /// The sentence is for Dive: remember it and let the held work through.
    fn accept(&mut self, c: &Ctx) {
        self.ear = Ear::Yes;
        self.note();
        self.round += 1;
        self.judging = false;
        self.may_speak = true;
        for a in std::mem::take(&mut self.held_audio) {
            let _ = c.show.send(Show::Audio(a));
        }
        let said = std::mem::take(&mut self.held_said);
        if !said.is_empty() {
            let _ = c.show.send(Show::Said(said));
        }
        let calls = std::mem::take(&mut self.held_calls);
        if !calls.is_empty() {
            self.take(calls, c);
        }
    }

    fn judge(&mut self, c: &Ctx) {
        if self.judging || self.ear != Ear::Unjudged || self.utterance.trim().is_empty() {
            return;
        }
        self.judging = true;
        let (round, tx) = (self.round, c.ev.clone());
        // The small models are slow now and then: after 1.3 s a step that is easy to undo goes ahead.
        Self::later(c, 1300, Ev::Slow(round));
        let ask = ears::is_for_dive(c.http.clone(), c.key.clone(), self.utterance.clone(), self.requests.clone(), self.last_reply.clone());
        tokio::spawn(async move {
            let v = ask.await;
            let _ = tx.send(Ev::Verdict(round, v));
        });
    }

    fn verdict(&mut self, v: Option<bool>, c: &Ctx) {
        self.judging = false;
        let calls = names(&self.held_calls);
        if v.is_none() && calls.is_empty() && !ears::sounds_like_command(&self.utterance) {
            return; // unknown: leave it open, the model may still want to act
        }
        if v.unwrap_or_else(|| ears::fallback(&self.utterance, &calls)) {
            self.accept(c);
            return;
        }
        trace::log("not_for_me", json!({"heard": self.utterance, "calls": calls}));
        let calls = std::mem::take(&mut self.held_calls);
        self.held_audio.clear();
        self.held_said.clear();
        if self.task_open {
            // Somebody talked while a job was running: carry on with it.
            self.ear = Ear::Yes;
            let last = self.requests.last().cloned().unwrap_or_default();
            if !calls.is_empty() {
                self.refuse(calls, &format!("not run: the speech you just heard was not for you. Continue only with the user's request: \"{last}\""));
            } else if self.cut_off {
                self.out.push(turn(&format!("(That was somebody else talking, not me to you. If my request \"{last}\" is not finished, carry on from where you were; do not repeat a step. If it is finished, say nothing.)")));
            }
            self.cut_off = false;
        } else {
            self.ear = Ear::No;
            self.may_speak = false;
            self.refuse(calls, NOT_FOR_YOU);
        }
    }

    /// Calls of one model turn arrive one message at a time: collect them and answer once.
    fn take(&mut self, calls: Vec<Value>, c: &Ctx) {
        self.task_open = true;
        self.turn_calls = true;
        self.may_speak = true;
        self.pending.extend(calls);
        self.flush_gen += 1;
        Self::later(c, 250, Ev::Flush(self.flush_gen));
    }

    fn flush(&mut self, c: &Ctx) {
        if !self.pending.is_empty() {
            self.batches.push_back(std::mem::take(&mut self.pending));
        }
        self.start_next(c);
    }

    fn start_next(&mut self, c: &Ctx) {
        if self.running.is_some() || self.stopping {
            return;
        }
        let Some(calls) = self.batches.pop_front() else { return };
        if names(&calls).iter().any(|n| n == "stop_listening") {
            self.stopping = true;
        }
        let (hands, show, ev) = (c.hands.clone(), c.show.clone(), c.ev.clone());
        let (done, requests, generation) = (self.done.clone(), self.requests.clone(), self.request_gen);
        self.running = Some(tokio::spawn(async move {
            let (responses, ok) = run_tools(calls, hands, show, done, requests).await;
            let _ = ev.send(Ev::Done(responses, ok, generation));
        }));
    }

    fn server(&mut self, e: &Value, c: &Ctx, resume: &mut Option<String>) -> Result<(), String> {
        if let Some(h) = e["sessionResumptionUpdate"]["newHandle"].as_str() {
            *resume = Some(h.to_string());
        }
        if let Some(u) = e.get("usageMetadata") {
            trace::log("usage", json!({"prompt": u["promptTokenCount"], "response": u["responseTokenCount"], "total": u["totalTokenCount"]}));
        }
        if let Some(err) = e.get("error") {
            return Err(err["message"].as_str().map(str::to_string).unwrap_or_else(|| err.to_string()));
        }
        let content = &e["serverContent"];
        if let Some(t) = content["inputTranscription"]["text"].as_str().filter(|t| !t.is_empty()) {
            self.heard_chunk(t, c);
        }
        if content["interrupted"] == true {
            trace::log("interrupted", json!({}));
            self.cut_off = self.task_open;
            let _ = c.show.send(Show::Interrupted);
        }
        for p in content["modelTurn"]["parts"].as_array().into_iter().flatten() {
            let Some(pcm) = p["inlineData"]["data"].as_str().and_then(|d| B64.decode(d).ok()) else { continue };
            self.turn_audio = true;
            if self.ear == Ear::Unjudged {
                self.held_audio.push(pcm);
                self.judge(c);
            } else if self.may_speak && !(self.stopping && self.said_once) {
                let _ = c.show.send(Show::Audio(pcm));
            }
        }
        if let Some(t) = content["outputTranscription"]["text"].as_str().filter(|t| !t.is_empty()) {
            self.said += t;
            if self.ear == Ear::Unjudged {
                self.held_said += t;
            } else if self.may_speak {
                let _ = c.show.send(Show::Said(self.said.clone()));
            }
        }
        if content["turnComplete"] == true {
            self.flush(c);
            self.open = false;
            if !self.heard.is_empty() {
                trace::log("heard", json!({"text": self.heard, "ear": format!("{:?}", self.ear)}));
            }
            if !self.turn_calls && self.held_calls.is_empty() && self.ear == Ear::Yes {
                self.task_open = false;
            }
            if !self.said.is_empty() {
                trace::log(if self.may_speak { "said" } else { "said_muted" }, json!({"text": self.said}));
                if self.may_speak {
                    self.last_reply = self.said.clone();
                }
            }
            // One spoken answer per request: each tool result made the model talk again.
            let spoke = self.turn_audio;
            if spoke {
                self.may_speak = false;
                if self.stopping {
                    self.said_once = true;
                }
            }
            let bye = self.stopping && spoke;
            self.turn_calls = false;
            self.turn_audio = false;
            self.heard.clear();
            self.said.clear();
            let _ = c.show.send(if bye { Show::StopAsked } else { Show::TurnDone });
        }
        if let Some(calls) = e["toolCall"]["functionCalls"].as_array() {
            match self.ear {
                Ear::Yes => self.take(calls.clone(), c),
                Ear::Unjudged => {
                    self.turn_calls = true;
                    self.held_calls.extend(calls.clone());
                    self.judge(c);
                }
                Ear::No => {
                    trace::log("not_for_me", json!({"heard": self.utterance, "calls": names(calls)}));
                    self.refuse(calls.clone(), NOT_FOR_YOU);
                }
            }
        }
        Ok(())
    }
}

async fn run_tools(calls: Vec<Value>, hands: Arc<dyn Hands>, show: UnboundedSender<Show>, done: HashSet<String>, requests: Vec<String>) -> (Vec<Value>, HashSet<String>) {
    let mut out: Vec<Value> = vec![];
    let mut ok = HashSet::new();
    let mut batch: HashSet<String> = HashSet::new();
    let last_look = calls.iter().rposition(|c| c["name"] == "look");
    let mut opened = false;
    for (i, c) in calls.iter().enumerate() {
        let name = c["name"].as_str().unwrap_or("").to_string();
        let args = if c["args"].is_object() { c["args"].clone() } else { json!({}) };
        let mut answer = |text: String, jpeg: Option<String>| {
            let mut r = json!({"id": c["id"], "name": name, "response": {"result": text}});
            if let Some(j) = jpeg {
                r["parts"] = json!([{"inlineData": {"mimeType": "image/jpeg", "data": j}}]);
            }
            out.push(r);
        };
        if name == "look" && last_look != Some(i) {
            answer("skipped: a later look in this batch shows the newer screen".into(), None);
            continue;
        }
        if ["search", "open_url", "open_app"].contains(&name.as_str()) {
            if opened {
                answer("not run: open one page at a time. Finish what you are doing on the page just opened, then ask for this one.".into(), None);
                continue;
            }
            opened = true;
        }
        let sig = format!("{name}:{args}");
        let acts = ["type_text", "press_keys", "click", "click_at", "media", "drag", "drag_files", "seek_video"].contains(&name.as_str());
        if acts && done.contains(&sig) && !batch.contains(&sig) {
            trace::log("tool_skipped_repeat", json!({"name": name, "args": args}));
            answer("skipped: this exact action already ran for this request. It is done; do not send it again.".into(), None);
            continue;
        }
        batch.insert(sig.clone());
        trace::log("tool_call", json!({"name": name, "args": args}));
        let _ = show.send(Show::Tool(name.clone()));
        let started = trace::now_ms();
        // A tool that hangs must not hang the whole talk. The Yes / No window waits 60 s at most.
        let r = match tokio::time::timeout(Duration::from_secs(90), hands.run(name.clone(), args)).await {
            Ok(r) => r,
            Err(_) => Out::text("error: this step did not finish in 90 seconds"),
        };
        if r.ok() {
            ok.insert(sig);
        }
        trace::log(if r.ok() { "tool_result" } else { "tool_error" },
            json!({"name": name, "result": r.text, "took_ms": trace::now_ms() - started, "image": r.jpeg.is_some()}));
        answer(r.text, r.jpeg);
    }
    if let Some(last) = out.last_mut() {
        last["response"]["request_now"] = json!(requests.last().cloned().unwrap_or_default());
        if requests.len() > 1 {
            last["response"]["asked_before"] = json!(requests[..requests.len() - 1]);
        }
    }
    (out, ok)
}

/// Runs until `Close`, or until the connection is refused.
pub async fn run(config: Config, hands: Arc<dyn Hands>, mut input: UnboundedReceiver<In>, show: UnboundedSender<Show>) {
    let (ev_tx, mut ev) = unbounded_channel();
    let ctx = Ctx { show: show.clone(), ev: ev_tx, hands, http: reqwest::Client::new(), key: config.key.clone() };
    let mut s = S::new();
    let mut resume: Option<String> = None;
    let mut drops: Vec<Instant> = vec![];
    let mut early: Vec<Value> = vec![];

    let ended: Option<String> = 'connect: loop {
        let _ = show.send(Show::Connecting);
        trace::log("live_connect", json!({"model": config.model, "voice": config.voice, "resumed": resume.is_some()}));
        let limits = WebSocketConfig { max_message_size: Some(16 << 20), max_frame_size: Some(16 << 20), ..Default::default() };
        let url = format!("{HOST}?key={}", config.key);
        let dial = connect_async_with_config(url, Some(limits), true);
        let mut why = match tokio::time::timeout(Duration::from_secs(12), dial).await {
            Ok(Ok((ws, _))) => {
                let (mut sink, mut stream) = ws.split();
                let mut ready = false;
                let mut why = match sink.send(Message::Text(setup(&config, &resume).to_string())).await {
                    Ok(()) => None,
                    Err(e) => Some(e.to_string()),
                };
                while why.is_none() {
                    tokio::select! {
                        m = stream.next() => {
                            let text = match m {
                                Some(Ok(Message::Text(t))) => t,
                                Some(Ok(Message::Binary(b))) => String::from_utf8_lossy(&b).into_owned(),
                                Some(Ok(Message::Close(f))) => {
                                    why = Some(f.map(|f| format!("closed {}: {}", u16::from(f.code), f.reason)).unwrap_or_else(|| "closed".into()));
                                    continue;
                                }
                                Some(Ok(_)) => continue,
                                Some(Err(e)) => { why = Some(e.to_string()); continue }
                                None => { why = Some("the connection ended".into()); continue }
                            };
                            let Ok(e) = serde_json::from_str::<Value>(&text) else { continue };
                            if e.get("setupComplete").is_some() {
                                ready = true;
                                trace::log("live_ready", json!({"waiting": early.len()}));
                                let _ = show.send(Show::Ready);
                                s.out.append(&mut early);
                                if s.task_open && !drops.is_empty() {
                                    s.ear = Ear::Yes;
                                    s.may_speak = true;
                                    s.out.push(turn(&format!("(The connection dropped for a moment in the middle of my request: \"{}\". Some of it may already be done: look at the screen first, then finish only what is left. Never send or delete a message a second time.)", s.requests.last().cloned().unwrap_or_default())));
                                }
                            } else if let Err(e) = s.server(&e, &ctx, &mut resume) {
                                why = Some(e);
                            }
                        }
                        i = input.recv() => match i {
                            None | Some(In::Close) => {
                                let _ = sink.send(Message::Close(None)).await;
                                break 'connect None;
                            }
                            Some(In::Audio(pcm)) => if ready { s.out.push(audio(&pcm)) } else if early.len() < 200 { early.push(audio(&pcm)) },
                            Some(In::KeyDown) => { s.key_down = true; s.open = false; }
                            Some(In::KeyUp) => {
                                s.key_down = false;
                                s.keyed_until = Some(Instant::now() + Duration::from_secs(2));
                                let end = json!({"realtimeInput": {"audioStreamEnd": true}});
                                if ready { s.out.push(end) } else { early.push(end) }
                            }
                            Some(In::HandsFree) => { s.hands_free = true; s.fresh_talk = true; s.open = false; }
                            Some(In::Text(t)) => {
                                s.ear = Ear::Yes;
                                s.may_speak = true;
                                s.utterance = t.clone();
                                s.open = false;
                                s.noted = false;
                                s.note();
                                trace::log("typed", json!({"text": t}));
                                if ready { s.out.push(turn(&t)) } else { early.push(turn(&t)) }
                            }
                        },
                        e = ev.recv() => match e {
                            Some(Ev::Judge(r)) if r == s.round => s.judge(&ctx),
                            Some(Ev::Slow(r)) if r == s.round && s.judging && ears::easy_to_undo(&names(&s.held_calls)) => {
                                trace::log("judge_slow", json!({"text": s.utterance}));
                                s.accept(&ctx);
                            }
                            Some(Ev::Verdict(r, v)) if r == s.round && s.ear == Ear::Unjudged => s.verdict(v, &ctx),
                            Some(Ev::Flush(g)) if g == s.flush_gen => s.flush(&ctx),
                            Some(Ev::Done(responses, ok, g)) => {
                                s.running = None;
                                if g == s.request_gen { s.done.extend(ok); }
                                s.out.push(json!({"toolResponse": {"functionResponses": responses}}));
                                s.start_next(&ctx);
                            }
                            _ => {}
                        },
                    }
                    if ready {
                        for m in std::mem::take(&mut s.out) {
                            if let Err(e) = sink.send(Message::Text(m.to_string())).await {
                                why = Some(e.to_string());
                                break;
                            }
                        }
                    }
                }
                why.unwrap_or_default()
            }
            Ok(Err(e)) => e.to_string(),
            Err(_) => "no answer from the Gemini server".to_string(),
        };
        // The address carries the key: an error text must never show it.
        why = why.replace(&config.key, "…");
        trace::log("live_dropped", json!({"why": why}));
        let low = why.to_lowercase();
        let refused = ["api key", "quota", "permission", "not found", "not supported", "billing", "401", "403"].iter().any(|w| low.contains(w));
        drops.retain(|t| t.elapsed() < Duration::from_secs(120));
        drops.push(Instant::now());
        if refused || drops.len() > 5 {
            break Some(why);
        }
        if drops.len() == 3 {
            resume = None; // the old session may be what fails
        }
        // Calls of the lost connection cannot be answered any more.
        s.out.clear();
        s.pending.clear();
        s.batches.clear();
        s.held_calls.clear();
        if let Some(t) = s.running.take() {
            t.abort();
        }
        tokio::time::sleep(Duration::from_millis(if drops.len() == 1 { 100 } else { 1500 })).await;
    };
    if let Some(t) = s.running.take() {
        t.abort();
    }
    trace::log("live_close", json!({"why": ended}));
    let _ = show.send(Show::Closed(ended));
}
