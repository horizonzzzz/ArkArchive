<div align="center">

<img src="assets/branding/arkarchive.png" alt="ArkArchive Icon" width="192" height="192" />

# ArkArchive

**方舟档案室**

An unofficial fan-made cross-platform application for browsing, reading, playing, and creating *Arknights* stories.

![Flutter](https://img.shields.io/badge/Flutter-02569B?logo=flutter&logoColor=white)
![Dart](https://img.shields.io/badge/Dart-0175C2?logo=dart&logoColor=white)
![Platforms](https://img.shields.io/badge/Platforms-Android%20%7C%20Windows%20%7C%20macOS%20%7C%20Linux-555555)
![License](https://img.shields.io/github/license/horizonzzzz/ArkArchive)
![Release](https://img.shields.io/github/v/release/horizonzzzz/ArkArchive)

[简体中文](README.md) · English · [Download](https://github.com/horizonzzzz/ArkArchive/releases) · [Report Issues](https://github.com/horizonzzzz/ArkArchive/issues)

</div>

> [!NOTE]
> The application interface and bundled story/character data are currently in Simplified Chinese (aligned with PRTS CN data). This English README serves as a companion overview alongside the primary [Chinese README](README.md).

## Screenshots

Interface previews on Windows desktop and Android mobile. Both Dark and Light themes are supported; the previews below uniformly use the default Dark theme.

### Windows Desktop

<p align="center">
  <img src="docs/screenshots/desktop-library.png" width="49%" alt="Windows Desktop Story Library" />
  <img src="docs/screenshots/desktop-player.png" width="49%" alt="Windows Desktop Story Player" />
</p>

<p align="center">
  <sub>Story Library · Story Player</sub>
</p>

<p align="center">
  <img src="docs/screenshots/desktop-characters.png" width="49%" alt="Windows Desktop Character Archive" />
  <img src="docs/screenshots/desktop-export.png" width="49%" alt="Windows Desktop Asset Export Preview" />
</p>

<p align="center">
  <sub>Character Archive · Asset Export Preview</sub>
</p>

<p align="center">
  <img src="docs/screenshots/desktop-editor.png" width="49%" alt="Windows Desktop Story Editor" />
  <img src="docs/screenshots/desktop-editor-agent.png" width="49%" alt="Windows Desktop AI Story Assistant Collaboration" />
</p>

<p align="center">
  <sub>Story Editor · AI Story Assistant Collaboration</sub>
</p>

<p align="center">
  <img src="docs/screenshots/desktop-ai-settings.png" width="49%" alt="Windows Desktop AI Provider Settings" />
  <img src="docs/screenshots/desktop-settings.png" width="49%" alt="Windows Desktop Basic Settings" />
</p>

<p align="center">
  <sub>Multi-Provider AI Settings · Basic Settings</sub>
</p>

### Android Mobile

<p align="center">
  <img src="docs/screenshots/mobile-library.png" width="24%" alt="Android Mobile Story Library" />
  <img src="docs/screenshots/mobile-characters.png" width="24%" alt="Android Mobile Character Archive" />
  <img src="docs/screenshots/mobile-editor.png" width="24%" alt="Android Mobile Story Editor" />
  <img src="docs/screenshots/mobile-editor-agent.png" width="24%" alt="Android Mobile AI Story Assistant" />
</p>

<p align="center">
  <sub>Story Library · Character Archive · Story Editor · AI Story Assistant</sub>
</p>

<p align="center">
  <img src="docs/screenshots/mobile-player.png" width="100%" alt="Android Mobile Landscape Story Player" />
</p>

<p align="center">
  <sub>Landscape Story Playback</sub>
</p>

## Features

- **Story Library & Offline Full-Text Search**: Browse mainline chapters, side events, vignettes, intermezzi, and gameplay stories through a unified search hub that switches cleanly between catalog matches and full-text dialogue search. A bundled offline full-text index supports multi-term AND queries, quoted phrases, `-term` exclusions, and filters by category, text type, or speaker. Inspect neighboring lines in a context drawer and jump straight into playback from any matched line without overwriting your normal reading checkpoint. Supports `Ctrl+K` quick search and right-click menus on desktop, plus swipe navigation and long-press menus on mobile.
- **Character Archive**: Search Operators and story characters by name, codename, or English name to view alternate forms, portraits, and recognized story appearances. Filter by class, faction, and rarity, jump to all lines of a character in full-text search, and replay excerpts without altering normal story progress. Character text is bundled for offline reading, while portraits cache on demand.
- **High-Fidelity Theater Player & Script Reader Mode**: Reproduces original visual layout and theatrical staging, including character portraits and expression variants, backgrounds and camera tweens, particle and dynamic shader effects (fire, smoke, rain, snow, sandstorm, slash arcs, speedlines, TV noise, masks), and embedded `[Video]` cutscenes (native playback on Android, Windows, and macOS; graceful skip on Linux). Supports custom Doctor nickname, typewriter dialogue, free-form narration stickers, countdowns, and branching choices. Plays BGM (intro + seamless loop), ambience, and SFX with independent volume controls, auto-play, dialogue history, automatic checkpoint recovery, and seekbar thumbnail preview (with rewind and hold-to-fast-forward at 2×/4×/8×/16×). Seamlessly toggle between Theater mode and **Script Reader Mode**—a vertical reading view with speaker avatars, collapsible choice branches, and inline CG thumbnails—and set your preferred default open mode in Settings.
- **Offline Caching**: Scripts, images, audio, and embedded videos load asynchronously on demand. Cache individual episodes or download an entire chapter in one click (skipping already cached items, with batch pause/cancel). Includes mobile data confirmation prompts, download concurrency control, custom cache directory migration on desktop, and per-story storage inspection and cleanup.
- **Collections, Quote Notebook & Remote Backup**: Bookmark favorite chapters and characters, save single lines or multi-line excerpts with personal notes and tags from the player, dialogue log, or full-text search, and render clean HUD-free 16:9 stage screenshots, stitched multi-line subtitle strips, or *Arknights*-style archive quote cards (saved as PNG on desktop or shared via the system share sheet on Android). Back up and restore incrementally across devices via WebDAV or S3-compatible object storage across three selectable scopes: **Story Data** (checkpoints, completed records, bookmarks, and quotes), **Creations** (local editor drafts and project assets, excluding AI chat history), and **Settings** (app preferences and optional AI provider/image settings; unchecked by default and intended only for trusted private HTTPS storage).
- **Asset Export**: Export backgrounds, CGs, character portraits (including expression variants), BGM, SFX, and raw scripts referenced by any story with human-readable filenames—into a local folder on desktop, or a ZIP archive shared via the system share sheet on Android. Preview thumbnails, full images, and 30-second audio clips before exporting; cached stories export offline with a checksummed `manifest`. Exported game assets are strictly for personal archival and study, with copyright owned by Hypergryph.
- **Story Editor & Video Export**: Author custom stories in isolated local drafts structured as *Project → Scene → Beat → Command*, supporting dialogue, backgrounds/CGs (scaling and camera tweens), character slots and cut-ins, stage subtitles, camera filters/shake/depth-of-field, directional curtains, choice branches and jumps, BGM/SFX volume fades, and built-in FX. Desktop widescreen provides three workspaces: **Stage** (scene tree, interactive 16:9 canvas, command list, and inspector), **Timeline Board** (multi-track visual timeline with synced stage monitor), and **Script Table** (spreadsheet-style dialogue editing with find/replace). Supports one-click derivation from official stories, offline semantic search across official materials, local image/audio uploads, direct stage dragging, fullscreen preview, undo/redo, 30-day soft-delete trash, and portable project / script / CSV / SRT exports (default 1 GiB per-project asset quota, configurable in Settings). Built-in **Video Export** renders MP4/WebM via FFmpeg on desktop (with presets for Bilibili, Xiaohongshu, batch background export, and in-app managed FFmpeg download) and hardware-accelerated MP4 via native `MediaCodec`/`MediaMuxer` on Android (save to gallery or share directly). See the [Story Editor Guide (Chinese)](docs/story-editor.md).
- **Built-in AI Story Assistant (Agent)**: Integrated directly into the Story Editor, disabled by default and independently opt-in. Manual editing, preview playback, and saved projects never require any model service.
  - **Multi-Protocol & Multi-Provider Switching**: Supports four API protocols—OpenAI Chat Completions, OpenAI Responses, Anthropic Messages, and Google Gemini—with built-in presets for major cloud providers and local Ollama. Manage multiple provider profiles with one-click switching, per-model vision, thinking toggle, custom reasoning effort levels, and context window settings, built-in connection/capability diagnostics, and per-provider isolated API keys in system secure storage.
  - **Live Editing & Offscreen Preview Verification**: Attach scripts (TXT/MD), reference images, and audio clips. The assistant reads story structure and command definitions, searches official materials by semantic metadata, and applies version-checked transactional patches (`story_patch`) directly to the live stage and scene tree. Every AI edit integrates into the editor's unified undo stack alongside one-click **Undo Turn** and automatic pre-edit snapshots. After each write, an offscreen virtual-clock preview runner renders real textures to verify compilation, branch reachability, subtitle overlap, and speaker focus. Multiple conversations per project are stored locally with search and resume support (chat histories and ordinary attachments do not count toward project asset quotas).
  - **Optional Image Generation & Explicit Confirmation**: Configure an independent image generation and reference-based editing endpoint with a built-in edge-connected solid-background matting tool for character sprites (preserving interior white details). Every image generation request, adoption of generated artwork, and promotion of an attachment into project assets requires explicit in-app confirmation (*Accept / Reject*). Layout adapts automatically across widescreen multi-column docking, focused split view, slide-over drawer, and full-screen mobile chat.

ArkArchive runs natively on Android, Windows, macOS, and Linux. The Settings page checks GitHub Releases for updates and downloads packages in-app with live progress, transfer speed, and ETA. When SHA-256 digests are available, GitHub downloads automatically try public mirror proxies with fallback and integrity verification; otherwise they connect directly, falling back to the release Atom feed when GitHub API rate limits occur. Android installs APKs directly after download (requiring "Install unknown apps" permission on first use), and Windows launches the Setup installer directly.

## Roadmap

- **Story Timeline & Region Index**: Organize stories by chronology and region to support browsing along timelines and locations.
- **Music Asset Classification & Tagging**: Add categories and tags for BGM and other music assets to improve searching and selection in the Story Editor.
- **Expand Story Staging Parity**: Continue improving unsupported or partially supported theatrical commands and visual effects.

## Download & Installation

Download the latest release package for your device from [GitHub Releases](https://github.com/horizonzzzz/ArkArchive/releases) (filenames include the release version):

- **Android**: Universal APK and split-ABI APKs (`arm64-v8a`, `armeabi-v7a`, `x64` / `x86_64`).
- **Windows (x64)**: Inno Setup installer (`-setup.exe`) and portable archive (`-windows-x64.zip`).
- **macOS (Universal)**: Universal DMG image (`-macos-universal.dmg`, supporting Apple Silicon and Intel). Open the DMG and drag the app into Applications.
- **Linux (x64 / ARM64)**: `.deb` package, ready-to-run `.AppImage`, and standalone `.tar.gz` archive.

## Versioning & Compatibility

Android releases use a consistent fixed signing key for in-place upgrades; upgrading from very early pre-key-migration builds requires uninstalling once first (which clears local cache and reading checkpoints). Windows and macOS installers are unsigned and may trigger OS security prompts. On macOS, if Gatekeeper blocks the first launch after dragging the app into `/Applications`, run `xattr -cr /Applications/arknights_story_player.app` in Terminal. Back up local data before upgrading and always download builds from this repository's official GitHub Releases.

## Acknowledgements & Disclaimer

- [PRTS](https://prts.wiki/): Provides story indices and related game data resources. The player's staging and interaction behavior was developed with reference to PRTS's story player implementation.
- [Hypergryph](https://www.hypergryph.com/): Creator of *Arknights* and its story, characters, artwork, and audio.
- [Linux.do](https://linux.do/): Thanks to the LINUX DO community for providing an open and welcoming technical exchange platform.

This is an unofficial fan-made project and is not affiliated with or endorsed by Hypergryph. All rights to *Arknights*—including its stories, characters, artwork, music, and related game assets—belong to Hypergryph.

## License

The source code of this project is released under the [MIT License](LICENSE). Game assets and third-party resources are excluded from this license and remain subject to the rights and terms of their respective owners.
