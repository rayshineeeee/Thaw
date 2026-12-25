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

### Check the other sources of growth

Use the same build configuration, menu, permissions and display layout
for each pair of runs. Record physical footprint for the main app and
each live XPC service. Keep login, settled idle, open panels and closed
panels separate. These measurements are from an Apple silicon Mac on
macOS 26.6.2.
They describe individual workloads. They cannot establish a whole-app
speedup or a long-term ceiling.

- Repeating the observation check above with 25 items gave 219.98 MiB of
  growth before the fix and 0.15 MiB afterward. With 61 items and 2,000
  rebuilds the corresponding figures were 213.75 and 0.28 MiB. A longer
  fixed-only run with `ITEMS=20 ROUNDS=50000` grew from 2.56 to 2.94 MiB
  over 3.05 million registrations. The last 20,000 rounds added 0.02 MiB.
  Another run using the direct Swift Observations API from 2.1.0
  (`bash scripts/benchmark-observations.sh --native`) grew by 220.03 MiB
  over 5,000 rebuilds of 25 items. On the same workload the replacement
  grew by 0.16 MiB and stayed level for the last 3,000 rounds.
- Cancel a notification subscriber before it can accept a burst. The old
  channel suspended one sender per post. In a burst of 5,000 posts all 5,000
  test objects survived cancellation. None survived with the bounded
  stream. Check `cancellationReleasesPendingSend` for the regression test.
- Replace the windows for 20 menu items 205 times. Use a distinct 64 by 44
  pixel image each time. After the first 100 inserts, the next 4,000 added
  59.97 MiB in an isolated cache harness using the original insertion and
  pruning code. The final count fell from 4,100 entries to 20, with no
  measurable growth in the fixed harness. The harness used stand-ins for
  the surrounding services. The in-app test
  `repeatedWindowReplacementKeepsOnlyCurrentImages` checks both the real
  image store and its eviction order after every replacement batch.
- Compare `ec3db4ac` with `b936055f` in the same Debug test host. Fill a
  visible `LayoutBarContainer` with fixture items and alternate the entire
  image dictionary 40 times between 48 by 44 and 50 by 44 pixel thumbnails
  at scale 2. Wait for every item to reach the expected width and check
  the rightmost edge after each update. Median elapsed times over five
  runs fell from 44.69 to 4.11 ms for 20 icons and from 603.16 to 17.65 ms
  for 60 icons. The owner of the row now lays out all changed items together.
- Request an entire section of 20 items in the live capture selector. A
  release-optimized Swift harness ran six alternating batches of 5,000
  calls and checked counts and window IDs. The median dropped from 5,995
  to 25 ns per selection when reusing the section. Filtering two watched
  icons took 5,611 and 2,740 ns respectively. These times exclude screen
  capture, image decoding and drawing.

### Check the capture helper

For a pixel comparison, prepare Core Graphics images before timing. Vary
icon width, vertical offset, color space, alpha and display scale. Include
odd widths, transparent spacers, a final icon with alpha 1, and crops at
fractional coordinates. Compare the IDs, dimensions, scale, row stride
and all returned bytes against individual Core Graphics crops. The
`cropMatchesCoreGraphics` and `invalidRowCopy` tests check the row-copy
path and when to fall back to Core Graphics.

In a Swift helper benchmark built with `-O`, 288 ordinary batches returned
6,000 identical frames (19,548,330 pixels). For an all-clear 16,070 by 66
strip above the 4 MiB encoding limit, the original helper returned 60 blank
frames. The new helper returned none. It kept all 60 when any icon had
visible pixels. Nine interleaved rounds on fresh 66-pixel-high BGRA strips
gave these median times for encoding and extracting mixed icons.

| Icons | Original | With row copies |
| ---: | ---: | ---: |
| 17 | 193 µs | 53 µs |
| 20 | 224 µs | 62 µs |
| 60 | 723 µs | 180 µs |

An all-clear 20-icon strip took 86 µs before and 63 µs after. The timing
excludes fixture generation, screen capture, logging and XPC transport.

### Check panel lifetime and capture

