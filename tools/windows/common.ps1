# Shared helpers for tools/windows (dot-source it: . "$PSScriptRoot/common.ps1").
$script:RepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

function Get-Pmd3Path {
    # Order: $env:PYMOBILEDEVICE3, the repo-root .venv, then PATH.
    $candidates = @(
        $env:PYMOBILEDEVICE3,
        (Join-Path $script:RepoRoot '.venv/Scripts/pymobiledevice3.exe')
    )
    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath $c)) { return (Resolve-Path -LiteralPath $c).Path }
    }
    $cmd = Get-Command pymobiledevice3 -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    throw ("pymobiledevice3 not found. Create the venv once:`n" +
           "  py -3 -m venv .venv`n" +
           "  .venv\Scripts\python -m pip install -r tools\windows\requirements.txt")
}

function Invoke-Pmd3 {
    # Runs pymobiledevice3 with plain (uncolored) output and returns stdout lines. Throws on a non-zero exit.
    param([Parameter(Mandatory)][string[]]$Arguments)
    $exe = Get-Pmd3Path
    $out = & $exe --no-color @Arguments 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw "pymobiledevice3 $($Arguments -join ' ') failed (exit $LASTEXITCODE). Is the iPhone unlocked, trusted and on USB?"
    }
    return $out
}

function Hide-Identifiers {
    # Masks MAC-like addresses and iPhone UDIDs in text (logs and output that may be shared).
    param([AllowNull()][string]$Text)
    if ($null -eq $Text) { return $Text }
    $t = [regex]::Replace($Text, '(?i)\b[0-9a-f]{2}([:-])[0-9a-f]{2}\1[0-9a-f]{2}\1[0-9a-f]{2}\1[0-9a-f]{2}\1[0-9a-f]{2}\b', 'xx:xx:xx:xx:xx:xx')
    # UDIDs: 00008150-001A74841EE0C01C (new style) and 40 hex digits (old style)
    $t = [regex]::Replace($t, '\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}\b', '<udid>')
    $t = [regex]::Replace($t, '\b[0-9A-Fa-f]{40}\b', '<udid>')
    return $t
}
