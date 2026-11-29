#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

tmp=$(mktemp -d -t ci-gate-test)
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/step.log" <<EOF
[12/40] Compiling SSHKit SSHConnection.swift
error: SwiftCompile normal arm64 $PWD/Packages/Core/Sources/SSHKit/SSHConnection.swift failed with a nonzero exit code.
$PWD/Packages/Core/Sources/SSHKit/SSHConnection.swift:12:5: $(printf '\033[1;31m')error: $(printf '\033[1;39m')cannot find 'foo' in scope$(printf '\033[0;0m')
  |    |- $(printf '\033[1;31m')error: $(printf '\033[1;39m')cannot find 'foo' in scope$(printf '\033[0;0m')
error: Build failed
error: fatalError
◇ Test catalogAndPreviewErrorsMapToSonioxErrors() started.
✔ Test catalogAndPreviewErrorsMapToSonioxErrors() passed after 0.006 seconds.
✘ Test listsDirectoryAndDownloadsFile() recorded an issue at SFTPIntegrationTests.swift:9:10: Caught error: .authenticationFailed
✘ Test listsDirectoryAndDownloadsFile() failed after 0.129 seconds with 1 issue.
✘ Test dropsError(failingCommand:) recorded an issue with 1 argument failingCommand → 2 at ShellTests.swift:40:7: Expectation failed: x == 1
$PWD/Packages/Core/Tests/LockKitTests/AppLockGateTests.swift:21: error: -[LockKitTests.AppLockGateTests testLocks] : XCTAssertTrue failed
$PWD/Packages/Core/Tests/LockKitTests/AppLockGateTests.swift:21: error: -[LockKitTests.AppLockGateTests testLocks] : XCTAssertTrue failed
Test Case '-[LockKitTests.AppLockGateTests testLocks]' failed (0.002 seconds).
✘ Test aVeryLongNameThatKeepsGoing() recorded an issue at VoiceBrainTests.swift:100:9: Expectation failed: (reply → "$(printf '%0150d' 0)") == "b"
Fatal error: Index out of range
error: Exited with unexpected signal code 5
✘ Test oneMore() recorded an issue at A.swift:1:1: Expectation failed: false
✘ Test run with 3 tests in 2 suites failed after 1.000 seconds with 3 issues.
EOF

cat > "$tmp/want" <<EOF
Packages/Core/Sources/SSHKit/SSHConnection.swift:12:5: error: cannot find 'foo' in scope
✘ listsDirectoryAndDownloadsFile() at SFTPIntegrationTests.swift:9:10: Caught error: .authenticationFailed
✘ dropsError(failingCommand:) with 1 argument failingCommand → 2 at ShellTests.swift:40:7: Expectation failed: x == 1
Packages/Core/Tests/LockKitTests/AppLockGateTests.swift:21: error: -[LockKitTests.AppLockGateTests testLocks] : XCTAssertTrue failed
✘ aVeryLongNameThatKeepsGoing() at VoiceBrainTests.swift:100:9: Expectation failed: (reply → "$(printf '%066d' 0)
Fatal error: Index out of range
... 2 more failure lines in the step log
EOF

Scripts/ci-gate.sh summary "$tmp/step.log" > "$tmp/got"
diff -u "$tmp/want" "$tmp/got"
