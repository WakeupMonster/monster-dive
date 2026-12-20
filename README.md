# Monster Dive

Wakeup Monster's voice agent for the Mac. Say what you want, in Hindi, English or Hinglish, and it does it.
Native Swift, Mac-first. The voice is Gemini Live (real time). Actions go straight through macOS, with no screenshot round trip.

## Build and install

```bash
./scripts/build-app.sh        # builds, signs with Apple Development, installs to /Applications
open "/Applications/Monster Dive.app"
```

Signing with the Apple Development certificate keeps macOS permissions across rebuilds.

## First run

1. Allow **Accessibility**, **Screen Recording** and **Microphone** for Monster Dive (System Settings > Privacy & Security).
2. Menu bar 👾 > Settings: paste the **Gemini API key**. It is saved in the Keychain, never in a file.
3. Press **⌥Space** anywhere and talk. Press it again (or click the pill) to stop. It stops by itself after 3 quiet minutes.

## How it is fast

| Request | What happens |
|---|---|
| "YouTube pe rajat.ships search karo" | `search` opens the results page directly: one step |
| "Chrome kholo", "open Gmail" | `open_app` / `open_url`: one step |
| "Subscribe pe click karo" | `click` finds the button by name through macOS accessibility, with no screenshot |
| Anything unclear on screen | `look` returns numbered buttons/links plus one screenshot, then `click #N` |

## Logs

Every session writes `~/Library/Logs/Monster Dive/trace.jsonl`, one JSON line per event, on this Mac only:

- what was heard
- each tool call and its arguments
- the result or exact error, and how long it took
- `latency`: ms from the end of your speech to the first action or voice

## Testing without speaking (development only)

```bash
defaults write ai.wakeupmonster.dive devInbox -bool true    # then relaunch
echo "search rajat.ships on YouTube" > ~/Library/Application\ Support/Monster\ Dive/inbox.txt
```

Turn it off with `defaults delete ai.wakeupmonster.dive devInbox`.
