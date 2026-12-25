// Bounded, read-only decoding of approved GRD-format graphics slices.
// No archive enumeration, file export, renderer, or platform framework.
import Foundation

public struct PacGraphicSlice: Hashable, Sendable {
    public let offset: UInt64
    public let length: UInt64
    public init(offset: UInt64, length: UInt64) {
        self.offset = offset
        self.length = length
    }
}

public struct PacGraphicLimits: Sendable {
    public let maxDimension: Int
    public let maxPixels: Int
    public let maxPackedBytes: UInt64
    public let chunkBytes: Int
    public init(maxDimension: Int = 8192, maxPixels: Int = 16_777_216,
                maxPackedBytes: UInt64 = 64 << 20, chunkBytes: Int = 256 << 10) {
        self.maxDimension = maxDimension
        self.maxPixels = maxPixels
        self.maxPackedBytes = maxPackedBytes
        self.chunkBytes = chunkBytes
    }
}

public enum PacGraphicError: Error, Equatable, Sendable {
    case invalidLimits, invalidSlice, badDimensions, unsupportedFormat, invalidBounds
    case lengthsDisagree, truncated, zeroRun, outputOverflow, incompletePlane
}

public enum PacGraphicOrder: Sendable { case rgba, bgra }
public enum PacGraphicStorage: Sendable { case cropped, canvas }

public struct PacGraphicDescriptor: Equatable, Sendable {
    public let canvasWidth, canvasHeight: Int
    /// The stored rectangle in top-left coordinates, right and bottom excluded.
    public let x, y, width, height: Int
    public let bitsPerPixel: Int
    public let headerOnly: Bool
    /// Packed sizes for A, R, G, B. A is absent for 24-bit data.
    public let planeByteCounts: [Int]
}

public struct PacGraphicPixels: Sendable {
    public let descriptor: PacGraphicDescriptor
    public let order: PacGraphicOrder
    public let storage: PacGraphicStorage
    /// Interleaved 8-bit components with straight alpha. Row zero is at the top.
    public let bytes: Data
    public var width: Int { storage == .canvas ? descriptor.canvasWidth : descriptor.width }
    public var height: Int { storage == .canvas ? descriptor.canvasHeight : descriptor.height }
    public var bytesPerRow: Int { width * 4 }
    public var originX: Int { storage == .canvas ? 0 : descriptor.x }
    public var originY: Int { storage == .canvas ? 0 : descriptor.y }
}

/// The only shared mutable state is a FileHandle's current offset. One lock covers
/// a seek and a bounded read; packet expansion runs outside the critical section.
/// The caller owns task scheduling, UI thread affinity, and admission of slices.
public final class PacGraphicSource: @unchecked Sendable {
    private enum Storage {
        case file(FileHandle)
        case memory(Data)
    }
    private let source: Storage
    private let ioLock = NSLock()
    public let length: UInt64

    public init(url: URL) throws {
        guard url.isFileURL else { throw PacGraphicError.invalidSlice }
        let file = try FileHandle(forReadingFrom: url)
        do {
            length = try file.seekToEnd()
            source = .file(file)
        } catch {
            try? file.close()
            throw error
        }
    }

    public init(data: Data) {
        source = .memory(data)
        length = UInt64(data.count)
    }

    deinit {
        if case .file(let file) = source { try? file.close() }
    }

    private func read(_ offset: UInt64, _ count: Int) throws -> Data {
        guard offset <= length, count > 0, UInt64(count) <= length - offset else {
            throw PacGraphicError.invalidSlice
        }
        switch source {
        case .memory(let data):
            let start = data.startIndex + Int(offset)
            return data[start..<(start + count)]
        case .file(let file):
            ioLock.lock()
            defer { ioLock.unlock() }
            try file.seek(toOffset: offset)
            guard var chunk = try file.read(upToCount: count), !chunk.isEmpty else {
                throw PacGraphicError.truncated
            }
            while chunk.count < count {
                guard let more = try file.read(upToCount: count - chunk.count), !more.isEmpty else {
                    throw PacGraphicError.truncated
                }
                chunk.append(more)
            }
            return chunk
        }
    }

