# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Toolchain (project-scoped)

The build chain is pinned under `.toolchain/` (gitignored, ~5 GB) so the host doesn't need a global Flutter / Android SDK install:

- `.toolchain/flutter/bin/flutter` — Flutter 3.41.7 (anything ≥3.38.4 satisfies `pubspec.lock`)
- `.toolchain/android-sdk/` — Android SDK with `platforms;android-36`, `build-tools;36.0.0`, `ndk;27.0.12077973`, `cmake;3.22.1`, `platform-tools`
- JDK 17 or 21 from the host (`/usr/lib/jvm/java-21-openjdk-amd64` is what `flutter config --jdk-dir` points at)

`yuuna/android/local.properties` hard-codes `flutter.sdk` and `sdk.dir` to those project-scoped paths. The root `pixi.toml` sources `scripts/env.sh` on activation, which puts `.toolchain/flutter/bin` and the SDK's `platform-tools` on `PATH` and sets `ANDROID_HOME`/`ANDROID_SDK_ROOT`, so run everything as `pixi run <task>` (or `pixi shell` for raw `flutter` commands).

If `.toolchain/` is missing, see PR #494's `Dockerfile` (root) for the canonical install recipe; bump versions to match `pubspec.lock`.

## Common commands (pixi tasks, run from the repo root)

```bash
pixi run pub-get         # flutter pub get; ~10 s
pixi run build           # arm64 release APK (flutter build apk --release --target-platform android-arm64)
pixi run install         # build + adb install -r the release APK
pixi run run             # install + launch
pixi run build-debug     # arm64 debug APK; ~2 min — skips R8/AOT, readable stacktraces
pixi run install-debug   # build + adb install -r the debug APK
pixi run run-debug       # debug install + launch
pixi run run-profile     # flutter run --profile hot-deploy (fastest near-release iteration)
pixi run build-all-abis  # --split-per-abi release APKs for distribution; ~6 min
pixi run codegen         # build_runner: regenerate *.g.dart (Isar collections + dart_mappable)
pixi run analyze         # flutter analyze
pixi run clean           # flutter clean

# Crash check after launching:
adb logcat -d | grep -E "AndroidRuntime|FATAL"
```

`scripts/install.sh [release|debug]` installs the newest matching APK from `yuuna/build/app/outputs/flutter-apk/`.

There is **no test suite** in the repo. CI runs `flutter analyze --no-fatal-infos --no-fatal-warnings` (errors fail the build; the many pre-existing warnings and infos do not) and checks that the committed `*.g.dart` files match a fresh `build_runner` run.

Signing: if `yuuna/android/key.properties` exists (gitignored; `storeFile`/`storePassword`/`keyAlias`/`keyPassword`, `storeFile` relative to `android/app/`), it signs **both** release and debug builds, so a local build installs over a GitHub release. Without it both fall back to the debug keystore below. Either way the app id is upstream's `app.arianneorpilla.yuuna`, so installs refuse to upgrade the Play Store version of jidoujisho — uninstall first, or change `applicationId` to install side-by-side.

Versioning: `android/app/build.gradle` sets `versionCode` to the commit count and `versionName` to `<major>.<minor>.<count>`, with major.minor from `pubspec.yaml`'s `version:` (bump it there by hand; its patch and `+build` parts are ignored, and so is `--build-number`). Per-ABI APKs then get `100 * versionCode + 1/2/3`. A shallow clone falls back to the pubspec values locally and fails the build under CI. Never rewrite `main`'s history: the commit count must only grow.

## Releases

Every push to `main` that passes `.github/workflows/ci.yml` publishes the three split-per-ABI APKs as a GitHub release tagged `v<versionName>`; Obtainium on the phone installs the one matching its ABI. Pushes that touch only docs (`**.md`, `docs/`, `fastlane/`, `chisa/`, `legacy/`) don't release; PRs run the checks plus an arm64 build signed with a throwaway key. CI signs with the keystore in the repo secrets (`KEYSTORE_BASE64`, `KEYSTORE_PASSWORD`, `KEY_ALIAS`, `KEY_PASSWORD`; the key is jidoujisho's own, not Yagi's), which must stay the key the installed app was signed with: the workflow's `EXPECTED_CERT_SHA256` enforces this and refuses to publish otherwise.

