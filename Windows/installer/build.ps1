# Build from the package directory created by Windows/build.ps1 -Target Package.
# All tools stay in Windows/build. Neither the SDK nor WiX is installed globally.
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Push-Location $PSScriptRoot
try {
    $version = (Get-Content -Raw ..\..\VERSION).Trim()
    if ($version -notmatch '^\d+\.\d+\.\d+$') { throw 'Invalid VERSION' }
    $name = "angl-$version-windows-x64"
    $out = (Resolve-Path '..\build').Path
    $payload = Join-Path $out $name
    $exe = Get-Item -LiteralPath "$payload\angl.exe"
    if ($exe.VersionInfo.ProductVersion -ne $version) { throw 'Version mismatch. Rebuild the Windows package.' }
    $tools = Join-Path $out 'installer'
    New-Item -ItemType Directory -Force $tools | Out-Null

    function Expand-AnglTool([string]$Id, [string]$SHA256) {
        $archive = "$tools\$Id.5.0.2.nupkg"
        if (!(Test-Path -LiteralPath $archive)) {
            & curl.exe -fsSL --retry 3 "https://api.nuget.org/v3-flatcontainer/$Id/5.0.2/$Id.5.0.2.nupkg" -o "$archive.tmp"
            if ($LASTEXITCODE -ne 0) { throw "Could not download $Id" }
            Move-Item -Force "$archive.tmp" $archive
        }
        if ((Get-FileHash -Algorithm SHA256 -LiteralPath $archive).Hash -ne $SHA256) { throw "Checksum mismatch for $Id" }
        & tar.exe -xf $archive -C $tools
        if ($LASTEXITCODE -ne 0) { throw "Could not extract $Id" }
    }
    Expand-AnglTool wix f30ef0c74e2a986126539c5780be93ac24e8136eaf723b1937b26272703ae173
    Expand-AnglTool wixtoolset.ui.wixext 5ef2c707614b9f70b6bbadd2d4abcb4124efee215e9b16bfbc80113079a604c7
    $wix = "$tools\tools\net6.0\any\wix.exe"
    $msi = "$tools\$name.msi"
    & $wix build angl.wxs -arch x64 -d "Version=$version" -d "Payload=$payload" -culture en-US `
        -ext "$tools\wixext5\WixToolset.UI.wixext.dll" -pdbtype none -intermediateFolder "$tools\obj" -o $msi
    if ($LASTEXITCODE -ne 0) { throw 'Could not build angl MSI' }
    & .\verify.ps1 -Wix $wix -Msi $msi -Payload $payload
    Move-Item -Force $msi "$out\$name.msi"
    $msi = "$out\$name.msi"
    $hash = (Get-FileHash -Algorithm SHA256 $msi).Hash.ToLowerInvariant()
    "$hash  $name.msi" | Set-Content -Encoding ascii "$msi.sha256"
    Get-Content "$msi.sha256"
} finally {
    Pop-Location
}
