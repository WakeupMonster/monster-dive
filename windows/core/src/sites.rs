//! Sites people name like apps, and how to search them in one step.

const SITES: &[(&str, &str)] = &[
    ("youtube", "https://www.youtube.com"), ("gmail", "https://mail.google.com"), ("google", "https://www.google.com"),
    ("instagram", "https://www.instagram.com"), ("facebook", "https://www.facebook.com"), ("linkedin", "https://www.linkedin.com"),
    ("twitter", "https://x.com"), ("x", "https://x.com"), ("netflix", "https://www.netflix.com"), ("amazon", "https://www.amazon.in"),
    ("flipkart", "https://www.flipkart.com"), ("github", "https://github.com"), ("reddit", "https://www.reddit.com"),
    ("google drive", "https://drive.google.com"), ("drive", "https://drive.google.com"), ("google docs", "https://docs.google.com"),
    ("google sheets", "https://sheets.google.com"), ("sheets", "https://sheets.google.com"), ("google calendar", "https://calendar.google.com"),
    ("google meet", "https://meet.google.com"), ("maps", "https://maps.google.com"), ("google maps", "https://maps.google.com"),
    ("hotstar", "https://www.hotstar.com"), ("primevideo", "https://www.primevideo.com"), ("zomato", "https://www.zomato.com"),
    ("swiggy", "https://www.swiggy.com"), ("wikipedia", "https://www.wikipedia.org"), ("chatgpt", "https://chatgpt.com"),
    ("whatsapp web", "https://web.whatsapp.com"), ("google flights", "https://www.google.com/travel/flights"),
    ("flipkart minutes", "https://www.flipkart.com/grocery-supermart-store?marketplace=HYPERLOCAL"),
];

const SEARCH: &[(&str, &str)] = &[
    ("youtube", "https://www.youtube.com/results?search_query=%@"), ("primevideo", "https://www.primevideo.com/search/ref=atv_nb_sr?phrase=%@"),
    ("hotstar", "https://www.hotstar.com/in/search?q=%@"), ("netflix", "https://www.netflix.com/search?q=%@"),
    ("google", "https://www.google.com/search?q=%@"), ("amazon", "https://www.amazon.in/s?k=%@"),
    ("flipkart", "https://www.flipkart.com/search?q=%@"), ("flipkart minutes", "https://www.flipkart.com/search?q=%@&marketplace=HYPERLOCAL"),
    ("amazon fresh", "https://www.amazon.in/s?k=%@&i=nowstore"), ("blinkit", "https://blinkit.com/s/?q=%@"),
    ("zepto", "https://www.zeptonow.com/search?query=%@"), ("flights", "https://www.google.com/travel/flights?q=%@"),
    ("instagram", "https://www.instagram.com/explore/search/keyword/?q=%@"), ("maps", "https://www.google.com/maps/search/%@"),
    ("wikipedia", "https://en.wikipedia.org/w/index.php?search=%@"), ("github", "https://github.com/search?q=%@"),
    ("reddit", "https://www.reddit.com/search/?q=%@"), ("x", "https://x.com/search?q=%@"),
    ("linkedin", "https://www.linkedin.com/search/results/all/?keywords=%@"), ("spotify", "https://open.spotify.com/search/%@"),
    ("gmail", "https://mail.google.com/mail/u/0/#search/%@"), ("images", "https://www.google.com/search?tbm=isch&q=%@"),
    ("news", "https://news.google.com/search?q=%@"), ("swiggy", "https://www.swiggy.com/search?query=%@"),
    ("zomato", "https://www.zomato.com/search?q=%@"),
];

/// One name for the ways people say a site. Prime Video is not Amazon's shop.
pub fn key(raw: &str) -> String {
    let low = raw.trim().to_lowercase().replace('_', " ");
    let mut k = low.as_str();
    for p in ["https://", "http://", "www."] {
        k = k.strip_prefix(p).unwrap_or(k);
    }
    for e in ["/", ".com", ".in"] {
        k = k.strip_suffix(e).unwrap_or(k);
    }
    let flat = k.replace(' ', "");
    match flat.as_str() {
        f if f.contains("prime") && !f.contains("primeday") => "primevideo".into(),
        f if f.contains("hotstar") => "hotstar".into(),
        "yt" | "youtube" => "youtube".into(),
        "insta" => "instagram".into(),
        "twitter" => "x".into(),
        "minutes" => "flipkart minutes".into(),
        "googleflights" => "flights".into(),
        "googlemaps" => "maps".into(),
        _ => k.to_string(),
    }
}

pub fn home(name: &str) -> Option<&'static str> {
    let k = key(name);
    let k = match k.as_str() { "flights" => "google flights", other => other };
    SITES.iter().find(|(n, _)| *n == k).map(|(_, u)| *u)
}

pub fn encode(q: &str) -> String {
    q.bytes().map(|b| if b.is_ascii_alphanumeric() || b"-_.~".contains(&b) { (b as char).to_string() } else { format!("%{b:02X}") }).collect()
}

/// The search page for a site. An unknown site is searched through Google.
pub fn search(site: &str, query: &str) -> String {
    let k = key(site);
    match SEARCH.iter().find(|(n, _)| *n == k) {
        Some((_, t)) => t.replace("%@", &encode(query)),
        None if k.is_empty() => SEARCH.iter().find(|(n, _)| *n == "google").map(|(_, t)| t.replace("%@", &encode(query))).unwrap_or_default(),
        None => format!("https://www.google.com/search?q={}", encode(&format!("{query} site:{k}"))),
    }
}

/// How alike two names are (0 = same), as a part of the longer one's length.
pub fn distance(a: &str, b: &str) -> f64 {
    let norm = |s: &str| s.to_lowercase().replace('+', " plus ").split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty()).collect::<Vec<_>>().join(" ");
    let (a, b): (Vec<char>, Vec<char>) = (norm(a).chars().collect(), norm(b).chars().collect());
    if a.is_empty() || b.is_empty() {
        return 1.0;
    }
    let mut row: Vec<usize> = (0..=b.len()).collect();
    for i in 0..a.len() {
        let mut prev = row[0];
        row[0] = i + 1;
        for j in 0..b.len() {
            let cost = (row[j + 1] + 1).min(row[j] + 1).min(prev + usize::from(a[i] != b[j]));
            prev = row[j + 1];
            row[j + 1] = cost;
        }
    }
    row[b.len()] as f64 / a.len().max(b.len()) as f64
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn names_and_searches() {
        assert_eq!(key("Amazon Prime"), "primevideo");
        assert_eq!(home("YouTube"), Some("https://www.youtube.com"));
        assert_eq!(search("youtube", "lo-fi & chill"), "https://www.youtube.com/results?search_query=lo-fi%20%26%20chill");
        assert!(search("espncricinfo.com", "kohli").contains("site%3Aespncricinfo"));
    }
    #[test]
    fn spoken_folder_names() {
        assert!(distance("Boom Plus Bold", "Doom + Board") <= 0.34);
        assert!(distance("Boom Plus Bold", "Screenshots") > 0.5);
    }
}
