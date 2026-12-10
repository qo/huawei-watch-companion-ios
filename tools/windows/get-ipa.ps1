<#
.SYNOPSIS
  Downloads the unsigned IPA from the latest successful ci.yml run for a branch and verifies its SHA-256.
.DESCRIPTION
  Uses the GitHub CLI (gh, logged in). Downloads artifact companion-unsigned-ipa into build/ipa/<run-id>/, then checks
  the IPA against the .sha256 file that the build wrote. Warns if the run was for another commit than the local HEAD.
.PARAMETER Branch
  Branch to take the run from. Default: the current branch.
.PARAMETER RunId
  Use this run instead of the latest successful one.
.EXAMPLE
  pwsh tools/windows/get-ipa.ps1
#>
[CmdletBinding()]
param(
    [string]$Branch,
    [string]$RunId
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/common.ps1"

if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { throw 'GitHub CLI (gh) not found. Install it and run: gh auth login' }
if (-not $Branch) { $Branch = (& git -C $script:RepoRoot rev-parse --abbrev-ref HEAD).Trim() }
$localHead = (& git -C $script:RepoRoot rev-parse HEAD).Trim()

if (-not $RunId) {
    $runs = gh run list --workflow ci.yml --branch $Branch --status success --limit 1 --json databaseId,headSha,createdAt | ConvertFrom-Json
    if (-not $runs -or $runs.Count -eq 0) {
        throw "No successful ci.yml run for branch '$Branch'. Push the branch and wait for CI, or pass -RunId."
    }
    $RunId = [string]$runs[0].databaseId
    $runSha = [string]$runs[0].headSha
} else {
    $runSha = (gh run view $RunId --json headSha | ConvertFrom-Json).headSha
}
if ($runSha -ne $localHead) {
    Write-Warning "Run $RunId built commit $($runSha.Substring(0,10)), your HEAD is $($localHead.Substring(0,10)). Push or pull to match."
}

$dest = Join-Path $script:RepoRoot "build/ipa/$RunId"
New-Item -ItemType Directory -Force -Path $dest | Out-Null
gh run download $RunId --name companion-unsigned-ipa --dir $dest
if ($LASTEXITCODE -ne 0) { throw "gh run download failed for run $RunId" }

$ipa = Get-ChildItem -Path $dest -Filter '*.ipa' -Recurse | Select-Object -First 1
$shaFile = Get-ChildItem -Path $dest -Filter '*.ipa.sha256' -Recurse | Select-Object -First 1
if (-not $ipa -or -not $shaFile) { throw "Artifact is missing the .ipa or .ipa.sha256 file in $dest" }

$expected = ((Get-Content -LiteralPath $shaFile.FullName -TotalCount 1) -split '\s+')[0].ToLowerInvariant()
$actual = (Get-FileHash -LiteralPath $ipa.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
if ($actual -ne $expected) {
    throw "SHA-256 mismatch for $($ipa.Name): expected $expected, got $actual. Do not install this file."
}
Write-Host "Verified $($ipa.Name)"
Write-Host "SHA256: $actual"
Write-Host "Run:    $RunId (commit $($runSha.Substring(0,10)))"
Write-Output $ipa.FullName