In a test host with isolated preferences, create an offscreen 950 by 650
point window containing the General pane inside `SettingsView`. Force
layout, drop the hosting view and close the window. Check weak references
after the main run loop drains. In 105 cycles, both references cleared
each time. The first layout added about 26 MiB. With the search and language
changes, footprint after the 105th close was 0.08 MiB above the fifth.
This test excludes visible window backing stores and system animations.

For a live check, use an independently signed test bundle with separate
preferences. Get permission to switch apps first. Quit the installed copy,
launch the test build, confirm the permission checks and item count, then
take samples at 5, 15, 30 and 60 seconds. Include both XPC services when
present. Open Search, verify a visible capture and offscreen icons, then
check that the helper exits after Search closes. When a group fails,
look for single-window retries only for missing previews. The cadence
test `failedCaptureCadence` checks that a fully failing section waits
0.5, 1 and then 2 seconds between attempts at the default 4 fps. A
working section must keep its original rate. Open Settings and confirm
that the window appears. Quit the test bundle and reopen the original app.

### Release measurements on macOS 26.6.2

The unmodified Thaw 2 source at `b82f2444` and the fork were built in
Release with Xcode, then signed locally under the same separate test
identity. Both ran on the same 20-item menu (3 visible, 17 hidden) with
Accessibility and Screen Recording enabled. Both received the same
launch arguments to skip setup and update checks. Each row is a separate
launch. Memory is the sum of physical footprints for the main process
and all running bundled helpers, sampled via `proc_pid_rusage`. CPU is
the combined user and system time of processes alive at both samples,
converted from Mach ticks and divided by wall time from seconds 5 to
60. Short-lived helpers may be missed. Port counts are for the main
process only, sampled every 10 seconds from about second 5 to 55.

| Revision | 15 s | 30 s | 60 s | CPU, one core | Mach ports, first to last |
| --- | ---: | ---: | ---: | ---: | ---: |
| `b82f2444` | 70.41 MiB | 70.42 MiB | 70.06 MiB | 1.13% | 536 to 533 |
| `100df86d` | 28.72 MiB | 29.36 MiB | 29.63 MiB | 0.14% | 232 to 222 |
| `fad28ffe` | 29.02 MiB | 28.95 MiB | 29.11 MiB | 0.33% | 227 to 218 |

At `fad28ffe` the app used 22.36 MiB at the 60-second sample and its
item helper used 6.75 MiB. The first minute included two layout checks
with the items already in place and no icon captures in the idle trace.
The reference run included four all-section screenshot updates. The
final build used 50.61 MiB with Search open and 43.94 MiB six seconds
after closing it. The capture helper exited by the first one-second
sample after closing. Settings reached 69.35 MiB. The reference panels
did not remain visible long enough for a matched comparison.

ScreenCaptureKit intermittently rejected grouped requests with error
`-3811` on both the original source and the fork. In an earlier run
the fork received all 17 hidden icons. On the final run, the helper
detected fully transparent images for the hidden group. The individual
visible-window retries also returned transparent pixels. The app dropped
the blank images. In four seconds of Search the visible group made four
attempts instead of the 16 seen before the backoff. There were also
three rounds of two individual requests before those windows reached
their retry limit. A successful synthetic pixel test cannot guarantee
live previews when the operating system provides no visible pixels.

The permission and preview checks need a real Mac. The unit tests use a
separate test data store and cannot establish WindowServer behavior.
For local verification, run the test command in this document or split
it into `build-for-testing` and `test-without-building`. The latter was
run on arm64 with parallel testing off, with a temporary home for the
test host and `XCODE_RUNNING_FOR_PLAYGROUNDS=1` to suppress the main app's
normal startup. Xcode reported 3,536 passes, zero failures and one skip
across 406 suites. The skipped test requires the fallback used before
macOS 26. Strict SwiftLint reported zero violations.

Neither a one-minute sample nor an accelerated test can bound memory
after weeks of use. Watch the main app and helpers separately during
display changes, sleep and wake, rebuilding layout rows, opening and
closing panels and restarting menu bar apps. Compare heap growth with
graphics allocations before attributing a high total to any one source.
