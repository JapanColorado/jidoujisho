# CLAUDE.md

## Toolchain (project-scoped)

The build chain lives under `.toolchain/` (gitignored, ~5 GB), not in a global install:

- `.toolchain/flutter/bin/flutter`: Flutter 3.41.7 (CI uses the same; anything ≥3.38.4 satisfies `pubspec.lock`)
- `.toolchain/android-sdk/`: `platforms;android-36`, `build-tools;36.0.0`, `ndk;27.0.12077973`, `cmake;3.22.1`, `platform-tools`
- JDK 17 or 21 from the host (`flutter config --jdk-dir` points at `/usr/lib/jvm/java-21-openjdk-amd64`)

`yuuna/android/local.properties` (gitignored) points `flutter.sdk` and `sdk.dir` at those paths. `pixi.toml` sources `scripts/env.sh` on activation, which puts the toolchain on `PATH` and sets `ANDROID_HOME`/`ANDROID_SDK_ROOT`, so run everything as `pixi run <task>` (or `pixi shell` for raw `flutter`). If `.toolchain/` is missing, the root `Dockerfile` is the install recipe; bump versions to match `pubspec.lock`.

## Commands (pixi tasks, from the repo root)

```bash
pixi run pub-get         # flutter pub get
pixi run build           # arm64 release APK
pixi run build-debug     # arm64 debug APK (no R8/AOT, readable stacktraces)
pixi run install         # build + adb install -r the release APK (install-debug for debug)
pixi run run             # install + launch (run-debug for debug)
pixi run run-profile     # flutter run --profile hot-deploy
pixi run build-all-abis  # --split-per-abi release APKs, as CI builds them
pixi run codegen         # build_runner: regenerate *.g.dart (Isar + dart_mappable)
pixi run analyze         # flutter analyze
pixi run test            # the two pure-Dart test scripts in yuuna/test/
pixi run clean           # flutter clean
```

`scripts/install.sh [release|debug]` installs the newest matching APK from `yuuna/build/app/outputs/flutter-apk/` on the connected adb device. Release and debug builds share the `app.arianneorpilla.yuuna` app id, so a debug install replaces the release one.

Tests are plain Dart scripts (no `flutter_test` dependency) that exit non-zero on failure; CI doesn't run them. CI runs `flutter analyze --no-fatal-infos --no-fatal-warnings` (errors fail the build; the many pre-existing warnings don't) and checks that the committed `*.g.dart` files match a fresh `build_runner` run.

## Signing, versioning, releases

