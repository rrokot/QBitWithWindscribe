[CmdletBinding()]
param([switch]$Uninstall)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Import-Module (Join-Path $PSScriptRoot 'QBitWindscribe.psm1') -Force
Add-Type -AssemblyName System.Windows.Forms
[Windows.Forms.Application]::EnableVisualStyles()
$programName = 'QBitWithWindscribe'
$installDir = Join-Path $env:LOCALAPPDATA $programName
$startTaskName = 'qBittorrent with Windscribe'
$renewTaskName = 'Windscribe port renewal'
$repairTaskName = 'Windscribe connection repair'
$installedScripts = 'QBitWindscribe.psm1', 'Start-QBittorrent.ps1', 'Renew-WindscribePort.ps1', 'Repair-Connection.ps1'
$dataFiles = 'qbittorrent-path.txt', 'windscribe-session.dat', 'windscribe-port.txt', 'start.log', 'start.log.old',
    'renew.log', 'renew.log.old', 'repair.log', 'repair.log.old', 'notifications.log', 'notifications.log.old'

function Show-Message([string]$Text, [string]$Icon = 'Information', [string]$Buttons = 'OK') {
    $owner = New-Object Windows.Forms.Form -Property @{ TopMost = $true }
    try { [Windows.Forms.MessageBox]::Show($owner, $Text, $programName, $Buttons, $Icon) } finally { $owner.Dispose() }
}

function Open-LoginPage($Login) {
    try { Start-Process $Login.Page }
    catch { throw 'Could not open your browser. Choose a default browser in Windows settings and run install.bat again.' }
}

function Confirm-LoginRetry {
    (Show-Message 'The Windscribe login was not finished in time. Open the login page again?' 'Question' 'YesNo') -eq 'Yes'
}

function Connect-ThroughBrowser {
    do {
        $login = Request-BrowserLogin
        Open-LoginPage $login
        if (Wait-BrowserLogin $config $login) { return }
    } while (Confirm-LoginRetry)
    throw 'The Windscribe login was canceled. Run install.bat again to continue.'
}

function Register-HiddenTask([string]$Name, [string]$Script, [string]$Description, $Trigger, [timespan]$TimeLimit, [string]$WhenAlreadyRunning = 'IgnoreNew') {
    $conhost = Join-Path $env:SystemRoot 'System32\conhost.exe'
    $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $scriptPath = Join-Path $installDir $Script
    $hiddenRun = New-ScheduledTaskAction -Execute $conhost `
        -Argument "--headless `"$powershell`" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$scriptPath`""
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
        -MultipleInstances $WhenAlreadyRunning -ExecutionTimeLimit $TimeLimit
    $currentUser = New-ScheduledTaskPrincipal -UserId (Get-CurrentUserName) -LogonType Interactive
    Register-ScheduledTask -TaskName $Name -Description $Description -Action $hiddenRun -Trigger $Trigger `
        -Principal $currentUser -Settings $settings -Force | Out-Null
}

function Get-CurrentUserName {
    [Security.Principal.WindowsIdentity]::GetCurrent().Name
}

function New-NetworkConnectedTrigger {
    $eventTriggerClass = Get-CimClass -Namespace Root/Microsoft/Windows/TaskScheduler -ClassName MSFT_TaskEventTrigger
    $trigger = New-CimInstance -ClientOnly -CimClass $eventTriggerClass
    $trigger.Enabled = $true
    $trigger.Subscription = '<QueryList><Query Path="Microsoft-Windows-NetworkProfile/Operational"><Select>*[System[EventID=10000]]</Select></Query></QueryList>'
    $trigger
}

function Register-ProgramTask {
    $atLogon = New-ScheduledTaskTrigger -AtLogOn -User (Get-CurrentUserName)
    $dailyAtNoon = New-ScheduledTaskTrigger -Daily -At '12:00'
    $unlimited = [timespan]::Zero

    Register-HiddenTask -Name $startTaskName -Script 'Start-QBittorrent.ps1' -Trigger $atLogon -TimeLimit $unlimited `
        -Description 'Starts qBittorrent after Windscribe connects'
    Register-HiddenTask -Name $renewTaskName -Script 'Renew-WindscribePort.ps1' -Trigger @($atLogon, $dailyAtNoon) `
        -TimeLimit ([timespan]::FromMinutes(30)) -Description 'Renews the Windscribe port and passes it to qBittorrent'
    Register-HiddenTask -Name $repairTaskName -Script 'Repair-Connection.ps1' -Trigger (New-NetworkConnectedTrigger) `
        -TimeLimit ([timespan]::FromMinutes(5)) -WhenAlreadyRunning 'Queue' `
        -Description 'Repairs the qBittorrent connection after a VPN reconnect'
}

