# 8. Build numbers and shipping

## Status

Accepted

## Context

App Store Connect rejects a reused build number. Commit counts drop when history is rewritten. The iOS and Mac Catalyst uploads are two separate builds of one version, each with its own export-compliance question. Mixing Xcode and `xcodebuild` runs can leave the CodeSign step marked up to date while the binary on disk is unsigned; an unsigned build loses the app-group entitlement and cannot read the Keychain credentials.

## Decision

- `Scripts/ship.sh` uses minutes since 2020-01-01 as the build number.
- `Scripts/asc-compliance.py` answers export compliance for every build of the version until both are cleared.
- `Scripts/install-mac.sh` checks the team identifier and rebuilds clean when the app is unsigned.

## Consequences

Build numbers only climb. Two ships in one minute would collide.
