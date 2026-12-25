# Changelog

All notable changes are recorded here. The format follows [Keep a Changelog](https://keepachangelog.com/en/2.0.0/), and the project follows [Semantic Versioning](https://semver.org/). Until 1.0.0, a minor release may include breaking changes.

## [0.6.0] - 2026-12-24

### Changed

- terraform-aws-status-page v0.18.0 and terraform-aws-keel v0.15.0, to cut the CloudWatch bill.
- The probe publishes `SiteUp` only. Nothing read `LatencyMs`, which stops.
- The VPC origin's scheduled repoint runs every 5 minutes, not every minute. A repoint that the instance-running run misses or defers waits up to 5 minutes.

Upgrade: apply. No input changes. The plan destroys the `<name>-availability` dashboard and adds the AMI updater's `/<name>/ami-updater/refresh-reason` parameter and its permission.

## [0.5.0] - 2026-12-17

### Added

- With `theme_css`, the homeserver's account and sign-in pages, which Element X's "Manage device" and Element's device settings open, take the theme, the font and the dark scheme, and the session list becomes cards on a phone. The build writes the stylesheet to `/_tuwunel/oidc/account.css` and the distribution serves it in place of the homeserver's.

## [0.4.0] - 2026-12-17

### Changed

- Phones open Element Web instead of Element's mobile guide, with the suite bar and sign-in as on a desktop. The build fails when an Element release no longer reads the flag that allows it.
- Add to Home Screen is named `title`, and the web manifest no longer advertises Element's own apps.

## [0.3.2] - 2026-12-16

### Fixed

- On a phone, Chat opens Element's mobile guide instead of an Access Denied page. Every directory path of the web client serves its `index.html`.

## [0.3.1] - 2026-12-11

### Fixed

- The account button shares the switcher's row instead of sitting half a pixel lower.

## [0.3.0] - 2026-12-11

### Changed

- The account button sits where Docs and Mail put theirs, shows two initials, and its menu hangs from the bar at the kit's offsets and width.
- The wordmark is not letter-spaced, as in the other apps.
- Element's outlines and separators take the brand's `--border` instead of its own greys.
- The tab icon is the brand's SVG instead of Element's PNGs.
- The Threads button keeps `--space-3` from the bottom of the screen.

## [0.2.0] - 2026-12-11

### Added

- The suite bar has the app switcher, and Element's account button sits at the top right as the bar's avatar, as in Docs and Mail. Signing out of Chat returns to the suite's sign-out.
- `tests/chrome` signs in to a real tuwunel in Docker (`tests/chrome/homeserver.sh`).

### Changed

- The default room is named "Everyone", and every tick sets its name. The service account that created it takes the suite's name.
- Element's accent surfaces, such as the home page tiles, take the brand's `--on-accent` text colour instead of white. A release with none to fix fails the build.
- Element's settings button at the bottom left is hidden, and the page behind "connected in another tab" is the brand's flat canvas.
- New accounts no longer get tuwunel's 💕 display name suffix. Existing accounts keep theirs until their owners rename themselves.

### Removed

- The static `.navlink` bar.

## [0.1.0] - 2026-12-11

### Added

- First release: tuwunel and a branded Element Web on one Spot instance behind CloudFront, with sign-in through a Cognito user pool.
- A reconcile timer that keeps accounts in step with Cognito: it deactivates people who are gone or disabled and sets admin from a Cognito group.
- An optional suite bar, `suite`, for Element Web.
