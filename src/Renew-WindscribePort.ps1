[CmdletBinding()]
param([switch]$Force)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'QBitWindscribe.psm1') -Force
$config = Get-QbwConfig $PSScriptRoot

function Invoke-PortRenewalWithRetry([switch]$Force) {
    $deadline = (Get-Date).AddMinutes($config.RetryMinutes)
    while ($true) {
        try { return Invoke-PortRenewal $config -Force:$Force }
        catch {
            if (-not (Test-RetryableError $_) -or (Get-Date) -gt $deadline) { throw }
            Start-Sleep -Seconds 30
        }
    }
}

try {
    $result = Invoke-PortRenewalWithRetry -Force:$Force
    Write-QbwLog $config 'renew' $result
    Write-Output $result
} catch {
    $message = $_.Exception.Message
    Write-QbwLog $config 'renew' "ERROR: $message"
    Show-QbwNotification $config 'Windscribe port was not renewed' "$message Run install.bat again."
    exit 1
}
