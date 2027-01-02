# Paper Remote

**English** | [简体中文](README.zh-CN.md)

Native **macOS** and **iOS** remote controller and library manager for Sony Digital Paper (**DPT-RP1** / **DPT-CP1**).

> **Unofficial project.** Not affiliated with, endorsed by, or supported by Sony Corporation. “Sony” and “Digital Paper” are trademarks of their respective owners. Use at your own risk.

---

## Why This Project Exists

A common issue on aging Sony DPT-RP1 / DPT-CP1 readers is **touchscreen failure** — the touch layer stops responding while the 13.3" / 10.3" E‑Ink display remains sharp and readable. Even Sony’s now-discontinued *Digital Paper App* only transferred files and never supported opening books or turning pages remotely, leaving a touch-broken reader stuck and unusable.

**Paper Remote brings touch-broken Digital Paper readers back to everyday reading** (and also works as a lightweight native client on healthy devices):

- **Open books and turn pages remotely** — pick any PDF from your library, open it on the reader, jump chapters, and turn pages from your Mac or iPhone without touching the E‑Ink screen.
- **No flashing or firmware modification** — works directly with unmodified stock firmware, with no rooting or bricking risk.
- **One-time USB setup, wireless after that** — if Wi‑Fi isn’t configured on the reader yet, connect via USB to a Mac once to pair and save Wi‑Fi; then unplug the cable and connect over Wi‑Fi from both Mac and iPhone.
- **At home, at your desk, or outdoors** — use your **iPhone over home Wi‑Fi** from the couch or bed (no computer needed), your **Mac** at a desk, or **iPhone Personal Hotspot** outdoors with zero cellular data usage.

> **Hardware prerequisite:** For damaged units, this applies when **only touch input has failed** while the reader still boots normally, displays properly, and is recognized over a data-capable USB cable (healthy units work too). It cannot recover devices that fail to boot, freeze on startup, or have a broken USB port.

---

## Screenshots

<p align="center">
  <img src="docs/screenshots/macos.jpg" width="900" alt="Paper Remote on macOS — library sidebar, live E-Ink reading view, and floating Page Turner">
</p>
<p align="center"><i>macOS — library, live E-Ink reading view, and floating Page Turner</i></p>

<p align="center">
  <img src="docs/screenshots/ios-library.jpg" width="260" alt="Paper Remote on iPhone — document library">&nbsp;&nbsp;&nbsp;&nbsp;<img src="docs/screenshots/ios-reader.jpg" width="260" alt="Paper Remote on iPhone — touchpad page-turn remote">
</p>
<p align="center"><i>iPhone — library (left) and touchpad page-turn remote (right)</i></p>

---

## Features

### Reading & Library
- **Remote open & page turning** — select any PDF to open on the reader and turn pages remotely; supports left-to-right and right-to-left (manga) reading, plus `1` / `2` / `5`-page steps.
- **macOS** — optional live E‑Ink mirror, click/scroll/keyboard (`Space`, arrows, `J`/`K`, `Home`/`End`) page turns, and a floating **Page Turner** mini window.
- **iOS** — tap or swipe to turn pages, whether at home on Wi‑Fi or outdoors on Personal Hotspot.
- **PDF Table of Contents** — jump directly to chapters in PDFs.
- **Library & macOS Print** — browse folders, upload/download PDFs, rename, move, create folders, and delete; on macOS, press `⌘P` → **PDF** → **Print PDF to Paper Remote** in Safari or any app to send a document straight to the reader.

### Connection & Device Settings
- **Touch-free PIN pairing** — pair by entering the PIN shown on the E‑Ink screen; export a `.dptkey` backup file to share pairing between your Mac and iPhone without pairing again.
- **USB, Wi‑Fi & Personal Hotspot** — connect over USB, home/office Wi‑Fi, or iPhone Personal Hotspot (local connection only, uses no cellular data).
- **Device & Wi‑Fi management** — check battery, storage, and firmware; add, edit, reconnect, or remove saved Wi‑Fi networks; adjust auto-sleep, sync clock, set owner name, and remotely Sleep / Restart / Shut Down.
- **Languages** — English, Simplified Chinese, and Traditional Chinese.

---

## Quick Start

> **First-time setup:** If your Digital Paper has no Wi‑Fi saved yet, connect it to a **Mac via USB once** to pair and configure Wi‑Fi. Once saved, you can unplug the cable and connect wirelessly.

1. **Pair over USB (Mac)** — wake the reader, plug in USB, open **Settings (`⌘,`) → Pairing & Backup → Pair via PIN…**, and enter the PIN shown on the E‑Ink screen.
2. **Save Wi‑Fi & transfer key** — in **Settings → Wi‑Fi**, turn on Wi‑Fi and add your home Wi‑Fi. For outdoor use, enable **Maximize Compatibility** under **Settings → Personal Hotspot** on your iPhone and save that hotspot too. Export `.dptkey` and AirDrop it to your iPhone, then unplug USB.
3. **Everyday reading**:
   - **At home / office (iPhone on Wi‑Fi):** wake the reader on the same Wi‑Fi and open Paper Remote on your iPhone to open books, jump chapters, and turn pages — no computer needed.
   - **At your desk (Mac on Wi‑Fi or USB):** manage PDFs, print web pages via `⌘P` → **PDF** → **Print PDF to Paper Remote**, and turn pages from your Mac.
   - **Outdoors (iPhone Personal Hotspot):** turn on Personal Hotspot and wake the reader; it connects automatically for offline local control.

---

## Requirements & Build

| Platform | Minimum |
| --- | --- |
| macOS | 12.0+ (Monterey, Intel or Apple silicon) |
| iOS / iPadOS | 17.0+ |
| Xcode | 26+ (only for building from source) |
| Device | Sony DPT-RP1 / DPT-CP1 |

To use Paper Remote on macOS Monterey, build the app on a newer Mac that supports Xcode 26 or later, then copy `DigitalPaperRemote.app` to the Monterey Mac. Xcode isn't needed to run the app.

1. Open `DigitalPaperRemote.xcodeproj` in Xcode.
2. Select the **DigitalPaperRemote** scheme and choose **My Mac** or your **iPhone / iPad**.
   *(To install on a physical iPhone or iPad, select your own Apple ID under **Signing & Capabilities → Team**.)*
3. Build & Run (`⌘R`).

---

## Security & Acknowledgments

- Pairing backup files (`.dptkey`) allow anyone on your local network to control the paired reader. Treat them like passwords: keep them private and never commit or share them publicly.
- Thanks to the open-source community for documenting how these readers work, notably [janten/dpt-rp1-py](https://github.com/janten/dpt-rp1-py).

## License

[MIT](LICENSE) © 2026 hjcapple
