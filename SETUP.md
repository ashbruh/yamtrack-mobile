# Yamtrack for iOS: Setup Guide

| Piece | What it is |
|---|---|
| **`ghcr.io/ashbruh/yamtrack`** | Yamtrack itself, from the [ashbruh/Yamtrack](https://github.com/ashbruh/Yamtrack) fork: upstream `dev` with Yamtrack's **official REST API**, plus a few mobile extras. Replaces the official image. |
| `Yamtrack-x.y.z.ipa` | The iOS app, **unsigned**. Install it from the SideStore/AltStore/FlareStore source, or from **Releases**. |
| `ios/` | App source code (SwiftUI, iOS 17+). `project.yml` regenerates the Xcode project. |
| `server/` | *Legacy.* The old API sidecar for app 1.0–1.1. Not used from 1.2 on. |

## How it fits together

```
iPhone app ──HTTPS──► yamtrack.ahmed-aio.fyi/api/... ──► Pangolin (bypass rule for /api/*) ──┐
                                                                                             ▼
Browser ─────HTTPS──► yamtrack.ahmed-aio.fyi ──────────► Pangolin (SSO) ──────────► yamtrack container
```

Yamtrack's developer is building an official REST API (`/api/v1/`). It's merged into the `dev` branch
but not into a release yet. The fork follows `dev` and adds a handful of extra endpoints under
`/api/ext/v1/` (username/password sign-in, an Up Next feed, season episode lists with exact air times,
and the ID lookup + scrobble endpoints for Nuvio), without editing any upstream file. A daily
GitHub Action merges upstream `dev`, runs the tests and republishes the image.

The app talks to the official API wherever it can and only uses the extras for what it lacks.

---

## 1. Switch your server to the fork

> **Back up first.** `dev` contains database migrations that aren't in any release yet. After the
> fork's image has migrated your database, the official `v0.26.x` images can't use it anymore.
> Upgrading to the next official release later is fine.
>
> ```bash
> docker compose stop yamtrack && cp -a db db-backup-v0.26 && docker compose start yamtrack
> ```

Then point the `yamtrack` service at the fork's image and remove the `yamtrack-api` sidecar if you had it:

```yaml
services:
  yamtrack:
    container_name: yamtrack
    image: ghcr.io/ashbruh/yamtrack:latest      # was ghcr.io/fuzzygrim/yamtrack
    restart: unless-stopped
    depends_on: [redis]
    environment:
      TZ: Asia/Dubai
      SECRET: your-existing-secret
      REDIS_URL: redis://yamtrack-redis:6379
      URLS: https://yamtrack.example.com
      API_ENABLED: "True"     # upstream is adding an API switch that defaults to off
      # ...your other variables (TMDB_API, ANILIST_ID, ...)
    volumes:
      - ./db:/yamtrack/db
```

```bash
docker compose pull && docker compose up -d
curl https://yamtrack.example.com/api/ext/v1/info
```

The last command should print `{"service":"yamtrack-ext", ...}` once Pangolin is set up (next step).

Image tags: `:latest` (newest build) and `:dev-<commit>` (pinned). Both are amd64 + arm64.

## 2. Let the app through Pangolin

The app can't get past Pangolin's SSO login page, so `/api/` needs to skip it. The API still
requires your Yamtrack credentials (your user token) on every request.

1. Pangolin dashboard → **Resources** → your Yamtrack resource → **Rules**.
2. Enable rules and add: **Path** `/api/*` → **Bypass Auth** (or *Pass*). Leave everything else as it is.
3. If you made a separate `yamtrack-api` resource for the old sidecar, delete it.

Check it from your phone or Mac: `https://yamtrack.example.com/api/ext/v1/info` should return JSON.
If you get Pangolin's login page instead, the rule isn't matching.

## 3. Install the app

`Yamtrack.ipa` is unsigned. Sign it with your paid developer account using your usual tool
(Sideloadly, AltStore/SideStore, Xcode, etc.):

- Bundle ID: `com.ahmedrazak.yamtrack` (change it if your tool asks; the app doesn't depend on it).
- No special entitlements are needed. It uses no push, App Groups or iCloud, so signing is trivial.
- Requires iOS 17 or later. Works on iPhone and iPad.

## 4. Sign in

- **Address:** your normal Yamtrack address, e.g. `yamtrack.ahmed-aio.fyi`. A green
  "Connected to Yamtrack ..." line confirms it.
- **Password:** your normal Yamtrack username and password. The app exchanges them for your
  Yamtrack API token, which is all it stores.
- **Token** (if you log in to Yamtrack only through SSO/OIDC): copy the token from
  Yamtrack → *Settings → Integrations* (it's the token in your calendar/webhook URLs).
- Regenerating that token in Yamtrack signs the app out everywhere.

Coming from app 1.0/1.1 (the sidecar)? 1.2 will ask you to sign in again: use your main Yamtrack
address instead of `yamtrack-api.…`.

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
  anime, and long-press a result to add it quickly.
- **Library:** every media type, status chips with counts, sorting, grid or list view, and search.
  Long-press to change status.
- **Show / movie / anime pages:** tracking card, score, progress ±, rewatch entries, seasons with their status,
  upcoming episodes, related titles and recommendations, links, history, lists,
  metadata refresh, and per-show alert mute.
- **Season pages:** tap to check off episodes. Long-press an episode for "watched up to here", "watch again",
  "watched on a date…", or to remove a specific watch. Also: "Mark all aired" and a season switcher.
- **Episode pages:** air time and countdown, overview, watch history and watch actions, previous/next episode,
  and one-tap links to the season and the show. Upcoming episodes in Up Next, Calendar, show pages and
  notifications open their episode page directly.
- **Editor:** status, half-star scores, progress, start and end dates, notes, delete.
- **Lists** (create, edit, delete, add and remove items), **Statistics** (charts and top rated), and **History**.
- Data is cached offline, so screens open instantly and then refresh.

## 7. Building from source (optional)

```bash
brew install xcodegen
cd ios && xcodegen generate && open Yamtrack.xcodeproj
```

The `YamtrackUITests` target holds the end-to-end tests (sign-in, alert delivery, tracking flows). They expect
a local copy of the ashbruh/Yamtrack server on `http://127.0.0.1:8001`
(override with the `YT_SERVER` environment variable).

To rebuild the unsigned IPA:

```bash
cd ios
xcodebuild -project Yamtrack.xcodeproj -scheme Yamtrack -configuration Release -sdk iphoneos \
  -archivePath build/Yamtrack.xcarchive archive CODE_SIGNING_ALLOWED=NO
mkdir -p build/ipa/Payload && cp -R build/Yamtrack.xcarchive/Products/Applications/Yamtrack.app build/ipa/Payload/
(cd build/ipa && zip -qry ../../../Yamtrack.ipa Payload)
```

## API reference (for the curious)

The app uses Yamtrack's official API (`/api/v1/`, schema at `/api/v1/schema/` when
`SPECTACULAR_ENABLE_SERVE` is on) and these fork extras (`/api/ext/v1/`), documented in
[the fork's FORK.md](https://github.com/ashbruh/Yamtrack/blob/mobile/FORK.md):

`info` · `auth/token` · `up_next` · `seasons/<source>/<id>/<season>` · `resolve` · `scrobble`
