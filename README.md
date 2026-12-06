# PhyloSurf

An offline-first **NCBI Taxonomy** explorer built with Flutter for Windows, macOS, and Android.

## Key Features
- **Offline-First Full NCBI Taxonomy Database**: Downloads and indexes `new_taxdump.tar.gz` locally into SQLite with one-click update checks (`ETag` / `Last-Modified`) and atomic database swaps.
- **Fast, Non-Blocking Fuzzy Search**: Searches scientific names, common names, synonyms, and NCBI TaxIDs in a background isolate with fuzzy ranking.
- **Interactive Tree & Lineage Navigation**: Expandable phylogenetic tree, detailed taxon inspector, clickable lineage breadcrumbs, and browser-style Back/Forward history.
- **Neural Scientific-Name Pronunciation (TTS)**: One-click Anglicized text-to-speech on every taxon page powered by offline **KittenTTS Nano v0.8 fp32** (`sherpa_onnx`, 24 kHz 15M-param neural voice downloaded once on first use, ~61 MB) with a custom 2-pass Latin/Greek IPA phonemizer and automatic OS-native `flutter_tts` fallback.
- **Smart Taxonomic Noise Filtering**: Toggle filters to hide provisional/non-specific entries (`sp.`, `Candidatus`, `unclassified`, `uncultured`, `metagenome`, `incertae sedis`) and infraspecific ranks (subspecies, strains, isolates, etc.).
- **Research Integrations**: One-click **NCBI Taxonomy**, **Google Search**, and pre-formatted **Gemini** summary prompt handoff for any selected taxon or search result.

## What's New in v1.3.0
- **Major UI Overhaul Across Android, Windows, and macOS**:
  - **Android**: Edge-to-edge UI, adaptive & monochrome icons, Android 12+ splash screen, swipeable Inspector bottom sheet, persistent bookmarks & recents, haptics, native sharing, and sync wake-lock.
  - **Windows & macOS Desktop**: 2D grab-to-pan tree navigation (mouse drag, `Space+drag`, and macOS 2-finger trackpad diagonal scrolling with inertia), resizable split-pane layout, anchored search popover with full keyboard navigation, right-click clade context menus (*Focus Clade*, expand/collapse, copy, external links), Settings dialog, bookmarks & recents, and Mouse 4/5 navigation.
  - **Native macOS Polish**: Regenerated Apple HIG squircle app icons, native 7-menu `PlatformMenuBar`, window frame autosave, Reveal in Finder, native macOS Share sheet, and standard `⌘`/`⌥` shortcuts.
- **Taxonomic-Rank-Aware Search Ranking**: Prioritizes exact taxon name matches and exact binomial species matches first (ordered highest taxonomic rank first among ties), then ranks prefix and fuzzy matches using the official NCBI taxonomic rank hierarchy.
- **TTS Refinement & Debug-Only Validation Lab**: Updated the default KittenTTS speech rate to `1.10x` across all platforms, added `'unidentified'` to the English descriptor dictionary, and restricted the TTS Validation Lab strictly to local Debug builds so it is excluded from release packages.

## What's New in v1.2.0
- **KittenTTS Nano v0.8 fp32 & Voice 3 (Female) Default**: Switched the default offline neural voice model to **KittenTTS Nano v0.8 fp32** (`kitten-nano-en-v0_8-fp32`) using **Voice 3 (Female)** for cleaner, artifact-free pronunciation, with automatic cleanup of older cached default models.
- **Audio Boundary Artifact Cleanup**: Added terminal stop punctuation, leading/trailing pop trimming, raised-cosine fades, and silence padding to eliminate start/end clicks across KittenTTS models.
- **Major Scientific-Name Pronunciation Audit & Fixes**: Replaced untrained IPA affricate ligatures (`ʧ`/`ʤ`) with trained `tʃ`/`dʒ` sequences, added English/geographic `ch` eponym and toponym rules (e.g., *Pachycladon cheesemania*), fixed `-aceae`/`-oideae`/`-phyceae` hiatus doubling (e.g., *Enterobacteriaceae*), and refined Greek linking-`o`, intervocalic `rr`/`rh`, German `sch`/`tsch`/umlauts, virus descriptors, and abbreviations across ~650 audited NCBI taxa.
- **Standalone Windows TTS Validation Lab**: Added a separate desktop validation tool (`scripts\build_tts_lab_windows.ps1`) for comparing KittenTTS models, inspecting IPA output, and A/B testing audio cleanup without overwriting `phylosurf.exe`.

