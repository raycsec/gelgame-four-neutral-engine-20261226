import Foundation

/// A checkpoint includes the entire branch state at a visible stop, not just the text index.
struct Cursor: Codable, Equatable {
    struct GroupStart: Codable, Equatable, Sendable {
        let id:String
        var flags:[Int:Int]
    }
    var pc: Int
    var flags: [Int: Int] = [:]
    var lineID: String?
    var choiceLabels: [String]? = nil
    var ended = false
    var unavailable: Bool? = nil
    var stopKey: Int? = nil
    var recall: RecallPosition? = nil
    /// Missing in earlier saves, which were made on the caption itself.
    var atWait: Bool? = nil
    /// True for the first visit of a reader started with "Enter chapter".
    /// The following chapter resumes ordinary playback.
    var separateEntry: Bool? = nil
    var groupStart: GroupStart? = nil
    var stageCues: [Int]? = nil
    var independent: Bool { separateEntry == true || recall?.segment == 0 }

    /// Resolve the menu as it was shown at this stop. Never use the flags of
    /// the current line, which may be on a different branch. An old PC alone
    /// is insufficient evidence if the Chinese captions no longer match.
    func translatedMenu(_ index: StoryIndex?) -> [Choice]? {
        guard let saved = choiceLabels, let index else { return nil }
        let position: Int
        if let stopKey {
            guard let relocated = index.stopPC[stopKey] else { return nil }
            position = relocated
        } else {
            position = index.stopPC[pc] ?? pc
        }
        guard index.program.indices.contains(position), let menu = index.program[position].choices else { return nil }
        let visible = ReaderCore.available(menu,flags:flags)
        guard visible.count == saved.count, stopKey != nil || visible.map(\.label) == saved,
              visible.contains(where:{ $0.labelJa?.clean != nil }) else { return nil }
        return visible
    }

    func labels(in language: SubtitleLanguage, index: StoryIndex?) -> [String]? {
        guard language != .zh, let options = translatedMenu(index) else { return choiceLabels }
        return options.map { $0.label(in:language) }
    }
}

struct Bookmark: Codable {
    let cursor: Cursor
    let trail: [Cursor]
    let timestamp: Date
    let title: String
    var preview: String
    func preview(in language: SubtitleLanguage, index: StoryIndex?) -> String {
        guard language != .zh else { return preview }
        if let id = cursor.lineID {
            // Old/custom previews and still-frame saves have their own text.
            guard cursor.atWait != true, insertPosition == nil, let line = index?.line(id),
                  line.zh == preview else { return preview }
            return line.primary(in:language)
        }
        guard cursor.choiceLabels?.first == preview,
              let label = cursor.translatedMenu(index)?.first else { return preview }
        return label.label(in:language)
    }
    var label: String? = nil
    var place: String? = nil
    var automatic: Bool? = nil
    var checkpoint: UUID? = nil
    var textPage: Int? = nil
    var sceneStart: Cursor? = nil
    /// Last trail row of each previous chapter visit → its actual entry.
    /// Older saves omit this field. Save cards do not retain rollback state.
    var priorStarts: [Int:Cursor]? = nil
    /// An optional, source-order overlay index independent of animation speed.
    /// A missing value resumes the caption without replaying an earlier insert.
    var insertPosition: Int? = nil
    /// Per-slot SaveComment. Older files omit it. The custom name, preview
    /// and page memo remain independently editable.
    var comment: String? = nil
    /// A catalogue visit may cross a chapter boundary, clearing separateEntry.
    /// Keep its collection policy even after restoring the next chapter.
    var galleryVisit: Bool? = nil
    static let commentLimit = 84

    static func normalizedComment(_ value: String) -> String? {
        value.clean.map { String($0.prefix(commentLimit)) }
    }

    func previewFrame(in index:StoryIndex?) -> FrameSpec {
        if let position=insertPosition,
           let frame=index?.insertFrame(cursor.lineID,flags:cursor.flags,position:position) { return frame }
        return FrameSpec(index?.line(cursor.lineID),flags:cursor.flags)
    }

    var shortRecord: Bookmark {
        Bookmark(cursor: cursor, trail: [], timestamp: timestamp, title: title,
                 preview: preview, label: label, place: place, automatic: automatic,
                 checkpoint: checkpoint, textPage: textPage, insertPosition:insertPosition, comment:comment,
                 galleryVisit:galleryVisit)
    }

    private static let wallClock: DateFormatter = {
        let style = DateFormatter()
        style.locale = Locale(identifier: "en_US_POSIX")
        style.timeZone = .autoupdatingCurrent
        style.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return style
    }()
    var clockText: String { Self.wallClock.string(from: timestamp) }

    var displayName: String { label?.clean ?? clockText }
}

struct ReaderCore {
    /// A boundary takes effect during the instruction walk, even if its
    /// condition jumps over the paragraph's first caption.
    private struct Stops: OptionSet {
        let rawValue:UInt8
        static let paragraph=Stops(rawValue:1)
        static let important=Stops(rawValue:2)
        static let cancel=Stops(rawValue:4)
    }
    private var reached:Stops=[]
    private(set) var enteredPictures: [String] = []
    private(set) var enteredRecalls: [String] = []
    var cancelsSkip:Bool { reached.contains(.cancel) }
    // A skipped, silent wait may contain an explicit effect stop. This is
    // an event on next(), never part of a save or a replayed caption.
    private(set) var skippedWaitStopsEffect = false
    static let historyLimit = 120
    let index: StoryIndex
    private(set) var cursor: Cursor
    private(set) var trail: [Cursor] = []
    private(set) var choices: [Choice] = []
    private(set) var sceneStart: Cursor?
    private var priorStarts: [Int:Cursor] = [:]
    /// Events belong to the just-traversed edge, not the destination page.
    /// A restored checkpoint must not re-issue a one-shot or a restart.
    private struct SoundEdge {
        var priorScore = 0
        var writes = [StageSoundCursor.Write]()
    }
    private var stageAudio = SoundEdge()
    private(set) var indicatorChange: StageIndicator.Change?
    // Presentation events never create script stops or serialized bookmarks.
    private var repeatedCaptions: [Int] = []
    struct TranscriptPosition: Equatable {
        let anchor:Int?
        let copy:Int
        var suffix:String {
            (anchor.map(String.init) ?? "current") + (copy == 0 ? "" : "-repeat-\(copy)")
        }
    }

