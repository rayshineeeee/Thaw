//
//  MenuBarCaptureServiceTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import Testing
@testable import Thaw

@Suite("Menu bar capture service")
struct MenuBarCaptureServiceTests {
    @Test("The service name is the reverse-DNS Mach service identifier")
    func serviceName() {
        #expect(MenuBarCaptureService.name == "com.stonerl.Thaw.MenuBarCaptureService")
    }

    @Test("Excessive row strides are rejected before calculating frame size")
    func excessiveStride() {
        #expect(
            !MenuBarCaptureService.isValidBGRAFrame(
                width: 1,
                height: 2,
                bytesPerRow: .max,
                pixelCount: .max
            )
        )
    }

    @Test("A capture batch request survives a round trip")
    func captureBatchRequestRoundTrip() throws {
        let original = MenuBarCaptureService.Request.captureBatch(
            MenuBarCaptureService.CaptureBatchRequest(
                requestID: 7,
                windowIDs: [12, 34],
                optionRawValue: 1,
                expectedScale: 2
            )
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(MenuBarCaptureService.Request.self, from: data)
        #expect(decoded == original)
    }

    @Test("A capture batch response keeps frames across a round trip")
    func captureBatchResponseRoundTrip() throws {
        let frame = MenuBarCaptureService.Frame(
            windowID: 99,
            width: 2,
            height: 1,
            bytesPerRow: 8,
            scale: 2,
            pixels: Data([1, 2, 3, 4, 5, 6, 7, 8])
        )
        let original = MenuBarCaptureService.Response.captureBatch(
            MenuBarCaptureService.CaptureBatchResponse(
                requestID: 3,
                instanceID: 11,
                frames: [frame]
            )
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(MenuBarCaptureService.Response.self, from: data)
        #expect(decoded == original)
    }

    @Test("Window ID validation drops zeros, duplicates, strangers, and overflow")
    func windowIDValidation() {
        let allowed: Set<CGWindowID> = [1, 2, 3]
        #expect(
            MenuBarCaptureService.validatedWindowIDs([0, 1, 1, 2, 99, 3], allowed: allowed)
                == [1, 2, 3]
        )
        #expect(MenuBarCaptureService.validatedWindowIDs([], allowed: allowed).isEmpty)

        let tooMany = (1 ... 80).map { CGWindowID($0) }
        let manyAllowed = Set(tooMany)
        #expect(
            MenuBarCaptureService.validatedWindowIDs(tooMany, allowed: manyAllowed).count
                == MenuBarCaptureService.maxWindowCount
        )
    }

    @Test("BGRA frame validation rejects empty, oversized, and short buffers")
    func bgraValidation() {
        #expect(
            MenuBarCaptureService.isValidBGRAFrame(
                width: 2,
                height: 2,
                bytesPerRow: 8,
                pixelCount: 16
            )
        )
        #expect(
            !MenuBarCaptureService.isValidBGRAFrame(
                width: 0,
                height: 2,
                bytesPerRow: 8,
                pixelCount: 16
            )
        )
        #expect(
            !MenuBarCaptureService.isValidBGRAFrame(
                width: 2,
                height: 2,
                bytesPerRow: 4,
                pixelCount: 16
            )
        )
        #expect(
            !MenuBarCaptureService.isValidBGRAFrame(
                width: 2,
                height: 2,
                bytesPerRow: 8,
                pixelCount: 8
            )
        )
        #expect(
            !MenuBarCaptureService.isValidBGRAFrame(
                width: Bridging.maximumCaptureDimension + 1,
                height: 1,
                bytesPerRow: (Bridging.maximumCaptureDimension + 1) * 4,
                pixelCount: (Bridging.maximumCaptureDimension + 1) * 4
            )
        )
    }

    @Test("A stale capture response is dropped")
    func staleResponseIsDropped() {
        let response = MenuBarCaptureService.Response.captureBatch(
            MenuBarCaptureService.CaptureBatchResponse(
                requestID: 2,
                instanceID: 1,
                frames: []
            )
        )
        #expect(MenuBarCaptureService.acceptedResponse(requestID: 1, response: response) == nil)
        #expect(MenuBarCaptureService.acceptedResponse(requestID: 2, response: response) != nil)
        #expect(MenuBarCaptureService.acceptedResponse(requestID: 2, response: .start) == nil)
    }

    @Test("Recycle trips at the capture budget")
    func recycleBudget() {
        #expect(!MenuBarCaptureService.shouldRecycle(captureCount: 1_799, budget: 1_800))
        #expect(MenuBarCaptureService.shouldRecycle(captureCount: 1_800, budget: 1_800))
        #expect(MenuBarCaptureService.shouldRecycle(captureCount: 1_801, budget: 1_800))
    }

    @Test("BGRA allocation includes alignment and stops at the frame budget")
    func encodingBudget() {
        #expect(MenuBarCaptureService.encodedRowBytes(width: 0, height: 1) == nil)
        #expect(MenuBarCaptureService.encodedRowBytes(width: 1, height: 0) == nil)
        #expect(MenuBarCaptureService.encodedRowBytes(width: .max, height: 1) == nil)
        #expect(MenuBarCaptureService.encodedRowBytes(width: 1, height: .max) == nil)
        #expect(MenuBarCaptureService.encodedRowBytes(width: 49, height: 66) == 224)
        #expect(MenuBarCaptureService.encodedRowBytes(width: 1024, height: 1024) == 4096)
        #expect(MenuBarCaptureService.encodedRowBytes(width: 1025, height: 1024) == nil)
    }

    @Test("Pixel-aligned icon rows match individual crops and omit their neighbors from padding")
    func cropMatchesCoreGraphics() throws {
        let source = try makeCanvas(width: 113, height: 11) { context in
            context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 113, height: 11))
            context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
            context.fill(CGRect(x: 5, y: 8, width: 21, height: 2))
            context.clear(CGRect(x: 60, y: 0, width: 7, height: 11))
        }
        let strip = try #require(MenuBarCaptureService.encodeBGRA(source))
        #expect(!strip.isTransparent)
        for rect in [
            CGRect(x: 4, y: 1, width: 49, height: 7),
            CGRect(x: 60, y: 0, width: 7, height: 11),
            CGRect(x: 112, y: 10, width: 1, height: 1),
        ] {
            let crop = try #require(strip.cropped(to: rect))
            let referenceImage = try #require(source.cropping(to: rect))
            let reference = try #require(MenuBarCaptureService.encodeBGRA(referenceImage))
            #expect(crop.width == reference.width)
            #expect(crop.height == reference.height)
            #expect(crop.bytesPerRow == reference.bytesPerRow)
            #expect(crop.pixels == reference.pixels)
            #expect(crop.isTransparent == (rect.minX == 60))
            let frame = MenuBarCaptureService.Frame(
                windowID: 1, width: crop.width, height: crop.height,
                bytesPerRow: crop.bytesPerRow, scale: 2, pixels: crop.pixels
            )
            #expect(frame.isTransparent == crop.isTransparent)
        }
    }

    @Test("Fractional, out-of-bounds or invalid crops never try a direct row copy")
    func invalidRowCopy() throws {
        let source = try makeOpaqueImage(width: 8, height: 4)
        let strip = try #require(MenuBarCaptureService.encodeBGRA(source))
        #expect(strip.cropped(to: CGRect(x: 0.5, y: 0, width: 5, height: 1)) == nil)
        #expect(strip.cropped(to: CGRect(x: 7, y: 1, width: 2, height: 1)) == nil)
        #expect(strip.cropped(to: CGRect(x: -1, y: 0, width: 2, height: 2)) == nil)
        #expect(strip.cropped(to: .null) == nil)
        #expect(strip.cropped(to: .zero) == nil)
        let truncated = MenuBarCaptureService.EncodedImage(width: 8, height: 4, bytesPerRow: 32, pixels: Data(count: 1))
        #expect(truncated.cropped(to: CGRect(x: 0, y: 0, width: 8, height: 4)) == nil)
    }

    @Test("BGRA encode and decode round-trips pixels")
    func bgraRoundTrip() throws {
        let source = try makeOpaqueImage(width: 4, height: 3)
        let encoded = try #require(MenuBarCaptureService.encodeBGRA(source))
        let frame = MenuBarCaptureService.Frame(
            windowID: 1,
            width: source.width,
            height: source.height,
            bytesPerRow: encoded.bytesPerRow,
            scale: 2,
            pixels: encoded.pixels
        )
        let decoded = try #require(MenuBarCaptureService.makeImage(from: frame))
        #expect(decoded.width == source.width)
        #expect(decoded.height == source.height)
        let roundTrip = try #require(MenuBarCaptureService.encodeBGRA(decoded))
        #expect(roundTrip.pixels == encoded.pixels)
    }

    @Test("A fully transparent BGRA buffer is detected")
    func transparentBGRA() {
        let pixels = Data(repeating: 0, count: 16)
        #expect(
            MenuBarCaptureService.isFullyTransparentBGRA(
                pixels: pixels,
                width: 2,
                height: 2,
                bytesPerRow: 8
            )
        )
        var opaque = pixels
        opaque[3] = 255
        #expect(
            !MenuBarCaptureService.isFullyTransparentBGRA(
                pixels: opaque,
                width: 2,
                height: 2,
                bytesPerRow: 8
            )
        )
    }
}
