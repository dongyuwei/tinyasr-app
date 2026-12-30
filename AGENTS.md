# AGENTS.md

## Build, test, and verify

After any code change (excludes documents and markdown-only edits), run in order and ensure all pass
before committing:

```bash
sh format-code.sh
sh unit-tests.sh
bash build.sh
```

`tinyasr-app.xcodeproj` is generated: edit `scripts/gen-xcodeproj.py` (file lists, build settings,
schemes) and re-run `python3 scripts/gen-xcodeproj.py` instead of hand-editing `project.pbxproj` or the
`.xcscheme` files. The generator is deterministic; adding a source file only changes that file's IDs.

Key entry points:
- `bash build.sh` — Release build of both products targeting macOS 14.0
  (`MACOSX_DEPLOYMENT_TARGET`); app and CLI are published to `/tmp/tinyasr-app/build/release/`.
  Uses `/tmp/tinyasr-app-release.lock` and a temp DerivedData (cleaned on exit), then swaps staged
  outputs into place without deleting `/tmp/tinyasr-app`. Signs ad-hoc (`-`) by default; pass
  `CODE_SIGN_IDENTITY="Name"` with a stable local codesigning identity so macOS Accessibility grants
  survive rebuilds. Requires Rust/cargo (via rustup) on the FIRST tinyasr build only;
  `scripts/get-tinyasr.sh` caches a universal `libtinyasr.a` in `tinyasr/dist/` keyed by a stamp
  (pinned commit + script SHA + rustc version + `scripts/tinyasr-Cargo.lock` SHA, built with
  `--locked`) and skips Rust compilation (and the Rust toolchain requirement) on cache hits.
- `sh unit-tests.sh` — headless XCTest suite (no microphone, no real clipboard, no network). Fetches
  the pinned tinyasr static library plus the `zh`, `en` and `lid` models
  (`scripts/fetch-asr-models.sh zh en lid`) into gitignored `tinyasr/`, using a temp DerivedData
  cleaned on exit.
- `bash scripts/fetch-asr-models.sh [zh|en|vad|lid|all]` — unpacks and verifies models into
  `tinyasr/models-unpacked`; the app build phase copies `zh.tzf`, `en-es-it-pt.tzf` and
  `silero_vad.onnx` into `Contents/Resources/asr`. The standalone CLI binary bundles no models: it
  downloads on demand into `~/Library/Application Support/TinyAsrApp/models` (`VoiceModelDirectory()`,
  also used by `VoiceModelManager -init`), shared with the app.
- `sh scripts/install.sh` — copies the app to `~/Applications` and the CLI to `/usr/local/bin`
  (prints the `sudo` command when that directory is not writable).
- `python3 scripts/gen-xcodeproj.py` — regenerates the Xcode project and its three shared schemes.
- `bash scripts/package-release.sh [OUT_DIR]` — packages staged `TinyAsrApp.app` and `tinyasr` into
  `TinyAsrApp-macOS.zip` and `tinyasr-cli-macOS.zip` (`ditto -c -k --norsrc`, so `unzip` keeps codesign
  valid) plus `SHA256SUMS.txt`.
- `.github/workflows/ci.yml` — mirrors hallelujahIM CI: runs headless tests on non-md pushes, builds on
  non-release branches, and on `master` push (or manual `workflow_dispatch` on `master`) uploads an
  ad-hoc signed `build-<shortSHA>` prerelease to GitHub Releases. Pushing a `v*` tag builds and uploads
  a non-prerelease release named after the tag.

Do not override `CONFIGURATION_BUILD_DIR` when invoking `xcodebuild` (pass `-derivedDataPath` instead),
and do not re-sign over an existing signature with `sudo codesign --force`.

## Timeout control (hard rule)

Never block a tool call on a long-running command. A hung build/test stalls the whole session.

- Wrap anything that can take more than ~20 s in the background and poll its log with short commands:
  `nohup bash -c 'sh unit-tests.sh > /tmp/x.log 2>&1; echo "EXIT=$?" >> /tmp/x.log' >/dev/null 2>&1 &`
  then `grep -E "error:|EXIT=" /tmp/x.log` in separate calls.
- Always give foreground commands an explicit bound: `timeout 30 <cmd>`, `timeout 120 bash build.sh`.
- Keep any `sleep` inside a tool call at 15 s or less; poll instead of waiting.
- A CLI/GUI helper that waits for async work must have its own deadline; never rely on a bare
  `NSRunLoop`/semaphore wait that can spin forever. The `tinyasr` CLI enforces `--timeout <seconds>`
  (default 900) via a concurrent-queue watchdog that `_exit(1)`s if the main thread or native engine stalls.

## Architecture

- `Core/` is UI-free and shared by all three targets. `TinyAsrEngine` wraps the tinyasr/tinylid C API
  on one serial queue; `VoiceSessionController` drives a dictation session (mic permission → model
  readiness → optional tinylid auto-detect → recognition → committed transcript) and reports through
  `VoiceSessionDelegate`; `VoiceFileTranscriber` does the same for an audio file. Both accept an
  injected `id<VoiceRecognizing>` engine and `VoiceStubModelManager`-style models so tests never touch
  the network, the microphone or the disk-heavy parts.
