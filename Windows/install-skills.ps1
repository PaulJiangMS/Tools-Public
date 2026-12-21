[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string[]]$Skill,
    [switch]$List,
    [string]$Destination = (Join-Path $HOME '.copilot\skills'),
    [switch]$Force,
    [string]$SourcePath,
    [string]$Ref = 'main'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$baseUrl = 'https://raw.githubusercontent.com/PaulJiangMS/Tools-Public/' +
    [Uri]::EscapeDataString($Ref)

if ($SourcePath) {
    $SourcePath = (Resolve-Path -LiteralPath $SourcePath).ProviderPath
    $catalogText = Get-Content -LiteralPath (Join-Path $SourcePath 'skills.json') -Raw
} else {
    $catalogText = (Invoke-WebRequest -UseBasicParsing -Uri "$baseUrl/skills.json").Content
}

$catalog = $catalogText | ConvertFrom-Json
if ($catalog.schemaVersion -ne 1 -or @($catalog.skills).Count -eq 0) {
    throw 'Unsupported or empty skill catalog.'
}

$names = @{}
foreach ($entry in $catalog.skills) {
    if ($entry.name -cnotmatch '^[a-z0-9]+(-[a-z0-9]+)*$' -or
        $names.ContainsKey($entry.name)) {
        throw "Invalid or duplicate skill name: $($entry.name)"
    }
    $names[$entry.name] = $true
    $files = @{}
    foreach ($file in $entry.files) {
        if ($file -isnot [string] -or
            $file -notmatch '^[a-zA-Z0-9_.-]+(/[a-zA-Z0-9_.-]+)*$' -or
            @($file.Split('/') | Where-Object { $_ -in @('.', '..') }).Count -gt 0 -or
            $files.ContainsKey($file)) {
            throw "Invalid or duplicate file path in $($entry.name): $file"
        }
        $files[$file] = $true
    }
    if (-not $files.ContainsKey('SKILL.md')) {
        throw "Missing SKILL.md in catalog entry: $($entry.name)"
    }
}

if ($Skill) {
    foreach ($name in $Skill) {
        if (-not $names.ContainsKey($name)) {
            throw "Unknown skill '$name'. Use -List to see available skills."
        }
    }
    $selected = @($catalog.skills | Where-Object { $_.name -in $Skill })
} else {
    $selected = @($catalog.skills)
}

if ($List) {
    $selected | Select-Object name, description
    return
}

$Destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
foreach ($entry in $selected) {
    $target = Join-Path $Destination $entry.name
    if ((Test-Path -LiteralPath $target) -and -not $Force) {
        throw "Skill already exists at '$target'. Review it first, then use -Force to replace it."
    }
}

foreach ($entry in $selected) {
    $target = Join-Path $Destination $entry.name
    if (-not $PSCmdlet.ShouldProcess($target, 'Install skill files (no skill commands are executed)')) {
        continue
    }

    $null = New-Item -ItemType Directory -Path $Destination -Force
    $staging = Join-Path $Destination ('.skill-install-' + [Guid]::NewGuid().ToString('N'))
    $payload = Join-Path $staging 'payload'
    $backup = Join-Path $staging 'backup'
    $null = New-Item -ItemType Directory -Path $payload
    try {
        foreach ($file in $entry.files) {
            $relative = ".github/skills/$($entry.name)/$file"
            $outputPath = Join-Path $payload $file.Replace('/', '\')
            $null = New-Item -ItemType Directory -Path (Split-Path -Parent $outputPath) -Force
            if ($SourcePath) {
                Copy-Item -LiteralPath (Join-Path $SourcePath $relative.Replace('/', '\')) -Destination $outputPath
            } else {
                Invoke-WebRequest -UseBasicParsing -Uri "$baseUrl/$relative" -OutFile $outputPath
            }
        }

        $skillText = Get-Content -LiteralPath (Join-Path $payload 'SKILL.md') -Raw
        if ($skillText -notmatch '\A---\r?\n' -or
            $skillText -notmatch ('(?m)^name:\s*' + [regex]::Escape($entry.name) + '\s*\r?$')) {
            throw "Downloaded SKILL.md does not identify skill '$($entry.name)'."
        }

        if (Test-Path -LiteralPath $target) {
            if (-not $Force) {
                throw "Skill appeared during installation at '$target'; refusing to overwrite it."
            }
            [IO.Directory]::Move($target, $backup)
        }
        try {
            [IO.Directory]::Move($payload, $target)
        } catch {
            if ((Test-Path -LiteralPath $backup) -and -not (Test-Path -LiteralPath $target)) {
                [IO.Directory]::Move($backup, $target)
            }
            throw
        }
        if (Test-Path -LiteralPath $backup) {
            Remove-Item -LiteralPath $backup -Recurse -Force
        }
        Write-Output "Installed $($entry.name) to $target"
    } finally {
        if (Test-Path -LiteralPath $backup) {
            Write-Warning "Previous skill preserved at '$backup'; reconcile it before removing '$staging'."
        } else {
            Remove-Item -LiteralPath $staging -Recurse -Force
        }
    }
}
