# 🎵 Myune Music

<div align="center">

**English** | [简体中文](README.md)

### A cross-platform local music player built with Flutter

<p align="center">
  <a href="https://flutter.dev/"><img src="https://img.shields.io/badge/Flutter-3.50%2B-blue?logo=flutter" alt="Flutter" /></a>
  <img src="https://img.shields.io/badge/Platforms-Windows%20%7C%20Linux-brightgreen" alt="Platforms" />
  <img src="https://img.shields.io/badge/lang-Rust-orange?logo=rust" alt="Rust" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache%202.0-lightgrey" alt="License" /></a>
</p>

<p align="center">
<a href="https://trendshift.io/repositories/18744?utm_source=trendshift-badge&amp;utm_medium=badge&amp;utm_campaign=badge-trendshift-18744" target="_blank" rel="noopener noreferrer">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://trendshift.io/api/badge/trendshift/repositories/18744/daily?language=Dart&amp;theme=dark"/>
    <img src="https://trendshift.io/api/badge/trendshift/repositories/18744/daily?language=Dart" alt="xiaobaimc/myune_music | Trendshift" width="250" height="55"/>
  </picture>
</a>
  &nbsp;&nbsp;
<a href="https://trendshift.io/repositories/18744?utm_source=repository-badge&amp;utm_medium=badge&amp;utm_campaign=badge-repository-18744" target="_blank" rel="noopener noreferrer">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://trendshift.io/api/badge/repositories/18744?theme=dark"/>
    <img src="https://trendshift.io/api/badge/repositories/18744" alt="xiaobaimc/myune_music | Trendshift" width="250" height="55"/>
  </picture>
</a>
</p>

</div>

---

## ✨ Features

