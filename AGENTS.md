# AGENTS.md

Budokan Today: a Cloudflare Worker that shows what's on at Nippon Budokan (日本武道館) today.
Live at https://budokan.hewig.dev.

## Commands

```sh
bun install
bun run dev          # wrangler dev on http://localhost:8787 (--test-scheduled)
bun run dev:lan      # same, reachable from a phone on the LAN
curl localhost:8787/__scheduled   # run the cron refresh locally
bun test             # parser, merge, i18n, health tests (fixtures in test/fixtures/)
bun run typecheck    # tsc --noEmit
bun run deploy <ssh-host>  # manual deploy to the workerd server (normally CI does this)
journalctl -u budokan # live logs, on the production server
```

Run `bun run typecheck && bun test` before finishing any change.

## How it works

- A refresh (every 6h) calls `refresh()` in `src/index.ts`: scrape concerts, merge with the static
  martial-arts list, store one JSON snapshot in KV (`EVENTS`, key `snapshot`).
- `GET /` reads the snapshot and renders HTML server-side (`src/render.ts`). No client framework; the only
  client JS is service-worker registration and the offline banner.
- Each refresh assigns stable event IDs and stores all published records in KV (`event-archive`).
  `GET /events/<id>/` serves one event, including after it leaves the rolling snapshot. Existing snapshots
  migrate on first read. `GET /sitemap-events.xml` lists event pages in all five locales.
- Date-filtered calendar views use `noindex, follow`; calendar links use `nofollow` to avoid
  an unbounded crawl. Home and event canonicals use explicit `?lang=` URLs matching the sitemaps.
  Keep date filters out of sitemaps and head language alternates.
- `GET /api/events` returns public event fields without diagnostics or images. `GET /health` returns aggregate status (503 on errors) for
  uptime monitors.
- Static files (icons, `manifest.webmanifest`, `sw.js`) are in `public/` and served by Workers assets.

## Layout

| Path | Purpose |
|---|---|
| `src/index.ts` | Routes, cron handler, refresh + fallback, locale pick |
| `src/dates.ts` | JST date helpers (`jstNow`, `addDays`, `addMonths`) |
| `src/scrape.ts` | enjoy-live.net and Eventernote fetch/parse (regex over HTML) |
| `src/merge.ts` | Combine source details and sort the schedule |
| `src/events.ts` | Event names, matching, stable identity and archive reconciliation |
| `src/html.ts` | Shared HTML escaping |
| `src/urls.ts` | Canonical site, event paths and localized URLs |
| `src/sitemap.ts` | Dynamic sitemap for archived event pages |
| `src/budo.ts` | Martial-arts schedule, hand-transcribed from the official yearly PDF |
| `src/health.ts` | Staleness / source-failure / expiry checks |
| `src/render.ts` | HTML rendering, CJK line breaking and mini calendar |
| `src/seo.ts` | Canonical URLs, language alternates, share tags and JSON-LD |
| `src/styles.ts` | Page CSS and per-language font stacks |
| `src/icons.ts` | Inline SVG icons (logo, sparkle, pin, globe) |
| `src/i18n.ts` | UI strings for en, ja, zh-Hans, zh-Hant, ko |
| `public/` | Static assets: icons, `manifest.webmanifest`, `sw.js` (network-first pages, cache-first icons), `_headers`, `robots.txt`, `sitemap.xml` |
| `host/workerd/` | Self-hosting under workerd: entry shim (disk-backed KV, static files, refresh route), `workerd.capnp`, systemd units, `deploy.sh`, server-side `install.sh` |
| `.github/workflows/deploy.yml` | CI: typecheck + test on PRs and main; on push to main, runs `deploy.sh` over SSH |

## Data sources

- Concerts: `schedule.enjoy-live.net` (artist + tour name) and `eventernote.com` (times).
 Budokan's official site does not publish concerts.
  - enjoy-live only serves clients in Japan, so the refresh must run from a Japanese IP (see Deployment).
    When it fails, the app carries the last enjoy-live listings forward and shows a "listings may be
    incomplete" notice. Do not work around a block by spoofing a browser or solving a challenge.
