import SwiftUI
import AVFoundation
import UIKit

enum Pace { case manual, automatic, skip }
enum SkipSource {
    case button, longPress, control, singleStep
    var held: Bool { self == .longPress || self == .control }
}

/// One journal per loaded profile. The serial checkpoint queue owns the
/// pending writes even while a previous error is returning to the main actor.
private final class ProgressJournal: @unchecked Sendable {
    let profile: MediaPaths
    private let queue: DispatchQueue
    private var pending = [SaveBank.ReadMark]()
    private var readFailed = false
    private var choices: Set<String>?

    /// Only ordinary, not-yet-started writes can be superseded. The final
    /// ticket stays at its original queue position, after its own read marks.
    /// Removing a payload releases its rollback trail before the queue drains.
    private final class Ticket: @unchecked Sendable {
        var value: Bookmark?
        init(_ value: Bookmark) { self.value = value }
    }
    private let ticketLock = NSLock()
    // The first ticket is reserved until consumed. Preserve at most one
    // following ordinary ticket for the same target. A continuously busy
    // reader can never keep cancelling the one about to start forever.
    private var leading: [Int:Ticket] = [:]
    private var waiting: [Int:Ticket] = [:]

    // Writer queue only. Keep just the newest failed snapshot per destination.
    private var failedWrites: [Int:Bookmark] = [:]
    private var liveStamp: (id:UUID, time:Date)?

    private func commit(_ record: Bookmark, to id:Int) throws {
        let bank=SaveBank(profile:profile)
        if id==0, let stamp=liveStamp, record.checkpoint==stamp.id, record.timestamp==stamp.time,
           failedWrites[id]==nil, bank.occupied(id) { return }
        do {
            try bank.store(record, at:id)
            failedWrites[id]=nil
            if id==0 { liveStamp=record.checkpoint.map { ($0,record.timestamp) } }
        } catch {
            failedWrites[id]=record
            throw error
        }
    }

    /// A manual action must not race the last queued replay write. Failed
    /// checkpoints are abandoned only after the replacement succeeds.
    func replaceManual(_ record:Bookmark, at slot:Int, known:Bool) throws {
        try queue.sync {
            let bank=SaveBank(profile:profile)
            if bank.occupied(slot) && (!known || bank.read(slot)==nil) { throw ReaderError.outdated }
            try bank.store(record,at:slot)
            failedWrites[slot]=nil
        }
    }

    /// A replay card's summary becomes visible before its write completes.
    /// Never load a stale, older page behind that summary.
    func readSlot(_ slot:Int) -> Bookmark? {
        queue.sync { failedWrites[slot] ?? SaveBank(profile:profile).read(slot) }
    }

    /// An on-screen directory route can end at the title with no ReaderCore.
    /// This replacement supersedes its earlier checkpoint even on failure.
    func restoreLive(_ record:Bookmark) throws {
        try queue.sync { try commit(record,to:0) }
    }

    func renameSlot(_ slot:Int, to label:String) throws -> Bookmark {
        try queue.sync {
            if let pending=failedWrites[slot] { try commit(pending,to:slot) }
            return try SaveBank(profile:profile).rename(slot,label:label)
        }
    }

    func eraseSlot(_ slot:Int) throws {
        try queue.sync {
            let bank=SaveBank(profile:profile)
            if failedWrites[slot]==nil || bank.occupied(slot) { try bank.erase(slot) }
            failedWrites[slot]=nil
            if slot==0 { liveStamp=nil }
        }
    }


    init(profile: MediaPaths, queue: DispatchQueue) {
        self.profile = profile
        self.queue = queue
    }

    /// Gallery changes can be made before opening a save. They share the
    /// checkpoint queue and never write or replace any game checkpoint.
    func storeSelections(_ values: Set<String>, onError: @escaping @MainActor @Sendable () -> Void) {
        queue.async { [self] in
            // Newer snapshots replace earlier errors, including an explicit
            // reset. Never union them with the append-only read history.
            self.choices = values
            do { try persistSelections() }
            catch { Task { @MainActor in onError() } }
        }
    }

    private func persistSelections() throws {
        guard let value=choices else { return }
        try profile.write(value,to:"selections")
        choices=nil
    }

    private func persistReads(compact:Bool=false) throws {
        guard compact || readFailed || !pending.isEmpty else { return }
        do {
            try SaveBank(profile:profile).storeReadMarks(&pending,compact:compact)
            readFailed=false
        } catch {
            readFailed=true
            throw error
        }
    }

    func displayed(_ mark:SaveBank.ReadMark, onError:@escaping @MainActor @Sendable () -> Void) {
        queue.async { [self] in
            pending.append(mark)
            let notified=readFailed
            do { try persistReads() }
            catch { if !notified { Task { @MainActor in onError() } } }
        }
    }

    /// Normal reading never blocks the main actor. At a profile boundary we
    /// must not abandon uncommitted marks or switch queues under a retry.
    func synchronizeReads() throws {
        try queue.sync {
            var failure:Error?
            for slot in failedWrites.keys.sorted() {
                guard let record=failedWrites[slot] else { continue }
                do { try commit(record,to:slot) } catch { failure=error }
            }
            do { try persistSelections() } catch { failure=error }
            do { try persistReads(compact:true) } catch { failure=error }
            if let failure { throw failure }
        }
    }

    func submit(_ record: Bookmark, destination:Int=0, choices: Set<String>?, force:Bool,
                onError: @escaping @MainActor @Sendable () -> Void) {
        let ticket=Ticket(record)
        ticketLock.lock()
        // Explicit writes and selection witnesses cannot be invalidated.
        // A newer write for the same target replaces a stale ordinary one.
        waiting.removeValue(forKey:destination)?.value=nil
        if force || choices != nil {
            leading.removeValue(forKey:destination)?.value=nil
        } else if leading[destination]==nil {
            leading[destination]=ticket
        } else {
            waiting[destination]=ticket
        }
        ticketLock.unlock()
        queue.async { [self] in
            ticketLock.lock()
            if leading[destination] === ticket {
                leading[destination]=waiting.removeValue(forKey:destination)
            }
            let value=ticket.value
            ticket.value=nil
            ticketLock.unlock()
            guard let value else { return }
            if let choices { self.choices = choices }
            var failed=false
            do { try commit(value,to:destination) } catch { failed=true }
            do { try persistSelections() } catch { failed=true }
            if !pending.isEmpty || (force && readFailed) {
                let notified=readFailed
                do { try persistReads() } catch { if !notified { failed=true } }
            }
            if failed { Task { @MainActor in onError() } }
        }
    }
}

@MainActor
final class Shelf: ObservableObject {
    @Published private(set) var index: StoryIndex?
    @Published private(set) var engine: ReaderCore?
    @Published private(set) var paths: MediaPaths?
    @Published private(set) var slots: [Int: Bookmark] = [:]
    @Published private(set) var recentManual: Int?
    @Published private(set) var visited: Set<String> = []
    @Published private(set) var prefs = Preferences() {
        didSet {
            audio.volumes(prefs)
            let features = readerFeatures
            let retime = oldValue.speed != prefs.speed || oldValue.typeDelay != prefs.typeDelay ||
                oldValue.textSpeed(for:features) != prefs.textSpeed(for:features)
            let motionChanged = oldValue.reducedMotion != prefs.reducedMotion
            if retime || motionChanged {
                if retime { pageTimings = [] }
                revealPart = nil
                revealUntil = 0
            }
            if pace == .automatic, retime || motionChanged ||
                oldValue.autoWait(for:features) != prefs.autoWait(for:features) {
                schedule()
            }
            if let encoded = try? JSONEncoder().encode(prefs) {
                UserDefaults.standard.set(encoded, forKey: prefsKey)
                if prefs != oldValue { publishSettings() }
            }
        }
    }