    mutating func recordCaptionReturn() {
        guard index.story.theme?.thirdInterface == true, !finished, !awaitingChoice,
              !atWait, cursor.lineID != nil else { return }
        if repeatedCaptions.count == Self.historyLimit { repeatedCaptions.removeFirst() }
        repeatedCaptions.append(trail.count)
    }

    func transcriptPositions(includeCurrent:Bool) -> [TranscriptPosition] {
        var entries=[TranscriptPosition]()
        entries.reserveCapacity(trail.count+repeatedCaptions.count+1)
        var next=0
        for number in 0..<(trail.count+(includeCurrent ? 1:0)) {
            let anchor=number < trail.count ? number:nil
            let start=next
            while next < repeatedCaptions.count && repeatedCaptions[next]==number { next+=1 }
            if let anchor, trail[anchor].atWait == true { continue }
            // The most recent occurrence retains the original accessibility ID.
            for copy in (0...(next-start)).reversed() {
                entries.append(TranscriptPosition(anchor:anchor,copy:copy))
            }
        }
        return entries
    }

    init(index: StoryIndex) throws {
        self.index = index
        cursor = Cursor(pc: index.firstPC)
        try start(at: index.firstPC)
    }

    var atWait: Bool { cursor.atWait == true }
    var current: Dialogue? {
        guard var line = index.line(cursor.lineID) else { return nil }
        index.story.performance?.apply(to:&line,flags:cursor.flags)
        return atWait ? line.waitingFrame() : line
    }
    var transcriptLine: Dialogue? { atWait ? nil : current }
    var closingCommand: StageCommand? {
        guard cursor.ended, let id = cursor.lineID else { return nil }
        if let position=cursor.recall, let program=index.recalls[position.id], program.route == nil {
            guard position.segment+1 == program.ranges.count else { return nil }
            return scene?.recallClosing?[id] ?? scene?.closing?[id]
        }
        return scene?.closing?[id]
    }
    var recallEntranceDelay: Int {
        guard trail.isEmpty, !finished, let position=cursor.recall,
              position.segment==0, let program=index.recalls[position.id],
              program.route == nil else { return 0 }
        return index.story.theme?.recallDelayMS ?? 0
    }
    private var previousStage: Cursor? {
        trail.last { $0.lineID != nil && $0.atWait != true && !$0.ended && $0.unavailable != true }
    }

    func transitionSounds(effects:Bool, delay:Int) -> StageSoundCursor? {
        if let table = index.story.performance {
            guard !stageAudio.writes.isEmpty else { return nil }
            let prior = stageAudio.priorScore
            let score = prior > 0 && prior <= table.scores.count ? table.scores[prior-1] : nil
            return StageSoundCursor(writes:stageAudio.writes, commands:transitionCommands,
                                    effects:effects, delay:delay, previous:score)
        }
        guard !atWait, !awaitingChoice, !finished, let line = current, let routes = line.stageSounds,
              !(trail.last?.atWait == true && trail.last?.lineID == cursor.lineID) else { return nil }
        let previous = previousStage
        func matching(_ mode:StageSoundRoute.Mode) -> StageSoundRoute? {
            routes.first { $0.mode == mode && $0.matches(previous?.lineID) }
        }
        let bridge = previous?.independent == true && !cursor.independent ? matching(.bridge) : nil
        guard let route = bridge ?? matching(cursor.independent ? .catalog : .story) else { return nil }
        let score = index.line(previous?.lineID)?.bgm
        return StageSoundCursor(route,effects:effects,delay:delay,previous:score,bgm:line.bgm,se:line.se)
    }
    /// A menu carries the previous caption's ID. Pauses and visible choices
    /// are control stops and must not introduce a new route origin.
    var transitionCommands: [StageCommand] {
        if let bank = index.story.performance, let list = cursor.stageCues {
            return list.compactMap(bank.cue)
        }
        guard !awaitingChoice, !finished,
              let commands=index.line(cursor.lineID)?.transitions else { return [] }
        if !atWait, trail.last?.atWait == true, trail.last?.lineID == cursor.lineID { return [] }
        let previous = previousStage
        var applicable = commands.filter {
            $0.follows(previous?.lineID,flags:cursor.flags,independent:cursor.independent)
        }
        if previous?.independent == true && !cursor.independent && applicable.contains(where:{ $0.bridge == true }) {
            applicable.removeAll { $0.bridge != true }
        } else { applicable.removeAll { $0.bridge == true } }
        return applicable
    }
    var scene: SceneBook? { index.scene(cursor.lineID) }
    /// The reader's replay control follows the last authored voice in this
    /// visit. A transcript row uses its own line and never calls this lookup.
    var replayCue: Dialogue? {
        guard let current else { return nil }
        if current.voice?.clean != nil { return current }
        let boundary = priorStarts.keys.max() ?? -1
        for row in trail.indices.reversed() {
            guard row > boundary else { break }
            let prior = trail[row]
            guard prior.choiceLabels == nil, !prior.ended, prior.unavailable != true,
                  sameVisit(prior, cursor) else { break }
            if prior.atWait != true, let cue = index.line(prior.lineID), cue.voice?.clean != nil { return cue }
        }
        return nil
    }
    var awaitingChoice: Bool { !choices.isEmpty }
    var pictureMarker: String? {
        guard !originalRecall, !finished, !atWait, !awaitingChoice, let key=cursor.lineID,
              let event=index.story.theme?.controls?.pictureMarks?[key] else { return nil }
        return event.marker(flags:cursor.flags)
    }
    var originalRecall: Bool {
        guard let replay=cursor.recall, let program=index.recalls[replay.id] else { return false }
        return program.route == nil
    }
    var endingControlsLocked: Bool {
        guard cursor.recall == nil, !cursor.independent,
              let locks=index.story.theme?.navigation?.endingLocks, let id=scene?.id else { return false }
        return locks.contains(id)
    }
    var manualSlotsLocked: Bool { originalRecall || endingControlsLocked }
    func permitsNavigation(_ kind:ConfirmationKind) -> Bool {
        guard !originalRecall else { return false }
        if kind == .warp && index.story.theme?.usesChapterNavigation == true { return false }
        return kind == .cut || !endingControlsLocked
    }
    var finished: Bool { cursor.ended || cursor.unavailable == true }
    var currentRow: Int { cursor.lineID.flatMap { index.positions[$0]?.row } ?? 0 }

