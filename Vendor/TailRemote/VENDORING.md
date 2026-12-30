# Vendored TailRemote

- Upstream: https://github.com/lewisorton/tailremote, commit `aeb64bb4d9c464598ba08d858b5579ca5a609117` (v2.5.1, 2026-12-27), AGPL-3.0 (`LICENSE`).
- Mbed TLS 3.6.4 (`mbedtls/`), used under Apache-2.0: `include`, `library` and `LICENSE` of the release archive, SHA-256 `ec35b18a6c593cf98c3e30db8b98ff93e8940a8c4e690e66b41dfc011d678110`. Upstream downloads and builds the same version with `build_mbedtls_min.sh`; here SwiftPM compiles it with the same configuration header.

## Changes by T-Utilities (2026-12-29)

- **Added**: `Package.swift` (builds the host as a library), `Embedding/` (lifecycle in place of upstream's `AppDelegate`, stand-ins for removed types), `mbedtls/include/module.modulemap`.
- **Modified**:
  - `web/panels.js`: link to the source code in the display panel (AGPL-3.0 section 13).
  - `web/index.html`, `macos/Sources/TailRemote/Server.swift`: non-English texts come from the bundled `web/i18n/*.json`, served under `/i18n/`, instead of `https://dl.tailremote.com`.
- **Removed** from `macos/Sources/TailRemote`: `App`, `CLI`, `Updater*`, `AITroubleshoot`, `NonModalAlert`, `UI/`, `Platform/LoginItemService`, `Platform/PlatformPermissions`, `Platform/PrivilegedInputDaemon`. Not copied: Windows and Linux hosts, tests, packaging, docs.

## Differences from TailRemote.app

- No Remote Unlock daemon (needs a Developer ID signature); input during secure entry is posted directly.
- No self-update. Settings are in `~/Library/Application Support/T-Utilities/Remote/`.
- `stop()` removes the Tailscale Serve route on port 7443, which TailRemote.app leaves in place.

## Updating

Copy `macos/Sources`, `tailrtc/{include,src,third_party}`, `shared` and `web` from the new release, repeat the changes above, then update the commit here and `EmbeddedHost.upstreamVersion`. Compare upstream's `App.swift` with `Embedding/EmbeddedHost.swift` for lifecycle changes, then run `task test -- ModRemote`.
