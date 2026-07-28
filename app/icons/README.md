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

`probes/extract-slack-icon.swift` does it. The app icon is the pinwheel on a
white plate; the plate is desaturated and the mark is saturated, so saturation
separates them. Alpha is *derived from* saturation rather than hard-thresholded,
which keeps the anti-aliased edge where the mark meets white — a hard threshold
erodes it into stair-steps.

Two traps worth knowing if you touch this:

- `CGContext(data: &array)` is undefined behaviour. The pointer need not stay
  valid, so `makeImage()` can read stale bytes. That produced an icon which
  rendered as noise yet still *looked* fine at a glance, because the garbage
  landed in low alpha. Touch the buffer only inside `withUnsafeMutableBytes`,
  mutate the array afterwards, and hand `CGImage` an owned `Data` copy.
- `NSBitmapImageRep.colorAt` / `setColor` emit a colorspace warning **per
  pixel** — 150MB of log output on a 1024² image. Use raw bytes.

Verify before shipping; a corrupt alpha channel is not obvious by eye:

```
swift probes/verify-icon-alpha.swift   # transparent > 40%, non-black opaque == 0
```

**Monochrome marks only.** These sit in a tinted nav bar and are rendered as
templates, so full-colour logos will flatten to a silhouette. Use each brand's
single-colour / glyph variant.

Xbox needs nothing — `logo.xbox` ships in SF Symbols.
