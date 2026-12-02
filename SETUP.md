# Yamtrack for iOS: Setup Guide

This folder contains:

| Path | What it is |
|---|---|
| `Yamtrack.ipa` | The iOS app, **unsigned**. Download the latest from the repo's **Releases** page and sign it with your Apple Developer account. |
| `server/` | **Yamtrack API sidecar**, a small JSON API the app talks to. |
| `ios/` | App source code (SwiftUI, iOS 17+). `project.yml` regenerates the Xcode project. |

## How it fits together

```
iPhone app ──HTTPS──► yamtrack-api.ahmed-aio.fyi ──► Pangolin ──► yamtrack-api container (:8001)
                                                                     │  same database + Redis
yamtrack.ahmed-aio.fyi ──► Pangolin (SSO) ──► yamtrack container ◄──┘  (your existing one, untouched)
```

Yamtrack itself has no JSON API; it's a server-rendered website. The sidecar is built **from the official
Yamtrack image**, so it runs the exact same code as your server, and it reads and writes the same database.
Anything you do in the app shows up on the website instantly, and vice versa. Yamtrack's own logic
(auto-completing seasons, status changes, history, calendar refreshes) runs exactly as it does on the web.

Your existing Yamtrack container is not modified. The sidecar runs no migrations, no Celery and no nginx.

I tested the sidecar against both **Yamtrack v0.25.3 and v0.26.3**.

---

## 1. Deploy the API sidecar on your VPS

The sidecar is published as a ready-made image: **`ghcr.io/ashbruh/yamtrack-mobile-api`**
(linux/amd64 + linux/arm64). A GitHub Action rebuilds it automatically whenever a new Yamtrack release
ships, tagged `latest` plus the matching Yamtrack version (e.g. `:0.26.3`).

A complete `docker-compose.yml` running Yamtrack and the sidecar. Both services read the same
environment block, defined once with a YAML anchor:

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

If you're behind Pangolin (or any proxy on a Docker network), replace the `ports:` entries with the
proxy's network on both `yamtrack` and `yamtrack-api` (e.g. `networks: [yamtrack, pangolin_frontend]`).
Pangolin then targets `http://yamtrack-api:8001`.

Rules that matter:
- **Same `SECRET`, `REDIS_URL` and database settings** as the main container.
- **Same volume** for `/yamtrack/db` if you use SQLite.
- **Match versions:** if you pin Yamtrack to a version (e.g. `ghcr.io/fuzzygrim/yamtrack:0.26.3`), pin the
  sidecar to the same tag. With both on `latest`, pull both together when you update:
  `docker compose pull && docker compose up -d`.
- `user:` must match Yamtrack's `PUID:PGID` so the shared SQLite files keep the right owner.

Start it and check it:

```bash
docker compose pull yamtrack-api && docker compose up -d yamtrack-api
docker exec yamtrack-api wget -qO- http://127.0.0.1:8001/api/v1/ping
```

You should see `{"ok": true, "service": "yamtrack-api", ...}` with your Yamtrack version.

Prefer building it yourself? `server/` contains the Dockerfile:
`docker build --build-arg YAMTRACK_VERSION=latest -t yamtrack-mobile-api ./server`.

## 2. Expose it through Pangolin

The app can't get past Pangolin's SSO login page, so the API needs its own resource with Pangolin
auth **off**. The API still requires your Yamtrack username and password (or token) on every request.

1. In the Pangolin dashboard: **Resources → Add Resource**
   - Name: `Yamtrack API`
   - Subdomain: `yamtrack-api` → `yamtrack-api.ahmed-aio.fyi`
   - Site: the same site/Newt your Yamtrack resource uses
2. **Targets:** `http`, host `yamtrack-api`, port `8001` (Pangolin reaches it over the
   `pangolin_frontend` network, the same way it reaches `yamtrack`).
3. **Authentication:** turn off **Use Platform SSO** and leave password/PIN/email auth off.
   Keep SSL on (the default).
