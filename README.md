# AnkiIOS

An open-source iOS client for Anki, built the same way AnkiDroid is built: the
real Anki engine ([ankitects/anki](https://github.com/ankitects/anki)'s Rust
`rslib`) does all scheduling, rendering, searching, importing and syncing, and a
native UI sits on top. The architecture and flows are ported from
[AnkiDroid](https://github.com/ankidroid/Anki-Android) and its
[backend bridge](https://github.com/ankidroid/Anki-Android-Backend).

> **Status:** early, unreleased. The Rust core and bridge build and pass their
> tests; the Swift app has not yet been compiled in Xcode (see
> [Verification](#verification)).

## Architecture

```
 SwiftUI app (App/)                    Deck list · Reviewer (WKWebView) · Editor · Browser · Sync · Options
        │
 AnkiKit (Swift package)               AnkiCollection · StudySession · SyncService · CardHTML/CardRenderer
        │   AnkiBackend+Generated.swift   ← one typed Swift method per backend RPC (263), generated
        │   Proto/anki/*.pb.swift              ← protobuf messages (protoc-gen-swift)
        ▼
 AnkiBridgeC (C ABI, rslib-bridge/)    anki_open_backend · anki_run_method(service, method, bytes) · anki_free_buffer
        │
 anki/rslib (git submodule, 26.09.4)   Anki's Rust core: v3 scheduler, FSRS, templates, search, sync, import/export
```

This matches how desktop (pylib's `rsbridge`) and AnkiDroid (JNI) talk to the core:
every call is `(service index, method index, protobuf bytes) → protobuf bytes`.

- **`rslib-bridge/`**: a ~150-line Rust crate exposing a C ABI. It catches
  panics, returns errors as encoded `BackendError`, and is thread-safe.
- **`tools/swift-codegen/`**: the Swift counterpart of AnkiDroid's
  `GeneratedBackend.kt`. It reads the descriptor set that rslib was compiled
  with, so service/method indices always match. It uses Anki's own
  `anki_proto_gen::get_services` and emits methods like
  `deckTree(now:) -> Anki_Decks_DeckTreeNode`. Property names follow a port of
  swift-protobuf's naming rules (`deck_id` → `deckID`).
- **`AnkiKit/`**: the backend wrapper plus app-level logic:
  - `StudySession`: queue → render → answer, with bury, suspend, flag, mark and undo
  - `CardRenderer` / `CardHTML`: `[sound:]`/TTS extraction, play buttons,
    `[[type:]]` answers, night mode, MathJax
  - `SyncService`: AnkiWeb or custom-server login, normal/full sync, media sync
  - `CollectionOps`: deck tree, notes, browser rows, `.apkg` import, deck options
- **`App/`**: the SwiftUI app (iOS 17+). Card HTML is shown in a `WKWebView`,
  and media is served from the collection folder through an `anki-media://`
  URL scheme handler.

## Features

| Area | What works |
|---|---|
| Decks | Nested deck tree with new/learn/review counts, collapse/expand, create/rename/delete, "studied today" |
| Study | v3 scheduler, interval labels on buttons, FSRS (if enabled), type-in answers with diff, audio (`[sound:]`, TTS), video, MathJax, night mode, tap to reveal, undo, bury/suspend card or note, flags, mark, edit note while reviewing, congrats screen |
| Notes | Add (any notetype, any deck, tags, rapid entry), edit, attach photos |
| Browser | Full Anki search syntax, sort field/deck/due columns, flag/suspend/mark colours, tap to edit |
| Sync | AnkiWeb or self-hosted server login (key stored in Keychain), incremental sync, full upload/download prompt, media sync with progress, cancel |
| Import/export | `.apkg` (Files, Share sheet, "Open in…"), `.colpkg` restore (with confirmation), `.colpkg` export, automatic backups when backgrounded |
| Options | New/review limits, learning/relearning steps, max interval, burying, FSRS toggle and desired retention |

**Not yet done:** statistics graphs, the full deck-options and card-template
editors (desktop's Svelte pages; AnkiDroid embeds them in a web view, and that
would work here too), filtered and custom-study decks, image occlusion editing,
audio recording, widgets, and localisation of the native UI. Strings coming
from the backend are already translated.

## Building (macOS)

Install full Xcode (15 or later), Python 3, [rustup](https://rustup.rs), and
`brew install protobuf swift-protobuf xcodegen`.

```sh
git clone --recursive <this repo> && cd anki-ios
rustup toolchain install 1.98.1 --profile minimal
scripts/build-ios.sh            # Rust core for device/simulator/macOS → xcframework,
                                # Swift protos + typed API, App/AnkiIOS.xcodeproj
scripts/fetch-web-assets.sh     # optional: bundle MathJax
open App/AnkiIOS.xcodeproj      # set your signing team, run
```

The app workspace pins Rust **1.98.1** with LLVM **22.1.8**. Rust's
bundled LLVM fork includes the Mach-O objcopy fix that aligns `__LINKEDIT`
entries to pointer size. Rust 1.98.0 includes the same fix. The previous
Rust 1.97.1 pin shipped LLVM 22.1.6. With the older LLVM, stripping debug info
can leave a proc-macro dylib's string table only four-byte aligned, which
macOS 27 dyld rejects when rustc loads it. The workspace disables stripping
for build-time crates in both dev and release, including Cargo's automatic
debug-info stripping. The dev wildcard dependency profile also sets
`strip = "none"` because Cargo applies it after the build override. Anki's
standalone workspace retains its own pin.
[Rust issue #157750](https://github.com/rust-lang/rust/issues/157750) ·
[LLVM alignment fix](https://llvm.googlesource.com/llvm-project/llvm/+/4e8e6ca163f769217ba46ae3ed267013e5b4e408%5E%21/) ·
[Rust 1.98.1 bundled LLVM source](https://github.com/rust-lang/llvm-project/blob/52ed14fcd56afc30f9cccd8ca8ce237c2eef7e04/llvm/lib/ObjCopy/MachO/MachOLayoutBuilder.cpp#L239)

Run `scripts/build-ios.sh --debug` for a debug bridge. Normal runs use
Cargo's incremental build checks and reuse the packaged XCFramework when
the archives, header and packaging inputs match. A framework produced by
the previous script has no input fingerprint, so use the resume command
to keep it when recovering from a failed generation step.

From the repository root on macOS, if the bridge and
`out/anki_descriptors.bin` already exist from the same Anki checkout:

```sh
rustup toolchain install 1.98.1 --profile minimal
scripts/build-ios.sh --resume
(cd AnkiKit && swift test)
```

Resume reuses the descriptor set and XCFramework and generates the Swift
sources and Xcode project. Use it with the matching Anki checkout and proto
sources. For Swift generation alone, run `scripts/gen-swift.sh`. It needs
protoc and the SwiftProtobuf plugin, and can create a descriptor from the
sorted proto files when a bridge build has yet to produce one. The typed
generator always uses the native Rust host target, the dev profile, and
`target/swift-codegen`.

Tests:

```sh
(cd AnkiKit && swift test)      # Swift unit + end-to-end tests against the real backend (macOS)
scripts/test-linux.sh           # Rust bridge + codegen tests (needs protoc and a C compiler)
```

After bumping the `anki` submodule, rerun `scripts/build-ios.sh`. The
descriptor set, generated API and protos are all rebuilt from it.

The build and Linux test scripts apply the iOS sync patch to the pinned Anki
submodule. For direct Cargo commands, apply it first with
`bash scripts/apply-anki-patches.sh`. The Swift sync coordinator requires the
updated bridge. Rebuild the XCFramework with `scripts/build-ios.sh` on macOS
before using `--resume` again.

For an incremental TestFlight build, close Xcode and run
`bash scripts/build-ios.sh` from the repository root. The generator checks
credential source target membership and carries forward signing and build
version values from the existing `App/AnkiIOS.xcodeproj`. Reopen the project,
select the AnkiIOS scheme and a generic iOS device, then archive with your
next TestFlight build number. The normal build reuses the Cargo and Xcode
caches.

## Verification

The development machine for this first version was Linux, without Xcode, so:

- ✅ Anki's Rust core and the bridge build, and **7 Rust integration tests
  pass**. They go through the C ABI using indices from the generated API and
  cover:
  - a full study flow
  - error handling, garbage input and panics
  - type-in answers and audio tags
  - answer + undo
  - nested decks + deck-options update
  - browser rows
  - `.colpkg` export → re-import
- ✅ Codegen unit tests pass. Every `Anki_*` type, field and enum case used by
  hand-written Swift was checked against the generated naming.
- ✅ The protobuf-free Swift (`CardHTML`, step parsing) was compiled with
  Swift 6.4 on Linux, and its 8 XCTest cases pass.
- ❌ **Not yet done:** compiling the full Swift package and app in Xcode, and
  running `swift test` / the app in the simulator. Expect a round of
  compile fixes the first time it is built in Xcode.

## Licensing and naming

- Anki's core is **AGPL-3.0-or-later** and AnkiDroid is **GPL-3.0-or-later**,
  so this project is AGPL-3.0-or-later (see `LICENSE`). If you distribute
  builds, you must offer the corresponding source.
- "Anki" and "AnkiMobile" are trademarks of Ankitects. AnkiMobile is the
  official, paid iOS app, and its sales fund Anki's development. **Rename the
  app (display name and bundle id in `App/project.yml` /
  `App/Resources/Info.plist`) before distributing it**, and don't present it as
  official.
- Distributing GPL/AGPL software through the App Store has known licence
  conflicts. Get advice before publishing there.
