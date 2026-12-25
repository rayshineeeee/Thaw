//
//  MenuBarItemImageCacheObservationTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import CoreGraphics
import Observation
import os.lock
import Testing
@testable import Thaw

struct MenuBarItemImageCacheObservationTests {
    @Test
    @MainActor
    func trimmedImageLookupDoesNotPublishLRUBookkeeping() throws {
        let tag = MenuBarItemTag(
            namespace: .string("com.example.search-test"),
            title: "Search Test",
            windowID: 42
        )
        let image = try #require(makeOpaqueImage())
        let cache = MenuBarItemImageCache(images: [
            tag: .init(cgImage: image, scale: 1),
        ])
        let didPublishChange = OSAllocatedUnfairLock(initialState: false)

        withObservationTracking {
            #expect(cache.trimmedImage(for: tag) != nil)
        } onChange: {
            didPublishChange.withLock { $0 = true }
        }
        #expect(cache.trimmedImage(for: tag) != nil)

        #expect(
            !didPublishChange.withLock { $0 },
            "Reading a search-row image must not invalidate the row through LRU bookkeeping"
        )
    }

    @Test
    @MainActor
    func imageLookupMovesTagToMostRecentlyUsedPosition() throws {
        let olderTag = makeTag(title: "Older", windowID: 1)
        let recentTag = makeTag(title: "Recent", windowID: 2)
        let image = try #require(makeOpaqueImage())
        let captured = MenuBarItemImageCache.CapturedImage(cgImage: image, scale: 1)
        let cache = MenuBarItemImageCache(images: [
            olderTag: captured,
            recentTag: captured,
        ])

        #expect(cache.image(for: recentTag) != nil)

        #expect(cache.leastRecentlyUsedTags(count: 1) == [olderTag])
        #expect(cache.lruEntryCount == 2)
    }

    @Test
    @MainActor
    func imageLookupSurvivesWindowIDChange() throws {
        let cachedTag = makeTag(title: "Stable", windowID: 1)
        let currentTag = makeTag(title: "Stable", windowID: 2)
        let image = try #require(makeOpaqueImage())
        let cache = MenuBarItemImageCache(images: [
            cachedTag: .init(cgImage: image, scale: 1),
        ])

        let result = cache.image(for: currentTag)

        #expect(result?.cgImage === image)
        #expect(result?.scale == 1)
    }

    @Test
    @MainActor
    func coldDisplayClearsRelaunchedWindowWithoutDiscardingTheSourceSnapshot() throws {
        let appState = AppState()
        defer { withExtendedLifetime(appState) {} }
        let previous = makeTag(title: "Mail", windowID: 1)
        let current = makeTag(title: "Mail", windowID: 2)
        appState.itemManager.itemCache[.hidden] = [.fixture(tag: current, windowID: 2)]
        let captured = try MenuBarItemImageCache.CapturedImage(cgImage: #require(makeOpaqueImage()), scale: 1)
        let cache = MenuBarItemImageCache(images: [previous: captured])
        cache.appState = appState
        cache.imagesByDisplay[1] = cache.images
        cache.lastCaptureDisplayID = 1
        #expect(cache.trimmedImage(for: current) != nil)

        #expect(cache.prepareImagesForDisplay(2, section: .hidden))
        #expect(cache.image(for: current) == nil)
        #expect(cache.lruEntryCount == 0)
        #expect(cache.trimmedImages.isEmpty)
        #expect(cache.lastCaptureDisplayID == nil)

        #expect(!cache.prepareImagesForDisplay(1, section: .hidden))
        #expect(cache.images[current]?.cgImage === captured.cgImage)
    }

    @Test
    @MainActor
    func partialDisplayRestoreDropsStaleAliasesAndKeepsLiveSiblings() throws {
        let appState = AppState()
        defer { withExtendedLifetime(appState) {} }
        let oldMail = makeTag(title: "Mail", windowID: 1)
        let currentMail = makeTag(title: "Mail", windowID: 2)
        let clock = makeTag(title: "Clock", windowID: 3)
        let sibling = makeTag(title: "Clock", windowID: 4)
        appState.itemManager.itemCache[.hidden] = [
            .fixture(tag: currentMail, windowID: 2),
            .fixture(tag: clock, windowID: 3),
        ]
        appState.itemManager.itemCache[.visible] = [.fixture(tag: sibling, windowID: 4)]
        let previous = try MenuBarItemImageCache.CapturedImage(cgImage: #require(makeOpaqueImage()), scale: 1)
        let restored = try MenuBarItemImageCache.CapturedImage(cgImage: #require(makeOpaqueImage()), scale: 1)
        let cache = MenuBarItemImageCache(images: [oldMail: previous, sibling: previous])
        cache.appState = appState
        cache.lastCaptureDisplayID = 1
        cache.imagesByDisplay[2] = [clock: restored]

        #expect(cache.prepareImagesForDisplay(2, section: .hidden))
        #expect(cache.image(for: currentMail) == nil)
        #expect(cache.images[clock]?.cgImage === restored.cgImage)
        #expect(cache.images[sibling]?.cgImage === previous.cgImage)
        #expect(cache.lruEntryCount == 2)
        #expect(cache.lastCaptureDisplayID == 2)
    }

    @Test
    @MainActor
    func liveRefreshReplacesRelaunchedWindowsWithoutAFullRebuild() throws {
        let cache = MenuBarItemImageCache()
        let captured = try MenuBarItemImageCache.CapturedImage(cgImage: #require(makeOpaqueImage()), scale: 1)
        let sibling = MenuBarItemTag(namespace: .string("com.example.search-test"), title: "Stable", windowID: 999, instanceIndex: 1)
        let first = makeTag(title: "Stable", windowID: 1)
        cache.applyRefreshedImages([first: captured, sibling: captured])
        #expect(cache.trimmedImage(for: first) != nil)

        for windowID in 2 ... 500 {
            cache.applyRefreshedImages([makeTag(title: "Stable", windowID: CGWindowID(windowID)): captured])
        }

        let last = makeTag(title: "Stable", windowID: 500)
        #expect(Set(cache.images.keys) == [last, sibling])
        #expect(cache.lruEntryCount == 2)
        #expect(cache.trimmedImages.isEmpty)
    }

    @Test("A rejected group fills missing previews without retrying cached or control windows")
    @MainActor
    func missingPreviewsAfterFailedGroup() throws {
        let existing = MenuBarItem.fixture(tag: makeTag(title: "Mail", windowID: 1), windowID: 1)
        let missing = MenuBarItem.fixture(tag: makeTag(title: "Calendar", windowID: 2), windowID: 2)
        let control = MenuBarItem.fixture(tag: .visibleControlItem, windowID: 3)
        let capture = try MenuBarItemImageCache.CapturedImage(cgImage: #require(makeOpaqueImage()), scale: 1)
        let cache = MenuBarItemImageCache(images: [existing.tag: capture])
        let group = [existing, control, missing]

        #expect(cache.missingPreviews(afterFailedGroup: [missing]).isEmpty)
        #expect(cache.missingPreviews(afterFailedGroup: group).map(\.tag) == [missing.tag])
        cache.applyRefreshedImages([missing.tag: capture])
        #expect(cache.missingPreviews(afterFailedGroup: group).isEmpty)
        #expect(cache.lruEntryCount == 2)
    }

    @Test("Thousands of window replacements keep only the current menu icons")
    @MainActor
    func repeatedWindowReplacementKeepsOnlyCurrentImages() throws {
        let cache = MenuBarItemImageCache()
        let itemCount = 20
        for generation in 0 ..< 205 {
            var expected = Set<MenuBarItemTag>()
            for slot in 0 ..< itemCount {
                let id = CGWindowID(generation * itemCount + slot + 1)
                let tag = makeTag(title: "Item-\(slot)", windowID: id)
                let image = try makeCanvas(width: 64, height: 44) { context in
                    context.setFillColor(red: CGFloat(generation) / 205, green: CGFloat(slot) / 20, blue: 0, alpha: 1)
                    context.fill(CGRect(x: 0, y: 0, width: 64, height: 44))
                }
                cache.applyRefreshedImages([tag: .init(cgImage: image, scale: 2)])
                expected.insert(tag)
            }
            try #require(Set(cache.images.keys) == expected)
            try #require(cache.lruEntryCount == itemCount)
        }
    }

    @Test
    @MainActor
    func simultaneousFreshWindowsSurviveUntilTheirSectionIsCleared() throws {
        let first = makeTag(title: "Shared", windowID: 1)
        let second = makeTag(title: "Shared", windowID: 2)
        let captured = try MenuBarItemImageCache.CapturedImage(cgImage: #require(makeOpaqueImage()), scale: 1)
        let cache = MenuBarItemImageCache()
        cache.applyRefreshedImages([first: captured, second: captured])
        #expect(Set(cache.images.keys) == [first, second])
        #expect(cache.trimmedImage(for: first) != nil)
        #expect(cache.trimmedImage(for: second) != nil)

        cache.discardImages(for: [first])
        #expect(Set(cache.images.keys) == [second])
        #expect(Set(cache.trimmedImages.keys) == [second])
        #expect(cache.lruEntryCount == 1)
    }

    @Test
    @MainActor
    func liveRefreshBoundsUnrelatedDepartedItemsAndKeepsRecentImages() throws {
        let cache = MenuBarItemImageCache()
        let captured = try MenuBarItemImageCache.CapturedImage(cgImage: #require(makeOpaqueImage()), scale: 1)
        for index in 1 ... MenuBarItemImageCache.maxCacheSize {
            cache.applyRefreshedImages([makeTag(title: "Item \(index)", windowID: CGWindowID(index)): captured])
        }
        let recent = makeTag(title: "Item 1", windowID: 1)
        #expect(cache.image(for: recent) != nil)
        let newest = makeTag(title: "New", windowID: 999)
        cache.applyRefreshedImages([newest: captured])
        #expect(cache.cacheSize == MenuBarItemImageCache.maxCacheSize)
        #expect(cache.lruEntryCount == cache.cacheSize)
        #expect(cache.images[recent] != nil)
        #expect(cache.images[newest] != nil)
        #expect(cache.images[makeTag(title: "Item 2", windowID: 2)] == nil)
    }

    @Test
    @MainActor
    func pressureAndResetReleaseDerivedImagesAndAttentionHistory() throws {
        let first = makeTag(title: "First", windowID: 1)
        let second = makeTag(title: "Second", windowID: 2)
        let captured = try MenuBarItemImageCache.CapturedImage(cgImage: #require(makeOpaqueImage()), scale: 1)
        let cache = MenuBarItemImageCache(images: [first: captured, second: captured])
        cache.imagesByDisplay = [1: cache.images, 2: cache.images]
        cache.lastCaptureDisplayID = 1
        for tag in [first, second] {
            #expect(cache.trimmedImage(for: tag) != nil)
            for tick in 0 ..< 6 {
                cache.attentionDetector.record(fingerprint: tick % 2, for: tag, at: Double(tick))
            }
            #expect(cache.attentionDetector.isSeekingAttention(tag, at: 5))
        }
        cache.tagsSeekingAttention = [first, second]

        cache.handleMemoryPressure()
        #expect(cache.trimmedImages.isEmpty)
        #expect(cache.imagesByDisplay == [1: [second: captured]])
        #expect(cache.tagsSeekingAttention == [second])
        #expect(!cache.attentionDetector.isSeekingAttention(first, at: 5))
        #expect(cache.trimmedImage(for: second) != nil)

        cache.clearAll()
        #expect(cache.cacheSize == 0)
        #expect(cache.lruEntryCount == 0)
        #expect(cache.imagesByDisplay.isEmpty)
        #expect(cache.trimmedImages.isEmpty)
        #expect(cache.tagsSeekingAttention.isEmpty)
        #expect(!cache.attentionDetector.isSeekingAttention(second, at: 5))
    }

    @Test
    @MainActor
    func capturePermitSerializesOperations() async {
        let cache = MenuBarItemImageCache()
        let concurrency = OSAllocatedUnfairLock(initialState: (active: 0, maximum: 0))

        await withTaskGroup(of: Void.self) { group in
            for _ in 0 ..< 2 {
                group.addTask {
                    await cache.withCapturePermit {
                        concurrency.withLock {
                            $0.active += 1
                            $0.maximum = max($0.maximum, $0.active)
                        }
                        try? await Task.sleep(for: .milliseconds(20))
                        concurrency.withLock { $0.active -= 1 }
                    }
                }
            }
        }

        #expect(concurrency.withLock { $0.maximum } == 1)
    }

    private func makeTag(title: String, windowID: CGWindowID) -> MenuBarItemTag {
        MenuBarItemTag(
            namespace: .string("com.example.search-test"),
            title: title,
            windowID: windowID
        )
    }

    private func makeOpaqueImage() -> CGImage? {
        guard let context = CGContext(
            data: nil,
            width: 2,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 8,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 1))
        return context.makeImage()
    }
}
