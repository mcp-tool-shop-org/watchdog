# watchdog: how it works

Mapped at 2027-01-02 from commit 04fcfe0 by Atlas 1.28.0.

## What this is

8 parts, mostly PowerShell (42 files), Astro (3), CSS (2), TypeScript (2) and JavaScript (1). Work enters through 3 doors; the busiest is ci, which reaches 3 parts. It deploys a site to GitHub Pages.

## What changed since 2026-12-29 (b89ca78)

- ci's pull request trigger no longer names `.github/workflows/**`, `atlas/**`, `codecov.yml`, `site/astro.config.mjs`, `site/package-lock.json`, `site/package.json`, `src/**`, `tests/**`, `verify.ps1` and `watchdog.ps1`.
- ci's push trigger now also names `main` and `site/**` and no longer names `site/astro.config.mjs`, `site/package-lock.json` and `site/package.json`.
- ci now also runs site/astro.config.mjs and site/src/.
- And 1 more change to a door.
- 1 file added and 19 changed content, across 4 parts.

## What comes in

1. **ci.** On a pull request; on a push to main touching 8 paths; or by hand. Runs verify.ps1, site/astro.config.mjs and site/src/; checks src/Watchdog/Watchdog.psd1.
2. **Deploy site to GitHub Pages.** On a push to main touching 2 paths; or by hand. On main, it runs site/astro.config.mjs and site/src/.
3. **OpenSSF Scorecard.** On a `branch_protection_rule` event; on a schedule (`41 1 * * 0`), Sunday at 01:41 UTC; or by hand. Runs no file this map can see.

## What happens through ci

1. The workflow runs verify.ps1 in the repository root and site/astro.config.mjs and site/src/ in the site; it checks src/Watchdog/Watchdog.psd1 in src.
2. It uploads coverage to Codecov.

## Who reads the results

ci writes nothing this map can see.

## The other doors

**Deploy site to GitHub Pages** runs site/astro.config.mjs and site/src/ on main, and deploys the site on main.

**OpenSSF Scorecard** runs no file this map can see and uploads a SARIF report to code scanning.

## What breaks what

- **the site** is imported by no other part and sits on the path of 2 doors.

origin and src hold only PowerShell files, which this map does not read, so what uses them cannot be seen.

## What tends to change together

No two source files changed together often enough to name.

Window: 180 days; a pair counts from 3 shared commits, since 0 source files reach 10 revisions; the floor rises to 10 when 25 do.

## What no test touches

origin and src hold only PowerShell files, which this map does not read, so whether a test touches them cannot be seen.

## Written but never read

No place this map can see is written, so none goes unread.

## Helpers that look duplicated

No two parts export a helper that looks alike.

## Generated, never hand-edited

Nothing in this repository writes to a tracked place this map can see.

## Hand-authored

People write .claude/, .github/, docs/, the repository root and site/. Nothing in this repository writes to them.

## Where to start

ci reaches the repository root (1 file), the site (7 files) and src (1 file), but no file it runs leads on into code this map can follow, so there is no path of files to read in order.

## What this map cannot see

- Statistics confidence is low: fewer than 25 source files reach 10 revisions in the window.

Regenerate with `npx --yes @dogfood-lab/atlas map`.
