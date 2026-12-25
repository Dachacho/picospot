# PicoSpot

The **right-hand player** is the visual reference. Take only the subtle translucency from the left. Keep the current track above the fold, the library easy to scan, and the most common controls one click away.

![Two PicoSpot studies. Use the right-hand layout with the numbered song list and orange playhead.](design/Minimal.png)

The [interactive study](design/Minimal.swift) uses sample data. Run `swift -swift-version 6 design/Minimal.swift` from the repository root. The measurements below describe the right-hand panel. The library, setup, settings, light appearance and error states extend that design to the full app.

## Visual rules

- **One surface.** A single hairline divides playback from browsing. No inset player card, boxed search field, tab strip or permanent volume bar. The desktop background in the comparison stays outside the app.
- **One cover.** Show artwork once, next to the current title. Keep library rows text-only. Use the space saved for full song titles.
- **Two independent signals.** Orange shows playback position. A neutral fill shows where Return will act. In the reference, “Nights” is playing while “Intro” is selected. Moving the selection leaves the orange mark in place.
- **Quiet controls.** Use bare SF Symbols with generous hit areas. Keep the pause symbol visually heavier than previous and next. Put secondary controls in Actions.

## Surface and color

Use one AppKit popover material behind a near-opaque neutral tint (`#141414` at 88% alpha in dark mode, `#FAFAF9` at 90% alpha in light mode) with a crisp 1 physical-pixel inner highlight rim (white 9% in dark mode, black 8% in light mode) so the panel reads as smoked glass rather than a flat rectangle. Let the desktop soften the surface slightly. Check contrast over both a bright window and a dark wallpaper. Use solid fills (`100%` alpha) with Reduce Transparency. Let macOS draw the popover arrow, outline and shadow once. The comparison uses a 13 pt corner radius.

Dark values match the study. The proposed light values follow system appearance. All hex values are sRGB.

| Role | Dark | Light |
|---|---|---|
| Translucent surface | `#141414` 88% | `#FAFAF9` 90% |
| Solid surface (Reduce Transparency) | `#141414` | `#FAFAF9` |
| Inner highlight rim | White 9% | Black 8% |
| Title, controls, elapsed ticks, liked heart | `#F5F5F4` | `#191918` |
| Artist, time, secondary actions, unliked heart | `#A9A9AB` | `#58585A` |
| Indices and placeholder | `#969698` | `#68686A` |
| Remaining ticks | `#484849` | `#C8C8C9` |
| Playhead and playing row | `#FF9665` | `#AE4315` |
| Selection | White 8.3% | Black 7% |
| Hover fill | White 4.5% | Black 4% |
| Divider | White 16% | Black 14% |
| Actions surface | `#262627` | `#FFFFFF` |
| Actions border | White 23% | Black 14% |

Use system focus indicators and semantic error colors. Increase Contrast should strengthen borders and secondary text. Keep `#FF9665` / `#AE4315` strictly reserved for playback position and the active playing row. Keep the heart, wordmark and keyboard hints neutral, with unmistakable contrast between unliked (outlined `#A9A9AB` / `#58585A`) and liked (filled `#F5F5F4` / `#191918`).

## Typography

Use system fonts at the sizes below, in points. The lowercase wordmark is the only place the product name reads “picospot”. Use “PicoSpot” in menus, setup and accessibility labels.

| Element | Typeface | Size and weight |
|---|---|---|
| Wordmark | System mono | 13 regular |
| Current title | System | 18 semibold |
| Current artist and action rows | System | 13 regular |
| Search | System | 14 regular |
| Song title and trailing artist | System | 13.2 regular and 11.5 regular |
| Library selector and Actions label | System | 12 medium and 12 regular |
| Time and row numbers | System mono | 11 regular and 10.5 regular |
| Shortcut keycaps | System | 10.5 medium |

## Layout

The content area is **340 × 480 pt**. Coordinates start at the top left, with y increasing downward. Text positions below are optical centers. Use the same 19 pt leading inset throughout. The player and search stay fixed as the list scrolls.

| Element | Geometry in points |
|---|---|
| Header | Center y 23 (tight 46 pt top rhythm). Four bars start at x 19. Wordmark starts at x 40. Actions ends at x 276. Two 17 × 17 keycaps start at x 284 and 304. |
| Cover | x 19, y 56, 52 × 52, radius 4. Use a fine inner edge. |
| Metadata | x 86. Title centered at y 72, artist at y 94. Reserve 192 pt for the title. Heart centered at (310, 81) in a 36 pt target. |
| Timeline | x 19–321, center y 131. Elapsed and total times align to opposite edges at y 152. |
| Transport | Centers at x 123, 170 and 217, y 165. Use 13, 16 and 13 pt symbols in 30 × 32 pt targets. |
| Divider | Full width at y 197. Snap to one physical pixel. |
| Search | Center y 223. Magnifier at x 27, text starts at x 46. Right-align the library name to x 304, chevron at x 316. |
| List | Six 37 pt rows with centers at y 263, 300, 337, 374, 411 and 448. Row fill starts at x 9, width 322, height 35, radius 5. |
| Columns | Index starts at x 19, title at x 47, artist ends at x 320. Cap artist width at 131 and leave 10 between the two text fields. |

Keep metadata on one line per field. Truncate tails before controls or adjacent columns move. Expose full strings to VoiceOver and in tooltips. Use two digits for 01–99 and allow the index column to grow for longer playlists. Preserve the outer frame.

## Playback