* 💻 Cross-platform support for **Windows** and **Linux**
* 🎶 Library & playlist management: supports both **folder-based playlists** and **manual playlists**
* 🧠 Automatic grouping by **Artist** and **Album**
* 🎨 Clean [Material 3](https://m3.material.io/) UI and dynamic color schemes
* 📝 Comprehensive lyrics support: embedded lyrics, external `lrc`, `yrc`, `qrc`, `krc`, `ttml` files, optional online lyric sources, and word-by-word synced lyrics
* 🔊 Built-in audio filters and equalizer (EQ)
* ✨ Customizable themes, fonts, and background images
* 🧩 **Exclusive audio mode** (Windows only)
* ⚙️ **Global hotkeys** support
* 🎵 Read, apply, and write **ReplayGain** tags
* 🔍 Fuzzy search, Pinyin search, and Pinyin initials search
* 🎤 Real-time audio spectrum analysis (hidden by default; enable via *Settings → Personalization → Page visibility*)

## 📥 Installation & Uninstallation

Download the latest packages from [GitHub Releases](https://github.com/xiaobaimc/myune_music/releases).

### Windows

* **Installer (`MyuneMusic_v*_setup_windows-x64.exe`)**:
  * **Install:** Run the installer and follow the setup wizard.
  * **Uninstall:** Open **Windows Settings → Apps → Installed apps**, find **MyuneMusic**, and click **Uninstall**; or run **Uninstall MyuneMusic** from the Start Menu folder.
* **Portable ZIP (`MyuneMusic_v*_windows-x64.zip`)**:
  * **Install:** Extract the archive and run `myune_music.exe`.
  * **Uninstall:** Delete the extracted directory (user preferences are stored in `%APPDATA%\com.example\myune_music` and playlists/data in your Documents folder).

### Linux

* **Debian / Ubuntu (`.deb`)**: Install with `sudo apt install ./MyuneMusic_v*_linux-x64.deb`; uninstall with `sudo apt remove myune-music`.
* **Fedora / RHEL (`.rpm`)**: Install with `sudo dnf install ./MyuneMusic_v*_linux-x64.rpm`; uninstall with `sudo dnf remove myune-music`.
* **Tarball (`.tar.xz`)**: Extract and run the binary directly; delete the extracted directory to remove.

## 🌐 Community Forks

> These community versions are maintained independently by community developers. Please open issues directly in their respective repositories for platform-specific questions or bugs.

- [myune_music_android](https://github.com/baishu136/myune_music_android) — Android phone & tablet adaptation based on `xiaobaimc/myune_music` v0.9.3
- [myune_music_desktop_lyrics](https://github.com/Senshui163/myune_music_desktop_lyrics) — Enhanced Windows desktop lyrics edition with transparent always-on-top bilingual lyrics, dragging, and click-through support

## 🔧 Linux Notes

* For **v0.9.6 and above**, external runtime dependencies are normally not required.
* For **v0.9.2 – v0.9.5**, install `keybinder-3.0` for global hotkeys (e.g., `sudo apt install keybinder-3.0` on Ubuntu/Debian).
* For **v0.9.1 and below**, install `libmpv` (e.g., `sudo apt install libmpv-dev mpv`).
* If the `.desktop` shortcut icon does not appear, see [issue #114](https://github.com/xiaobaimc/myune_music/issues/114).

## 📸 Screenshots

<div align="center">

### Main Interface
<img src="screenshot/d5302549c843f8c1d95a80a28a247eda.png" alt="Playlists and song list" width="800" />

### Now Playing
<img src="screenshot/ad5e772b9af3a76ad2dbb0f6b4033ee8.png" alt="Now playing and word-by-word lyrics" width="800" />

### Audio Analysis
<img src="screenshot/5d7a327730cade5be45417d2f9444acf.png" alt="Audio analysis view" width="800" />

</div>

> The Audio Analysis page is hidden by default and can be enabled in *Settings → Personalization → Page visibility*.

---

## 🎶 Desktop Lyrics

Because [Flutter](https://flutter.dev/) does not yet natively support multi-window desktop apps out of the box, built-in desktop lyrics are not currently included. Recommended third-party tools:

* [Lyricify Lite](https://apps.microsoft.com/detail/9nltpsv395k2)
* [BetterLyrics](https://apps.microsoft.com/detail/9p1wcd1p597r)

> The tools above are developed by third parties; please support their original authors.

## 🌐 Lyrics

### Sources & Priority

Myune Music checks lyric sources in priority order (customizable in *Settings → Personalization → Lyric source priority*):

```text
Embedded lyrics → External LRC → External KRC → External QRC → External YRC → External TTML → Online lyrics
```

> External lyric files must share the same filename and directory as the audio file and use **UTF-8** encoding.

### Online Lyrics

Online lyrics fetching is **disabled by default**. When enabled in *Settings → General → Fetch lyrics from network*, the player falls back to online lyric providers (supporting word-by-word lyrics, translations, and romanization) if no local lyrics are found.

> Special thanks to [lyricGeter](https://github.com/WisteriaZy/lyricGeter/) for lyric fetching and parsing references.

## 📦 Embedded Metadata & Audio Formats

Supported embedded tag formats via `lofty-rs`:

| Audio Format | Metadata Formats |
| --- | --- |
| AAC (ADTS) | `ID3v2`, `ID3v1` |
| APE | `APE`, `ID3v2`, `ID3v1` |
| AIFF | `ID3v2`, `Text Chunks` |
| FLAC | `Vorbis Comments`, `ID3v2` |
| MP3 | `ID3v2`, `ID3v1`, `APE` |
| MP4 | `iTunes-style ilst` |
| MPC | `APE`, `ID3v2`, `ID3v1` |
| Opus | `Vorbis Comments` |
| Ogg Vorbis | `Vorbis Comments` |
| Speex | `Vorbis Comments` |
| WAV | `ID3v2`, `RIFF INFO` |
| WavPack | `APE`, `ID3v1` |

Audio playback is powered by `mpv` (FFmpeg backend), supporting virtually all common audio formats. See [media-kit supported formats](https://github.com/media-kit/media-kit#supported-formats) for reference.

---

## 🚀 Building from Source

### Prerequisites

* **Rust** toolchain
* **Flutter SDK** (`Dart >= 3.10.0`, `Flutter >= 3.50.0`)

### Commands

```bash
flutter pub get
flutter run
flutter build windows --release # or linux
```

## ❤️ Contributing & Sponsorship

* Open an [Issue](https://github.com/xiaobaimc/myune_music/issues) for bug reports, feature requests, or suggestions.
* Submit a [Pull Request](https://github.com/xiaobaimc/myune_music/pulls) (please open an Issue first before submitting PRs for major new features, and run `flutter analyze` before committing).
* Sponsor on [Afdian](https://ifdian.net/a/xiaobaimc).

## 🧱 Key Dependencies

| Package | Purpose |
| --- | --- |
| [mpv_audio_kit](https://github.com/ales-drnz/mpv_audio_kit) | Audio playback engine |
| [lofty-rs](https://github.com/serial-ata/lofty-rs) | Audio metadata reading & writing |
| [anni_mpris_service](https://pub.dev/packages/anni_mpris_service) | Linux D-Bus MPRIS integration |
| [silky_scroll](https://pub.dev/packages/silky_scroll) | Smooth scrolling |
| [window_manager](https://pub.dev/packages/window_manager) / [tray_manager](https://pub.dev/packages/tray_manager) | Window & system tray controls |

See [pubspec.yaml](pubspec.yaml) and [rust/Cargo.toml](rust/Cargo.toml) for the full dependency list.

## Code signing policy

This project is applying for free open-source Windows code signing through the SignPath Foundation program (status: **pending approval**).

- Full policy, team roles, and build verification details: [Code signing policy](CODE_SIGNING.md)
- Privacy policy and network behavior disclosure: [Privacy Policy](PRIVACY.md)

## 📄 License

This project is licensed under the **Apache License 2.0**. See [LICENSE](LICENSE) for details.

### 🔤 Font License

This project bundles the **MiSans** font provided by Xiaomi, which is licensed for **free commercial and non-commercial use**:

* Font copyright belongs to Xiaomi Corporation.
* License document: [MiSans Font License Agreement](https://hyperos.mi.com/font-download/MiSans%E5%AD%97%E4%BD%93%E7%9F%A5%E8%AF%86%E4%BA%A7%E6%9D%83%E8%AE%B8%E5%8F%AF%E5%8D%8F%E8%AE%AE.pdf)
* MiSans official site: https://hyperos.mi.com/font/

---

## Star History Chart

[![Star History Chart](https://api.star-history.com/svg?repos=xiaobaimc/myune_music&type=Date)](https://star-history.com/#xiaobaimc/myune_music&Date)
