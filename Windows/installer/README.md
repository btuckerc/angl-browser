# angl setup for Windows 11 x64

Close angl, run the MSI and select **Install**. Launch **angl** from Start.
Setup targets the current Windows account and keeps your default browser.
To open web links with angl, go to **Settings → Apps → Default apps → angl**
and select it for HTTP and HTTPS. The MSI checks for Microsoft's
[WebView2 Evergreen Runtime](https://learn.microsoft.com/en-us/microsoft-edge/webview2/concepts/distribution).
If needed, [install the runtime](https://developer.microsoft.com/microsoft-edge/webview2/)
and reopen setup.

To remove angl, close it and use **Settings → Apps → Installed apps → angl →
Uninstall**. Setup owns five files in `%LOCALAPPDATA%\angl Browser`, a Start
shortcut and the app's current-user registration values. The installed and
portable copies share the separate `%LOCALAPPDATA%\angl` browser profile.
Uninstalling keeps that profile.

## Build and verify

Use the [Windows build prerequisites](../README.md) plus the x64 .NET 8
runtime for WiX. From the repository root in PowerShell, run

```powershell
.\Windows\build.ps1 -Target Package
.\Windows\installer\build.ps1
```

The second command reuses the release folder so the portable ZIP and MSI
carry the same executable, README and licenses. It fetches
[WiX 5.0.2](https://www.nuget.org/packages/wix/5.0.2) and its
[UI extension](https://www.nuget.org/packages/WixToolset.UI.wixext/5.0.2)
from NuGet, verifies each archive against the pinned SHA-256 digest, then
extracts the tools locally in `Windows\build\installer`. The final unsigned
`angl-<version>-windows-x64.msi` and `.msi.sha256` appear in `Windows\build`.
WiX generates new package identifiers on rebuild, so the checksum applies
to that specific MSI.

The build runs Windows Installer validation. Two warnings are expected.
ICE61 reflects the choice to let another build of the same three-part version
replace the installed build. ICE91 reports the fixed per-user location.
The MSI has per-user scope only. Older versions are blocked.

The verifier decompiles the MSI and checks its per-user scope, Start
shortcut, [Default Apps registration](https://learn.microsoft.com/en-us/windows/apps/develop/launch/launch-default-apps-settings),
quoted HTTP and HTTPS launch command, and removal rules. It extracts the
embedded cabinet and compares each file to the release folder by SHA-256.
These checks leave the machine's apps and associations untouched. Interactive
setup, Windows Settings visibility, upgrades and uninstall still require a
disposable Windows test account or VM.
