# Lightning McClean

**A lighter Mac.** A local-first utility with a considered, optimistic identity.
The speed lives in the lightning mark; the interface stays calm. Avoid racing
imagery, speed claims, mascot references, loud effects and alarming cleanup copy.

## Identity

- Name: **Lightning McClean**. Never shorten the public product name to McClean.
- Wordmark: tracked “LIGHTNING” above a tightly set “McClean”, beside the symbol.
- Symbol: a seven-point bolt with a flat crown, stepped waist and extended point.
  Use `ui/Brand.swift` as the geometry source. The SwiftUI mark, menu bar and
  macOS icon renderer share it. Keep the mark upright outside the hero artwork.
- Editable assets: [symbol](../assets/brand/symbol.svg),
  [app icon](../assets/brand/app-icon.svg), [identity board](../assets/brand/identity-board.svg).

## Palette

| Token | Value | Role |
| --- | --- | --- |
| Graphite | `#262820` | Typography, selected navigation, logo |
| Citron | `#DDEB63` | Primary actions and identity accents; graphite text only |
| Porcelain | `#F7F8F2` | App canvas |
| Olive | `#596326` | Readable links, icons and data accents |
| Muted | `#686D60` | Secondary copy |
| Wash | `#EFF1E8` | Inputs and supporting surfaces |
| Rule | `#E3E6DA` | Quiet dividers |

Semantic orange/red remain reserved for warnings and destructive operations.
Never use pale citron for small text on a light surface.

## Interface language

Use native system typography: semibold display headings, medium labels, regular
body copy, tabular numerals for live metrics. Large headings have tight tracking;
small labels get breathing room. Keep all artwork vector-based. Rounded panels,
light surfaces and thin rules provide structure without a wall of cards.

Actions explain the next step: “Start Smart Scan”, “Review selection”, “Choose
Folder”. Nothing is preselected. Avoid guarantees about safety, recovered space
or protection. Keep network and deletion disclosures explicit. Hover/press
feedback is brief and respects Reduce Motion. Keyboard focus remains visible.

## Compatibility

The public bundle is `build/Lightning McClean.app`, with executable
`LightningMcClean`. Release archives use `Lightning-McClean-…`.

The bundle identifier `org.mcclean.desktop`, launch-agent identifiers,
`~/Library/Application Support/McClean`, existing preference keys, rclone account
prefixes and the Rust `mcclean` command intentionally remain stable. Rebranding
must not reset settings or disconnect existing accounts. Existing schedules
still reference the old bundle path: disable them before moving/replacing the
app, then re-enable from its final location. Historical benchmark and audit
reports retain the product name under which they were recorded.