function Test-PortableAppsEdition([string]$QBittorrentPath) {
    $appFolder = Split-Path (Split-Path $QBittorrentPath)
    [bool]$appFolder -and (Test-Path -LiteralPath "$appFolder\AppInfo\Launcher")
}

function Assert-RequiredProgram {
    if (-not (Test-Path -LiteralPath $config.QBittorrentPath)) { throw 'qBittorrent was not found. Start it and run install.bat again.' }
    if (Test-PortableAppsEdition $config.QBittorrentPath) { throw 'qBittorrent from PortableApps.com is not supported. Use the version from qbittorrent.org.' }
    if (-not (Test-Path -LiteralPath $config.ProfilePath)) { throw 'Start qBittorrent once, then try again.' }
    if (-not (Test-Path -LiteralPath $config.WindscribeCli)) { throw 'Windscribe was not found. Install it and try again.' }
}

function Copy-ProgramScript {
    New-Item -ItemType Directory -Path $installDir -Force | Out-Null
    foreach ($script in $installedScripts) {
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot $script) -Destination $installDir -Force
        Unblock-File -LiteralPath (Join-Path $installDir $script)
    }
}

function Close-MisconfiguredQBittorrent {
    if (-not (Get-QBittorrentProcess)) { return }
    if (Test-QBittorrentConfigured $config (Get-WindscribeInterface $config)) { return }
    if (-not (Stop-QBittorrent)) { throw 'qBittorrent did not close. Choose File > Exit in it and try again.' }
}

function Invoke-PortRenewalWithLogin {
    try { Invoke-PortRenewal $config }
    catch {
        if (-not (Test-LoginRejected $_)) { throw }
        Connect-ThroughBrowser
        Invoke-PortRenewal $config
    }
}

function Install-Program {
    Assert-RequiredProgram
    Copy-ProgramScript
    if (-not (Test-Path -LiteralPath $config.TokenPath)) { Connect-ThroughBrowser }
    Disable-QBittorrentAutostart | Out-Null
    Close-MisconfiguredQBittorrent

    $portProblem = $null
    try { Write-QbwLog $config 'renew' (Invoke-PortRenewalWithLogin) }
    catch {
        $portProblem = $_.Exception.Message
        Write-QbwLog $config 'renew' "ERROR: $portProblem"
    }
    Register-ProgramTask
    Start-ScheduledTask -TaskName $startTaskName

    if ($portProblem) { throw "qBittorrent is set up, but no port was received. $portProblem Run install.bat again later." }
    if (Test-WindscribeConnected $config) { return 'Done. qBittorrent is running through the VPN and will start automatically.' }
    'Done. Connect Windscribe and qBittorrent will start automatically.'
}

function Unregister-ProgramTask {
    foreach ($name in $startTaskName, $renewTaskName, $repairTaskName) {
        if (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) {
            Stop-ScheduledTask -TaskName $name
            Unregister-ScheduledTask -TaskName $name -Confirm:$false
        }
    }
}

function Remove-ProgramFile {
    foreach ($file in $installedScripts + $dataFiles) {
        $path = Join-Path $installDir $file
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path }
    }
    $folderIsEmpty = (Test-Path -LiteralPath $installDir) -and -not (Get-ChildItem -LiteralPath $installDir -Force)
    if ($folderIsEmpty) {
        try { Remove-Item -LiteralPath $installDir } catch { Write-Verbose $_.Exception.Message }
    }
}

function Uninstall-Program {
    Unregister-ProgramTask
    try { Disable-LocalWebUi $config } catch { Write-Verbose $_.Exception.Message }
    Remove-ProgramFile
    'QBitWithWindscribe was removed. qBittorrent still downloads only through the VPN. You can change this in its options: Advanced, Network interface.'
}

function Confirm-Uninstall {
    (Show-Message 'Remove QBitWithWindscribe? qBittorrent and your torrents will stay.' 'Question' 'YesNo') -eq 'Yes'
}

$isDotSourced = $MyInvocation.InvocationName -eq '.'
if ($isDotSourced) { return }
$isOnlyInstance = $false
$singleInstanceMutex = New-Object Threading.Mutex $true, 'QBitWithWindscribeSetup', ([ref]$isOnlyInstance)
if (-not $isOnlyInstance) {
    Show-Message 'Setup is already running. If a Windscribe login page is open in your browser, finish it there.' | Out-Null
    exit
}
try {
    if (-not $Uninstall) { Save-RunningQBittorrentPath $installDir }
    $config = Get-QbwConfig $installDir
    if ($Uninstall -and -not (Confirm-Uninstall)) { exit 1 }
    $result = if ($Uninstall) { Uninstall-Program } else { Install-Program }
    Show-Message $result | Out-Null
} catch {
    Show-Message $_.Exception.Message 'Warning' | Out-Null
    exit 1
}
$singleInstanceMutex.Dispose()
