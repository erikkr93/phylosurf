# PhyloSurf

An offline-first **NCBI Taxonomy** explorer built with Flutter for Windows, macOS, and Android.

## Key Features
- **Offline-First Full NCBI Taxonomy Database**: Downloads and indexes `new_taxdump.tar.gz` locally into SQLite with one-click update checks (`ETag` / `Last-Modified`) and atomic database swaps.
- **Fast, Non-Blocking Fuzzy Search**: Searches scientific names, common names, synonyms, and NCBI TaxIDs in a background isolate with fuzzy ranking.
- **Interactive Tree & Lineage Navigation**: Expandable phylogenetic tree, detailed taxon inspector, clickable lineage breadcrumbs, and browser-style Back/Forward history.
- **Neural Scientific-Name Pronunciation (TTS)**: One-click Anglicized text-to-speech on every taxon page powered by offline **KittenTTS Nano v0.8 fp32** (`sherpa_onnx`, 24 kHz 15M-param neural voice downloaded once on first use, ~61 MB) with a custom 2-pass Latin/Greek IPA phonemizer and automatic OS-native `flutter_tts` fallback.
- **Smart Taxonomic Noise Filtering**: Toggle filters to hide provisional/non-specific entries (`sp.`, `Candidatus`, `unclassified`, `uncultured`, `metagenome`, `incertae sedis`) and infraspecific ranks (subspecies, strains, isolates, etc.).
- **Research Integrations**: One-click **NCBI Taxonomy**, **Google Search**, and pre-formatted **Gemini** summary prompt handoff for any selected taxon or search result.
- **Publication-Grade Vector Cladogram Export (Windows, macOS, and Android)**: Exports taxonomic subtrees up to 15,000 tips to true-vector PDF and SVG in conventional or circular polar layouts, with biological nomenclature italics, bundled Unicode Bold/Italic typography, live frustum-culled preview, and native Save/Share integration.
- **Live Camera Latin-Name OCR Scanner (Android)**: Scans printed or handwritten Latin taxonomic names in real time using CameraX and on-device ML Kit text recognition, with freeze, torch, zoom, binomial filter, and instant SQLite resolution into the Inspector or tree.

## What's New in v1.5.1
- **Cladogram PDF & SVG Export on macOS and Android**: Brought the full vector cladogram export pipeline to macOS (native `NSSavePanel`, `File → Export Cladogram…` (`⌘E`), `Show in Finder`, and App Sandbox direct-write fallback) and Android (Storage Access Framework `ACTION_CREATE_DOCUMENT`, `FileProvider` Share & Open flows, and an adaptive fullscreen portrait/landscape export dialog with a 1,000-tip mobile default), backed by bundled static Apache-2.0 Roboto TTF fonts with OpenType `fvar` variable-font detection.
- **Live Camera Latin-Name OCR Scanner (Android)**: Added on-device camera OCR scanning powered by CameraX and Google ML Kit text recognition, featuring tap-to-focus, pinch-to-zoom, torch/freeze toggles, binomial filtering, disambiguation overlays, and direct handoff to the Taxon Inspector and Cladogram Export sheets.

## What's New in v1.5.0
- **True-Vector PDF & SVG Cladogram Export (Windows)**: Added a dedicated cladogram exporter supporting subtrees up to 15,000 tips with target-rank selection, Conventional and Circular (curved/orthogonal) polar routing, open root hub, inter-genus micro-gaps, polytypic sector highlights, dynamic SVG `viewBox`, and auto-scaled PDF `MediaBox` margins so long tip labels never clip.
- **Biological Nomenclature & Over-Branch Annotations**: Formats Latin binomials in italics while keeping taxonomic qualifiers (`cf.`, `genomosp.`, `complex`, `clade`, `group`, `nom. nud.`) and bracketed names upright, and renders internal branch labels centered over branches with a crisp white safety halo.
- **Typography Presets, Scale Slider & Threaded Preview**: Added font-size presets paired with a `70%–180%` overall font scale slider and a background-computed, frustum-culled interactive preview canvas with native Win32 Save-As integration.

