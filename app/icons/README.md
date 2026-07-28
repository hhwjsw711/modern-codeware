# Brand icons

Drop vector marks here and they replace the SF Symbol placeholders
automatically. `build.sh` copies this directory into the app bundle and
reports anything still missing.

| File | Section | Source | Present |
|---|---|---|---|
| `claude.svg`  | Agents  | Simple Icons (CC0) | yes |
| `github.svg`  | GitHub  | Simple Icons (CC0) | yes |
| `chrome.svg`  | Browser | Simple Icons (CC0) | yes |
| `slack.svg`   | Slack   | **slack.com/media-kit** | no — see below |

**Format:** SVG. `NSImage` loads SVG natively on macOS 26 and renders it as a
tintable template, so no conversion step is needed. PDF and PNG also work.

## Slack

Slack is deliberately absent. Their mark was removed from Simple Icons at
Slack's own request under their trademark policy, so routing around that from
another mirror would be ignoring an explicit ask. Take the glyph from
[slack.com/media-kit](https://slack.com/media-kit), where the licence terms are
stated, and drop it in as `slack.svg` — it will pick up automatically. Until
then the Slack tab uses an SF Symbol.

**Monochrome marks only.** These sit in a tinted nav bar and are rendered as
templates, so full-colour logos will flatten to a silhouette. Use each brand's
single-colour / glyph variant.

Xbox needs nothing — `logo.xbox` ships in SF Symbols.
