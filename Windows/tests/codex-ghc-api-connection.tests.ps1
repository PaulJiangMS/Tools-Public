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
    Write-Output 'Connection mode tests passed.'
} finally {
    if ([IO.File]::Exists($path)) { [IO.File]::Delete($path) }
    if ([IO.Directory]::Exists($folder)) { [IO.Directory]::Delete($folder) }
}
