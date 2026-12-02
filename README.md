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
plus the small API sidecar it talks to.

- **iOS app** (`ios/`): SwiftUI app (iOS 17+) for tracking TV shows, movies and anime. Includes Up Next,
  a calendar, search, library, season/episode tracking, lists and statistics, and **episode alerts
  delivered at the exact second an episode airs**.
- **API sidecar** (`server/`): a JSON API that runs next to your Yamtrack container. It is built from the
  official Yamtrack image and shares its database, so everything stays in sync with the web UI.

## Quick start

1. Run the sidecar next to Yamtrack. A complete `docker-compose.yml`:

   ```yaml
   x-yamtrack-env: &yamtrack-env
     TZ: Europe/Berlin
     SECRET: change-me-to-a-long-random-string    # openssl rand -hex 32
     REDIS_URL: redis://yamtrack-redis:6379
     URLS: https://yamtrack.example.com
     # Any other Yamtrack variables go here once (TMDB_API, ANILIST_ID, DB_HOST, ...)

   services:
     yamtrack:
       container_name: yamtrack
       image: ghcr.io/fuzzygrim/yamtrack:latest
       restart: unless-stopped
       depends_on: [redis]
       environment: *yamtrack-env
       volumes:
         - ./db:/yamtrack/db
       ports:
         - "8000:8000"

     yamtrack-api:
       container_name: yamtrack-api
       image: ghcr.io/ashbruh/yamtrack-mobile-api:latest   # same tag as yamtrack
       restart: unless-stopped
       depends_on: [yamtrack, redis]
       user: "1000:1000"                  # Yamtrack's PUID:PGID (default 1000:1000)
       environment: *yamtrack-env         # identical settings, defined once above
       volumes:
         - ./db:/yamtrack/db              # the same database as yamtrack
       ports:
         - "8001:8001"

     redis:
       container_name: yamtrack-redis
       image: redis:8-alpine
       restart: unless-stopped
       volumes:
         - redis_data:/data

   volumes:
     redis_data:
   ```

   Both containers read the same `x-yamtrack-env` block, so they always share `SECRET`, Redis and
   provider keys. Behind a reverse proxy on Docker networks (e.g. Pangolin), drop the `ports:` entries
   and attach both services to the proxy's network instead.

2. Expose it through your reverse proxy (with proxy auth **off**; the API has its own auth).
3. Install the app: tap a button above to add the source to SideStore/AltStore/FlareStore (or download
   `Yamtrack-x.y.z.ipa` from [Releases](../../releases) and sign it yourself), then sign in.

Full instructions, including notifications and the ntfy backup, are in **[SETUP.md](SETUP.md)**.

## Images and builds

| Artifact | Where | Built by |
|---|---|---|
| `ghcr.io/ashbruh/yamtrack-mobile-api:latest` / `:<yamtrack version>` | GHCR, amd64 + arm64 | `.github/workflows/api-image.yml` (on push + daily check for new Yamtrack releases) |
| `Yamtrack-x.y.z.ipa` (unsigned) | GitHub Releases | `.github/workflows/ios.yml` (push a `v*` tag) |
| `source.json` (AltStore format) | GitHub Pages | Updated by `ios.yml` after each release (`scripts/update_source.py`) |

## License

AGPL-3.0, same as Yamtrack, whose code the sidecar builds on.
