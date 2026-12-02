# Family Screen Time

Screen-time management for Windows 10/11 and Android: self-hostable, and
working without an internet connection too. MIT licence.

## Who writes it

The code, the tests and the documentation are written by Claude, an AI
model made by Anthropic. Olivier Berten leads the project: he sets what
the app should do, reviews the choices, and tests every version on his
family's devices. Commits made by Claude say so in their message.

Website: https://familyscreentime.org · Repository:
https://github.com/familyscreentime/familyscreentime

## Code signing

Windows releases are signed by Olivier Berten with a Certum Open Source
code signing certificate ("Open Source Developer Olivier Berten"), on his
PC: the certificate is on Certum's SimplySign, out of reach of the CI. The
"Windows client" workflow leaves a `windows-package` artifact; unzipped,
`installer\windows\sign.ps1` signs the app's files, builds the installer
and signs it with its uninstaller (see the script for what it needs).

## Repository contents

| Folder | Role | Status |
| --- | --- | --- |
| `packages/screentime_engine` | Rule engine in pure Dart, shared by every client | Phase 1 complete |
| `packages/screentime_sync` | Synchronisation in pure Dart: signed event log, merge, keys, encrypted sessions, pairing, relay client; each child's devices receive only that child's data | Local network, pairing, a parent's phone, the relay server, per-child data |
| `server` | Relay server in PHP 8.2 (MySQL, MariaDB or SQLite): stores the events end-to-end encrypted, by invitation; see `server/README.md` (API 2 since app 0.25) | In testing; also downloadable from the site |
| `apps/family_screen_time` | Flutter app: the Android and Windows clients, from the same code (the Windows parts in `windows/runner`) | In testing: Android on Google Play in closed testing; both in the GitHub releases (APK, signed Windows installer since 0.32.3) |
| `site` | familyscreentime.org: home page and privacy policy (FR, NL, EN), static files and the server's zip; `build_site.py` regenerates the pages | Ready to upload |
| `installer/windows` | Windows installer (Inno Setup) and its signing script | In testing |
| `store` | Google Play: store listing, Play Console answers and declarations (English and French console), icon and feature graphic | Ready for internal testing |

Both clients are built from the `main` branch and carry the same version
number: an Android release and a Windows release of the same version run
the same shared code.