Draw 71 ticks, each 1.5 pt wide, spaced 4.3 pt center to center. Standard ticks are 6 pt tall, every fifth tick is 9 pt, and the orange playhead is 15 pt. The marks represent elapsed time. They require no audio analysis.

For a known duration, clamp the elapsed fraction to 0–1 and use `floor(fraction × 70)` for the highlighted tick. During a drag, preview the exact time under the pointer. Send one seek on release using the continuous fraction. Keep the seek target at least 18 pt high and expose it as an adjustable slider.

| State | Presentation |
|---|---|
| Playing | Show pause. Replace the matching track number with four orange bars, 2 pt wide and 6, 14, 10 and 5 pt tall. Match by track URI. |
| Paused | Show play. Keep the position and collapse the bars to 3 pt. |
| Unknown duration | Show an em dash for total time, neutral ticks and disabled seeking. Preserve the last known position when a playback event omits it. |
| Missing artwork | Keep the cover frame with a subdued music note. |
| No track | Show “Not Playing”. Clear artist and artwork, disable unavailable controls and leave browsing active. |

## Search and library

Open to **Playlists** on first use. The reference shows **Liked Songs**. Use a single library menu for these two destinations. “All Songs” is a sample-data shortcut in the study. Typing anywhere in the focused search field searches Spotify across tracks, albums and artists. Replace the library selector with a clear button while a query is present.

| View | Rows and activation |
|---|---|
| Playlists | Playlist name on the left, track count on the right. Return opens the playlist. Omit an unknown count. |
| Playlist detail | First row shows a back chevron and playlist name. Number the tracks from 01. Play a track in its playlist context. |
| Liked Songs | Use the reference layout. Preserve selection and scroll position when more rows arrive. |
| Search | Group results under Tracks, Albums and Artists. Skip empty groups. Use 11 pt secondary headers that keyboard navigation skips. Show artist on Track rows, artist (or “Album”) on Album rows, and “Artist” on Artist rows in the right-aligned muted column so mixed results stay scannable without adding row clutter. Return plays a track or starts the selected album or artist. |

Debounce search by 250 ms, request `limit=10` and ignore stale responses. Clearing the query restores the previous library location. Keep existing rows visible during pagination. Center a short status such as “Searching…”, “No liked songs yet” or “No results for ‘…’” in the list area when empty. Put recoverable errors and a Retry action below search, shrinking only the list.

## Actions and keyboard

Anchor Actions beneath the header at x 77, y 51. Use a 252 pt wide panel with a 13 pt radius, a thin edge and a 40% black scrim in dark mode. Show the current title above 37 pt rows. The study is 200 pt tall. Extend it by one row for **App menu…** in production.

1. **Like song** or **Remove from Liked Songs** acts on the playing track, even when another row is selected.
2. **Shuffle** shows On or Off.
3. **Repeat** cycles through Off, Context and Track. Reflect changes from Soloist.
4. **Volume** uses a continuous slider with a speaker button for mute and restore.
5. **App menu…** opens the existing native menu for menu bar title visibility, Set Soloist API Key…, sign-out and quit. Keep right-click and Control-click on the status item as direct routes.

| Input | Result |
|---|---|
| ⌘⇧Space | Toggle the popover. Focus search on open, or Client ID during setup. |
| ↑ / ↓ | Move the selection in the active list without starting playback. |
| Return | Activate the selected row or command. |
| ⌘K | Toggle Actions. Restore previous focus and selection on dismissal. |
| Esc | Dismiss Actions first, then clear search, go back from playlist detail, then close. Each press performs one step. |
| ← | Go back from playlist detail when search is empty. Preserve cursor editing inside text. |
| Tab / ⇧Tab | Follow native focus order. Switching between the two studies belongs only to the prototype. |

Keep ordinary text entry intact, including spaces. Clicking outside Actions dismisses it without activating a song underneath. Use a faint neutral hover fill and immediate press feedback. Respect Reduce Motion. The design works with static playback bars.

## First launch

Use the same 340 × 480 surface and 19 pt inset. Keep the wordmark at the top. Replace the player and list with a left-aligned setup form.

| Position | Content |
|---|---|
| y 56–124 | **Connect PicoSpot** in 18 pt semibold. Explain that Spotify Premium and a developer app are needed. Include **Open Spotify Dashboard**. |
| y 132–192 | **Redirect URI** with selectable `http://127.0.0.1:8898/login` in 11 pt mono and a Copy button. Show “Copied” after success. |
| y 204–332 | Persistent labels above 32 pt fields for **Client ID** and **Soloist API Key**. Mask the key. Explain that the key enables playback. |
| y 344–398 | Reserve two lines for validation or connection status. Focus the first invalid field. |
| y 412–450 | **Sign in with Spotify** as the default button. Disable repeat submission while authorizing. |

Allow sign-in with a valid Client ID before the key is set. If playback needs a key, show “Add a Soloist API key to play music” with a **Set Key…** action. Update existing messages that refer to a gear icon. Never show credentials in diagnostics or screenshots.

## Acceptance checks

- Compare at actual size in both appearances. Test long titles, missing art, three-digit row numbers and an empty playlist. The heart and transport stay fixed.
- Select a different song while music plays. Verify the neutral highlight, current-track mark and action target independently. Test the full keyboard path with VoiceOver labels and visible focus.
- Keep native AppKit controls, reusable table rows and Carbon hotkeys. Use the existing thumbnail pipeline with a 128 px active cover, 80 px maximum for any row artwork and a 16-entry LRU.
- On close, purge search results and non-active artwork. Stop progress updates when paused or hidden. Use push events for playback state. Keep the performance budgets and regression tests in [AGENTS.md](AGENTS.md).
