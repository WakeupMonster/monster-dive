//! What needs the user's yes in a popup: anything that sends, posts, pays or deletes.
//! Judged by the control that is really on the screen, not by what the model says about it.

fn fold(label: &str) -> String {
    // Gmail puts invisible direction marks inside its labels.
    let label: String = label.chars().filter(|c| !matches!(c, '\u{200b}'..='\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}')).collect();
    label.to_lowercase().trim_matches(|c: char| !c.is_alphanumeric()).split_whitespace().collect::<Vec<_>>().join(" ")
}

/// Whether a button with this label sends, publishes, buys, pays or deletes.
pub fn is_consequential(label: &str) -> bool {
    let l = fold(label);
    if l.starts_with("send to back") || l.starts_with("send backward") {
        return false;
    }
    const WHOLE: &[&str] = &[
        "send", "post", "publish", "comment", "reply", "tweet", "share now", "submit", "submit order", "buy now",
        "place order", "place your order", "pay", "delete", "remove", "unsend", "transfer", "order now", "book now",
        "swipe to pay", "slide to pay", "proceed to pay", "proceed to buy", "proceed to checkout", "checkout",
        "check out", "confirm order", "confirm payment", "confirm and pay", "empty trash", "empty recycle bin",
        "भेजें", "भेजो", "हटाएं", "मिटाएं", "भुगतान करें", "ऑर्डर करें", "खरीदें",
    ];
    const START: &[&str] = &[
        "send ", "delete ", "buy ", "pay ", "publish ", "place order", "post ", "checkout ", "permanently delete",
        "schedule send", "discard ",
    ];
    // Going to a page that shows posts or payments is not sending or paying.
    const HARMLESS: &[&str] = &["post a job", "post insights", "delete history", "pay later info"];
    if HARMLESS.iter().any(|h| l.starts_with(h)) {
        return false;
    }
    // A shortcut is often part of the name: "Send (Ctrl-Enter)".
    let bare = fold(l.split('(').next().unwrap_or(&l));
    WHOLE.contains(&bare.as_str()) || START.iter().any(|p| l.starts_with(p))
}

/// Whether Enter in a text box with this label sends something to people.
pub fn is_message_field(label: &str) -> bool {
    let l = label.to_lowercase();
    ["message", "comment", "reply", "what's on your mind", "what's happening", "संदेश", "मैसेज"].iter().any(|w| l.contains(w))
        && !["search", "खोज"].iter().any(|w| l.contains(w))
}

/// Windows whose text box runs whatever is typed.
pub fn is_shell(process: &str, title: &str) -> bool {
    let p = process.to_lowercase();
    let p = p.trim_end_matches(".exe");
    let t = title.to_lowercase();
    matches!(p, "cmd" | "powershell" | "pwsh" | "windowsterminal" | "wt" | "conhost" | "regedit" | "wsl" | "bash")
        || (p == "explorer" && t == "run")
}

/// A key press that sends or deletes on its own.
pub fn risky_keys(keys: &str) -> bool {
    let k: Vec<String> = keys.to_lowercase().split('+').map(|s| s.trim().to_string()).collect();
    let has = |x: &str| k.iter().any(|p| p == x);
    (has("ctrl") || has("control")) && (has("enter") || has("return")) || has("shift") && (has("delete") || has("del"))
}

pub fn is_program(path: &str) -> bool {
    let low = path.trim().trim_matches('"').to_lowercase();
    [".exe", ".bat", ".cmd", ".com", ".msi", ".ps1", ".vbs", ".vbe", ".js", ".jse", ".wsf", ".wsh", ".scr", ".lnk",
     ".pif", ".reg", ".hta", ".url", ".jar", ".appx", ".msix", ".cpl"].iter().any(|e| low.ends_with(e))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn asks_before_sending_paying_and_deleting() {
        for l in ["Send", "Send (Ctrl-Enter)", "Send \u{202a}(Ctrl-Enter)\u{202c}", "SEND", "Pay ₹499", "Buy Now", "Place Order", "Proceed to Pay", "Delete", "Delete for everyone",
                  "Post", "🗑 Delete…", "Checkout", "Unsend", "भेजें", "Reply", "Proceed to checkout"] {
            assert!(is_consequential(l), "{l}");
        }
        for l in ["Search", "Compose", "Add", "Add to cart", "Send to back", "Posts", "Payments", "Comments", "Reply to all settings page", "Play", "Sender", ""] {
            assert!(!is_consequential(l), "{l}");
        }
    }

    #[test]
    fn enter_in_a_chat_box_sends() {
        assert!(is_message_field("Type a message"));
        assert!(is_message_field("Add a comment…"));
        assert!(!is_message_field("Search messages"));
        assert!(!is_message_field("Address and search bar"));
    }

    #[test]
    fn shells_and_keys() {
        assert!(is_shell("WindowsTerminal.exe", "x") && is_shell("explorer.exe", "Run") && !is_shell("explorer.exe", "Downloads"));
        assert!(risky_keys("ctrl+enter") && risky_keys("Shift+Delete") && !risky_keys("enter") && !risky_keys("ctrl+c"));
        assert!(is_program("C:\\a\\setup.EXE") && !is_program("clip.mp4"));
    }
}
