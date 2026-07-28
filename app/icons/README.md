# Brand icons

Drop vector marks here and they replace the SF Symbol placeholders
automatically. `build.sh` copies this directory into the app bundle and
reports anything still missing.

| File | Section | Source | Present |
|---|---|---|---|
| `claude.svg`  | Agents  | Simple Icons (CC0) | yes |
| `github.svg`  | GitHub  | Simple Icons (CC0) | yes |
| `chrome.svg`  | Browser | Simple Icons (CC0) | yes |
| `slack.png`   | Slack   | extracted from Slack.app | yes — see below |

**Format:** SVG. `NSImage` loads SVG natively on macOS 26 and renders it as a
tintable template, so no conversion step is needed. PDF and PNG also work.

## Slack

Slack's mark was removed from Simple Icons at Slack's own request, so it is not
sourced from a mirror. Instead it is extracted from the copy of Slack.app
already installed on this machine — software the user is licensed to run.

`probes/extract-slack-icon.swift` does it: the app icon is the pinwheel on a
white plate, and the plate is desaturated while the mark is saturated, so
thresholding on saturation separates them cleanly. Everything below saturation
0.18 becomes transparent, the rest is flattened to black, then cropped square
and scaled to 256px. Result is a tintable template like the other marks.

Rerun it if Slack changes their icon:

```
swift probes/extract-slack-icon.swift
```

**Monochrome marks only.** These sit in a tinted nav bar and are rendered as
templates, so full-colour logos will flatten to a silhouette. Use each brand's
single-colour / glyph variant.

Xbox needs nothing — `logo.xbox` ships in SF Symbols.
