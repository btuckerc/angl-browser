<p align="center">
  <img src="docs/images/icon.png" width="96" height="96" alt="">
</p>

<h1 align="center">angl</h1>

<p align="center">
  A keyboard-first browser for Mac, built with Swift, AppKit and WebKit.<br>
  Keep related tabs together, find any page by typing, and read two pages side by side.
</p>

<p align="center">
  <a href="https://github.com/btuckerc/angl-browser/releases/latest"><b>Download for Apple Silicon</b></a> ·
  <a href="docs/guide.md">User guide</a> ·
  <a href="#build-from-source">Build from source</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/split-view.webp">
    <img src="docs/images/walkthrough.gif" width="1100" alt="In angl, ⌘T finds the Train times tab. Split View puts its timetable beside a Mount Fuji guide, then returns to the guide.">
  </picture>
</p>

## Install

On **macOS 15 or later**, [download the ZIP](https://github.com/btuckerc/angl-browser/releases/latest), unzip it and drag **angl.app** into **Applications**. Releases carry a Developer ID signature and Apple notarization. To update, quit angl and replace the app.

## Try it

- **⌘-click a link** to open it beneath the current tab in the sidebar. Collapse the branch when you’re done.
- **⌘T** searches tabs, bookmarks and history. Type `t`, a space and part of a title to find an open tab.
- **⌘K** opens commands. Try `dark force` to turn on dark mode for the current site.
- `⌥⌘\` puts two tabs side by side. Enable **Split View** in **Settings → Tabs & Spaces** first.

The [user guide](docs/guide.md) covers Spaces, separate logins, passwords, site controls, keyboard shortcuts and [known limitations](docs/guide.md#limits).

## Build from source

Install Xcode 27 and [rustup](https://rustup.rs) for the Bitwarden bridge.

```sh
git clone https://github.com/btuckerc/angl-browser.git
cd angl-browser
ANGL_SIGN_IDENTITY=- scripts/bundle.sh
open build/angl.app
```

This signs the app locally in `build/` and leaves your installed copy untouched. Run `swift test` after building.

[GPL-3.0](LICENSE) · [Build details and credits](docs/guide.md#build-and-release)
