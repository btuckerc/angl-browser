# angl for Windows

A native x64 browser with tree tabs, Spaces and a keyboard palette. The app
uses Win32 and the Microsoft Edge WebView2 Evergreen Runtime. Your data is
separate from Microsoft Edge, even when both use the same Chromium version.

## Start

Extract the entire ZIP and open **angl.exe**. This portable build requires no
installer or administrator access. It targets 64-bit Windows 11. If the
runtime is missing or out of date, install Microsoft's
[WebView2 Evergreen Runtime](https://developer.microsoft.com/microsoft-edge/webview2/)
and restart angl. The runtime updates separately from the angl executable.

The optional per-user MSI installs a Start menu shortcut and registers angl
as an HTTP and HTTPS browser candidate. Windows **Settings → Apps → Default
apps** controls your default. Removing the MSI leaves your browser data intact.

You can also pass one HTTP or HTTPS URL on the command line. Another launch
with the same profile directs the link to a new tab in the existing window.
A plain launch restores the active Space and tab. Remaining pages are only
loaded on selection. A restored page reloads its address, so session restore
does not recover form content or the page's back/forward list.

## Browse

| Action | Keys |
| --- | --- |
| New tab, edit current address, commands | Ctrl+T, Ctrl+L, Ctrl+K |
| Open a child tab | Ctrl+Shift+L, or Ctrl+Enter in the address field |
| Switch tabs | Ctrl+Tab, Ctrl+Shift+Tab, Ctrl+1…8, Ctrl+9 for the last |
| Parent or first child | Ctrl+Alt+Up, Ctrl+Alt+Down |
| Close tab, close branch, reopen | Ctrl+W, Ctrl+Alt+W, Ctrl+Shift+T |
| Search tabs, bookmarks, history | Ctrl+Shift+A, Ctrl+Shift+O, Ctrl+H |
| Add or remove bookmark | Ctrl+D |
| Go back or forward, reload | Alt+Left, Alt+Right, Ctrl+R |
| Find, print, downloads | Ctrl+F, Ctrl+P, Ctrl+J |
| Copy address, mute tab | Ctrl+Shift+C, Ctrl+M |
| Site controls, toggle JavaScript | Ctrl+Shift+I, Ctrl+Shift+J |
| Zoom in, zoom out, reset | Ctrl++, Ctrl+-, Ctrl+0 |
| Switch Space, open private Space | Alt+1…9, Ctrl+Shift+N |
| Toggle sidebar, browser menu | Ctrl+S, F10 |

Type an address or search with DuckDuckGo. Search shortcuts are `g ` for
Google, `d ` for DuckDuckGo, `w ` for Wikipedia, `gh ` for GitHub, `yt ` for
YouTube and `k ` for Kagi. No search suggestions are sent as you type.
Use `t `, `b `, `h ` or `c ` to search open tabs, bookmarks, history or closed
tabs. Use `>` for commands. Up and Down select results. Right at the end
of the input copies a result's address into the field. Shift+Delete removes
the selected bookmark, history entry or closed tab. Select another result
before deleting again. Use Ctrl+X to cut search text. Escape dismisses the list.

For sites that change the address without loading a new document, history
searches the current title and one earlier title from the same visit. Sites
can change a title before or after changing the URL. An “On entry” match
shows which title was visible during the transition beside the destination's
own title. These results follow direct matches. Deleting a history entry
also removes its label from the next transition.

Open a link in another tab to make it a child. Click the chevron to fold a
branch. Drag a row onto another tab to re-parent it, or to the empty area
below the list to promote it to the top level. Middle-click a row to close
it. Right-click for pinning, duplication and branch actions. Closing a parent
promotes its children. A pinned tab is a root and its children stay in the tree.

## Spaces and privacy

* The **+** beside the Space name creates a Space with its own WebView2
  container. Use the Space menu to share cookies and site storage with the
  current Space instead. History, bookmarks and site preferences are shared
  across regular Spaces. Removing a Space leaves the container files on disk.
  To sign out, use **Site controls → Clear container site data** before removal.
  This affects every Space that shares that container.
* A private Space uses WebView2 InPrivate. Its tabs, closed tabs, visits and
  site preferences are excluded from angl's saved session. Close the private
  Space or its last tab to end the session. Downloads and clipboard content
  remain. Private browsing does not hide activity from sites or networks.
* The site menu controls JavaScript and ad/tracker blocking for an exact
  hostname and reloads the current page. Reload other open tabs of the site
  for changed JavaScript settings to take effect. The bundled list covers
  selected hosts on HTTP(S) subresource requests originating from documents.
  Top-level pages, embedded documents, shared workers and service workers are
  outside this filter. It is a smaller blocker than the macOS version.
* The browser menu can toggle removal of common tracking parameters from
  typed, launched and copied links. **Clear history** clears angl's recorded
  visits and closed tabs. It does not erase open tabs, bookmarks, WebView2
  profile data or downloads. Site storage can be cleared separately.
* The app exposes no WebView2 host objects or native messaging bridge to
  websites. It does not integrate with a password vault. WebView2 password
  autosave and general autofill are disabled in this build.
* The browser profile lives under `%LOCALAPPDATA%\angl`. It contains
  `session.sqlite` and the `WebView2` data directory. To use a separate
  profile, set `ANGL_PROFILE_DIR` to an absolute path in your process before
  launch. Back up the whole folder with the browser closed.

## Build and test

From the repository root, use PowerShell, Visual Studio 2022 with the C++ x64
build tools, and Windows SDK 10.0.26100 or newer. The build uses `VERSION`,
`LICENSE` and `Shared/hosts.txt` from the repository. It fetches the pinned
Microsoft.Web.WebView2 SDK from NuGet and verifies its SHA-256 before extraction.
The loader and C++ runtime are linked statically. The engine, WinSQLite and
Windows UI libraries come from the machine.

```powershell
.\Windows\build.ps1 Test
.\Windows\build.ps1
.\Windows\build.ps1 Smoke
.\Windows\tests\smoke.ps1
.\Windows\build.ps1 Package
```

Use an interactive Windows login for the smoke test. It opens an isolated,
never-activated desktop and a fresh profile under `Windows/build/smoke-*`.
Local test responses exercise real WebView2 navigation, JavaScript, content
filtering, a child POST form, cookies and local storage across Spaces, private
data handling and lazy restore. The instrumented `angl-smoke.exe` and its
test-only flags are excluded from the release. The packaged ZIP and its hash
are under `Windows/build/`. No application files are installed by these commands.

## License

[angl source](https://github.com/btuckerc/angl-browser) is GPL-3.0. The ZIP
includes the GPL text and the Microsoft WebView2 SDK license and notices.
