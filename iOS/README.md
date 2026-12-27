# angl for iPhone and iPad

The iOS app uses Swift 6, UIKit and the system WKWebView on iOS and iPadOS 18 or newer. It compiles the tab tree, bookmarks, history, site rules, search, workspace and theme sources directly from AnglCore. The desktop app and its private WebKit switches are outside this target.

## Browse

- Tap the start field or the current site name. Type a URL, a search, `>` for commands, or a letter and a space to filter results. Use `t` for tabs, `b` for bookmarks, `h` for history, `c` for closed tabs and `a` for the archive. The standard angl search shortcuts include `g`, `d`, `k`, `w`, `yt` and `gh`.
- Long-press a link to open it in a child tab. In the tab tree, hold a row to pin, group or archive it. In wide windows the tree docks beside the page. The Space name opens a menu to create a Space with separate website storage or share the current container.
- Use the site controls for zoom, JavaScript, ad and tracker blocking, and desktop layout. The browser menu includes find, bookmarks, sharing, Private and Settings. A hardware keyboard supports ⌘L, ⌘T, ⌘K, ⌘W, ⇧⌘T, ⌘D and ⌘F.
- A confirmed download is staged for export to Files. Finish or discard it before starting another. Leaving Private discards its tabs and ephemeral website storage. Files you export, links you share and changes to general preferences can persist.

## Data and compatibility

The app keeps ordinary session metadata, preferences, bookmarks and SQLite history in Application Support. System backups may include this data. Each isolated container uses its own WebKit website data store. The app has no analytics backend or account requirement. Sites and search engines receive the requests you send to them. History clearing, site data clearing and closing tabs are separate operations.

A restored background tab starts with metadata only. The browser normally keeps four live web views, with exceptions for pinned tabs, capture and media that is playing, paused or suspended. It can retain up to twelve additional WebKit interaction states in memory. Under memory pressure or after the app exits, a tab may load again from its URL. Save unfinished forms before switching away.

The small bundled [host list](../Shared/hosts.txt) is compiled and cached by WebKit. It covers common ad and tracking subresources. The macOS subscription converter, advanced scriptlets, desktop password bridge, custom proxy controls and cross-device sync are absent. This build does not claim Apple's separate default-browser entitlement.

## Build and test on a Mac

Use Xcode 27 and XcodeGen 2.46 or newer. Run these commands at the repository root. Tests use a disposable simulator and a loopback HTTP server compiled only into test targets.

```sh
iOS/scripts/build.sh sim
xcrun simctl list devices available
iOS/scripts/build.sh test "$SIMULATOR_ID"
iOS/scripts/build.sh performance "$SIMULATOR_ID"
```

To open the project in Xcode, run `cd iOS && xcodegen generate && open Angl.xcodeproj`. For a different Apple Developer team, set the bundle identifier, team and signing options in [project.yml](project.yml) before building for a device.

The performance test alternates a plain web view and angl using the same origin, viewport and website store. It drops the warm-up pair, measures twelve loads of a 600-element page in each, then measures forty selections between two live tabs with thirty tabs in the tree. The JSON line marked `ANGL_METRICS` reports page time through the second animation-frame callback and synchronous selection work in milliseconds. Simulator results cannot predict handset battery use or physical display latency.

## Maintainer distribution

From nous, wrap a command in `iOS/scripts/mini -d ios-release '…'` to sync just the required inputs to an isolated directory on the signing Mac. The Mini uses the team's existing distribution identity, local App Store Connect key and keychain. Keep these outside the repository. The app record uses `dev.btuckerc.angl`. The archive step reuses the matching App Store provisioning profile or creates one if none exists.

```sh
iOS/scripts/build.sh archive
iOS/scripts/build.sh validate "$BUILD"
iOS/scripts/build.sh upload "$BUILD"
iOS/scripts/build.sh status "$BUILD"
```

Use the number printed by the archive step. The signed archive and exported IPA are under `build/signed/<build-number>/`. Validation and upload check the IPA against its saved SHA-256 digest. Upload sends the selected build to App Store Connect. Choose the intended TestFlight groups and submit for Beta App Review separately. Check the build's internal and external availability before sharing a link.
