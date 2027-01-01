# Testing on screen

The app moves real menu bar icons and the pointer. Run it on a Mac or a virtual machine kept for tests, never on a
person's own desktop (`AGENTS.md`, hard rule 1). [`manual-test-checklist.md`](manual-test-checklist.md) says what to
check.

## Before and after

macOS keeps the order of the menu bar in one file, and the app writes to it (`MenuBarOrderTable`). Quit the app, then
copy the order and the app's settings:

```sh
table="$HOME/Library/Group Containers/com.apple.MenuBar/Library/Preferences/com.apple.MenuBar"
defaults export "$table" before-menu-bar.plist
defaults export dev.lubelski.menubar-manager before-app.plist
```

Afterwards quit the app and put both back with `defaults import`, the same arguments in the same order.

Build with `scripts/bundle.sh` and start the app with `open "build/Menubar Manager.app"`. Running the program inside the
bundle from a shell starts the app too, whatever its arguments, except `--check-launch`.

Logs: `/usr/bin/log stream --info --style compact --predicate 'subsystem == "dev.lubelski.menubar-manager"'`. In zsh a
bare `log` is a builtin.

## Icons to test with

`Tools/FakeItems/build.sh` builds three apps into `build/FakeItems/`. They write every click, menu and popover to
`/tmp/fakeitems.log`, which shows whether a click sent from the bar arrived.

| App | Icons |
| --- | --- |
| `FakeItems.app` | 10: menus, two popovers, one that does nothing, a counter (`FIClock`), and a gear with one menu per mouse button (`FIDual`) |
| `FakeItemsB.app` | 2 with menus, as a second app |
| `FakeItemsDemo.app` | 7 with neutral names and realistic menus, for pictures |

Options are environment variables, such as `open --env FAKEITEMS_EXTRA=6 build/FakeItems/FakeItems.app`. Quit the app
first, since `open` does not restart it.

| Variable | Effect |
| --- | --- |
| `FAKEITEMS_EXTRA=<n>` | n more text icons |
| `FAKEITEMS_POLITE=1` | popovers that ignore a click outside unless our app hands over activation |
| `FAKEITEMS_NET=1` | the counter changes width every second |
| `FAKEITEMS_LIVE=1` | three more icons: two whose descriptions change every second, and one that is hidden 4 s of every 20 s |

To make macOS forget where an app's icons were, quit it and run `defaults delete` with its identifier, such as
`dev.lubelski.menubar-manager.FakeItems`.

## A second display

`Tools/VirtualDisplay/main.m` adds one for as long as it runs:

```sh
clang -fobjc-arc -framework Foundation -framework CoreGraphics Tools/VirtualDisplay/main.m -o build/virtual-display
build/virtual-display 1920 1080 0 right    # width, height, 1 for a Retina display, and where it goes
```

`screencapture -x -D 2 second.png` takes its picture.

## What counts as proof

- **Judge hidden or shown from a screenshot.** On macOS 27 an icon the menu bar does not draw keeps reporting its old
  position through Accessibility.
- **Judge a click from `/tmp/fakeitems.log`** or from the menu being open, not from the app's own log.
- **Send clicks as HID events** (`CGEvent` posted to `.cghidEventTap`). Other kinds activate apps differently from a
  person's click.
- **Look for flicker and shadows on a colorful wallpaper.** On black they cannot be seen.
- **Measure speed with nothing else capturing the screen.** `screencapture -v` writes a frame only when the picture
  changes, so it cannot show whether a clock is late.

## Debug-only test hooks

Environment variables that only a debug build reads. `scripts/bundle.sh` makes a release build, so put the debug program
into its bundle:

```sh
scripts/bundle.sh && swift build
app="build/Menubar Manager.app"
cp .build/debug/menubar-manager "$app/Contents/MacOS/menubar-manager"
install_name_tool -add_rpath @executable_path/../Frameworks "$app/Contents/MacOS/menubar-manager"
codesign --force --sign - "$app"
open --env MENUBAR_MANAGER_TEST_FRAME_PROBE=1 "$app"
```

| Variable | Effect |
| --- | --- |
| `MENUBAR_MANAGER_TEST_UNSUPPORTED_OS=1` | behaves as on a macOS version the app does not know: only its own icon, with a notice |
| `MENUBAR_MANAGER_TEST_DROP_REPLICA_CLICKS=1` | drops the click macOS delivers again after a click on the app's icon on another display, so that the fallback (`ReplicaClickDetector`) is used |
| `MENUBAR_MANAGER_TEST_FRAME_PROBE=1` | logs the frame timing of settings tab switches and of the bar opening (`frame-probe …`, see `FrameProbe`) |
