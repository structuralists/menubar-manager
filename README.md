<p align="center"><img src="docs/icon.png" width="128" alt="Menubar Manager icon: a menu bar with a second bar of icons under it"></p>

<h1 align="center">Menubar Manager</h1>

Hides the menu bar icons you rarely use, and shows them in a bar under the menu bar when you want them.

**Not released yet.** Hiding icons does not work reliably on macOS 27 so far; that is being worked on.

- Drag icons between Visible and Hidden in Settings. That is the setup.
- Click the Menubar Manager icon to open the bar with the hidden icons. Click one to open its menu.
- It needs the Accessibility permission to read, move and click icons. Screen Recording is optional: with it, the bar
  shows pictures of the real icons instead of app icons.
- No accounts and no analytics. English and Simplified Chinese.

Requires macOS 27 on Apple silicon.

## Build from source

Requires Xcode 27.

```sh
scripts/bundle.sh    # build/Menubar Manager.app
swift test
```

A build made this way never updates itself. Notes for contributors are in [AGENTS.md](AGENTS.md).

## Where it comes from

Menubar Manager is a fork of [Frost](https://github.com/frostbar/frost) 0.4.9 by Kyle Zhang, and goes its own way from
there. Please report problems with Menubar Manager here, not to Frost. Updates use [Sparkle](https://sparkle-project.org).

## License

[MIT](LICENSE)
