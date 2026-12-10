<#
.SYNOPSIS
  Shows the iPhone's iOS version and whether Developer Mode is on. Read-only.
.DESCRIPTION
  Uses pymobiledevice3 over USB. Reads lockdown info and amfi developer-mode-status; changes nothing on the phone.
  The UDID and device name are not printed.
.EXAMPLE
  pwsh tools/windows/device-info.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/common.ps1"

$info = Invoke-Pmd3 -Arguments @('lockdown', 'info')
$text = ($info -join "`n")
$start = $text.IndexOf('{')
$end = $text.LastIndexOf('}')
if ($start -lt 0 -or $end -lt $start) {
    throw 'Could not read lockdown info. Unlock the iPhone, tap "Trust This Computer", and try again.'
}
$values = $text.Substring($start, $end - $start + 1) | ConvertFrom-Json

"Device:      $($values.ProductType)"
"iOS:         $($values.ProductVersion) (build $($values.BuildVersion))"

$devMode = (Invoke-Pmd3 -Arguments @('amfi', 'developer-mode-status') | Select-Object -Last 1).Trim()
"Developer Mode: $devMode"

if ($devMode -ne 'true') {
    @"

Developer Mode is OFF. Needed to install a sideloaded app (iOS 16 and later):
  1. On the iPhone, go to Settings > Privacy & Security and scroll to the bottom.
     If "Developer Mode" is missing there, reveal it on the PC:
       .venv\Scripts\pymobiledevice3 amfi reveal-developer-mode
     (run it with the iPhone unlocked; it makes the toggle appear on the phone)
  2. Turn Developer Mode on, restart the iPhone, and confirm after the restart.
  Enabling it from the PC also works (the command restarts the iPhone):
       .venv\Scripts\pymobiledevice3 amfi enable-developer-mode
"@ | Write-Host
    exit 1
}
Write-Host 'Developer Mode is on. You can install signed apps.'
