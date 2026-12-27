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
    <source media="(prefers-reduced-motion: reduce)" srcset="docs/images/sidebar.webp">
    <img src="docs/images/walkthrough.gif" width="1100" alt="Hide the sidebar with ⌘S, hover at the left edge to switch tabs, then press ⇧⌘U to square the corners of a print gallery.">
  </picture>
</p>

## Install

On **macOS 15 or later**, [download the ZIP](https://github.com/btuckerc/angl-browser/releases/latest), unzip it and drag **angl.app** into **Applications**. Releases carry a Developer ID signature and Apple notarization. To update, quit angl and replace the app.

## Try it

- **⌘S** hides the sidebar. Move the pointer to the left edge to peek at your tabs, or press **⌘S** again to keep them visible.
- **⇧⌘U** switches between square corners and the website’s own styling. angl remembers your choice for that site.
- **⌘-click** opens a link beneath its parent tab. Use **⌘T** to search tabs, bookmarks and history.
- **⌘K** opens commands. Try `dark force` to turn on dark mode for the current site.

The [user guide](docs/guide.md) covers Spaces, separate logins, passwords, site controls, keyboard shortcuts and [known limitations](docs/guide.md#limits).

<p align="center">
  <a href="Windows/README.md">Windows</a> ·
  <a href="iOS/README.md">iPhone and iPad</a> ·
  <a href="docs/ports.md">Engine choices and measurements</a>
</p>

## Build from source

Install Xcode 27 and [rustup](https://rustup.rs) for the Bitwarden bridge.

```sh
git clone https://github.com/btuckerc/angl-browser.git
cd angl-browser
ANGL_SIGN_IDENTITY=- scripts/bundle.sh
open build/angl.app
```

This signs the app locally in `build/` and leaves your installed copy untouched. Run `swift test` after building.

### Updating injected scripts

Edit the vendored inputs in `Resources/web/inject` and retain their licenses and notices.
The checkout uses plain JavaScript. For changes to `adguard-scriptlets.js` or
`darkreader.js`, run `scripts/injection-packs.py --refresh` on nous with Blood 0.0.23
at `~/.local/opt/blood-0.0.23/blood`. Commit the updated inputs and the corresponding
outputs under `packaging/inject`. Refresh uses a temporary compiler database.

Ordinary builds use Python 3 and the checked-in packs. Before signing, the bundle
script rejects missing, duplicate, corrupt or stale copies. To recheck a staged app,
run `scripts/injection-packs.py --check build/angl.app/Contents/Resources`.
Each pack contains a little-endian UInt32 byte count and one zlib stream with
Blood level-9 DEFLATE. Both packed and decoded sizes are limited to 1 MiB per file.

[GPL-3.0](LICENSE) · [Build details and credits](docs/guide.md#build-and-release)
