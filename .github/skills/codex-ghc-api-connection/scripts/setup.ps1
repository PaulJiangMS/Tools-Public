[CmdletBinding()]
param(
    [ValidateSet('Direct', 'Proxy')]
    [string]$Mode,
    [ValidateRange(1, 65535)]
    [int]$ProxyPort = 4141,
    [switch]$Apply,
    [switch]$SetDefault,
    [switch]$NoAutoStart,
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._-]{0,70}$')]
    [string]$Model = 'gpt-6.3-astra'
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$Utf8 = [Text.UTF8Encoding]::new($false, $true)

function Report([string]$Status, [hashtable]$Details = @{}) {
    $Details.status = $Status
    if ($Mode) { $Details.mode = $Mode }
    $Details | ConvertTo-Json -Compress
}

if (-not $Mode) {
    $choices = @('Direct Connection', 'API Proxy')
    if ([Console]::IsInputRedirected -or [Environment]::GetCommandLineArgs() -contains '-NonInteractive') {
        Report 'selection_required' @{ choices = $choices }
        return
    }
    $choice = Read-Host "1. Direct Connection (GitHub CLI + WebSocket)`n2. API Proxy (http://127.0.0.1:$ProxyPort)`nChoose 1 or 2, or press Enter to cancel"
    switch -Regex ($choice.Trim()) {
        '^(1|Direct|Direct Connection)$' { $Mode = 'Direct' }
        '^(2|Proxy|API Proxy)$' { $Mode = 'Proxy' }
        default { Report 'cancelled'; return }
    }
}

$UseProxy = $Mode -eq 'Proxy'
$Provider = if ($UseProxy) { 'copilot_api' } else { 'copilot-enterprise' }
$Endpoint = if ($UseProxy) { "http://127.0.0.1:$ProxyPort" } else { 'https://api.enterprise.githubcopilot.com' }

if ($UseProxy) { . (Join-Path $PSScriptRoot 'proxy.ps1') }

function Find-GitHubCli {
    $command = Get-Command gh.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { return $command.Source }
    foreach ($directory in @($env:ProgramFiles, $env:ProgramW6432, $env:LOCALAPPDATA)) {
        if (-not $directory) { continue }
        foreach ($relative in @('GitHub CLI\gh.exe', 'Programs\GitHub CLI\gh.exe', 'Microsoft\WinGet\Links\gh.exe')) {
            $candidate = Join-Path $directory $relative
            if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
        }
    }
}

function Install-GitHubCli {
    $manager = Get-Command winget.exe -CommandType Application -ErrorAction SilentlyContinue
    if (-not $manager) { throw 'winget_missing' }
    & $manager.Source install --id GitHub.cli --exact --source winget --silent --disable-interactivity *> $null
    $installed = Find-GitHubCli
    if (-not $installed) { throw 'gh_install_failed' }
    return $installed
}

function Test-GitHubOverride {
    return (Test-Path Env:GH_TOKEN) -or (Test-Path Env:GITHUB_TOKEN) -or (Test-Path Env:GH_DEBUG)
}

function Confirm-Login([string]$Gh) {
    & $Gh auth status --hostname github.com --active *> $null
    if ($LASTEXITCODE -eq 0) { return }
    Report 'waiting_for_github_login'
    $login = Start-Process -FilePath $Gh -ArgumentList @('auth', 'login', '--hostname', 'github.com', '--web') -WindowStyle Normal -PassThru
    if (-not $login.WaitForExit(600000)) { throw 'login_timeout' }
    if ($login.ExitCode -ne 0) { throw 'login_incomplete' }
    & $Gh auth status --hostname github.com --active *> $null
    if ($LASTEXITCODE -ne 0) { throw 'login_unverified' }
}

