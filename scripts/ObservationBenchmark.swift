//
//  ObservationBenchmark.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
import Observation

/// The settings stay alive across layout rebuilds. Only the icon cache changes.
/// A cancelled subscription must not need a future settings edit to release its state.
@Observable
private final class Model {
    var images = [Int: Int]()
    var preferAppIcon = false
    var controlled = Set<Int>()
    var color: Int?
}

@main
private enum ObservationBenchmark {
    private static func footprintMiB() -> Double {
        var usage = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        precondition(status == 0, "Cannot measure process memory")
        return Double(usage.ri_phys_footprint) / 1_048_576
    }

    private final class Deliveries {
        var count = 0

        func watch(_ getter: @escaping @MainActor () -> some Sendable & Equatable) -> Task<Void, Never> {
            Task {
                #if DIRECT_OBSERVATIONS
                    let changes = Observations { getter() }
                #else
                    let changes = observedValues(getter)
                #endif
                for await value in changes {
                    precondition(value == getter(), "Stale value delivered")
                    count += 1
                }
            }
        }

        func waitFor(_ expected: Int) async {
            let deadline = ContinuousClock.now + .seconds(5)
            while count < expected {
                precondition(ContinuousClock.now < deadline, "Missing deliveries")
                await Task.yield()
            }
            precondition(count == expected, "Spurious deliveries")
        }
    }

    private static func rebuild(model: Model, items: Int, revision: Int) async {
        let events = Deliveries()
        var tasks = [events.watch { [weak model] in model?.color }]
        for tag in 0 ..< items {
            tasks.append(events.watch { [weak model] in model?.images[tag] })
            tasks.append(events.watch { [weak model] in model?.preferAppIcon })
            tasks.append(events.watch { [weak model] in model?.controlled.contains(tag) ?? false })
        }
        await events.waitFor(tasks.count)
        model.images = Dictionary(uniqueKeysWithValues: (0 ..< items).map { ($0, revision) })
        await events.waitFor(tasks.count + items)
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
    }

    static func main() async {
        guard CommandLine.arguments.count == 3, let rounds = Int(CommandLine.arguments[1]), rounds > 0, let items = Int(CommandLine.arguments[2]), items > 0
        else {
            fatalError("ROUNDS and ITEMS must be positive integers")
        }
        let model = Model()
        print("Rebuilds: \(rounds), items: \(items), subscriptions per rebuild: \(3 * items + 1)")
        print("Rebuilds completed\tProcess footprint (MiB)")
        for round in -10 ... rounds {
            await rebuild(model: model, items: items, revision: round)
            if round >= 0, round % max(1, rounds / 5) == 0 || round == rounds {
                try? await Task.sleep(for: .milliseconds(25))
                print(round, String(format: "%.2f", footprintMiB()), separator: "\t")
            }
        }
        withExtendedLifetime(model) {}
    }
}