4. Check it from your Mac or phone:

   ```bash
   curl https://yamtrack-api.ahmed-aio.fyi/api/v1/ping
   ```

   If you get `Unauthorized` as plain text, Pangolin auth is still on for that resource.

Your main site `yamtrack.ahmed-aio.fyi` stays behind Pangolin SSO as before.

**Security:** sign-in attempts are rate-limited (10 failures per 15 minutes per IP). App tokens are signed
with your Yamtrack `SECRET` and stop working if you change your password, or if you click **Regenerate
token** in Yamtrack's settings. That button doubles as "sign out all devices".

## 3. Install the app

`Yamtrack.ipa` is unsigned. Sign it with your paid developer account using your usual tool
(Sideloadly, AltStore/SideStore, Xcode, etc.):

- Bundle ID: `com.ahmedrazak.yamtrack` (change it if your tool asks; the app doesn't depend on it).
- No special entitlements are needed. It uses no push, App Groups or iCloud, so signing is trivial.
- Requires iOS 17 or later. Works on iPhone and iPad.

## 4. Sign in

- **API address:** `yamtrack-api.ahmed-aio.fyi` (`https://` and `/api/v1` are added automatically).
  A green "Connected to Yamtrack vX" line confirms the address.
- **Password:** your normal Yamtrack username and password.
- **Token** (if you only log in to Yamtrack through SSO/OIDC): copy the token from
  Yamtrack → *Settings → Integrations* (it's the token in your calendar/webhook URLs).
- **Advanced → extra header** is only needed if you ever put the API behind a proxy that wants a
  custom header.

## 5. New-episode notifications (exactly when episodes air)

### How it works
Yamtrack already stores the **exact air time** of every episode: TVMaze airstamps for TV, AniList
`airingAt` timestamps for anime. The app reads your upcoming releases and schedules **on-device
notifications for that exact second**. iOS delivers them on time even when the app is closed or
the phone is locked. No push server is involved, so nothing can delay them.

I tested this end to end: I planted an episode airing two minutes in the future, and the banner
("Kusuriya no Hitorigoto 3rd Season · Episode 50 is out now") appeared within a second of its air time
while the app was in the background.

### What you need to do
1. Tap **Allow** when the app asks for notifications (or turn them on in iOS Settings → Yamtrack).
2. Keep **Background App Refresh** on: iOS Settings → General → Background App Refresh → Yamtrack.
   This lets the app refresh its schedule without being opened.
3. Optional: in the app, **More → New Episode Alerts**:
   - choose TV / Anime / Movies
   - include "Planning" and "Completed" titles or not (Paused and Dropped never alert)
   - alert at air time or 5–60 minutes before
   - what to do for episodes with only a date and no time (9:00 AM alert, or skip)
   - mute individual shows (bell icon on any show page, or "Mute This Show" on the notification)
   - see every scheduled alert, run **Send Test Notification**, and **Sync Schedule Now**

Each notification has a **Mark as Watched** action, so you can log an episode right from the lock screen.

### Good to know
- The schedule refreshes every time you open the app, after every change you make, and periodically in the
  background. iOS allows 64 pending notifications per app, so the app schedules the next ~3 weeks
  (up to 60 alerts). Simultaneous drops, such as a whole Netflix season, are combined into one alert.
- Yamtrack's server refreshes release dates once a day. If a network moves an episode, use
  **Calendar → filter menu → Refresh Release Dates on Server**.
- If a Focus mode is on, allow Yamtrack in that Focus so alerts break through.

### Backup: server-side push via ntfy (recommended safety net)
Local notifications depend on the app having synced recently. Yamtrack's built-in Apprise notifications
add an independent path that needs no app at all:

1. Install **ntfy** from the App Store.
2. In ntfy, tap **+** and subscribe to a long, unguessable topic on `ntfy.sh`, for example
   `yamtrack-ahmed-7f3k29xq`. Anyone who knows the topic name can read it, so make it random.
3. In Yamtrack (web) → **Settings → Notifications**:
   - Notification URLs: `ntfys://ntfy.sh/yamtrack-ahmed-7f3k29xq`
   - Enable **Release notifications** (and the daily digest if you want it)
   - Click **Test notification** and check that it arrives in ntfy.
4. You can also self-host ntfy behind Pangolin, but that needs iOS "instant delivery"
   configuration. ntfy.sh is the zero-setup option.

Trade-off: Yamtrack checks for new releases **every 10 minutes**, so ntfy alerts arrive up to ~10 minutes
after air time, while the app's local alerts are on time. With both enabled you'll get two alerts per
episode, the exact one first. If that's too much, turn off ntfy, or disable app alerts for one media type.

## 6. App features

- **Up Next:** an "Airing Soon" carousel with live countdowns, Continue Watching with "N new" badges and one-tap
  "watched next episode", and your Planning shelf. Filters and sort options match Yamtrack's home page.
- **Calendar:** releases grouped by day, shown in your local time zone, with a week strip and type filter.
  It can trigger a server refresh of release dates.
- **Search:** TV, movies and anime, plus any other types you enabled in Yamtrack. Choose MAL or AniList for
  anime, see tracked badges, and long-press a result to add it quickly.
- **Library:** every media type, status chips with counts, sorting, grid or list view, and search.
  Long-press to change status.
- **Show / movie / anime pages:** tracking card, score, progress ±, rewatch entries, seasons with progress,
  upcoming episodes, cast, where to watch, related titles and recommendations, links, history, lists,
  metadata refresh, and per-show alert mute.
- **Season pages:** tap to check off episodes. Long-press an episode for "watched up to here", "watch again",
  "watched on a date…", or to remove a specific watch. Also: "Mark all aired" and a season switcher.
- **Episode pages:** air time and countdown, overview, watch history and watch actions, previous/next episode,
  and one-tap links to the season and the show. Upcoming episodes in Up Next, Calendar, show pages and
  notifications open their episode page directly.
- **Editor:** status, half-star scores, progress, start and end dates, notes, delete.
- **Lists** (create, edit, delete, add and remove items), **Statistics** (charts and top rated), and **History**.
- Server messages from Yamtrack (e.g. "Season 2 was marked in progress automatically") appear as toasts.
- Data is cached offline, so screens open instantly and then refresh.

## 7. Building from source (optional)

```bash
brew install xcodegen
cd ios && xcodegen generate && open Yamtrack.xcodeproj
```

The `YamtrackUITests` target holds the end-to-end tests (sign-in, alert delivery, tracking flows). They expect
a local Yamtrack + sidecar on `http://127.0.0.1:8001`.

To rebuild the unsigned IPA:

```bash
cd ios
xcodebuild -project Yamtrack.xcodeproj -scheme Yamtrack -configuration Release -sdk iphoneos \
  -archivePath build/Yamtrack.xcarchive archive CODE_SIGNING_ALLOWED=NO
mkdir -p build/ipa/Payload && cp -R build/Yamtrack.xcarchive/Products/Applications/Yamtrack.app build/ipa/Payload/
(cd build/ipa && zip -qry ../../../Yamtrack.ipa Payload)
```

## API reference (for the curious)

Every route is under `/api/v1/` and needs `Authorization: Bearer <token>`, except `ping` and `auth/login`.

`ping` · `auth/login` · `me` · `messages` · `home` · `library/<type>` · `library/counts` · `search` · `sources` ·
`media/<source>/<type>/<id>` · `media/<source>/tv/<id>/season/<n>` · `track/save|delete|progress|sync` ·
`episodes/watch|unwatch|delete_watch` · `history/<source>/<type>/<id>` · `history/delete` · `calendar` ·
`calendar/reload` · `lists` · `lists/<id>` · `lists/for_item` · `lists/toggle` · `statistics`
