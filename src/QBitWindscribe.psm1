$ErrorActionPreference = 'Stop'

$script:WindscribeApiRoot = 'https://api.windscribe.com'
$script:WindscribeLoginPage = 'https://windscribe.com/lazy'
$script:WebSessionType = 1
$script:LoginCodeNotLinkedError = 1351
$script:PortLifetime = [timespan]::FromDays(7)
$script:LogSizeLimit = 512KB
$script:LocalWebUiUser = 'local-script'
$script:QBittorrentExitTimeout = [timespan]::FromSeconds(20)
$script:QBittorrentApiTimeoutSeconds = 5
$script:Utf8WithoutBom = New-Object System.Text.UTF8Encoding $false
$script:HttpClient = $null

if (-not ('QBitWindscribe.InterfaceName' -as [type])) {
    Add-Type -Namespace QBitWindscribe -Name InterfaceName -UsingNamespace System.Text -MemberDefinition @'
[DllImport("iphlpapi.dll", ExactSpelling = true, CharSet = CharSet.Unicode)]
public static extern uint ConvertInterfaceLuidToNameW(ref ulong luid, StringBuilder name, UIntPtr size);
'@
}

function Get-QbwConfig([string]$Root) {
    $config = [ordered]@{
        QBittorrentPath  = '%ProgramFiles%\qBittorrent\qbittorrent.exe'
        ProfilePath      = '%APPDATA%\qBittorrent\qBittorrent.ini'
        WindscribeCli    = '%ProgramFiles%\Windscribe\windscribe-cli.exe'
        AdapterName      = 'Windscribe*'
        WebUiPort        = 8089
        RenewBeforeHours = 24
        RetryMinutes     = 15
        Notifications    = $true
    }
    $path = Join-Path $Root 'config.json'
    if (Test-Path -LiteralPath $path) {
        $custom = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        foreach ($property in $custom.PSObject.Properties) {
            if (-not $config.Contains($property.Name)) { throw "Unknown setting '$($property.Name)' in config.json." }
            $config[$property.Name] = $property.Value
        }
    }
    foreach ($key in 'QBittorrentPath', 'ProfilePath', 'WindscribeCli') {
        $config[$key] = [Environment]::ExpandEnvironmentVariables($config[$key])
    }
    $config.Root = $Root
    $config.PortPath = Join-Path $Root 'windscribe-port.txt'
    $config.TokenPath = Join-Path $Root 'windscribe-session.dat'
    [pscustomobject]$config
}

function Write-QbwLog($Config, [string]$Name, [string]$Message) {
    $path = Join-Path $Config.Root "$Name.log"
    if ((Test-Path -LiteralPath $path) -and (Get-Item -LiteralPath $path).Length -gt $script:LogSizeLimit) {
        Move-Item -LiteralPath $path -Destination "$path.old" -Force
    }
    Add-Content -LiteralPath $path -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Message" -Encoding UTF8
}

