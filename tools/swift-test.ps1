# Runs the WatchCore/WatchStore unit tests on Windows in a Linux Swift container (Docker Desktop required).
#   pwsh tools/swift-test.ps1                 # all tests
#   pwsh tools/swift-test.ps1 --filter Sleep  # extra arguments go to `swift test`
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$image = 'watchcore-swift:6.2'
if (-not (docker images -q $image)) {
    docker build -q -t $image -f "$root/tools/docker/swift-linux.Dockerfile" "$root/tools/docker" | Out-Null
}
$pkg = (Resolve-Path "$root/Packages/WatchCore").Path
# Build products go to a named volume, not the Windows bind mount (much faster, and no stray .build in the tree).
# Set WATCHCORE_BUILD_VOLUME to give parallel checkouts (git worktrees) their own build cache.
$volume = if ($env:WATCHCORE_BUILD_VOLUME) { $env:WATCHCORE_BUILD_VOLUME } else { 'watchcore-build' }
docker run --rm -v "${pkg}:/pkg" -v "${volume}:/build" -w /pkg $image `
    swift test --scratch-path /build @args
exit $LASTEXITCODE
