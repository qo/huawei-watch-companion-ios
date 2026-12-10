<#
.SYNOPSIS
  Streams the iPhone's live system log, filtered to the app's process. Ctrl+C stops it.
.DESCRIPTION
  Runs "pymobiledevice3 syslog live" over USB. MAC-like addresses and UDIDs are masked in the output.
  Nothing is written to disk: there is no -Out file, so raw lines are not kept.
.PARAMETER ProcessName
  Process name to keep (the app's executable name). Default: HuaSideload.
.PARAMETER Match
  Extra text filters; a line must contain every one of them (case-insensitive).
.EXAMPLE
  pwsh tools/windows/device-log.ps1
.EXAMPLE
  pwsh tools/windows/device-log.ps1 -Match 'watch','error'
#>
[CmdletBinding()]
param(
    [string]$ProcessName = 'HuaSideload',
    [string[]]$Match = @()
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/common.ps1"

$exe = Get-Pmd3Path
$logArgs = @('--no-color', 'syslog', 'live', '--process-name', $ProcessName)
foreach ($m in $Match) { $logArgs += @('--match-insensitive', $m) }

Write-Host "Streaming log for process '$ProcessName' (Ctrl+C to stop). Identifiers are masked." -ForegroundColor DarkGray
& $exe @logArgs 2>&1 | ForEach-Object { Hide-Identifiers ([string]$_) }
