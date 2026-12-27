# Inspect the compiled database and embedded cabinet without running setup.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Wix,
    [Parameter(Mandatory)][string]$Msi,
    [Parameter(Mandatory)][string]$Payload
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# Keep the per-user and same-version warnings visible. See README.md.
& $Wix msi validate $Msi
if ($LASTEXITCODE -ne 0) { throw 'Windows Installer validation failed' }
# Summary properties 7 and 15 describe the platform and source flags.
# A compressed package (2) with the non-elevated bit (8) has value 10.
$engine = New-Object -ComObject WindowsInstaller.Installer
$summary = $engine.SummaryInformation((Resolve-Path -LiteralPath $Msi).Path, 0)
try {
    if ($summary.Property(7) -ne 'x64;1033' -or $summary.Property(15) -ne 10) {
        throw 'Expected a compressed x64 per-user MSI without elevation'
    }
} finally {
    [void][Runtime.InteropServices.Marshal]::ReleaseComObject($summary)
    [void][Runtime.InteropServices.Marshal]::ReleaseComObject($engine)
}
$work = Join-Path (Split-Path $Msi) ([guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $work | Out-Null
try {
    & $Wix msi decompile $Msi -x "$work\files" -o "$work\package.wxs"
    if ($LASTEXITCODE -ne 0) { throw 'Could not extract MSI' }
    [xml]$xml = Get-Content -Raw -LiteralPath "$work\package.wxs"
    $ns = New-Object System.Xml.XmlNamespaceManager $xml.NameTable
    $ns.AddNamespace('w', 'http://wixtoolset.org/schemas/v4/wxs')
    function Assert-AnglRows([string]$Path, [int]$Count = 1) {
        if ($xml.SelectNodes($Path, $ns).Count -ne $Count) { throw "Unexpected MSI rows for $Path" }
    }
    Assert-AnglRows '//w:Package[@Scope="perUser"]'
    Assert-AnglRows '//w:Show[@Dialog="InstallAngl"]'
    Assert-AnglRows '//w:Media[@EmbedCab="yes"]'
    Assert-AnglRows '//w:CustomAction | //w:RemoveFile | //w:RemoveRegistryKey | //w:Property[@Id="ALLUSERS"]' 0
    Assert-AnglRows '//w:RemoveFolder'
    Assert-AnglRows '//w:RemoveFolder[@Directory="INSTALLFOLDER" and @On="uninstall"]'
    Assert-AnglRows '//w:Shortcut[@Directory="ProgramMenuFolder" and @Target="[#AnglExe]"]'
    Assert-AnglRows '//w:RegistryValue[@Root!="HKCU"]' 0
    $registered = 'Software\Clients\StartMenuInternet\angl\Capabilities'
    Assert-AnglRows "//w:RegistryValue[@Key='Software\RegisteredApplications' and @Name='angl' and @Value='$registered']"
    foreach ($scheme in 'http','https') {
        Assert-AnglRows "//w:RegistryValue[@Key='$registered\URLAssociations' and @Name='$scheme' and @Value='Angl.WebURL']"
    }
    $command = '"[#AnglExe]" "%1"'
    Assert-AnglRows "//w:RegistryValue[@Key='Software\Classes\Angl.WebURL\shell\open\command' and @Value='$command']"
    foreach ($row in $xml.SelectNodes('//w:RegistryValue', $ns)) {
        if ($row.Key -notmatch '^Software\\(Clients\\StartMenuInternet\\angl(\\|$)|Classes\\Angl\.WebURL(\\|$)|angl\\Setup$|RegisteredApplications$)') {
            throw "Unexpected registry key $($row.Key)"
        }
    }

    $allFiles = '//w:StandardDirectory[@Id="LocalAppDataFolder"]/w:Directory[@Name="angl Browser"]/w:Component[@Bitness="always64"]/w:File'
    Assert-AnglRows '//w:File' 5
    Assert-AnglRows $allFiles 5
    $payloadFiles = @(Get-ChildItem -LiteralPath $Payload -File)
    if ($payloadFiles.Count -ne 5) { throw "Expected five files in $Payload" }
    foreach ($file in $payloadFiles) {
        $match = "$allFiles[@Name='$($file.Name)']"
        Assert-AnglRows $match
        $id = $xml.SelectSingleNode($match, $ns).Id
        if ((Get-FileHash -LiteralPath "$work\files\File\$id").Hash -ne (Get-FileHash -LiteralPath $file.FullName).Hash) {
            throw "MSI payload differs for $($file.Name)"
        }
    }
    Write-Host 'Verified per-user MSI, Start shortcut, HTTP/HTTPS registration and embedded payload.'
} finally {
    Remove-Item -LiteralPath $work -Force -Recurse
}