- **Signing:** if `yuuna/android/key.properties` exists (gitignored; `storeFile`/`storePassword`/`keyAlias`/`keyPassword`, `storeFile` relative to `android/app/`), it signs **both** release and debug builds, so a local build installs over a GitHub release. Without it both use `yuuna/android/keys/debug.keystore` (gitignored, pinned so tooling can't regenerate it and break `adb install -r`). After a fresh clone, create it once:
  `keytool -genkey -keystore yuuna/android/keys/debug.keystore -storepass android -keypass android -alias androiddebugkey -keyalg RSA -keysize 2048 -validity 10950 -dname "CN=Android Debug, O=Android, C=US"`
- The app id is upstream's `app.arianneorpilla.yuuna`, so installs refuse to upgrade the Play Store jidoujisho: uninstall it first.
- **Versioning:** `android/app/build.gradle` sets `versionCode` to the commit count and `versionName` to `<major>.<minor>.<count>`, with major.minor from `pubspec.yaml`'s `version:` (bump it there by hand; its patch and `+build` parts are ignored). Per-ABI APKs get `100 * versionCode + 1/2/3`. A shallow clone falls back to the pubspec values locally and fails the build under CI. Never rewrite `main`'s history.
- **Releases:** every push to `main` that passes `.github/workflows/ci.yml` publishes the three split-per-ABI APKs as release `v<versionName>`; Obtainium installs the one for the phone's ABI. Pushes touching only `**.md`, `docs/`, `fastlane/`, `chisa/`, `legacy/`, `.claude/` or `LICENSE` don't run CI. PRs build arm64 with a throwaway key. CI signs with jidoujisho's own key from the repo secrets (`KEYSTORE_BASE64`, `KEYSTORE_PASSWORD`, `KEY_ALIAS`, `KEY_PASSWORD`), and `EXPECTED_CERT_SHA256` refuses to publish anything signed otherwise.

## Repository layout

- `yuuna/`: the Flutter app (jidoujisho 2.x). All development happens here.
- `ttu/`: build script and patches for the bundled ッツ Ebook Reader (see below).
- `chisa/` (1.x) and `legacy/` (0.x): frozen upstream source, not built.
- `docs/`: upstream's generated dartdoc HTML. `fastlane/`: Play Store metadata.

## yuuna/ architecture

- **Barrel imports:** everything in `lib/src/<domain>/` is re-exported by `lib/<domain>.dart`; import `package:yuuna/dictionary.dart`, not individual files. Export new public symbols from the barrel.
- **State:** Riverpod, with one root `appProvider` (`AppModel`, `lib/src/models/app_model.dart`) holding language, dictionaries, decks, current media, etc. Hive holds preferences and history; Isar 3 holds the dictionary corpus. Generated `*.g.dart` files are committed: run `pixi run codegen` after editing any `@collection`, `@CopyWith` or `@MappableClass` source.
- **Extension points:** `Language` (`lib/src/language/language.dart`; `JapaneseLanguage`, `EnglishLanguage`, registered in `AppModel.languages`), `MediaSource` (`lib/src/media/media_source.dart`; implementations in `lib/src/media/sources/`) and `DictionaryFormat` (`lib/src/dictionary/dictionary_format.dart`; Yomichan, Migaku, ABBYY Lingvo in `formats/`, whose `prepare*` functions run in a separate isolate).
- **Theming:** both `ThemeData(...)` in `AppModel` need `useMaterial3: false`; the themes were built for Material 2 and Material 3 gives black-on-black text.

### Yomichan import (`formats/yomichan_dictionary_format.dart`)

- Jitendex-style multi-sense entries are split into one `DictionaryEntry` per `<li data-content="sense-group">` (`_splitDefinitionBySense`). The trailing `<li data-content="forms">` doesn't count towards the split; it is re-wrapped as `<div data-content="forms">` on the last sense. Inline `<span data-content="*-info">` (POS, misc, field, dialect) are lifted into entry tags, synthesising `DictionaryTag` rows since Jitendex's tag bank doesn't declare them.
- Writes go through the file-private `_ImportBatcher` (`putAllSync` every 10000 leaf rows, each flush its own transaction). On failure `depositDictionaryDataHelper` (`dictionary_utils.dart`) deletes the dictionary's rows. Migaku and ABBYY wrap their whole body in one `writeTxnSync`; don't remove it. Keep these deleted: adding to the `@Backlink` sets (`heading.entries/pitches/frequencies.add`), keeping `_hotHeadings` across flushes (memory blow-up), adaptive batch sizing.
- `preparePitchesYomichanFormat` handles pitches **and** frequencies in one pass over `term_meta_bank_*.json`; `prepareFrequenciesYomichanFormat` is a deliberate no-op.

### Dictionary rendering (`pages/implementations/dictionary_structured_content_page.dart`)

`dictionaryEntryHtmlProvider` rebuilds the structured-content DOM and post-processes it for `flutter_html`. `_flattenSenseLists` turns sense and gloss lists into `<div>`s because `flutter_html` ignores `list-style-type:none`. `_JitendexCalloutExtension` swaps `sense-note`, `example-sentence` and `xref` blocks for `JidoujishoCalloutBox` widgets; don't add `extra-info` to its matcher (it wraps all three and would collapse them into one box).

Card export (`MeaningField.flattenMeanings()` → `YomichanFormat.getCustomDefinitionText()`) serialises the same DOM to plain text with `_PlainTextWriter`, preserving nested lists, list markers and tables and dropping furigana.

### Mokuro manga (`lib/src/mokuro/`, barrel `package:yuuna/mokuro.dart`)

`ReaderMokuroSource` is a native reader. Volumes (`.cbz`/`.zip` + `.mokuro` OCR JSON) are unpacked by `MokuroLibrary` into `<app support>/mokuro/volumes/<volume_uuid>/` with an index in `library.json`. `MokuroReaderPage` pages through them; tapping an OCR block runs the normal dictionary popup, with the page file as `extraData` for card images.

- **Catalog:** `BunkoClient` talks to a mokuro-bunko server (default `https://mokuro.moe`), anonymously. Downloads go through `MokuroDownloadManager` (2 at a time).
- **Sync with reader.mokuro.app** uses the user's Google Drive `mokuro-reader/` folder: `volume-data.json` (progress by `volume_uuid`) and `profiles.json` (settings). `MokuroVolumeDataStore` mirrors the web reader's format and `mokuro_sync_merge.dart` ports its merge; `test/mokuro_volume_data_merge_test.dart` covers it. `progress` is the 1-based page.
- **Google auth:** `google_sign_in` 7 with OAuth clients in Google Cloud project `jidoujisho-mokuro-sync` (web client id in `google_drive_config.dart`; Android clients matched by package + SHA-1 of the release key and of `android/keys/debug.keystore`). It asks for the full `drive` scope because the web reader's `drive.file` files are otherwise invisible. Files *we* create are invisible to the web reader, so sync updates existing files in place, writes every duplicate copy, and only creates `volume-data.json` when none exists. **If the signing key changes, add an Android OAuth client for the new SHA-1 or sign-in breaks.**

### ッツ Ebook Reader (`ReaderTtuSource`)

The book grid is native; reading and the book manager are ttsu's web app in an `InAppWebView`, served from `yuuna/assets/ttu-ebook-reader/` by `TtuAssetsServer` on localhost (port 52059 for Japanese, 52060 for English; one IndexedDB per port). The bundle is built by `ttu/build.sh`: it clones the commit in `ttu/UPSTREAM`, applies `ttu/patches/*.patch`, builds with node/pnpm via `pixi exec`, and copies the output into the assets folder. Commit the assets (CI doesn't build ttsu); a new asset subdirectory must be listed in `pubspec.yaml` (the script checks).

