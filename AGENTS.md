# AGENTS.md

Instructions for agents working in this repository. What the app is for a person is in `README.md`.

## Project

Menubar Manager, a macOS menu bar manager that hides icons and shows them in a bar under the menu bar. It is a fork of
[Frost](https://github.com/frostbar/frost) 0.4.9 and does not follow it: never open a pull request, an issue or a
comment there. In a fresh clone run `gh repo set-default structuralists/menubar-manager`.

- macOS 27 only. Frost's code for macOS 26 is gone; `git show 3d8e898` is the last commit with it.
- Frost is under the MIT license: keep `LICENSE` and its copyright line. Ice and Thaw are GPL: do not copy their code.
- **The bundle is `Menubar Manager.app`,** not named after the repository like the organization's other apps: macOS shows
  the file name when it asks for permissions, and the app's texts use the display name.
- **Names.** The app's own name, identifier (`dev.lubelski.menubar-manager`) and texts are its own. The code still has
  Frost's names: the `Frost/` folder, the `FrostCore` module, types such as `FrostBarController`, and "Frost" and
  "Frost Bar" in comments and in this file, which mean this app and its Icon Bar.

## Common commands

```bash
swift build && swift test    # before finishing any change, without new warnings
scripts/lint/lazy-chains.sh  # lint
scripts/bundle.sh            # build/Menubar Manager.app, launches nothing
scripts/render-icon.sh       # after changing AppIconDrawing.swift
scripts/release.sh 0.1.0 --dry-run   # the release files into build/release, publishes nothing
```

`swift run` starts a program without its bundle, texts and icon: run the app from `scripts/bundle.sh`.

## Releases

A program on the owner's Mac watches `main` and ships what is merged: it runs the checks, then `scripts/release.sh`.
Never make a release, a tag or a version bump by hand. The version comes from the latest tag and the build number from
the commit count.

- Only a release build updates itself. `release.sh` passes the feed address and the public key to `bundle.sh`; a build
  without them has no updater (`AppUpdates`, `UpdateController`).
- All of the organization's Mac apps share the key pair behind `scripts/sparkle-public-key.txt`. Do not change it:
  installed copies could no longer update.
- A change to the build, the release scripts, the updater, the dependencies or the permissions is read by a second
  agent before it is merged.

## Layout

- `Packages/FrostCore/`: logic and system adapter layer; all testable pure logic goes here (Swift Testing,
  `import Testing`, not XCTest).
  - `Model/`: `MenuBarItem`, sections and section state, screen geometry (`NSScreen.displayID`, `ScreenCoordinates`)
  - `Scanning/`: reads the menu bar through Accessibility into `MenuBarItem`
  - `Layout/`: the sections the user arranged, drop indices, panel positioning, placement of new items, the persisted
    item memory (`ItemMemoryStore`: seen icons, remembered sections)
  - `Moving/`: moves through the system's order table (`ItemMover`, `MenuBarOrderTable`), click forwarding (`ItemClicker`), restore plans, activation handoff
  - `Capture/`: ScreenCaptureKit captures, glyph brightness, the disk cache
  - `Permissions/`
- `Frost/`: app layer. `Sections/SectionController` (the app's own status items and the section state machine),
  `FrostBar/` (`FrostBarController` is split into panel and `+Forwarding` files),
  `Settings/` (including the layout editor), `Onboarding/`, `Support/` (preferences, `EventMonitors`, the Debug-only
  `FrameProbe`), `App/` (`AppModel` wires the components and navigation callbacks together).
  `Resources/Localizable.xcstrings`: the String Catalog (English base, zh-Hans).
- `Tools/`: `FakeItems/`, a fake third-party menu bar app, and `VirtualDisplay/`, a second display. Both for testing.
- `scripts/`: building, releasing and the icon. `scripts/lint/`: lint checks run by CI.
- `docs/testing.md`: how to try the app on screen. Read it before running the app.
- `docs/macos-behavior.md`: measured menu bar behavior of macOS 27. Read it before changing low-level code.
- `docs/manual-test-checklist.md` and `docs/ux-journeys.md`: Frost's checks by hand, still in Frost's names.

## Hard rules

1. **Never try the app on a person's own desktop.** It moves real icons and the pointer. Run it in a virtual machine or
   on a Mac kept for tests, and keep a copy of the menu bar's settings first. Anywhere else, only builds, unit tests and
   offscreen rendering.
2. **Nothing private in this public repository**: no names, hosts, paths, accounts or credentials, in code, commits,
   issues or pull requests.
3. **Synthesized events**: the only ones the app posts are a click on an icon, and Esc to the app whose popover it
   opened. A click is posted only where an Accessibility hit test has just found exactly that icon (`ItemClicker.click`).
   Never move an icon by dragging it: moves go through the order table, inside `ItemMover.transaction`, after the user
   has let go of the mouse buttons (`UserMouseButtons`), and succeed only when the bar reports the new order, never
   after a delay.
4. Do not call `NSStatusBar.removeStatusItem` on quit: it deletes the item's saved Preferred Position.
5. **Never commit private keys or certificates.**

## Key facts (pitfalls we hit)

### The app

- **Supported OS gate**: `PlatformSupport.isMenuBarSupported` decides once at launch from the major version, and
  `RunningOS` is what the app layer reads. Later versions stay unsupported until measured. There the app creates only
  its icon (`SectionController.installNoticeOnly`): no dividers, scanner, Frost Bar, new-item placement, captures,
  layout editing or onboarding; the icon's menu and Settings show the notice, and updates keep working so a supporting
  release can arrive. Anything new that touches the menu bar must stay behind this gate. Test it with
  `MENUBAR_MANAGER_TEST_UNSUPPORTED_OS=1` (`docs/testing.md`).
- **An icon's identity comes from its AX attributes** (`ItemIdentityKey`: AX identifier, else description / help, else
  the index among the app's extras, which is creation order). Numbers in descriptions / help texts are replaced with
  `<n>` before keying: some apps put live readings there, and a key that changes on every read would change the
  remembered section. Texts that differ only in numbers share a key and get occurrence suffixes (creation order).
- `didChangeScreenParametersNotification` also fires when only the Dock changes size; compare `DisplayConfiguration`
  before rescanning or closing anything.
- `NSStatusBar.system.thickness` returns 22, which does not match the actual menu bar height (39 on notched
  displays); use `screen.frame.maxY - screen.visibleFrame.maxY`.
- The Frost Bar shows saved pictures (memory + disk `~/Library/Caches/dev.lubelski.menubar-manager/items/`) and never
  expands the menu bar to take new ones: they are taken when the items are on screen anyway, in the layout editor and
  after a menu opened from the bar has closed. The top edge of the panel window sits exactly at the menu bar's bottom
  edge (`FrostBarMetrics.topInset`), so the panel shadow is not drawn into the menu bar.
- `NSPanel.isFloatingPanel = true` resets `level` to `.floating`: the Frost Bar panel actually sits at layer 3.
- **Spaces (desktops)**: the menu bar and its status items are the same on every desktop, but the app's windows are not.
  Every window shown over or under the menu bar (the Frost Bar panel) needs `.canJoinAllSpaces`. The Settings window
  lives on one desktop, and the layout editor pauses while that window is occluded, so editing is **desktop-dependent**:
  Settings left open on the Layout tab, visible but not key, holds the menu bar in editing state only while its desktop
  is showing. A click on the app's icon then makes the editor yield (`IconClickWhileEditing`); it must never be dropped
  silently. Every path that ignores a click on the icon logs why at notice level.
- An icon moved out for a click has its return persisted before the move, so quitting meanwhile leaves it for the next
  launch (`SectionKeeper.pendingReturns`), with the identities of its neighbours (`PendingReturn`), so it goes back into
  its exact slot, or to the section's edge when they are gone.
- `@Observable` notifies on every assignment, equal or not: the scanner publishes `items` / `status` only when they
  change, and the layout editor's `state` reads only what it shows (each notification re-renders the whole editor).
- Views inside `.glassEffect` don't receive SwiftUI drops (put drop targets outside the glass layer).
- Cooperative activation (macOS 14+): a forwarded click doesn't count as user intent, so the target app's polite
  `activate()` is refused, and transient popovers therefore don't close on outside clicks. After detecting a
  non-menu popup, the app hands activation over with `NSApp.yieldActivation(to:)`, with a "click outside" fallback:
  when the target app is not frontmost, Esc does nothing (the popover isn't key), so after a grace period the item is
  simply clicked again; only when it is frontmost is Esc sent first.
- Multiple displays: the app's own icon window (`button.window`) is on the display with the **active menu bar**, and
  clicking or focusing another display moves it there. The managed menu bar is the one that window is on
  (`scanner.menuBarDisplay`); never decide with `CGMainDisplayID()`.
- Permission requests (`PermissionsService`, `PermissionRequest`): showing the system prompt and opening the Settings
  pane together leaves the prompt behind System Settings, where it resurfaces after the grant, so never both.
  Accessibility (`AXIsProcessTrustedWithOptions` + prompt) prompts on every call, also when the app is listed and denied:
  it is the whole request. Screen Recording (`CGRequestScreenCaptureAccess`) prompts only for a process's first
  request and only while TCC has no entry, and is silent otherwise: the app waits up to 2 s for the prompt window (owner
  `universalAccessAuthWarn`) and opens the pane only when none appeared, in which case the app is already listed.
- A forwarded item (`ForwardLinger`) stays out only while its presentation is open or the pointer is on it (frame plus a
  margin), and returns 0.75 s after neither holds.
- Launches and quits of menu-bar-only apps (LSUIElement) don't trigger `NSWorkspace` launch/terminate
  notifications; observe the list of running apps instead.
- Don't put continuously running animations (e.g. `.symbolEffect(.breathe)`) in the app's windows; one once froze the
  main thread. Use one-shot effects only.

### The macOS 27 menu bar

- **There are no per-item windows.** `MenuBarAgent` draws the whole bar, so `CGWindowList` and per-window
  ScreenCaptureKit find nothing: item identities and geometry come from `kAXExtrasMenuBarAttribute`
  (`AXMenuBarInventory`). Each item is addressed by a window ID synthesized from its AX identity, which is what keeps
  the sections, the layout editor, the Frost Bar and the captures working on `MenuBarItem` values.
- **Use paired dividers at the arranged boundaries.** Each boundary has two bounded status items, created narrow
  (8 pt) and aligned while revealed. `BoundedDivider` caps each at 600 pt; a single oversized divider is ignored.
  After a layout drop, realign the pairs before collapsing. Empty sections do not consume collapse space.
- **Which icons the bar draws cannot be read reliably.** An overflowed icon can keep an old frame, and Apple's
  `NSStatusItem` `occlusionState` no longer reports visibility (FB23349447). Sections therefore come from the user's
  arrangement (`ItemMemoryStore`); unknown icons count as Visible. Retain the last revealed order for the collapsed
  Frost Bar instead of sorting stale frames. A positive exact AX hit establishes presence; a negative hit does not
  establish absence. Verify hiding against the VM framebuffer, never widths, counts or a fixed delay alone.
- **Items are moved by writing the system's order table** (`MenuBarOrderTable`): one number per status item, and the bar
  lays itself out again when a number changes. The table is private and undocumented, and its names have to be matched to
  icons (`OrderTableNames`). When the bar ignores a change, the move says so (`ItemMoveError.orderIgnored`).
- **A divider stays 8 pt wide while revealed.** Squeezing it further with constraints makes its AppKit and AX frames
  disagree.
- **A Frost Bar click uses move-out / click / linger / exact return.** Reveal to reacquire the target and original
  neighbours, persist its pending return, move it right of the snowflake, then collapse the other items before a
  positively hit-tested HID click. Leave the pointer on the moved icon; return only after its presentation
  closes and the pointer leaves. Reveal again for the return and clear the record only after observing the slot.
  The snowflake action also reads currently held modifiers: the redelivered event can lose Option.
  Failed returns retain the record; launch recovery resolves its unique identities before retrying. This uses the
  UserDefaults and does not promise power-loss durability. Right / Control-clicks forward as a HID
  right click (measured); an ⌥-click is forwarded as a plain click: the bar
  redelivers clicks without modifier flags, even with Option held for real (measured), so don't try to synthesize it.
- **The app's own items are identified by the names they were created with** (`OwnItemNames`), never by their frames: a
  divider held as a thin line reports an Accessibility frame that differs from its window's.
- **A drop into an empty band is resolved against one of Frost's own dividers**, an invisible 8 pt line while editing;
  the move is verified by the order the bar reports, with "the icon is on the divider's hidden side" as the check
  (`ItemMover.hasArrived`) — requiring it to be immediately beside the line is stricter than the bar can express.
- **Relaunched icons are put back into their arranged sections from a revealed bar** (`ArrangedSectionKeeper`,
  `NewItemPlacer.keepArrangedSections`): a window ID is synthesized from bundle ID, identity key and pid, so a
  relaunch is a new window, checked once. The band is read only while every icon is drawn, from the order relative to
  `AH < AH.Pair < H < H.Pair < snowflake` (anything else: decide nothing); remembered icons go back to their section.
  A **new app's icon** (`ItemMemoryStore.isNewOnArrangedBar`: never seen, never arranged) is checked in the same pass:
  remembered in its band, or moved to Hidden from the Always Hidden band, where macOS 27 puts it (measured). Other
  never-arranged icons count as Visible wherever they are. The first launch fills the set of seen icons once
  (`seedArrangedBaseline`) and moves nothing. The app's launch runs it inside `alignAccessibilityBoundaries`, **before**
  the pairs are aligned, and the Hidden pair's anchor ignores icons left of the Always Hidden pair: a far-left icon
  counted as Visible once dragged the Hidden divider there and revealed the whole Hidden section.
- **Captures come from the menu bar strip, not from windows.** Nothing can be addressed per item: there are no
  status item windows, and `MenuBarAgent`'s own window is not shareable (`SCShareableContent` lists none of its
  windows — measured). So the strip is captured once from the display (`SCContentFilter(display:excludingWindows: [])`
  with `sourceRect` on the bar row) and each item's glyph is lifted out of it (`StripGlyphExtraction`: the bar is a
  blurred material, so the background under a crop is nearly flat — measured at most one level per channel — and is
  subtracted per column). A crop that is background only means the bar doesn't draw that item at the frame
  Accessibility reports, so it gets **no** image and keeps its app icon rather than showing a neighbour's; that also
  covers items pushed out of the bar. The purple recording indicator shows while capturing.
  `docs/macos-behavior.md`, "macOS 27" has the measurements.

## Code conventions

- **Walk the user journeys, not just the features**: after changing a user-facing flow (permissions, onboarding,
  Settings, the Frost Bar, the snowflake menu, updates), walk the affected journeys in `docs/ux-journeys.md`
  from a clean state, granting permissions through the real System Settings switches. Look for friction (extra
  clicks, lost windows, lingering prompts, stale state, dead ends), not only failures. New flows get a journey.
- **Keep the README in step with the UI.**
- Pure logic goes into FrostCore, tests first (TDD); keep the system-call parts thin.
- **Migrations of persisted data are tested through the real launch path with previous-release data**: anything an
  earlier release stored (UserDefaults keys and formats, the image disk cache) gets a test that seeds real storage (a
  `UserDefaults` suite, a temporary cache directory) exactly as that release wrote it, drives the code that runs at
  launch over several items at once, and checks that a second launch changes nothing. Tests of the individual helpers
  are not enough: a Frost release crashed at launch in the composition of two separately tested helpers. Launch-time
  logic in the app layer moves to FrostCore so it can be tested this way (`ItemMemoryStore`).
- **No lazy sequence chains with closures**: `.lazy` followed by `map` / `compactMap` / `filter` / `flatMap` runs its
  closures each time an element is accessed, so a closure may run more than once for one element (`first` on a lazy
  `compactMap` runs it twice for the element it returns); with side effects that is a bug (the 0.3.1 crash). Use a
  loop, an eager chain or a closure-free lazy view (`joined()`). `scripts/lint/lazy-chains.sh` (CI)
  enforces it; a deliberate lazy chain with pure closures carries `// lint: lazy-ok (<reason>)` on its `.lazy` line.
- Log with `FrostLog.<category>` (`os.Logger`, subsystem `dev.lubelski.menubar-manager`), not `NSLog` (on a real Mac Frost is
  launched by launchd with stderr = `/dev/null`, so `NSLog` output is lost). To view:
  `/usr/bin/log show --last 10m --info --style compact --predicate 'subsystem == "dev.lubelski.menubar-manager"'`. In zsh `log` is a builtin, so a bare `log show` fails silently; always use `/usr/bin/log`. Use
  `privacy: .public` for window IDs, timings, bundle IDs and errors; use `.private` for values that may be user
  content, such as menu bar item titles / AX descriptions.
- FrostCore public types need `public` + an explicit `public init`; mark value types `Sendable`. UI/state classes
  use `@MainActor @Observable`.
- Coordinates: CG / AX / CGEvent always use the global top-left origin; convert to AppKit's bottom-left origin only
  when placing an NSWindow (and from it for NSEvent locations); convert with `ScreenCoordinates`.
- Test hooks (`MENUBAR_MANAGER_TEST_*` environment variables and the like) are read only under `#if DEBUG` and listed in
  `docs/testing.md`, "Debug-only test hooks".
- Every move (including the Frost Bar's whole "move out → click → move back" flow) must be wrapped in
  `ItemMover.transaction`.
- Language: code, comments, docs, test data and commit messages are in English. Chinese appears only in
  localization files (`*.xcstrings`); there is no Chinese anywhere else in the repository. The UI is written in
  English, and every user-facing string must be localizable (e.g. a SwiftUI string literal or
  `String(localized:)`, never a string built at runtime that bypasses the catalog), with its zh-Hans translation
  added to `Frost/Resources/Localizable.xcstrings` in the same change.
- Commit messages follow Conventional Commits (`feat:` / `fix:` / `docs:` / `test:` / `chore:`).
- The UI aims for a modern, restrained, native macOS style (Liquid Glass, SF Symbols); check both Light and Dark
  Mode.