- `App/` owns the NSStatusItem menu, the Right Shift hotkey (`VoiceHotkeyMonitor`: listen-only
  CGEvent tap with an `NSEvent` global/local monitor fallback) and the HUD capsule (`VoiceHUDPanel`).
- `CLI/` hosts a minimal `NSApplication` because the transcriber delivers everything on the main
  thread; a bare `NSRunLoop` does not drain the main dispatch queue, and `-stop:` does not unwind
  `[NSApplication run]`, so the completion `exit()`s with the status code.
- Recognized text goes through `VoiceTextOutputWriting`: `VoiceTypedOutput` (default `voiceOutputMode=type`)
  posts Unicode CGEvents into the focused field (needs Accessibility, max 20 UTF-16 code units per
  `CGEventKeyboardSetUnicodeString` call) and falls back to `VoiceClipboardOutput` when typing fails.
  Keep `textOutput` as an optional test override and resolve via `resolvedOutputWriter`.

## Voice input conventions

- Hotkey: a **solo tap of the configured trigger** (default Right Shift keyCode 60; `voiceHotkeyKey`
  can also select Right Option 61 or Fn 63) within 0.6 s on release, via `VoiceHotkeyHandleEvent` in
  `Core/VoiceHotkey.h`. Combinations never trigger: any other key down/up, mouse button down, or other
  modifier cancels the tap; mouse moves/scrolls ignored. Esc cancels an active session. Timestamps
  passed to `VoiceHotkeyHandleEvent` are in seconds (CGEvent ns divided by 1e9 in `VoiceHotkeyMonitor`),
  and only one event source (CGEvent tap, or NSEvent monitors as fallback) feeds the state machine.
  Keep this logic pure (no NSEvent objects) so it stays unit-testable.
- Global key listening requires **Input Monitoring** (`CGPreflightListenEventAccess`, TCC service
  `ListenEvent`), which is separate from **Accessibility** (`AXIsProcessTrusted`, used for `CGEventPost`
  typing). A CGEvent tap handle can exist without `ListenEvent` access yet receive zero key events, so
  never gate `eventTapActive` on tap handle creation alone.
- Only ONE ASR model is in RAM at a time; `TinyAsrEngine` frees the previous model when a session
  finishes or is cancelled and also on system memory pressure.
- At most one engine instance is shared between dictation and file transcription so the two never hold
  two models; each installs its own `onEvents` handler when a session starts.
- Chinese (`zh.tzf`, also zh-Hant) and English (`en-es-it-pt.tzf`) plus the VAD are bundled; every
  other language and the tinylid detector download on demand, verified by SHA-256 + size of the
  **uncompressed** bytes (`VoiceLanguageCatalog` holds hashes for all 38 `.tzf` files, VAD and
  `tinylid.bin`).
- Downloads: `voiceDownloadSource` defaults to `auto` (1.8 s throughput-window probe comparing
  hf-mirror.com and GitHub raw), overridable via `defaults write` to `mirror` or `github`; failures
  are deprioritized and the batch retries twice after 2 s / 5 s, interruptible by `cancel`.
- Defaults (`Core/VoicePreferences.m`): `voiceLanguage=zh-Hans`, `voiceAutoCandidates=zh-Hans,en`,
  `voiceDownloadSource=auto`, `voiceSoundEnabled=YES`, `voiceOutputMode=type`,
  `voiceHotkeyEnabled=YES`. There is no "enable voice input" switch: unlike the input method, the whole
  app exists for dictation.

## Testing rules

- Tests must stay headless: never raise a microphone permission prompt, never write the real
  pasteboard, never hit the network. Inject fakes from `Tests/VoiceTestSupport.h`
  (`VoiceFakeEngine`, `VoiceFakeCapture`, `VoiceFakeTextOutput`, `VoiceStubModelManager`). Always inject
  `sessionController` / `hudPanel` / `fallbackTextOutput` / `openSettingsURL` in AppDelegate tests so
  tests never create real capture, order panels, write the pasteboard, or open System Settings.
- Tests that need the real recognizer use the models unpacked by `scripts/fetch-asr-models.sh` and must
  skip cleanly with a descriptive failure message when a model file is missing.
- `TestVoiceModelManager` asserts that the hashes in `scripts/fetch-asr-models.sh` match
  `VoiceLanguageCatalog`; update both together.

## Comments and style

Keep only necessary comments: concise and to the point; delete stale or non-essential comments.

## Commits

- Commit message should be concise and to the point.
- Only commit or push when explicitly asked by the user.

## User notifications and manual testing

- If a step needs user confirmation or manual GUI action, call `say 'please confirm'`.
- When all tasks of the session are finished, call `say 'task finished'`.
- Manual dictation check: launch the built app, allow Accessibility + Microphone, focus a text field,
  tap Right Shift and speak; the transcript is typed into that field (clipboard fallback on failure).
  `say -o /tmp/hello-en.aiff "Hello, this is a test."` produces a sample file for the CLI/file path.