## What's New in v1.1.1
- **Improved Scientific-Name Pronunciation Engine**: Upgraded the offline IPA phonemizer to a 2-pass stress-aware G2P pipeline with rhythmic secondary stress (`ˌ`), Anglicized long/short/reduced vowel rules, ~70 Greek/Latin combining prefixes, expanded taxonomic suffixes (`-ota`, `-virus`/`-viridae`, `-iformes`, `-optera`, `-ophilus`, `-bacterium`, common Latin epithets, non-silent final `-e`), and fixes for initial `y`, `gu`/`ngu`, Greek `sch`, and 3-character Greek onset clusters.

## What's New in v1.1.0
- **Neural Scientific-Name Pronunciation**: Added a speaker button next to each taxon's scientific name powered by offline **KittenTTS Nano** (`kitten-nano-en-v0_2-fp16`, downloaded once on demand) with an Anglicized Latin/Greek IPA phonemizer, background synthesis isolate, in-memory WAV cache, and automatic `flutter_tts` fallback.
- **Direct NCBI Taxonomy Links**: Added one-click links to the official NCBI Datasets Taxonomy page (`datasets/taxonomy/<taxId>`) alongside Google Search and Gemini on every taxon page, search result, and mobile quick bar.

## Downloads
Prebuilt release binaries are published on the **GitHub Releases** page:
- **Windows (x64)**: `PhyloSurf-<version>-Windows-x64-Setup.exe` (installer) or `PhyloSurf-<version>-Windows-x64-Portable.zip` (portable)
- **macOS**: `PhyloSurf-<version>-macOS.zip`
- **Android**: `PhyloSurf-<version>-Android.apk`

## Development

### Prerequisites
- [Flutter SDK](https://docs.flutter.dev/get-started/install) (`stable` channel, Dart `^3.14.0`)
- Platform toolchain:
  - **Windows**: Visual Studio with Desktop development with C++, [NuGet CLI](https://learn.microsoft.com/en-us/nuget/install-nuget-client-tools) (`winget install Microsoft.NuGet`), plus [Inno Setup 6](https://jrsoftware.org/isinfo.php) for packaging the `.exe` installer
  - **macOS**: Xcode + CocoaPods
  - **Android**: Android SDK (API 34+) + JDK 17

### Run Locally
```bash
flutter pub get
flutter test
flutter run
```

- **Windows TTS Validation Lab (local Debug only, excluded from release packages)**:
  ```powershell
  powershell -ExecutionPolicy Bypass -File scripts\build_tts_lab_windows.ps1
  ```
  Outputs `build\tts_lab\windows\Debug\phylosurf_tts_lab.exe` without overwriting `phylosurf.exe`.

### Build Release Packages
- **Windows (installer + portable ZIP)**:
  ```powershell
  powershell -ExecutionPolicy Bypass -File scripts\package_windows.ps1 -Rebuild
  ```
- **Android APK**:
  ```bash
  flutter build apk --release -t lib/main.dart
  ```
- **macOS App** *(requires macOS)*:
  ```bash
  flutter build macos --release -t lib/main.dart
  ```

## Releasing via GitHub Actions
1. Bump `version:` in `pubspec.yaml` and commit to `main`.
2. Tag and push:
   ```bash
   git tag v1.0.0
   git push origin main --tags
   ```
3. The `.github/workflows/release.yml` workflow automatically builds Windows, macOS, and Android release artifacts and publishes them to GitHub Releases.

## License
This project is licensed under the [MIT License](LICENSE).
