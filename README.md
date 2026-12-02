# Yamtrack Mobile

A native iOS app for [Yamtrack](https://github.com/FuzzyGrim/Yamtrack), the self-hosted media tracker,
plus the small API sidecar it talks to.

- **iOS app** (`ios/`): SwiftUI app (iOS 17+) for tracking TV shows, movies and anime. Includes Up Next,
  a calendar, search, library, season/episode tracking, lists and statistics, and **episode alerts
  delivered at the exact second an episode airs**.
- **API sidecar** (`server/`): a JSON API that runs next to your Yamtrack container. It is built from the
  official Yamtrack image and shares its database, so everything stays in sync with the web UI.

## Quick start

1. Add the sidecar to your Yamtrack compose file:

   ```yaml
   yamtrack-api:
     image: ghcr.io/ashbruh/yamtrack-mobile-api:latest
     # same environment + db volume as your yamtrack service; see SETUP.md
   ```

2. Expose it through your reverse proxy (with proxy auth **off**; the API has its own auth).
3. Download `Yamtrack-x.y.z.ipa` from [Releases](../../releases), sign it, install it, and sign in.

Full instructions, including notifications and the ntfy backup, are in **[SETUP.md](SETUP.md)**.

## Images and builds

| Artifact | Where | Built by |
|---|---|---|
| `ghcr.io/ashbruh/yamtrack-mobile-api:latest` / `:<yamtrack version>` | GHCR, amd64 + arm64 | `.github/workflows/api-image.yml` (on push + daily check for new Yamtrack releases) |
| `Yamtrack-x.y.z.ipa` (unsigned) | GitHub Releases | `.github/workflows/ios.yml` (push a `v*` tag) |

## License

AGPL-3.0, same as Yamtrack, whose code the sidecar builds on.
