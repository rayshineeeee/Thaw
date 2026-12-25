# Developing Thaw

Contribution requirements, review expectations, and security reporting are in the shared [Thaw/Floe policies](https://github.com/thaw-app/.github).

## Requirements

- macOS 26 or 27.
- Xcode 26.3 or later. CI tests with Xcode 26.6 and 27.0.

Thaw 2.x ships for macOS 26; 3.0 ships for macOS 27.

## Build

```sh
open Thaw.xcodeproj
```

## Code style

Configuration lives in [`.swiftlint.yml`](../.swiftlint.yml) and [`.swiftformat`](../.swiftformat).

```sh
swiftformat .
swiftlint lint --strict
```

## Tests

Use Swift Testing (`@Test` and `#expect`), not XCTest. Tests live in `ThawTests` and package test targets.

```sh
xcodebuild test -project Thaw.xcodeproj -scheme Thaw -destination 'platform=macOS' \
  CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO
```

## Project documentation

- [Architecture](ARCHITECTURE.md).
- [Assurance case](ASSURANCE_CASE.md).
- [Release verification](VERIFYING_RELEASES.md).
- [URI schemes](URI_SCHEMES.md).
- [Frequent issues](../FREQUENT_ISSUES.md).

## Check memory after repeated layout changes

On macOS 26, a cancelled observation can remain registered until the next
write to its source. Icon preferences and trigger settings may stay unchanged
for weeks. The regression test in `ObservedValuesTests` checks that both
cancellation and leaving the loop release the registration without a write.

Run these from the repository root to compare the Thaw 2 branch at the time
of the fix with the current checkout.

```sh
bash scripts/benchmark-observations.sh b82f2444
bash scripts/benchmark-observations.sh
```

Each run starts a new optimized process. After warmup it rebuilds subscriptions
for 25 items 5,000 times, checks the initial values and image updates, and
waits for all consumers to finish. Set `ITEMS` and `ROUNDS` to vary the load.
On macOS 26, `--native` also tests the direct Swift Observations loop used
in 2.1.0.

On one Apple silicon Mac running macOS 26.6.2, process footprint grew from
3.39 to 223.06 MiB before the fix and from 2.72 to 3.03 MiB after it.
This measures the observation workload in isolation. For the application,
measure the Release process and its XPC helpers separately with
`footprint --swapped <pid>`. Compare the same permissions, display layout,
settings and time since launch. Open, close and reopen Settings and both
editors, then check the settled footprint again with the panels closed.
