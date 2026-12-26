# Paper Remote (`DigitalPaperRemote`)

Native **macOS** and **iOS** controller for Sony Digital Paper (DPT-RP1 / DPT-CP1 and compatible readers).

It talks to the device over USB, Wi‑Fi, or an iPhone Personal Hotspot — **without** Sony’s discontinued Digital Paper App. Pairing, document management, page turning, and device settings all run from this app.

> **Unofficial project.** Not affiliated with, endorsed by, or supported by Sony Corporation. “Sony” and “Digital Paper” are trademarks of their respective owners. Use at your own risk.

---

## Features

### Connect & pair
- **Standalone PIN pairing** — triggers the on-device PIN, registers an RSA keypair, stores credentials in an independent vault (no official app required)
- **Import / export `.dptkey`** — move pairing keys between Mac and iPhone (e.g. AirDrop) or recover after a reinstall
- **USB** — CDC-ACM → ECM, link-local IPv6 discovery
- **Wi‑Fi** — Bonjour (`_digitalpaper._tcp`) and optional saved host
- **iPhone Personal Hotspot** — zero-overhead probe of `172.20.10.x` when the hotspot bridge is active; sockets bound to the hotspot interface (no cellular traffic)

### Library
- Browse folders and PDFs on the device
- Upload PDFs (including drag-and-drop / document picker on iOS)
- **Print PDF to Paper Remote (macOS)** — adds **Print PDF to Paper Remote** to the bottom-left `PDF` menu of every macOS Print dialog (`⌘P` in Safari, Preview, Chrome, Pages, etc.), automatically queuing, uploading, and opening the printed document on Digital Paper
- Download, rename, move, delete
- Create folders and organize the library

### Reading & remote control
- Open documents on the Digital Paper and turn pages remotely (`open2` API — works even when the device touchscreen is broken)
- **macOS:** live E‑Ink mirror, click/scroll page turn, keyboard shortcuts, floating **Page Turner** mini window
- **iOS:** library-first tabs, swipe / on-screen page turner
- PDF **table of contents** outline navigation
- Configurable turn direction, pages-per-turn, and auto-mirror

### Device settings
- Battery, storage, firmware, and connection status
- Remote power actions and auto-sleep timeout (touch-free)
- Device owner name
- Full **Wi‑Fi manager**: scan, add, edit (keep password if blank), delete, reconnect saved networks

### Localization
- English (source), Simplified Chinese, Traditional Chinese

---

## Requirements

| Platform | Minimum |
| --- | --- |
| macOS | 14.0+ |
| iOS / iPadOS | 17.0+ |
| Xcode | 15+ (SwiftUI multiplatform target) |
| Device | Sony DPT-RP1 / DPT-CP1 (and protocol-compatible readers) |

---

## Build

1. Open `DigitalPaperRemote.xcodeproj` in Xcode.
2. Select the **DigitalPaperRemote** scheme.
3. Choose a **My Mac** or **iPhone / iPad** destination.
4. Build & Run (`⌘R`).

Optional macOS self-check (device optional depending on the step):

```bash
# From Xcode: Product → Scheme → Edit Scheme → Arguments → add --self-test
# or run the built binary with:
./DigitalPaperRemote.app/Contents/MacOS/DigitalPaperRemote --self-test
```

---

## Quick start

### First pairing (USB recommended)
1. Connect the Digital Paper with USB (or join the same Wi‑Fi / hotspot).
2. Open **Settings → Pairing** and start **Pair via PIN…**.
3. Enter the PIN shown on the E‑Ink screen.
4. Credentials are saved in the app’s own Application Support vault.

### Everyday use
- Plug in USB, or put Mac/iPhone and the Digital Paper on the same LAN / Personal Hotspot.
- The app discovers the device and authenticates with the saved RSA key (nonce signature over HTTPS `:8443`).
- Manage files in the library; use the page turner while reading.

### Outdoor / no public Wi‑Fi
1. On the Digital Paper, pre-save your iPhone Personal Hotspot (enable **Maximize Compatibility** on the iPhone).
2. Turn on the hotspot, join from the Digital Paper.
3. Open Paper Remote on that iPhone (or a Mac sharing the same hotspot) — discovery targets the hotspot subnet only.

### Moving to another phone or Mac
Export **`.dptkey`** from Settings → import on the other device. Treat the file like a password.

---

## Project layout

```
DigitalPaperRemote/
├── DigitalPaperRemote/              # SwiftUI app sources
│   ├── Protocol/                    # Pairing, auth vault, HTTP client, USB / hotspot discovery
│   ├── ViewModel/                   # ControllerViewModel
│   └── Views/                       # macOS + iOS UI
├── DigitalPaperRemote.xcodeproj
├── LICENSE
├── SECURITY.md
└── README.md
```

Display name in the OS: **Paper Remote**. Bundle / target name: `DigitalPaperRemote`.

---

## Security notes

- Pairing keys grant full local API access to the device. See [SECURITY.md](SECURITY.md).
- Never commit `.dptkey`, `deviceid.dat`, or `privatekey.dat`.
- App Transport Security allows local device HTTP (`:8080`) used during discovery and pairing; session control uses the device HTTPS port (`:8443`).

---

## Acknowledgments

The Sony Digital Paper local HTTP/HTTPS protocol and PIN registration flow have been documented and reimplemented by the community for years, notably:

- [janten/dpt-rp1-py](https://github.com/janten/dpt-rp1-py) — widely used Python library and CLI
- Related unofficial clients and protocol notes across the DPT community

This project is a **native SwiftUI** client with its own pairing vault, macOS/iOS UI, and Personal Hotspot–oriented discovery. It is not a wrapper around `dpt-rp1-py`.

---

## License

[MIT](LICENSE) © 2026 hjcapple