function New-Provider([string]$Gh, [hashtable]$Plan) {
    if ($UseProxy -and $Plan -and $Plan.Managed) {
        $nodeCommand = ConvertTo-Json -InputObject $Plan.Node -Compress
        $commandArgs = ConvertTo-Json -InputObject @($Plan.Entry, 'credential') -Compress
        return @"
[model_providers.$Provider]
name = "Copilot Proxy"
base_url = "$Endpoint"
wire_api = "responses"
supports_websockets = false
request_max_retries = 3
stream_max_retries = 3
stream_idle_timeout_ms = 300000

[model_providers.$Provider.auth]
command = $nodeCommand
args = $commandArgs
timeout_ms = 5000
refresh_interval_ms = 300000
"@
    }
    if ($UseProxy) {
        return @"
[model_providers.$Provider]
name = "Copilot Proxy"
base_url = "$Endpoint"
model_catalog_url = "$Endpoint/models"
requires_openai_auth = false
supports_websockets = false
wire_api = "responses"
request_max_retries = 3
stream_max_retries = 3
stream_idle_timeout_ms = 300000
"@
    }
    $binary = ConvertTo-Json -InputObject $Gh -Compress
    return @"
[model_providers.$Provider]
name = "GitHub Copilot Enterprise"
base_url = "$Endpoint"
wire_api = "responses"
supports_websockets = true
http_headers = { "Copilot-Integration-Id" = "codex" }

[model_providers.$Provider.auth]
command = $binary
args = ["auth", "token", "--hostname", "github.com"]
timeout_ms = 5000
refresh_interval_ms = 300000
"@
}

function Merge-Config([string]$Original, [string]$Block) {
    $newline = [Environment]::NewLine
    if ($Original.Contains([char]10)) {
        $newline = if ($Original.Contains(([string][char]13 + [char]10))) { [string][char]13 + [char]10 } else { [string][char]10 }
    }
    $section = [regex]::Match($Original, '(?m)^[ \t]*\[')
    $offset = if ($section.Success) { $section.Index } else { $Original.Length }
    $top = $Original.Substring(0, $offset)
    if ($SetDefault) {
        $selection = [ordered]@{ model = $Model; model_provider = $Provider }
        foreach ($name in $selection.Keys) {
            $assignment = "$name = " + (ConvertTo-Json -InputObject $selection[$name] -Compress)
            $key = '(?m)^[ \t]*["'']?' + $name + '["'']?[ \t]*='
            $line = $key + '[ \t]*(?:"[a-zA-Z0-9_./:-]+"|''[a-zA-Z0-9_./:-]+'')([ \t]*(?:#[^\r\n]*)?)(?=\r?$)'
            if ([regex]::IsMatch($top, $key)) {
                if (-not [regex]::IsMatch($top, $line)) { throw 'complex_config' }
                $top = [regex]::Replace($top, $line, $assignment + '$1')
            } else {
                $top = $assignment + $newline + $top
            }
        }
    }
    $prefix = $top + $Original.Substring($offset)
    if (-not $Block) { return $prefix }
    if ($prefix) { $prefix += $newline + $newline }
    return $prefix + ($Block -replace '\r?\n', $newline) + $newline
}

function Save-Config([string]$Path, [string]$Original, [string]$Updated, [bool]$Existed) {
    $directory = Split-Path -Parent $Path
    [void][IO.Directory]::CreateDirectory($directory)
    $staged = Join-Path $directory ([IO.Path]::GetRandomFileName())
    try {
        [IO.File]::WriteAllText($staged, $Updated, $Utf8)
        if ($Existed) {
            if (-not [IO.File]::Exists($Path) -or [IO.File]::ReadAllText($Path, $Utf8) -cne $Original) {
                throw 'config_changed'
            }
            [IO.File]::Replace($staged, $Path, [System.Management.Automation.Language.NullString]::Value)
        } else {
            if ([IO.File]::Exists($Path)) { throw 'config_changed' }
            [IO.File]::Move($staged, $Path)
        }
    } finally {
        if ([IO.File]::Exists($staged)) { [IO.File]::Delete($staged) }
    }
}

