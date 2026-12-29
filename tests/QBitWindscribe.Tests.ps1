Import-Module (Join-Path $PSScriptRoot '..\src\QBitWindscribe.psm1') -Force

InModuleScope QBitWindscribe {
    function New-TestConfig {
        $root = Join-Path $TestDrive ([guid]::NewGuid())
        New-Item -ItemType Directory -Path $root | Out-Null
        $config = Get-QbwConfig $root
        $config.ProfilePath = Join-Path $root 'qBittorrent.ini'
        $config
    }

    Describe 'Windscribe command line' {
        It 'reads a completed status check' {
            (Invoke-WindscribeCli $env:ComSpec '/d /c echo Connection: Connected').Trim() | Should Be 'Connection: Connected'
        }
        It 'ignores partial output when the check hangs' {
            Invoke-WindscribeCli $env:ComSpec '/d /c "echo Connection: Connected & for /L %i in (1,1,10000000) do @rem"' 150 | Should BeNullOrEmpty
        }
        It 'waits for the desktop app before calling the CLI' {
            Mock Get-WindscribeProcess { }
            Mock Invoke-WindscribeCli { 'Connection: Connected' }
            Test-WindscribeConnected (New-TestConfig) | Should Be $false
            Assert-MockCalled Invoke-WindscribeCli -Times 0 -Exactly -Scope It
        }
        It 'waits for the adapter before querying the app' {
            Mock Get-NetAdapter { [pscustomobject]@{ Status = 'Down' } }
            Mock Get-WindscribeProcess { $true }
            Mock Invoke-WindscribeCli { 'Connection: Connected' }
            Get-WindscribeInterface (New-TestConfig) | Should BeNullOrEmpty
            Assert-MockCalled Invoke-WindscribeCli -Times 0 -Exactly -Scope It
        }
        It 'detects the connection after the desktop app starts' {
            Mock Get-WindscribeProcess { $true }
            Mock Invoke-WindscribeCli { 'Connection: Connected' }
            Test-WindscribeConnected (New-TestConfig) | Should Be $true
        }
        It 'requires a connected status' {
            Mock Get-WindscribeProcess { $true }
            Mock Invoke-WindscribeCli { 'Connection: Disconnected' }
            Test-WindscribeConnected (New-TestConfig) | Should Be $false
        }
    }

    Describe 'Get-QbwConfig' {
        It 'falls back to the standard folders' {
            Mock Get-ItemProperty { }
            $config = Get-QbwConfig $TestDrive
            $config.QBittorrentPath | Should Be "$env:ProgramFiles\qBittorrent\qbittorrent.exe"
            $config.WindscribeCli | Should Be "$env:ProgramFiles\Windscribe\windscribe-cli.exe"
        }
        It 'finds programs in the folders recorded by their installers' {
            Mock Get-ItemProperty { [pscustomobject]@{ InstallLocation = 'Z:\My apps\qBittorrent' } } -ParameterFilter { $LiteralPath -eq $script:QBittorrentRegistryKey }
            Mock Get-ItemProperty { [pscustomobject]@{ InstallLocation = 'Z:\Windscribe\' } } -ParameterFilter { $LiteralPath -eq $script:WindscribeRegistryKey }
            $config = Get-QbwConfig $TestDrive
            $config.QBittorrentPath | Should Be 'Z:\My apps\qBittorrent\qbittorrent.exe'
            $config.WindscribeCli | Should Be 'Z:\Windscribe\windscribe-cli.exe'
        }
    }

    Describe 'Portable qBittorrent' {
        $portableFolder = Join-Path $TestDrive ('portable ' + [char]0x0416)
        $portablePath = Join-Path $portableFolder 'qbittorrent.exe'
        New-Item -ItemType Directory (Join-Path $portableFolder 'profile') | Out-Null
        Set-Content -LiteralPath $portablePath ''
        Mock Get-QBittorrentProcess { [pscustomobject]@{ Path = $portablePath } }

        It 'remembers the running copy and uses its own settings' {
            $root = Join-Path $TestDrive 'remembered'
            Save-RunningQBittorrentPath $root
            $config = Get-QbwConfig $root
            $config.QBittorrentPath | Should Be $portablePath
            $config.ProfilePath | Should Be "$portableFolder\profile\qBittorrent\config\qBittorrent.ini"
        }
        It 'uses the common settings when the copy has no profile folder' {
            Get-QBittorrentProfilePath 'Z:\unpacked\qbittorrent.exe' | Should Be "$env:APPDATA\qBittorrent\qBittorrent.ini"
        }
        It 'returns to the installed copy when the remembered one is gone' {
            $root = (New-TestConfig).Root
            Set-Content (Join-Path $root 'qbittorrent-path.txt') 'Z:\gone\qbittorrent.exe'
            Mock Get-ItemProperty { [pscustomobject]@{ InstallLocation = 'Z:\installed' } }
            Get-QBittorrentPath $root | Should Be 'Z:\installed\qbittorrent.exe'
        }
    }

    Describe 'Set-QBittorrentProfile' {
        It 'binds the interface, keeps other settings and makes one backup' {
            $config = New-TestConfig
            $nonAsciiName = [string][char]0x0416
            $original = "[BitTorrent]`r`nSession\Interface=old`r`nSession\Port=5`r`n`r`n[GUI]`r`nName=$nonAsciiName`r`n"
            [IO.File]::WriteAllText($config.ProfilePath, $original)
            Set-QBittorrentProfile $config 'iftype53_1' 'Wind$1scribe'
            Get-IniValue $config.ProfilePath 'BitTorrent' 'Session\Interface' | Should Be 'iftype53_1'
            Get-IniValue $config.ProfilePath 'BitTorrent' 'Session\InterfaceName' | Should Be 'Wind$1scribe'
            Get-IniValue $config.ProfilePath 'BitTorrent' 'Session\Port' | Should Be '5'
            Get-IniValue $config.ProfilePath 'GUI' 'Name' | Should Be $nonAsciiName
            [IO.File]::ReadAllText("$($config.ProfilePath).before-windscribe.bak") | Should Be $original
        }
        It 'creates a local Web UI with random credentials and is repeatable' {
            $first = New-TestConfig
            $second = New-TestConfig
            foreach ($config in $first, $second) {
                [IO.File]::WriteAllText($config.ProfilePath, "[GUI]`r`nA=1`r`n")
                Set-QBittorrentProfile $config 'if' 'alias'
            }
            $path = $first.ProfilePath
            Get-IniValue $path 'WebUI' 'Address' | Should Be '127.0.0.1'
            Get-IniValue $path 'WebUI' 'Port' | Should Be '8089'
            $password = Get-IniValue $path 'WebUI' 'Password_PBKDF2'
            $password | Should Match '^"@ByteArray\([A-Za-z0-9+/]{22}==:[A-Za-z0-9+/]{86}==\)"$'
            $password | Should Not Be (Get-IniValue $second.ProfilePath 'WebUI' 'Password_PBKDF2')
            $before = [IO.File]::ReadAllText($path)
            Set-QBittorrentProfile $first 'if' 'alias'
            [IO.File]::ReadAllText($path) | Should Be $before
        }
        It 'keeps the address, port and credentials of an existing Web UI' {
            $config = New-TestConfig
            [IO.File]::WriteAllText($config.ProfilePath, "[WebUI]`r`nEnabled=true`r`nAddress=*`r`nPort=8080`r`nUsername=me`r`nPassword_PBKDF2=mine`r`n")
            Set-QBittorrentProfile $config 'if' 'alias'
            Get-IniValue $config.ProfilePath 'WebUI' 'Address' | Should Be '*'
            Get-IniValue $config.ProfilePath 'WebUI' 'Port' | Should Be '8080'
            Get-IniValue $config.ProfilePath 'WebUI' 'Username' | Should Be 'me'
            Get-IniValue $config.ProfilePath 'WebUI' 'Password_PBKDF2' | Should Be 'mine'
        }
    }

    Describe 'Disable-QBittorrentAutostart' {
        It 'removes only the qBittorrent entry' {
            $key = "HKCU:\Software\QBitWindscribeTest-$PID"
            New-Item $key | Out-Null
            try {
                Set-ItemProperty $key 'qBittorrent' '"C:\Program Files\qBittorrent\qbittorrent.exe"'
                Set-ItemProperty $key 'Other' 'C:\other.exe'
                Disable-QBittorrentAutostart $key | Should Be 'qBittorrent'
                (Get-Item $key).Property | Should Be 'Other'
                Disable-QBittorrentAutostart $key | Should BeNullOrEmpty
            } finally { Remove-Item $key }
        }
    }

    Describe 'Test-QBittorrentConfigured' {
        It 'compares the profile with the VPN interface' {
            $config = New-TestConfig
            $interface = [pscustomobject]@{ Name = 'iftype53_1' }
            Test-QBittorrentConfigured $config $interface | Should Be $false
            [IO.File]::WriteAllText($config.ProfilePath, "[BitTorrent]`r`nSession\Interface=iftype53_1`r`n[WebUI]`r`nEnabled=true`r`nLocalHostAuth=false`r`n")
            Test-QBittorrentConfigured $config $interface | Should Be $true
            Test-QBittorrentConfigured $config $null | Should Be $false
        }
    }

    Describe 'Disable-LocalWebUi' {
        Mock Get-QBittorrentProcess { }
        foreach ($case in @{ User = 'local-script'; Enabled = 'false' }, @{ User = 'me'; Enabled = 'true' }) {
            It "leaves Enabled=$($case.Enabled) for user $($case.User)" {
                $config = New-TestConfig
                [IO.File]::WriteAllText($config.ProfilePath, "[WebUI]`r`nEnabled=true`r`nUsername=$($case.User)`r`n")
                Disable-LocalWebUi $config
                Get-IniValue $config.ProfilePath 'WebUI' 'Enabled' | Should Be $case.Enabled
            }
        }
    }

    Describe 'Get-SavedPort' {
        foreach ($case in @{ Text = '51234'; Port = 51234 }, @{ Text = 'port: 443'; Port = 443 }, @{ Text = '70000'; Port = $null },
            @{ Text = '123456'; Port = $null }, @{ Text = 'none'; Port = $null }) {
            It "reads '$($case.Text)' as '$($case.Port)'" {
                $config = New-TestConfig
                Set-Content $config.PortPath $case.Text
                Get-SavedPort $config | Should Be $case.Port
            }
        }
    }

    Describe 'New-WindscribeRequest' {
        Get-HttpClient | Out-Null

        It 'sends the token in the header and in the form' {
            $request = New-WindscribeRequest 'DELETE' '/EphPortForwarding' -Form @{ id = 7 } -Token 'secret'
            $request.Method.Method | Should Be 'DELETE'
            $request.RequestUri.AbsoluteUri | Should Be 'https://api.windscribe.com/EphPortForwarding'
            $request.Headers.GetValues('Authorization') | Should Be 'Bearer secret'
            $request.Content.ReadAsStringAsync().Result | Should Be 'session_auth_hash=secret&id=7'
        }
        It 'sends the token even with an empty form' {
            $request = New-WindscribeRequest 'POST' '/EphPortForwarding' -Form @{} -Token 'secret'
            $request.Content.ReadAsStringAsync().Result | Should Be 'session_auth_hash=secret'
        }
        It 'stays anonymous without a token' {
            $request = New-WindscribeRequest 'POST' '/XpressLogin' -Form @{}
            $request.Headers.GetValues('Authorization') | Should Be 'Bearer anonymous'
            $request.Content.ReadAsStringAsync().Result | Should BeNullOrEmpty
        }
        It 'sends no body when reading' {
            (New-WindscribeRequest 'GET' '/EphPortForwarding' -Token 'secret').Content | Should BeNullOrEmpty
        }
    }

    Describe 'ConvertFrom-WindscribeResponse' {
        It 'returns the parsed body of a successful response' {
            (ConvertFrom-WindscribeResponse 200 '{"data":{"id":7}}').data.id | Should Be 7
        }
        foreach ($case in @{ Status = 403; LoginRejected = $true; Retryable = $false }, @{ Status = 503; LoginRejected = $false; Retryable = $true },
            @{ Status = 200; LoginRejected = $false; Retryable = $false }) {
            It "classifies an error with HTTP status $($case.Status)" {
                $failure = $null
                try { ConvertFrom-WindscribeResponse $case.Status '{"errorCode":1,"errorMessage":"Broken"}' } catch { $failure = $_ }
                $failure.Exception.Message | Should Match 'Broken'
                Test-LoginRejected $failure | Should Be $case.LoginRejected
                Test-RetryableError $failure | Should Be $case.Retryable
            }
        }
    }

    Describe 'Browser login' {
        $login = [pscustomobject]@{ Code = 'AB12-CD34'; Signature = 'sig'; Expires = (Get-Date).AddMinutes(5) }

        It 'opens the login page with the code filled in' {
            Mock Invoke-WindscribeApi { [pscustomobject]@{ data = [pscustomobject]@{ xpress_code = 'AB12-CD34'; sig = 'sig'; ttl = 300 } } }
            $requested = Request-BrowserLogin
            $requested.Page | Should Be 'https://windscribe.com/lazy?code=AB12-CD34'
            ($requested.Expires -gt (Get-Date).AddMinutes(4)) | Should Be $true
        }
        It 'saves the token once the user has confirmed the code' {
            Mock Invoke-WindscribeApi { [pscustomobject]@{ data = [pscustomobject]@{ session_auth_hash = 'secret' } } }
            $config = New-TestConfig
            Wait-BrowserLogin $config $login | Should Be $true
            Get-WindscribeToken $config | Should Be 'secret'
        }
        foreach ($case in @{ Reason = 'the code is not confirmed'; ErrorCode = 1351; Retryable = $false }, @{ Reason = 'the network is down'; ErrorCode = 0; Retryable = $true }) {
            It "keeps waiting while $($case.Reason)" {
                Mock Start-Sleep { }
                $script:attempts = 0
                Mock Invoke-WindscribeApi {
                    $script:attempts++
                    if ($script:attempts -lt 3) { throw (New-ApiException 'x' 400 $case.ErrorCode -Retryable:$case.Retryable) }
                    [pscustomobject]@{ data = [pscustomobject]@{ session_auth_hash = 'secret' } }
                }
                Wait-BrowserLogin (New-TestConfig) $login | Should Be $true
                $script:attempts | Should Be 3
            }
        }
        It 'stops on any other error' {
            Mock Invoke-WindscribeApi { throw (New-ApiException 'Broken' 400 1352) }
            { Wait-BrowserLogin (New-TestConfig) $login } | Should Throw 'Broken'
        }
        It 'gives up when the code expires' {
            Mock Start-Sleep { }
            Mock Invoke-WindscribeApi { throw (New-ApiException 'x' 400 1351) }
            $config = New-TestConfig
            $almostExpired = [pscustomobject]@{ Code = 'AB12-CD34'; Signature = 'sig'; Expires = (Get-Date).AddMilliseconds(300) }
            Wait-BrowserLogin $config $almostExpired | Should Be $false
            Test-Path $config.TokenPath | Should Be $false
        }
    }

    Describe 'Get-WindscribePort' {
        It 'reads the port and its expiry' {
            Mock Invoke-WindscribeApi { [pscustomobject]@{ data = [pscustomobject]@{ epf = [pscustomobject]@{ ext = 5000; int = 5000; start_ts = '1700000000' } } } }
            $port = Get-WindscribePort 'token'
            $port.Internal | Should Be 5000
            $port.External | Should Be 5000
            $port.Expires | Should Be ([DateTimeOffset]::FromUnixTimeSeconds(1700604800).LocalDateTime)
        }
        It 'returns nothing when no port is set' {
            Mock Invoke-WindscribeApi { [pscustomobject]@{ data = [pscustomobject]@{ epf = $false } } }
            Get-WindscribePort 'token' | Should BeNullOrEmpty
        }
    }

    Describe 'Invoke-PortRenewal' {
        Mock Get-WindscribeToken { 'token' }
        Mock Invoke-WindscribeApi { }
        Mock Restart-WindscribeConnection { }
        Mock Sync-QBittorrent { [pscustomobject]@{ Changed = $true; Text = 'synced' } }

        It 'keeps a valid port' {
            Mock Get-WindscribePort { [pscustomobject]@{ External = 5000; Internal = 5000; Expires = (Get-Date).AddDays(3) } }
            $config = New-TestConfig
            Invoke-PortRenewal $config | Should Match '^Port 5000'
            Get-SavedPort $config | Should Be 5000
            Assert-MockCalled Invoke-WindscribeApi -Times 0 -Exactly -Scope It
            Assert-MockCalled Restart-WindscribeConnection -Times 0 -Exactly -Scope It
        }
        It 'replaces a port that expires soon' {
            Mock Get-WindscribePort { [pscustomobject]@{ External = 5000; Internal = 5000; Expires = (Get-Date).AddHours(3) } }
            Invoke-PortRenewal (New-TestConfig) | Should Match '^New port'
            Assert-MockCalled Invoke-WindscribeApi -Times 1 -Exactly -Scope It -ParameterFilter { $Method -eq 'DELETE' }
            Assert-MockCalled Invoke-WindscribeApi -Times 1 -Exactly -Scope It -ParameterFilter { $Method -eq 'POST' }
            Assert-MockCalled Restart-WindscribeConnection -Times 1 -Exactly -Scope It
        }
    }

    Describe 'Repair-Connection' {
        Mock Start-Sleep { }
        Mock Get-WindscribeInterface { [pscustomobject]@{ Name = 'iftype53_2'; Alias = 'Windscribe' } }
        Mock Get-QBittorrentProcess { 'process' }

        It 'repeats until nothing needs fixing' {
            $script:results = $true, $true, $false
            $script:call = 0
            Mock Sync-QBittorrent { [pscustomobject]@{ Changed = $script:results[$script:call++]; Text = 'fixed' } }
            @(Repair-Connection (New-TestConfig)).Count | Should Be 2
            Assert-MockCalled Sync-QBittorrent -Times 3 -Exactly -Scope It
        }
        It 'stays silent when the connection is fine' {
            Mock Sync-QBittorrent { [pscustomobject]@{ Changed = $false; Text = '' } }
            Repair-Connection (New-TestConfig) | Should BeNullOrEmpty
            Assert-MockCalled Sync-QBittorrent -Times 1 -Exactly -Scope It
        }
        It 'does nothing when qBittorrent is closed' {
            Mock Get-QBittorrentProcess { }
            Mock Sync-QBittorrent { }
            Repair-Connection (New-TestConfig) | Should BeNullOrEmpty
            Assert-MockCalled Sync-QBittorrent -Times 0 -Exactly -Scope It
        }
    }

    Describe 'Sync-QBittorrent' {
        Mock Get-IniValue { '8089' }
        Mock Get-WindscribeInterface { [pscustomobject]@{ Name = 'iftype53_2'; Alias = 'Windscribe' } }

        It 'updates the port and the interface when they changed' {
            Mock Invoke-RestMethod { [pscustomobject]@{ listen_port = 1; current_network_interface = 'iftype53_1' } }
            (Sync-QBittorrent (New-TestConfig) 5000).Changed | Should Be $true
            Assert-MockCalled Invoke-RestMethod -Times 1 -Exactly -Scope It -ParameterFilter { $Body -match 'iftype53_2' -and $Body -match '5000' }
        }
        It 'changes nothing when qBittorrent is up to date' {
            Mock Invoke-RestMethod { [pscustomobject]@{ listen_port = 5000; current_network_interface = 'iftype53_2' } }
            (Sync-QBittorrent (New-TestConfig) 5000).Changed | Should Be $false
            Assert-MockCalled Invoke-RestMethod -Times 1 -Exactly -Scope It
        }
        foreach ($case in @{ Nodes = 0; Reconnected = $false; PreferenceWrites = 2 }, @{ Nodes = 90; Reconnected = $false; PreferenceWrites = 0 },
            @{ Nodes = 90; Reconnected = $true; PreferenceWrites = 2 }) {
            It "handles DHT with $($case.Nodes) nodes, reconnected: $($case.Reconnected)" {
                Mock Start-Sleep { }
                Mock Invoke-RestMethod { [pscustomobject]@{ listen_port = 5000; current_network_interface = 'iftype53_2'; dht = $true; dht_nodes = $case.Nodes } }
                Sync-QBittorrent (New-TestConfig) 5000 -Reconnected:$case.Reconnected | Out-Null
                Assert-MockCalled Invoke-RestMethod -Times $case.PreferenceWrites -Exactly -Scope It -ParameterFilter { $Uri -like '*setPreferences' }
            }
        }
    }
}