    @Published private var panels = ReaderPanels()
    private var captionOnReturn: (page:UUID,id:String)?
    private var carriedPlace: String?
    @Published private(set) var captionRevision=0
    // Snapshot at presentation, before persisting the visit. Relayout of
    // the same sentence must never turn a first reading into a repeat.
    @Published private(set) var captionWasRead=false
    private var settingsOnEntry: Preferences?
    var canRevertSettings: Bool { settingsOnEntry.map { $0 != prefs } ?? false }
    var panel: ReaderPanel? { panels.current }
    var menuInPath: Bool { panels.containsMenu }
    @Published var hidden = false
    @Published private(set) var dialogueHidden = false
    @Published var selectFile = false
    @Published var alert: String?
    @Published private(set) var note: String?
    @Published private(set) var pace: Pace = .manual
    @Published private(set) var historyScroll = 0
    private(set) var historySingleStep=false
    private var keySkip=KeyboardSkip()
    @Published private(set) var choiceFocus: Int?
    private var choiceByHover = false
    var keyboardChoice:Int? { choiceByHover ? nil : choiceFocus }
    private var skipSource = SkipSource.button
    // Only a visible, still-current choice can consume this transient intent.
    private var pendingPace: (page:UUID, mode:Pace)?
    // A pending nil key is a scripted stop. No pending command means leave
    // the mixer alone. While skipping, only the last visible cue matters.
    private struct SkippedScore { let key: String? }
    private var skippedScore: SkippedScore?
    private var workspacePaused = false
    @Published private(set) var sampleAuditionActive = false
    var canStopAudition: Bool { sampleAuditionActive || soundingID != nil || previewing }
    @Published private(set) var loading = true
    @Published private(set) var loadingMessage: String?
    @Published private(set) var progress: ImportProgress?
    @Published private(set) var playback: AudioRack.Playback?
    @Published private(set) var spokenID: String?
    @Published private(set) var soundingID: String?
    var textConcealed: Bool {
        dialogueHidden || entrance != nil || authoredInsert != nil || engine?.atWait == true ||
            (prefs.hideDuringSpeech && soundingID != nil && soundingID == line?.id)
    }
    #if targetEnvironment(simulator)
    @Published private(set) var proofLog = ""
    @Published var counterVisible: Bool?
    @Published var lastExportCheck = ""
    private var meteredEvents = 0
    @Published private(set) var latestMeteredEvent = ""
    #endif
    var exportCheck: String {
        #if targetEnvironment(simulator)
        if let visible = counterVisible {
            return (visible ? "HUD-on " : "HUD-off ") + lastExportCheck
        }
        #endif
        return ""
    }
    var rateDescription: String {
        #if targetEnvironment(simulator)
        if !proofLog.isEmpty { return prefs.rateLabel+" "+proofLog }
        #endif
        return prefs.rateLabel
    }
    var historyFeedback: String {
        if previewing {
            if soundingID != nil {
                return "正在播放 · " + (playbackNote ?? "配音")
            }
            if playback == nil { return playbackNote ?? "准备播放…" }
            return "播放完毕 · 点击可重播"
        }
        return "点击有声台词或重播按钮试听"
    }
    var historyValue: String {
        #if targetEnvironment(simulator)
        if !latestMeteredEvent.isEmpty { return latestMeteredEvent }
        #endif
        return ""
    }
    func cycleSpeed() { prefs.cycleSpeed() }
    func changeRate(_ value: Double) { prefs.speed=value.clamped(to:0.5...2) }
    @Published private(set) var playbackNote: String?
    @Published private(set) var page = UUID()
    @Published private(set) var previewing = false
    @Published private(set) var classic: ClassicSkin?
    @Published var classicWrite = false
    @Published var filePage = 0
    @Published private(set) var fileMemos:[Int:String] = [:]
    var pageMemo:String { fileMemos[filePage] ?? "" }
    /// A transport stop ends playback, while the highlighted row remains selected.
    @Published private(set) var selectedTrack: Int? = 0
    @Published private(set) var musicIndex: Int?
    @Published private(set) var musicPaused = false
    static let quickSlot = SaveBank.quick
    @Published var resumePrompt = false
    @Published private(set) var launchSelector: ControlAtlas.LaunchChoice?
    @Published private(set) var insertStep: Int?
    private var insertTask: Task<Void,Never>?
    @Published private(set) var authoredInsert: InsertPlayback?
    struct Entrance {
        var sequence: StageSequence
        var started: TimeInterval
        let previous: FrameSpec?
        var change: StageSequence.Change?
        var stopMS: Int?
        var pausedAt: TimeInterval?
        var elapsed: Int {
            max(0,Int(((pausedAt ?? ProcessInfo.processInfo.systemUptime) - started) * 1000))
        }
        mutating func pause(at now:TimeInterval) {
            if pausedAt == nil { pausedAt = now }
        }
        mutating func resume(at now:TimeInterval) {
            if let pausedAt { started += max(0,now - pausedAt) }
            pausedAt = nil
        }
        var visibleOverride: FrameSpec? {
            if let change { return change.picture }
            return previous
        }
        var remainingFade: Int { change?.remainingFade(at:elapsed) ?? 0 }
        func sample() -> StageSequence.Sample {
            sequence.sample(milliseconds:elapsed)
        }
    }
    @Published private(set) var entrance: Entrance?
    private var entranceTask: Task<Void,Never>?
    private var stageSound: StageSoundCursor?
    private(set) var indicatorFade: StageIndicator.Fade?
    /// Register-driven scores persist until a command changes them. Do not
    /// enqueue another file lookup (or cancel a pending start) on every line.
    private var needsStageScore = true
    private var lastPulse = -Double.infinity
    var activeFrame: FrameSpec {
        if let clip=authoredInsert {
            if clip.plan.sourceTimed == true && line?.insert == nil { return clip.base }
            return clip.frame
        }
        if let picture = entrance?.visibleOverride { return picture }
        if let end = engine?.closingCommand, end.kind == .blackout { return FrameSpec(opaque:end.color ?? 0) }
        return FrameSpec(line, flags:engine?.cursor.flags ?? [:], step:insertStep)
    }
    @Published var subpage = 0
    @Published var exporting = false
    @Published private(set) var seenVariants: Set<String> = []
    @Published private(set) var choiceHistory: Set<String> = []
    var controlFlags: Set<Int> {
        Set((index?.story.theme?.controls?.unlocks ?? []).compactMap {
            choiceHistory.contains($0.marker) ? $0.flag : nil
        })
    }
    @Published private(set) var readingMemory = false
    private struct CreditContinuation {
        let origin: Cursor
        let destination: ReaderCore
        let selected: [String]
    }
    private var creditContinuation: CreditContinuation?
    var storyCredits: Bool { creditContinuation != nil && panel == .credits }
    private var openingPending = false
    @Published var recallGroup: String?
    private(set) var recallFocus: String?
    // A route temporarily destroys the entire directory view. SceneStorage
    // can coalesce writes when that happens in the button event itself.
    // Keep a synchronous, per-window copy for the live return as well.
    var directoryReturn: String?
    private struct RecallReturn {
        let panels: ReaderPanels
        let reader: ReaderCore?
        let live: Bookmark?
        let chapterJump: Bool
    }
    private var recallReturn: RecallReturn?
    private var recallSlot: Int?
    private var acceptsPictureGrant = false
    private var selectionsDirty = false
    @Published private(set) var revealNow = false
    private var revealUntil = 0.0
    private var revealPart: Int?
    private var activeReveal: (id:UUID, token:UUID, part:Int)?
    private var waitingForCaption:Bool {
        activeReveal?.token == page && activeReveal?.part == subpage
    }
    /// Keep automatic advance behind the last drawing update even if the
    /// main actor was busy when the nominal deadline expired.
    func beginReveal(_ duration:Double, token:UUID, part:Int) -> UUID? {
        guard page == token, subpage == part else { return nil }
        let id = UUID()
        activeReveal = (id,token,part)
        setRevealDeadline(duration,token:token,part:part)
        return id
    }
    func finishReveal(_ id:UUID, completed:Bool) {
        guard let active = activeReveal, active.id == id else { return }
        activeReveal = nil
        guard page == active.token, subpage == active.part else { return }
        if completed && readerFeatures.messageStyle != nil {
            let wait = prefs.thirdAutoWait / (1000 * prefs.playbackRate)
            if wait < 1.0/60 {
                let now = ProcessInfo.processInfo.systemUptime
                revealUntil = max(revealUntil,now + 1.0/60 - wait)
            }
        }
        if pace == .automatic { schedule() }
    }
    func setRevealDeadline(_ duration:Double, token:UUID, part:Int) {
        guard page == token, subpage == part else { return }
        revealPart = part
        revealUntil = ProcessInfo.processInfo.systemUptime + max(0,duration)
        if pace == .automatic { schedule() }
    }
    var readerFeatures: ReaderFeatures { index?.readerFeatures ?? ReaderFeatures() }
    var independentConfirmations: Bool { readerFeatures.independentConfirmations != nil }
    var fadesEnabled: Bool { prefs.option(.fades,for:readerFeatures) }
    func readerBinding(_ option: ReaderFeatures.Option) -> Binding<Bool> {
        Binding(get:{ self.prefs.option(option,for:self.readerFeatures) },
                set:{ enabled in
                    self.prefs.setOption(option,enabled,for:self.readerFeatures)
                    if option == .animations { self.applyStorySettings() }
                })
    }
    func confirmBinding(_ key:ConfirmationKind, quick: Bool = false) -> Binding<Bool> {
        Binding(get:{ self.prefs.confirm(key,quick:quick) },set:{ value in
            if quick {
                if self.independentConfirmations { self.prefs.setQuickConfirm(key,value) }
            } else {
                self.prefs.setConfirm(key,value,independent:self.independentConfirmations)
            }
        })
    }
    func setAllConfirmations(_ value:Bool) {
        var options=prefs
        options.setAllConfirmations(value,independent:independentConfirmations,
                                    chapters:index?.story.theme?.usesChapterNavigation == true)
        prefs=options
    }
    func setChoice(_ name:String,_ offset:Int) { prefs.choose(name,offset) }
    func navigate(_ kind:ConfirmationKind) {
        guard var next=engine, next.permitsNavigation(kind) else { return }
        let origin=next.cursor
        do {
            let passage=try next.navigate(kind,preferences:prefs)
            let markers = readingMemory ? [] : Array(passage.unlocks)
            if passage.credits {
                panels.dismiss()
                hidden=false
                dialogueHidden=false
                stageCredits(from:origin,destination:next,selected:markers)
                return
            }
            engine=next
            // resolve() resets these events for every intermediate stop.
            // Only the actual landing can add a gallery or replay mark.
            if kind != .rewind, !next.finished, !next.awaitingChoice, !next.atWait {
                collectEnteredPictures()
            }
            if !markers.isEmpty { choiceHistory.formUnion(markers); selectionsDirty=true }
            if engine?.finished == true && engine?.cursor.recall != nil { finishRecall(); return }
            openPage(grantPicture:kind != .rewind)
        } catch { report(error) }
    }
    func endSession(_ kind:ConfirmationKind) {
        if kind == .memory && engine?.cursor.recall != nil { finishRecall(); return }
        returnHome()
        if kind == .exit { audio.stopAll() }
        if kind == .memory { show(.library) }
    }
    private(set) var pageCount = 1
    private var pageTimings: [CaptionTiming] = []
    private var pageLengths: [Int] = [] {
        didSet { if pageLengths.isEmpty { pageTimings = [] } }
    }
    private var seekLastPage = false
    var canGoBack: Bool { subpage > 0 || engine?.trail.isEmpty == false }
    private var checkpoint = UUID()
    private var archivedLive = false
    var canvas: CanvasSpec { index?.story.stageSize ?? .standard }
    var latestPage: Int { max(0, ((slots.keys.max() ?? 1) - 1) / StageLayout.perPage) }
    var pageNumbers: [Int] {
        let occupied = slots.keys.filter { $0 > 0 }.map { ($0 - 1) / StageLayout.perPage }
        let next = min(StageLayout.maxPage, latestPage + 1)
        return Set(occupied + Array(fileMemos.keys) + [0, filePage, latestPage, next]).sorted()
    }

    func toggleTextLayout() { setTextLayout(margin: !prefs.marginText) }
    func keyDown(_ key:ReaderKey) -> Bool {
        guard engine != nil, foreground, !interrupted, !loading, !selectFile, alert == nil,
              progress == nil, !storyCredits, !resumePrompt else { return false }
        if panel == nil, !hidden, stopped, let engine, engine.awaitingChoice, !engine.choices.isEmpty {
            switch key {
            case .enter:
                // No focus means no decision. Never select the default by accident.
                if let row=choiceFocus, engine.choices.indices.contains(row) { advance(row) }
                return true
            case .up,.down,.left,.right:
                let forward = key == .down || key == .right
                let total=engine.choices.count
                let from=choiceFocus ?? (forward ? -1 : total)
                choiceByHover=false
                choiceFocus=(from + total + (forward ? 1 : -1)) % total
                return true
            default: break
            }
        }
        guard let action=key.action(panel:panel,hidden:hidden,stopped:stopped,skipping:pace == .skip)
        else { return false }
        switch action {
        case .advance:
            if pace == .automatic && !hidden && authoredInsert == nil && entrance == nil {
                pauseReading()
            } else { advance() }
        case .auto: toggleAutomatic()
        case .oneStop,.heldSkip:
            beginSkip(source:action == .heldSkip ? .control : .singleStep)
            if pace == .skip { keySkip.begin(continuous:action == .heldSkip) }
        case .history: show(.history)
        case .hide:
            if readerFeatures.messageWindowKeys == true { toggleDialogue() }
            else { toggleHidden() }
        case .endSkip: endSkip()
        case .close: closePanel()
        case .scroll(let direction):
            historySingleStep=false
            historyScroll &+= direction
        case .line(let direction):
            historySingleStep=true
            historyScroll &+= direction
        }
        return true
    }
    func pointToChoice(_ row:Int, active:Bool, page token:UUID) {
        guard token == page else { return }
        if !active {
            if choiceByHover && choiceFocus==row { clearChoiceFocus() }
            return
        }
        guard foreground, !interrupted, !loading, !selectFile, alert == nil, progress == nil,
              !storyCredits, !resumePrompt, panel == nil, !hidden, stopped,
              let engine, engine.awaitingChoice, engine.choices.indices.contains(row) else { return }
        choiceByHover=true
        choiceFocus=row
    }
    private func clearChoiceFocus() {
        choiceByHover=false
        if choiceFocus != nil { choiceFocus=nil }
    }
    func releaseKeyboardSkip() {
        if skipSource == .control && readerFeatures.forceSkipUnread == true {
            if foreground && !interrupted && panel == nil { endSkip() } else { stopPace() }
        } else { keySkip.release() }
    }
    func restorePlate() { prefs.restorePlate(for:readerFeatures) }

    func setTextLayout(margin: Bool) {
        stopPace()
        dialogueHidden = false
        guard prefs.marginText != margin else { return }
        prefs.useMarginText = margin
        subpage = 0
        pageCount = 1
        pageLengths = []
        if engine != nil { updateCheckpoint() }
    }

    func toggleDialogue() {
        guard !stopped else { return }
        stopPace()
        dialogueHidden.toggle()
    }

    func trackTextPages(_ lengths: [Int], for token: UUID, timings:[CaptionTiming] = []) {
        guard page == token else { return }
        let measured = timings.map(\.count) == lengths ? timings : []
        let changed = pageLengths != lengths || pageTimings != measured
        pageTimings = measured
        pageLengths = lengths
        pageCount = max(1,lengths.count)
        let previous = subpage
        if seekLastPage {
            seekLastPage = false
            subpage = pageCount - 1
        } else if subpage >= pageCount { subpage = pageCount - 1 }
        // A font or language change may remove the visible text page. Give
        // the clamped page its own checkpoint before background autosave.
        if subpage != previous { updateCheckpoint() }
        if changed && pace == .automatic { schedule() }
    }

    func browseText(_ delta: Int) {
        guard canRead else { return }
        stopPace()
        if (0..<pageCount).contains(subpage + delta) {
            subpage += delta
            revealNow = true
            updateCheckpoint()
        } else if pageCount == 1 { show(.history) }
    }

    private func updateCheckpoint() {
        checkpoint = UUID()
        archivedLive = false
        saveAutomatic(force: false)
    }

    func takeSnapshot() -> Bookmark? {
        guard var item = engine?.snapshot() else { return nil }
        item.checkpoint = checkpoint
        item.galleryVisit = readingMemory ? true : nil
        item.textPage = subpage
        if let clip=authoredInsert, clip.plan.sourceTimed != true || line?.insert != nil {
            item.insertPosition=clip.savePosition
            item.preview=clip.origin.flatMap { index?.line($0.lineID)?.primary(in:prefs.subtitles) } ?? ""
        }
        if item.place?.clean == nil {
            item.place = carriedPlace
            if item.place==nil, let trail=engine?.trail {
                let current=index?.scene(item.cursor.lineID)?.id
                for past in trail.reversed() {
                    guard let id=past.lineID else { continue }
                    if let current, index?.scene(id)?.id != current { break }
                    if let place=index?.line(id)?.place?.clean { item.place=place; break }
                }
            }
        }
        return item
    }


    let isDemo = ProcessInfo.processInfo.arguments.contains("-UITestDemo")
        || ProcessInfo.processInfo.arguments.contains("-UITestDemoHome")
        || ProcessInfo.processInfo.arguments.contains("-ClassicDemo")
    private var prefsKey: String {
        #if targetEnvironment(simulator)
        if let profile = InterfaceDemo.simulatorPaths {
            return "fairies.check." + profile.storage.deletingLastPathComponent().lastPathComponent
        }
        #endif
        return isDemo ? "fairies.demo" : "fairies.preferences.\(index?.story.projectID ?? "global")"
    }
    private var settingsFile: SettingsFile?
    private var readingFile = false
    private var expectSaveFile = false
    @Published private(set) var transferring = false
    @Published private(set) var fileReport: String?

    private func publishSettings() {
        guard !isDemo, !readingFile, let file = settingsFile else { return }
        file.submit(prefs) { [weak self, weak file] detail in
            Task { @MainActor [weak self, weak file] in
                guard let self, let file, self.settingsFile === file else { return }
                self.showNote(detail)
            }
        }
    }

    func readSettings(explicit: Bool = true) {
        guard let file = settingsFile, !loading, progress == nil else { return }
        let current = prefs
        Task {
            do {
                let updated = try await file.open(current)
                guard settingsFile === file, prefs == current else { return }
                if updated != current {
                    readingFile = true
                    prefs = updated
                    readingFile = false
                    if current.marginText != updated.marginText || current.textSize != updated.textSize ||
                       current.font != updated.font || current.installedFont != updated.installedFont ||
                       current.bold != updated.bold || current.subtitles != updated.subtitles {
                        subpage = 0
                        pageCount = 1
                        pageLengths = []
                    }
                    applyStorySettings()
                    showNote("已读取「文件」中的设置")
                } else if explicit { showNote("设置已是最新版本") }
            } catch {
                guard settingsFile === file else { return }
                if explicit { alert = error.localizedDescription }
                else { showNote("设置.json 未生效，请检查文件") }
            }
        }
    }