The debug keystore is pinned to `yuuna/android/keys/debug.keystore` (gitignored — generated locally with `keytool -genkey -keystore yuuna/android/keys/debug.keystore -storepass android -keypass android -alias androiddebugkey -keyalg RSA -keysize 2048 -validity 10950 -dname "CN=Android Debug, O=Android, C=US"`). This avoids the default `~/.android/debug.keystore` which various tooling silently regenerates, breaking `adb install -r` with `INSTALL_FAILED_UPDATE_INCOMPATIBLE` between rebuilds. After cloning fresh, regenerate the keystore once with the command above before the first build.

## Repository layout

- `yuuna/` — **the current Flutter app** (jidoujisho 2.x, codename "Yuuna"). All active development happens here.
- `chisa/` — frozen 1.x source ("Chisa" generation). Reference only; not built.
- `legacy/` — frozen 0.x source. Reference only.
- `docs/` — generated dartdoc HTML for the wiki.
- `fastlane/` — Play Store metadata.
- `.github/workflows/ci.yml` — checks + release on every push to `main` (see Releases).
- `Dockerfile` — installs Flutter + Android SDK; intended for reproducible APK builds (origin: PR #494).

## yuuna/ architecture

### Barrel imports

Everything in `yuuna/lib/src/<domain>/` is re-exported by a sibling barrel file at `yuuna/lib/<domain>.dart`. Code imports `package:yuuna/dictionary.dart` rather than individual files. When adding a new public symbol, also export it from the barrel.

### State + storage

- **Riverpod** for app-wide DI. Single root `appProvider = ChangeNotifierProvider<AppModel>(...)` in `lib/src/models/app_model.dart` is the god-object holding active language, active dictionary set, decks, current media, etc.
- **Hive** for key/value preferences (settings, history, ephemeral state). Boxes are opened in `AppModel.initialise()`.
- **Isar 3** for the dictionary corpus (entries, headings, tags, frequencies, pitches). Schema files end in `.g.dart` and are generated by `build_runner`.

Generated `*.g.dart` files are committed. Re-run `build_runner` after editing any `@collection`, `@CopyWith`, or `@MappableClass` annotated source.

### Extension points (the codebase is built around three abstract bases)

- **`Language`** (`lib/src/language/language.dart`) — locale, fonts, text segmentation, search prep. Implementations: `JapaneseLanguage`, `EnglishLanguage`. Add a language by subclassing and registering in `AppModel.languages`.
- **`MediaSource`** (`lib/src/media/media_source.dart`) — entries that appear under a `MediaType` (Player / Reader / Viewer / Dictionary). Each source declares `implementsSearch`, `implementsHistory`, and how to launch its detail page. Implementations live in `lib/src/media/sources/`.
- **`DictionaryFormat`** (`lib/src/dictionary/dictionary_format.dart`) — file-format adapters that import a dictionary archive into Isar. Implementations: `YomichanFormat`, `MigakuDictionaryFormat`, `AbbyyLingvoFormat` (in `lib/src/dictionary/formats/`). Each format provides top-level `prepareEntries`/`prepareTags`/etc. functions called from a separate isolate.

`YomichanFormat`'s import path also splits Jitendex-style multi-sense entries into one `DictionaryEntry` per sense at write time. The splitter (`_splitDefinitionBySense` in `formats/yomichan_dictionary_format.dart`) walks the structured-content tree for the canonical `<ul data-content="sense-groups">` marker; if it holds two or more `<li data-content="sense-group">` items, each becomes its own entry sharing the same `DictionaryHeading`. The same list also carries a trailing `<li data-content="forms">` (spelling/reading variants table) on most entries: it does **not** count towards the split and is re-wrapped as `<div data-content="forms">` at the end of the last sense, mirroring the single-sense shape (`div[sense-group]`, `div[forms]`). Counting it used to split ~17k one-sense headwords into a sense plus a forms-only entry. While walking, `_extractAndStripTagSpans` lifts every inline `<span data-content="*-info">` (POS, miscellaneous, field, dialect) into the entry's tags — Jitendex's `tag_bank_*.json` doesn't predeclare these codes, so the import synthesizes `DictionaryTag` rows on the fly using the span's text content (chip name) and `title` (tooltip). Single-sense entries and non-Jitendex Yomichan dictionaries pass through unchanged.

### Import batching (Yomichan)

The Yomichan import path uses a file-private `_ImportBatcher` (in the same `formats/yomichan_dictionary_format.dart`) that owns the write transactions instead of `dictionary_utils.dart`. Each of the four `prepare*` callbacks pushes rows into the batcher (`addTag` / `addEntry` / `addPitch` / `addFrequency`); `maybeFlush(isar)` drains the pending lists via `putAllSync` once 10000 leaf rows (entries + pitches + frequencies) have accumulated. `prepareTags` and the final `finalizeYomichanImport` always flush regardless of count.

Three things that look load-bearing but aren't, and that must stay deleted if anyone "fixes" them:

- `heading.entries.add(entry)`, `heading.pitches.add(pitch)`, `heading.frequencies.add(frequency)` — these are `@Backlink` IsarLinks (declared in `dictionary_heading.dart`), which Isar derives from the matching forward link (`entry.heading.value = heading` etc.). Mutating the backlink set in-memory and re-putting the heading does nothing useful and previously paid for ~100k unnecessary heading writes per import.
- The within-batch heading cache (`_hotHeadings`) **must be cleared on every flush**. Keeping it across the whole import (the first version did this) pins ~50 MB of Dart objects in old-gen on a 200k-entry archive and the import visibly slows after the first ~100k entries from lengthening GC pauses.
- Adaptive batch sizing with halve-on-failure / grow-on-success. The first version had this and it interacted badly with transient errors — the threshold is now a fixed 10000.

`preparePitchesYomichanFormat` does the work for **both** pitches and frequencies in one pass over `term_meta_bank_*.json` (dispatched by item `type`) — `prepareFrequenciesYomichanFormat` is a deliberate no-op so the file is parsed once instead of twice. The outer `writeTxnSync` in `depositDictionaryDataHelper` (`dictionary_utils.dart`) is gone — each flush owns its own transaction. Failures are rolled back atomically by an inline cleanup-delete in the catch block (queries `DictionaryEntry`/`Tag`/`Pitch`/`Frequency` rows where `dictionary.id == params.dictionary.id` and deletes them, then drops orphaned headings the same way `deleteDictionaryHelper` does). Progress sends are throttled to every 250 items to keep `SendPort` traffic bounded on a 200k-entry import.

Migaku and ABBYY don't use the batcher — they're small enough that one `writeTxnSync` wrapping the whole format body suffices. They DO need that wrapper now that the outer txn is gone; don't delete it.

At render time (`pages/implementations/dictionary_structured_content_page.dart`), `dictionaryEntryHtmlProvider` decodes that JSON back to a DOM and runs a chain of post-processors before handing it to `flutter_html`. Two are non-obvious:

- `_flattenSenseLists` rewrites Jitendex's sense `<ol>/<ul>` and gloss `<ul data-content="glossary">` to `<div>` trees because `flutter_html` ignores inline `list-style-type:none` — without flattening, the default `1.`/`•` markers leak through next to the inlined sense numeral. The numeral is wrapped in `<span style="display:inline-block;width:1.5em">` so its rendered cell width matches the `padding-left:1.5em` applied to subsequent gloss `<div>`s; this gives a clean hanging indent without drift (a bare `① ` cell renders ~1.25em on most CJK fonts, so a fixed-em padding alone misaligns).
- `_JitendexCalloutExtension` (a custom `HtmlExtension`) swaps three Jitendex `<div data-content="…">` blocks for `JidoujishoCalloutBox` widgets — `sense-note` → gold left-border box, `example-sentence` → dark flat fill, `xref` → blue left-border box that's tappable as a single unit (mobile touch target). Do NOT add `data-content="extra-info"` to the matcher: that's Jitendex's generic supplementary wrapper around note + examples + references combined for a sense, so styling it as one callout collapses the inner three boxes. Marker names (and the inner `sense-note-label` / `xref-glossary` / `example-keyword` styled by `_styleJitendexInlineMarkers`) were verified against `term_bank_*.json` from the April 2026 build of `jitendex.org/jitendex-yomitan.zip`.

### Mokuro manga (`lib/src/mokuro/`, barrel `package:yuuna/mokuro.dart`)

`ReaderMokuroSource` is a native manga reader, not a WebView. Volumes are `.cbz`/`.zip` + `.mokuro` OCR JSON, unpacked by `MokuroLibrary` into `<app support>/mokuro/volumes/<volume_uuid>/` (`pages/0000.jpg…`, `volume.mokuro`) with an index in `library.json`. `MokuroReaderPage` pages through them (RTL-aware `PageView`, single/dual spreads, pinch-zoom), and tapping an OCR block maps the tap to a character offset in `block.lines.join()` and runs the normal dictionary popup; the page file path is passed as `extraData` so card images come from `generateImages`.

- **Catalog**: `BunkoClient` talks to a mokuro-bunko server (default `https://mokuro.moe`, which `catalog.mokuro.moe` redirects to): `/catalog/api/library|series|manifest`, files under `/mokuro-reader/<Series>/<Volume>.cbz` + `.mokuro`. Anonymous; no auth. Downloads go through `MokuroDownloadManager` (shared queue, 2 at a time).
- **Sync with reader.mokuro.app** goes through the user's Google Drive `mokuro-reader/` folder: `volume-data.json` (per-volume progress, keyed by `volume_uuid`) and `profiles.json` (settings). `MokuroVolumeDataStore` keeps a local mirror in the web reader's exact format and `mokuro_sync_merge.dart` ports its merge (newest wins per volume, page turns unioned, 30-day tombstones). `progress` is the 1-based page; `recordPage` takes the 0-based first page of the spread. Test: `dart run test/mokuro_volume_data_merge_test.dart` (plain script; no `flutter_test` dep).
- **Google auth**: `google_sign_in` 7 with the OAuth clients in Google Cloud project `jidoujisho-mokuro-sync` (web client id in `google_drive_config.dart`; Android clients matched by package + SHA-1 of the release key and of `android/keys/debug.keystore`). It asks for the full `drive` scope because the web reader uses `drive.file`, which only shows files its own client created. The flip side: files *we* create are invisible to the web reader, so the sync updates existing files in place, writes every duplicate copy, and only creates `volume-data.json` when none exists. If the signing key changes, add an Android client for the new SHA-1 or sign-in breaks.

### ッツ Ebook Reader (`ReaderTtuSource`)

The ttsu tab's book grid is native, but reading and the book manager are ttsu's own web app in an `InAppWebView`, served from `yuuna/assets/ttu-ebook-reader/` by `TtuAssetsServer` on localhost (port 52059 for Japanese, 52060 for English; one IndexedDB per port). That bundle is **built from upstream source plus our patches**: `ttu/build.sh` clones the commit pinned in `ttu/UPSTREAM`, applies `ttu/patches/*.patch`, builds with node/pnpm from `pixi exec`, and rsyncs the output into the assets folder (then commit the assets; CI doesn't build ttsu). If the build adds an asset subdirectory, list it in `pubspec.yaml`; the script checks.

The patch makes ttsu's own Google Drive sync work inside the app: Google refuses OAuth in WebViews and the bundle has no client id, so when `window.__jidoujishoHost` is set (a document-start user script from `ReaderTtuSource.hostUserScript`), ttsu's built-in `ttu-gdrive-default` source gets its access token from the `jidoujishoGoogleToken` JS handler, which `answerGoogleTokenRequest` serves from the Mokuro `GoogleDriveClient` session (localhost pages only). The native "Sync with reader.ttsu.app" switch (`driveSyncEnabled`, in the ttsu sliders dialog) sets ttsu's `syncTarget`/`autoReplication` localStorage keys once per change. Same `drive.file` caveat as Mokuro: reader.ttsu.app only sees files its own client made, so the patched GDrive handler prefers copies with `isAppAuthorized == false` when names repeat, and books first uploaded from the phone stay invisible to the website.

### Card creator pipeline

`CreatorModel` (`lib/src/models/creator_model.dart`) holds the in-progress flashcard. Fields are `Field` subclasses in `lib/src/creator/fields/`. Quick Export and Card Creator UIs both call `MeaningField.flattenMeanings()` → `YomichanFormat.getCustomDefinitionText()`, which serialises the structured-content DOM to plain text with a file-private `_PlainTextWriter`: blocks and `<li>`s become lines, list markers come from the item's or list's `list-style-type` (quoted strings like `'①'` literally, keywords via `list_counter` counting from 1), lists carrying a Jitendex `data-content` marker get no default bullet, tables become tab-separated rows, and `<rt>`/`<rp>` furigana is dropped. Don't go back to rewriting `li.text` — that replaced each item's children with their concatenated text and flattened nested gloss lists into `orderobservancediscipline`.

## Local plugin overrides — `yuuna/packages/`

This directory holds patched copies of upstream plugins, wired via `dependency_overrides` in `yuuna/pubspec.yaml`. They exist because the project pulls in many old plugins that no longer build under Flutter 3.41 / AGP 8 / NDK 27 / Kotlin 2.1. Categories of patches:

- **Flutter v2 embedding migration** — strip `static registerWith(PluginRegistry.Registrar)` and the `FlutterMain.getLookupKeyForAsset` calls (replaced with `FlutterInjector.instance().flutterLoader()`). Affects `flutter_ffmpeg`, `flutter_inappwebview`, `flutter_vlc_player`, `fluttertoast`, `package_info`, `mecab_dart`.
- **AGP 8 namespace requirement** — set `namespace` in `android/build.gradle` and remove `package=` from `AndroidManifest.xml`. The root `yuuna/android/build.gradle` *also* has a subprojects shim that auto-derives `namespace` from the manifest's `package=` attribute as a safety net for anything we missed.
- **Android 14 broadcast receiver flag** — `nowplaying` calls `context.registerReceiver(receiver, filter)` without `RECEIVER_NOT_EXPORTED`; patched to use `ContextCompat.registerReceiver(...)`.
- **Kotlin 2.1 strict nullability** — `receive_intent` needs `?.`/`.orEmpty()` on `SigningInfo` accessors.
- **C++14 pin** — `mecab_dart`'s native code uses `register` and `std::binary_function` (removed in C++17). Its `android/CMakeLists.txt` sets `CMAKE_CXX_STANDARD 14` and `-Wno-register`.
- **Pre-Dart-3 SDK constraints** — bumped to `<4.0.0`.
- **Old Flutter Material APIs** — `filesystem_picker` (forked from arianneorpilla, never updated for Flutter 3.16+) gets `headline6` → `titleLarge`, `bodyText1` → `bodyLarge`, `TextButton.styleFrom(primary:)` → `foregroundColor:` patched in.

When adding a new package override, follow the established pattern: copy from `~/.pub-cache/...` into `yuuna/packages/<name>/`, patch the file(s), bump the SDK constraint, set `namespace`, then add a `dependency_overrides` entry. Don't edit pub-cache directly — it gets regenerated.

## Android build configuration

- `compileSdkVersion 36`, `targetSdkVersion 34`, `minSdkVersion 24`, `ndkVersion "27.0.12077973"` — set in **both** `app/build.gradle` and (for libraries) the subprojects shim in `android/build.gradle`.
- AGP 8.6.0 + Kotlin 2.1.0 are pinned in `android/settings.gradle`'s `pluginManagement { plugins { ... } }` block (modern Flutter Gradle setup).
- Gradle wrapper is 8.9.
- `android/gradle.properties` enables `org.gradle.caching`, `parallel`, `configureondemand`, plus `android.ndk.suppressMinSdkVersionError=21` (some plugins still declare `minSdkVersion 16/19`).
- The `applicationVariants.all` rename block in `app/build.gradle` produces filenames like `jidoujisho_yuuna_2.9.1-arm64.apk` in `build/app/outputs/apk/release/` and bumps `versionCodeOverride` per ABI (offsets 1/2/3 for armeabi/arm64/x86_64).

## App theming gotcha

The themes in `AppModel.theme` / `AppModel.darkTheme` were built for Material 2. Flutter 3.16+ flipped `useMaterial3` to default `true`, which produces black-on-black / white-on-white text against the explicit black/white scaffolds. Both `ThemeData(...)` constructors must include `useMaterial3: false`.