- If a source fails, `refresh()` keeps that source's last published records from the previous
  snapshot (falling back to the archive) so a partial outage never deletes concert days.
- Martial arts: `https://www.nipponbudokan.or.jp/shinkoujigyou/gyouji_08` links a yearly PDF. Each April,
  transcribe the new PDF into `src/budo.ts` and bump `BUDO_VALID_UNTIL`. `/health` errors once it expires.
- A source returning 0 events is treated as a failure (layout change). If a parser breaks, reproduce the relevant structure with fictional entries
  in `test/fixtures/`; do not commit downloaded pages, CSRF values, or third-party artwork.
- Keep subrequests per refresh under 50 (Workers free plan); image requests are disabled pending rights clearance.

## Conventions

- TypeScript, no runtime dependencies. Match the existing terse style; comments explain why, not what.
- All dates are JST `YYYY-MM-DD` strings; use `jstNow()` rather than local time.
- Any new UI string must be added to all five locales in `src/i18n.ts` (the `Strings` type enforces it).
- Event names are Japanese: render them with `cjk()` and `lang="ja"` so line breaks and glyphs are right.
- Escape everything interpolated into HTML (`esc()` / `cjk()`).
- Colors are CSS custom properties on `:root` with a dark-mode override; keep both in sync.
- If you change cached assets in `public/`, bump `VERSION` in `public/sw.js`. Icons and `og.png` are served with a 1-year
  immutable `Cache-Control` (`public/_headers`), so a changed image needs a new filename.
- Text must meet WCAG AA contrast (4.5:1) against `--bg` and `--card` in both themes; avoid `opacity` on text.

## Deployment

Production runs under workerd (Cloudflare's open-source Workers runtime) on a server in Japan, behind
Cloudflare, with the same `src/` code. The server, SSH host and proxy setup are not recorded here: ask the user.

- `host/workerd/worker.ts` wraps the app: a disk directory stands in for KV (one file per key), `public/` is
  served with `_headers` rules, and `POST` to host `refresh.internal` runs the refresh.
- workerd listens on `127.0.0.1:8790`; a reverse proxy on the server terminates TLS in front of it.
- `budokan-refresh.timer` runs the refresh every 6h. Logs: `journalctl -u budokan`.
- Deploy with `host/workerd/deploy.sh <ssh-host>`: bundles with Bun locally and pipes a tar of `worker.js`,
  `public/` and the workerd version (pinned to `node_modules`) to `budokan-install` (`host/workerd/install.sh`)
  on the server, which validates it, installs it into `~/budokan` and restarts workerd. It deploys production,
  so only run it when the user asks.
- `deploy.sh --setup <ssh-host>` also installs `workerd.capnp`, the systemd units and `install.sh` as
  `/usr/local/bin/budokan-install`. It needs an admin login with sudo: run it when any of those files change,
  because CI only ships the app bundle.
- CI deploys on push to `main` with `production` environment secrets (the environment only allows `main`):
  `DEPLOY_HOST` (`user@host`), `DEPLOY_SSH_KEY` and `DEPLOY_KNOWN_HOSTS`. On the server that key is
  `restrict`ed with `command="/usr/local/bin/budokan-install"`, so it can only install a bundle. Wrangler is
  only used for local dev; the Cloudflare Worker has no route, cron or `workers.dev` URL.

## Version control

This repo uses [jj](https://jj-vcs.github.io/jj/) colocated with git; remote is
`git@github.com:hewigovens/budokan.git`, main bookmark `main`.

```sh
jj st                       # status
jj describe -m "message"    # describe the working-copy change
jj new                      # start the next change
jj bookmark set main -r @-  # move main to the finished change
jj git push --bookmark main  # runs CI
```

Don't push or deploy without the user asking.
