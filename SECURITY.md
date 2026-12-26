# Security Policy

## Supported versions

This project is maintained on a best-effort basis. Please report issues against the latest `master` commit.

## Reporting a vulnerability

Please **do not** open a public GitHub issue for security-sensitive reports (for example, ways to extract pairing keys, bypass local auth, or exfiltrate documents without consent).

Email the maintainer at **hjcapple@gmail.com** with:

- A short description of the issue
- Steps to reproduce (or a proof of concept)
- Affected platforms (macOS / iOS) and approximate app version / commit

You should receive an acknowledgment when the report is seen. There is no bug bounty.

## Handling pairing keys

Pairing material (`.dptkey` backups, `deviceid.dat`, `privatekey.dat`) is equivalent to full control of the paired Digital Paper over the local network API.

- Never commit these files to git
- Never paste them into issues, pull requests, or screenshots
- Prefer AirDrop or encrypted transfer when moving a backup between your own devices
- Delete old backups you no longer need

## Network assumptions

The app is designed for **local** discovery and control (USB link-local, LAN Wi‑Fi, or iPhone Personal Hotspot). It intentionally avoids cellular data paths where the platform allows. Treat any unexpected remote reachability as a misconfiguration of your network, not a supported mode.
