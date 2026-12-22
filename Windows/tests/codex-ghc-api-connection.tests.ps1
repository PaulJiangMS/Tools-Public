$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$setup = Join-Path $repo '.github\skills\codex-ghc-api-connection\scripts\setup.ps1'
$folder = Join-Path ([IO.Path]::GetTempPath()) ('connection-mode-' + [guid]::NewGuid().ToString('N'))
$path = Join-Path $folder 'config.toml'

function Assert($Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function New-DirectBlock {
    . $setup -Mode Direct
    New-Provider 'gh.exe'
}

function Invoke-ProxyTest([switch]$SwitchDefault, [switch]$FailProbe, [int]$Port = 4141) {
    . $setup -Mode Proxy -Apply -SetDefault:$SwitchDefault -ProxyPort $Port

    function Get-Command {
        param($Name, $CommandType, $ErrorAction)
        Assert ($Name -eq 'codex.exe') 'Proxy mode tried to locate another executable.'
        [pscustomobject]@{ Source = 'mock-codex' }
    }

    function Test-ProxyListening { return $true }
    function Get-ProxyOwner { return $null }
    function Get-ProxyLayout { @{ Managed = $true } }
    function Find-GitHubCli { throw 'Proxy mode checked gh.' }
    function Install-GitHubCli { throw 'Proxy mode installed gh.' }
    function Confirm-Login { throw 'Proxy mode started a login.' }

    function Invoke-WebRequest {
        param($Uri, [switch]$NoProxy, $TimeoutSec, $MaximumRedirection, [switch]$SkipHttpErrorCheck)
        Assert ($Uri -eq "http://127.0.0.1:$Port/models" -and $NoProxy) 'Wrong model endpoint.'
        [pscustomobject]@{ StatusCode = 200; Content = '{"models":[{"slug":"test"}]}' }
    }

    function Test-Provider($Codex, $Block) {
        Assert ($Codex -eq 'mock-codex') 'Unexpected Codex executable.'
        Assert ($Block -notmatch '(\.auth\]|http_headers|env_key)') 'Proxy inherited credentials.'
        if ($FailProbe) { throw 'simulated_failure' }
    }

    $events = @(Invoke-Setup $folder)
    $events[-1] | ConvertFrom-Json
}

function Test-ManagedInstall {
    . $setup -Mode Proxy -Apply -ProxyPort 47519
    $fixture = Join-Path $folder 'managed'
    $settings = Join-Path $fixture 'config.toml'
    $trace = [Collections.Generic.List[string]]::new()
    $case = @{ Cancel = $false; Fail = $true; Running = $false }

    function Get-Command {
        param($Name, $CommandType, $ErrorAction)
        Assert ($Name -eq 'codex.exe') 'Unexpected executable.'
        [pscustomobject]@{ Source = 'mock-codex' }
    }
    function Get-ProxyLayout {
        @{ Root = $fixture; Entry = Join-Path $fixture 'api-proxy.mjs'; Managed = $true
           Shortcut = Join-Path $fixture 'test.lnk'; Started = $null; NewShortcut = $false }
    }
    function Test-ProxyListening { return $case.Running }
    function Get-ProxyOwner { if ($case.Running) { return $true } }
    function Test-GitHubOverride { return $false }
    function Find-ProxyNode { if ($case.Running) { return 'node.exe' } }
    function Install-ProxyNode { $trace.Add('node'); return 'node.exe' }
    function Find-GitHubCli { return 'gh.exe' }
    function Confirm-Login {
        Assert ([IO.File]::Exists((Join-Path $fixture 'api-proxy.mjs'))) 'Runtime missing before login.'
        $trace.Add('authorize')
        if ($case.Cancel) { throw 'login_incomplete' }
    }
    function Start-ManagedProxy($Plan, $Gh) {
        if (-not $Plan.Listening) { $trace.Add('start') }
    }
    function Enable-ProxyStartup($Plan) {
        if (-not $case.Running) { $trace.Add('startup'); $Plan.NewShortcut = $true }
    }
    function Undo-ProxyStart($Plan) {
        if ($Plan.NewShortcut) { $trace.Add('undo') }
    }
    function Test-Provider($Codex, $Block) {
        Assert ($Block.Contains('[model_providers.copilot_api.auth]')) 'Missing local helper.'
        Assert (-not $Block.Contains('gh.exe')) 'Upstream credentials exposed to the local client.'
        $trace.Add('verify')
        if ($case.Fail) { throw 'simulated_failure' }
    }

    try {
        $failure = $null
        try { Invoke-Setup $fixture | Out-Null } catch { $failure = $_.Exception.Message }
        Assert ($failure -eq 'simulated_failure') 'Expected a failed model probe.'
        Assert (($trace -join ',') -eq 'node,authorize,start,startup,verify,undo') 'Bad setup or rollback order.'
        Assert (-not [IO.File]::Exists($settings)) 'Saved a failed setup.'

        $trace.Clear()
        $case.Cancel = $true
        $failure = $null
        try { Invoke-Setup $fixture | Out-Null } catch { $failure = $_.Exception.Message }
        Assert ($failure -eq 'login_incomplete') 'Login failure not reported.'
        Assert (($trace -join ',') -eq 'node,authorize') 'Started a service after cancellation.'

        $case.Cancel = $false
        $case.Fail = $false
        $trace.Clear()
        Invoke-Setup $fixture | Out-Null
        Assert ([IO.File]::Exists($settings)) 'Working proxy not saved.'
        $before = [IO.File]::ReadAllText($settings)
        $case.Running = $true
        $trace.Clear()
        Invoke-Setup $fixture | Out-Null
        Assert (($trace -join ',') -eq 'authorize,verify') 'Reinstalled or restarted an active proxy.'
        Assert ($before -ceq [IO.File]::ReadAllText($settings)) 'Repeated setup rewrote the profile.'
    } finally {
        [IO.File]::Delete($settings)
        [IO.File]::Delete((Join-Path $fixture 'api-proxy.mjs'))
        if ([IO.Directory]::Exists($fixture)) { [IO.Directory]::Delete($fixture) }
    }
}

try {
    $choice = pwsh -NoProfile -NonInteractive -File $setup | ConvertFrom-Json
    Assert ($choice.status -eq 'selection_required') 'No mode should be chosen automatically.'
    Assert (($choice.choices -join '|') -eq 'Direct Connection|API Proxy') 'Unexpected choices.'

    $direct = New-DirectBlock
    Assert ($direct.Contains('supports_websockets = true')) 'Direct requires WebSocket.'
    Assert ($direct.Contains('[model_providers.copilot-enterprise.auth]')) 'Direct lost its auth helper.'
    $null = New-Item -Path $folder -ItemType Directory
    $before = 'model_provider = "copilot-enterprise"' + [Environment]::NewLine + $direct
    [IO.File]::WriteAllText($path, $before)

    $failure = $null
    try { Invoke-ProxyTest -FailProbe } catch { $failure = $_.Exception.Message }
    Assert ($failure -eq 'simulated_failure') 'Expected a failed connection test.'
    Assert ([IO.File]::ReadAllText($path) -ceq $before) 'Failed probe changed settings.'

    $result = Invoke-ProxyTest
    $both = [IO.File]::ReadAllText($path)
    Assert ($result.connection_verified -and -not $result.websocket_verified) 'Expected an HTTP connection.'
    Assert ($both.StartsWith($before)) 'Adding a proxy changed existing settings.'
    Assert ($both.Contains('model_catalog_url = "http://127.0.0.1:4141/models"')) 'Proxy catalog missing.'
    Assert ($both.Contains('supports_websockets = false')) 'Proxy WebSocket must be disabled.'
    Assert ((Invoke-ProxyTest).status -eq 'already_configured') 'Repeated setup should be idempotent.'

    $result = Invoke-ProxyTest -SwitchDefault
    $switched = [IO.File]::ReadAllText($path)
    Assert ($result.default_selected -and $switched.Contains('model_provider = "copilot_api"')) 'Switch failed.'
    Assert ($switched.Contains($direct)) 'Switch changed Direct.'
    Assert ([regex]::Matches($switched, '\[model_providers\.copilot_api\]').Count -eq 1) 'Duplicate proxy section.'

    $failure = $null
    try { Invoke-ProxyTest -SwitchDefault -Port 5555 } catch { $failure = $_.Exception.Message }
    Assert ($failure -eq 'provider_conflict') 'Mismatched proxy should not be replaced.'
    Assert ([IO.File]::ReadAllText($path) -ceq $switched) 'Conflicting proxy changed settings.'
    Test-ManagedInstall
    Write-Output 'Connection mode tests passed.'
} finally {
    if ([IO.File]::Exists($path)) { [IO.File]::Delete($path) }
    if ([IO.Directory]::Exists($folder)) { [IO.Directory]::Delete($folder) }
}
