# tinyasr-app

On-device voice input for macOS, extracted from the voice-input half of
[hallelujahIM](../hallelujahIM): a menu bar app plus a command line tool, both built on the
[tinyasr](https://github.com/dkaraush/tinyasr) / tinylid C libraries. Everything runs locally — no
audio ever leaves the machine.

```
tinyasr-app/
├── App/        menu bar app (NSStatusItem, Right Shift hotkey, HUD capsule, file picker)
├── CLI/        tinyasr command line tool (transcribe an audio file, list languages)
├── Core/       shared, UI-free engine: mic capture, file decoding, tinyasr session, models, HUD palette
├── Tests/      XCTest suite (hotkey, text joining, catalog, models, reader, transcriber, session, app glue)
└── scripts/    tinyasr build, model fetch, project generation, install
```

## Quick start

```bash
sh unit-tests.sh     # fetch tinyasr + models, then run the XCTest suite
bash build.sh        # Release build → /tmp/tinyasr-app/build/release/{TinyAsrApp.app,tinyasr}
sh scripts/install.sh
```

First run of `scripts/get-tinyasr.sh` compiles the pinned tinyasr static library with Rust/cargo
(~1 min) and caches it in the gitignored `tinyasr/dist`; later runs finish in milliseconds.

## Using the app

1. Launch `TinyAsrApp.app`; a microphone icon appears in the menu bar.
2. Allow it once under **System Settings → Privacy & Security → Accessibility** (the menu shows
   “Allow control of this computer…” until then) and grant Microphone access on first dictation.
3. **Tap Right Shift** to start dictating, tap it again to stop. The HUD capsule shows the live
   transcript; when the session ends the text is copied to the **system clipboard** (a menu bar app
   cannot insert text into the focused app the way an input method can), so paste with ⌘V.
4. **Esc** cancels the session.
5. Menu → **Transcribe Audio File…** picks any wav/aiff/caf/m4a/mp3/flac file and transcribes it the
   same way.

Only a **solo** Right Shift tap triggers: combinations such as ⇧⌘S, ⇧Tab, Right Shift + a letter, or
⌥Right Shift never start or stop a session, and holding Right Shift past 0.6 s does nothing.

## Using the CLI

```bash
tinyasr transcribe recording.m4a --language zh-Hans      # prints the text and copies it
tinyasr transcribe recording.m4a --language auto         # detect the language from the audio
tinyasr transcribe recording.m4a --no-clipboard --quiet  # stdout only
tinyasr languages                                        # every code + built-in / download status
```

The CLI and the app share `~/Library/Application Support/TinyAsrApp/models`, so a model downloaded by
either one is reused by the other.

## Models

Chinese (`zh.tzf`) and English (`en-es-it-pt.tzf`) plus the VAD (`silero_vad.onnx`) are bundled in the
app, so dictation in those languages needs no download. Every other language — and the tinylid
detector used by `auto` — downloads on demand (≈30–48 MB) from hf-mirror.com or GitHub, verified by
SHA-256 and size of the uncompressed bytes, with resume, source racing and retries.

## Notes and limitations

- Ad-hoc signed builds are fine for local use. On macOS 26+ an unnotarized app may need to be removed
  and re-added under Accessibility after each rebuild.
- Recognition is single-language per session: one tinyasr session recognizes exactly one language, so
  `auto` detects a language from the first seconds and then transcribes the whole input in it.
- The hotkey needs Accessibility permission for the system-wide CGEvent tap; without it the app falls
  back to `NSEvent` global monitors, which are less reliable.
