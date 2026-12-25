import Foundation

/// A versioned, length-independent stream of JSON records. Exporting thousands
/// of bookmarks retains at most one rollback trail at once.
struct SaveTransfer {
    typealias Issue = ProfileDocuments.Issue
    let docs: ProfileDocuments
    let bank: SaveBank
    let index: StoryIndex
    private var fm: FileManager { .default }

    private struct Header: Codable {
        let format: Int
        let project: String
        let count: Int
        let visited: Set<String>
        let variants: Set<String>
        let choices: Set<String>
        let memos: [Int: String]
    }
    private struct Entry: Codable {
        let slot: Int
        let bookmark: Bookmark
    }
    private struct End: Codable { let saved: Int }

    init(paths: MediaPaths, index: StoryIndex) throws {
        docs = try ProfileDocuments(paths: paths, project: index.story.projectID)
        bank = SaveBank(profile: paths.saveArea(for: index.story.projectID))
        self.index = index
    }

    /// The caller serializes with all writes to the active SaveBank.
    func export() throws -> URL {
        try docs.prepare()
        let library = try bank.transferLibrary()
        let slots = library.slots.keys.sorted()
        let header = Header(format: 1, project: docs.project, count: slots.count,
                            visited: library.visited, variants: library.variants,
                            choices: library.choices, memos: library.memos)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let id = UUID().uuidString
        let name = formatter.string(from: Date()) + " " + id.prefix(8) + ".vnsave"
        let target = docs.exports.appendingPathComponent(name)
        let temp = fm.temporaryDirectory.appendingPathComponent(id + ".saving")
        guard fm.createFile(atPath: temp.path, contents: nil) else { throw Issue.incomplete }
        defer { if fm.fileExists(atPath: temp.path) { try? fm.removeItem(at: temp) } }
        let file = try FileHandle(forWritingTo: temp)
        let encoder = JSONEncoder()
        func write<T: Encodable>(_ item: T) throws {
            var line = try encoder.encode(item)
            line.append(10)
            try file.write(contentsOf: line)
        }
        do {
            try write(header)
            for slot in slots {
                guard let item = bank.read(slot) else { throw Issue.incomplete }
                try write(Entry(slot: slot, bookmark: item))
            }
            try write(End(saved: slots.count))
            try file.close()
        } catch {
            try? file.close()
            throw error
        }
        try ProfileDocuments.access(target, writing: true) { url in
            guard !fm.fileExists(atPath: url.path) else { throw Issue.occupied }
            try fm.moveItem(at: temp, to: url)
        }
        return target
    }

    private static func lines(_ url: URL, consume: (Data) throws -> Void) throws {
        let source = try FileHandle(forReadingFrom: url)
        defer { try? source.close() }
        var pending = Data()
        while let block = try source.read(upToCount: 256 * 1024), !block.isEmpty {
            var start = block.startIndex
            for i in block.indices where block[i] == 10 {
                pending.append(block[start..<i])
                guard !pending.isEmpty else { throw Issue.invalid }
                try consume(pending)
                pending.removeAll(keepingCapacity: true)
                start = i + 1
            }
            pending.append(block[start...])
            guard pending.count < 32 * 1024 * 1024 else { throw Issue.tooLarge }
        }
        guard pending.isEmpty else { throw Issue.incomplete }
    }

    /// Re-resolve every anchor, including history and chapter restart. Never
    /// trust raw program counters supplied by a different release.
    private func checked(_ save: Bookmark, reader: inout ReaderCore) throws -> Bookmark {
        guard save.trail.count <= ReaderCore.historyLimit, (save.priorStarts?.count ?? 0) <= save.trail.count,
              (0...1_000_000).contains(save.textPage ?? 0),
              save.timestamp.timeIntervalSince1970.isFinite,
              abs(save.timestamp.timeIntervalSince1970) < 100_000_000_000,
              save.title.utf8.count <= 4096, save.preview.utf8.count <= 262_144,
              (save.label?.count ?? 0) <= 64, (save.place?.utf8.count ?? 0) <= 4096,
              (save.comment?.count ?? 0) <= Bookmark.commentLimit
        else { throw Issue.invalid }
        func anchor(_ old: Cursor) throws -> Cursor {
            guard old.flags.count <= 4096, (old.choiceLabels?.count ?? 0) <= 256,
                  old.lineID.map({ index.positions[$0] != nil }) ?? true else { throw Issue.invalid }
            let step = Bookmark(cursor: old, trail: [], timestamp: save.timestamp, title: "", preview: "")
            try reader.restore(step)
            return reader.cursor
        }
        let head = try anchor(save.cursor)
        if let position=save.insertPosition {
            guard let id=head.lineID, head.atWait != true, !head.ended, head.choiceLabels==nil,
                  index.insertFrame(id,flags:head.flags,position:position) != nil else { throw Issue.invalid }
        }
        let trail = try save.trail.map(anchor)
        let origin = try save.sceneStart.map(anchor)
        let prior = try save.priorStarts?.mapValues(anchor)
        for (row, start) in prior ?? [:] {
            guard trail.indices.contains(row), start.recall == trail[row].recall,
                  index.scene(start.lineID)?.id == index.scene(trail[row].lineID)?.id
            else { throw Issue.invalid }
        }
        return Bookmark(cursor: head, trail: trail, timestamp: save.timestamp, title: save.title,
                        preview: save.preview, label: save.label, place: save.place, automatic: save.automatic,
                        checkpoint: save.checkpoint, textPage: save.textPage, sceneStart: origin,
                        priorStarts: prior, insertPosition: save.insertPosition, comment: save.comment, galleryVisit: save.galleryVisit)
    }

