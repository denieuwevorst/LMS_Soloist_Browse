param(
    [Parameter(Mandatory = $true)]
    [string] $SpotOnRoot,
    [Parameter(Mandatory = $true)]
    [string] $SoloistRoot,
    [Parameter(Mandatory = $true)]
    [string] $Destination
)

$ErrorActionPreference = 'Stop'
$destinationRoot = (Resolve-Path $Destination).Path

function Import-TextFile([string] $Source, [string] $Target) {
    $content = Get-Content -Raw -LiteralPath $Source
    $content = $content.
        Replace('Plugins::SpotOn', 'Plugins::SoloistBrowse').
        Replace('plugin.spoton', 'plugin.soloistbrowse').
        Replace("'spoton'", "'solobrowse'").
        Replace('SPOTON', 'SOLOISTBROWSE').
        Replace('SpotOn', 'SoloistBrowse').
        Replace('spoton', 'soloistbrowse')
    $parent = Split-Path -Parent $Target
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
    [IO.File]::WriteAllText($Target, $content, [Text.UTF8Encoding]::new($false))
}

$spotOnPlugin = Join-Path $SpotOnRoot 'Plugins\SpotOn'
$apiTarget = Join-Path $destinationRoot 'API'
Get-ChildItem (Join-Path $spotOnPlugin 'API\*.pm') | ForEach-Object {
    Import-TextFile $_.FullName (Join-Path $apiTarget $_.Name)
}

foreach ($name in @('DisplayFormat.pm', 'MenuCopy.pm')) {
    Import-TextFile (Join-Path $spotOnPlugin $name) (Join-Path $destinationRoot $name)
}

$vendorTarget = Join-Path $destinationRoot 'Vendor\Protocol\WebSocket'
$vendorRoot = Join-Path $spotOnPlugin 'Vendor\Protocol\WebSocket'
Get-ChildItem $vendorRoot -Recurse -File | ForEach-Object {
    $relative = $_.FullName.Substring($vendorRoot.Length).TrimStart('\')
    Import-TextFile $_.FullName (Join-Path $vendorTarget $relative)
}

Import-TextFile (
    Join-Path $spotOnPlugin 'Unified\SoloistWS.pm'
) (
    Join-Path $destinationRoot 'SoloistWS.pm'
)
Import-TextFile (
    Join-Path $spotOnPlugin 'Unified\WsPortFile.pm'
) (
    Join-Path $destinationRoot 'WsPortFile.pm'
)

$shimSource = Join-Path $SoloistRoot 'contrib\experimental-pcm-shim'
$shimTarget = Join-Path $destinationRoot 'contrib\pcm-shim'
New-Item -ItemType Directory -Force -Path $shimTarget | Out-Null
foreach ($name in @('pulse_shim.c', 'Makefile', 'README.md', 'check-symbols.sh')) {
    Copy-Item -LiteralPath (Join-Path $shimSource $name) -Destination (
        Join-Path $shimTarget $name
    ) -Force
}

$licenseTarget = Join-Path $destinationRoot 'LICENSES'
New-Item -ItemType Directory -Force -Path $licenseTarget | Out-Null
Copy-Item -LiteralPath (Join-Path $SpotOnRoot 'LICENSE') -Destination (
    Join-Path $licenseTarget 'SPOTON-MIT.txt'
) -Force
Copy-Item -LiteralPath (Join-Path $SoloistRoot 'LICENSE') -Destination (
    Join-Path $licenseTarget 'LMS-SOLOIST-MIT.txt'
) -Force