    mutating func start(at pc: Int, flags: [Int: Int] = [:], separateEntry: Bool = false) throws {
        try resolve(Cursor(pc:pc,flags:flags,separateEntry:separateEntry ? true : nil))
        trail.removeAll()
        repeatedCaptions.removeAll()
        priorStarts.removeAll()
        sceneStart = cursor
    }

    /// Presentation preferences are user choices. Keep them through a rewind
    /// without overwriting story variables or changing the active branch.
    mutating func applySettings(_ settings: [Int:Int]) {
        guard !settings.isEmpty else { return }
        var allowed = Set((index.story.toggles ?? []).map(\.flag))
        if let motion = index.story.performance?.suppressMotionFlag { allowed.insert(motion) }
        let locked = cursor.recall.flatMap { index.recalls[$0.id]?.route?.flags }
        let updated = settings.filter { allowed.contains($0.key) && locked?[$0.key] == nil }
        guard !updated.isEmpty else { return }
        let program = index.program
        let stopPC = index.stopPC
        @discardableResult
        func apply(to stop: inout Cursor) -> [Choice]? {
            stop.groupStart?.flags.merge(updated,uniquingKeysWith:{ _,new in new })
            guard stop.choiceLabels != nil else {
                stop.flags.merge(updated, uniquingKeysWith: { _,new in new })
                return nil
            }
            let pc = stopPC[stop.stopKey ?? stop.pc] ?? stop.pc
            guard program.indices.contains(pc), let options = program[pc].choices else { return nil }
            var next = stop.flags.merging(updated, uniquingKeysWith: { _,new in new })
            var visible = Self.available(options, flags: next)
            if visible.isEmpty {
                // Keep the last playable condition if an author provided no
                // fallback. Unrelated display settings can still be applied.
                for option in options {
                    for test in option.tests ?? [] { next[test.flag] = stop.flags[test.flag] }
                }
                visible = Self.available(options, flags: next)
            }
            guard !visible.isEmpty else { return nil }
            stop.flags = next
            stop.choiceLabels = visible.map(\.label)
            return visible
        }
        if let visible = apply(to: &cursor) { choices = visible }
        if var start = sceneStart { apply(to: &start); sceneStart = start }
        for i in trail.indices { apply(to: &trail[i]) }
        for (row, var start) in priorStarts { apply(to: &start); priorStarts[row] = start }
    }

    mutating func start(recall id: String, settings: [Int:Int]) throws {
        guard let program=index.recalls[id], let start=program.ranges.first?.lowerBound else {
            throw ReaderError.target(id)
        }
        var entry = Cursor(pc:start,flags:settings.merging(program.item.flags) { _,value in value })
        entry.recall = RecallPosition(id:id)
        try resolve(entry)
        trail.removeAll(keepingCapacity:true)
        repeatedCaptions.removeAll(keepingCapacity:true)
        priorStarts.removeAll(keepingCapacity:true)
        sceneStart = cursor
    }

    mutating func start(chapter id: String) throws {
        guard let pc = index.entries[id], let row = index.sceneNumbers[id],
              index.story.scenes[row].included else { throw ReaderError.target(id) }
        try start(at:pc,separateEntry:true)
    }

    /// A boundary stores one anchor no matter how long a chapter was. Both
    /// the anchors and the visible history are bounded by the same window.
    private mutating func remember(_ previous: Cursor, closing start: Cursor?) {
        if let start { priorStarts[trail.count] = start }
        trail.append(previous)
        if trail.count > Self.historyLimit {
            trail.removeFirst()
            if !repeatedCaptions.isEmpty {
                repeatedCaptions=repeatedCaptions.compactMap { $0 > 0 ? $0-1:nil }
            }
            if !priorStarts.isEmpty {
                priorStarts = priorStarts.reduce(into: [:]) { next, item in
                    if item.key > 0 { next[item.key - 1] = item.value }
                }
            }
        }
    }

    mutating func advance(choice: Int? = nil) throws {
        try advance(choice:choice,appendingEntrance:false)
    }

    /// Effect and transition registers belong to one displayed edge.
    /// Seeking must clear them at the same boundary as normal reading.
    private func departingCursor(appendingEntrance: Bool) -> Cursor {
        var next = cursor
        if !appendingEntrance, let bank = index.story.performance {
            next.flags[bank.effectFlag] = nil
            if !awaitingChoice {
                next.flags[bank.insertFlag] = nil
                if let key=bank.insertBaseFlag { next.flags[key] = nil }
            }
            next.stageCues = nil
        }
        return next
    }

    private mutating func advance(choice: Int?, appendingEntrance: Bool) throws {
        if finished { return }
        let previous = cursor
        if atWait {
            guard choice == nil else { throw ReaderError.invalidSelection }
            clearEntryEvents()
            cursor.atWait = nil
            remember(previous, closing:nil)
            return
        }
        var next = departingCursor(appendingEntrance:appendingEntrance)
        if awaitingChoice {
            guard let choice, choices.indices.contains(choice) else { throw ReaderError.invalidSelection }
            next.pc = choices[choice].target
        } else {
            guard choice == nil else { throw ReaderError.invalidSelection }
            next.pc += 1
        }
        let original = scene?.id
        try resolve(next,appendingEntrance:appendingEntrance)
        let crossed = original != scene?.id || previous.recall != cursor.recall
        if crossed { cursor.separateEntry = nil }
        if previous.lineID != nil || previous.choiceLabels != nil {
            remember(previous, closing: crossed ? sceneStart : nil)
        }
        if crossed { sceneStart = cursor }
    }

