# Native x64 builds. Run from PowerShell on Windows with VS 2022 C++ Build Tools.
[CmdletBinding()]
param([ValidateSet('Build','Test','Smoke','Package')][string]$Target = 'Build')
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Push-Location $PSScriptRoot
try {
    $version = (Get-Content -Raw ..\VERSION).Trim()
    if ($version -notmatch '^\d+\.\d+\.\d+$') { throw 'Invalid VERSION' }
    $out = Join-Path $PSScriptRoot build
    New-Item -ItemType Directory -Force $out | Out-Null
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    $install = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if (!$install) { throw 'Install Visual Studio C++ x64 build tools and the Windows SDK.' }
    $vsdevcmd = Join-Path $install 'Common7\Tools\VsDevCmd.bat'
    $setup = & cmd.exe /d /c "call `"$vsdevcmd`" -arch=amd64 -host_arch=amd64 -no_logo >nul && set"
    if ($LASTEXITCODE -ne 0) { throw 'VS developer environment unavailable' }
    foreach ($line in $setup) {
        if ($line -match '^([^=]+)=(.*)$') {
            [Environment]::SetEnvironmentVariable($Matches[1], $Matches[2], 'Process')
        }
    }
    $flags = @('/nologo','/std:c++20','/permissive-','/EHsc','/MT','/O2','/Gy','/Gw','/guard:cf',
               '/utf-8','/W4','/WX','/external:W0','/external:anglebrackets','/MP','/Zc:__cplusplus',
               '/DNOMINMAX','/DWIN32_LEAN_AND_MEAN','/DUNICODE','/D_UNICODE','/Isrc','/Ibuild','/Fo:build\')
    $link = @('/link','/INCREMENTAL:NO','/OPT:REF','/OPT:ICF','/guard:cf','/DYNAMICBASE','/HIGHENTROPYVA',
              '/NXCOMPAT','/CETCOMPAT','/Brepro','user32.lib','ole32.lib','oleaut32.lib','shell32.lib',
              'shlwapi.lib','advapi32.lib','version.lib','winsqlite3.lib','urlmon.lib')
    $core = @('src\model.cpp','src\store.cpp')
    if ($Target -in @('Test','Package')) {
        & cl.exe @flags @core tests\model_tests.cpp /Fe:build\model-tests.exe @link
        if ($LASTEXITCODE -ne 0) { throw 'Model test compilation failed' }
        & .\build\model-tests.exe
        if ($LASTEXITCODE -ne 0) { throw 'Model tests failed' }
        & cl.exe @flags blocker\tests\domains.cpp /Fe:build\blocker-tests.exe @link
        if ($LASTEXITCODE -ne 0) { throw 'Blocker test compilation failed' }
        & .\build\blocker-tests.exe ..\Shared\hosts.txt
        if ($LASTEXITCODE -ne 0) { throw 'Blocker tests failed' }
        if ($Target -eq 'Test') { return }
    }
    $sdk = '1.0.4370.26'
    $sha = '1c0dacac84b70109b3fd42f90c53a0ba942abc3a87590d7a4e0ccd86e4a06cf4'
    $nupkg = "build\WebView2-$sdk.nupkg"
    if (!(Test-Path $nupkg)) {
        & curl.exe -fsSL --retry 3 "https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/$sdk/microsoft.web.webview2.$sdk.nupkg" -o "$nupkg.tmp"
        if ($LASTEXITCODE -ne 0) { throw 'WebView2 SDK download failed' }
        Move-Item -Force "$nupkg.tmp" $nupkg
    }
    if ((Get-FileHash -Algorithm SHA256 $nupkg).Hash -ne $sha) { throw "Checksum mismatch for $nupkg" }
    $lib = "build\sdk-$sdk"
    New-Item -ItemType Directory -Force $lib | Out-Null
    & tar.exe -xf $nupkg -C $lib LICENSE.txt NOTICE.txt build/native/include/WebView2.h build/native/x64/WebView2LoaderStatic.lib
    if ($LASTEXITCODE -ne 0) { throw 'SDK extraction failed' }
    @"
#define ANGL_VERSION_NUM $($version.Replace('.',',')),0
#define ANGL_VERSION "$version"
"@ | Set-Content -Encoding ascii build\version.h
    & rc.exe /nologo /I build /fo build\angl.res angl.rc
    if ($LASTEXITCODE -ne 0) { throw 'Resource compilation failed' }
    $flags += @("/external:I$lib\build\native\include")
    $link += @('/SUBSYSTEM:WINDOWS','/MANIFEST:EMBED','/MANIFESTINPUT:angl.manifest',
               'comctl32.lib','dwmapi.lib','gdi32.lib','windowscodecs.lib','msimg32.lib','uxtheme.lib',
               'psapi.lib',"$lib\build\native\x64\WebView2LoaderStatic.lib",'build\angl.res')
    $sources = @('src\main.cpp','src\shell.cpp','src\palette.cpp','src\browser.cpp','src\web.cpp','blocker\blocker.cpp')
    $program = 'angl'
    if ($Target -eq 'Smoke') {
        $program = 'angl-smoke'
        $flags += '/DANGL_SMOKE'
        $sources += 'tests\smoke.cpp'
    } else {
        $flags += @('/GL','/DNDEBUG')
        $link += '/LTCG'
    }
    & cl.exe @flags @core @sources "/Fe:build\$program.exe" @link
    if ($LASTEXITCODE -ne 0) { throw 'Browser compilation failed' }
    Get-FileHash "build\$program.exe" | Format-List Path,Hash

    if ($Target -eq 'Package') {
        $name = "angl-$version-windows-x64"
        $package = Join-Path $out $name
        if (Test-Path $package) { Remove-Item -Recurse -Force $package }
        New-Item -ItemType Directory -Path $package | Out-Null
        Copy-Item build\angl.exe, ..\LICENSE, README.md $package
        Copy-Item "$lib\LICENSE.txt" "$package\WebView2-LICENSE.txt"
        Copy-Item "$lib\NOTICE.txt" "$package\WebView2-NOTICE.txt"
        # The Windows PowerShell 5.1 Compress-Archive writes backslashes into
        # ZIP entry names. tar's ZIP writer emits portable forward slashes.
        & tar.exe -a -cf "$package.zip" -C $out $name
        if ($LASTEXITCODE -ne 0) { throw 'ZIP creation failed' }
        $hash = (Get-FileHash "$package.zip").Hash.ToLowerInvariant()
        "$hash  $name.zip" | Set-Content -Encoding ascii "$package.zip.sha256"
        Get-Content "$package.zip.sha256"
    }
} finally {
    Pop-Location
}
