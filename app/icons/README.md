# Brand icons

Drop vector marks here and they replace the SF Symbol placeholders
automatically. `build.sh` copies this directory into the app bundle and
reports anything still missing.

| File | Section | Official source |
|---|---|---|
| `claude.pdf`  | Agents  | anthropic.com brand resources |
| `slack.pdf`   | Slack   | slack.com/media-kit |
| `github.pdf`  | GitHub  | github.com/logos |
| `chrome.pdf`  | Browser | Google brand permissions |

**Format:** PDF preferred — vector, and `NSImage` renders it as a tintable
template so it picks up the active/inactive foreground style. PNG at @2x works
but will not scale cleanly on a TV.

**Monochrome marks only.** These sit in a tinted nav bar and are rendered as
templates, so full-colour logos will flatten to a silhouette. Use each brand's
single-colour / glyph variant.

Xbox needs nothing — `logo.xbox` ships in SF Symbols.