    var preset: String? {
        guard awaitingChoice, index.program.indices.contains(cursor.pc) else { return nil }
        return index.program[cursor.pc].preset
    }
    func mark(for offset:Int) -> String { "\(cursor.stopKey ?? cursor.pc).\(offset)" }
    func highlight(_ offset: Int, history: Set<String>, preferences: Preferences) -> Bool {
        preferences.highlightChoices && choices.indices.contains(offset) && history.contains(mark(for:offset))
    }

    /// A preset can only choose between a matching pair of visible options.
    /// Dynamic choices from other works and all ending selections still pause.
    mutating func next(choice:Int?, preferences:Preferences, skipping:Bool = false) throws -> [String] {
        var work = self
        var selected: [String] = []
        if let choice { selected.append(work.mark(for:choice)) }
        try work.advance(choice:choice)
        var visitedPictures = work.enteredPictures
        var visitedRecalls = work.enteredRecalls
        for _ in 0..<64 {
            guard let key=work.preset, work.choices.count==2 else { break }
            let value=preferences.choice(key)
            guard work.choices.indices.contains(value) else { break }
            selected.append(work.mark(for:value))
            // A preset never displays this menu. Keep both edges on one clock.
            try work.advance(choice:value,appendingEntrance:true)
            visitedPictures += work.enteredPictures
            visitedRecalls += work.enteredRecalls
        }
        work.enteredPictures = visitedPictures
        work.enteredRecalls = visitedRecalls
        if selected.count > 64 { throw ReaderError.loop }
        work.skippedWaitStopsEffect = false
        if skipping && work.atWait,
           let wait = index.line(work.cursor.lineID)?.waitBefore, wait.canSkip {
            work.skippedWaitStopsEffect = wait.stopEffect
            work.cursor.atWait = nil
        }
        self = work
        return selected
    }

    /// Seek on a private copy. Apply original flag operations, but never
    /// choose a direction for the player or unlock the intervening pages.
    struct Passage {
        var credits = false
        var unlocks = Set<String>()
    }
    @discardableResult
    mutating func navigate(_ action: ConfirmationKind, preferences:Preferences? = nil) throws -> Passage {
        guard let original = scene?.id else { throw ReaderError.outdated }
        var passage=Passage()
        var work = self
        let scripted=index.story.theme?.navigation != nil && cursor.recall==nil
        let chapters=index.story.theme?.usesChapterNavigation == true
        guard !chapters || action != .warp else { throw ReaderError.outdated }
        if action == .rewind {
            if scripted, let initial=cursor.groupStart, let pc=index.rewindPositions[initial.id] {
                try work.resolve(Cursor(pc:pc,flags:initial.flags))
            } else if let start=sceneStart, index.scene(start.lineID)?.id==original {
                try work.restoreCursor(start)
            } else if let pc=index.entries[original] {
                try work.resolve(Cursor(pc:pc,flags:cursor.flags,recall:cursor.recall))
            } else { throw ReaderError.outdated }
            // A same-scene restart from the chapter list has no preceding
            // main-route scene. Do not borrow its bridge or unlock state.
            if work.scene?.id == original, cursor.separateEntry == true {
                work.cursor.separateEntry = true
            }
            work.sceneStart=work.cursor
        } else {
            guard !awaitingChoice && !finished, [.cut,.jump,.warp].contains(action)
            else { throw ReaderError.outdated }
            var found=false
            for _ in 0..<min(250000,max(1,index.program.count*2)) {
                let origin=work.cursor
                // A preset at a chapter entrance is part of the same visible
                // stop as its target. Discard only events from earlier stops.
                let merging = chapters && work.awaitingChoice
                var next=work.departingCursor(appendingEntrance:merging)
                if work.awaitingChoice {
                    guard scripted || chapters, let key=work.preset, work.choices.count==2, let preferences,
                          work.choices.indices.contains(preferences.choice(key)) else { found=true; break }
                    let selected=preferences.choice(key)
                    passage.unlocks.insert(work.mark(for:selected))
                    next.pc=work.choices[selected].target
                } else { next.pc+=1 }
                let prior=work.scene?.id
                let pictures = merging ? work.enteredPictures : []
                let recalls = merging ? work.enteredRecalls : []
                try work.resolve(next,appendingEntrance:merging)
                if merging {
                    if !pictures.isEmpty { work.enteredPictures.insert(contentsOf:pictures,at:0) }
                    if !recalls.isEmpty { work.enteredRecalls.insert(contentsOf:recalls,at:0) }
                }
                if prior != work.scene?.id || next.recall != work.cursor.recall {
                    work.cursor.separateEntry=nil
                    work.sceneStart=work.cursor
                }
                if let rules=index.story.theme?.controls?.unlocks {
                    for rule in rules where rule.matches(origin,work.cursor) {
                        passage.unlocks.insert(rule.marker)
                    }
                }
                if index.story.theme?.presentation?.crosses(origin,work.cursor) == true {
                    passage.credits=true
                    found=true
                    break
                }
                if work.finished { found=true; break }
                if scripted {
                    if work.reached.contains(.cancel) ||
                       (action == .cut && work.reached.contains(.paragraph)) ||
                       (action == .warp && work.reached.contains(.important)) {
                        found=true
                        break
                    }
                    continue
                }
                if work.awaitingChoice {
                    // The following iteration either applies the player's
                    // explicit preset or stops here for their decision.
                    if chapters { continue }
                    found=true
                    break
                }
                if action == .jump && !chapters && work.scene?.id != original { found=true; break }
                if action == .cut && work.scene?.id != original &&
                   (!index.hasInterludes || work.scene?.interlude == true) { found=true; break }
            }
            guard found else { throw ReaderError.loop }
        }
        // Make the navigation operation itself reversible using a single tap.
        let newVisit = action == .rewind || work.sceneStart != sceneStart
        work.remember(cursor, closing: newVisit ? sceneStart : nil)
        self=work
        return passage
    }

