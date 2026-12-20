# Yamtrack Mobile

<p align="center">
  <img src="docs/icon.png" width="96" alt="Yamtrack app icon">
</p>

<p align="center">
  <a href="https://ashbruh.github.io/yamtrack-mobile/add/sidestore/"><img src="https://img.shields.io/badge/Add_to-SideStore-8b5cf6?style=for-the-badge&logo=apple&logoColor=white" alt="Add to SideStore"></a>
  <a href="https://ashbruh.github.io/yamtrack-mobile/add/altstore/"><img src="https://img.shields.io/badge/Add_to-AltStore-14b8a6?style=for-the-badge&logo=apple&logoColor=white" alt="Add to AltStore"></a>
  <a href="https://ashbruh.github.io/yamtrack-mobile/add/flarestore/"><img src="https://img.shields.io/badge/Add_to-FlareStore-f97316?style=for-the-badge&logo=apple&logoColor=white" alt="Add to FlareStore"></a>
</p>

<p align="center">
  <b>Source URL:</b> <code>https://ashbruh.github.io/yamtrack-mobile/source.json</code><br>
  <a href="https://github.com/ashbruh/yamtrack-mobile/releases/latest">Latest IPA</a> ·
  <a href="https://ashbruh.github.io/yamtrack-mobile/">Website</a> ·
  <a href="SETUP.md">Setup guide</a>
</p>

A native iOS app for [Yamtrack](https://github.com/FuzzyGrim/Yamtrack), the self-hosted media tracker,
built on Yamtrack's official REST API.

- **iOS app** (`ios/`): SwiftUI app (iOS 17+) for tracking TV shows, movies and anime. Includes Up Next,
  a calendar, search, library, season/episode tracking, lists and statistics, and **episode alerts
  delivered at the exact second an episode airs**.
- **Server:** [ashbruh/Yamtrack](https://github.com/ashbruh/Yamtrack), a fork that follows Yamtrack's
  `dev` branch (which includes Yamtrack's official REST API) and adds a few mobile extras. Image:
  `ghcr.io/ashbruh/yamtrack`.

## Quick start

1. **Back up `./db`**, then replace `ghcr.io/fuzzygrim/yamtrack` with `ghcr.io/ashbruh/yamtrack:latest`
   in your compose file (it's a drop-in replacement; same environment and volume) and add
   `API_ENABLED: "True"`. See [SETUP.md](SETUP.md#1-switch-your-server-to-the-fork) for why the backup matters.
2. Let `/api/*` through your reverse proxy's login page (Pangolin: a *Bypass Auth* rule for `/api/*`).
   The API has its own authentication.
3. Install the app: tap a button above to add the source to SideStore/AltStore/FlareStore (or download
   `Yamtrack-x.y.z.ipa` from [Releases](../../releases) and sign it yourself), then sign in with your
   Yamtrack address and account.

Full instructions, including notifications and the ntfy backup, are in **[SETUP.md](SETUP.md)**.

## Images and builds

| Artifact | Where | Built by |
|---|---|---|
| `ghcr.io/ashbruh/yamtrack:latest` / `:dev-<commit>` | GHCR, amd64 + arm64 | [ashbruh/Yamtrack](https://github.com/ashbruh/Yamtrack) (daily upstream sync, tests, publish) |
| `ghcr.io/ashbruh/yamtrack-mobile-api` (legacy sidecar for app 1.0–1.1) | GHCR | `.github/workflows/api-image.yml` (manual only) |
| `Yamtrack-x.y.z.ipa` (unsigned) | GitHub Releases | `.github/workflows/ios.yml` (push a `v*` tag) |
| `source.json` (AltStore format) | GitHub Pages | Updated by `ios.yml` after each release (`scripts/update_source.py`) |

## License

AGPL-3.0, same as Yamtrack.
