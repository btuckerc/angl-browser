# Match ../Windows/build.cmd's x64 static CRT and WebView2 static loader.
param([string]$Sdk = "$PSScriptRoot\..\..\Windows\build\sdk-1.0.4370.26")
$ErrorActionPreference = 'Stop'
Push-Location $PSScriptRoot
$old = $env:CARGO_ENCODED_RUSTFLAGS
try {
    $lib = (Resolve-Path "$Sdk\build\native\x64").Path
    $hash = (Get-FileHash "$lib\WebView2LoaderStatic.lib").Hash
    if ($hash -ne '4548e52f78e651651b96b42640b1c75c22e66568c7ac2966bddda2be9d23e45e') {
        throw 'Wrong WebView2 SDK loader'
    }
    # Give the same SDK priority over the loader bundled by webview2-com-sys.
    $env:CARGO_ENCODED_RUSTFLAGS = @('-Ctarget-feature=+crt-static', "-Lnative=$lib") -join [char]31
    cargo build --release --locked --target x86_64-pc-windows-msvc
    if ($LASTEXITCODE -ne 0) { throw 'Rust build failed' }
    Get-FileHash target\x86_64-pc-windows-msvc\release\bare-rust.exe | Format-List
} finally {
    $env:CARGO_ENCODED_RUSTFLAGS = $old
    Pop-Location
}
