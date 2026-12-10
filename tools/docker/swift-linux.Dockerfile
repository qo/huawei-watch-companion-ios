# Linux Swift toolchain for testing Packages/WatchCore on Windows/Linux hosts (tools/swift-test.ps1).
# Pinned by tag; CI also runs the same tests on macOS.
FROM swift:6.2-noble
RUN apt-get update && apt-get install -y --no-install-recommends libsqlite3-dev && rm -rf /var/lib/apt/lists/*