    /// Speculation uses a cheap copy. Stop at a menu or chapter boundary
    /// without changing flags, unlocks, saves, the voice track or the live cursor.
    func upcomingFrame() -> FrameSpec? {
        var preview = self
        let visible = FrameSpec(current, flags:cursor.flags)
        for _ in 0..<5 {
            guard !preview.finished, !preview.awaitingChoice else { break }
            do { try preview.advance() } catch { break }
            guard !preview.finished, !preview.awaitingChoice, preview.scene?.id == scene?.id else { break }
            if preview.current?.insert != nil,
               let opening=index.insertFrame(preview.cursor.lineID,flags:preview.cursor.flags,position:0),
               opening != visible { return opening }
            let next = FrameSpec(preview.current, flags:preview.cursor.flags)
            if next != visible { return next }
        }
        return nil
    }

    /// Roll back decisions together with the line, so replaying a branch is deterministic.
    mutating func rewind(to row: Int) throws {
        guard trail.indices.contains(row) else { throw ReaderError.outdated }
        try restoreCursor(trail[row])
        let boundary = priorStarts.keys.filter { $0 >= row }.min()
        let origin = boundary.flatMap { priorStarts[$0] }
        if boundary != nil { priorStarts = priorStarts.filter { $0.key < row } }
        trail.removeSubrange(row...)
        repeatedCaptions.removeAll { $0 > row }
        if let origin, sameVisit(origin, cursor) {
            sceneStart = origin
        } else if sceneStart.map({ !sameVisit($0, cursor) }) ?? true {
            sceneStart = legacyStart()
        }
    }

    private func sameVisit(_ lhs: Cursor, _ rhs: Cursor) -> Bool {
        lhs.recall == rhs.recall && index.scene(lhs.lineID)?.id == index.scene(rhs.lineID)?.id
    }

    /// Older bookmarks may have lost a chapter's first rows. Recover a
    /// straight run of lines only when it cannot repeat any script effects.
    private func legacyStart() -> Cursor {
        let sameChapter = trail.reversed().prefix { sameVisit($0, cursor) }
        let first = sameChapter.last ?? cursor
        guard sameChapter.count == trail.count, first.recall == nil,
              let id = index.scene(first.lineID)?.id, let entry = index.entries[id],
              entry < first.pc, index.program.indices.contains(first.pc),
              index.program[first.pc].line == first.lineID, first.choiceLabels == nil,
              index.program[entry..<first.pc].allSatisfy({ index.scene($0.line)?.id == id })
        else { return first }
        return Cursor(pc:entry, flags:first.flags, lineID:index.program[entry].line)
    }

    func snapshot() -> Bookmark {
        Bookmark(cursor: cursor, trail: trail, timestamp: Date(), title: scene?.displayTitle ?? "路线选择",
                 preview: current?.zh ?? choices.first?.label ?? "终章", place: current?.place, sceneStart:sceneStart,
                 priorStarts:priorStarts.isEmpty ? nil : priorStarts)
    }

    mutating func restore(_ save: Bookmark) throws {
        let starts = save.priorStarts ?? [:]
        guard starts.count <= Self.historyLimit, starts.allSatisfy({ row, start in
            save.trail.indices.contains(row) && sameVisit(start, save.trail[row])
        }) else { throw ReaderError.outdated }
        try restoreCursor(save.cursor)
        trail = Array(save.trail.suffix(Self.historyLimit))
        repeatedCaptions.removeAll(keepingCapacity:true)
        let omitted = save.trail.count - trail.count
        priorStarts = starts.reduce(into: [:]) { kept, item in
            if item.key >= omitted { kept[item.key - omitted] = item.value }
        }
        sceneStart = save.sceneStart ?? (trail.isEmpty ? cursor : legacyStart())
    }

    /// These notifications are valid for a single move only. A checkpoint
    /// restores the cursor and registers, never the event that led to them.
    private mutating func clearEntryEvents() {
        reached=[]
        enteredPictures.removeAll(keepingCapacity:true)
        enteredRecalls.removeAll(keepingCapacity:true)
        skippedWaitStopsEffect=false
        stageAudio=SoundEdge()
        indicatorChange=nil
    }

    private mutating func restoreCursor(_ saved: Cursor) throws {
        // Validate before publishing. A failed restore must leave the current
        // entrance intact, including any pending sound and gallery events.
        var restored = self
        try restored.loadPosition(saved)
        restored.clearEntryEvents()
        self = restored
    }

    private mutating func loadPosition(_ saved: Cursor) throws {
        if let bank=index.story.performance, let key=bank.insertBaseFlag,
           let value=saved.flags[key], !bank.accepts(key,value:value) { throw ReaderError.outdated }
        if let list=saved.stageCues {
            guard let table=index.story.performance, list.count<=32,
                  list.allSatisfy({ table.cue($0) != nil }) else { throw ReaderError.outdated }
        }
        let program = index.program
        if let mark=saved.groupStart {
            guard saved.recall==nil, index.rewindPositions[mark.id] != nil,
                  mark.flags.count<=4096 else { throw ReaderError.outdated }
        }
        if saved.atWait == true {
            guard !saved.ended, saved.unavailable != true, saved.choiceLabels == nil,
                  index.line(saved.lineID)?.waitBefore != nil else { throw ReaderError.outdated }
        }
        if let position=saved.recall {
            guard let sequence=index.recalls[position.id], let range=sequence.range(position) else {
                throw ReaderError.outdated
            }
            let pc: Int?
            if saved.choiceLabels != nil { pc=index.stopPC[saved.stopKey ?? saved.pc] ?? saved.pc }
            else { pc=saved.lineID.flatMap { index.initialPC[$0] } }
            guard let pc, range.contains(pc), !saved.ended, saved.unavailable != true else { throw ReaderError.outdated }
        }
        // Earlier builds recorded only the PC. Stable anchors allow restoring
        // even an open menu whose labels changed during translation.
        if saved.choiceLabels != nil || saved.ended || saved.unavailable == true,
           let pc=index.stopPC[saved.stopKey ?? saved.pc] {
            let op=program[pc]
            guard (saved.choiceLabels != nil && op.choices != nil) ||
                  (saved.ended && op.end == true) ||
                  (saved.unavailable == true && op.unavailable == true)
            else { throw ReaderError.outdated }
            var result=saved
            result.pc=pc
            try resolve(result,restoring:true)
            return
        }
        if program.indices.contains(saved.pc) {
            let op = program[saved.pc]
            if (saved.ended && op.end == true) || (saved.unavailable == true && op.unavailable == true) {
                cursor = saved
                choices = []
                return
            }
            if let labels = saved.choiceLabels, op.choices != nil {
                let options = Self.available(op.choices ?? [], flags: saved.flags)
                if !options.isEmpty && labels == options.map(\.label) {
                    cursor = saved
                    choices = options
                    return
                }
            } else if let key = saved.lineID, op.line == key {
                cursor = saved
                choices = []
                return
            }
        }
        guard saved.choiceLabels == nil && !saved.ended && saved.unavailable != true
        else { throw ReaderError.outdated }
        // Text and layout patches can move instruction offsets. Prefer the stable line ID.
        guard let key = saved.lineID, let pc = index.initialPC[key] else { throw ReaderError.outdated }
        var relocated = saved
        relocated.pc = pc
        try resolve(relocated, restoring:true)
    }

