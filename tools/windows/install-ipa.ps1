<#
.SYNOPSIS
  Installs an already SIGNED .ipa on the connected iPhone with pymobiledevice3.
.DESCRIPTION
  Refuses unsigned IPAs: the CI IPA has no signature and will not install. Sign it first (Sideloadly or AltStore,
  docs/INSTALL.md), then install the signed copy. The IPA must contain Payload/*.app/embedded.mobileprovision and
  _CodeSignature/CodeResources. Use -WhatIf to check the IPA without installing.
.PARAMETER Ipa
  Path to the signed .ipa.
.EXAMPLE
  pwsh tools/windows/install-ipa.ps1 -Ipa build/signed/HuaSideload-signed.ipa -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$Ipa
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/common.ps1"
Add-Type -AssemblyName System.IO.Compression.FileSystem

if (-not (Test-Path -LiteralPath $Ipa -PathType Leaf)) { throw "No such file: $Ipa" }
$ipaPath = (Resolve-Path -LiteralPath $Ipa).Path
if ([IO.Path]::GetExtension($ipaPath) -ne '.ipa') { throw "Expected an .ipa file, got: $ipaPath" }

$zip = [IO.Compression.ZipFile]::OpenRead($ipaPath)
try {
    $names = $zip.Entries | ForEach-Object { $_.FullName }
} finally {
    $zip.Dispose()
}
$hasProfile = @($names | Where-Object { $_ -match '^Payload/[^/]+\.app/embedded\.mobileprovision$' }).Count -gt 0
$hasSeal = @($names | Where-Object { $_ -match '^Payload/[^/]+\.app/_CodeSignature/CodeResources$' }).Count -gt 0
if (-not ($hasProfile -and $hasSeal)) {
    throw ("REFUSED: $(Split-Path -Leaf $ipaPath) is not signed (no embedded.mobileprovision or code signature).`n" +
           'Sign it with Sideloadly or AltStore first (docs/INSTALL.md), then install the signed IPA.')
}

$hash = (Get-FileHash -LiteralPath $ipaPath -Algorithm SHA256).Hash.ToLowerInvariant()
Write-Host "IPA:    $(Split-Path -Leaf $ipaPath)"
Write-Host "SHA256: $hash"

if ($PSCmdlet.ShouldProcess($ipaPath, 'Install on the connected iPhone')) {
    $exe = Get-Pmd3Path
    & $exe --no-color apps install $ipaPath
    if ($LASTEXITCODE -ne 0) { throw "Install failed (exit $LASTEXITCODE). Check Developer Mode (device-info.ps1) and that the profile is trusted on the iPhone." }
    Write-Host 'Installed. On the iPhone: Settings > General > VPN & Device Management > trust the developer app, if asked.'
}
