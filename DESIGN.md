# PicoSpot

Search sits at the top. The library scrolls in the middle. The player stays within reach at the bottom, even while you browse an artist or type a new query.

![Warm and cool cover accents in dark mode and a deeper warm accent in light mode](design/PicoSpot.png)

These are 2× renders of the app’s views with sample data and illustrative covers. The backdrop and shadow are for presentation. macOS supplies the popover frame, arrow and shadow.

## What gets attention

**Selection and playback are independent.** In all three examples, Return plays “Intro”. The heart, artist link and transport belong to the track in the player. A neutral rounded highlight follows the keyboard. The current title and four bars share the cover’s accent. Pausing collapses the bars and preserves the color and position.

**Every row has a stable reading order.** Covers, names and secondary text share a left edge within their columns. Durations line up on the right. A chevron indicates that an item opens a detail view. A small circular portrait distinguishes an artist from a release. When artwork is missing, a subdued symbol occupies the same frame.

**The current cover sets the accent.** The saved heart, elapsed ticks, active shuffle and repeat symbols and their dots match the playing row. A faint radial wash fades out from the cover inside the player. The play button, playhead, keyboard selection and other rows stay neutral.

## Layout

The content area is **340 × 480 pt**. Measurements below start at the top left.

| Region | Geometry | Behavior |
| --- | --- | --- |
| Search | y 0–52, 16 pt outer inset | A plain text field and a library menu. Typing replaces the menu with Clear and expands the field. |
| List | y 59–347, six 48 pt rows | 32 pt covers at x 16. A selected row has an 8 pt side inset and an 8 pt corner radius. Group headings are 26 pt. A back row is 32 pt. |
| Now Playing | y 354–442 | 40 pt cover. Truncating title and artist. Like, previous, play or pause, and next stay in fixed positions. |
| Timeline | x 57–283, centered at y 423 | Elapsed and total times flank 71 progress marks. The 20 pt hit area tracks a continuous fraction. |
| Footer | y 442–480 | Shuffle, repeat and Spotify Connect on the left. Play or Open and Actions on the right. The primary action disappears with no selection. |
| Actions | x 77, y 161, 252 × 274 pt | Opens above the footer and dims the underlying interface. Clicking the scrim only dismisses the panel. |

A recoverable error sits beneath search and reduces the list height. The search bar, player and footer stay fixed. Empty states occupy the list area. Long names truncate at the tail and retain their full text in tooltips and accessibility labels.

## Type and color

Use the system typeface. Search is 14.5 pt regular. Track names are 13.25 pt regular, rising to medium for the active track. Supporting text is 11.5 pt. The dock uses a 14 pt semibold title and a 12 pt artist. Time and duration use 10.5 pt system mono. Keep SF Symbols inside 30–32 pt transport targets.

| Role | Dark | Light |
| --- | --- | --- |
| Material tint | `#121212` at 94% | `#F8F8FA` at 95% |
| Surface highlight | `#FFFFFF` at 3% | `#FFFFFF` at 56% |
| Main text and play button | `#F1F1F4` | `#1B1B20` |
| Artist and controls | `#A5A5AF` | `#61616B` |
| Duration and placeholder | `#94949F` | `#696974` |
| Cover accent | Bright pastel, relative luminance ≥ 0.38 | Deep saturated hue, relative luminance ≤ 0.11 |
| Braun Amber fallback | `#FF945E` | `#C2410C` |
| Focused row | White at 7.5% | Black at 7% |
| Actions | `#232323` | `#FFFFFF` |

When the 128 px player thumbnail arrives, draw it once into a temporary 8 × 8 sRGB buffer (256 bytes). Ignore transparent, near-black, near-white and low-saturation samples. Rank the remaining pixels by saturation weighted toward midtones. Keep the winning hue and tune saturation and brightness separately for dark and light appearances. The resulting dynamic color adapts when macOS changes appearance without sampling again.

Setup, stopped playback, missing art and grayscale covers use Braun Amber with no colored wash. The app icon uses the same amber on obsidian. Reset to amber as soon as a track changes. Only the player samples artwork. Rows reuse the shared accent and never sample their own thumbnails.

The surface uses AppKit popover material with a fine inner edge. Reduce Transparency makes the base opaque. Increase Contrast strengthens text and edges. The playback indicator is static. Shuffle and repeat gain a dot as well as color when active.

## Setup, search and actions

![First launch, grouped search results and the Actions panel in the native app](design/PicoSpot-States.png)

Setup keeps the redirect URI selectable and provides a copy button. The Client ID is required to sign in. A masked Soloist API key can be supplied later to enable playback. Keep the error area above the sign-in button so validation never moves the form.

The library opens to Home on first use (Jump Back In with Liked Songs and recently played playlists, followed by Recent Albums). Playlists, Liked Songs, Liked Albums, Up Next and Recently Played share the same row layout. Search waits 250 ms, requests a limit of 10, and groups results under Top Result, Songs, Artists, Albums and Playlists. Empty groups disappear. Clearing search restores the previous library location.

Actions controls the current track and player. It includes like or unlike, shuffle, repeat, volume and mute, device selection, and the app menu. The speaker in the footer opens the device menu on demand. Right-click a result for actions specific to that item.

| Input | Result |
| --- | --- |
| ⌘⇧Space | Toggle the popover and focus search or setup. |
| ⌘F, ⌘1–6 | Focus search or switch library destinations in menu order. |
| ↑ / ↓, Return | Move among selectable rows and activate the selection. |
| ⌘K | Toggle Actions. The previous focus and selection return on dismissal. |
| Space, ⌘. | Toggle playback. Space inserts a space when editing an existing query. |
| ⌘[, ⌘], ⌘L | Previous track, next track, toggle like. |
| ← / → | Adjust volume on the Volume command. Outside Actions, ← backs out of a detail when search is empty. |
| Esc | Dismiss Actions, clear search, leave detail, then close. Each press performs one step. |

## Implementation checks

- The scrubber previews while dragging and commits once on release. Unknown duration disables seeking and shows an em dash. A playback event without a position preserves the current time.
- Only visible rows request thumbnails. Limit decoding to 80 px per row and 128 px for the player, using the shared 16-entry cache. Cancel cell work on reuse. Closing clears search and releases row artwork.
- The only progress timer runs while the player is visible and playing. Engine state arrives through push events. See [AGENTS.md](AGENTS.md) for the performance budgets and test commands.

## Design references

[Raycast’s list](https://developers.raycast.com/api-reference/user-interface/list) and [Action Panel](https://developers.raycast.com/api-reference/user-interface/action-panel) informed the search menu and keyboard actions. [Linear’s interface refresh](https://linear.app/now/behind-the-latest-design-refresh) informed the quieter controls and dividers. [OpenCode’s theme editor](https://opencode.ai/theme) informed the separation between neutral surfaces, muted text and accent color.
