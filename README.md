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

1. Launch `TinyAsrApp.app`; a waveform icon appears in the menu bar.
2. Two permissions are needed: **Input Monitoring** (for listening to the global hotkey; macOS tracks
   it as `ListenEvent`) and **Accessibility** / **System & App Protection Override** (for typing text
   into other apps and the hotkey tap fallback). Also grant **Microphone** access on first dictation.
3. **Tap Right Shift** to start dictating, tap it again to stop. You can switch the trigger to **Right
   Option** or **Fn (Globe)** via menu → **Hotkey key** (for Fn, set System Settings → Keyboard →
   “Press 🌐 key to” to **Do Nothing**, otherwise macOS intercepts it for input-source switching or
   emoji). The HUD capsule shows the live
   transcript; when the session ends the text is typed directly into the focused text field by
   default (requires Accessibility). If direct typing is unavailable, the text falls back to the
   clipboard. Use menu → **Insert result** to switch between **Type into focused field** and
   **Copy to clipboard**.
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
either one is reused by the other. `--timeout <seconds>` (default 900) bounds transcription even if the
native engine stalls; exit code is 1 on failure or timeout and 2 on a usage error.

## CI and automatic releases

`.github/workflows/ci.yml` (mirrors hallelujahIM's CI) runs on GitHub Actions (`macos-latest`):

- Every non-doc push runs the headless unit tests and a Release build; non-master branches do not
  publish releases.
- Every push to `master` (or **Actions → CI → Run workflow** on `master`) publishes a prerelease tagged
  `build-<shortSHA>` with:
  - `TinyAsrApp-macOS.zip` (universal app bundling zh/en models + VAD)
  - `tinyasr-cli-macOS.zip` (universal `tinyasr` CLI)
  - `SHA256SUMS.txt`
- Pushing a tag starting with `v` (e.g. `git tag v1.0.0 && git push origin v1.0.0`) publishes a
  non-prerelease release named after the tag.

CI builds are **ad-hoc signed** and not notarized. After downloading `TinyAsrApp-macOS.zip` from a
browser, run `xattr -dr com.apple.quarantine TinyAsrApp.app` (or right-click → Open) on first launch.
Because ad-hoc TCC grants bind to the binary CDHash, re-approve Input Monitoring and Accessibility on
each update (`tccutil reset ListenEvent com.tinyasr.app.TinyAsrApp` and
`tccutil reset Accessibility com.tinyasr.app.TinyAsrApp` clear stale entries first). Local builds with
`CODE_SIGN_IDENTITY="Your Local Cert"` keep permissions across rebuilds.

## Models

Chinese (`zh.tzf`) and English (`en-es-it-pt.tzf`) plus the VAD (`silero_vad.onnx`) are bundled in the
app (`Contents/Resources/asr`), so dictation in those languages needs no download. The standalone CLI
binary has no bundled models: it downloads whatever it needs — including `zh`/`en` and VAD, and the
tinylid detector for `--language auto` — into the shared `models` directory above. Every other language
and the tinylid detector download on demand (≈30–48 MB) from hf-mirror.com or GitHub, verified by
SHA-256 and size of the uncompressed bytes, with resume, source racing and retries.

## Notes and limitations

- Ad-hoc signed builds (`CODE_SIGN_IDENTITY=-`, the default) have a designated requirement bound to
  the binary's CDHash, so Accessibility permission is invalidated by every rebuild. For local use with
  a stable local codesigning identity in your keychain, run
  `CODE_SIGN_IDENTITY="Your Local Cert" bash build.sh` before `sh scripts/install.sh` so the grant
  persists across rebuilds. If switching an already-authorized ad-hoc build to a certificate-signed
  one, run `tccutil reset Accessibility com.tinyasr.app.TinyAsrApp` once and re-grant in System
  Settings so the stale CDHash record is removed.
- Recognition is single-language per session: one tinyasr session recognizes exactly one language, so
  `auto` detects a language from the first seconds and then transcribes the whole input in it.
- The hotkey needs Accessibility permission for the system-wide CGEvent tap; without it the app falls
  back to `NSEvent` global monitors, which are less reliable.
