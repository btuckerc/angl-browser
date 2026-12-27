# Run in an interactive Windows session. Creates and uses a fresh profile.
# Starts the instrumented binary on a separate, never-activated desktop.
$ErrorActionPreference = 'Stop'
$exe = (Resolve-Path "$PSScriptRoot\..\build\angl-smoke.exe").Path
$root = Join-Path (Split-Path $exe) ('smoke-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root | Out-Null
$old = $env:ANGL_PROFILE_DIR
try {
    $env:ANGL_PROFILE_DIR = $root
    Write-Output "Smoke data at $root"
    for ($pass = 1; $pass -le 3; $pass++) {
        $p = Start-Process -FilePath $exe -PassThru -Wait
        if ($p.ExitCode -ne 0) { throw "Smoke pass $pass exited with $($p.ExitCode)" }
        $report = Get-Content "$root\smoke.log"
        $report | Select-Object -Last 1
        if ($report[-1] -notmatch '^PASS:') { throw "Smoke pass $pass failed" }
        if ($pass -eq 3 -and $report[-1] -notmatch '^PASS: reloaded bookmarks') { throw 'Missing restart checks' }
    }
    Get-Content "$root\smoke.log"
} finally {
    $env:ANGL_PROFILE_DIR = $old
}
