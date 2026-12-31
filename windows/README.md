# Monster Dive for Windows

Talk to your PC in Hindi, English or Hinglish. Same voice and same Doctor Doom as the Mac app.
**Test version**: it has been built and its voice part is tested, but it still needs testing on real PCs.

- `core/`: the Gemini Live session, "was that said to me?", what needs a Yes, site searches. No Windows calls: `cargo test -p dive-core` runs anywhere.
- `app/`: sound, Doom, the talk key, the Yes / No window and the tools.
- `vendor/`: reading the screen, clicking, typing and dragging from [BUA Dive](https://github.com/AliSharjeell/BUADive) (MIT, © 2026 Ali Sharjeel). See [vendor/README.md](vendor/README.md).

Build on Windows: `cargo build --release -p monster-dive`. On a Mac: `./build.sh`. How to use and test it: [START-HERE.txt](START-HERE.txt).
