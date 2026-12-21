---
name: ghc-worktree-fix
description: 'Diagnose and fix GitHub Copilot desktop worktree preparation failures for Azure Repos when terminal Git works but the app reports Repository authentication failed, Cannot prompt because user interactivity has been disabled, or could not read Username. Verify the bundled Git versus system Git Credential Manager difference, then apply a credential helper fix only to the affected Azure Repos host.'
---

# GitHub Copilot worktree authentication fix

## Scope and safety

Use for Azure Repos HTTPS authentication failures while Copilot prepares a
worktree. This is not a code, branch, VHD, or worktree-corruption repair.

- Use read-only Git probes against the existing checkout. Never recreate the
  worktree, change the remote, switch branches, or run builds to diagnose auth.
- Never print credentials, tokens, authorization headers, or credential-manager
  `get` / Git `credential fill` output. Do not enable HTTP credential tracing.
- Do not clear the credential store, disable security settings, enable plaintext
  storage, or change the unscoped `credential.helper`.
- Persistent changes affect the user's global Git config. Explain the exact host
  and change, and obtain approval unless already authorized.
- Do not repeatedly suggest checking the account or Retry after those failed.
- A successful Git probe verifies repository access, not worktree creation.

## 1. Identify the actual host and configuration

Use the repo path supplied by the user or discovered from configured repositories.
Run in the app's command environment so its bundled Git and inherited overrides
remain in effect. These PowerShell examples require replacing the repo placeholder.
For a legacy Azure Repos URL, replace `<organization>` with the organization
confirmed by the user. Never use a wildcard or derive the trusted host from `origin`.

```powershell
$repo = '<absolute existing repository path>'
$legacyHost = '<organization>.visualstudio.com'
$remote = git -C $repo remote get-url origin
if ($LASTEXITCODE -ne 0) { throw 'Cannot read origin URL' }
$uri = [Uri]$remote
if ($uri.Scheme -ne 'https' -or
    $uri.Host -notin @('dev.azure.com', $legacyHost)) {
    throw 'Expected an Azure Repos HTTPS URL on dev.azure.com or the confirmed legacy host'
}
$hostName = $uri.Host
$key = "credential.https://$hostName.helper"
Get-Command git -All | Select-Object Source
git -C $repo config --show-origin --get-all credential.helper
git -C $repo config --show-origin --get-all $key
git config --global --get-all $key
```

Exit code 1 from `config --get-all` means the key is absent; other errors need
investigation. Inspect host-specific helper overrides and
`credential.https://<host>.useHttpPath` if needed. Avoid dumping unrelated config
or environment values that may contain tokens.

`dev.azure.com` and `<organization>.visualstudio.com` are separate host matches.
A repair for one does not cover the other. Only change the host actually failing.
Do not disable `useHttpPath`: Azure Repos may need it to identify the organization.

## 2. Prove the helper-specific failure without changing configuration

Locate the installed system Git Credential Manager, not the copy inside the
app's `github-copilot-git-*` directory. The following path was verified on the
original machine; check it instead of assuming it exists elsewhere.

```powershell
$manager = 'C:\Program Files\Git\ucrt64\bin\git-credential-manager.exe'
if (-not (Test-Path -LiteralPath $manager -PathType Leaf)) {
    throw 'Locate the system Git Credential Manager before continuing'
}
& $manager --version
git credential-manager --version
$helper = '!"' + $manager.Replace('\', '/') + '"'

git -C $repo ls-remote --exit-code origin HEAD
$defaultExit = $LASTEXITCODE
git -c "$key=" -c "$key=$helper" -C $repo ls-remote --exit-code origin HEAD
$overrideExit = $LASTEXITCODE
if ($defaultExit -eq 0) { throw 'Default authentication works; do not apply this fix automatically' }
if ($overrideExit -ne 0) { throw 'System helper did not resolve authentication; do not persist this fix' }
```

Keep the probe noninteractive. The app normally already disables prompting;
outside that environment, set `GIT_TERMINAL_PROMPT=0` and `GCM_INTERACTIVE=never`
only for the probe process. Do not modify persistent environment variables.

The empty helper value resets the inherited helper chain, and the next value
selects the system executable. The leading `!` and embedded quotes are important
for an executable path containing spaces.

If comparing the system `git.exe` directly, remember that inherited
`GIT_EXEC_PATH` can still point it to the app's bundled helpers. Clear that
variable only in the comparison process and restore it afterward. Calling the
system Git executable alone does not isolate its helper.

## 3. Apply an approved, host-scoped fix

First record the existing ordered global values for `$key`, including empty
entries and whether the key was absent. If the approved configuration already
exists and access succeeds, make no changes. If different values already exist,
inspect and explain them before replacing anything; preserve their order for
rollback. Do not append duplicate entries on retries.

For a host with no existing global helper entries, after approval:

```powershell
git config --global --add $key ''
if ($LASTEXITCODE -ne 0) { throw 'Failed to reset the host helper chain' }
git config --global --add $key $helper
if ($LASTEXITCODE -ne 0) {
    throw 'Failed to add system helper; restore the recorded previous host configuration'
}
git config --global --get-all $key
git -C $repo ls-remote --exit-code origin HEAD
if ($LASTEXITCODE -ne 0) {
    throw 'Authentication still fails; restore the recorded previous host configuration'
}
```

If either write or final verification fails, perform the rollback below before
reporting the failure. Do not leave an empty helper chain as the repair.

Equivalent config, shown for illustration only:

```gitconfig
[credential "https://dev.azure.com"]
    helper =
    helper = !"C:/Program Files/Git/ucrt64/bin/git-credential-manager.exe"
```

For the legacy host, use the exact confirmed hostname in the section URL.
Do not add both sections unless both hosts require and pass the repair probe.

## 4. Verify the app outcome

Tell the user which host was fixed and that read-only access now succeeds.
Ask them to click Retry in the original failed session. Do not create a duplicate
session or claim the worktree is repaired until app preparation actually succeeds.

If it still fails, inspect the current error's actual host, URL rewrites,
repo-local or command-line helper overrides, and app logs. Do not keep appending
helper entries. Distinguish auth failures from network, permissions, and worktree
errors. Collect the current serving desktop build with `get_app_info` if preparing
an app bug report; do not substitute a Git, CLI, or SDK version.

## Rollback

Read the current host-specific global entries first. If another process or user
has changed them since this repair, reconcile before removing anything.
Remove only this host's helper key, then re-add the previously recorded values
in their original order, including empty entries:

```powershell
git config --global --unset-all $key
if ($LASTEXITCODE -ne 0) { throw 'Failed to remove the repaired host helper entries' }
# If the key was previously absent, stop here.
# Otherwise re-add each recorded value with:
# git config --global --add $key $previousValue
# Check each write's exit code.
```

Never restore an entire old `.gitconfig` over unrelated subsequent changes.

## Verified behavior

With the same bundled Git, the noninteractive probe failed with the bundled
credential manager and succeeded with the system manager. Each host required
its own override. This confirms the workaround, not the underlying cause.