The patch makes ttsu's Google Drive sync work in the app: Google refuses OAuth in WebViews, so when `window.__jidoujishoHost` is set (`ReaderTtuSource.hostUserScript`), ttsu gets its token from the `jidoujishoGoogleToken` JS handler, which `answerGoogleTokenRequest` serves from the Mokuro `GoogleDriveClient` session (localhost pages only). The "Sync with reader.ttsu.app" switch (`driveSyncEnabled`) sets ttsu's `syncTarget`/`autoReplication` localStorage keys. Same `drive.file` caveat: books first uploaded from the phone stay invisible to the website.

### AI chat reader

`lib/src/utils/misc/llm_client.dart` talks to OpenAI or Anthropic; `test/llm_client_test.dart` checks it against a fake local service (no key or network needed).

## Plugin overrides (`yuuna/packages/`)

Patched copies of old plugins that no longer build under Flutter 3.41 / AGP 8 / NDK 27 / Kotlin 2.1, wired in via `dependency_overrides` in `yuuna/pubspec.yaml`. Typical patches: v2 embedding (drop `registerWith`, `FlutterMain`), AGP 8 `namespace`, Android 14 `RECEIVER_NOT_EXPORTED` (`nowplaying`), Kotlin 2.1 nullability (`receive_intent`), C++14 pin (`mecab_dart`), SDK `<4.0.0`, and Flutter 3.16 Material renames (`filesystem_picker`). The root `yuuna/android/build.gradle` also derives a `namespace` from the manifest `package=` for any plugin still missing one.

To add one: copy it from `~/.pub-cache/` into `yuuna/packages/<name>/`, patch it, then add a `dependency_overrides` entry. Never edit the pub cache.

## Android build

`compileSdkVersion 36`, `targetSdkVersion 34`, `minSdkVersion 24`, NDK 27.0.12077973, set in `app/build.gradle` and in the subprojects block of `android/build.gradle` (for plugins). AGP 8.6.0 and Kotlin 2.1.0 are pinned in `android/settings.gradle`; Gradle 8.9. `android.ndk.suppressMinSdkVersionError=21` in `gradle.properties` covers plugins that still declare an older `minSdkVersion`. Release APKs are named `jidoujisho_yuuna_<versionName>-<abi>.apk` in `build/app/outputs/apk/release/`.
