# macOS 27 menu bar behavior

What Frost's authors measured on macOS 27. Code and `AGENTS.md` refer to sections by name. `frost-test-27` was their
virtual machine.

Their measurements of macOS 26 are no longer here. Comments in the code for macOS 26 still name sections of them, such as
"Task 11" and "Multiple displays", until that code goes too. To read them: `git show 951f3fb:docs/macos-behavior.md`.

## macOS 27

macOS 27 rebuilt the menu bar into one system process, so the macOS 26 backend (per-item windows, wide separators,
`0x33`-routed ⌘-drags) does not work there. Frost supports it through a second backend (`MenuBarBackend.accessibility`)
that reads the bar through Accessibility. Everything below was measured in the VM `frost-test-27` (macOS 27.0, build
26A428).

The first block is from 2026-10-07 with FakeItems A + B, spike programs and Frost 0.3.3 / 0.3.4, while Frost was still
notice-only: it records what the *macOS 26* mechanism did there. The block after it is from 2026-10-10, measured with
the implemented backend (Frost from `c3e339c` plus the accessibility backend), and supersedes it wherever they differ.

| | macOS 26 | macOS 27 |
| --- | --- | --- |
| Who draws the items | one layer-25 window per status item and display (owner Control Center) | the whole bar is drawn by one system process (`com.apple.MenuBarAgent`); there are no per-item windows in `CGWindowList` or ScreenCaptureKit, so Frost finds no icons ("Can't Read Menu Bar Icons") and can't capture one |
| Accessibility | `kAXExtrasMenuBarAttribute` children, matched to windows by midX | the same children, with frames in bar order (Control Center's own items now belong to MenuBarAgent); the only per-item geometry left |
| A wide separator | `length = 10_000` → a 5016 pt window that pushes the items on its left off screen | up to about 450 pt it pushes items left as before; from about 500 pt the item is **dropped from the bar** (its AX frame lies below the screen, 5002 pt wide) and nothing is pushed out. When it shrinks back it can return at another slot, and the items around it come back reordered: a separator that grows and shrinks scrambles the user's layout |
| Too many icons | they run under the notch / off screen | macOS shows its own overflow chevron (`«`) left of the icons; a click shows the ones that don’t fit in the bar, over the app menus |
| Moves | a ⌘-drag whose mouse-down lands on Frost's icon, routed to the target by event field `0x33` | a ⌘ mouse-down / mouse-up routed by `0x33` moves nothing; only a real ⌘-drag with drag events starting on the item itself moves it (MenuBarAgent shows a layer-102 drag image), which for third-party items would mean pressing on them (`AGENTS.md`, rule 3) |
| Saved positions | `NSStatusItem Preferred Position` decides where a new item appears | the seeds don't place it (a fresh snowflake with seed 0 didn't land next to Control Center) |
| Fonts and metrics | | taller: the onboarding window's fixed 520×560 frame cut off its footer buttons (it is sized to its content since 0.3.5) |

What Frost 0.3.5 does there, checked in the same VM: a fresh install shows only the snowflake and no onboarding; an
upgrade over 0.3.4 (whose separators had been dropped from the bar) leaves every icon in the order it has with Frost
quit, plus the snowflake; the snowflake's menu, Settings → About / Layout / Behavior show the notice; Check for
Updates… works; no crash.

### The initial accessibility backend (0.4.0, 2026-10-10)

Measured in the same guest with FakeItems and FakeItems Demo (about 15 third-party icons) and a 1728 pt display, one
notched-less screen. The raw logs of this round are private.
Where a number is a single observation it says so — none of this is a universal rule.