    /// Stage the entire import first. No active bookmark is replaced, including
    /// automatic and quick saves. Imported archives begin on a fresh page.
    func restore(from url: URL) throws -> Int {
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: directory) }
        // Include the latest atomic display events in both unions. The
        // original tail survives a failed import as well as an interrupted
        // one. Subsequent compaction can safely encounter the same IDs.
        let existing = try bank.transferLibrary()
        let last = max(existing.slots.keys.max() ?? 0, 0)
        let pageSize = StageLayout.perPage
        let maxSlot = StageLayout.maxPage * pageSize + pageSize
        let appendPage = last == 0 ? 0 : (last - 1) / pageSize + 1
        guard appendPage <= StageLayout.maxPage else { throw Issue.occupied }
        let start = appendPage * pageSize
        var top = start
        var reader = try ReaderCore(index: index)
        var header: Header?
        var scheduled = [Int]()
        var sources = Set<Int>()
        var special = [URL]()
        var finished = false
        let decoder = JSONDecoder()
        func stage(_ bookmark: Bookmark, at slot: Int) throws {
            guard slot > 0, slot <= maxSlot else { throw Issue.invalid }
            let location = directory.appendingPathComponent("slot-\(slot).json")
            try JSONEncoder().encode(bookmark).write(to: location, options: .withoutOverwriting)
            scheduled.append(slot)
            top = max(top, slot)
        }
        try ProfileDocuments.access(url, writing: false) { source in
            try Self.lines(source) { data in
                guard !finished else { throw Issue.invalid }
                guard let first = header else {
                    let item = try decoder.decode(Header.self, from: data)
                    guard item.format == 1 else { throw Issue.unsupported }
                    guard item.project == docs.project else { throw Issue.foreign }
                    guard item.count >= 0, item.count <= maxSlot - start,
                          item.memos.allSatisfy({ (0...StageLayout.maxPage-appendPage).contains($0.key)
                            && $0.value.count <= 140 }) else { throw Issue.invalid }
                    header = item
                    return
                }
                if sources.count == first.count {
                    guard try decoder.decode(End.self, from: data).saved == first.count else { throw Issue.incomplete }
                    finished = true
                    return
                }
                let entry = try decoder.decode(Entry.self, from: data)
                guard sources.insert(entry.slot).inserted else { throw Issue.duplicate }
                guard entry.slot >= SaveBank.quick, entry.slot <= maxSlot - start else { throw Issue.invalid }
                let item = try checked(entry.bookmark, reader: &reader)
                if entry.slot <= 0 {
                    let path = directory.appendingPathComponent("special\(entry.slot).json")
                    try JSONEncoder().encode(item).write(to: path, options: .withoutOverwriting)
                    special.append(path)
                } else {
                    try stage(item, at: start + entry.slot)
                }
            }
        }
        guard let header, finished else { throw Issue.incomplete }
        for item in special {
            guard top < maxSlot else { throw Issue.occupied }
            try stage(decoder.decode(Bookmark.self, from: Data(contentsOf: item)), at: top + 1)
        }

        let storage = bank.profile.storage
        try fm.createDirectory(at: storage, withIntermediateDirectories: true)
        var notes = existing.memos
        for (page, text) in header.memos where notes[appendPage + page] == nil {
            notes[appendPage + page] = text
        }
        var added = [URL]()
        var previous = [(URL, Data?)]()
        func merge<T: Encodable>(_ value: T, name: String) throws {
            let file = storage.appendingPathComponent(name + ".json")
            let old: Data? = fm.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
            previous.append((file, old))
            try bank.profile.write(value, to: name)
        }
        do {
            for slot in scheduled {
                let key = "slot-\(slot).json"
                let target = storage.appendingPathComponent(key)
                guard !fm.fileExists(atPath: target.path) else { throw Issue.occupied }
                try fm.moveItem(at: directory.appendingPathComponent(key), to: target)
                added.append(target)
            }
            try merge(notes, name: "page-notes")
            try merge(existing.visited.union(header.visited.filter { index.positions[$0] != nil }), name: "visited")
            try merge(existing.variants.union(header.variants), name: "seen-variants")
            // Treat each input independently so a migration marker in one
            // history cannot suppress earned pages in the other.
            let localMarks = GalleryLedger.recover(index,read:existing.visited,history:existing.variants,
                                                   saved:existing.choices)
            let importedMarks = GalleryLedger.recover(index,read:header.visited,history:header.variants,
                                                      saved:header.choices)
            try merge(existing.choices.union(header.choices).union(localMarks).union(importedMarks),
                      name: "selections")
        } catch {
            for (file, data) in previous.reversed() {
                if let data { try? data.write(to: file, options: .atomic) }
                else { try? fm.removeItem(at: file) }
            }
            for file in added { try? fm.removeItem(at: file) }
            throw error
        }
        return scheduled.count
    }
}

