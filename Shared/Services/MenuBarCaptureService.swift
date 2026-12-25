//
//  MenuBarCaptureService.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation

/// Offscreen menu-bar capture XPC vocabulary.
///
/// SkyLight's SLWindowListCreateImageFromArray leaks a small dictionary in
/// the calling process per successful call (commit 0e045faf). This service
/// exists so that leak can be reclaimed by exiting the helper. Visible-section
/// icons stay on ScreenCaptureKit in the app; Always Hidden stays at 1 fps.
nonisolated enum MenuBarCaptureService {
    static let name = "com.stonerl.Thaw.MenuBarCaptureService"

    /// Exit after this many successful SkyLight composites.
    ///
    /// Commit 0e045faf measured ~168 B per leaked dictionary. 1,800 calls is
    /// about 60 s at 30 fps and ~300 KB of helper growth before recycle.
    static let recycleAfterCaptureCount = 1_800

    static let maxWindowCount = 64
    static let maxBytesPerFrame = 4 * 1_024 * 1_024
    static let minAlwaysHiddenInterval: TimeInterval = 1

    /// Premultiplied BGRA, little-endian — the capture-path pixel layout.
    static let bgraBitmapInfo: UInt32 =
        CGImageAlphaInfo.premultipliedFirst.rawValue
        | CGBitmapInfo.byteOrder32Little.rawValue
}

nonisolated extension MenuBarCaptureService {
    struct CaptureBatchRequest: Codable, Equatable {
        var requestID: UInt64
        var windowIDs: [CGWindowID]
        var optionRawValue: UInt32
        var expectedScale: Double
    }

    struct Frame: Codable, Equatable {
        var windowID: CGWindowID
        var width: Int
        var height: Int
        var bytesPerRow: Int
        var scale: Double
        var pixels: Data

        var isTransparent: Bool {
            isFullyTransparentBGRA(pixels: pixels, width: width, height: height, bytesPerRow: bytesPerRow)
        }
    }

    struct CaptureBatchResponse: Codable, Equatable {
        var requestID: UInt64
        var instanceID: UInt64
        var frames: [Frame]
    }

    enum Request: Codable, Equatable {
        case start
        /// Points the helper's diagnostic logger at filePath, or turns file
        /// logging off when nil. Sent at startup, on a replaced session, and on
        /// log rotation. rotationPolicy makes the helper prune by the app's rules.
        case configureLogging(filePath: String?, rotationPolicy: DiagnosticLogger.RotationPolicy?)
        case captureBatch(CaptureBatchRequest)
        case recycle
    }

    enum Response: Codable, Equatable {
        case start
        case configureLogging
        case captureBatch(CaptureBatchResponse)
        case recycle
    }
}

