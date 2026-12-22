$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$installer = Join-Path $repo 'Windows\install-skills.ps1'
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('skill-hub-test-' + [Guid]::NewGuid().ToString('N'))
$source = Join-Path $testRoot 'source'
$destination = Join-Path $testRoot 'installed'
$skillName = 'ghc-worktree-fix'
$skillFile = Join-Path $destination "$skillName\SKILL.md"
$fixtureSkill = Join-Path $source ".github\skills\$skillName\SKILL.md"
$catalogPath = Join-Path $source 'skills.json'

function Assert($Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Assert-Fails([scriptblock]$Action, [string]$Expected) {
    $failure = $null
    try { & $Action | Out-Null } catch { $failure = $_ }
    Assert ($null -ne $failure) "Expected failure containing '$Expected'."
    Assert ($failure.ToString().Contains($Expected)) "Unexpected failure: $failure"
}

try {
    $null = New-Item -ItemType Directory -Path (Join-Path $source '.github') -Force
    Copy-Item -LiteralPath (Join-Path $repo '.github\skills') -Destination (Join-Path $source '.github\skills') -Recurse
    Copy-Item -LiteralPath (Join-Path $repo 'skills.json') -Destination $catalogPath
    $catalog = Get-Content -LiteralPath $catalogPath -Raw | ConvertFrom-Json
    $fixtureEntry = $catalog.skills | Where-Object { $_.name -eq $skillName }
    $expectedRequests = 1 + @($catalog.skills | ForEach-Object { $_.files }).Count

    $listed = @(& $installer -SourcePath $source -Destination $destination -List)
    Assert ($listed.Count -eq $catalog.skills.Count -and $skillName -in $listed.name) 'Catalog listing failed.'
    Assert (-not (Test-Path -LiteralPath $destination)) 'Listing created the destination.'
    Assert-Fails { & $installer -SourcePath $source -Destination $destination -Skill missing } 'Unknown skill'
    & $installer -SourcePath $source -Destination $destination -Skill $skillName -WhatIf
    Assert (-not (Test-Path -LiteralPath $destination)) 'WhatIf created the destination.'

    & $installer -SourcePath $source -Destination $destination -Skill $skillName
    $expectedHash = (Get-FileHash -LiteralPath $fixtureSkill).Hash
    Assert ((Get-FileHash -LiteralPath $skillFile).Hash -eq $expectedHash) 'Installed bytes differ.'
    Assert-Fails { & $installer -SourcePath $source -Destination $destination } 'already exists'
    Assert ((Get-FileHash -LiteralPath $skillFile).Hash -eq $expectedHash) 'Refused overwrite changed the skill.'

    $stale = Join-Path $destination "$skillName\stale.txt"
    Set-Content -LiteralPath $stale -Value 'Local modification'
    & $installer -SourcePath $source -Destination $destination -Force
    Assert (-not (Test-Path -LiteralPath $stale)) 'Replacement retained stale files.'

    $fixtureEntry.files += 'references/example.txt'
    $catalog | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $catalogPath
    Assert-Fails { & $installer -SourcePath $source -Destination $destination -Force } 'Cannot find path'
    Assert ((Get-FileHash -LiteralPath $skillFile).Hash -eq $expectedHash) 'Failed download changed the installed skill.'
    $resource = Join-Path $source ".github\skills\$skillName\references\example.txt"
    $null = New-Item -ItemType Directory -Path (Split-Path -Parent $resource)
    Set-Content -LiteralPath $resource -Value 'Supporting reference'
    & $installer -SourcePath $source -Destination $destination -Force
    Assert (Test-Path -LiteralPath (Join-Path $destination "$skillName\references\example.txt")) 'Nested resource missing.'

    $secondSkill = Join-Path $source '.github\skills\example-skill\SKILL.md'
    $null = New-Item -ItemType Directory -Path (Split-Path -Parent $secondSkill)
    Set-Content -LiteralPath $secondSkill -Value "---`nname: example-skill`ndescription: Test fixture`n---`n# Example"
    $catalog.skills += [pscustomobject]@{
        name = 'example-skill'; description = 'Test fixture'; files = @('SKILL.md')
    }
    $catalog | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $catalogPath
    $selectedDestination = Join-Path $testRoot 'selected'
    & $installer -SourcePath $source -Destination $selectedDestination -Skill example-skill
    Assert (-not (Test-Path -LiteralPath (Join-Path $selectedDestination $skillName))) 'Selection installed an unselected skill.'
    $allDestination = Join-Path $testRoot 'all'
    & $installer -SourcePath $source -Destination $allDestination
    Assert (Test-Path -LiteralPath (Join-Path $allDestination "$skillName\SKILL.md")) 'Install-all missed the first skill.'
    Assert (Test-Path -LiteralPath (Join-Path $allDestination 'example-skill\SKILL.md')) 'Install-all missed the second skill.'
    & $installer -SourcePath $source -Destination $allDestination -Force -WhatIf
    Assert (Test-Path -LiteralPath (Join-Path $allDestination 'example-skill\SKILL.md')) 'Force WhatIf changed an installed skill.'

    $fixtureEntry.files += '../escape.txt'
    $catalog | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $catalogPath
    Assert-Fails { & $installer -SourcePath $source -Destination $destination -Force } 'Invalid or duplicate file path'
    $fixtureEntry.files = @('SKILL.md')
    $catalog.skills += $fixtureEntry
    $catalog | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $catalogPath
    Assert-Fails { & $installer -SourcePath $source -Destination $destination -Force } 'Invalid or duplicate skill name'

    Copy-Item -LiteralPath (Join-Path $repo 'skills.json') -Destination $catalogPath
    $downloadState = @{ Fail = $false; Requests = [Collections.Generic.List[string]]::new() }
    function Invoke-WebRequest {
        param([switch]$UseBasicParsing, [string]$Uri, [string]$OutFile)
        $downloadState.Requests.Add($Uri)
        $prefix = 'https://raw.githubusercontent.com/PaulJiangMS/Tools-Public/test-ref/'
        Assert ($Uri.StartsWith($prefix)) "Unexpected download URL: $Uri"
        $relative = $Uri.Substring($prefix.Length).Replace('/', '\')
        $inputPath = Join-Path $source $relative
        if ($OutFile) {
            if ($downloadState.Fail) { throw 'Simulated network failure' }
            Copy-Item -LiteralPath $inputPath -Destination $OutFile
        } else {
            [pscustomobject]@{ Content = (Get-Content -LiteralPath $inputPath -Raw) }
        }
    }

    & $installer -Ref test-ref -Destination $destination -Force
    Assert ($downloadState.Requests.Count -eq $expectedRequests) 'Remote install did not fetch all catalog files.'
    foreach ($relative in @('SKILL.md', 'agents/openai.yaml', 'scripts/setup.ps1', 'scripts/proxy.ps1', 'scripts/api-proxy.mjs')) {
        $from = Join-Path $repo ".github\skills\codex-ghc-api-connection\$relative"
        $to = Join-Path $destination "codex-ghc-api-connection\$relative"
        Assert ((Get-FileHash -LiteralPath $from).Hash -eq (Get-FileHash -LiteralPath $to).Hash) "Remote install differs: $relative"
    }
    Assert ((Get-FileHash -LiteralPath $skillFile).Hash -eq $expectedHash) 'Remote install differs from source.'
    $downloadState.Fail = $true
    Assert-Fails { & $installer -Ref test-ref -Destination $destination -Force } 'Simulated network failure'
    Assert ((Get-FileHash -LiteralPath $skillFile).Hash -eq $expectedHash) 'Network failure changed the installed skill.'
    $leftovers = @(Get-ChildItem -LiteralPath $destination -Force | Where-Object Name -Like '.skill-install-*')
    Assert ($leftovers.Count -eq 0) 'Installer left staging directories after normal or download-failure paths.'
    Write-Output 'Skill hub tests passed.'
} finally {
    if (Test-Path -LiteralPath $testRoot) {
        Remove-Item -LiteralPath $testRoot -Recurse -Force
    }
}
