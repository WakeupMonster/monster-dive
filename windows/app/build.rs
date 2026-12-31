fn main() {
    println!("cargo:rerun-if-changed=doom.ico");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("windows") {
        return;
    }
    winresource::WindowsResource::new()
        .set_icon_with_id("doom.ico", "1")
        .set("ProductName", "Monster Dive")
        .set("FileDescription", "Monster Dive")
        .set("LegalCopyright", "MIT License. Includes parts of BUA Dive, (c) 2026 Ali Sharjeel, MIT")
        .compile()
        .expect("icon");
}