nonisolated extension MenuBarCaptureService {
    /// Drops zeros, duplicates, non-members, and anything past maxWindowCount.
    static func validatedWindowIDs(
        _ ids: [CGWindowID],
        allowed: Set<CGWindowID>
    ) -> [CGWindowID] {
        var seen = Set<CGWindowID>()
        var result = [CGWindowID]()
        result.reserveCapacity(min(ids.count, maxWindowCount))
        for id in ids {
            guard id != 0, !seen.contains(id), allowed.contains(id) else { continue }
            seen.insert(id)
            result.append(id)
            if result.count == maxWindowCount { break }
        }
        return result
    }

    static func isValidBGRAFrame(
        width: Int,
        height: Int,
        bytesPerRow: Int,
        pixelCount: Int
    ) -> Bool {
        guard width > 0, height > 0 else { return false }
        guard width <= Bridging.maximumCaptureDimension,
              height <= Bridging.maximumCaptureDimension
        else { return false }
        guard bytesPerRow >= width * 4, bytesPerRow <= maxBytesPerFrame / height else { return false }
        return pixelCount >= bytesPerRow * height
    }

    static func shouldRecycle(
        captureCount: Int,
        budget: Int = recycleAfterCaptureCount
    ) -> Bool {
        captureCount >= budget
    }

    static func acceptedResponse(
        requestID: UInt64,
        response: Response
    ) -> CaptureBatchResponse? {
        guard case let .captureBatch(batch) = response, batch.requestID == requestID else {
            return nil
        }
        return batch
    }

    /// Match the bitmap context's 32-byte row alignment. Enforce the frame
    /// budget before allocating a bitmap, including padding on narrow rows.
    static func encodedRowBytes(width: Int, height: Int) -> Int? {
        let dimensions = 1 ... Bridging.maximumCaptureDimension
        guard dimensions.contains(width), dimensions.contains(height) else { return nil }
        let stride = (width * 4 + 31) & ~31
        return stride <= maxBytesPerFrame / height ? stride : nil
    }

    struct EncodedImage {
        let width: Int
        let height: Int
        let bytesPerRow: Int
        let pixels: Data

        var isTransparent: Bool {
            isFullyTransparentBGRA(pixels: pixels, width: width, height: height, bytesPerRow: bytesPerRow)
        }

        /// Copy only the icon's pixels. Never share the rest of the strip or
        /// send neighboring pixels as row padding. Core Graphics still handles
        /// fractional and clipped crops, using its own rounding rules.
        func cropped(to rect: CGRect) -> EncodedImage? {
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            guard rect.size.width > 0, rect.size.height > 0, bounds.contains(rect), rect == rect.integral else { return nil }

            // Validate the source buffer before addressing it by row.
            guard isValidBGRAFrame(width: width, height: height, bytesPerRow: bytesPerRow, pixelCount: pixels.count) else { return nil }

            let w = Int(rect.width)
            let h = Int(rect.height)
            guard let stride = encodedRowBytes(width: w, height: h) else { return nil }
            let offset = Int(rect.minY) * bytesPerRow + Int(rect.minX) * 4
            var crop = Data(count: stride * h)
            let copied = pixels.withUnsafeBytes { source in
                crop.withUnsafeMutableBytes { destination in
                    guard let src = source.baseAddress, let dst = destination.baseAddress else { return false }
                    for row in 0 ..< h {
                        let start = src.advanced(by: offset + row * bytesPerRow)
                        dst.advanced(by: row * stride).copyMemory(from: start, byteCount: w * 4)
                    }
                    return true
                }
            }
            guard copied else { return nil }
            return EncodedImage(width: w, height: h, bytesPerRow: stride, pixels: crop)
        }
    }

    static func encodeBGRA(_ image: CGImage) -> EncodedImage? {
        let width = image.width
        let height = image.height
        guard let stride = encodedRowBytes(width: width, height: height) else { return nil }

        // Draw into the payload. The context must not outlive the buffer.
        var pixels = Data(count: stride * height)
        let rendered = pixels.withUnsafeMutableBytes { buffer in
            guard let data = buffer.baseAddress, let context = CGContext(
                data: data,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: stride,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: bgraBitmapInfo
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return rendered ? EncodedImage(width: width, height: height, bytesPerRow: stride, pixels: pixels) : nil
    }

    static func makeImage(from frame: Frame) -> CGImage? {
        guard isValidBGRAFrame(
            width: frame.width,
            height: frame.height,
            bytesPerRow: frame.bytesPerRow,
            pixelCount: frame.pixels.count
        ) else {
            return nil
        }
        guard frame.scale > 0, frame.scale.isFinite else { return nil }
        guard let provider = CGDataProvider(data: frame.pixels as CFData) else {
            return nil
        }
        return CGImage(
            width: frame.width,
            height: frame.height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: frame.bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: bgraBitmapInfo),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    static func isFullyTransparentBGRA(
        pixels: Data,
        width: Int,
        height: Int,
        bytesPerRow: Int
    ) -> Bool {
        guard isValidBGRAFrame(
            width: width,
            height: height,
            bytesPerRow: bytesPerRow,
            pixelCount: pixels.count
        ) else {
            return true
        }
        return pixels.withUnsafeBytes { buffer in
            guard let base = buffer.bindMemory(to: UInt8.self).baseAddress else {
                return true
            }
            for row in 0 ..< height {
                let rowBase = base + row * bytesPerRow
                for column in 0 ..< width where rowBase[column * 4 + 3] != 0 {
                    return false
                }
            }
            return true
        }
    }
}
