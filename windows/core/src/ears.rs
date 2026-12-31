//! Was a sentence heard in hands-free said to Dive, or to somebody else in the room (or by a video)?
//! A small, fast text model reads the words with what was asked just before.
use crate::trace;
use serde_json::{json, Value};
use std::time::Duration;

const MODELS: [&str; 2] = ["gemini-3.1-flash-lite", "gemini-3.5-flash-lite"];

/// Spellings the transcript uses for the names (it writes Hindi speech in Devanagari).
const NAMES: &[&[&[&str]]] = &[
    &[&["doom", "dhoom", "डूम", "दूम", "धूम", "ड्यूम"]],
    &[&["doctor", "dr", "डॉक्टर", "डाक्टर"], &["room", "रूम"]],
    &[&["hey"], &["room"]],
    &[&["dive", "डाइव", "डाईव", "दाइव"]],
    &[&["jarvis", "जार्विस", "जारविस"]],
];

pub fn names_dive(text: &str) -> bool {
    let low = text.to_lowercase();
    let words: Vec<&str> = low.split(|c: char| !(c.is_alphanumeric() || ('\u{900}'..='\u{97f}').contains(&c))).filter(|w| !w.is_empty()).collect();
    NAMES.iter().any(|phrase| phrase.iter().all(|spellings| spellings.iter().any(|s| words.contains(s))))
}

/// A computer verb and a thing on the computer in the same sentence.
pub fn sounds_like_command(text: &str) -> bool {
    let t = format!(" {} ", text.to_lowercase());
    const VERBS: &[&str] = &["open", "khol", "search", "play", "pause", "scroll", "click", "like kar", "close", "band kar", "chala", "skip", "copy",
        "delete", "minimi", "dikha", "aage", "peeche", "forward", "dekhna hai", "dekhni hai", "dhoond", "type", "laga", "chale jao", "pe jao",
        "खोल", "सर्च", "प्ले", "पॉज", "स्क्रॉल", "क्लिक", "लाइक", "बंद कर", "चला", "स्किप", "कॉपी", "डिलीट", "दिखा", "लगा", "चले जाओ"];
    const THINGS: &[&str] = &["youtube", "video", "tab", "window", "screen", "page", "channel", "link", "chrome", "gmail", "whatsapp", "instagram",
        "google", "volume", "song", "gaana", "gaane", " ad ", "comment", "reel", "prime", "movie", "series", "news", "icon", "isko", "isse", "ye ",
        " it ", " it. ", " this ", " this. ", "file", "folder", "clip", "timeline", "button", "message", "neeche", "upar", "down", " up ",
        "यूट्यूब", "वीडियो", "टैब", "विंडो", "स्क्रीन", "पेज", "चैनल", "लिंक", "व्हाट्सएप", "गाना", "गाने", "सॉन्ग", "ऐड", "इसको", "इसे", "यह",
        "नीचे", "ऊपर", "मैसेज"];
    VERBS.iter().any(|v| t.contains(v)) && THINGS.iter().any(|v| t.contains(v))
        && !["subscribe", "doston", "guys"].iter().any(|v| t.contains(v))
}

pub fn easy_to_undo(calls: &[String]) -> bool {
    const SAFE: &[&str] = &["open_url", "open_app", "search", "look", "scroll", "media", "seek_video", "system", "read_page", "window",
        "find_files", "switch_tab", "move_character"];
    !calls.is_empty() && calls.iter().all(|c| SAFE.contains(&c.as_str()))
}

/// No answer from the small models: allow what is easy to undo; the rest needs a plain command.
pub fn fallback(text: &str, calls: &[String]) -> bool {
    sounds_like_command(text) || easy_to_undo(calls)
}

async fn ask(http: reqwest::Client, model: &str, body: Value, key: &str) -> Option<bool> {
    let url = format!("https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent");
    let r: Value = http.post(url).header("x-goog-api-key", key).timeout(Duration::from_millis(2200)).json(&body).send().await.ok()?.json().await.ok()?;
    let text: String = r["candidates"][0]["content"]["parts"].as_array()?.iter().filter_map(|p| p["text"].as_str()).collect();
    serde_json::from_str::<Value>(&text).ok()?["for_assistant"].as_bool()
}

pub async fn is_for_dive(http: reqwest::Client, key: String, text: String, recent: Vec<String>, last_reply: String) -> Option<bool> {
    let started = trace::now_ms();
    let prompt = format!(
        "A voice assistant called Doom / Doctor Doom / Dive / Jarvis controls the user's computer (open sites, search, play, pause, like, click, scroll, send, delete, window control, answer questions). \
Its microphone is always on, in a room where the user also talks to other people and videos play. The user speaks Hindi, English or Hinglish; the transcript can have spelling mistakes.\n\
What the user asked the assistant before (oldest first): {}\nThe assistant's last reply: {}\nNew sentence heard: \"{text}\"\nWas this new sentence said TO the assistant?\n\
true: a command or question the assistant can act on (\"ab is video ko kholo\", \"like karo\", \"neeche scroll karo\", \"YouTube pe jao\"), a correction of what it just did, or a short answer to its reply. \"Buddy\", \"bro\" or \"bhai\" can mean the assistant when a computer command follows.\n\
false: talk with another person (names someone else, office or family talk, plans, feelings, food, a phone call), narration, lyrics or speech from a video, or a sentence fragment with no request. If you are not sure, answer false.",
        if recent.is_empty() { "(nothing yet)".into() } else { recent.join(" | ") },
        if last_reply.is_empty() { "(none)" } else { &last_reply },
    );
    let body = json!({
        "contents": [{"role": "user", "parts": [{"text": prompt}]}],
        "generationConfig": {"temperature": 0, "maxOutputTokens": 60, "thinkingConfig": {"thinkingLevel": "minimal"},
            "responseMimeType": "application/json",
            "responseSchema": {"type": "OBJECT", "properties": {"for_assistant": {"type": "BOOLEAN"}}, "required": ["for_assistant"]}},
    });
    // Both small models race: one of them is often overloaded for seconds.
    let first = ask(http.clone(), MODELS[0], body.clone(), &key);
    let second = async {
        tokio::time::sleep(Duration::from_millis(500)).await;
        ask(http, MODELS[1], body, &key).await
    };
    tokio::pin!(first, second);
    let answer = tokio::select! {
        a = &mut first => if a.is_some() { a } else { second.await },
        b = &mut second => if b.is_some() { b } else { first.await },
    };
    trace::log("judge", json!({"text": text, "for_me": answer, "took_ms": trace::now_ms() - started}));
    answer
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn hears_its_names() {
        for t in ["Hey Doom, open YouTube", "डॉक्टर डूम यूट्यूब खोलो", "Dr Doom", "doctor room open chrome", "Jarvis!"] {
            assert!(names_dive(t), "{t}");
        }
        for t in ["the room is big", "a deep diver", "chai pila do"] {
            assert!(!names_dive(t), "{t}");
        }
    }
    #[test]
    fn commands() {
        assert!(sounds_like_command("is video ko pause karo") && !sounds_like_command("lunch mein kya hai"));
        assert!(!easy_to_undo(&["type_text".into()]) && easy_to_undo(&["look".into(), "scroll".into()]));
    }
}
