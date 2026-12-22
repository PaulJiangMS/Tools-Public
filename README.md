# Tools-Public

## Linux
`curl -fsSL https://raw.githubusercontent.com/PaulJiangMS/Tools-Public/main/Linux/setup-wsl.sh | bash`

## Windows
`powershell -Command "Invoke-WebRequest -Uri https://raw.githubusercontent.com/PaulJiangMS/Tools-Public/main/Windows/install.ps1 -OutFile install.ps1; .\install.ps1; Remove-Item -Path install.ps1"`

## Copilot skill hub

- [ghc-worktree-fix](.github/skills/ghc-worktree-fix/SKILL.md): Diagnose Copilot
  desktop Azure Repos worktree authentication failures and, with approval, use a
  host-specific system Git Credential Manager override.
- [codex-ghc-api-connection](.github/skills/codex-ghc-api-connection/SKILL.md): Configure
  GitHub Copilot in Codex on Windows. Choose **Direct Connection** for Copilot
  Enterprise with GitHub CLI and WebSocket, or **API Proxy** to reuse a
  compatible local gateway or install the included Node.js service
  (default `http://127.0.0.1:4141`). The PowerShell 7 setup script verifies
  the selected connection before saving it.

### Install on Windows

Install all skills from this hub with one remote PowerShell command (no clone
required):

```powershell
powershell -NoProfile -Command "Invoke-WebRequest -UseBasicParsing -ErrorAction Stop -Uri https://raw.githubusercontent.com/PaulJiangMS/Tools-Public/main/Windows/install-skills.ps1 -OutFile install-skills.ps1; .\install-skills.ps1"
```

By default, skills are installed to `$HOME\.copilot\skills`. Installation only
copies files; it never runs the skill's commands or changes Git credentials.
The download URL becomes available after these changes are merged to `main`.
The downloaded `install-skills.ps1` remains in the current directory for review
and reuse. To list skills instead of installing, add `-List` after
`.\install-skills.ps1` inside the quoted command. To install a single skill, add
`-Skill` followed by its name. The installer also supports PowerShell 7.

From a local checkout, use `-SourcePath` to install without network access:

```powershell
.\Windows\install-skills.ps1 -SourcePath . -Skill ghc-worktree-fix
```

To install the Copilot connection skill in the default Codex skills directory:

```powershell
.\Windows\install-skills.ps1 -Skill codex-ghc-api-connection -Destination (Join-Path $HOME '.codex\skills')
```

Omit `-Skill` to install all catalog entries, or pass multiple names with
`-Skill name1,name2`. Use `-Destination <directory>` for another skills directory,
`-WhatIf` to preview without writing, and `-Force` to replace an existing skill
after reviewing it. Replacement removes the old skill directory, including local
edits; a failed replacement attempts to restore the previous directory.
`-Ref <branch-or-tag>` selects the remote catalog and files (default: `main`).

Skills under `.github/skills` also serve as repository-local Copilot skills.
`Windows/install.ps1` remains the separate software installer.

For a new local proxy, setup checks for Node.js 22+ and GitHub CLI, installs
missing dependencies through WinGet, and prompts for GitHub sign-in if needed.
The included proxy forwards requests to GitHub Copilot Enterprise and starts
at Windows sign-in for the current user. Pass `-NoAutoStart` to skip creating
the shortcut, or remove the matching shortcut in `shell:startup`. Existing
third-party proxies keep their own authentication and startup settings.

### Add a skill

Create `.github/skills/<name>/SKILL.md` with `name` and `description` frontmatter.
Register its name, description and complete relative file list in
[`skills.json`](skills.json). Names must use lowercase letters, digits and
single hyphens between words. File paths are relative to the skill directory;
use `/` for nested resources and include `SKILL.md`. The installer copies only
listed files, so include any supporting scripts, references or templates.

Run `.\Windows\tests\install-skills.tests.ps1` for the installer and
`.\Windows\tests\codex-ghc-api-connection.tests.ps1` for the connection modes
in PowerShell 7. Both use temporary destinations and mocks. Run
`node --test Windows/tests/codex-ghc-api-proxy.tests.mjs` for the HTTP proxy.