| | What was measured | Consequence in the code |
| --- | --- | --- |
| Item discovery | `kAXExtrasMenuBarAttribute` gives every item's identity (identifier / description / help) and its frame, for other apps and for Frost's own items. There is no window list to cross-check against | `AXMenuBarInventory` builds `MenuBarItem`s from AX alone; each gets a window ID synthesized from its identity (FNV-1a over bundle ID + identity key + pid), so the sections, editor, Frost Bar and captures above it work unchanged |
| Frost's own items | They keep real `NSStatusItem` windows, so their frames come from AppKit. A new item takes the **first free slot of the trailing area**, and a later one goes to its right — the opposite of macOS 26, where creation order decides the slot from the right | `SectionController` creates Always Hidden, then Hidden, then the icon on 27, and `OwnItemDrag` ⌘-drags the snowflake to the left of the system's items on first run |
| Divider width | A divider's requested width is honoured up to just under half the display. With 15 fixture icons: 300 pt made 5 leave the bar, 600 pt 7, 800 pt 10; at 860, 1200 and 1600 pt the width was **ignored** and nothing changed | `BoundedDivider.collapseWidth` = `min(832, displayWidth / 2 − 32)`, and the UI never claims a specific icon is hidden |
| Collapse / expand | The three states hold: both dividers wide hides the most, only the Hidden divider narrow hides fewer, both narrow hides nothing (1, 5 and 15 of 15 fixture icons drawn, checked on screenshots) | `SectionController.applySectionLengths` uses the same collapsed / expanded / expandedAll states as 26 |
| A wide divider is visible | It must be **on screen** to take space, and it is invisible, so the space it takes shows as a hole in the bar. Measured: with the pair at the left end of the trailing area the icons the bar still draws sit together on the **right**, next to the snowflake; with them in the middle the hole lands between the icons and the snowflake | `SectionController.placeOwnItems` puts both dividers at the left end of the trailing area |
| Frost's own dividers are not hittable | A hit test (`AXUIElementCopyElementAtPosition`) at a divider's own reported frame — measured while the sections are collapsed — returned **another app's** icon (its window is 834 pt wide and icons are drawn over that space), while the same test at the snowflake returns Frost. So a synthesized ⌘ mouse-down at a divider's frame would press a neighbour | `SectionController.dragOwnItem` requires the system to report a Frost element at the point; the snowflake is placed, the dividers are left where the system put them |
| Moving an item | A ⌘-drag that starts **on the item itself** (mouse-moved, ⌘ mouse-down, one lift drag, interpolated drags, mouse-up) moves it; the order read back from AX confirms it. The 26 route (mouse-down on Frost's icon, routed by `0x33`) moves nothing | `ItemMover.Mechanism.directOnTarget`, used only for a move the user asked for, inside `ItemMover.transaction`, with the pointer concealed (rule 3 in `AGENTS.md`) |
| Where a dropped icon lands | The drag lands slightly left of where the mouse-up was posted (the icons on that side slide over while the item is lifted), and an icon dropped into an *empty* band is resolved against one of Frost's own dividers, which is an invisible 8 pt line while editing | The drop is verified by the order the bar reports (never by a delay); for a divider destination the check is "the icon is on the divider's hidden side" rather than "immediately beside it" |
| Which icons the bar draws | **Not observable.** A pushed-out icon keeps reporting the frame it had before it left, and at the same time the frames of the icons that *are* drawn are not where they are drawn. Apple's `NSStatusItem` `occlusionState` no longer reports whether an item is visible either (FB23349447, open), and its release notes describe items whose "position, visibility may change in a way that is transparent/undetectable to the app" | Nothing derives the sections from geometry. They are what the user arranged (`ItemMemoryStore`), an unknown icon counts as Visible, the layout editor's footer says so, and the Frost Bar lists the icons without claiming any of them is hidden |
| `NSStatusItem Preferred Position` | Does not place an item (measured before support; unchanged) | 27 does not write the 26 seeds and uses its own autosave names (`Frost27.HiddenDivider`, `Frost27.AlwaysHiddenDivider`) so no 26 position is inherited |
| Capturing icons | No per-item window is shareable: `SCShareableContent` lists **no** `MenuBarAgent` window at all (so neither a per-item nor a whole-bar window filter can be built), and `CGWindowListCreateImage` is gone. A **display** capture of the bar row works and is **opaque** (3456×60 px at 2×, zero translucent pixels: the wallpaper shows through the bar). The bar is a blurred material, so inside a 32 pt wide crop the background varies by at most one level per channel while a glyph deviates by up to ~190 | `ItemImageCapturer` on the accessibility backend captures the strip and lifts each glyph out (`StripGlyphExtraction`: per-column background interpolated between the crop's top and bottom margins, subtracted, deviation → alpha). Measured on a 17-item bar: 17 of 17 items extracted, coverage 5–15 % per item, and the lifted glyphs are clean (checked on a contact sheet). Screen Recording is therefore offered on 27 as well — it is what makes real icons possible there |

Still unmeasured on 27: notched hardware, more than one display, captures of the menu bar strip for real icon images,
the freeze-frame path, per-icon verification of the hidden set with Screen Recording, and a durable return journal for
a move interrupted by a crash.

### Paired boundaries and click forwarding correction (2026-10-10)

The initial implementation above placed single dividers at the far left and pressed items in place through AX.
That did not maintain the requested Hidden boundary, listed Visible icons in the Frost Bar, and left the pointer on
its old panel tile. The following supersedes those implementation consequences, preserving the earlier measurements.

In an ordinary Developer ID-signed Frost on the SIP-on guest, on one unnotched 1728 pt display, seven neutral demo
items were individually moved into Hidden through the real Layout editor. Two bounded dividers per boundary, each
capped at 600 pt, collapsed those seven items; their absence was checked in the VNC framebuffer as well as retaining
negative AX samples. The snowflake and system controls remained drawn. The Frost Bar showed only the configured
seven items. This is a measured layout, not a guarantee for every display width or overflowing bar.

Own dividers are kept 8 pt wide while revealed. Applying the macOS 26 1 pt constraint trick, including from a window
resize callback, made AppKit and AX disagree and caused own-divider hit validation to reject placement. With consistent
narrow geometry, positive Frost hit tests and observed own-item placement aligned the pairs with the arranged sections.

A complete hidden-item forward then passed: reveal and reacquire the exact target and neighbours, persist its return,
move right of the snowflake, collapse the other six, and open the native menu with a plain HID click. The measured
pointer was at the moved icon's centre. After Esc, it remained out while the pointer lingered; moving away triggered
a second reveal, exact original-neighbour return and pending-record clear. The final framebuffer restored the hidden
baseline. AX frames of overflowed items changed apparent order, so the panel retains the last revealed order.

A second arrangement kept one item Visible, five Hidden and one Always Hidden. The collapsed framebuffer retained
only the Visible control. A plain snowflake click listed five configured Hidden tiles; Option-click also listed the
Always Hidden tile after including currently held modifiers in the redelivered 27 status-item action. Its primary
forward, pointer linger and return passed too. An early post-return AX hit was retained separately; later negative
hits and the framebuffer corroborated collapse. Neither that early sample nor a timer certifies hidden completion.

The relayout is visible; no freeze-frame quietness is claimed. Only primary clicks were qualified in this correction.
Right-click and Control-click forwarding were added afterwards on the same path and measured on 2026-10-21 (FakeItems'
`FIDual`): both arrive as a right click and open the item's secondary menu at the moved icon, then linger and return
as a plain click does. **Option does not survive**: an ⌥-click posted with `.maskAlternate`, and also with the Option
key held down for real around it (`flagsChanged` key-down / key-up on the HID tap), reached the app as
`option=false`: the bar redelivers the click without modifier flags, as it does for the snowflake's own action. So an
⌥-click is forwarded as the plain click the app would receive anyway (`ForwardedClick.deliverable(on:)`), and no
synthetic key is posted.
The return record keeps the existing UserDefaults format, with launch recovery and clear after observed placement;
this is not a durable power-loss journal. Notched hardware and multiple displays remain unqualified on this backend.

### Forwarding latency correction (2026-10-10)

On the same SIP-on guest and seven-item Hidden arrangement, a before/after comparison reduced the visible expansion
from 1.08–1.12 s per leg to 0.76–0.92 s across two final forwards. The click-forward trace fell from 1.386 s to
0.977–0.997 s. These are observations under 25 fps VNC recording load, not latency guarantees or evidence of an
invisible relayout. Both final forwards opened the native menu with the pointer on its moved icon, then restored the
original revealed order, cleared the pending return and restored the hidden framebuffer baseline.

The 27 path now snapshots own-control frames before changing divider lengths and uses the existing change-plus-stable
detector instead of the general settle wait's minimum delay. That wait is pacing only; exact target hit tests and
observed destination order remain required. Post-drag verification reads immediately and retains all ten observations
with 150 ms between unsuccessful reads. The twenty travel events are spaced 10 ms apart instead of 15 ms; the down
and pre-release waits are unchanged. The macOS 26 event and settle paths are unchanged.

### Relaunched icons (2026-10-21)

Measured in `frost-test-27` (macOS 27.0, one unnotched display) with FakeItems, three of its icons arranged as Hidden,
Hidden and Always Hidden: quitting and relaunching FakeItems while Frost ran put every icon back in **its previous
slot** (the system restored them; the collapsed framebuffer was unchanged). Frost's check revealed the bar once
(`checking 3 arranged item(s) that appeared`) and moved nothing. The move path was exercised by making the memory
disagree with the bar (one remembered section edited while Frost was quit): at launch the icon was ⌘-dragged to
Visible (left of the snowflake) and, in a second run, back into Hidden after the band's last icon, each verified by
the order the bar reports, before the divider placement lines, with the dividers left in place. Where a relaunched
icon lands when macOS doesn't restore its slot was not observed, so the code still reads the bar instead of predicting
it:

- The check reveals the bar (`revealingForMove`) and classifies each icon by its order relative to Frost's own items,
  the same order `ItemMover.isSatisfiedOn27` verifies moves with. If the own items are not in the order Frost places
  them, nothing is decided. An overflowed icon may still report a stale frame while revealed; a move is only posted
  after a positive hit at the icon's centre (`ItemMover.moveDirect`), so a wrong band never drags a neighbour.
- A populated band is joined after its last icon (as the layout editor appends), an empty one against its divider,
  Visible immediately left of the snowflake.
- The launch check runs before the divider pairs are aligned, and the Hidden pair's alignment ignores icons left of the
  Always Hidden pair: aligning against a far-left icon counted as Visible would put the Hidden divider at the far left.

Checks: `manual-test-checklist.md`, section 11 (the relaunch items).

### New apps' icons (2026-10-22)

Measured in the same VM: launching an app whose icons the bar had never had (FakeItemsB, two icons) put both in the
**Always Hidden band**, at the far left of the trailing area, like a fresh status item of Frost's own (above). Before
this, such an icon counted as Visible (never arranged), so it was drawn nowhere and listed nowhere. Frost now checks
it in the same revealed pass as a relaunch (`checking 2 item(s) that appeared (2 new)`), moves each one into Hidden
after the band's last icon, verified by the order the bar reports, and remembers it there: the collapsed framebuffer
didn't draw them, and the Frost Bar listed them under Hidden. Relaunching that app afterwards logged `(0 new)` and
moved nothing (the system restored their slots, as for the relaunch above). An upgrade from 0.4.2 completed the seen set
with the 13 icons present (`new icons are placed from now on: 13 icon(s) count as seen`) and moved nothing.

## Hiding the pointer during synthesized events

Measured on macOS 26 only. The code that relies on it (`CursorConcealment`) also runs on macOS 27.

Measured with a probe program (`screencapture -C` stills and `screencapture -v -C` video, which
draw the pointer only while it is visible):

- `CGDisplayHideCursor` from an accessory process that is not active returns success but **does nothing**: the pointer
  stays visible.
- After setting the private connection property `SetsCursorInBackground` (`CGSSetConnectionProperty(cid, cid,
  "SetsCursorInBackground", kCFBooleanTrue)`, what Ice does), the same call hides the pointer although the process is
  not active; it stays hidden while it is warped and while synthesized HID / session mouse events (a ⌘-drag's
  mouse-down / mouse-up) move it, and `CGDisplayShowCursor` brings it back at the new position. The hide count is
  per connection; it ends with the process.
- A ⌘-drag with the pointer hidden moves items exactly as before (lift 13–31 ms, release 37–61 ms).
- Before: a forward showed the pointer over the snowflake (~50 ms) and then back on the tile (a right click went to
  the item and back to the tile a second time); a move back after the linger showed it over the snowflake for ~60 ms.
  After (`CursorDisposition`): a forward hides it from the mouse-down until the item has landed and shows it on the
  item (one jump, tile → item); a move back hides it and puts it back after 63–84 ms, with no visible frame away.
