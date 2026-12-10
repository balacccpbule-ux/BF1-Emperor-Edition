$ErrorActionPreference = 'Stop'

function Get-EmperorRepoRoot {
    return (Split-Path -Parent $PSScriptRoot)
}

function Get-EmperorManifest {
    $manifestPath = Join-Path (Get-EmperorRepoRoot) 'manifest.json'
    if (-not (Test-Path -LiteralPath $manifestPath)) {
        throw "Missing manifest.json at $manifestPath"
    }
    return (Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json)
}

function Get-DefaultRuntimeDir {
    param([string]$Override)
    if (-not [string]::IsNullOrWhiteSpace($Override)) {
        return $Override.Trim()
    }
    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        return (Join-Path $env:LOCALAPPDATA 'BF1Emperor')
    }
    return (Join-Path $env:USERPROFILE 'AppData\Local\BF1Emperor')
}

function Test-IsLowIntegrity {
    try {
        $groups = (& whoami.exe /groups 2>$null) -join "`n"
        return ($groups -match 'S-1-16-4096')
    } catch {
        return $false
    }
}

function Read-EmperorState {
    param([string]$RuntimeDir)
    $path = Join-Path $RuntimeDir 'state.json'
    if (Test-Path -LiteralPath $path) {
        try {
            return (Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json)
        } catch {}
    }
    return $null
}

function Save-EmperorState {
    param(
        [string]$RuntimeDir,
        [hashtable]$State
    )
    if (-not (Test-Path -LiteralPath $RuntimeDir)) {
        New-Item -ItemType Directory -Path $RuntimeDir -Force | Out-Null
    }
    $path = Join-Path $RuntimeDir 'state.json'
    $json = $State | ConvertTo-Json -Depth 6
    [System.IO.File]::WriteAllText($path, $json, [System.Text.UTF8Encoding]::new($false))
}

