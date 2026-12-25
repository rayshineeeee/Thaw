#!/bin/bash
# Run from a Thaw 2 checkout. Pass a git revision to test that revision's
# observedValues implementation, e.g. b82f2444. On macOS 26 or newer,
# --native exercises the direct Observations loop used by Thaw 2.1.0.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/thaw-observations.XXXXXXXX")
trap 'rm -rf "$work"' EXIT

if [[ ${1:-} == --native ]]; then
    helper=-DDIRECT_OBSERVATIONS
else
    source_file=Thaw/Utilities/ConcurrencyHelpers.swift
    if [[ $# -gt 0 ]]; then
        git show "$1:$source_file" > "$work/source.swift"
        source_file="$work/source.swift"
    fi

    # Compile only the observation helper so the test needs no UI, packages or permissions.
    helper="$work/ObservedValues.swift"
    sed -n -e '/^import /{ /AsyncAlgorithms/!p; }' \
        -e '/^\/\/ MARK: - Observed Values/,/^\/\/ MARK: - Task Timeout/p' \
        "$source_file" > "$helper"
fi
xcrun swiftc -swift-version 6 -default-isolation MainActor -O -parse-as-library \
    "$helper" scripts/ObservationBenchmark.swift -o "$work/benchmark"
"$work/benchmark" "${ROUNDS:-5000}" "${ITEMS:-25}"
