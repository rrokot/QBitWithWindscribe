$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'QBitWindscribe.psm1') -Force
$config = Get-QbwConfig $PSScriptRoot

try {
    Repair-Connection $config | ForEach-Object { Write-QbwLog $config 'repair' $_ }
} catch {
    Write-QbwLog $config 'repair' "ERROR: $($_.Exception.Message)"
    exit 1
}