## What's New in v1.4.0
- **Data Sync Reliability & SQLite Hardening**: Switched NCBI taxdump updates to an atomic backup-and-restore database swap with worker handle ordering and isolate crash monitoring, added connect/chunk timeouts, `Content-Length` truncation checks, 1 MB disk-backpressure flushing, corrupt/empty database auto-recovery, malformed-UTF-8 tolerance, and much faster parent-delta `compactImport` pruning.
- **Direct TaxID Search & Search Accuracy Upgrades**: Added O(1) numeric NCBI TaxID lookup (`9606`, `taxid:9606`, `#9606`, `2`), fixed depth-2+ infraspecific filtering in Stage 1 SQL while eliminating redundant ancestor CTE storms, improved 4-letter and multi-word species typo matching, surfaced bracketed genera (`[Candida] glabrata`) and multi-word common names (`domestic cat`) reliably, and hardened background `SearchWorker` lifecycle and query coalescing.
- **Tree, Inspector & Popover Performance & Polish**: Eliminated whole-page rebuilds during tree scrolling and split-pane resizing, stabilized the sticky ancestor bar overlay and subtree-scoped depth guides, virtualized desktop search popover rows and single-column inspector children (`SliverPrototypeExtentList`), fixed filtered bridge-ancestor reveal (`incertae sedis` / `unclassified`), Android Back-button handling, landscape filter-sheet scrolling, Settings voice-test/dispose safety, and `TreePanSurface` drag/blur cleanup.
- **Neural TTS & Phonemizer Hardening**: Fixed `KittenTtsWorker` startup/close races, added queued synthesis cancellation (`cancelPending()`), streaming `.tar.bz2` extraction with macOS AppleDouble filtering, download timeouts and cancellation guards, 0 Hz idle audio polling with rotating temp-file cleanup, and phonemizer fixes for viral/strain acronyms, Roman numerals, NFD/Latin Extended-A diacritics, word-final `oe`/`ee`, and vowelless codes (`BCG`, `TMV`, `RSV`).
- **Deterministic Android Release Signing, Split APKs & Platform Hygiene**: Added persistent Android release signing and `--split-per-abi` APKs (~21 MB vs 138 MB), standardized Android and macOS app identifiers to `io.github.erikkr93.phylosurf` *(first-time migration from `v1.3.0` installs side-by-side; future `v1.4.x+` Android releases upgrade in place)*, added macOS `Window → Main Window` (`⌘N`) reopen support, hardened Windows packaging scripts and Inno Setup upgrade cleanup, and added CI native build checks and tag-version validation.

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
- **Android**: `PhyloSurf-<version>-Android-arm64-v8a.apk` (recommended for modern 64-bit Android devices), `PhyloSurf-<version>-Android-armeabi-v7a.apk` (older 32-bit ARM devices), or `PhyloSurf-<version>-Android-x86_64.apk` (64-bit x86_64 devices/emulators)

> **macOS first-launch note (Gatekeeper):** Because prebuilt macOS releases are ad-hoc signed rather than notarized with a paid Apple Developer ID, macOS may block `PhyloSurf.app` on first launch. To open it, move `PhyloSurf.app` to `/Applications`, try opening it once, then go to **System Settings → Privacy & Security** and click **Open Anyway** (or run `xattr -dr com.apple.quarantine /Applications/PhyloSurf.app` in Terminal).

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
- **Android APKs (split per ABI)**:
  ```bash
  flutter build apk --release --split-per-abi -t lib/main.dart
  ```
- **macOS App** *(requires macOS)*:
  ```bash
  flutter build macos --release -t lib/main.dart
  ```

## Releasing via GitHub Actions
1. Bump `version:` in `pubspec.yaml` and commit to `main`.
2. Tag and push:
   ```bash
   git tag v1.5.1
   git push origin main --tags
   ```
3. The `.github/workflows/release.yml` workflow automatically builds Windows, macOS, and Android release artifacts and publishes them to GitHub Releases.

## License
This project is licensed under the [MIT License](LICENSE).