function Find-Battlefield1Dir {
    param(
        [string]$Override,
        [string]$RuntimeDir
    )
    $candidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($Override)) {
        $candidates.Add($Override.Trim().TrimEnd('\'))
    }
    if (-not [string]::IsNullOrWhiteSpace($RuntimeDir)) {
        $st = Read-EmperorState -RuntimeDir $RuntimeDir
        if ($st -and $st.gameDir) { $candidates.Add([string]$st.gameDir) }
    }

    # Registry lookups
    $regPaths = @(
        @{ Path = 'HKLM:\SOFTWARE\EA Games\Battlefield 1'; Name = 'Install Dir' },
        @{ Path = 'HKLM:\SOFTWARE\WOW6432Node\EA Games\Battlefield 1'; Name = 'Install Dir' },
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Steam App 1238840'; Name = 'InstallLocation' }
    )
    foreach ($rp in $regPaths) {
        try {
            $val = (Get-ItemProperty -LiteralPath $rp.Path -Name $rp.Name -ErrorAction SilentlyContinue).($rp.Name)
            if (-not [string]::IsNullOrWhiteSpace($val)) {
                $candidates.Add($val.Trim().TrimEnd('\'))
            }
        } catch {}
    }

    # Steam libraryfolders.vdf lookup
    $steamDir = Find-SteamDir -RuntimeDir $RuntimeDir
    if ($steamDir) {
        $candidates.Add((Join-Path $steamDir 'steamapps\common\Battlefield 1'))
        $libVdf = Join-Path $steamDir 'steamapps\libraryfolders.vdf'
        if (Test-Path -LiteralPath $libVdf) {
            try {
                $vdfText = Get-Content -LiteralPath $libVdf -Raw -Encoding UTF8
                $matches = [regex]::Matches($vdfText, '"path"\s+"([^"]+)"')
                foreach ($m in $matches) {
                    $libPath = $m.Groups[1].Value -replace '\\\\', '\'
                    $candidates.Add((Join-Path $libPath 'steamapps\common\Battlefield 1'))
                }
            } catch {}
        }
    }

    # Common drives fallback
    foreach ($drv in [System.IO.DriveInfo]::GetDrives()) {
        if ($drv.DriveType -in @([System.IO.DriveType]::Fixed, [System.IO.DriveType]::Removable)) {
            $root = $drv.Name.TrimEnd('\')
            $candidates.Add("$root\SteamLibrary\steamapps\common\Battlefield 1")
            $candidates.Add("$root\Steam\steamapps\common\Battlefield 1")
            $candidates.Add("$root\Program Files (x86)\Steam\steamapps\common\Battlefield 1")
            $candidates.Add("$root\Program Files\EA Games\Battlefield 1")
            $candidates.Add("$root\Games\Battlefield 1")
        }
    }

    foreach ($c in ($candidates | Select-Object -Unique)) {
        if ([string]::IsNullOrWhiteSpace($c) -or -not (Test-Path -LiteralPath $c)) { continue }
        if ((Test-Path -LiteralPath (Join-Path $c 'BF1OFFLINE.exe')) -or (Test-Path -LiteralPath (Join-Path $c 'bf1.exe'))) {
            return $c
        }
    }
    return $null
}

function Find-SteamDir {
    param(
        [string]$Override,
        [string]$RuntimeDir
    )
    $candidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($Override)) {
        $candidates.Add($Override.Trim().TrimEnd('\'))
    }
    if (-not [string]::IsNullOrWhiteSpace($RuntimeDir)) {
        $st = Read-EmperorState -RuntimeDir $RuntimeDir
        if ($st -and $st.steamDir) { $candidates.Add([string]$st.steamDir) }
    }
    foreach ($rp in @(
        @{ Path = 'HKCU:\Software\Valve\Steam'; Name = 'SteamPath' },
        @{ Path = 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam'; Name = 'InstallPath' },
        @{ Path = 'HKLM:\SOFTWARE\Valve\Steam'; Name = 'InstallPath' }
    )) {
        try {
            $val = (Get-ItemProperty -LiteralPath $rp.Path -Name $rp.Name -ErrorAction SilentlyContinue).($rp.Name)
            if (-not [string]::IsNullOrWhiteSpace($val)) {
                $candidates.Add(($val -replace '/', '\').Trim().TrimEnd('\'))
            }
        } catch {}
    }
    foreach ($drv in [System.IO.DriveInfo]::GetDrives()) {
        if ($drv.DriveType -eq [System.IO.DriveType]::Fixed) {
            $r = $drv.Name.TrimEnd('\')
            $candidates.Add("$r\Program Files (x86)\Steam")
            $candidates.Add("$r\Steam")
        }
    }
    foreach ($c in ($candidates | Select-Object -Unique)) {
        if (-not [string]::IsNullOrWhiteSpace($c) -and (Test-Path -LiteralPath (Join-Path $c 'Steam.exe'))) {
            return $c
        }
    }
    return $null
}

function Find-SteamAccountId {
    param(
        [string]$SteamDir,
        [string]$Override
    )
    if (-not [string]::IsNullOrWhiteSpace($Override)) {
        return $Override.Trim()
    }
    if ([string]::IsNullOrWhiteSpace($SteamDir)) { return $null }

    # Prefer MostRecent user in loginusers.vdf
    $loginVdf = Join-Path $SteamDir 'config\loginusers.vdf'
    if (Test-Path -LiteralPath $loginVdf) {
        try {
            $raw = Get-Content -LiteralPath $loginVdf -Raw -Encoding UTF8
            $blocks = [regex]::Matches($raw, '"(7656119\d{10})"\s*\{([^\}]*)\}')
            foreach ($b in $blocks) {
                if ($b.Groups[2].Value -match '"MostRecent"\s+"1"') {
                    $steam64 = [uint64]$b.Groups[1].Value
                    $acct32 = [string]($steam64 - [uint64]76561197960265728)
                    if (Test-Path -LiteralPath (Join-Path $SteamDir "userdata\$acct32")) {
                        return $acct32
                    }
                }
            }
        } catch {}
    }

    $udDir = Join-Path $SteamDir 'userdata'
    if (Test-Path -LiteralPath $udDir) {
        $dirs = Get-ChildItem -LiteralPath $udDir -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '^\d+$' -and $_.Name -ne '0' } |
            Sort-Object LastWriteTime -Descending
        if ($dirs.Count -gt 0) {
            return $dirs[0].Name
        }
    }
    return $null
}

function Get-RecommendedThreads {
    try {
        $cpus = @(Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop)
        $phys = 0
        $logi = 0
        foreach ($c in $cpus) {
            $phys += [int]$c.NumberOfCores
            $logi += [int]$c.NumberOfLogicalProcessors
        }
        # Intel 12th/13th/14th-gen hybrid heuristic: P-cores = 2*P + E == logi => P = (logi - phys) if HT enabled on P-cores
        if ($phys -gt 0 -and $logi -gt $phys -and $logi -lt (2 * $phys)) {
            $pCores = $logi - $phys
            if ($pCores -ge 4 -and $pCores -le 12) {
                return $pCores
            }
        }
        if ($phys -ge 4) {
            return [Math]::Min($phys, 8)
        }
    } catch {}
    $envCount = [Environment]::ProcessorCount
    if ($envCount -ge 4) { return [Math]::Min($envCount, 8) }
    return 4
}

function Get-EffectiveProxy {
    param([string]$ExplicitProxy)
    if (-not [string]::IsNullOrWhiteSpace($ExplicitProxy)) {
        return $ExplicitProxy.Trim()
    }
    foreach ($v in @($env:HTTPS_PROXY, $env:HTTP_PROXY, $env:ALL_PROXY)) {
        if (-not [string]::IsNullOrWhiteSpace($v)) {
            if ($v -notmatch '^https?://') { return "http://$v" }
            return $v.Trim()
        }
    }
    try {
        $inet = Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
        if ($inet -and [int]$inet.ProxyEnable -eq 1 -and -not [string]::IsNullOrWhiteSpace($inet.ProxyServer)) {
            $ps = [string]$inet.ProxyServer
            if ($ps -match 'https=([^;]+)') { $ps = $Matches[1] }
            elseif ($ps -match 'http=([^;]+)') { $ps = $Matches[1] }
            elseif ($ps -match ';') { $ps = ($ps -split ';')[0] }
            if ($ps -notmatch '^https?://') { $ps = "http://$ps" }
            return $ps.Trim()
        }
    } catch {}
    return $null
}

function Invoke-DownloadFileWithVerify {
    param(
        [Parameter(Mandatory = $true)][string]$Url,
        [Parameter(Mandatory = $true)][string]$DestPath,
        [string]$ExpectedSha256,
        [string]$ProxyUrl
    )
    $parent = Split-Path -Parent $DestPath
    if (-not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    if ((Test-Path -LiteralPath $DestPath) -and -not [string]::IsNullOrWhiteSpace($ExpectedSha256)) {
        $existingHash = (Get-FileHash -LiteralPath $DestPath -Algorithm SHA256).Hash
        if ($existingHash -ieq $ExpectedSha256) {
            Write-Host "  [缓存命中] $(Split-Path -Leaf $DestPath) SHA-256 校验通过，跳过下载。" -ForegroundColor Green
            return
        }
    }

    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12 -bor [System.Net.SecurityProtocolType]::Tls11 -bor [System.Net.SecurityProtocolType]::Tls
    $tmpPath = "$DestPath.tmp"
    if (Test-Path -LiteralPath $tmpPath) { Remove-Item -LiteralPath $tmpPath -Force -ErrorAction SilentlyContinue }

    $wc = New-Object System.Net.WebClient
    $wc.Headers.Add('User-Agent', 'BF1-Emperor-Edition/1.0')
    if (-not [string]::IsNullOrWhiteSpace($ProxyUrl)) {
        $wc.Proxy = New-Object System.Net.WebProxy($ProxyUrl)
        Write-Host "  [网络] 使用代理下载: $ProxyUrl" -ForegroundColor Gray
    }
    try {
        Write-Host "  [下载] $Url" -ForegroundColor Cyan
        $wc.DownloadFile($Url, $tmpPath)
    } finally {
        $wc.Dispose()
    }

    if (-not [string]::IsNullOrWhiteSpace($ExpectedSha256)) {
        $gotHash = (Get-FileHash -LiteralPath $tmpPath -Algorithm SHA256).Hash
        if ($gotHash -ine $ExpectedSha256) {
            Remove-Item -LiteralPath $tmpPath -Force -ErrorAction SilentlyContinue
            throw "SHA-256 mismatch for ${Url}: expected $ExpectedSha256, got $gotHash"
        }
        Write-Host "  [校验] SHA-256 匹配 ($gotHash)" -ForegroundColor Green
    }
    Move-Item -LiteralPath $tmpPath -Destination $DestPath -Force
}

function Get-ConfigCredentialsStatus {
    param([string]$GameDir)
    $cfgPath = Join-Path $GameDir 'config.txt'
    if (-not (Test-Path -LiteralPath $cfgPath)) { return 'MISSING' }
    $email = ''
    $pass = ''
    foreach ($line in (Get-Content -LiteralPath $cfgPath -Encoding UTF8 -ErrorAction SilentlyContinue)) {
        if ($line -match '^\s*EA_email\s*=\s*(.*)$') { $email = $Matches[1].Trim() }
        elseif ($line -match '^\s*EA_password\s*=\s*(.*)$') { $pass = $Matches[1].Trim() }
    }
    if ([string]::IsNullOrWhiteSpace($email) -or [string]::IsNullOrWhiteSpace($pass) -or
        $email -eq 'your_ea_email@example.com' -or $pass -eq 'your_ea_password_here') {
        return 'PLACEHOLDER'
    }
    return 'CONFIGURED'
}
