<p align="center"><img src="assets/brand/icon-512.png" width="112" alt="Storky"></p>

# Storky

A native mobile and desktop client for [ISC Stork](https://gitlab.isc.org/isc-projects/stork), the monitoring and management dashboard for Kea DHCP and BIND 9.

Storky talks to the Stork server's REST API. Everything Stork knows about your Kea servers is reachable from one login, including High Availability pairs: Stork already aggregates both partners, so there is no need to add each Kea server separately.

| Platform | Status | Distribution |
|---|---|---|
| Android 7.0+ | primary target | GitHub releases, F-Droid (planned) |
| iOS 15+ | supported | unsigned IPA for AltStore/SideStore sideloading |
| macOS 12+ | supported | zipped `.app` |
| Linux x64 | supported | tarball (needs `libsecret`) |
| Windows 10+ | supported | zip |

Built with Flutter (Dart compiled ahead of time to native code, drawn with the Impeller renderer). There are no webviews, no Electron, no JavaScript runtime, and no Google Play Services.

## Features

- **Dashboard**: HA state of both Kea partners, subnet and pool utilization, daemon health, communication issues
- **Leases**: lease database browser with filters, plus live Kea lease search by IP, MAC, client ID or hostname
- **Host reservations**: list, detail, create, edit and delete (Stork's transaction API), with a MAC barcode scanner on phones (zxing-cpp, fully offline)
- **Subnets, shared networks and pools**, including create and edit, and **Kea global parameters**
- **Machines and daemons**: authorize, refresh, HA status, logs, raw config, config review, config checkers, agent token
- **Events**, **users** (super-admin), **Stork settings**, **DNS zones and transfers**, **host migrations**
- **Multiple Stork servers**, with switching from the menu
- **Background alerts** (Android; best effort on iOS): daemon down, HA degraded, pool above a threshold. Implemented as local polling through WorkManager, with no push service.
- **Home-screen widget** (Android): HA state, daemons up, busiest pool

The widget shows the active server's status on the Android launcher. Background checks require **Stay logged in**; they don't send data to a push service.

On desktop, the sidebar stays visible when opening details. Use **⌘1–5** on macOS (or **Ctrl+1–5** on Windows/Linux) to switch among the main sections, **⌘,** / **Ctrl+,** for Preferences, and **⌘[** / **Ctrl+[** to go back.

## Login persistence and security

Stork's web UI has no "remember me": its session cookie lives for 24 hours on the server. Storky offers **Stay logged in** instead:

- The password is stored only in platform-protected storage: Android Keystore-backed storage (excluded from backups and device transfer), iOS Keychain (this device only, available after first unlock), macOS login Keychain, libsecret on Linux, or DPAPI on Windows.
- When the server answers `401`, Storky logs in again transparently. Concurrent requests share a single re-login.
- Optional **app lock** with biometrics or the device PIN, applied after a configurable time in the background.
- **Log out** ends the server session and deletes the stored password. Removing a server deletes all of its data.
- HTTPS is required; Storky does not send credentials over plain HTTP or follow redirects. Point it at the final HTTPS URL of your server.

A dedicated Stork account with the **read-only** group is enough for monitoring. Edits need `admin`; user management needs `super-admin`.

## Building

Use the pinned Flutter SDK revision. The bootstrap script installs it in `.flutter`; no global Flutter installation is needed.

```sh
git clone https://github.com/bioluks/storky.git && cd storky
bash scripts/bootstrap-flutter.sh
.flutter/bin/flutter run                 # on a connected device
.flutter/bin/flutter build macos         # or linux / windows on that OS
.flutter/bin/flutter build ios --no-codesign
scripts/build-android.sh                 # reproducible unsigned split APKs → dist/android
scripts/build-android.sh --sign          # same bytes, signed (needs STORKY_* env, see below)
```

### Reproducible Android builds and signing

- Builds always run from a clean clone of `HEAD` at a fixed path (`/tmp/storky-build/com.askingmeric.storky`), because Flutter's AOT snapshot embeds absolute paths. The F-Droid recipe in [`fdroid/`](fdroid/) builds at the same path.
- `SOURCE_DATE_EPOCH` is set to the commit time, and the dependency-metadata block is disabled. CI builds twice and compares the hashes.
- APKs are built **unsigned**, then signed with `apksigner` from Build Tools **36.0.0**, with `--alignment-preserved` and v2/v3 signatures. CI checks that `apksigcopier` can transplant the signature onto the unsigned rebuild. The F-Droid recipe is a draft until verified on its build server.
- Signing inputs: `STORKY_KEYSTORE`, `STORKY_KEYSTORE_PASSWORD`, `STORKY_KEY_ALIAS`, `STORKY_KEY_PASSWORD`. In GitHub Actions they come from repository secrets (`STORKY_KEYSTORE_BASE64` and the others). The keystore is never committed.
- Signing certificate SHA-256: `d8397a18056b26686d2d8b1f3a08dce0a8b70f16998bc8d713c51844a8bace1b`

### Releasing

1. Bump `version:` in `pubspec.yaml` (`x.y.z+N`).
2. Add `fastlane/metadata/android/en-US/changelogs/{1000+N,2000+N,4000+N}.txt`.
3. Commit, then tag `vX.Y.Z` and push. CI verifies reproducibility, signs Android, and stages platform packages and `SHA256SUMS` in a GitHub draft. Verify the downloads and publish the draft before mirroring the same files to GitLab and Forgejo.

## Repositories

Mirrored to [GitHub](https://github.com/bioluks/storky) (primary: CI, issues, releases), [GitLab](https://gitlab.com/bioluks/storky) and [Forgejo](https://git.dreamscape.one/execd/storky). `git push origin` pushes to all three.

## License

[MPL-2.0](LICENSE), the same license as Stork. The Open Sans font is under the [OFL](assets/fonts/OFL.txt).

Storky is an independent project. It is not affiliated with or endorsed by Internet Systems Consortium (ISC). "Stork" and "Kea" are ISC projects.