    static func available(_ items: [Choice], flags: [Int: Int]) -> [Choice] {
        items.filter { choice in (choice.tests ?? []).allSatisfy { $0.passes(flags) } }
    }

    /// Work on a copy. A malformed command cannot partially overwrite the active checkpoint.
    private mutating func resolve(_ start: Cursor, restoring: Bool = false,
                                  appendingEntrance: Bool = false) throws {
        var next = start
        var edge = appendingEntrance ? stageAudio : SoundEdge()
        let precedingIndicator = appendingEntrance ? indicatorChange : nil
        let indicatorFlag = restoring ? nil : index.story.performance?.indicator?.flag
        if !restoring, let list = next.stageCues {
            guard let table = index.story.performance, list.count <= 32,
                  list.allSatisfy({ table.cue($0) != nil }) else { throw ReaderError.outdated }
        }
        let controls=(restoring || start.recall != nil) ? nil : index.story.theme?.navigation
        var previous:Int?
        clearEntryEvents()
        indicatorChange = precedingIndicator
        let ledger = restoring || start.recall != nil || start.independent ? nil : index.recallLedger
        let pictures = restoring || start.recall != nil ? nil : index.story.theme?.controls?.pictureRegister
        next.atWait = nil
        next.ended = false
        next.unavailable = nil
        next.choiceLabels = nil
        next.stopKey = nil
        for _ in 0 ..< 32_768 {
            if var position = next.recall {
                guard let reel = index.recalls[position.id], let range = reel.range(position) else {
                    throw ReaderError.outdated
                }
                if !range.contains(next.pc) {
                    position.segment += 1
                    if let target=reel.range(position) {
                        next.recall = position
                        next.pc = target.lowerBound
                        continue
                    }
                    // Stop before any flags, menus, or lines of the main route.
                    next.ended = true
                    stageAudio = edge
                    cursor = next
                    choices = []
                    return
                }
            }
            guard index.program.indices.contains(next.pc) else { throw ReaderError.target(String(next.pc)) }
            if let controls {
                let pc=next.pc
                if controls.paragraph.contains(pc) { reached.insert(.paragraph) }
                if controls.important.contains(pc) { reached.insert(.important) }
                if controls.cancelSkip.contains(pc) { reached.insert(.cancel) }
                if let id=controls.rewind[pc], controls.exceptFrom[pc].map({previous != $0}) ?? true {
                    next.groupStart=Cursor.GroupStart(id:id,flags:next.flags)
                }
                previous=pc
            }
            if let ledger, let key=ledger.entries[next.pc], next.flags[ledger.modeFlag,default:0]==0 {
                enteredRecalls.append(key)
            }
            let op = index.program[next.pc]
            if let line = op.line {
                next.lineID = line
                if restoring { next.atWait = start.atWait }
                else if index.line(line)?.waitBefore != nil { next.atWait = true }
                stageAudio = edge
                cursor = next
                choices = []
                return
            }
            if let options = op.choices {
                let shown = Self.available(options, flags: next.flags)
                guard !shown.isEmpty else { throw ReaderError.operation(next.pc) }
                if let position = next.recall, let route = index.recalls[position.id]?.route {
                    guard let key = op.stopKey, let selected = route.choices[key],
                          shown.indices.contains(selected) else { throw ReaderError.operation(next.pc) }
                    next.pc = shown[selected].target
                    continue
                }
                next.choiceLabels = shown.map(\.label)
                next.stopKey = op.stopKey
                stageAudio = edge
                cursor = next
                choices = shown
                return
            }
            if op.end == true || op.unavailable == true {
                next.unavailable = op.unavailable == true
                next.ended = op.unavailable != true
                next.stopKey = op.stopKey
                stageAudio = edge
                cursor = next
                choices = []
                return
            }
            if let flag = op.set, let value = op.value {
                if let bank=index.story.performance, flag == bank.insertFlag, let key=bank.insertBaseFlag {
                    // The script may replace the background before the next text stop.
                    next.flags[key] = value > 0 ? next.flags[bank.firstSlot,default:0] : nil
                }
                if let pictures, flag == pictures.flag, let key = pictures.marker(value:value) {
                    enteredPictures.append(key)
                }
                if let bank = index.story.performance, flag == bank.eventFlag {
                    guard bank.cue(value) != nil, (next.stageCues?.count ?? 0) < 32 else {
                        throw ReaderError.operation(next.pc)
                    }
                    if next.stageCues == nil { next.stageCues = [] }
                    next.stageCues?.append(value)
                } else {
                    if !restoring, let bank = index.story.performance,
                       flag == bank.musicFlag || (flag == bank.effectFlag && value != 0) {
                        guard edge.writes.count < 64, bank.accepts(flag,value:value) else {
                            throw ReaderError.operation(next.pc)
                        }
                        // A preset may append another edge whose trail now
                        // points at the menu. Keep the score before that menu.
                        if edge.writes.isEmpty { edge.priorScore = start.flags[bank.musicFlag,default:0] }
                        let music = flag == bank.musicFlag
                        let op: StageSoundRoute.Action = music
                            ? (value > 0 ? .playbgm : .stopbgm) : (value > 0 ? .playse : .stopse)
                        let key = value > 0 ? (music ? bank.scores : bank.sounds)[value-1] : nil
                        edge.writes.append(.init(after:next.stageCues?.count ?? 0,signal:.init(op:op,key:key)))
                    }
                    if flag == indicatorFlag {
                        indicatorChange = .init(previous:next.flags[flag,default:0],next:value)
                    }
                    next.flags[flag] = value
                }
            } else if let flag = op.add, let value = op.value {
                let (newValue, overflow) = next.flags[flag, default: 0].addingReportingOverflow(value)
                guard !overflow else { throw ReaderError.operation(next.pc) }
                next.flags[flag] = newValue
            } else if let target = op.target {
                if (op.tests ?? []).allSatisfy({ $0.passes(next.flags) }) {
                    next.pc = target
                    continue
                }
            } else {
                throw ReaderError.operation(next.pc)
            }
            next.pc += 1
        }
        throw ReaderError.loop
    }
}

