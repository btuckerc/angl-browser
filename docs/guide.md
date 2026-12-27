# angl user guide

[Download and install](../README.md#install) · [Settings files](#files) · [Limits](#limits) · [Build and release](#build-and-release)

## Search and commands

- **No URL bar** by default: **⌘T** floats an address box over the page (a new tab opens
  only when you commit) and, until you type, lists your other tabs, most recent first, so
  ⌘T Return goes back to the last one. Hover below the last sidebar tab for **+ New Tab**.
  The **> Commands** button opens command search and hides when you type.
  Below the divider the empty new-tab field offers **Tabs**, **Bookmarks**, **History**, **Closed** and **Archive**.
  Click one or type `t `, `b `, `h `, `c ` or `a ` to browse, then keep typing to narrow the list.
  If you use `c` for a custom search engine, type `:c ` for closed tabs.
  **⌘L** or a click on the sidebar's address pill edits
  the current URL, **⌘K** opens it with `>` for commands (`>js off`, `>dark force`,
  `>profile work`, `>open safari`, `>container work`, `>space 2`); a bare `>` lists every
  command. Commands whose title starts with what you typed come first; Tab 1… and Space 1…
  come last unless you type a digit.
  Return opens here, ⌘Return as a child tab, ⇧Return in a new window. Lists longer than
  eight rows scroll, and ↑ ↓ reach every match; → then puts the row's address in the field
  to edit before Return, as in Chrome. An open tab hides the same page's history and
  bookmark rows. An empty tab holds the same field in the page, with a blinking accent
  block for a caret. Esc clears it, then lets go.
  Appearance › Address bar › New tab shows › Blank turns that off, and Caret › System keeps
  the field with the system caret (`"window": {"newTab": "mark"}`, `{"caret": "native"}`).
  Appearance › Address bar › Style › Toolbar brings back the always-visible field (`theme.json`:
  `"window": {"address": "bar"}`).

## Tabs and navigation

- **Tabs** form a tree: links opened with ⌘-click, middle-click or `window.open` become
  children. ⌘⌥↑/↓ parent/child, ⌃Tab or ⌘⇧[ ] cycle, ⌘1…9, ⌘W closes (on the window's
  last page, in every Space, it closes the window; Settings › Tabs & Spaces turns that off),
  ⌘⌥W closes with children. With several tabs picked in the sidebar (⇧-click or ⌘-click), ⌘W closes them all.
  ⌘⇧T reopens the last closed tab, folder or window (`a ` in the
  palette searches archived tabs). Closing a tab that opened in front of its page goes back to
  that page. Drag rows to re-parent; right-click for rename, copy link, pin, duplicate, folders,
  and moves to another Container, Space or window. A page keeps running when its tab changes
  window. Pinned tabs sit above the tree as titled rows. A speaker
  marks tabs making sound (WebAudio included). It stays to the left of the close button
  when you hover. Click the speaker to mute or unmute without selecting
  the tab. Option-click it to mute other tabs playing audio in this window.
- **Peek**: ⇧-click a link (or right-click › **Peek at Link**) to read it over the page you are
  on. Esc, ⌘W or a click outside closes it; ⌘O keeps it as a child tab. ⇧⌘T brings back a
  closed one.
- **⌃Tab by last use** (Settings › Tabs & Spaces › *⌃⇥ goes through tabs*, off): a tap returns
  to the previous tab of the Space, and holding ⌃ shows the list to step through. Esc stays.
  ⌘⇧[ ] keep sidebar order.
- **Links from other apps** open as a tab, or in a small window of their own (Settings › Tabs &
  Spaces). There ⌘O, or its button, moves the page into the main window.
- **Rename Tab…** and **Close Duplicate Tabs** (this Space, same Container; pinned and visible
  tabs stay) are in the Tabs menu and ⌘K. An empty name goes back to the page's title.
- **Back and Forward**: right-click or hold for the tab's earlier or later pages. ⌘-click or
  middle-click opens one behind the current tab.
- **Find** (⌘F) counts matches; ⌘G and ⇧⌘G step through them, also with the bar closed, and ⌘E
  searches for the selected text.
- **Copying**: ⇧⌘C copies the address without tracking parameters, ⌥⇧⌘C as a Markdown link.
- **Open File…** (⌘O) opens pages, PDFs, images, text and media from disk.
- **Drag** tabs and folders from one window's sidebar to another's: they arrive running. On a Space's square they
  move there; among the pins they become pinned.
- **Folders** open and close with a click; double-click renames one.
- **Unsaved work**: a page that asks before leaving is asked however you close its tab. Closing it again closes a
  page that has hung. A tab you have written in (a longer text field) isn't unloaded or archived for being idle.
- **Pages in the background** can't take over the window: their dialogs, sign-ins and permission questions wait until
  you open the tab, and a toast says which tab has one. From its second dialog on, a page can be told to stop.
- **Recently Closed** in the History menu lists the last tabs and windows. Clearing history clears them for the same
  time too. The Dock icon brings back the last window you closed.
- **Import** (File › Import From, or angl › About): Arc's Spaces with their pins, folders and tabs, unloaded, and its
  favourites as bookmarks. Bookmarks from Safari, Chrome or an HTML file, and Chrome's history with its dates.
  Importing again adds only what is new.
- **Jump to Heading** (⇧⌘F) lets you search the first 500 visible headings in the main
  document. Press Return to scroll there. angl reads the headings only when you ask.
- **Reader** (⌥⌘R) shows a page's article alone, in angl's colours and font, with its tables, code and
  formulas. Esc, *Show Original* or ⌥⌘R brings the page back where you left it. Find, zoom, print and
  Jump to Heading work on the article. It also renders Markdown files (`.md` served as text), with
  their pictures as links so that opening one contacts nobody else.
- **Copy Page as Markdown** (⌘K, Edit menu) copies the article with absolute links and footnotes. With text
  selected it copies the selection.
- **Share Tab with Agents** (⌘K, Tabs menu) lets an AI agent use the tab in front, signed in as you are:
  see [Agents](#agents).
- **Print** (⌘P) opens the macOS print sheet for the active page, including Save as PDF.
- **Bookmarks** (⌘D, again to edit) come up in the palette (`b ` searches only them). Right-click a
  bookmark there or in Favorites to open it in a new tab, window or split, copy the link,
  add or remove it from Favorites, edit its title and address, or delete it.
- **⌘T ⌘W ⌘N ⇧⌘T ⇧⌘W** (or the keys you gave them) go to angl before the page, so a busy page can't delay them
  or keep them for itself.

## Spaces and sidebar

- **Spaces** (⌃1…9, ⌃⇧←/→, a two-finger swipe across the sidebar, or its squares; ＋ adds one) each have a tab tree
  and a default Container; `angl://spaces` edits and deletes both (deleting a Container erases
  its cookies and storage; its Spaces and tabs move to another). A new Space shares the current
  Container. Containers have separate cookies and storage, an optional HTTP/SOCKS5 proxy
  and clear-on-quit; a tab can override its Container from the site panel. URL rules move
  matching sites into a Space (Settings › Tabs & Spaces › Route tabs by URL).
- **Settings › Tabs & Spaces**, all optional: *Unload after* (off by default; set
  minutes) unloads idle tabs (pins, playing media, camera/mic and visible panes exempt). *Archive
  inactive tabs* (off) moves tabs idle for 24 hours to History › Archive. *Favorites row* (off) shows bookmarked
  favourites as an icon row in every Space. *Split view* (off) shows two tabs of a Space side
  by side: ⌥⌘\\ picks the second tab or exits, ⌥⌘←/→ moves focus (the focused pane has an
  accent outline), drag the divider. You can also right-click a link in the focused page
  and choose **Open Link in Split View**.
- **Hide notification counts** in Settings › Appearance › Sidebar hides leading counts such
  as `(134)` or `(99+)` on open tabs. History and bookmarks keep their original titles.
- **Settings › Appearance › Sidebar** offers three site icon styles. **Favicons** uses the site's
  icon when available and falls back to an initial. **Initials** and **Symbols** use local artwork
  and skip angl's favicon requests. The same choice applies in search and favorites.
  Turn on **Tab previews** to see the title and site after a short hover. A loaded web page
  can also show a small thumbnail. angl never loads a sleeping tab for this or saves previews to disk.

## Site controls and media

- **Site controls** (⇧⌘I or the sliders in the address pill): JavaScript (⇧⌘J), blocker, web fonts,
  square corners (⇧⌘U), dark mode (⇧⌘D, off/auto/force), hardening, volume −30…0 dB,
  mute (⇧⌘M, the whole page including WebAudio), zoom.
- **Hide Element…** (⇧⌘H): click what you don't want to see; it stays hidden on that site. Esc stops. *Show Hidden
  Elements* (View › This Site, or the site panel) brings everything back.
- **Mini player**: sound playing in a tab out of view shows its title, artist and controls at the foot of the
  sidebar; the title goes to the tab. Settings › Pages & media › Media turns it off.
- **Save Full Page as Image** (File menu, ⌘K) captures the page from top to bottom into the downloads folder and the
  clipboard, up to 16,000 pixels.
- **Peek from pinned tabs** (Settings › Tabs & Spaces, off) opens links to other sites over the pinned page.
- **Night audio** (Settings › Pages & media › Media, off): compresses loud/quiet swings in Media Source
  video (YouTube, Twitch) with Web Audio's `DynamicsCompressorNode` at FrankerFaceZ's defaults
  (threshold −50 dB, knee 40, ratio 12, release 0.25 s). WebKit outputs silence when a page routes
  MediaSource video through Web Audio (FFZ's approach), so a page script decodes the audio the
  site appends with WebCodecs, plays it compressed in sync with the video at the stream's own sample
  rate and turns the video's own audio down to −120 dB meanwhile (the page still sees its own
  volume; switching the track off starves the player's audio buffer, and a muted video pauses in a
  hidden tab). It keeps time on the audio clock, so a hidden tab or Picture in Picture follows the
  video as closely as a visible one, and Web Inspector's console notes each time it gives the video
  its own audio back, and why. No permissions; everything stays in the page. Switching it off takes
  effect at once; switching it on takes effect in an open page from its next video (a page that
  already had it resumes at once).
- **Video full screen** (Settings › Pages & media › Media): a page's full-screen button (YouTube,
  Twitch, any HTML5 player) fills the screen at once, in the current Space, with no macOS
  full-screen animation: the window goes borderless over the whole screen (below the notch), the
  menu bar and Dock auto-hide, and Esc or the page's own button puts everything back. *Fill the
  window* only hides angl's chrome; *macOS full screen* keeps WebKit's own (a new Space).
  angl enters once per click or key press in the page, and says so with a toast. The page's
  element is put in the top layer with the browser's full-screen styling, but CSS written for
  `:fullscreen` doesn't match it; players styled only that way look wrong — pick *macOS full
  screen* for them. Players in iframes (embeds) and elements in shadow trees keep WebKit's full
  screen. Applies from the next page load.
- **Picture in Picture** (⌥⌘P): the page's playing video (or its largest) floats in macOS
  Picture in Picture; again to bring it back. *Picture in Picture on tab switch* (off) does it
  for you when you leave a tab with a playing video, and ends it when you come back. A video you
  put in Picture in Picture yourself stays there when you leave its tab and come back. The Picture
  in Picture window's return button brings back the video's tab, window and angl.
- **YouTube quality** (Settings › Pages & media › Media, Auto): each video starts at the best
  quality it has up to the chosen one (720p…4K, Highest), as if picked in the player's menu;
  picking another there still works. Applies from the next page load.

## Privacy and passwords

- **Clean links**: tracking parameters come off links you open or copy, with share codes on YouTube, Instagram,
  X, Spotify and Reddit. Back, Forward and Reload keep the address as it was.
- **Plain HTTP** pages on the internet show a struck-out lock in place of the site icon in the
  address pill. Local, private and Tailscale addresses, `.onion` and `.i2p` don't.
- **Links to other apps** (`zoommtg:`, `slack:` …) ask once per site and kind of link; the site
  panel resets the answers. A background page can’t ask. Mail, phone, message and FaceTime links open directly.
- **Hardening** (Settings › Privacy & blocking › Security › WebKit restrictions, or per site): `noJIT` runs JavaScript without the JIT
  (macOS 26.4+), `lockdown` is WebKit Lockdown Mode. JavaScript itself stays on by default;
  switch it off globally or per site.
- **Forget on quit** (Settings › Privacy & blocking › Site data, off): deletes every site's cookies and
  storage at quit except the domains in *Except* (default google.com, youtube.com).
- **Passwords** (Settings › Passwords): Bitwarden built in (the official Bitwarden SDK runs
  in-process; bitwarden.com, bitwarden.eu, or a self-hosted Bitwarden or Vaultwarden server —
  pick *Self-hosted* in the login sheet and enter its address) and Apple Passwords. Focusing a
  sign-in field drops a picker under it — *Log in to Bitwarden…* / *Unlock Bitwarden…*, then
  the logins Bitwarden matches to the frame (its URI match rules and equivalent domains),
  this host's own first, then *Other logins on* the domain, URI-rule and equivalent-site
  matches under their own headings; within each, the account the page already shows, then the
  login last filled here, favorites, name. Rows show the site's icon, name, username and where
  the login is saved when that isn't this host. A login for this very host is preselected, so
  **↩** fills it; otherwise ↩ stays the page's until ↓ picks a row. Typing in the username
  field narrows the list (and takes the selection away); ↑ ↓ esc work while it is up.
  **⌘\\** offers logins on demand; again (or *Search Bitwarden…*) searches the whole vault by
  name, username or site. Filling a login saved for another site asks first (*Fill Once*;
  the login isn't changed). Picking fills
  username and password (never submits), asks for the master password first on re-prompt
  logins, and, with **Copy one-time code after filling** (off by default), copies the TOTP code
  if there is one and the password was filled. A one-time code field (`autocomplete="one-time-code"`,
  a field named or labelled for an authenticator code, one-digit boxes, or a short numeric field
  in a form that asks for "the code") lists the page's logins that have a TOTP code; picking one
  fills the current code (a digit per box for split fields). On focus that list appears only
  when there are codes to offer (or, locked, on a field marked `one-time-code`); **⌘\\** always
  offers it. Which login was last filled is kept per
  profile (IDs and times only) for the ordering. Two-step login takes authenticator, email and YubiKey OTP codes; for Duo or
  security keys log in with a personal API key. The encrypted vault is cached in the profile,
  so unlocking works offline, and syncs when the server reports a change. Keys stay in memory
  (with **Unlock with Touch ID**, also sealed to the Secure Enclave and opened by Touch ID or the
  login password); Edit › Lock Bitwarden, 15 idle minutes (*Lock when idle for*), quit,
  sleep or screen lock drops them from memory.
  *Apple Passwords…* opens a native sheet with the system AutoFill picker and
  fills what you choose there. Settings › Passwords turns either off.
- **Passkeys** come from Bitwarden: a site's passkey sign-in or registration opens a native
  sheet (choose the passkey, or the login to save a new one in) and Touch ID or the login
  password; Bitwarden's SDK checks the site against its origin and signs. New passkeys are
  saved to the server before the site gets them. Passkey autofill (a site's conditional
  request with an `autocomplete="… webauthn"` field) lists the site's passkeys at the top of
  the login picker; picking one asks for Touch ID and signs in. Requests Bitwarden can't serve
  (no passkey for the site, Bitwarden off, conditional registration) go to WebKit.

## Blocking and video sites

- **Ad blocker**: AdGuard Base + Tracking Protection (Safari-optimized lists, converted
  by AdGuard's SafariConverterLib into WebKit content rules) plus AdGuard Scriptlets and
  cosmetic rules for sites such as YouTube. Settings › Privacy & blocking › Filter lists picks lists (toggling one
  rebuilds), toggles the advanced rules; the site panel turns the blocker off per site.
  **AdGuard Cookie Notices** (off by default) hides consent banners and clicks some away —
  often "reject", sometimes "accept"; it goes off with the site's blocker.
- **Twitch emotes**: BTTV, FFZ and 7TV emotes render in twitch.tv chat (Settings › Pages & media › Twitch chat:
  per provider, animated or still, or off).
- **YouTube video stills** (Settings › Pages & media › Media, on): thumbnails show one of the
  stills YouTube generates from the video (the middle of its three, at the smallest size that
  matches the card: `sd2` for grid cards, `hq2` if an old video has none, and `mq2` for the
  sidebar on a Retina screen) instead of the uploader's image. *Original* on a hovered
  thumbnail swaps back. A WebKit rule list stops the uploader's card images downloading first
  (WebKit fetches an image before a page script can swap it). Same files as Clickbait Remover
  and DeArrow's fallback; no third-party service.

## Agents

An agent such as Claude Code or Codex can work in a tab that you share with it. Tell it about angl once:

```sh
claude mcp add --scope user angl -- /Applications/angl.app/Contents/MacOS/angl --mcp
codex mcp add angl -- /Applications/angl.app/Contents/MacOS/angl --mcp
```

For an agent on another computer, put `ssh YOUR-MAC` before the path. With a profile, add `--profile NAME`.

Then choose *Share Tab with Agents* on the page you mean, and ask. An agent can't ask for a tab by itself.

- **What it gets:** this one tab, while it is on this one host (`www.` or not). Elsewhere the share pauses until the
  tab is back; choosing the command there shares that site instead. Your other tabs, history, cookies and
  Bitwarden vault stay out of reach.
- **What it can do:** read the page as text, as an article or as a picture, see what you have selected, click, fill in fields, scroll,
  and open other pages of the site. On that site it acts as you, so share only what you would let it do.
- **What it can't:** see what is in a form's fields, only whether something is; fill in those for passwords, codes and cards, which
  angl recognises by their type and name; see into embedded frames, choose files, or run scripts. Until the page rests after a step of the agent, angl also stops the tab from opening another site, tab, app or
  download, so signing in through another site is a step for you.
  What a page shows as ordinary text, as in an editor or a summary of your order, is visible to it.
- **Seeing and stopping it:** a bar above the page names the site and the last thing it did. *Stop*, the same command, closing or
  unloading the tab, quitting, or 30 minutes without use end the share. Every program that runs as you on the Mac
  could use the tab until then.
- A website can write text meant to mislead an agent. angl tells agents to treat pages as data, but can't make them.

## Appearance and accessibility

- **Focus mode** ⇧⌘\ hides the chrome; ⇧⌘L (or the sidebar button next to the traffic
  lights) hides the sidebar; hover the left edge to peek. Appearance sets the edge catch
  width (0 turns peeking off), peek/hide delays, and whether the Space selector sits
  at the top or bottom of the sidebar.
- **Keyboard and VoiceOver**: ⇧⌘E puts the keyboard in the tab tree, where an accent outline
  marks the row the arrow keys are on. VoiceOver reads and presses the sidebar buttons, the
  address pill, Space squares, pinned tabs, favourites and palette rows, hears toasts, and
  names the window after its page. On angl:// pages every field and icon button has a name
  and page toasts are announced. The default text colours read at 4.5:1 or better on the
  chrome's backgrounds, and a toast whose colour wouldn't (a theme's own) is drawn in the
  secondary text colour; longer toasts stay up longer (up to 5 s). With macOS Increase
  Contrast on, muted text, secondary text and hairlines are raised to 4.5:1, 7:1 and 3:1
  against the theme's backgrounds (chrome and angl:// pages); Reduce Motion stops the
  sidebar peek sliding and page transitions.
- **Window outline** (Appearance): none (default) leaves the edge to macOS, seam colours
  the sidebar divider, content insets the page in a rounded frame. Colour: accent, border,
  active container or custom; width and active/inactive opacity are adjustable. Hairlines follow the theme’s
  foreground and background. Set `"color": {"border": "#rrggbb"}` to choose a specific colour.
- **Settings › Appearance** lets you choose Dark, Light or System, which follows macOS.
  Pick white, blue, cyan, yellow, pink or a custom accent. In light mode angl darkens pale
  accents until links reach 4.5:1 contrast. In `theme.json`, `colorLight` overrides light
  colours and `color` sets dark colours. Only the accent and Space colours carry over to
  light. Open angl:// pages restyle without reloading.
- **Liquid Glass** in Appearance uses native macOS material for the sidebar, address fields
  and floating panels on macOS 26 and later. Turn it off for solid surfaces. Reduce
  Transparency and Increase Contrast also select solid surfaces.

## Sessions and browser pages

- **Snapshots** (⇧⌘S, automatic every 10 min) save every window, Space and tab;
  `angl://snapshots` restores them. ⇧⌘O hands the page to another installed browser.
- Pages: `angl://settings`, `spaces` (Spaces and Containers), `sites`, `history` (⌘Y), `downloads` (⌘⌥L),
  `snapshots`, `about` (profiles, import from Safari/Chrome/Search, keys).
- **Settings** (⌘,) is one searchable page: ⌘F or / searches every label, description and value,
  *Modified* shows only what differs from the defaults, and each row's ⋯ resets it and shows its
  default. Web Inspector attaches only to tabs you open it on (⌥⌘I) unless *Inspectable tabs* is on.
- **Downloads** (⌥⌘L) filters by filename, source URL and status. Copy the original link or
  remove a finished entry with × to keep the file on disk.
- **History** (⌘Y) lists visits newest first, grouped by day, with Archive and Closed tabs
  beside it. ↓ from the search box walks the rows, ⌫ forgets the focused one, ⎋ returns
  to search. The palette's `h ` filter ranks the same history by frecency instead.
- **Speed**: on AC power pages render at the display's refresh rate (120 Hz on ProMotion)
  instead of WebKit's 60 Hz default; on battery WebKit's default stays (an open tab follows a
  power change the next time it is shown). While you type in the address box, angl opens the
  connection to where Return would go (the search engine, or a page from history or
  bookmarks), so the page starts sooner.
- `>Make angl the Default Browser` registers angl for http/https.

## Files

| Path | What |
|---|---|
| `~/.config/angl/theme.json` | colours, fonts, sizes (live-reloaded) |
| `~/.config/angl/settings.json` | any subset of the settings |
| `~/.config/angl/keys.json` | `{"tab.new": "cmd+t", "tab.mute": ""}`; ids on `angl://about` |
| `~/.config/angl/css/_global.css`, `<host>.css` | user CSS for every page / one site |
| `~/.config/angl/css/_angl.css` | CSS for angl's own pages |
| `~/Library/Application Support/angl/<profile>/` | session, history, workspaces, sites, snapshots, lists |

Profiles are separate instances: `open -na angl --args --profile NAME`.

## Limits

- Passkeys are Bitwarden's only: iCloud Keychain passkeys, phone (QR) sign-in and hardware
  security keys need an entitlement Apple grants browsers on request.
- Reader and Copy Page as Markdown see the main document only: frames, video and form contents are left
  out. On pages that aren't articles they may choose too much or too little; select text to copy
  exactly that.
- No extensions. Volume only attenuates, and only the page's
  audio/video elements (not WebAudio or detached `Audio()` objects); mute covers everything.
- Night audio covers Media Source video with one audio stream at 1× speed. Other media
  (progressive files, native HLS, page Web Audio), DRM, Media Source in workers, other speeds and
  codecs WebCodecs can't decode play uncompressed; the switch back is immediate.
  Compression is per video, not one mix of the tab. Per-site volume is applied before compression.
  WebKit starts the audio context only after a click or key press on the page. The audio context's
  rate follows the page's first stream; a later stream at another rate is resampled.
- YouTube video stills are YouTube's own picks, not the midpoint (measured at 25–39 % into the
  video): an exact frame needs a watch-page fetch per video for the storyboard, which tops out at
  320×180. Live streams, Shorts, the watch page's player image and brand-new uploads whose stills
  don't exist yet keep the uploader's thumbnail.
- Geolocation and notification prompts are not offered.
- Apple Passwords has no API for third-party browsers: the picker is the system AutoFill
  sheet, without site matching, no saving of new logins, and no verification codes (only
  Safari and Apple's iCloud Passwords extension for Chrome, Edge and Firefox fill those).
- Cookie notices and other advanced rules run only for the page's own site: consent dialogs
  inside third-party frames (Sourcepoint, TrustArc…) are hidden from the page side at best.
  Extended selectors (`:has-text`, `:xpath`, `:upward`) are not supported, and banners in
  shadow DOM are out of reach.

## Build and release

[Build from source](../README.md#build-from-source) to run a local copy. To replace the installed app, add `--install` to the bundle command.

`bundle.sh` builds the Bitwarden SDK bridge (`scripts/bitwarden.sh`: `bitwarden/` →
`build/bitwarden/libangl_bitwarden.a`), builds release, compiles the filter lists (daily), compiles the icon
(`packaging/AppIcon.icon`, an Icon Composer vector, via `actool` into `Assets.car` + `.icns`),
assembles `build/angl.app`, signs it with hardened runtime (`ANGL_SIGN_IDENTITY`, default the
maintainer's Developer ID) and with `--install` replaces `/Applications/angl.app`.

`scripts/blood.sh` builds the two [Blood](https://blood-lang.org) programs behind Reader and Copy Page as Markdown
(`blood/` → `Contents/Helpers`). `angl-markdown` finds the article in a page's HTML with Blood Browser's
extractor; `angl-article` turns Markdown into HTML with Blood's `md` package. They can use only
standard input and output, which the compiler checks, and angl runs each page through a new process in a sandbox
without files or network. `reader.js` then builds the article from a short list of tags.

`angl --mcp` is an [MCP](https://modelcontextprotocol.io) server on its standard streams. It passes each call to the app over a
socket in `~/Library/Application Support/angl/<profile>/agent`, a folder only you can enter, and the app listens there only
while a tab is shared. `agent.js` does the work in the page and checks the site itself each time.

Converting and compiling the lists into WebKit content rules (on first launch after they change,
and on every list update) runs in a short-lived `angl --lists` child process, so its several
hundred MB peak never lands in the browser's own footprint.

### Releases

Published builds go through the maintainer's shared `mac-releases` pipeline (`release.py build angl`
→ `notarize` → `draft` → `publish`), which runs `scripts/build-release.py`: the same bundle with the
release version and build number and a secure timestamp, then Apple notarization and a stapled
ticket. Tags are `vVERSION` and match `VERSION`.

### Credits

The original interface was inspired by dacctal’s LibreWolf setup with Sidebery and userChrome.

## Licence

[GPL-3.0](../LICENSE).

The blocker uses AdGuard SafariConverterLib and vendors AdGuard Scriptlets, both GPLv3
(licences and notices in `Resources/web/inject/*.LICENSE`, `*.NOTICE`), so angl builds are GPLv3.
Reader's extractor (`blood/markdown/extract`) comes from [Blood Browser](https://github.com/context-dot-dev/blood-browser)
by Context.dev, whose `html`, `css`, `dom` and `base` packages it builds on, all under the MIT licence, as is Blood itself (`blood-browser.LICENSE`, `blood.LICENSE` and `blood.NOTICE` in
`Resources/web/inject`).
The Bitwarden bridge links the Bitwarden SDK crates under their GPL-3.0 option
(`GPL-3.0-only OR LicenseRef-Bitwarden-SDK`); the build sets `bitwarden_ensure_non_commercial`,
which makes any crate without the GPL option a compile error.