    public func descriptor(for slice: PacGraphicSlice,
                           limits: PacGraphicLimits = .init()) throws -> PacGraphicDescriptor {
        try Task.checkCancellation()
        guard limits.maxDimension > 0, (1...67_108_864).contains(limits.maxPixels),
              (128...4_194_304).contains(limits.chunkBytes) else { throw PacGraphicError.invalidLimits }
        guard slice.offset <= length, slice.length >= 32, slice.length <= length - slice.offset,
              slice.length - 32 <= limits.maxPackedBytes else { throw PacGraphicError.invalidSlice }
        let header = try read(slice.offset, 32)
        return try header.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            func u16(_ at: Int) -> Int {
                Int(UInt16(littleEndian: p.loadUnaligned(fromByteOffset: at, as: UInt16.self)))
            }
            let w = u16(2), h = u16(4), bits = u16(6)
            let l = u16(8), r = u16(10), low = u16(12), high = u16(14)
            guard w > 0, h > 0, w <= limits.maxDimension, h <= limits.maxDimension,
                  w <= limits.maxPixels / h else { throw PacGraphicError.badDimensions }
            let sizes: [Int] = (0..<4).map {
                let value = p.loadUnaligned(fromByteOffset: 16 + $0 * 4, as: UInt32.self)
                return Int(UInt32(littleEndian: value))
            }
            guard sizes.reduce(UInt64(0), { $0 + UInt64($1) }) == slice.length - 32 else {
                throw PacGraphicError.lengthsDisagree
            }
            if p[1] == 240 {
                guard p[0] == 2, bits == 32, slice.length == 32,
                      l == w, r == 1, low == h, high == 1 else { throw PacGraphicError.invalidBounds }
                return PacGraphicDescriptor(canvasWidth: w, canvasHeight: h, x: 0, y: 0,
                    width: 0, height: 0, bitsPerPixel: bits, headerOnly: true, planeByteCounts: sizes)
            }
            guard p[1] == 1, (p[0] == 1 && bits == 24) || (p[0] == 2 && bits == 32) else {
                throw PacGraphicError.unsupportedFormat
            }
            guard l < r, r <= w, low < high, high <= h else { throw PacGraphicError.invalidBounds }
            let samples = (r - l) * (high - low)
            let minimum = 2 * ((samples + 126) / 127)
            for (channel, size) in sizes.enumerated() {
                if channel == 0 && bits == 24 {
                    guard size == 0 else { throw PacGraphicError.lengthsDisagree }
                } else if size < minimum || size > samples * 2 {
                    throw PacGraphicError.lengthsDisagree
                }
            }
            return PacGraphicDescriptor(canvasWidth: w, canvasHeight: h, x: l, y: h - high,
                width: r - l, height: high - low, bitsPerPixel: bits, headerOnly: false,
                planeByteCounts: sizes)
        }
    }

    public func decode(_ slice: PacGraphicSlice, order: PacGraphicOrder = .rgba,
                       storage: PacGraphicStorage = .cropped,
                       limits: PacGraphicLimits = .init()) throws -> PacGraphicPixels {
        let d = try descriptor(for: slice, limits: limits)
        let rowWidth = storage == .canvas ? d.canvasWidth : d.width
        let rows = storage == .canvas ? d.canvasHeight : d.height
        let x = storage == .canvas ? d.x : 0
        let y = storage == .canvas ? d.y : 0
        var data = Data(count: rowWidth * rows * 4)
        if !d.headerOnly {
            let stride = rowWidth * 4
            let first = (y + d.height - 1) * stride + x * 4
            let channels = order == .rgba ? [3, 0, 1, 2] : [3, 2, 1, 0]
            try data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                let dst = raw.bindMemory(to: UInt8.self)
                if d.bitsPerPixel == 24 {
                    // No mask: set only the valid rectangle opaque.
                    for row in 0..<d.height {
                        if row & 127 == 0 { try Task.checkCancellation() }
                        var k = first - row * stride + 3
                        for _ in 0..<d.width {
                            dst[k] = 255
                            k += 4
                        }
                    }
                }
                var offset = slice.offset + 32
                for i in 0..<4 where d.planeByteCounts[i] > 0 {
                    let size = d.planeByteCounts[i]
                    try expand(offset, size: size, into: dst, start: first + channels[i],
                               width: d.width, height: d.height, stride: stride, chunk: limits.chunkBytes)
                    offset += UInt64(size)
                }
            }
        }
        try Task.checkCancellation()
        return PacGraphicPixels(descriptor: d, order: order, storage: storage, bytes: data)
    }

    /// At a chunk boundary leave any incomplete packet for the next read. The
    /// largest whole packet is 128 bytes, so this rereads at most 127 bytes
    /// and always makes progress. Never cross a plane or an archive slice.
    private func expand(_ origin: UInt64, size: Int, into dst: UnsafeMutableBufferPointer<UInt8>,
                        start: Int, width: Int, height: Int, stride: Int, chunk: Int) throws {
        var cursor = 0
        var remaining = width * height
        var room = width
        var target = start
        while cursor < size {
            try Task.checkCancellation()
            let span = min(chunk, size - cursor)
            let bytes = try read(origin + UInt64(cursor), span)
            let consumed = try bytes.withUnsafeBytes { (untyped: UnsafeRawBufferPointer) -> Int in
                let src = untyped.bindMemory(to: UInt8.self)
                var i = 0
                while i < span {
                    let opcode = src[i]
                    let n = Int(opcode & 127)
                    guard n != 0 else { throw PacGraphicError.zeroRun }
                    guard n <= remaining else { throw PacGraphicError.outputOverflow }
                    let repeatValue = opcode & 128 != 0
                    let payload = repeatValue ? 1 : n
                    guard payload <= span - i - 1 else { break }
                    i += 1
                    let constant = src[i]
                    var todo = n
                    while todo > 0 {
                        let count = min(room, todo)
                        if repeatValue {
                            for _ in 0..<count {
                                dst[target] = constant
                                target += 4
                            }
                        } else {
                            for _ in 0..<count {
                                dst[target] = src[i]
                                target += 4
                                i += 1
                            }
                        }
                        room -= count
                        todo -= count
                        if room == 0 {
                            target -= stride + width * 4
                            room = width
                        }
                    }
                    if repeatValue { i += 1 }
                    remaining -= n
                }
                return i
            }
            guard consumed > 0 else { throw PacGraphicError.truncated }
            cursor += consumed
        }
        guard remaining == 0 else { throw PacGraphicError.incompletePlane }
    }
}