/// Slot zero is a live checkpoint. Quick save has a separate namespace and cannot occupy
/// an ordinary number. Numbered saves are retained until explicitly overwritten or deleted.
struct SaveBank: Sendable {
    static let quick = -1
    static func slotName(_ slot: Int) -> String {
        switch slot {
        case quick: return "快速档"
        case 0: return "自动进度"
        default: return "存档 \(slot)"
        }
    }
    let profile: MediaPaths
    private func key(_ id: Int) -> String { id == Self.quick ? "quick" : "slot-\(id)" }

    func occupied(_ id:Int) -> Bool {
        FileManager.default.fileExists(atPath:profile.storage.appendingPathComponent(key(id)+".json").path)
    }

    /// Only the absent live slot at the start of a session may need recovery.
    /// Verify read access first. A protected or inaccessible file is never
    /// treated as corrupt. No decoder fallback may silently replace its bytes.
    func preserveUnrecognizedLive() throws -> Bool {
        let file=profile.storage.appendingPathComponent(key(0)+".json")
        guard occupied(0) else { return false }
        let data=try Data(contentsOf:file)
        guard (try? JSONDecoder().decode(Bookmark.self,from:data)) == nil else {
            throw ReaderError.outdated
        }
        let parked=profile.storage.appendingPathComponent("recovery-"+UUID().uuidString+".json")
        try FileManager.default.moveItem(at:file,to:parked)
        return true
    }

    func read(_ id: Int) -> Bookmark? {
        guard id >= 0 || id == Self.quick else { return nil }
        return profile.read(Bookmark.self, from: key(id))
    }

    func store(_ bookmark: Bookmark, at id: Int) throws {
        guard id >= 0 || id == Self.quick else { throw ReaderError.outdated }
        try profile.write(bookmark, to: key(id))
    }

    func erase(_ id: Int) throws {
        guard id >= 0 || id == Self.quick else { throw ReaderError.outdated }
        try FileManager.default.removeItem(at: profile.storage.appendingPathComponent(key(id)+".json"))
    }

    func rename(_ id: Int, label: String) throws -> Bookmark {
        guard id > 0, var item = read(id) else { throw ReaderError.outdated }
        item.label = label.clean.map { String($0.prefix(64)) }
        try store(item, at: id)
        return item.shortRecord
    }

    /// Decode only the top-level fields required for a save card. A 120-step
    /// rollback trail is decoded only for the live slot or the selected save.
    private struct Summary: Decodable {
        let cursor: Cursor
        let timestamp: Date
        let title: String
        let preview: String
        let label: String?
        let place: String?
        let automatic: Bool?
        let checkpoint: UUID?
        let textPage: Int?
        let insertPosition: Int?
        let comment: String?
        let galleryVisit: Bool?
        var bookmark: Bookmark {
            Bookmark(cursor:cursor, trail:[], timestamp:timestamp, title:title, preview:preview,
                     label:label, place:place, automatic:automatic, checkpoint:checkpoint, textPage:textPage,
                     insertPosition:insertPosition, comment:comment, galleryVisit:galleryVisit)
        }
    }

    // The NEW badge records the last explicit manual write. On a legacy
    // profile only, recover it from timestamps. Deleting that slot must
    // never promote a different save to NEW when the reader restarts.
    static func legacyManual(_ slots: [Int:Bookmark]) -> Int? {
        slots.lazy.filter { $0.key > 0 && $0.value.automatic != true }
            .max { a,b in
                if a.value.timestamp == b.value.timestamp { return a.key < b.key }
                return a.value.timestamp < b.value.timestamp
            }?.key
    }
    func markManual(_ id: Int?) throws {
        try profile.write(id ?? 0,to:"last-manual")
    }
    private func manualBadge(in slots: [Int:Bookmark]) -> Int? {
        guard let id=profile.read(Int.self,from:"last-manual") else { return Self.legacyManual(slots) }
        guard id>0, let slot=slots[id], slot.automatic != true else { return nil }
        return id
    }

    func writeMemos(_ memos:[Int:String]) throws {
        let legal=memos.filter { (0...StageLayout.maxPage).contains($0.key) && $0.value.clean != nil }
        try profile.write(legal.mapValues { String($0.prefix(140)) },to:"page-notes")
    }

    /// One display event, written together even when a transition finishes
    /// after its checkpoint. A second visit may add a variant alone.
    struct ReadMark: Codable, Sendable, Equatable {
        let line: String?
        let variant: String?
        var valid: Bool { (line != nil || variant != nil) && line != "" && variant != "" }
    }
    static let readMarkLimit = 128
    static let readMarkFile = "read-tail"

    /// A damaged or inaccessible file is not an empty history. In particular,
    /// a failed read must not let a compaction or import truncate either set.
    private func historyFile<T:Decodable>(_ type:T.Type, _ key:String) throws -> T? {
        let file = profile.storage.appendingPathComponent(key + ".json")
        do {
            let data = try Data(contentsOf:file)
            return try JSONDecoder().decode(T.self,from:data)
        } catch let e as CocoaError where e.code == .fileReadNoSuchFile || e.code == .fileNoSuchFile {
            return nil
        }
    }