function Test-Provider([string]$Codex, [string]$Block) {
    $parent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
    $fixture = Join-Path $parent ('codex-connection-check-' + [guid]::NewGuid().ToString('N'))
    $blank = Join-Path $fixture 'empty'
    [void][IO.Directory]::CreateDirectory($blank)
    $process = [Diagnostics.Process]::new()
    try {
        $candidate = 'model = "' + $Model + '"' + [Environment]::NewLine + 'model_provider = "' + $Provider + '"' + [Environment]::NewLine + $Block
        [IO.File]::WriteAllText((Join-Path $fixture 'config.toml'), $candidate, $Utf8)
        $info = $process.StartInfo
        $info.FileName = $Codex
        $info.Arguments = 'exec --strict-config --ephemeral --skip-git-repo-check --sandbox read-only --json "Reply only with OK. Do not call tools."'
        $info.WorkingDirectory = $blank
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $info.RedirectStandardInput = $true
        $info.EnvironmentVariables['CODEX_HOME'] = $fixture
        $info.EnvironmentVariables['RUST_LOG'] = 'codex_core::client=info,codex_api::endpoint::responses_websocket=info,codex_http_client::client=info'
        foreach ($name in @('GH_TOKEN','GITHUB_TOKEN','GH_ENTERPRISE_TOKEN','GITHUB_ENTERPRISE_TOKEN','GH_DEBUG','OPENAI_API_KEY','OPENAI_BASE_URL','CODEX_API_KEY','CODEX_ACCESS_TOKEN','CODEX_THREAD_ID','CODEX_INTERNAL_ORIGINATOR_OVERRIDE')) {
            $info.EnvironmentVariables.Remove($name)
        }
        [void]$process.Start()
        $process.StandardInput.Close()
        $outputTask = $process.StandardOutput.ReadToEndAsync()
        $errorTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(55000)) {
            $process.Kill()
            throw 'probe_timeout'
        }
        $output = $outputTask.GetAwaiter().GetResult()
        $logs = $errorTask.GetAwaiter().GetResult() -replace '\x1b\[[0-9;]*m',''
        $events = $logs + [Environment]::NewLine + $output
        if ($events -match 'model_not_available_for_integrator') { throw 'integrator_rejected' }
        if ($process.ExitCode -ne 0) {
            if ($events -match '\b(401|403)\b') { throw 'access_denied' }
            if ($UseProxy) { throw 'proxy_probe_failed' }
            throw 'direct_probe_failed'
        }
        if (-not $UseProxy -and ($logs -notmatch 'status=101\b' -or $events -match '(falling back|fallback|switching)[^\r\n]*http')) {
            throw 'websocket_unconfirmed'
        }
        $completed = $false
        $answer = $false
        foreach ($line in $output -split '\r?\n') {
            if (-not $line.StartsWith('{')) { continue }
            $event = ConvertFrom-Json -InputObject $line -ErrorAction Stop
            if ($event.type -eq 'turn.completed') { $completed = $true }
            if ($event.type -eq 'item.completed' -and $event.item.type -eq 'agent_message' -and
                ([string]$event.item.text).Trim() -ceq 'OK') { $answer = $true }
        }
        if (-not ($completed -and $answer)) { throw 'incomplete_response' }
    } finally {
        $process.Dispose()
        $folder = Get-Item -LiteralPath $fixture -Force -ErrorAction SilentlyContinue
        if ($folder -and $folder.FullName -eq $fixture -and $folder.Parent.FullName -eq $parent -and
            $folder.Name -match '^codex-connection-check-[a-f0-9]{32}$' -and
            -not ($folder.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            Remove-Item -LiteralPath $folder.FullName -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

function Confirm-Proxy {
    try {
        $catalog = Invoke-WebRequest -Uri "$Endpoint/models" -NoProxy -TimeoutSec 5 -MaximumRedirection 0 -SkipHttpErrorCheck
    } catch {
        throw 'proxy_unavailable'
    }
    if ($catalog.StatusCode -in @(401, 403)) { throw 'proxy_auth_required' }
    if ($catalog.StatusCode -ne 200) { throw 'proxy_catalog_failed' }
    try {
        $data = $catalog.Content | ConvertFrom-Json -ErrorAction Stop
    } catch {
        throw 'proxy_catalog_failed'
    }
    if ($null -eq $data -or ($data -isnot [array] -and
        -not ($data.PSObject.Properties['models'] -or $data.PSObject.Properties['data']))) {
        throw 'proxy_catalog_failed'
    }
}

function Get-ProviderLines([string]$Text) {
    $section = ''
    $header = '^\[model_providers\.' + [regex]::Escape($Provider) + '(?:\.|\])'
    foreach ($line in $Text -split '\r?\n') {
        $value = $line.Trim()
        if ($value.StartsWith('[')) { $section = $value }
        if ($section -cmatch $header -and $value -and -not $value.StartsWith('#')) { "$section $value" }
    }
}

function Invoke-Setup([string]$ConfigDir) {
    $path = Join-Path $ConfigDir 'config.toml'
    $exists = [IO.File]::Exists($path)
    $original = ''
    if ($exists) {
        if ((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'unsafe_config_path' }
        $original = [IO.File]::ReadAllText($path, $Utf8)
    }
    $pattern = '(?m)^[ \t]*\[?[ \t]*["'']?model_providers["'']?[ \t]*\.[ \t]*["'']?' + [regex]::Escape($Provider) + '["'']?[ \t]*(?:\.|\]|=)'
    $present = $original -match $pattern
    if ($present -and -not $UseProxy -and (-not $Apply -or -not $SetDefault)) {
        Report 'already_configured'
        return
    }
    if ($original -match '(?m)^[ \t]*["'']?model_providers["'']?[ \t]*=' -or
        $original.Contains('"""') -or $original.Contains("'''")) { throw 'complex_config' }
    $codex = Get-Command codex.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $codex) { throw 'codex_missing' }
    $gh = $null
    $plan = $null
    if ($UseProxy) {
        if (-not $Apply) {
            Report 'preflight' @{ endpoint = $Endpoint; node_available = [bool](Find-ProxyNode); provider_exists = $present }
            return
        }
        $plan = Get-ProxyPlan
        if (-not $plan.Managed -and $present -and -not $SetDefault) {
            Report 'already_configured' @{ proxy = 'external' }
            return
        }
    }
    if (-not $UseProxy -or $plan.Managed) {
        $gh = Find-GitHubCli
        $overridePresent = Test-GitHubOverride
        if (-not $Apply) {
            Report 'preflight' @{ gh_installed = [bool]$gh; environment_override = $overridePresent }
            return
        }
        if ($overridePresent) { throw 'gh_environment_override' }
    }
    if ($UseProxy -and $plan.Managed -and -not $plan.Node) {
        Report 'installing_node_lts'
        $plan.Node = Install-ProxyNode
    }
    if ((-not $UseProxy -or $plan.Managed) -and -not $gh) {
        Report 'installing_github_cli'
        $gh = Install-GitHubCli
    }
    $block = New-Provider $gh $plan
    if ($present) {
        $expected = @(Get-ProviderLines $block)
        $current = @(Get-ProviderLines $original)
        if ($current.Count -ne $expected.Count -or (Compare-Object $expected $current -CaseSensitive)) {
            throw 'provider_conflict'
        }
        $updated = Merge-Config $original ''
    } else {
        $updated = Merge-Config $original $block
    }

    $details = @{ default_selected = [bool]$SetDefault; connection_verified = $true; websocket_verified = -not $UseProxy }
    try {
        if ($UseProxy -and $plan.Managed) { Install-ProxyRuntime $plan }
        if ($gh) { Confirm-Login $gh }
        if ($UseProxy) {
            if ($plan.Managed) {
                Start-ManagedProxy $plan $gh
                if (-not $NoAutoStart) { Enable-ProxyStartup $plan }
                $details.proxy = 'managed'
                $details.autostart = [IO.File]::Exists($plan.Shortcut)
            } else {
                $details.proxy = 'external'
            }
            Report 'checking_proxy'
        } else {
            Report 'checking_direct'
        }
        Test-Provider $codex.Source $block
        if ($original -cne $updated) { Save-Config $path $original $updated $exists }
    } catch {
        if ($UseProxy -and $plan.Managed) { Undo-ProxyStart $plan }
        throw
    }
    Report 'configured' $details
}

if ($MyInvocation.InvocationName -eq '.') { return }

try {
    $configDir = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $env:USERPROFILE '.codex' }
    Invoke-Setup $configDir
} catch {
    $reason = $_.Exception.Message
    if ($reason -notmatch '^[a-z]+(?:_[a-z]+)+$') { $reason = 'setup_failed' }
    Report $reason
    exit 2
}