    func requestSaveImport() {
        guard progress == nil, !isDemo else { return }
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-FilesProof"), let paths = InterfaceDemo.simulatorPaths, let index {
            do {
                let docs = try ProfileDocuments(paths: paths, project: index.story.projectID)
                let files = try FileManager.default.contentsOfDirectory(at: docs.exports, includingPropertiesForKeys: nil)
                if let archive = files.first(where: { $0.pathExtension == "vnsave" }) {
                    transferSaves(source: archive)
                } else { alert = "备份文件未生成" }
            } catch { alert = error.localizedDescription }
            return
        }
        #endif
        expectSaveFile = true
        selectFile = true
    }

    func receiveFile(_ url: URL) {
        if expectSaveFile { transferSaves(source: url) }
        else { importPack(url) }
        expectSaveFile = false
    }

    /// Only the management screen starts a transfer. It is outside live
    /// playback. Leave the active checkpoint and current page untouched.
    func transferSaves(source: URL? = nil) {
        guard progress == nil, !isDemo, let paths, let index else { return }
        stopPace()
        saveAutomatic(force: true)
        guard synchronizeReadHistory() else { return }
        fileReport = nil
        transferring = true
        progress = ImportProgress(fraction: 0, message: source == nil ? "写入「文件」" : "检查作品和存档")
        Task {
            defer { progress = nil; transferring = false }
            do {
                let result = try await withCheckedThrowingContinuation {
                    (continuation: CheckedContinuation<(String, SaveBank.Library?), Error>) in
                    writer.async {
                        do {
                            let transfer = try SaveTransfer(paths: paths, index: index)
                            if let source {
                                let scoped = source.startAccessingSecurityScopedResource()
                                defer { if scoped { source.stopAccessingSecurityScopedResource() } }
                                let count = try transfer.restore(from: source)
                                let library = transfer.bank.library()
                                continuation.resume(returning: ("已新增 \(count) 个存档", library))
                            } else {
                                let saved = try transfer.export()
                                continuation.resume(returning: ("已导出至游戏数据／\(transfer.docs.project)／存档／\(saved.lastPathComponent)", nil))
                            }
                        } catch { continuation.resume(throwing: error) }
                    }
                }
                if let history = result.1 {
                    slots = history.slots
                    recentManual = history.recentManual
                    fileMemos = history.memos
                    visited.formUnion(history.visited)
                    seenVariants.formUnion(history.variants)
                    choiceHistory.formUnion(history.choices)
                    filePage = latestPage
                }
                fileReport = result.0
                showNote(source == nil ? "存档已导出" : result.0)
            } catch { alert = error.localizedDescription }
        }
    }

    private var journal: ProgressJournal?
    private var profile: MediaPaths? { journal?.profile }
    private let audio = AudioRack()
    let sceneFilmClock = SceneFilmClock()
    var sceneFilmVisible: Bool { entrance?.visibleOverride == nil && pace != .skip && activeFrame.screenColor == nil }
    var sceneFilm: String? {
        guard let engine, !engine.finished, let table = engine.index.story.performance else { return nil }
        return table.movie(engine.cursor.flags)
    }
    var sceneFilmOverlay: FrameSpec {
        guard let engine, let table = engine.index.story.performance else { return FrameSpec(base:nil,art:[]) }
        let source = activeFrame
        // An animation replaces only the backdrop. Timed inserts and the
        // original screen's other planes remain in front of the movie.
        let base = table.baseCount(engine.cursor.flags)
        return FrameSpec(base:nil,art:Array(source.layers.dropFirst(base)))
    }
    var speechWindow: VoiceWindow { audio.speechWindow }
    private let writer = DispatchQueue(label: "reader.checkpoint", qos: .utility)
    private var autoTask: Task<Void, Never>?
    private var noteTask: Task<Void, Never>?
    private var importTask: Task<(MediaPaths, StoryIndex), Error>?
    private var importTicket: UUID?
    private var started = false
    private var interrupted = false
    @Published private(set) var foreground = true
    var acceptsGamepadInput: Bool {
        foreground && !interrupted && !loading && !selectFile && !transferring && alert == nil &&
            progress == nil && !storyCredits && !resumePrompt
    }
    @Published private(set) var renderer = RendererOptions()
    @Published private(set) var constrained = false

    func updatePerformance() {
        let process = ProcessInfo.processInfo
        let limited = process.isLowPowerModeEnabled || process.thermalState == .serious ||
                      process.thermalState == .critical
        if constrained != limited {
            constrained = limited
            if limited { releaseSpareAudio() }
            else { prepareSpeech() }
        }
    }

    func refreshRenderer() {
        let next = RendererOptions()
        if next != renderer { renderer = next }
        updatePerformance()
    }


    var line: Dialogue? { engine?.current }
    var scene: SceneBook? { engine?.scene }
    var stopped: Bool { entrance == nil && (engine?.finished == true || engine?.awaitingChoice == true) }
    var canRead: Bool { engine != nil && !stopped && panel == nil && !hidden }
    var currentVoice: VoiceLanguage { prefs.language(for: line?.audioIdentity ?? "") }

    func resetPreferences() {
        replacePreferences(with: Preferences.defaults(for:index?.story.theme?.mix,features:readerFeatures).configured(for:readerFeatures))
    }

    func revertSettings() {
        guard panel == .settings || panel == .speakers, let settingsOnEntry else { return }
        replacePreferences(with: settingsOnEntry)
    }

    // One assignment keeps the Files document and mixer in sync, including nested
    // dictionaries. Returning to another tab does not change the entry snapshot.
    private func replacePreferences(with next: Preferences) {
        stopAudition()
        guard next != prefs else { return }
        let reshape = next.marginText != prefs.marginText || next.subtitles != prefs.subtitles ||
            next.textSize != prefs.textSize || next.font != prefs.font ||
            next.installedFont != prefs.installedFont || next.bold != prefs.bold
        if reshape {
            subpage = 0
            pageCount = 1
            pageLengths = []
        }
        prefs = next
        applyStorySettings()
    }

    func selectTextSpeed(_ level:Int) {
        guard readerFeatures.messageStyle != nil else { return }
        prefs.selectTextSpeed(level)
    }
    func bind<Value>(_ key: WritableKeyPath<Preferences, Value>) -> Binding<Value> {
        Binding(get: { self.prefs[keyPath: key] }, set: { self.prefs[keyPath: key] = $0 })
    }

    func speakerBinding(_ speaker: String) -> Binding<VoiceLanguage?> {
        Binding(get: { self.prefs.perSpeaker[speaker] }, set: { self.prefs.perSpeaker[speaker] = $0 })
    }

    func gainBinding(_ name: String) -> Binding<Double> {
        Binding(get: { self.prefs.gain(for:name) }, set: { self.prefs.setGain($0,speaker:name) })
    }

    func pitchBinding(_ speaker: String, language: VoiceLanguage) -> Binding<Double> {
        Binding(get: { self.prefs.pitch(for: speaker, language: language) }, set: {
            self.prefs.setPitch($0, speaker: speaker, language: language)
        })
    }

    func flagBinding(_ setting: ScriptSetting) -> Binding<Bool> {
        Binding(get: { self.prefs.toggles[setting.flag] ?? setting.enabled },
                set: {
                    self.prefs.toggles[setting.flag] = $0
                    if self.index?.story.toggles?.contains(where:{ $0.flag == setting.flag }) == true {
                        self.applyStorySettings()
                    }
                })
    }

    func setGalleryUnlocked(_ enabled: Bool) {
        guard let controls=index?.story.theme?.controls else { return }
        var marks=index?.recallLedger?.markers ?? []
        if let register=controls.pictureRegister {
            marks.formUnion(register.markers)
        } else if controls.pictureMarks?.isEmpty == false {
            for group in controls.pictures ?? [] {
                for card in group.progress ?? [] {
                    for part in card.groups { marks.insert(part.marker) }
                }
            }
            // A reset is authoritative. Never infer the cleared grants from
            // legacy visited IDs when the same profile is next opened.
            choiceHistory.insert(GalleryLedger.migrated)
        }
        guard !marks.isEmpty else { return }
        acceptsPictureGrant=false
        if enabled { choiceHistory.formUnion(marks) }
        else { choiceHistory.subtract(marks) }
        persistGallerySelections()
    }

    private func persistGallerySelections() {
        guard let journal, !isDemo else { return }
        selectionsDirty = false
        journal.storeSelections(choiceHistory) { [weak self] in
            guard let self, self.journal === journal else { return }
            self.selectionsDirty = true
            self.showNote("画廊登记未写入，请检查可用空间")
        }
    }

    var hasRecallLedger:Bool { index?.recallLedger != nil }
    func isRecallUnlocked(_ item:RecallItem) -> Bool {
        guard let index, let program=index.recalls[item.id] else { return false }
        // A directory route is an independent navigation aid, not an album slot.
        guard program.route == nil, let ledger=index.recallLedger else { return true }
        return ledger.slots[item.id].map(choiceHistory.contains) == true
    }
    private func collectEnteredPictures() {
        guard !readingMemory, let reader = engine, reader.cursor.recall == nil,
              !reader.enteredPictures.isEmpty || !reader.enteredRecalls.isEmpty else { return }
        let previous = choiceHistory.count
        choiceHistory.formUnion(reader.enteredPictures)
        choiceHistory.formUnion(reader.enteredRecalls)
        if choiceHistory.count != previous { selectionsDirty = true }
    }

    private func recordFrameState(newLine:String?=nil) {
        // Settings may be applied from Files while an entrance is suspended.
        // Only a presented caption can credit its final frame to the gallery.
        guard let engine, !engine.atWait, !stopped, entrance == nil, authoredInsert == nil else { return }
        var variant:String?
        if let record = line?.frameRecord(flags:engine.cursor.flags),
           seenVariants.insert(record).inserted { variant=record }
        guard !isDemo, let journal, newLine != nil || variant != nil else { return }
        journal.displayed(.init(line:newLine,variant:variant)) { [weak self] in
            guard let self, self.journal === journal else { return }
            self.showNote("自动存档失败，请检查可用空间")
        }
    }

    private func synchronizeReadHistory() -> Bool {
        guard !isDemo, let journal else { return true }
        do {
            try journal.synchronizeReads()
            return true
        } catch {
            showNote("自动存档失败，请检查可用空间")
            return false
        }
    }

    private func runtimeFlags(_ settings: [ScriptSetting]?) -> [Int:Int] {
        var result = prefs.initialFlags(settings)
        if let flag = index?.story.performance?.suppressMotionFlag {
            result[flag] = prefs.option(.animations,for:readerFeatures) ? 0 : 1
        }
        return result
    }

    private func applyStorySettings() {
        guard engine != nil else { return }
        engine?.applySettings(runtimeFlags(index?.story.toggles))
        if authoredInsert?.plan.sourceTimed == true {
            refreshActiveInsert()
        } else if let flag = line?.insert?.flag, engine?.cursor.flags[flag] != 1 {
            if authoredInsert != nil { authoredInsert?.skipToEnd() }
            else { cancelInsert() }
        }
        recordFrameState()
        updateCheckpoint()
    }

    func filmPresentation(_ playing: Bool) {
        if playing { audio.stopAll() }
        else if panel == .chronicle { playPanelMusic(.chronicle) }
        else { restoreScore() }
    }

    func launch() async {
        guard !started else { return }
        started = true
        audio.didFinish = { [weak self] in self?.soundingID = nil }
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-PhotoProof") {
            InterfaceDemo.counterObserver = { [weak self] visible in
                if self?.counterVisible != visible { self?.counterVisible = visible }
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-VoiceProof") {
            InterfaceDemo.speechObserver = { [weak self] event in
                guard let self else { return }
                if event.contains("@") {
                    self.meteredEvents += 1
                    self.latestMeteredEvent = "#\(self.meteredEvents) " + event
                    self.proofLog += " " + self.latestMeteredEvent
                } else { self.proofLog += " " + event }
            }
        }
        #endif
        refreshRenderer()
        await reload()
        if !isDemo, classic != nil, slots[0] != nil, engine == nil {
            resumePrompt = true
            _ = preserveSession()
        }
    }

    @discardableResult
    func preserveSession() -> Bool {
        if engine?.originalRecall == true { return true }
        guard !isDemo, let profile, !archivedLive else { return true }
        do {
            if slots[0]==nil {
                if try SaveBank(profile:profile).preserveUnrecognizedLive() {
                    showNote("自动进度无法读取，原文件已另行保留")
                }
                return true
            }
            var copy = slots
            _ = try SaveBank(profile: profile).archiveLatest(&copy)
            slots = copy
            archivedLive = true
            return true
        } catch {
            alert = "上次进度尚未另存。请检查本机储存空间后重试。"
            return false
        }
    }

    func chooseResume(_ keep: Bool) {
        guard preserveSession() else { return }
        resumePrompt = false
        if keep { load(0) } else { start() }
    }

    func reload() async {
        guard progress == nil, !loading || (index == nil && paths == nil) else { return }
        guard synchronizeReadHistory() else { return }
        loading = true
        loadingMessage = nil
        pauseForWorkspaceChange()
        do {
            var selectedPaths = try MediaPaths.application()
            #if targetEnvironment(simulator)
            if let profile = InterfaceDemo.simulatorPaths { selectedPaths = profile }
            if ProcessInfo.processInfo.arguments.contains("-VoiceProof") {
                let root = selectedPaths
                try await Task.detached(priority:.userInitiated) { try InterfaceDemo.prepareSpeechProof(in:root) }.value
            }
            if ProcessInfo.processInfo.arguments.contains("-RenderProof") {
                selectedPaths = try await InterfaceDemo.renderProof()
            }
            #endif
            let paths = selectedPaths
            if index == nil { self.paths = paths }
            #if targetEnvironment(simulator)
            let sampleMode = isDemo || ProcessInfo.processInfo.arguments.contains("-SessionCheck")
            #else
            let sampleMode = isDemo
            #endif
            let loaded = try await Task.detached(priority: .userInitiated) {
                if sampleMode { return try InterfaceDemo.sample() }
                return try paths.readStory()
            }.value
            await configure(loaded, paths: paths)
            if ProcessInfo.processInfo.arguments.contains("-UITestDemo") { start() }
            #if targetEnvironment(simulator)
            if isDemo && classic != nil && ProcessInfo.processInfo.arguments.contains("-ClassicSlots") {
                var sample = try ReaderCore(index: loaded)
                for (number, chapter) in loaded.story.scenes.enumerated() {
                    try sample.start(chapter: chapter.id)
                    slots[number + 1] = sample.snapshot()
                }
                showSlots(writing: false)
            }
            #endif
        } catch {
            finishWorkspaceChange(committed:false)
            if index == nil { loadingMessage = error.localizedDescription }
            else { alert = error.localizedDescription }
        }
        loading = false
    }

    private func readHistory(_ area: MediaPaths) async -> SaveBank.Library? {
        guard !isDemo else { return nil }
        // Submit behind any outstanding writes so activation observes one coherent profile.
        return await withCheckedContinuation { continuation in
            writer.async {
                continuation.resume(returning:SaveBank(profile:area).library())
            }
        }
    }

    // A picker or a failed validation must leave both its caller and its
    // suspended reading state intact. Never resume sound while interrupted.
    private func pauseForWorkspaceChange() {
        workspacePaused = true
        suspendEntrance()
        suspendInsert()
        audio.pause()
    }

    private func finishWorkspaceChange(committed:Bool) {
        workspacePaused = false
        if committed {
            clearEntrance()
            cancelInsert()
            audio.stopAll()
            captionOnReturn = nil
        }
        if foreground && !interrupted { audio.resume() }
    }

    private func configure(_ loaded: StoryIndex, paths: MediaPaths) async {
        // Imports use a progress overlay during validation. Hide the old
        // stage before the first await and until the new skin is installed.
        let wasLoading = loading
        loading = true
        panels.dismiss()
        defer { loading = wasLoading }
        finishWorkspaceChange(committed:true)
        let saveArea = paths.saveArea(for: isDemo ? "demo" : loaded.story.projectID)
        async let saved = readHistory(saveArea)
        await Compositor.flushAll()
        let theme = loaded.story.theme
        let prepared = await Task.detached(priority: .userInitiated) { () -> ClassicSkin? in
            guard theme?.style == "original" || theme?.style == "classic" else { return nil }
            let skin = ClassicSkin(theme:theme, media:paths)
            skin.prepareForReading()
            return skin
        }.value
        let history = await saved
        let recovered = await Task.detached(priority:.userInitiated) {
            GalleryLedger.recover(loaded,read:history?.visited ?? [],history:history?.variants ?? [],
                                  saved:history?.choices ?? [])
        }.value
        self.paths = paths
        audio.configureMix(loaded.story.theme?.mix)
        audio.configureVoice(paths: paths, changeProject: true)
        resumePrompt = false
        launchSelector = nil
        archivedLive = false
        seenVariants = []
        settingsFile = nil
        fileReport = nil
        if index?.story.projectID != loaded.story.projectID ||
            !(loaded.story.theme?.tracks?.indices.contains(selectedTrack ?? -1) ?? false) {
            selectedTrack = 0
        }
        musicIndex = nil
        musicPaused = false
        index = loaded
        recallReturn = nil
        recallSlot=nil
        recallFocus = nil
        directoryReturn = nil
        recallGroup = nil
        loadingMessage = nil
        engine = nil
        hidden = false
        dialogueHidden = false
        var options = Preferences.defaults(for:theme?.mix,features:loaded.readerFeatures)
        if let data = UserDefaults.standard.data(forKey: prefsKey),
           let previous = try? JSONDecoder().decode(Preferences.self, from: data) {
            options = previous
        }
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-VoiceProof") { options.voice = .zh }
        #endif
        options = options.configured(for:loaded.readerFeatures)
        options.sanitize(hasJapanese: loaded.hasJapanese)
        if !isDemo {
            do {
                let docs = try ProfileDocuments(paths: paths, project: loaded.story.projectID,
                                                readerFeatures:loaded.readerFeatures)
                var flags: [Int: Bool] = [:]
                for setting in loaded.story.documentSwitches { flags[setting.flag] = setting.enabled }
                let file = SettingsFile(docs, flags: flags, japanese: loaded.hasJapanese)
                settingsFile = file
                options = try await file.open(options)
            } catch { showNote("设置.json 未载入，沿用上次有效设置") }
        }
        readingFile = true
        prefs = options
        readingFile = false
        if ProcessInfo.processInfo.arguments.contains("-ClassicDemo") || ProcessInfo.processInfo.arguments.contains("-SessionCheck")
            || ProcessInfo.processInfo.arguments.contains("-VoiceProof") {
            #if targetEnvironment(simulator)
            let wantsMovie = ProcessInfo.processInfo.arguments.contains("-MediaDemo")
            let movie = wantsMovie ? try? await InterfaceDemo.movieFixture() : nil
            classic = InterfaceDemo.atlas(movie:movie)
            #else
            classic = ClassicSkin(theme: nil, media: nil)
            #endif
        } else {
            classic = prepared
        }
        journal = ProgressJournal(profile: saveArea, queue: writer)
        visited = history?.visited ?? []
        seenVariants = history?.variants ?? []
        choiceHistory = (history?.choices ?? []).union(recovered)
        selectionsDirty = !recovered.isEmpty
        readingMemory = false
        slots = history?.slots ?? [:]
        recentManual = history?.recentManual
        filePage = history?.page ?? 0
        fileMemos = history?.memos ?? [:]
        creditContinuation=nil
        openingPending = !resumePrompt && classic?.original == true && classic?.canOpen == true
        if !openingPending { titleSound() }
    }

    func endOpening() {
        guard openingPending else { return }
        openingPending=false
        if engine == nil && panel == nil { titleSound() }
    }

    private func titleSound() {
        guard !isDemo, let key = index?.story.theme?.titleBgm else { return }
        audio.playScore(key, paths:paths, volume: prefs.musicVolume)
    }

    func listen(_ number: Int) {
        guard !isDemo, foreground, !interrupted, let tracks = classic?.tracks, tracks.indices.contains(number), let paths else { return }
        selectedTrack = number
        musicIndex = number
        musicPaused = false
        audio.playScore(tracks[number], paths:paths, volume: prefs.musicVolume)
    }

    func audition(_ clip:ListeningClip) {
        guard !isDemo, foreground, !interrupted, panel == .music, let paths, clip.valid else { return }
        stopTrack()
        var options = prefs
        options.speed = 1
        if clip.kind == .effect { options.volume = prefs.effectVolume }
        guard options.volume > 0 else {
            showNote(clip.kind == .effect ? "音效音量为零" : "配音音量为零")
            return
        }
        let independent=index?.story.theme?.mix?.independentChannels == true
        // The original sample uses the same channel here and in settings.
        // A title's mix selects the gain law, never the channel's identity.
        let channel = clip.kind == .sample ? clip.sampleChannel : nil
        let role=(channel ?? 0)>0 ? clip.title : ""
        if let channel, options.effectiveVolume(role,channel:channel,reference:true,independent:independent)==0 {
            stopAudition()
            showNote("当前声道或角色的音量为零")
            return
        }
        previewing = true
        spokenID = "!" + clip.key
        audio.speak(clip.key,paths:paths,speaker:role,preference:.ja,settings:options,channel:channel,
                    originalPitch:true,library:true,effectPreview:clip.kind == .effect,
                    librarySource:clip.librarySource) { [weak self] result in
            guard let self, self.panel == .music, self.spokenID == "!" + clip.key else { return }
            self.soundingID = result != nil && self.audio.speaking ? self.spokenID : nil
            if result == nil { self.showNote("无法播放这段录音") }
        }
    }

    /// The tuning panel uses the game's fixed reference take at its original
    /// speed. It follows actor gain and pitch without consulting the dub cache.
    func previewReference(_ clip: ListeningClip) {
        guard !isDemo, foreground, !interrupted, panel == .settings || panel == .speakers, let paths,
              let channel = clip.sampleChannel,
              let bound = index?.channelSamples.first(where: { $0.sampleChannel == channel }),
              bound.key == clip.key else { return }
        let role = channel == 0 ? "" : bound.title
        var options = prefs
        options.speed = 1
        let tag = "!" + bound.key
        playback = nil
        playbackNote = nil
        spokenID = tag
        previewing = true
        audio.speak(bound.key, paths:paths, speaker:role, preference:.ja,
                    settings:options, channel:channel, originalPitch:channel == 0, library:true,
                    librarySource:bound.librarySource) { [weak self] result in
            guard let self, self.previewing, self.spokenID == tag,
                  self.panel == .settings || self.panel == .speakers else { return }
            self.playback = result
            self.soundingID = result != nil && self.audio.speaking ? tag : nil
            if result != nil {
                self.playbackNote = bound.title + " · 日语样音"
            } else {
                let silent = self.prefs.effectiveVolume(role,channel:channel,reference:true,
                    independent:self.index?.story.theme?.mix?.independentChannels == true) == 0
                self.playbackNote = silent ? "配音音量为零" : "无法播放这段样音"
                self.showNote(self.playbackNote ?? "")
            }
        }
    }

    func stopAudition() {
        if sampleAuditionActive {
            sampleAuditionActive = false
            audio.stopSettingsAuditions()
        }
        guard previewing else { return }
        audio.stopVoice()
        spokenID = nil
        soundingID = nil
        playback = nil
        previewing = false
        playbackNote = nil
    }

    func playSelectedTrack() {
        if musicPaused { pauseTrack() }
        else { listen(selectedTrack ?? 0) }
    }

    func stepTrack(_ direction: Int) {
        guard let tracks = classic?.tracks, !tracks.isEmpty,
              direction == -1 || direction == 1 else { return }
        let rows = index?.story.theme?.sprites ?? [:]
        let origin = selectedTrack ?? 0
        guard tracks.indices.contains(origin) else { return }
        // Original labelled rows keep their own wrap points. Supplementary
        // recordings enter a second cycle only when the player selects one.
        let labelled = tracks.indices.prefix { rows["track" + String($0)] != nil }.count
        let split = labelled == 0 ? tracks.count : labelled
        let range = origin < split ? 0..<split : split..<tracks.count
        listen(range.lowerBound + (origin - range.lowerBound + direction + range.count) % range.count)
    }

    func pauseTrack() {
        guard musicIndex != nil else { return }
        musicPaused.toggle()
        audio.pauseMusic(musicPaused)
    }

    func stopTrack() {
        musicIndex = nil
        musicPaused = false
        audio.stopScore()
    }

    /// Launch and master-volume previews share the original voice bus.
    /// They never select a localized take or inherit a character's pitch.
    func playSystemVoice(_ key: String) {
        guard !isDemo, foreground, !interrupted, let theme=index?.story.theme, let paths else { return }
        let fromSettings = canPreviewReference && theme.voicePreview == key
        let fromTitle = engine == nil && panel == nil && !resumePrompt &&
            theme.launchVoices?.contains(key) == true
        guard fromSettings || fromTitle else { return }
        guard prefs.volume > 0 else { stopAudition(); return }
        let tag = "!" + key
        playback = nil
        playbackNote = nil
        spokenID = tag
        previewing = true
        let source = theme.listening?.first { $0.kind == .startup && $0.key == key }?.librarySource ?? .effect
        audio.playSystemVoice(key,paths:paths,settings:prefs,source:source) { [weak self] result in
            guard let self, self.previewing, self.spokenID == tag else { return }
            self.soundingID = result != nil && self.audio.speaking ? tag : nil
            if result == nil && fromSettings { self.showNote("无法播放配音样音") }
        }
    }

    func playTitleEffect(for action: String) {
        guard foreground, !interrupted, !isDemo, let theme = index?.story.theme,
              theme.thirdInterface, let key = theme.titleEffect, let paths else { return }
        switch action {
        case "new", "load", "settings", "chapters", "exit", "manual":
            audio.playTitleEffect(key, paths: paths, volume: prefs.effectVolume)
        default: break
        }
    }
    func previewEffect() {
        guard foreground,!interrupted,!isDemo,let key=index?.story.theme?.sampleEffect,let paths else { return }
        guard canPreviewReference, prefs.effectVolume > 0 else { return }
        sampleAuditionActive = true
        audio.audition(key,music:false,paths:paths,volume:prefs.effectVolume)
    }
    func previewMusic() {
        guard foreground,!interrupted,!isDemo,let key=index?.story.theme?.titleBgm,let paths else { return }
        guard canPreviewReference, prefs.musicVolume > 0 else { return }
        sampleAuditionActive = true
        audio.audition(key,music:true,paths:paths,volume:prefs.musicVolume)
    }
    private func playPanelMusic(_ item:ReaderPanel) {
        guard !isDemo,let theme=index?.story.theme else { return }
        let track = item == .credits ? theme.creditsBgm :
            (item == .chronicle && staffMenuOpen ? theme.staffMenu?.music : theme.extrasBgm)
        if let track { audio.playScore(track,paths:paths,volume:prefs.musicVolume) }
    }
    private var staffMenuOpen = false
    func setStaffMenuMusic(active:Bool) {
        guard !isDemo, panel == .chronicle, index?.story.theme?.staffMenu != nil,
              staffMenuOpen != active else { return }
        staffMenuOpen = active
        playPanelMusic(.chronicle)
    }
    private func restoreScore() {
        musicIndex = nil
        musicPaused = false
        guard !isDemo else { return }
        if engine == nil { titleSound() }
        else if let stageSound { audio.playScore(stageSound.score,paths:paths,volume:prefs.musicVolume) }
        else { audio.playScore(line?.bgm, paths:paths, volume: prefs.musicVolume) }
    }

    func filePageChanged(_ value: Int) {
        filePage = value.clamped(to: 0 ... StageLayout.maxPage)
        if !isDemo, let profile {
            let number = filePage
            writer.async { try? profile.write(number, to:"file-page") }
        }
    }

    func changeMemo(_ value:String, page:Int) {
        guard let profile, (0...StageLayout.maxPage).contains(page) else { return }
        var notes=fileMemos
        notes[page]=value.clean.map { String($0.prefix(140)) }
        do {
            if !isDemo { try SaveBank(profile:profile).writeMemos(notes) }
            fileMemos=notes
            haptic()
        } catch { report(error) }
    }

    func erase(_ slot: Int) {
        guard (slot > 0 || slot == Self.quickSlot || slot == 0), slots[slot] != nil, let profile else { return }
        do {
            if !isDemo {
                if let journal { try journal.eraseSlot(slot) }
                else { writer.sync {}; try SaveBank(profile:profile).erase(slot) }
            }
            slots[slot] = nil
            if slot == recentManual {
                recentManual = nil
                if !isDemo { try SaveBank(profile:profile).markManual(nil) }
            }
            if slot == 0 {
                resumePrompt = false
                archivedLive = false
            }
            haptic()
        } catch { report(error) }
    }

    func rename(_ slot: Int, to name: String) {
        guard let profile, slot > 0, var saved = slots[slot] else { return }
        do {
            if !isDemo {
                if let journal { saved=try journal.renameSlot(slot,to:name) }
                else { saved=try SaveBank(profile: profile).rename(slot,label:name) }
            }
            else { saved.label = name.clean }
            slots[slot] = saved
            haptic()
        } catch { report(error) }
    }

    func showSlots(writing: Bool) {
        guard engine?.manualSlotsLocked != true else { return }
        classicWrite = writing && engine != nil
        show(.bookmarks)
    }

    func selectWork(_ id: String?) {
        guard !isDemo, let paths, progress == nil, !loading else { return }
        if panel == .works { closePanel() }
        guard synchronizeReadHistory() else { return }
        loading = true
        pauseForWorkspaceChange()
        Task {
            defer { loading = false }
            do {
                let (updated, loaded) = try await Task.detached(priority: .userInitiated) {
                    try paths.activate(id)
                }.value
                await configure(loaded, paths: updated)
            } catch {
                finishWorkspaceChange(committed:false)
                alert = error.localizedDescription
            }
        }
    }

    func importPack(_ url: URL) {
        guard progress == nil, !loading, let paths, !isDemo else { return }
        guard synchronizeReadHistory() else { return }
        stopPace()
        pauseForWorkspaceChange()
        let ticket = UUID()
        importTicket = ticket
        progress = ImportProgress(fraction: 0, message: "读取资源包")
        let job = Task.detached(priority: .userInitiated) { [weak self] in
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            return try PackInstaller<SecureDigest>(paths: paths).install(url, cancelled: {
                Task.isCancelled
            }, progress: { status in
                Task { @MainActor [weak self] in
                    if self?.importTicket == ticket { self?.progress = status }
                }
            })
        }
        importTask = job
        Task {
            defer {
                progress = nil
                importTask = nil
                importTicket = nil
            }
            do {
                let (updated, library) = try await job.value
                await configure(library, paths: updated)
                showNote("已导入 \(library.availableCount) 个章节")
            } catch {
                finishWorkspaceChange(committed:false)
                alert = error.localizedDescription
            }
        }
    }

    func cancelImport() { importTask?.cancel() }

    func requestImport() {
        expectSaveFile = false
        #if targetEnvironment(simulator)
        if let profile = InterfaceDemo.simulatorPaths {
            do { importPack(try InterfaceDemo.simulatorPack(in: profile)) }
            catch { alert = error.localizedDescription }
            return
        }
        #endif
        selectFile = true
    }

    private func requestCaptionReturn() {
        guard index?.story.theme?.thirdInterface == true, !hidden, !dialogueHidden,
              !stopped, let line=transcriptLine else { return }
        captionOnReturn=(page,line.id)
    }

    func toggleReaderDisplay(_ item:ScriptSetting) {
        guard panel == .menu, engine != nil, entrance == nil, authoredInsert == nil, pace == .manual else { return }
        if ThirdInterface.displayFlags.contains(item.flag) { requestCaptionReturn() }
        flagBinding(item).wrappedValue.toggle()
    }

    /// Skip, hide and direct replay already own their next display/audio
    /// action. Do not start a competing caption when leaving via those keys.
    func closePanelForAction() {
        captionOnReturn=nil
        closePanel()
    }

    private func performCaptionReturn() {
        guard let pending=captionOnReturn else { return }
        captionOnReturn=nil
        guard page==pending.page, canRead, foreground, !interrupted, !dialogueHidden,
              let line=transcriptLine, line.id==pending.id else { return }
        engine?.recordCaptionReturn()
        revealNow=false
        revealUntil=0
        revealPart=nil
        captionRevision &+= 1
        if line.voice?.clean != nil {
            play(line)
        } else {
            audio.stopVoice()
            playback=nil
            spokenID=nil
            soundingID=nil
        }
    }

    func show(_ item: ReaderPanel) {
        guard panel != item else { return }
        if item == .bookmarks && engine?.manualSlotsLocked == true { return }
        if engine?.originalRecall == true,
           [.bookmarks,.gallery,.library,.chronicle,.music,.credits,.manage,.works].contains(item) { return }
        stopPace()
        let last = panel
        // Both entry points open the same tabbed editor and suspend current playback.
        if (item == .settings || item == .speakers) && (last == .menu || last == nil) {
            requestCaptionReturn()
        }
        if item == .library {
            recallGroup = (last == .chronicle && index?.recallGroups.isEmpty == false) ? "" : nil
        }
        panels.open(item)
        transition(from:last, to:item)
    }

    func closePanel() {
        if storyCredits { finishStoryCredits(); return }
        guard let last = panel else { return }
        panels.back()
        transition(from:last, to:panel)
    }

    func dismissPanels() {
        if storyCredits { finishStoryCredits(); return }
        guard let last = panel else { return }
        panels.dismiss()
        transition(from:last, to:nil)
    }

    private func transition(from previous:ReaderPanel?, to item:ReaderPanel?) {
        defer { prepareSpeech() }
        if item != nil { clearChoiceFocus(); suspendEntrance(); suspendInsert() }
        else if entrance != nil { resumeEntrance() }
        else if authoredInsert != nil { resumeInsert() }
        if item != .chronicle { staffMenuOpen = false }
        let wasEditing = previous == .settings || previous == .speakers
        let isEditing = item == .settings || item == .speakers
        if isEditing && !wasEditing { settingsOnEntry = prefs }
        if !isEditing { settingsOnEntry = nil }
        if previewing || (item != nil && item != .menu && item != .sceneReturn) { audio.stopVoice() }
        if item == .history, !isDemo, engine?.index.story.performance == nil {
            audio.stopSceneEffect(over:0.050)
        }
        previewing = false
        playbackNote = nil
        if previous == .music { musicIndex = nil; musicPaused = false }
        if wasEditing {
            sampleAuditionActive = false
            audio.stopSettingsAuditions()
        }
        if item == .music { stopTrack() }
        else if let item, [.chronicle,.credits].contains(item) { playPanelMusic(item) }
        else if let previous, [.music,.chronicle,.credits,.gallery,.library,.manage,.settings,.speakers].contains(previous),
                item == nil || item == .menu {
            restoreScore()
        }
        if item == nil { performCaptionReturn() }
    }

    func returnHome() {
        launchSelector=nil
        creditContinuation=nil
        openingPending=false
        saveAutomatic(force: true)
        guard preserveSession() else { return }
        stopPace()
        clearEntrance()
        cancelInsert()
        audio.stopAll()
        hidden = false
        dialogueHidden = false
        panels.dismiss()
        engine = nil
        recallReturn = nil
        readingMemory = false
        playback = nil
        spokenID = nil
        titleSound()
    }

    func cancelLaunchSelection() {
        launchSelector = nil
    }

    func start(_ pc: Int? = nil, separateEntry: Bool = false, launchValue: Int? = nil) {
        guard let index, preserveSession() else { return }
        var flags = runtimeFlags(index.story.toggles)
        if pc == nil && !separateEntry && engine == nil, let spec = index.story.theme?.controls?.launchChoice,
           controlFlags.contains(spec.gate) {
            guard let launchValue else {
                launchSelector = spec
                return
            }
            guard launchSelector != nil, spec.apply(launchValue, unlocked: controlFlags, to:&flags) else { return }
        } else if launchValue != nil { return }
        do {
            var reader = try ReaderCore(index: index)
            try reader.start(at:pc ?? index.firstPC,flags:flags,separateEntry:separateEntry)
            launchSelector = nil
            engine = reader
            creditContinuation=nil
            openingPending=false
            recallReturn = nil
            readingMemory = separateEntry
            collectEnteredPictures()
            openPage(entering:true)
        } catch { report(error) }
    }

    func beginRoute(_ route: ChapterRoute) {
        guard let program = index?.recalls[route.id], program.route != nil else { return }
        beginRecall(program.item)
    }

    func beginRecall(_ item: RecallItem) {
        guard let index, engine?.originalRecall != true, isRecallUnlocked(item), preserveSession() else { return }
        do {
            var replay = try ReaderCore(index:index)
            let inputs = index.recalls[item.id]?.route == nil ? index.story.recallSwitches : (index.story.toggles ?? [])
            try replay.start(recall:item.id,settings:runtimeFlags(inputs))
            if engine?.cursor.recall == nil {
                recallReturn = RecallReturn(panels:panels,reader:engine,live:slots[0],chapterJump:readingMemory)
            }
            recallFocus = item.id
            recallSlot=nil
            audio.stopAll()
            engine = replay
            readingMemory = true
            openPage(entering:true)
        } catch { report(error) }
    }

    /// Archive the last played page. A replay opened from the menu then
    /// restores the original reading session and its complete panel stack.
    /// A replay resumed from a save can also run without a parent session.
    private func finishRecall() {
        guard let position=engine?.cursor.recall else { return }
        stopPace()
        clearEntrance()
        cancelInsert()
        guard preserveSession() else {
            if engine?.finished == true, let last = engine?.trail.indices.last {
                do { try engine?.rewind(to:last); updateFrame() } catch { report(error) }
            }
            return
        }
        let parent=recallReturn
        recallReturn=nil
        recallSlot=nil
        audio.stopAll()
        playback=nil
        spokenID=nil
        previewing=false
        playbackNote=nil
        hidden=false
        dialogueHidden=false
        panels.dismiss()
        engine=parent?.reader
        readingMemory=parent?.chapterJump ?? false
        recallFocus=position.id
        let program = index?.recalls[position.id]
        recallGroup = program?.route == nil ? (program?.item.group ?? "") : nil
        if let original=parent?.live {
            slots[0]=original
            if engine != nil {
                if let index { engine?.applySettings(runtimeFlags(index.story.toggles)) }
                openPage(restoring:original)
                audio.stopVoice()
                if authoredInsert != nil { suspendInsert() } else { cancelInsert() }
            } else if !isDemo, let profile {
                do {
                    if let journal { try journal.restoreLive(original) }
                    else { writer.sync {}; try SaveBank(profile:profile).store(original,at:0) }
                } catch { report(error) }
            }
            archivedLive=true
        }
        if let parent { panels=parent.panels }
        else { panels.open(.chronicle); panels.open(.library) }
        playPanelMusic(.chronicle)
        prepareSpeech()
    }

    func beginChapter(_ chapter: SceneBook) {
        guard chapter.included, let pc = index?.entries[chapter.id] else { return }
        start(pc,separateEntry:true)
    }

    private func openPage(restoring save: Bookmark? = nil, entering: Bool = false, grantPicture:Bool=false) {
        skippedScore = nil
        stopPace()
        creditContinuation=nil
        openingPending=false
        resumePrompt = false
        panels.dismiss()
        hidden = false
        dialogueHidden = false
        // Restoring a cursor or rewinding its history never re-earns a
        // picture. Keep the decision until a delayed caption really appears.
        acceptsPictureGrant = save == nil && (entering || grantPicture)
        updateFrame(entering:entering,resumingInsert:save?.insertPosition)
        subpage = max(0, save?.textPage ?? 0)
        if let id = save?.checkpoint { checkpoint = id }
        if let place=save?.place?.clean, line?.place?.clean==nil { carriedPlace=place }
        saveAutomatic(force: true)
    }

    /// Stage only the transition crossing an authored staff roll. During the
    /// interlude autosaves, jump history and the caption remain at the last
    /// visited page. No subsequent voice or ending can become visible early.
    private func startCreditsIfNeeded() throws -> Bool {
        guard let plan=index?.story.theme?.presentation, let origin=engine?.cursor,
              plan.eligible(origin), var next=engine else { return false }
        let selected=try next.next(choice:nil,preferences:prefs,skipping:false)
        guard plan.crosses(origin,next.cursor) else { return false }
        stageCredits(from:origin,destination:next,selected:selected)
        return true
    }

    private func stageCredits(from origin: Cursor, destination next: ReaderCore, selected: [String]) {
        saveAutomatic(force:true)
        creditContinuation=CreditContinuation(origin:origin,destination:next,selected:selected)
        stopPace()
        audio.stopAll()
        show(.credits)
    }

    func fadeStoryCredits(_ tail: CreditFade) {
        guard storyCredits, foreground else { return }
        audio.fadeCredits(tail,volume:prefs.musicVolume)
    }

    func finishStoryCredits() {
        guard panel == .credits, let run=creditContinuation else { return }
        creditContinuation=nil
        panels.back()
        audio.playScore(nil,paths:paths,volume:0)
        guard engine?.cursor == run.origin else { restoreScore(); return }
        engine=run.destination
        commitAdvance(from:run.origin,selected:run.selected,save:true)
    }

    func advance(_ choice: Int? = nil, byTimer: Bool = false) {
        if hidden {
            hidden=false
            if authoredInsert != nil { resumeInsert() }
            return
        }
        if entrance != nil && panel == nil {
            if !byTimer { finishEntrance() }
            return
        }
        if authoredInsert != nil && panel == nil {
            if !byTimer { tapInsert() }
            return
        }
        if insertStep != nil && panel == nil { cancelInsert(); schedule(); return }
        guard panel == nil, engine != nil, !(engine?.finished ?? true) else { return }
        if engine?.awaitingChoice == true && choice == nil { return }
        let continuation = choice != nil && engine?.awaitingChoice == true && pendingPace?.page == page
            && foreground && !interrupted ? resumeMode(pendingPace?.mode) : nil
        if !byTimer {
            if pace == .skip { endSkip(); return }
            stopPace()
            if choice == nil && !prefs.singleClick && !revealNow && !textConcealed &&
                ProcessInfo.processInfo.systemUptime < revealUntil {
                revealNow=true
                return
            }
        }
        if choice == nil && !dialogueHidden && pace != .skip && subpage + 1 < pageCount {
            subpage += 1
            revealNow=false
            updateCheckpoint()
            schedule()
            return
        }
        do {
            let origin = engine?.cursor
            if choice==nil, try startCreditsIfNeeded() { return }
            let selections = try engine?.next(choice:choice,preferences:prefs,
                                              skipping:pace == .skip || continuation == .skip) ?? []
            // A failed selection must never start a timer or begin skipping.
            if let continuation { pace=continuation }
            if engine?.skippedWaitStopsEffect == true, !isDemo, let paths, line?.se != "" {
                audio.playEffect("",paths:paths,volume:prefs.effectVolume)
            }
            commitAdvance(from:origin,selected:selections,save:choice != nil)
        } catch { report(error) }
    }

    private func commitAdvance(from origin: Cursor?, selected: [String], save: Bool) {
        collectEnteredPictures()
        if pace == .skip, keySkip.shouldStop || engine?.cancelsSkip == true { stopPace() }
        if !readingMemory, let origin, let next=engine?.cursor, let rules=index?.story.theme?.controls?.unlocks {
            for rule in rules where rule.matches(origin,next) {
                if choiceHistory.insert(rule.marker).inserted { selectionsDirty=true }
            }
        }
        if !selected.isEmpty {
            choiceHistory.formUnion(selected)
            selectionsDirty = true
        }
        if let closing=engine?.closingCommand, beginEntrance(from:origin,closing:closing) {
            stopPace()
            saveAutomatic(force:true)
            return
        }
        if engine?.finished == true && engine?.cursor.recall != nil { finishRecall(); return }
        let continuation = engine?.awaitingChoice == true ? resumeMode(pace) : nil
        acceptsPictureGrant=true
        updateFrame(from:origin)
        pendingPace = continuation.map { (page:page,mode:$0) }
        saveAutomatic(force:save || stopped)
    }

    func previousPage() {
        guard !hidden else { return }
        stopPace()
        guard canGoBack else { return }
        captionOnReturn=nil
        panels.dismiss()
        if subpage > 0 {
            subpage -= 1
            revealNow = true
            updateCheckpoint()
            return
        }
        guard let last = engine?.trail.indices.last else { return }
        do {
            try engine?.rewind(to: last)
            openPage()
            seekLastPage = !stopped
        } catch { report(error) }
    }

    func rewind(_ row: Int) {
        do {
            try engine?.rewind(to: row)
            openPage()
        } catch { report(error) }
    }

    func toggleHidden() {
        guard !stopped else { return }
        stopPace()
        if entrance != nil { finishEntrance() }
        hidden.toggle()
        if hidden { suspendInsert() }
        else if authoredInsert != nil { resumeInsert() }
    }

    func save(_ slot: Int, comment: String? = nil, stayOnPage: Bool = false) {
        guard engine?.manualSlotsLocked != true else { return }
        guard slot > 0 || slot == Self.quickSlot, var snapshot = takeSnapshot(), let profile else { return }
        do {
            snapshot.label = slots[slot]?.label
            if slot > 0 {
                snapshot.comment = Bookmark.normalizedComment(comment ?? slots[slot]?.comment ?? "")
            }
            if !isDemo {
                let bank=SaveBank(profile:profile)
                if slots[slot] == nil && bank.occupied(slot) {
                    alert="原存档暂时无法读取，已保留原文件。请改用其他存档位。"
                    return
                }
                if let journal { try journal.replaceManual(snapshot,at:slot,known:slots[slot] != nil) }
                else { try bank.store(snapshot,at:slot) }
            }
            slots[slot] = isDemo ? snapshot : snapshot.shortRecord
            var markerSaved = true
            if slot > 0 {
                recentManual=slot
                if !isDemo {
                    do { try SaveBank(profile:profile).markManual(slot) }
                    catch { markerSaved=false }
                }
            }
            if !stayOnPage || slot == Self.quickSlot { dismissPanels() }
            haptic()
            if markerSaved { showNote(slot == Self.quickSlot ? "已快速存档" : "已写入存档 \(slot)") }
            else { showNote("存档已写入，最新标记暂未保存") }
        } catch { report(error) }
    }

    func load(_ slot: Int) {
        guard engine?.manualSlotsLocked != true, let entry = slots[slot], let index else { return }
        if slot != 0 && !preserveSession() { return }
        let save: Bookmark
        if isDemo || slot == 0 { save = entry }
        else if let journal {
            guard let found=journal.readSlot(slot) else {
                alert = "无法打开这份存档，当前进度已保留。"
                return
            }
            save=found
        }
        else if let profile, let found = SaveBank(profile: profile).read(slot) { save = found }
        else { alert = "无法打开这份存档，当前进度已保留。"; return }
        do {
            var reader = try ReaderCore(index: index)
            try reader.restore(save)
            reader.applySettings(runtimeFlags(index.story.toggles))
            engine = reader
            recallReturn = nil
            recallSlot=nil
            readingMemory = save.galleryVisit == true || reader.cursor.recall != nil || reader.cursor.separateEntry == true
            openPage(restoring: save)
        } catch { report(error) }
    }

    private func cancelInsert() {
        insertTask?.cancel()
        insertTask = nil
        if authoredInsert != nil { authoredInsert=nil }
        if insertStep != nil { insertStep = nil }
    }

    private func startInsert(from origin:Cursor?, resuming:Int?) -> Bool {
        guard let index, let engine, let line, !stopped, !engine.atWait,
              let plan=index.insertPlan(for:line), let motion=line.insert,
              prefs.permitsAnimation(motion,for:readerFeatures) else { return false }
        let prior=origin ?? engine.trail.last
        let flags=engine.cursor.flags
        let oldFlags=plan.previousID != nil && plan.previousID==prior?.lineID ? (prior?.flags ?? flags) : flags
        let base=index.insertCanvas(plan,for:line,flags:oldFlags)
        guard let show=InsertPlayback(plan:plan,sequence:motion,origin:prior,base:base,flags:flags,
                                      motion:!prefs.reducedMotion && !UIAccessibility.isReduceMotionEnabled,
                                      resuming:resuming) else { return false }
        if pace == .skip && !canSkipUnread && !index.previouslyRead(line.id,visited:visited) { stopPace() }
        if prefs.stopOnTurn { audio.stopVoice() }
        authoredInsert=show
        resumeInsert()
        return true
    }

    private func suspendInsert() {
        guard authoredInsert != nil else { return }
        insertTask?.cancel()
        insertTask=nil
        authoredInsert?.pause(at:ProcessInfo.processInfo.systemUptime)
    }

    /// Keep the pending step while switches are being edited. Closing the
    /// last panel commits the final state, including an off/on round trip.
    private func refreshActiveInsert() {
        suspendInsert()
        guard let clip=authoredInsert, let index, let engine else { return }
        if let row=engine.current, let sequence=row.insert, let plan=index.insertPlan(for:row) {
            let flags=engine.cursor.flags
            let base=index.insertCanvas(plan,for:row,flags:flags)
            if let updated=clip.selecting(sequence,plan:plan,base:base,flags:flags,
                                          at:ProcessInfo.processInfo.systemUptime) {
                authoredInsert=updated
            }
        }
        guard foreground, !interrupted, !hidden, panel==nil else { return }
        // A profile refresh can be part of an in-flight load. Let the
        // owner finish relocating before potentially starting any speech.
        let token=page
        insertTask=Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, self.page==token else { return }
            self.resumeInsert()
        }
    }

    private func resumeInsert() {
        guard var clip=authoredInsert, foreground, !interrupted, !hidden, panel==nil else { return }
        insertTask?.cancel()
        insertTask=nil
        if clip.plan.sourceTimed == true, line?.insert==nil { clip.skipToEnd() }
        guard let phase=clip.phase else {
            let origin=clip.origin
            authoredInsert=nil
            // The caption, its entrance transition and any speech are all
            // downstream of the original insert's return instruction.
            if !beginEntrance(from:origin) { presentCaption() }
            updateCheckpoint()
            return
        }
        let now=ProcessInfo.processInfo.systemUptime
        if clip.began==nil {
            clip.resume(at:now)
            authoredInsert=clip
        }
        guard let total=phase.duration(interval:Int(prefs.insertWait),automatic:pace == .automatic,
                                       skipping:pace == .skip) else { return }
        let delay=max(0,total-clip.elapsed(at:now))
        let token=page
        let offset=clip.offset
        insertTask=Task { @MainActor [weak self] in
            do {
                if delay>0 { try await Task.sleep(nanoseconds:UInt64(delay)*1_000_000) }
                guard !Task.isCancelled, let self, self.page==token, self.authoredInsert?.offset==offset,
                      self.panel==nil, self.foreground, !self.hidden, !self.interrupted else { return }
                self.nextInsertPhase()
            } catch { }
        }
    }

    private func nextInsertPhase() {
        guard var clip=authoredInsert else { return }
        let position=clip.savePosition
        clip.increment(at:ProcessInfo.processInfo.systemUptime)
        authoredInsert=clip
        if clip.savePosition != position { updateCheckpoint() }
        resumeInsert()
    }

    private func tapInsert() {
        guard foreground, !interrupted, !hidden, let clip=authoredInsert,
              let phase=clip.phase, phase.acceptsTap(elapsed:clip.elapsed(at:ProcessInfo.processInfo.systemUptime))
        else { return }
        if pace != .manual { stopPace() }
        nextInsertPhase()
    }

    /// A short sequence of original layers. No polling, decoding on the main
    /// queue or frame-count dependence. One tap skips the sequence only.
    private func beginInsert(_ line: Dialogue) {
        guard let insert = line.insert, !prefs.reducedMotion, pace != .skip,
              prefs.permitsAnimation(insert,for:readerFeatures) else { return }
        if let flag = insert.flag, engine?.cursor.flags[flag] != 1 { return }
        let ticket = page
        insertStep = 0
        let stepScale = prefs.insertWait / 1000
        insertTask = Task { @MainActor [weak self] in
            for (i,step) in insert.steps.enumerated() {
                guard !Task.isCancelled, self?.page == ticket else { return }
                if i > 0 { self?.insertStep = i }
                do { try await Task.sleep(nanoseconds:UInt64(Double(step.milliseconds)*stepScale*1_000_000)) }
                catch { return }
            }
            guard !Task.isCancelled, self?.page == ticket else { return }
            self?.insertStep = nil
            self?.insertTask = nil
            self?.schedule()
        }
    }

    func releaseSpareAudio(memoryWarning: Bool = false) {
        audio.cancelPreload(purge:true, memoryWarning:memoryWarning)
    }

    private func prepareSpeech() {
        guard foreground, !interrupted, !isDemo, !constrained, panel == nil, pace != .skip,
              let engine, let paths, !engine.finished, !engine.awaitingChoice else {
            audio.cancelPreload()
            return
        }
        let current = engine.current.flatMap { line -> SpeechCue? in
            let actor = line.audioIdentity
            guard prefs.effectiveVolume(actor,channel:line.voiceChannel,
                                        independent:engine.index.story.theme?.mix?.independentChannels == true) > 0 else { return nil }
            return SpeechCue(line:line, project:engine.index.story.projectID, language:prefs.language(for:actor))
        }
        audio.preload(engine.upcomingSpeech(prefs,limit:audio.preloadCount), current:current, paths:paths)
    }

    private func playCues(_ signals:[StageSoundCursor.Signal]) {
        guard !isDemo, !signals.isEmpty, let paths else { return }
        for signal in signals {
            switch signal.op {
            case .stopbgm: audio.stopScore()
            case .playbgm:
                if pace != .skip { audio.playScore(signal.key,paths:paths,volume:prefs.musicVolume) }
            case .stopse: audio.stopSceneEffect()
            case .playse:
                if pace != .skip { audio.playEffect(signal.key,paths:paths,volume:prefs.effectVolume) }
            }
        }
    }

    private func playCues(through ms:Int) {
        guard var sound=stageSound else { return }
        let step=sound.drain(through:ms)
        stageSound=sound
        playCues(step)
    }

    private func cancelEntranceTask() {
        entranceTask?.cancel()
        entranceTask = nil
    }

    private func suspendEntrance() {
        cancelEntranceTask()
        if entrance != nil, entrance?.pausedAt == nil {
            entrance?.pause(at:ProcessInfo.processInfo.systemUptime)
        }
    }

    private func clearEntrance() {
        cancelEntranceTask()
        stageSound = nil
        if entrance != nil { entrance = nil }
    }

    private func beginEntrance(from origin: Cursor?, closing: StageCommand? = nil) -> Bool {
        guard foreground, !interrupted, panel == nil, let engine else { return false }
        let staged = engine.index.story.performance != nil
        guard staged || (!engine.awaitingChoice && (!engine.finished || closing != nil)),
              staged || pace != .skip else { return false }
        let delay = closing == nil && origin == nil ? engine.recallEntranceDelay : 0
        stageSound = closing == nil ? engine.transitionSounds(effects:prefs.graphicEffect,delay:delay) : nil
        guard pace != .skip, !prefs.reducedMotion, !UIAccessibility.isReduceMotionEnabled else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        var commands = closing.map { [$0] } ?? engine.transitionCommands
        if delay > 0 {
            commands.insert(StageCommand(kind:.hold,holdMS:delay),at:0)
        }
        guard let sequence = StageSequence(commands,motion:true,allowPulse:now-lastPulse > 1.25,
                                           flags:engine.cursor.flags,graphicEffect:prefs.graphicEffect,
                                           fades:fadesEnabled)
        else { return false }
        if sequence.pulse && sequence.commands.contains(where:{ $0.kind == .flash }) {
            lastPulse = now + Double(sequence.duration)/1000
        }
        let closingReplay = closing != nil && engine.cursor.recall != nil
        let stopMS = closing?.stopScoreMS
        if closingReplay {
            audio.stopVoice()
            audio.stopSceneEffect(over:0.300)
            if stopMS == 0 { audio.playScore(nil,paths:paths,volume:0) }
        } else if prefs.stopOnTurn { audio.stopVoice() }
        let prior: FrameSpec? = sequence.changeAt == 0 ? nil : (origin.map {
            FrameSpec(engine.index.line($0.lineID), flags:$0.flags)
        } ?? FrameSpec(opaque:0))
        entrance = Entrance(sequence:sequence,started:now,previous:prior,
                            change:sequence.changeAt == 0 ? sequence.changes.first : nil,
                            stopMS:stopMS == 0 ? nil : stopMS)
        // Bind the sound commands to this page's absolute visual clock. A
        // malformed duration falls back to the validated caption keys.
        if let stageSound, stageSound.duration != sequence.duration { self.stageSound = nil }
        playCues(through:0)
        resumeEntrance()
        return true
    }

    /// The render clock and the mixer share active time. Suspending a task
    /// freezes both clocks and retains the next unconsumed command.
    private func resumeEntrance() {
        guard foreground, !interrupted, panel == nil, entranceTask == nil, var current = entrance else { return }
        guard pace != .skip, !prefs.reducedMotion, !UIAccessibility.isReduceMotionEnabled
        else { finishEntrance(); return }
        if !prefs.graphicEffect, current.sequence.commands.contains(where: { $0.kind == .flash || $0.kind == .quake }) {
            let original = current.sequence
            guard let shortened = StageSequence(original.commands, motion:true, allowPulse:false,
                flags:engine?.cursor.flags ?? [:], graphicEffect:false, fades:original.fades)
            else { finishEntrance(); return }
            let elapsed = current.elapsed
            let adjusted = original.withoutEffectTime(elapsed)
            guard adjusted < shortened.duration else { finishEntrance(); return }
            current.started += Double(elapsed - adjusted) / 1000
            current.sequence = shortened
            current.change = shortened.changes.last(where: { $0.at <= adjusted })
            current.stopMS = current.stopMS.map(original.withoutEffectTime)
            stageSound?.removeEffectTime(original.withoutEffectTime)
            playCues(through:adjusted)
            entrance = current
        }
        let sequence = current.sequence
        if current.pausedAt != nil {
            let now=ProcessInfo.processInfo.systemUptime
            current.resume(at:now)
            entrance = current
            if sequence.pulse && sequence.commands.contains(where:{ $0.kind == .flash }) {
                lastPulse = current.started + Double(sequence.duration)/1000
            }
        }
        let now = current.started
        let stopMS = current.stopMS
        let visuals = sequence.deadlines(scoreStop:stopMS)
        let deadlines = stageSound?.deadlines(merging:visuals) ?? visuals
        let ticket = page
        entranceTask = Task { @MainActor [weak self] in
            // Absolute deadlines prevent a slow texture load or a dropped
            // frame from accumulating additional waits across the sequence.
            func sleepUntil(_ ms:Int) async throws {
                let elapsed = ProcessInfo.processInfo.systemUptime - now
                let seconds = max(0,Double(ms)/1000 - elapsed)
                try await Task.sleep(nanoseconds:UInt64(seconds * 1_000_000_000))
            }
            for ms in deadlines {
                do { try await sleepUntil(ms) } catch { return }
                guard !Task.isCancelled, self?.page == ticket, let elapsed = self?.entrance?.elapsed else { return }
                if ms == stopMS {
                    self?.entrance?.stopMS = nil
                    self?.audio.playScore(nil,paths:self?.paths,volume:0)
                }
                self?.playCues(through:max(ms,elapsed))
                guard let index = sequence.changes.firstIndex(where:{ $0.at == ms }) else { continue }
                let change = sequence.changes[index]
                let next = index + 1 < sequence.changes.count ? sequence.changes[index+1].at : sequence.duration
                // Drop obsolete visual states after a delayed MainActor turn.
                if elapsed < next && self?.entrance?.change != change { self?.entrance?.change = change }
            }
            do { try await sleepUntil(sequence.duration) } catch { return }
            guard !Task.isCancelled, self?.page == ticket else { return }
            self?.finishEntrance()
        }
    }

    private func finishEntrance() {
        guard entrance != nil, foreground, !interrupted, panel == nil else { return }
        cancelEntranceTask()
        entrance = nil
        if engine?.finished == true && engine?.cursor.recall != nil {
            stageSound = nil
            finishRecall()
            return
        }
        presentCaption()
    }

    private func updateFrame(from origin: Cursor? = nil, entering: Bool = false, resumingInsert:Int? = nil) {
        defer { prepareSpeech() }
        // A sparse address can outlive the rollback window. Only continue
        // from the actually visited preceding cursor in the same chapter.
        // Opening a chapter or relocating a cursor clears this hint.
        let preceding=origin.flatMap { index?.scene($0.lineID)?.id }
        if let place=line?.place?.clean { carriedPlace=place }
        else if preceding==nil || preceding != index?.scene(line?.id)?.id ||
                  origin != engine?.trail.last { carriedPlace=nil }
        captionOnReturn=nil
        clearEntrance()
        cancelInsert()
        // Keep the source's last write across the edge, even when it is a
        // clear preceded by another sprite with no intervening text stop.
        if origin == nil && !entering || pace == .skip || prefs.reducedMotion ||
            !fadesEnabled || UIAccessibility.isReduceMotionEnabled || !prefs.option(.countdown,for:readerFeatures) {
            indicatorFade = nil
        } else if let event=engine?.indicatorChange {
            indicatorFade = .init(event,at:ProcessInfo.processInfo.systemUptime,rate:prefs.playbackRate)
        } else if origin == nil || indicatorFade?.clearing == true {
            indicatorFade = nil
        }
        seekLastPage = false
        playbackNote = nil
        previewing = false
        clearChoiceFocus()
        page = UUID()
        revealNow = false
        revealUntil = 0
        revealPart = nil
        checkpoint = UUID()
        archivedLive = false
        subpage = 0
        pageCount = 1
        pageLengths = []
        if origin == nil || pace == .skip { needsStageScore = true }
        // The first unread caption owns its entrance. End read-only skip
        // before choosing the transition, without starting the voice early.
        if pace == .skip, !canSkipUnread, !stopped, engine?.atWait != true,
           engine?.index.story.performance == nil, let line, index?.previouslyRead(line.id,visited:visited) != true {
            stopPace()
        }
        if origin == nil, engine?.index.story.performance != nil, !isDemo {
            // Starting, relocating, or restoring cannot inherit a previous
            // scene's effect. A checkpoint contains persistent music only.
            audio.stopSceneEffect()
            if entering { audio.stopScore() }
            else if stopped { audio.playScore(line?.bgm,paths:paths,volume:prefs.musicVolume) }
        }
        if origin != nil || entering || resumingInsert != nil,
           startInsert(from:origin,resuming:resumingInsert) { return }
        if origin != nil || entering, beginEntrance(from:origin) { return }
        presentCaption()
    }

    private func presentCaption() {
        let sounds = stageSound
        stageSound = nil
        let current = line
        // In a register-driven performance the next visible stop can be a
        // menu or the ending. Its commands still precede the stop.
        if stopped || current == nil {
            if var sound = sounds, sound.registerDriven {
                playCues(sound.drain(through:sound.duration,finishing:true))
            }
        }
        guard let line = current, let paths else {
            audio.stopVoice()
            stopPace()
            return
        }
        if stopped {
            let continuation = engine?.awaitingChoice == true ? pendingPace : nil
            stopPace()
            pendingPace=continuation
            audio.stopVoice()
            return
        }
        if engine?.atWait == true {
            // The following caption is unread. Do not mark the caption as
            // visited, start its audio or unlock any variations early.
            if pace == .skip { stopPace() }
            if !isDemo {
                audio.playScore(line.bgm, paths:paths, volume:prefs.musicVolume)
                if line.se == "" { audio.playEffect("", paths:paths, volume:prefs.effectVolume) }
            }
            if prefs.stopOnTurn { audio.stopVoice() }
            playback = nil
            spokenID = nil
            schedule()
            return
        }
        if acceptsPictureGrant, !readingMemory, let mark=engine?.pictureMarker,
           !choiceHistory.contains(mark) {
            choiceHistory.insert(mark)
            // A transition may still have been playing when saveAutomatic
            // ran. Never rely on a subsequent line to persist this grant.
            persistGallerySelections()
        }
        acceptsPictureGrant=false
        // An entrance may finish after saveAutomatic has already committed
        // the new cursor. Queue the read mark at the actual display boundary.
        let alreadyVisited = visited.contains(line.id)
        let wasRead = alreadyVisited || index?.previouslyRead(line.id,visited:visited) == true
        if captionWasRead != wasRead { captionWasRead = wasRead }
        if !alreadyVisited { visited.insert(line.id) }
        recordFrameState(newLine:alreadyVisited ? nil:line.id)
        if pace == .skip && !canSkipUnread && !wasRead { stopPace() }
        if var sound = sounds, pace != .skip || sound.registerDriven {
            playCues(sound.drain(through:sound.duration,finishing:true))
        }
        if pace != .skip {
            if !isDemo {
                let staged = engine?.index.story.performance != nil
                if sounds?.controlsMusic != true, !staged || needsStageScore {
                    audio.playScore(line.bgm, paths:paths, volume: prefs.musicVolume)
                }
                needsStageScore=false
                if sounds?.controlsEffect != true, !staged {
                    audio.playEffect(line.captionEffect, paths:paths, volume: prefs.effectVolume)
                }
            }
            if line.voice?.clean != nil {
                play(line)
            } else if prefs.stopOnTurn || !audio.speaking {
                // A silent caption can end a take, but never becomes the
                // identity of a take. History replay still uses its own line.
                if prefs.stopOnTurn { audio.stopVoice() }
                playback = nil
                spokenID = nil
                soundingID = nil
            }
            if line.insert != nil && index?.insertPlan(for:line) == nil { beginInsert(line) }
        } else {
            needsStageScore=true
            if !isDemo, engine?.index.story.performance == nil {
                skippedScore = SkippedScore(key: line.bgm)
                if line.captionEffect == "" {
                    audio.playEffect("",paths:paths,volume:prefs.effectVolume)
                }
            }
            audio.stopVoice()
            playback = nil
            spokenID = nil
        }
        schedule()
    }

    func previewLine(for speaker: String) -> Dialogue? {
        if let line, line.audioIdentity == speaker, let key = line.voice,
           index?.chineseClips.contains(key) == true { return line }
        if let both = index?.line(index?.chineseSamples[speaker]) { return both }
        if let line, line.audioIdentity == speaker, line.voice != nil { return line }
        if let read = engine?.trail.reversed().compactMap({ $0.atWait == true ? nil : index?.line($0.lineID) }).first(where: {
            $0.audioIdentity == speaker && $0.voice != nil
        }) { return read }
        return index?.line(index?.samples[speaker])
    }

    func play(_ sample: Dialogue, preferred: VoiceLanguage? = nil, originalPitch: Bool = false,
              reportReplay: Bool = false) {
        guard let paths else {
            if reportReplay || panel != nil {
                playbackNote = "语音目录尚未就绪"
                if panel == nil { showNote("语音目录尚未就绪") }
            }
            return
        }
        let requested = preferred ?? prefs.language(for: sample.audioIdentity)
        playback = nil
        spokenID = sample.id
        previewing = panel != nil
        playbackNote = nil
        let cue = index.flatMap { SpeechCue(line:sample, project:$0.story.projectID, language:requested) }
        if panel != nil, !isDemo, !constrained, foreground, !interrupted,
           let cue, cue.permit != nil,
           prefs.effectiveVolume(sample.audioIdentity,channel:sample.voiceChannel,
                                 independent:index?.story.theme?.mix?.independentChannels == true) > 0 {
            audio.prepareReplay(cue,paths:paths)
        }
        audio.speak(sample.voice, paths:isDemo ? nil : paths, speaker:sample.audioIdentity,
                    preference:requested, cue:cue, settings:prefs, channel:sample.voiceChannel, originalPitch:originalPitch) { [weak self] result in
            guard let self, self.spokenID == sample.id else { return }
            self.playback = result
            self.soundingID = result != nil && self.audio.speaking ? sample.id : nil
            guard sample.voice?.clean != nil else { return }
            self.describePlayback(sample, requested:requested, originalPitch:originalPitch)
            if reportReplay, let note = self.playbackNote { self.showNote(note) }
        }
    }

    private func describePlayback(_ sample: Dialogue, requested: VoiceLanguage, originalPitch: Bool) {
        if let playback {
            let shifted = prefs.pitch(for: sample.audioIdentity, language: playback.language) != 0
            if playback.language != requested {
                playbackNote = "本句暂无中文配音，已回退日语原声"
                if sample.localSpeech != nil && requested == .zh {
                    switch audio.localState {
                    case .absent: playbackNote = "未找到端侧语音模型，已播放日语原声"
                    case .invalid: playbackNote = "端侧模型校验或载入失败，已播放日语原声"
                    case .unsupported: playbackNote = "端侧合成需要 iOS 18 或更新系统，已播放日语原声"
                    case .storage: playbackNote = "空间不足，已播放日语原声"
                    case .pressure: playbackNote = "可用内存不足，已播放日语原声"
                    case .checking: playbackNote = "正在准备端侧模型，已播放日语原声"
                    case .constrained: playbackNote = "设备发热或处于低电量模式，已播放日语原声"
                    default: break
                    }
                }
            } else if shifted && !playback.usedPitchUnit && !originalPitch {
                playbackNote = "当前音频输出暂不支持调音，已使用原调"
            } else if previewing {
                let shift = String(format: "%+.1f", playback.semitones)
                playbackNote = "\(playback.language.label)  ·  \(shift) 半音"
            }
        } else if prefs.effectiveVolume(sample.audioIdentity,channel:sample.voiceChannel,
                                        independent:index?.story.theme?.mix?.independentChannels == true) == 0 {
            playbackNote = "配音音量为零"
        } else {
            playbackNote = "本句没有可播放的语音文件"
        }
    }

    var transcriptLine: Dialogue? {
        guard authoredInsert == nil, entrance == nil, engine?.awaitingChoice != true else { return nil }
        return engine?.transcriptLine
    }
    var replayCue: Dialogue? {
        guard authoredInsert == nil, entrance == nil else { return nil }
        return engine?.replayCue
    }

    func replay() {
        guard let cue = replayCue else { showNote("本段还没有可重播的配音"); return }
        if line?.id != cue.id {
            let name = cue.speaker(in:prefs.subtitles).clean ?? "旁白"
            showNote("重播最近配音 · " + name)
        }
        replay(cue)
    }

    /// The transcript can be open while navigation is locked. Play the exact
    /// selected cue without committing a rewind or changing the current page.
    func replay(_ sample: Dialogue) {
        guard foreground, !interrupted, !workspacePaused else { return }
        // A late tap must not cancel a paused take that still owns the resume point.
        if (authoredInsert != nil || entrance != nil) && sample.id == line?.id {
            let wasRead = panel == .history && engine?.trail.contains {
                $0.lineID == sample.id && $0.atWait != true && $0.choiceLabels == nil
            } == true
            guard wasRead else { return }
        }
        guard sample.voice?.clean != nil else { showNote("本句没有配音"); return }
        let wasSkipping = pace == .skip
        let needsScore = skippedScore == nil
        stopPace()
        if wasSkipping {
            if !isDemo && needsScore { restoreScore() }
            prepareSpeech()
        }
        play(sample, reportReplay:panel == nil)
    }

    func toggleAutomatic() {
        guard canRead, foreground, !interrupted, !workspacePaused else { return }
        if pace == .automatic { stopPace(); return }
        let wasSkipping = pace == .skip
        let needsScore = skippedScore == nil
        stopPace()
        pace = .automatic
        if authoredInsert != nil { resumeInsert(); return }
        if entrance != nil { return }
        if wasSkipping {
            if !isDemo && needsScore { restoreScore() }
            prepareSpeech()
        }
        // Dismissing settings or a previous manual replay can leave a silent
        // current line. Resume on that very cue, without doubling live audio.
        if let line, line.voice?.clean != nil,
           !audio.speaking || spokenID != line.id {
            play(line)
        }
        schedule()
    }

    private var canSkipUnread: Bool {
        prefs.skipUnread || (skipSource.held && readerFeatures.forceSkipUnread == true)
    }

    private func resumeMode(_ proposed: Pace?) -> Pace? {
        guard let proposed else { return nil }
        switch proposed {
        case .automatic: return prefs.option(.resumeAutomatic,for:readerFeatures) ? .automatic : nil
        case .skip where skipSource == .button:
            return prefs.option(.resumeSkip,for:readerFeatures) ? .skip : nil
        default: return nil
        }
    }

    func beginSkip(source: SkipSource = .button) {
        guard canRead, foreground, !interrupted, !workspacePaused else { return }
        stopPace()
        skipSource = source
        audio.stopVoice()
        if engine?.index.story.performance != nil { audio.stopSceneEffect() }
        if authoredInsert == nil { cancelInsert() }
        pace = .skip
        if entrance != nil { finishEntrance() }
        audio.cancelPreload()
        if authoredInsert != nil { resumeInsert(); return }
        schedule()
    }

    private func flushSkippedScore() {
        guard let pending = skippedScore, foreground, !interrupted else { return }
        skippedScore = nil
        guard !isDemo, engine != nil, let paths else { return }
        audio.playScore(pending.key, paths:paths, volume:prefs.musicVolume)
    }

    func stopPace() {
        flushSkippedScore()
        pendingPace = nil
        skipSource = .button
        keySkip.reset()
        autoTask?.cancel()
        autoTask = nil
        if pace != .manual {
            pace = .manual
            if authoredInsert != nil { resumeInsert() }
        }
    }

    /// An explicit pause leaves the current cue on screen. Transitions and
    /// backgrounding still use stopPace() so they never restart playback.
    func pauseReading() {
        if pace == .skip { endSkip() }
        else { stopPace() }
    }

    func endSkip() {
        guard pace == .skip else { return }
        defer { prepareSpeech() }
        let needsScore = skippedScore == nil
        stopPace()
        guard authoredInsert == nil else { return }
        if let line, let paths, !isDemo {
            if needsScore { audio.playScore(line.bgm, paths:paths, volume: prefs.musicVolume) }
            play(line)
        }
    }

    private func schedule() {
        autoTask?.cancel()
        guard canRead, entrance == nil, insertStep == nil, authoredInsert == nil, let line, pace != .manual else { return }
        let instant = pace == .skip
        guard instant || !waitingForCaption else { return }
        let ticket = page
        let part = subpage
        let third = readerFeatures.messageStyle != nil
        let estimate: Double
        if instant { estimate = 0.075 }
        else if revealNow || prefs.reducedMotion { estimate = 0 }
        else if revealPart == part {
            estimate = max(0,revealUntil - ProcessInfo.processInfo.systemUptime)
        } else if pageTimings.indices.contains(part) {
            estimate = pageTimings[part].duration
        } else if third {
            // The view will refine this once it measures phone or tablet rows.
            let languages = [line.primary(in:prefs.subtitles),line.secondary(in:prefs.subtitles)]
            let rows = languages.compactMap { $0 }.flatMap(CaptionTiming.unwrappedRows)
            estimate = CaptionTiming(rows:rows,preferences:prefs,features:readerFeatures).duration
        } else {
            let length = pageLengths.indices.contains(part) ? pageLengths[part] : line.primary(in:prefs.subtitles).count
            estimate = Double(max(0,length)) * prefs.typeDelay / (1_000 * prefs.playbackRate)
        }
        let wait = prefs.autoWait(for:readerFeatures) / (1_000 * prefs.playbackRate)
        // An instantaneous page with no wait still has a presentation tick.
        let delay = third && estimate == 0 && wait == 0
            ? 1 / (CaptionTiming.ticksPerSecond * prefs.playbackRate) : estimate
        let cueID = line.voice?.clean == nil ? nil : line.id
        autoTask = Task { @MainActor [weak self] in
            do {
                if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                guard !Task.isCancelled, let self, self.page == ticket, self.subpage == part,
                      self.canRead, self.foreground, !self.interrupted else { return }
                if !instant {
                    var remaining = wait
                    // Hidden captions bypass pagination in advance(). Wait here
                    // even when the last visible layout had unread subpages.
                    if (self.dialogueHidden || part + 1 >= self.pageCount) && self.audio.speaking {
                        // Carried speech overlaps the wait. For the third title the
                        // current line starts its entire wait after its voice ends.
                        let ownCue = cueID != nil && self.spokenID == cueID
                        let started = ownCue && (self.playback != nil || self.soundingID == cueID)
                        let since = ProcessInfo.processInfo.systemUptime
                        await self.audio.awaitSpeech()
                        try Task.checkCancellation()
                        if ownCue {
                            if !third && (started || (self.spokenID == cueID && self.playback != nil)) {
                                remaining = 0
                            }
                        } else {
                            remaining = max(0, wait - (ProcessInfo.processInfo.systemUptime - since))
                        }
                    }
                    if remaining > 0 { try await Task.sleep(nanoseconds:UInt64(remaining * 1_000_000_000)) }
                }
                guard !Task.isCancelled, self.page == ticket, self.subpage == part,
                      self.entrance == nil, self.insertStep == nil, self.authoredInsert == nil, self.canRead,
                      self.foreground, !self.interrupted else { return }
                self.advance(byTimer: true)
            } catch { }
        }
    }

    private func saveAutomatic(force: Bool) {
        if engine?.finished == true && engine?.cursor.recall != nil { return }
        guard let journal, var snapshot = takeSnapshot() else { return }
        // A gallery visit owns exactly one numbered autosave. It must not
        // replace the primary checkpoint, even if the application is killed.
        var destination=0
        if engine?.originalRecall == true {
            do {
                if recallSlot==nil { recallSlot=try SaveBank(profile:journal.profile).newSlot(in:slots) }
                guard let slot=recallSlot else { return }
                destination=slot
            } catch { report(error); return }
        } else if let previous = slots[0], previous.checkpoint == snapshot.checkpoint {
            snapshot = previous
        }
        snapshot.automatic = true
        slots[destination] = destination==0 || isDemo ? snapshot : snapshot.shortRecord
        guard !isDemo else { return }
        let selections: Set<String>? = selectionsDirty ? choiceHistory : nil
        selectionsDirty=false
        journal.submit(snapshot, destination:destination, choices:selections, force:force) { [weak self] in
            guard let self, self.journal === journal else { return }
            self.showNote("自动存档失败，请检查可用空间")
        }
    }

    func activityChanged(_ active: Bool) {
        if !active { clearChoiceFocus() }
        if active {
            refreshRenderer()
            if !foreground {
                if let paths { audio.configureVoice(paths: paths) }
                readSettings(explicit: false)
            }
        }
        foreground = active
        if active && !interrupted {
            guard !workspacePaused else { return }
            // Install the new track while the driver is still paused. It must
            // not briefly resume the old song when returning to the app.
            flushSkippedScore()
            audio.resume()
            if entrance != nil { resumeEntrance() }
            if authoredInsert != nil { resumeInsert() }
            prepareSpeech()
        } else {
            stopPace()
            suspendEntrance()
            if authoredInsert != nil { suspendInsert() } else { cancelInsert() }
            releaseSpareAudio()
            sampleAuditionActive = false
            audio.pause()
            settingsFile?.flushPending()
            if !transferring {
                saveAutomatic(force: true)
                if isDemo || journal == nil { writer.sync {} }
                else { _ = synchronizeReadHistory() }
            }
        }
    }

    func audioInterrupted(_ event: Notification) {
        defer { prepareSpeech() }
        guard let value = event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: value) else { return }
        if type == .began {
            interrupted = true
            sampleAuditionActive = false
            suspendEntrance()
            if authoredInsert != nil { suspendInsert() } else { cancelInsert() }
            audio.pause()
            stopPace()
        } else {
            interrupted = false
            let raw = event.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: raw).contains(.shouldResume)
            if !shouldResume {
                // A call can end while the app is still backgrounded. Do not
                // let the next active notification resurrect its old cues.
                let cancelledPreview = previewing && audio.speaking
                audio.stopAll()
                // Cancelling a ticket also discards its pending preparation
                // callback. Clear only that live preview, preserving feedback
                // from an already completed or failed attempt.
                if cancelledPreview {
                    previewing = false
                    spokenID = nil
                    playback = nil
                    playbackNote = nil
                }
                skippedScore = nil
                clearEntrance()
                needsStageScore=true
            }
            if foreground && !workspacePaused {
                flushSkippedScore()
                audio.resume()
                if shouldResume { resumeEntrance() }
                if authoredInsert != nil { resumeInsert() }
            }
        }
    }

    func showNote(_ message: String) {
        noteTask?.cancel()
        note = message
        noteTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 2_200_000_000) } catch { return }
            self?.note = nil
        }
    }

    func report(_ error: Error) {
        stopPace()
        panels.dismiss()
        alert = error.localizedDescription
    }

    func haptic() {
        if prefs.haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    }
}
