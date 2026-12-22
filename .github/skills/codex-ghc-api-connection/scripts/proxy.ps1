function Find-ProxyNode {
    $candidate = Get-Command node.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    $paths = @()
    if ($env:ProgramFiles) { $paths += Join-Path $env:ProgramFiles 'nodejs\node.exe' }
    if ($candidate) { $paths += $candidate.Source }
    foreach ($path in ($paths | Select-Object -Unique)) {
        if (-not [IO.File]::Exists($path)) { continue }
        $release = & $path --version 2>$null
        if ($LASTEXITCODE -eq 0 -and $release -match '^v(\d+)\.' -and [int]$Matches[1] -ge 22) {
            return $path
        }
    }
}

function Install-ProxyNode {
    $winget = Get-Command winget.exe -CommandType Application -ErrorAction SilentlyContinue
    if (-not $winget) { throw 'winget_missing' }
    & $winget.Source install --id OpenJS.NodeJS.LTS --exact --source winget --silent --disable-interactivity *> $null
    $node = Find-ProxyNode
    if (-not $node) { throw 'node_install_failed' }
    return $node
}

function Get-ProxyLayout {
    $local = [Environment]::GetFolderPath('LocalApplicationData')
    $startup = [Environment]::GetFolderPath('Startup')
    if (-not $local -or -not $startup) { throw 'windows_profile_unavailable' }
    $root = Join-Path $local "CodexGhcApiConnection\proxy\$ProxyPort"
    return @{
        Root = $root
        Entry = Join-Path $root 'api-proxy.mjs'
        Shortcut = Join-Path $startup "Codex Copilot API Proxy ($ProxyPort).lnk"
        Started = $null
        NewShortcut = $false
        Managed = $true
    }
}

function Test-ProxyListening {
    $listeners = [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners()
    foreach ($listener in $listeners) {
        if ($listener.Port -eq $ProxyPort -and $listener.Address.ToString() -in @('127.0.0.1', '0.0.0.0', '::')) {
            return $true
        }
    }
    return $false
}

function Get-ProxyOwner([hashtable]$Plan) {
    try {
        $health = Invoke-RestMethod -Uri "$Endpoint/health" -NoProxy -MaximumRedirection 0 -TimeoutSec 2
    } catch {
        return
    }
    if (-not $health -or -not $health.PSObject.Properties['service'] -or $health.service -cne 'codex-ghc-api-connection') {
        return
    }
    $owner = Get-Process -Id ([int]$health.pid) -ErrorAction SilentlyContinue
    if (-not $owner -or $owner.ProcessName -ne 'node' -or -not $owner.CommandLine -or
        -not $owner.CommandLine.Contains($Plan.Entry, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'proxy_port_busy'
    }
    return $owner
}

function Get-ProxyPlan {
    $plan = Get-ProxyLayout
    $plan.Listening = Test-ProxyListening
    if ($plan.Listening -and -not (Get-ProxyOwner $plan)) {
        Confirm-Proxy
        $plan.Managed = $false
        return $plan
    }
    $plan.Node = Find-ProxyNode
    return $plan
}

function Install-ProxyRuntime([hashtable]$Plan) {
    $source = Join-Path $PSScriptRoot 'api-proxy.mjs'
    if (-not [IO.File]::Exists($source)) { throw 'proxy_source_missing' }
    [void][IO.Directory]::CreateDirectory($Plan.Root)
    if ((Get-Item -LiteralPath $Plan.Root -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw 'unsafe_proxy_path'
    }
    if (Test-Path -LiteralPath $Plan.Entry) {
        $entry = Get-Item -LiteralPath $Plan.Entry -Force
        if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint -or
            (Get-FileHash -LiteralPath $Plan.Entry).Hash -ne (Get-FileHash -LiteralPath $source).Hash) {
            throw 'proxy_runtime_conflict'
        }
    } else {
        Report 'installing_proxy'
        [IO.File]::Copy($source, $Plan.Entry, $false)
    }
}


function Start-ManagedProxy([hashtable]$Plan, [string]$Gh) {
    $Plan.Arguments = '"{0}" start {1} "{2}"' -f $Plan.Entry, $ProxyPort, $Gh
    if ($Plan.Listening) { return }
    if (Test-ProxyListening) { throw 'proxy_port_busy' }
    Report 'starting_proxy'
    $Plan.Started = Start-Process -FilePath $Plan.Node -ArgumentList $Plan.Arguments -WorkingDirectory $Plan.Root -WindowStyle Hidden -PassThru
    for ($attempt = 0; $attempt -lt 24; $attempt++) {
        if ($Plan.Started.HasExited) { throw 'proxy_start_failed' }
        Start-Sleep -Milliseconds 300
        $owner = Get-ProxyOwner $Plan
        if ($owner) {
            if ($owner.Id -ne $Plan.Started.Id) { throw 'proxy_port_busy' }
            return
        }
    }
    throw 'proxy_start_timeout'
}

function Enable-ProxyStartup([hashtable]$Plan) {
    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut($Plan.Shortcut)
    if (Test-Path -LiteralPath $Plan.Shortcut) {
        if ($shortcut.TargetPath -ne $Plan.Node -or $shortcut.Arguments -cne $Plan.Arguments) {
            throw 'proxy_startup_conflict'
        }
        return
    }
    $shortcut.TargetPath = $Plan.Node
    $shortcut.Arguments = $Plan.Arguments
    $shortcut.WorkingDirectory = $Plan.Root
    $shortcut.Description = "Codex Copilot API Proxy - 127.0.0.1:$ProxyPort"
    $shortcut.WindowStyle = 7
    $shortcut.Save()
    if (-not [IO.File]::Exists($Plan.Shortcut)) { throw 'proxy_startup_failed' }
    $Plan.NewShortcut = $true
}

function Undo-ProxyStart([hashtable]$Plan) {
    if ($Plan.NewShortcut -and [IO.File]::Exists($Plan.Shortcut)) {
        $shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut($Plan.Shortcut)
        if ($shortcut.TargetPath -eq $Plan.Node -and $shortcut.Arguments -ceq $Plan.Arguments) {
            [IO.File]::Delete($Plan.Shortcut)
        }
    }
    if ($Plan.Started -and -not $Plan.Started.HasExited) {
        $Plan.Started.Kill()
        [void]$Plan.Started.WaitForExit(5000)
    }
}