    private func readTail() throws -> [ReadMark] {
        let tail = try historyFile([ReadMark].self,Self.readMarkFile) ?? []
        guard tail.count <= Self.readMarkLimit && tail.allSatisfy(\.valid)
        else { throw ReaderError.outdated }
        return tail
    }

    /// The serial profile writer owns all calls. Each base remains in the old
    /// set format. A crash after either replace leaves the complete tail on
    /// disk until both have succeeded, so replaying the union is idempotent.
    private func compactReadTail(_ tail:[ReadMark]) throws {
        guard !tail.isEmpty else { return }
        func merge(_ name:String, _ key:KeyPath<ReadMark,String?>) throws {
            let additions = tail.compactMap { $0[keyPath:key] }
            guard !additions.isEmpty else { return }
            var base = try historyFile(Set<String>.self,name) ?? []
            let original = base.count
            base.formUnion(additions)
            if base.count != original { try profile.write(base,to:name) }
        }
        try merge("visited",\.line)
        try merge("seen-variants",\.variant)
        try FileManager.default.removeItem(at:profile.storage.appendingPathComponent(Self.readMarkFile + ".json"))
    }

    /// The pending list contains only events that have not been committed.
    /// Draining a backlog never expands the on-disk tail beyond the limit.
    func storeReadMarks(_ pending:inout [ReadMark], compact:Bool=false) throws {
        guard pending.allSatisfy(\.valid) else { throw ReaderError.outdated }
        var tail = try readTail()
        var consumed = 0
        defer { if consumed > 0 { pending.removeFirst(consumed) } }
        while true {
            if tail.count == Self.readMarkLimit {
                try compactReadTail(tail)
                tail.removeAll(keepingCapacity:true)
            }
            guard consumed < pending.count else { break }
            let count = min(Self.readMarkLimit-tail.count, pending.count-consumed)
            tail.append(contentsOf:pending[consumed..<(consumed+count)])
            try profile.write(tail,to:Self.readMarkFile)
            consumed += count
        }
        if compact { try compactReadTail(tail) }
    }

    struct Library {
        let slots: [Int:Bookmark]
        let memos: [Int:String]
        let recentManual: Int?
        let visited: Set<String>
        let variants: Set<String>
        let choices: Set<String>
        let page: Int
    }

    func library() -> Library {
        library(visited:profile.read(Set<String>.self,from:"visited") ?? [],
                variants:profile.read(Set<String>.self,from:"seen-variants") ?? [],
                choices:profile.read(Set<String>.self,from:"selections") ?? [],
                tail:(try? readTail()) ?? [])
    }

    func transferLibrary() throws -> Library {
        try library(visited:historyFile(Set<String>.self,"visited") ?? [],
                    variants:historyFile(Set<String>.self,"seen-variants") ?? [],
                    choices:historyFile(Set<String>.self,"selections") ?? [],
                    tail:readTail())
    }

    private func library(visited:Set<String>, variants:Set<String>, choices:Set<String>, tail:[ReadMark]) -> Library {
        let records=summaries()
        return Library(slots:records,
                memos:(profile.read([Int:String].self, from:"page-notes") ?? [:])
                    .filter { (0...StageLayout.maxPage).contains($0.key) },
                recentManual:manualBadge(in:records),
                visited:visited.union(tail.compactMap(\.line)),
                variants:variants.union(tail.compactMap(\.variant)),
                choices:choices,
                page:(profile.read(Int.self, from:"file-page") ?? 0).clamped(to:0...StageLayout.maxPage))
    }

    // Never reserve an entire chapter history in RAM for every slot. Only the opened
    // bookmark needs its rollback trail. Keep the directory itself authoritative.
    func summaries() -> [Int: Bookmark] {
        var slots: [Int: Bookmark] = [:]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: profile.storage.path)) ?? []
        for name in names where name.hasPrefix("slot-") && name.hasSuffix(".json") {
            guard let i = Int(name.dropFirst(5).dropLast(5)), i >= 0, name == key(i)+".json" else { continue }
            if i == 0 { slots[i] = read(i) }
            else { slots[i] = profile.read(Summary.self,from:key(i))?.bookmark }
        }
        slots[Self.quick] = profile.read(Summary.self,from:key(Self.quick))?.bookmark
        return slots
    }

    /// Archive before offering the launch choice. Reopening the choice or relaunching
    /// without reading farther cannot create several copies of one checkpoint.
    func archiveLatest(_ slots: inout [Int: Bookmark]) throws -> Int? {
        guard var live = slots[0] else { return nil }
        if let old = slots.first(where: { n, item in
            guard n > 0 && item.automatic == true else { return false }
            if let id = live.checkpoint {
                guard item.checkpoint==id else { return false }
            } else if item.timestamp != live.timestamp || item.cursor != live.cursor { return false }
            // A valid card summary does not guarantee that rollback data can
            // be loaded. Check only candidates for this specific checkpoint.
            guard let stored=read(n), stored.automatic==true, stored.cursor==live.cursor,
                  stored.trail==live.trail, stored.checkpoint==live.checkpoint,
                  stored.textPage==live.textPage, stored.insertPosition==live.insertPosition,
                  stored.galleryVisit==live.galleryVisit, stored.sceneStart==live.sceneStart,
                  stored.priorStarts==live.priorStarts else { return false }
            return true
        }) { return old.key }
        let next=try newSlot(in:slots)
        live.automatic = true
        try store(live, at: next)
        slots[next] = live.shortRecord
        return next
    }

    func newSlot(in slots:[Int:Bookmark]) throws -> Int {
        let high = max(0, slots.keys.max() ?? 0)
        let ceiling = StageLayout.maxPage * StageLayout.perPage + StageLayout.perPage
        var next = high < ceiling ? high + 1 : 1
        // An unreadable old slot is also occupied.
        while slots[next] != nil ||
              FileManager.default.fileExists(atPath: profile.storage.appendingPathComponent(key(next)+".json").path) {
            guard next < ceiling else { throw ReaderError.outdated }
            next += 1
        }
        return next
    }
}