function Show-QbwNotification($Config, [string]$Title, [string]$Message) {
    if (-not $Config.Notifications) { return }
    try {
        [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
        [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom, ContentType = WindowsRuntime] | Out-Null
        $escape = { [Security.SecurityElement]::Escape($args[0]) }
        $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
        $xml.LoadXml("<toast><visual><binding template=`"ToastGeneric`"><text>$(& $escape $Title)</text><text>$(& $escape $Message)</text></binding></visual></toast>")
        $windowsPowerShellAppId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
        $toast = New-Object Windows.UI.Notifications.ToastNotification $xml
        [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($windowsPowerShellAppId).Show($toast)
    } catch {
        Write-QbwLog $Config 'notifications' "Could not show a notification: $($_.Exception.Message)"
    }
}

function Get-IniSection([string]$Contents, [string]$Name) {
    [regex]::Match($Contents, '(?ms)^\[' + [regex]::Escape($Name) + '\]\r?\n.*?(?=^\[|\z)')
}

function Get-IniValue([string]$Path, [string]$Section, [string]$Key) {
    $match = Get-IniSection ([IO.File]::ReadAllText($Path)) $Section
    if ($match.Value -match ('(?m)^' + [regex]::Escape($Key) + '=(?<value>[^\r\n]*)')) { $Matches.value }
}

function Set-IniLine([string]$SectionText, [string]$Key, $Value) {
    $newLine = "$Key=$Value"
    $existingLine = [regex]::Match($SectionText, '(?m)^' + [regex]::Escape($Key) + '=[^\r\n]*')
    if ($existingLine.Success) {
        return $SectionText.Remove($existingLine.Index, $existingLine.Length).Insert($existingLine.Index, $newLine)
    }
    if ($Value -eq '') { return $SectionText }
    $afterHeader = $SectionText.IndexOf("`n") + 1
    $SectionText.Insert($afterHeader, "$newLine`r`n")
}

function Save-ProfileText([string]$Path, [string]$Contents) {
    $originalBackup = "$Path.before-windscribe.bak"
    if (-not (Test-Path -LiteralPath $originalBackup)) { Copy-Item -LiteralPath $Path -Destination $originalBackup }
    $temporaryPath = "$Path.windscribe.tmp"
    [IO.File]::WriteAllText($temporaryPath, $Contents, $script:Utf8WithoutBom)
    [IO.File]::Replace($temporaryPath, $Path, [NullString]::Value)
}

function Set-IniSection([string]$Path, [string]$Name, $Settings) {
    $original = [IO.File]::ReadAllText($Path)
    $contents = $original
    $section = Get-IniSection $contents $Name
    if (-not $section.Success) {
        $contents = $contents.TrimEnd() + "`r`n`r`n[$Name]`r`n"
        $section = Get-IniSection $contents $Name
    }
    $updatedSection = $section.Value
    foreach ($key in $Settings.Keys) { $updatedSection = Set-IniLine $updatedSection $key $Settings[$key] }
    $contents = $contents.Remove($section.Index, $section.Length).Insert($section.Index, $updatedSection)
    if ($contents -cne $original) { Save-ProfileText $Path $contents }
}

function New-RandomBase64([int]$ByteCount) {
    $bytes = New-Object byte[] $ByteCount
    $generator = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $generator.GetBytes($bytes) } finally { $generator.Dispose() }
    [Convert]::ToBase64String($bytes)
}

function Set-InterfaceBinding($Config, [string]$InterfaceName, [string]$InterfaceAlias) {
    Set-IniSection $Config.ProfilePath 'BitTorrent' ([ordered]@{
        'Session\Interface'        = $InterfaceName
        'Session\InterfaceName'    = $InterfaceAlias
        'Session\InterfaceAddress' = ''
    })
}

function New-UnknownPasswordHash {
    $salt = New-RandomBase64 16
    $hashWithoutKnownPassword = New-RandomBase64 64
    "`"@ByteArray(${salt}:$hashWithoutKnownPassword)`""
}

function Enable-LocalWebUi($Config) {
    $path = $Config.ProfilePath
    $settings = [ordered]@{ Enabled = 'true'; LocalHostAuth = 'false' }
    if ((Get-IniValue $path 'WebUI' 'Enabled') -ne 'true') {
        $settings.Address = '127.0.0.1'
        $settings.Port = $Config.WebUiPort
    }
    if (-not (Get-IniValue $path 'WebUI' 'Password_PBKDF2')) {
        $settings.Username = $script:LocalWebUiUser
        $settings.Password_PBKDF2 = New-UnknownPasswordHash
    }
    Set-IniSection $path 'WebUI' $settings
}

function Set-QBittorrentProfile($Config, [string]$InterfaceName, [string]$InterfaceAlias) {
    Set-InterfaceBinding $Config $InterfaceName $InterfaceAlias
    Enable-LocalWebUi $Config
}

if (-not ('QBitWindscribe.RestartManager' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
namespace QBitWindscribe {
    public static class RestartManager {
        [StructLayout(LayoutKind.Sequential)]
        struct UniqueProcess { public int Id; public System.Runtime.InteropServices.ComTypes.FILETIME Start; }
        const int Success = 0;
        const int SessionKeyCapacity = 33;
        const uint WithoutForcing = 0;
        [DllImport("rstrtmgr.dll", CharSet = CharSet.Unicode)]
        static extern int RmStartSession(out uint session, int flags, StringBuilder key);
        [DllImport("rstrtmgr.dll", CharSet = CharSet.Unicode)]
        static extern int RmRegisterResources(uint session, uint files, string[] names, uint count, UniqueProcess[] processes, uint services, string[] serviceNames);
        [DllImport("rstrtmgr.dll")]
        static extern int RmShutdown(uint session, uint flags, IntPtr callback);
        [DllImport("rstrtmgr.dll")]
        static extern int RmEndSession(uint session);
        public static int CloseGracefully(Process process) {
            uint session;
            int result = RmStartSession(out session, 0, new StringBuilder(SessionKeyCapacity));
            if (result != Success) return result;
            try {
                result = RmRegisterResources(session, 0, null, 1, new[] { Identify(process) }, 0, null);
                return result != Success ? result : RmShutdown(session, WithoutForcing, IntPtr.Zero);
            } finally { RmEndSession(session); }
        }
        static UniqueProcess Identify(Process process) {
            long startTime = process.StartTime.ToFileTime();
            var identity = new UniqueProcess { Id = process.Id };
            identity.Start.dwLowDateTime = (int)(startTime & 0xFFFFFFFF);
            identity.Start.dwHighDateTime = (int)(startTime >> 32);
            return identity;
        }
    }
}
'@
}

function Get-QBittorrentProcess {
    $currentSessionId = (Get-Process -Id $PID).SessionId
    Get-Process -Name 'qbittorrent' -ErrorAction SilentlyContinue | Where-Object SessionId -eq $currentSessionId
}

function Test-QBittorrentConfigured($Config, $Interface) {
    if (-not $Interface -or -not (Test-Path -LiteralPath $Config.ProfilePath)) { return $false }
    $path = $Config.ProfilePath
    $usesVpn = (Get-IniValue $path 'BitTorrent' 'Session\Interface') -eq $Interface.Name
    $webUiEnabled = (Get-IniValue $path 'WebUI' 'Enabled') -eq 'true'
    $localAccessWithoutPassword = (Get-IniValue $path 'WebUI' 'LocalHostAuth') -eq 'false'
    $usesVpn -and $webUiEnabled -and $localAccessWithoutPassword
}

function Get-QBittorrentApiRoot($Config) {
    $port = Get-IniValue $Config.ProfilePath 'WebUI' 'Port'
    if (-not $port) { $port = $Config.WebUiPort }
    "http://127.0.0.1:$port/api/v2"
}

function Disable-LocalWebUi($Config) {
    if (-not (Test-Path -LiteralPath $Config.ProfilePath)) { return }
    $createdByUs = (Get-IniValue $Config.ProfilePath 'WebUI' 'Username') -eq $script:LocalWebUiUser
    if (-not $createdByUs) { return }
    if (Get-QBittorrentProcess) {
        Set-QBittorrentPreference (Get-QBittorrentApiRoot $Config) @{ bypass_local_auth = $false }
    } else {
        Set-IniSection $Config.ProfilePath 'WebUI' ([ordered]@{ Enabled = 'false' })
    }
}

function Stop-QBittorrent {
    foreach ($process in @(Get-QBittorrentProcess)) {
        try { [QBitWindscribe.RestartManager]::CloseGracefully($process) | Out-Null }
        catch { Write-Verbose $_.Exception.Message }
        if (-not $process.WaitForExit($script:QBittorrentExitTimeout.TotalMilliseconds)) { return $false }
    }
    $true
}

function Disable-QBittorrentAutostart([string]$RunKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run') {
    $entries = Get-ItemProperty -LiteralPath $RunKey -ErrorAction SilentlyContinue
    if (-not $entries) { return }
    foreach ($entry in $entries.PSObject.Properties) {
        $addedByPowerShell = $entry.Name -like 'PS*'
        $startsQBittorrent = $entry.Value -is [string] -and $entry.Value -match 'qbittorrent\.exe'
        if ($startsQBittorrent -and -not $addedByPowerShell) {
            Remove-ItemProperty -LiteralPath $RunKey -Name $entry.Name
            $entry.Name
        }
    }
}

function Get-SavedPort($Config) {
    if (-not (Test-Path -LiteralPath $Config.PortPath)) { return }
    if ((Get-Content -LiteralPath $Config.PortPath -Raw) -match '(?<!\d)(?<port>\d{1,5})(?!\d)') {
        $port = [int]$Matches.port
        if ($port -ge 1 -and $port -le 65535) { $port }
    }
}

function Test-SavedPortExpired($Config) {
    if (-not (Test-Path -LiteralPath $Config.PortPath)) { return $false }
    $age = (Get-Date) - (Get-Item -LiteralPath $Config.PortPath).LastWriteTime
    $age -gt $script:PortLifetime
}

function Invoke-WindscribeCli($Config, [string[]]$Arguments) {
    $previousPreference = $ErrorActionPreference
    $ErrorActionPreference = 'SilentlyContinue'
    try { & $Config.WindscribeCli @Arguments 2>$null | Out-String } finally { $ErrorActionPreference = $previousPreference }
}

function Get-WindscribeStatus([string]$Path, [string]$Arguments = 'status', [int]$TimeoutMs = 10000) {
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo.FileName = $Path
    $process.StartInfo.Arguments = $Arguments
    $process.StartInfo.UseShellExecute = $false
    $process.StartInfo.CreateNoWindow = $true
    $process.StartInfo.RedirectStandardOutput = $true
    $process.StartInfo.RedirectStandardError = $true
    try {
        $null = $process.Start()
        $output = $process.StandardOutput.ReadToEndAsync()
        $null = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($TimeoutMs)) {
            if (-not $process.HasExited) { $process.Kill() }
            return
        }
        if ($process.ExitCode -eq 0 -and $output.Wait($TimeoutMs)) { $output.Result }
    } finally {
        $process.Dispose()
    }
}

function Get-WindscribeProcess {
    $currentSessionId = (Get-Process -Id $PID).SessionId
    Get-Process -Name 'Windscribe' -ErrorAction SilentlyContinue | Where-Object SessionId -eq $currentSessionId
}

function Test-WindscribeConnected($Config) {
    if (-not (Get-WindscribeProcess)) { return $false }
    (Get-WindscribeStatus $Config.WindscribeCli) -match '(?m)^Connection:\s+Connected\b'
}

function Get-QtInterfaceName($Adapter) {
    $capacity = 257
    $luid = [uint64]$Adapter.NetLuid
    $name = New-Object System.Text.StringBuilder $capacity
    $errorCode = [QBitWindscribe.InterfaceName]::ConvertInterfaceLuidToNameW([ref]$luid, $name, [UIntPtr]::new($capacity))
    if ($errorCode -ne 0) { throw 'Could not find the Windscribe network interface.' }
    $name.ToString()
}

function Get-WindscribeInterface($Config) {
    $adapter = Get-NetAdapter -Name $Config.AdapterName -ErrorAction SilentlyContinue |
        Where-Object Status -eq 'Up' | Select-Object -First 1
    if (-not $adapter -or -not (Test-WindscribeConnected $Config)) { return }
    [pscustomobject]@{ Name = Get-QtInterfaceName $adapter; Alias = $adapter.Name }
}

function Wait-WindscribeInterface($Config, [timespan]$Timeout, [int]$PollSeconds) {
    $deadline = (Get-Date) + $Timeout
    while (-not (Get-WindscribeInterface $Config)) {
        if ((Get-Date) -gt $deadline) { return $false }
        Start-Sleep -Seconds $PollSeconds
    }
    $true
}

function Restart-WindscribeConnection($Config) {
    if (-not (Test-WindscribeConnected $Config)) { return }
    Invoke-WindscribeCli $Config @('disconnect') | Out-Null
    Start-Sleep -Seconds 3
    Invoke-WindscribeCli $Config @('connect') | Out-Null
    if (-not (Wait-WindscribeInterface $Config -Timeout ([timespan]::FromSeconds(60)) -PollSeconds 2)) {
        throw 'Windscribe did not reconnect after the port change.'
    }
}

function New-ApiException([string]$Message, [int]$HttpStatus, [int]$ErrorCode, [switch]$Retryable) {
    $exception = New-Object Exception $Message
    $exception.Data['httpStatus'] = $HttpStatus
    $exception.Data['errorCode'] = $ErrorCode
    $exception.Data['retryable'] = [bool]$Retryable
    $exception
}

function Test-LoginRejected($ErrorRecord) {
    $ErrorRecord.Exception.Data['httpStatus'] -in 401, 403
}

function Test-RetryableError($ErrorRecord) {
    [bool]$ErrorRecord.Exception.Data['retryable']
}

function Get-HttpClient {
    if (-not $script:HttpClient) {
        Add-Type -AssemblyName System.Net.Http
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $script:HttpClient = New-Object System.Net.Http.HttpClient
        $script:HttpClient.Timeout = [timespan]::FromSeconds(30)
    }
    $script:HttpClient
}

function New-FormContent($Fields, [string]$Token) {
    $pairs = New-Object 'System.Collections.Generic.List[System.Collections.Generic.KeyValuePair[string,string]]'
    if ($Token) { $pairs.Add([System.Collections.Generic.KeyValuePair[string, string]]::new('session_auth_hash', $Token)) }
    foreach ($name in $Fields.Keys) {
        $pairs.Add([System.Collections.Generic.KeyValuePair[string, string]]::new($name, [string]$Fields[$name]))
    }
    [System.Net.Http.FormUrlEncodedContent]::new($pairs)
}

function New-WindscribeRequest([string]$Method, [string]$Path, $Form, [string]$Token) {
    $request = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::new($Method), "$script:WindscribeApiRoot$Path")
    $bearer = if ($Token) { $Token } else { 'anonymous' }
    $request.Headers.TryAddWithoutValidation('Authorization', "Bearer $bearer") | Out-Null
    if ($null -ne $Form) { $request.Content = New-FormContent $Form $Token }
    $request
}

function ConvertFrom-WindscribeResponse([int]$HttpStatus, [string]$Body) {
    $parsed = $null
    try { $parsed = $Body | ConvertFrom-Json } catch { $parsed = $null }
    $succeeded = $HttpStatus -ge 200 -and $HttpStatus -le 299 -and -not $parsed.errorCode
    if ($succeeded) { return $parsed }

    $detail = if ($parsed.errorMessage) { "$($parsed.errorMessage) $($parsed.errorDescription)".Trim() } else { "HTTP $HttpStatus" }
    $isServerFault = $HttpStatus -ge 500
    throw (New-ApiException "Windscribe returned an error: $detail" $HttpStatus $parsed.errorCode -Retryable:$isServerFault)
}

function Invoke-WindscribeApi([string]$Method, [string]$Path, $Form, [string]$Token) {
    $client = Get-HttpClient
    $request = New-WindscribeRequest $Method $Path -Form $Form -Token $Token
    try {
        $response = $client.SendAsync($request).GetAwaiter().GetResult()
        $body = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
    } catch {
        throw (New-ApiException "Could not reach Windscribe: $($_.Exception.GetBaseException().Message)" -Retryable)
    }
    ConvertFrom-WindscribeResponse $response.StatusCode $body
}

function ConvertTo-PlainText([securestring]$Secret) {
    [Net.NetworkCredential]::new('', $Secret).Password
}

function Save-WindscribeToken($Config, [string]$Token) {
    ConvertTo-SecureString $Token -AsPlainText -Force | ConvertFrom-SecureString | Set-Content -LiteralPath $Config.TokenPath
}

function Get-WindscribeToken($Config) {
    if (-not (Test-Path -LiteralPath $Config.TokenPath)) {
        throw (New-ApiException 'You need to log in to Windscribe.' -HttpStatus 401)
    }
    $encryptedToken = (Get-Content -LiteralPath $Config.TokenPath -Raw).Trim()
    ConvertTo-PlainText ($encryptedToken | ConvertTo-SecureString)
}

function Request-BrowserLogin {
    $data = (Invoke-WindscribeApi 'POST' '/XpressLogin' -Form @{}).data
    if (-not $data.xpress_code -or -not $data.sig) { throw 'Windscribe did not provide a login code.' }
    [pscustomobject]@{
        Code      = $data.xpress_code
        Signature = $data.sig
        Page      = "$script:WindscribeLoginPage`?code=$([uri]::EscapeDataString($data.xpress_code))"
        Expires   = (Get-Date).AddSeconds($data.ttl)
    }
}

function Receive-BrowserLoginToken($Login) {
    $code = [uri]::EscapeDataString($Login.Code)
    $signature = [uri]::EscapeDataString($Login.Signature)
    try {
        $data = (Invoke-WindscribeApi 'GET' "/XpressLogin?session_type_id=$script:WebSessionType&xpress_code=$code&sig=$signature").data
    } catch {
        $isWaitingForUser = $_.Exception.Data['errorCode'] -eq $script:LoginCodeNotLinkedError
        if ($isWaitingForUser -or (Test-RetryableError $_)) { return }
        throw
    }
    if (-not $data.session_auth_hash) { throw 'Windscribe accepted the login but returned no session token.' }
    $data.session_auth_hash
}

function Wait-BrowserLogin($Config, $Login) {
    while ((Get-Date) -lt $Login.Expires) {
        $token = Receive-BrowserLoginToken $Login
        if ($token) {
            Save-WindscribeToken $Config $token
            return $true
        }
        Start-Sleep -Seconds 3
    }
    $false
}

function Select-FirstValue([object[]]$Candidates) {
    $Candidates | Where-Object { $_ } | Select-Object -First 1
}

function ConvertFrom-UnixTimestamp([double]$Timestamp) {
    $isInMilliseconds = $Timestamp -gt 1e12
    $seconds = if ($isInMilliseconds) { $Timestamp / 1000 } else { $Timestamp }
    [DateTimeOffset]::FromUnixTimeSeconds([long]$seconds).LocalDateTime
}

function Get-WindscribePort([string]$Token) {
    $data = (Invoke-WindscribeApi 'GET' '/EphPortForwarding' -Token $Token).data
    $entry = Select-FirstValue $data.epf, @($data.ports)[0], @($data.port_forwards)[0]
    if (-not $entry) { return }
    $external = [int](Select-FirstValue $entry.ext, $entry.external_port, $entry.ext_port)
    [pscustomobject]@{
        Id       = Select-FirstValue $entry.id, $external
        External = $external
        Internal = [int](Select-FirstValue $entry.int, $entry.internal_port, $entry.int_port)
        Expires  = if ($entry.start_ts) { (ConvertFrom-UnixTimestamp $entry.start_ts) + $script:PortLifetime }
    }
}

function Test-RenewalNeeded($Port, [double]$RenewBeforeHours) {
    if (-not $Port) { return $true }
    $portsDiffer = $Port.External -ne $Port.Internal
    $expiresSoon = $Port.Expires -and ($Port.Expires - (Get-Date)).TotalHours -lt $RenewBeforeHours
    [bool]($portsDiffer -or $expiresSoon)
}

function Request-NewWindscribePort([string]$Token, $CurrentPort) {
    if ($CurrentPort) { Invoke-WindscribeApi 'DELETE' '/EphPortForwarding' -Form @{ id = $CurrentPort.Id } -Token $Token | Out-Null }
    Invoke-WindscribeApi 'POST' '/EphPortForwarding' -Form @{} -Token $Token | Out-Null
    $newPort = Get-WindscribePort $Token
    if (-not $newPort) { throw 'Windscribe did not provide a port.' }
    $newPort
}

function Set-QBittorrentPreference([string]$ApiRoot, $Changes) {
    $body = 'json=' + [uri]::EscapeDataString(($Changes | ConvertTo-Json -Compress))
    Invoke-RestMethod "$ApiRoot/app/setPreferences" -Method Post -Body $body -ContentType 'application/x-www-form-urlencoded' `
        -TimeoutSec $script:QBittorrentApiTimeoutSeconds | Out-Null
}

function Restart-Dht([string]$ApiRoot) {
    try {
        Set-QBittorrentPreference $ApiRoot @{ dht = $false }
        Start-Sleep -Seconds 2
    } finally {
        Set-QBittorrentPreference $ApiRoot @{ dht = $true }
    }
}

function Test-DhtDisconnected([string]$ApiRoot) {
    (Invoke-RestMethod "$ApiRoot/transfer/info" -TimeoutSec $script:QBittorrentApiTimeoutSeconds).dht_nodes -eq 0
}

function Get-OutdatedPreference($Preferences, [int]$Port, $Interface) {
    $changes = @{}
    if ($Port -and [int]$Preferences.listen_port -ne $Port) { $changes.listen_port = $Port }
    if ($Interface -and $Preferences.current_network_interface -ne $Interface.Name) {
        $changes.current_network_interface = $Interface.Name
        $changes.current_interface_name = $Interface.Alias
    }
    $changes
}

function Sync-QBittorrent($Config, [int]$Port, [switch]$Reconnected) {
    $apiRoot = Get-QBittorrentApiRoot $Config
    try { $preferences = Invoke-RestMethod "$apiRoot/app/preferences" -TimeoutSec $script:QBittorrentApiTimeoutSeconds }
    catch { return [pscustomobject]@{ Changed = $false; Text = 'qBittorrent will use it at the next start' } }

    $changes = Get-OutdatedPreference $preferences $Port (Get-WindscribeInterface $Config)
    $text = 'qBittorrent already uses it'
    if ($changes.Count) {
        Set-QBittorrentPreference $apiRoot $changes
        $text = 'qBittorrent updated'
    }
    $restartDht = $preferences.dht -and ($Reconnected -or (Test-DhtDisconnected $apiRoot))
    if ($restartDht) {
        Restart-Dht $apiRoot
        $text += ', DHT restarted'
    }
    [pscustomobject]@{ Changed = [bool]($changes.Count -or $restartDht); Text = $text }
}

function Repair-Connection($Config) {
    if (-not (Wait-WindscribeInterface $Config -Timeout ([timespan]::FromMinutes(2)) -PollSeconds 3)) { return }
    $maximumAttempts = 3
    $settlingSeconds = 15
    foreach ($attempt in 1..$maximumAttempts) {
        Start-Sleep -Seconds $settlingSeconds
        if (-not (Get-QBittorrentProcess)) { return }
        $result = Sync-QBittorrent $Config (Get-SavedPort $Config)
        if (-not $result.Changed) { return }
        "Connection repaired after a VPN reconnect: $($result.Text)."
    }
}

function Format-PortSummary($Port, [bool]$IsNew, [string]$SyncResult) {
    $label = if ($IsNew) { 'New port' } else { 'Port' }
    $expires = if ($Port.Expires) { $Port.Expires.ToString('yyyy-MM-dd HH:mm') } else { 'an unknown date' }
    "$label $($Port.Internal) is valid until $expires, $SyncResult."
}

function Invoke-PortRenewal($Config, [switch]$Force) {
    $token = Get-WindscribeToken $Config
    $port = Get-WindscribePort $token
    $renew = $Force -or (Test-RenewalNeeded $port $Config.RenewBeforeHours)
    if ($renew) { $port = Request-NewWindscribePort $token $port }
    if ($renew -or (Get-SavedPort $Config) -ne $port.Internal) {
        Set-Content -LiteralPath $Config.PortPath -Value $port.Internal
    }
    if ($renew) { Restart-WindscribeConnection $Config }
    $syncResult = Sync-QBittorrent $Config $port.Internal -Reconnected:$renew
    Format-PortSummary $port $renew $syncResult.Text
}

Export-ModuleMember -Function Get-QbwConfig, Write-QbwLog, Show-QbwNotification, Set-QBittorrentProfile,
    Get-SavedPort, Test-SavedPortExpired, Get-WindscribeInterface, Test-WindscribeConnected,
    Request-BrowserLogin, Wait-BrowserLogin, Test-LoginRejected, Test-RetryableError, Invoke-PortRenewal, Repair-Connection,
    Get-QBittorrentProcess, Test-QBittorrentConfigured, Stop-QBittorrent, Disable-QBittorrentAutostart, Disable-LocalWebUi
