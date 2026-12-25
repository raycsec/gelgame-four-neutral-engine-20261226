#if canImport(CryptoKit)
import Foundation
import CryptoKit

/// Installs a single, read-only model revision on a private serial queue.
/// Paths, lengths, and digests come from the executable, never from the input.
/// A partial import survives suspension and is never visible to inference.
enum DialogueModelInstaller {
    enum Failure: Error, Equatable {
        case invalid, cancelled, truncated, digest, noSpace
    }
    struct Entry {
        let path: String
        let size: Int
        let digest: String
    }

    static let entries: [Entry] = DialogueWeights.files.split(separator: "\n").compactMap { row in
        let fields = row.split(separator: " ")
        guard fields.count == 3, let size = Int(fields[1]), size > 0 else { return nil }
        return Entry(path: String(fields[2]), size: size, digest: String(fields[0]))
    }
    static let archiveSize = entries.reduce(DialogueWeights.header.count) { $0 + $1.size }
    static let id = DialogueWeights.fingerprint

    private static func hex(_ h: SHA256) -> String {
        h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Read in bounded chunks. FileHandle can return short reads before EOF.
    private static func copyChecked(_ input: FileHandle, _ entry: Entry, into output: FileHandle?,
                                    cancelled: () -> Bool) throws {
        var hash = SHA256()
        var rest = entry.size
        while rest > 0 {
            if cancelled() { throw Failure.cancelled }
            guard let chunk = try input.read(upToCount: min(1 << 20, rest)), !chunk.isEmpty else {
                throw Failure.truncated
            }
            hash.update(data: chunk)
            try output?.write(contentsOf: chunk)
            rest -= chunk.count
        }
        guard hex(hash) == entry.digest else { throw Failure.digest }
    }

    private static func valid(_ file: URL, _ entry: Entry, cancelled: () -> Bool) throws -> Bool {
        guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
              values.fileSize == entry.size, values.isRegularFile == true, values.isSymbolicLink != true else { return false }
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        do {
            try copyChecked(input, entry, into: nil, cancelled: cancelled)
            return true
        } catch Failure.digest { return false }
          catch Failure.truncated { return false }
    }

    static func installed(in parent: URL) -> URL {
        parent.appendingPathComponent(id, isDirectory: true)
    }

    /// Caller owns the private cache root. It must never point to Documents or a file provider.
    static func install(from file: URL, in parent: URL, cancelled: () -> Bool = { false }) throws -> URL {
        let fm = FileManager.default
        let info = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true,
              info.fileSize == archiveSize, entries.count == 158 else { throw Failure.invalid }
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        guard try input.read(upToCount: DialogueWeights.header.count) == DialogueWeights.header else {
            throw Failure.invalid
        }
        guard !cancelled() else { throw Failure.cancelled }
        let final = installed(in: parent)
        let temp = parent.appendingPathComponent(id + ".importing", isDirectory: true)
        if fm.fileExists(atPath: final.path) {
            var intact = true
            for row in entries {
                if try !valid(final.appendingPathComponent(row.path), row, cancelled: cancelled) {
                    intact = false
                    break
                }
            }
            if intact { return final }
            try fm.removeItem(at: final)
        }
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        let free = try? fm.attributesOfFileSystem(forPath: temp.path)[.systemFreeSize] as? NSNumber
        var remaining = free?.int64Value ?? Int64.max
        let fragment = temp.appendingPathComponent(".import")
        if fm.fileExists(atPath: fragment.path) { try fm.removeItem(at: fragment) }
        var offset = UInt64(DialogueWeights.header.count)
        for row in entries {
            if cancelled() { throw Failure.cancelled }
            let destination = temp.appendingPathComponent(row.path)
            if try valid(destination, row, cancelled: cancelled) {
                offset += UInt64(row.size)
                try input.seek(toOffset: offset)
                continue
            }
            guard remaining > Int64(row.size + (96 << 20)) else { throw Failure.noSpace }
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard fm.createFile(atPath: fragment.path, contents: nil) else { throw Failure.noSpace }
            do {
                let output = try FileHandle(forWritingTo: fragment)
                defer { try? output.close() }
                try copyChecked(input, row, into: output, cancelled: cancelled)
                try output.synchronize()
            } catch {
                try? fm.removeItem(at: fragment)
                throw error
            }
            try fm.moveItem(at: fragment, to: destination)
            offset += UInt64(row.size)
            remaining -= Int64(row.size)
        }
        guard !cancelled() else { throw Failure.cancelled }
        guard try input.offset() == UInt64(archiveSize) else { throw Failure.truncated }
        try fm.moveItem(at: temp, to: final)
        return final
    }
}
#endif
