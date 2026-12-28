[CmdletBinding()]
param([switch]$Check)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'QBitWindscribe.psm1') -Force
$config = Get-QbwConfig $PSScriptRoot

function Get-PortDescription($Port) {
    if (-not $Port) { return 'no forwarded port' }
    if (Test-SavedPortExpired $config) { return "port $Port has probably expired" }
    "port $Port"
}

function Start-BoundQBittorrent($Interface) {
    if (Get-QBittorrentProcess) {
        if (Test-QBittorrentConfigured $config $Interface) {
            return 'qBittorrent is already running through Windscribe.'
        }
        throw 'qBittorrent is running outside the VPN. Run install.bat again.'
    }
    Set-QBittorrentProfile $config $Interface.Name $Interface.Alias
    $port = Get-SavedPort $config
    $launch = @{ FilePath = $config.QBittorrentPath; WorkingDirectory = Split-Path $config.QBittorrentPath }
    if ($port) { $launch.ArgumentList = "--torrenting-port=$port" }
    Start-Process @launch
    "qBittorrent started through $($Interface.Alias), $(Get-PortDescription $port)."
}

function Assert-RequiredFile {
    foreach ($path in $config.QBittorrentPath, $config.ProfilePath, $config.WindscribeCli) {
        if (-not (Test-Path -LiteralPath $path)) { throw "File not found: $path" }
    }
}

function Get-ConnectionStatus {
    $interface = Get-WindscribeInterface $config
    if (-not $interface) { throw 'Windscribe is not connected.' }
    $port = Get-SavedPort $config
    [pscustomobject]@{ Port = $port; Note = Get-PortDescription $port; Adapter = $interface.Alias; Interface = $interface.Name }
}

function Wait-ForWindscribe {
    Write-QbwLog $config 'start' 'Checking the Windscribe connection.'
    $interface = Get-WindscribeInterface $config
    if (-not $interface) { Write-QbwLog $config 'start' 'Waiting for Windscribe to connect.' }
    while (-not $interface) {
        Start-Sleep -Seconds 3
        $interface = Get-WindscribeInterface $config
    }
    $interface
}

if ($Check) {
    Assert-RequiredFile
    return Get-ConnectionStatus
}
try {
    Assert-RequiredFile
    Write-QbwLog $config 'start' (Start-BoundQBittorrent (Wait-ForWindscribe))
} catch {
    Write-QbwLog $config 'start' "ERROR: $($_.Exception.Message)"
    Show-QbwNotification $config 'qBittorrent was not started' $_.Exception.Message
    exit 1
}
