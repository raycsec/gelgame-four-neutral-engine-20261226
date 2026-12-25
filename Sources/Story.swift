import Foundation

/// Pure data structures. Content never contains native code, TJS, or executable expressions.
struct Story: Decodable {
    let id: String?
    let title: String?
    let subtitle: String?
    let start: String?
    var scenes: [SceneBook]
    var flow: Flow?
    let toggles: [ScriptSetting]?
    let theme: ThemeSpec?
    let canvas: CanvasSpec?
    var performance: StageTable?
    /// Equivalent authored stops can share the prior-read indication. Their
    /// stable IDs remain separate everywhere that records actual navigation.
    var sharedReadGroups: [[String]]?
    var stageSize: CanvasSpec { canvas ?? .standard }

    /// The album can preview optional artwork independently from story choices.
    /// Only toggles are applied when the player resumes a save.
    var documentSwitches: [ScriptSetting] { (toggles ?? []) + (theme?.galleryToggles ?? []) }
    /// The original replay controller copies only its declared inputs before the
    /// first instruction. Subsequent in-script assignments belong to the visit.
    var recallSwitches: [ScriptSetting] {
        let extra = Set(theme?.recallGalleryFlags ?? [])
        return (toggles ?? []) + (theme?.galleryToggles ?? []).filter { extra.contains($0.flag) }
    }
    var catalogueSwitches: [ScriptSetting] {
        guard let custom = theme?.galleryToggles else { return toggles ?? [] }
        let shared = Set(theme?.sharedGalleryFlags ?? [])
        return (toggles ?? []).filter { shared.contains($0.flag) } + custom
    }

    static func validID(_ id: String) -> Bool {
        id.range(of: #"^[a-z0-9][a-z0-9._-]{0,95}$"#, options: .regularExpression) != nil
            && !id.contains("\n")
    }

    /// Implicit IDs are only for early examples. Authors should specify a stable explicit story.id.
    var projectID: String {
        if let id { return id }
        let identity = (title ?? "") + "|" + scenes.map(\.id).joined(separator: "|")
        var value: UInt64 = 14695981039346656037
        for byte in identity.utf8 { value = (value ^ UInt64(byte)) &* 1099511628211 }
        return "legacy-" + String(value, radix: 16)
    }
}

/// Optional, data-only staff messages. Coordinates refer to the original
/// 1280 by 720 plate and three-state buttons have a 256 by 240 cell.
struct StaffMenuSpec: Decodable, Sendable {
    struct Item: Decodable, Sendable {
        enum Kind: String, Decodable, Sendable { case message, hint }
        let kind: Kind
        let button: String
        let page: String
        let x: Int
        let y: Int
    }
    let music: String
    let entry: String
    let background: String
    let back: String
    let exit: String
    let rows: [Int]
    let items: [Item]

    func valid(sprites: [String:String], tracks: [String]) -> Bool {
        guard !music.isEmpty, tracks.contains(music),
              (1...3).contains(rows.count), rows.allSatisfy({ (1...5).contains($0) }),
              rows.reduce(0,+) == items.count else { return false }
        let keys = [entry,background,back,exit] + items.flatMap { [$0.button,$0.page] }
        guard Set(keys).count == keys.count,
              keys.allSatisfy({ !$0.isEmpty && sprites[$0]?.isEmpty == false }) else { return false }
        var index=0, top=0
        for count in rows {
            let y=items[index].y
            guard y >= top, y <= 480 else { return false }
            var left=0
            for item in items[index..<(index+count)] {
                guard item.x >= left, item.x <= 1024, item.y == y,
                      y >= 72 || item.x + 256 <= 1112 else { return false }
                left=item.x+256
            }
            index+=count
            top=y+240
        }
        return true
    }
}

/// Per-title capabilities. Presence opts in. Empty objects keep the engine's
/// existing fallback when a title's original default has not been confirmed.
struct ReaderFeatures: Decodable, Sendable, Equatable {
    struct Confirmations: Decodable, Sendable, Equatable {
        var save: Bool?
        var load: Bool?
        var quickSave: Bool?
        var quickLoad: Bool?
    }
    struct Continuation: Decodable, Sendable, Equatable {
        var automatic: Bool?
        var skip: Bool?
    }
    struct Switch: Decodable, Sendable, Equatable {
        var initial: Bool?
    }
    var independentConfirmations: Confirmations?
    var forceSkipUnread: Bool?
    var messageWindowKeys: Bool?
    var resumeAfterChoice: Continuation?
    var animations: Switch?
    var fades: Switch?
    // Derived from a verified source counter, never a user-supplied switch.
    fileprivate(set) var countdown = false
    /// Only titles with an authored MESSAGEWINDOW profile opt into these
    /// initial values. Existing reader documents retain their layout values.
    struct MessageStyle: Sendable, Equatable {
        let opacity: Double
        let readRGB: UInt32
        static let third = Self(opacity:Double(0xd9)/255,readRGB:0xff00ff)
    }
    fileprivate(set) var messageStyle: MessageStyle?
    private enum CodingKeys: String, CodingKey {
        case independentConfirmations, forceSkipUnread, messageWindowKeys, resumeAfterChoice, animations, fades
    }

    enum Option: String, CaseIterable, Sendable {
        case resumeAutomatic, resumeSkip, animations, fades, countdown
        var fallback: Bool { self == .animations || self == .fades }
    }
    func initial(_ option: Option) -> Bool? {
        switch option {
        case .resumeAutomatic: return resumeAfterChoice.map { $0.automatic ?? option.fallback }
        case .resumeSkip: return resumeAfterChoice.map { $0.skip ?? option.fallback }
        case .animations: return animations.map { $0.initial ?? option.fallback }
        case .fades: return fades.map { $0.initial ?? option.fallback }
        case .countdown: return countdown ? false : nil
        }
    }
}

struct ThemeSpec: Decodable {
    var readerFeatures: ReaderFeatures?
    var mobileInterface: String?
    var thirdInterface: Bool { style == "original" && mobileInterface == "third" }
    var staffMenu: StaffMenuSpec?
    let style: String?
    let titleArt: String?
    let messageArt: String?
    let slotArt: String?
    let stripArt: String?
    let choiceArt: String?
    let titleBgm: String?
    let menu: [String: String]?
    let sprites: [String: String]?
    let backdrops: [String]?
    let tracks: [String]?
    var cover: CoverProfile?
    var creditPages: [String]?
    var presentation: CardPresentation?
    var insertPlans: [String:InsertPlan]?
    var navigation: NavigationTable?
    // Books with chapter entries and no authored important markers must
    // not advertise a distinct jump to an unmarked story beat.
    var usesChapterNavigation: Bool { thirdInterface && navigation == nil }
    var backdropLabels: [String]?
    // Picker art only. These paths never become layers in a rendered scene.
    var backdropIndex: [String:String]?
    var pictureIndex: [String:String]?
    var guide: [GuidePage]?
    var settingsHelp: [SettingsHint]?
    var intro: IntroFilm?
    var cast: [PortraitSet]?
    var portraitAtlas: PortraitAtlas?
    var mix: InitialMix?
    var sampleEffect: String?
    /// A short confirmation cue for the third title's six original menu actions.
    var titleEffect: String?
    /// An ordered list of original launch takes. Repetitions are weights.
    var launchVoices: [String]?
    var launchTiming: LaunchTiming?
    var voicePreview: String?
    var extrasBgm: String?
    var creditsBgm: String?
    var pictures: [PicturePlate]?
    var galleryToggles: [ScriptSetting]?
    var sharedGalleryFlags: [Int]?
    var recallGalleryFlags: [Int]?
    var controls: ControlAtlas?
    var sourceLayers: [String]?
    var sourceLayerIndex: [String:String]?
    var sourceLayerOriginals: [String:String]?
    var archiveCards: [ArchiveCard]?
    var archiveCompositions: [ArchiveComposition]?
    var listening: [ListeningClip]?
    var standingShift: Double?
    var centreFront: Bool?
    var choicePrompts: [String:[String]]?
    var recalls: [RecallItem]?
    var recallDelayMS: Int?
}

struct NavigationTable: Decodable, Sendable {
    /// Indices are executable program counters, including tests and assignments.
    let paragraph:Set<Int>
    let important:Set<Int>
    let cancelSkip:Set<Int>
    let rewind:[Int:String]
    let exceptFrom:[Int:Int]
    /// Scenes entered through a main-story command that disables manual
    /// save/load and long jumps. Independent entry bypasses that command.
    let endingLocks:Set<String>?

    func valid(_ code:[Instruction], entries:[String:Int]) -> Bool {
        guard !paragraph.isEmpty, paragraph==Set(entries.values),
              (endingLocks ?? []).isSubset(of:entries.keys),
              Set(rewind.values).count==rewind.count,
              rewind.values.allSatisfy({ $0.clean != nil && $0.utf8.count<=256 && entries[$0] != nil }),
              [paragraph,important,cancelSkip,Set(rewind.keys)].allSatisfy({ pcs in
                  pcs.allSatisfy({ code.indices.contains($0) })
              }) else { return false }
        for (pc,source) in exceptFrom {
            guard rewind[pc] != nil, code.indices.contains(source), code[source].target==pc else { return false }
        }
        return true
    }
}

/// A score fade after the last page can be paused independently of device uptime.
struct CreditFade: Equatable, Sendable {
    let duration: TimeInterval
    private(set) var remaining: TimeInterval
    private var since: TimeInterval?

    init(milliseconds: Int) {
        duration = Double(min(120000,max(0,milliseconds))) / 1000
        remaining = duration
    }

    mutating func resume(at now: TimeInterval) -> TimeInterval {
        if since == nil, remaining > 0 { since = now }
        return remaining
    }

    mutating func pause(at now: TimeInterval) {
        if let since { remaining = max(0, remaining - max(0, now-since)) }
        since = nil
    }

    mutating func finish() { remaining = 0; since = nil }
    var fraction: Double { duration > 0 ? remaining / duration : 0 }
}

struct CardPresentation: Decodable, Sendable {
    let fadeMS: Int
    let openingMS: [Int]
    let creditsMS: [Int]
    let creditEdges: [String:[String]]
    let creditEndKeys: [String:[Int]]
    var musicFadeMS: Int?
    func duration(opening: Bool) -> Int {
        let values=opening ? openingMS : creditsMS
        let tail = opening ? 0 : (musicFadeMS ?? 0)
        return values.reduce(0,+) + max(0,2*values.count - (opening ? 1 : 0))*fadeMS + tail
    }
    func eligible(_ cursor: Cursor) -> Bool {
        guard !cursor.ended, cursor.recall==nil, cursor.unavailable != true, cursor.atWait != true,
              let id=cursor.lineID, cursor.choiceLabels==nil else { return false }
        return creditEdges[id] != nil || creditEndKeys[id] != nil
    }
    func crosses(_ previous: Cursor, _ destination: Cursor) -> Bool {
        guard eligible(previous), let id=previous.lineID,
              destination.recall==nil, destination.unavailable != true else { return false }
        if destination.ended {
            guard let key=destination.stopKey else { return false }
            return creditEndKeys[id]?.contains(key)==true
        }
        guard let line=destination.lineID else { return false }
        return creditEdges[id]?.contains(line)==true
    }
}

/// Sprite names belong to the current story. Only indices into its own art,
/// chapters and pose tables are accepted. There is no embedded script.
struct ControlAtlas: Decodable, Sendable {
    struct Position: Decodable, Sendable, Hashable {
        let actorIndex: Int
        let poseIndex: Int
    }
    struct Selection: Decodable, Sendable {
        let normal: [Position]
        let large: [Position]
    }
    struct Alternative: Decodable, Sendable {
        let slot: String
        let flag: Int
    }
    /// Original per-title progress persists independently of story variables.
    /// Its markers share the append-only selection history but cannot match
    /// the numeric "stop.choice" keys of a menu.
    struct Unlock: Decodable, Sendable {
        let flag: Int
        var from: String?
        var to: String?
        var stopKeys: [Int]?
        var marker: String { "@control.\(flag)" }
        func matches(_ origin: Cursor, _ next: Cursor) -> Bool {
            guard !origin.ended, origin.recall == nil, next.recall == nil, !origin.independent,
                  origin.atWait != true, origin.unavailable != true, next.unavailable != true else { return false }
            if let stopKeys, let stop = next.stopKey { return next.ended && stopKeys.contains(stop) }
            guard let from, let to else { return false }
            return !next.ended && origin.lineID==from && next.lineID==to
        }
    }
    /// Original title selector available only after the configured completion event.
    /// Areas are measured in the source canvas. Selection is a local preview until confirmation.
    struct LaunchChoice: Decodable, Sendable {
        struct Entry: Decodable, Sendable {
            let label, plate, active: String
            let area: [Int]
        }
        let gate, flag, width, height: Int
        let items: [Entry]
        let confirm: [Int]
        func validates(_ sprites: [String:String]) -> Bool {
            guard (1...999_999_999).contains(gate), (1...999_999_999).contains(flag), gate != flag,
                  (1...8192).contains(width), (1...8192).contains(height), (2...16).contains(items.count)
            else { return false }
            func inside(_ a: [Int]) -> Bool {
                a.count == 4 && (0..<width).contains(a[0]) && (0..<height).contains(a[1])
                && (1...width-a[0]).contains(a[2]) && (1...height-a[1]).contains(a[3])
            }
            guard inside(confirm), items.allSatisfy({ entry in
                inside(entry.area) && entry.label.clean != nil && entry.label.count <= 80
                && sprites[entry.plate].map(MediaPaths.validGraphic) == true
                && sprites[entry.active].map(MediaPaths.validGraphic) == true
            }) else { return false }
            let rectangles = items.map { $0.area } + [confirm]
            for i in rectangles.indices {
                let left = rectangles[i]
                for right in rectangles.dropFirst(i + 1) {
                    if left[0] < right[0] + right[2] && right[0] < left[0] + left[2] &&
                        left[1] < right[1] + right[3] && right[1] < left[1] + left[3] { return false }
                }
            }
            return true
        }
        func apply(_ index: Int, unlocked: Set<Int>, to flags: inout [Int:Int]) -> Bool {
            guard unlocked.contains(gate), items.indices.contains(index) else { return false }
            flags[gate] = 1
            flags[flag] = index
            return true
        }
    }
    struct PictureEvent: Decodable, Sendable {
        var regular: String?
        var matching: String?
        var flag: Int?
        var value: Int?

        func marker(flags: [Int:Int]) -> String? {
            let matches = flag.map { flags[$0,default:0] == value } ?? false
            return (matches ? matching : regular).map { "@picture." + $0 }
        }
    }
    struct PictureCount: Decodable, Sendable {
        struct Part: Decodable, Sendable {
            let key: String
            let indices: [Int]
            var steps: [Int]?
            var marker: String { "@picture." + key }
        }
        let position: Int
        let groups: [Part]
    }
    struct PictureGroup: Decodable, Sendable {
        let title: String
        let slot: String
        let cards: [[Int]]
        var progress: [PictureCount]?
        var indices: [Int] { cards.flatMap { $0 } }
    }
    /// An authored picture can be shown and replaced before the next line.
    /// Match the actual register writes, including repeated pictures with
    /// different source identities, instead of guessing from the stopped frame.
    struct PictureRegister: Decodable, Sendable {
        let flag: Int
        let keys: [String]
        func marker(value: Int) -> String? {
            guard value > 0, value <= keys.count else { return nil }
            return "@picture." + keys[value - 1]
        }
        var markers: Set<String> { Set(keys.map { "@picture." + $0 }) }

        func valid(in code: [Instruction]) -> Bool {
            var assigned = Set<Int>()
            for op in code {
                if op.add == flag { return false }
                guard op.set == flag else { continue }
                guard let value = op.value, (0...keys.count).contains(value) else { return false }
                if value > 0 { assigned.insert(value) }
            }
            return assigned.count == keys.count
        }
    }
    let cells: [String:Int]
    /// Single-state width and height before the three source states are joined.
    var sizes: [String:[Int]]?
    var alternatives: [String:Alternative]?
    var unlocks: [Unlock]?
    var launchChoice: LaunchChoice?
    var recallGroupSizes: [Int]?
    var standing: [Selection]?
    struct Hair: Decodable, Sendable {
        let actorIndex: Int
        let poseIndex: Int
        let hairPoseIndex: Int
    }
    var standingHair: [Hair]?
    var standingBackgrounds: [[Int]]?
    var standingExpressions: [[Int]]?
    var posePageSize: Int?
    var expressionPageSize: Int?
    var pictures: [PictureGroup]?
    var pictureMarks: [String:PictureEvent]?
    var pictureRegister: PictureRegister?
    var recallModeFlag: Int?
    var tipsReturn: [Int]?

    func key(_ base: String, with flags: Set<Int>) -> String {
        guard let other=alternatives?[base], flags.contains(other.flag) else { return base }
        return other.slot
    }
    func valid(in theme: ThemeSpec) -> Bool {
        let sprites=theme.sprites ?? [:]
        if let tipsReturn {
            guard tipsReturn.count == 4, tipsReturn[0]>=0, tipsReturn[1]>=0,
                  tipsReturn[0]<tipsReturn[2], tipsReturn[1]<tipsReturn[3],
                  tipsReturn[2]<=1280, tipsReturn[3]<=720,
                  let plain=sprites["chronicleTips"], let pressed=sprites["chronicleTipsActive"],
                  plain != pressed, MediaPaths.validGraphic(plain), MediaPaths.validGraphic(pressed)
            else { return false }
        }
        if let recallModeFlag {
            guard (1...999_999_999).contains(recallModeFlag), theme.recalls?.isEmpty==false,
                  pictureRegister?.flag != recallModeFlag else { return false }
        }
        if theme.thirdInterface {
            guard let sizes, sizes.count == cells.count,
                  cells.allSatisfy({ key, count in
                      guard count == 3, let size=sizes[key], size.count == 2 else { return false }
                      return (1...2730).contains(size[0]) && (1...8192).contains(size[1])
                          && size[0]*3*size[1] < 16_000_000
                  }) else { return false }
        }
        guard cells.count<=768, (unlocks?.count ?? 0)<=768, (standing?.count ?? 0)<=512,
              cells.allSatisfy({ key, count in
            key.clean != nil && [1,3,4].contains(count) && sprites[key].map(MediaPaths.validGraphic)==true
        }) else { return false }
        for (key,other) in alternatives ?? [:] {
            guard cells[key] != nil, cells[key]==cells[other.slot], alternatives?[other.slot]==nil,
                  (0...999_999_999).contains(other.flag) else { return false }
        }
        var flags=Set((alternatives ?? [:]).values.map(\.flag))
        if let launchChoice {
            guard launchChoice.validates(sprites),
                  unlocks?.contains(where:{ $0.flag == launchChoice.gate && $0.stopKeys != nil }) == true
            else { return false }
            flags.insert(launchChoice.gate)
        }
        for unlock in unlocks ?? [] {
            guard flags.contains(unlock.flag) else { return false }
            if let ends=unlock.stopKeys {
                guard !ends.isEmpty, ends.count<=4096, Set(ends).count==ends.count, ends.allSatisfy({ $0>=0 }),
                      unlock.from==nil && unlock.to==nil else { return false }
            } else if unlock.from?.clean == nil || unlock.to?.clean == nil { return false }
        }
        let items=theme.recalls ?? []
        if let sizes=recallGroupSizes {
            var offset=0
            var names=Set<String>()
            for (i,count) in sizes.enumerated() {
                guard (1...4096).contains(count), offset+count<=items.count,
                      cells["recallGroup_\(i)"] != nil || cells["galleryGroup_\(i)"] != nil,
                      names.insert(items[offset].group).inserted else { return false }
                for row in offset..<(offset+count) {
                    guard items[row].group == items[offset].group, cells["recallRow_\(row)"] != nil else { return false }
                }
                offset += count
            }
            guard offset==items.count else { return false }
        }
        let cast=theme.cast ?? []
        guard (1...128).contains(posePageSize ?? 10), (1...128).contains(expressionPageSize ?? 28),
              (standingHair?.count ?? 0)<=32768, (standingBackgrounds?.count ?? 0)<=4096 else { return false }
        var paired=Set<Position>()
        for option in standingHair ?? [] {
            guard cast.indices.contains(option.actorIndex),
                  cast[option.actorIndex].poses.indices.contains(option.poseIndex),
                  cast[option.actorIndex].poses.indices.contains(option.hairPoseIndex),
                  option.poseIndex != option.hairPoseIndex,
                  paired.insert(Position(actorIndex:option.actorIndex,poseIndex:option.poseIndex)).inserted else { return false }
        }
        for page in standingBackgrounds ?? [] {
            guard !page.isEmpty, page.count<=128,
                  page.allSatisfy({ theme.backdrops?.indices.contains($0)==true }) else { return false }
        }
        if let pages=standingBackgrounds {
            guard pages.flatMap({ $0 }).sorted()==Array((theme.backdrops ?? []).indices) else { return false }
        }
        if let order=standingExpressions {
            guard order.count==cast.count else { return false }
            for i in order.indices where order[i].sorted() != Array(cast[i].faces.indices) { return false }
        }
        for (i,list) in (standing ?? []).enumerated() {
            guard cells["standingGroup_\(i)"] != nil else { return false }
            for set in [list.normal,list.large] {
                guard set.count<=4096 && set.allSatisfy({ pos in
                    cast.indices.contains(pos.actorIndex) && cast[pos.actorIndex].poses.indices.contains(pos.poseIndex)
                }) else { return false }
            }
        }
        let count=theme.pictures?.count ?? 0
        guard (pictures?.count ?? 0)<=256 else { return false }
        if let register=pictureRegister {
            guard theme.thirdInterface, register.flag == 60126, (1...32768).contains(count),
                  register.keys.count == count, Set(register.keys).count == count,
                  pictureMarks?.isEmpty != false else { return false }
        }
        var collectionKeys = Set<String>()
        var pageSlots = Set<String>()
        for group in pictures ?? [] {
            let indices = group.indices
            if pictureRegister != nil {
                guard group.slot.clean != nil, group.slot.utf8.count<=96,
                      pageSlots.insert(group.slot).inserted, group.progress != nil else { return false }
            } else if cells[group.slot] == nil { return false }
            guard group.title.clean != nil, group.title.count<=96,
                  !indices.isEmpty, group.cards.allSatisfy({ !$0.isEmpty }),
                  indices.count<=count, indices.allSatisfy({ (0..<count).contains($0) }),
                  Set(indices).count==indices.count else { return false }
            guard let progress=group.progress else { continue }
            guard progress.count == group.cards.count, progress.count <= 20 else { return false }
            var occupied = Set<Int>()
            for (card, expected) in zip(progress,group.cards) {
                guard (0..<20).contains(card.position), occupied.insert(card.position).inserted,
                      !card.groups.isEmpty, card.groups.count <= expected.count else { return false }
                var owner = [Int:String](), order = [Int](), size = 0
                for part in card.groups {
                    guard part.key.utf8.count == 16,
                          part.key.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                          collectionKeys.insert(part.key).inserted, !part.indices.isEmpty,
                          part.indices.count <= 32768 - size else { return false }
                    if let register=pictureRegister {
                        guard part.indices.count==1, let i=part.indices.first,
                              register.keys.indices.contains(i), register.keys[i]==part.key,
                              part.steps == nil else { return false }
                    }
                    size += part.indices.count
                    if let steps=part.steps {
                        guard steps.count==part.indices.count, let plates=theme.pictures else { return false }
                        var totals=[Int:Int]()
                        for (i,length) in zip(part.indices,steps) {
                            guard plates.indices.contains(i),(0...64).contains(length) else { return false }
                            totals[i,default:0]+=length
                        }
                        for (i,length) in totals where length != (plates[i].details?.count ?? 0) { return false }
                    }
                    for i in part.indices {
                        if let key=owner[i] {
                            guard key == part.key else { return false }
                        } else { owner[i]=part.key; order.append(i) }
                    }
                }
                guard order == expected else { return false }
            }
        }
        let grants = pictureMarks ?? [:]
        guard grants.count <= 250_000 else { return false }
        if let register=pictureRegister { return Set(register.keys)==collectionKeys }
        if !collectionKeys.isEmpty {
            guard sprites["galleryPending"] != nil,
                  (0..<20).allSatisfy({ sprites["galleryClosed_\($0)"] != nil &&
                                        sprites["galleryCounter_\($0)"] != nil }) else { return false }
        }
        var reached = Set<String>()
        for event in grants.values {
            guard event.regular != nil || event.matching != nil else { return false }
            if let flag=event.flag, let value=event.value {
                guard (-999999999...999999999).contains(flag),
                      (-999999999...999999999).contains(value) else { return false }
            } else if event.flag != nil || event.value != nil || event.matching != nil { return false }
            if let key=event.regular { reached.insert(key) }
            if let key=event.matching { reached.insert(key) }
        }
        return reached == collectionKeys
    }
}

/// Replays reuse the book's compiled instructions. Only the entry flags and
/// bounded chapter calls differ. No separate script interpreter is involved.
struct RecallItem: Decodable, Identifiable, Sendable {
    let id: String
    let group: String
    let number: Int
    let chapters: [String]
    let flags: [Int:Int]
}
/// Album slots can intentionally address the same chapter. A new grant
/// belongs to the script's actual entry, never its display name or page.
struct RecallLedger: Sendable {
    let modeFlag:Int
    let entries:[Int:String]
    let slots:[String:String]
    let markers:Set<String>

    init(mode:Int, items:[RecallItem], positions:[String:Int], code:[Instruction]) throws {
        var registry=[Int:String]()
        var aliases=[String:String]()
        let signature=[FlagTest(flag:mode,op:"==",value:0)]
        guard !items.isEmpty, !code.contains(where:{ $0.set==mode || $0.add==mode }) else {
            throw ReaderError.operation(0)
        }
        for item in items {
            guard item.chapters.count==1, let chapter=item.chapters.first,
                  let pc=positions[chapter], code.indices.contains(pc), item.flags[mode]==1,
                  code[pc].target != nil, code[pc].tests==signature else { throw ReaderError.target(item.id) }
            let key="@recall."+chapter
            guard registry[pc].map({ $0==key }) ?? true,
                  aliases.updateValue(key,forKey:item.id)==nil else { throw ReaderError.target(item.id) }
            registry[pc]=key
        }
        modeFlag=mode
        entries=registry
        slots=aliases
        markers=Set(registry.values)
    }
}

struct RecallPosition: Codable, Equatable, Sendable {
    let id: String
    var segment = 0
}
struct RecallProgram: Sendable {
    let item: RecallItem
    let ranges: [ClosedRange<Int>]
    var route: ChapterRoute? = nil
    func range(_ position: RecallPosition) -> ClosedRange<Int>? {
        guard position.id == item.id, ranges.indices.contains(position.segment) else { return nil }
        return ranges[position.segment]
    }
}

/// One-based opening card and a cue offset measured after the card fades in.
/// Missing timing preserves the older projects' existing presentation.
struct LaunchTiming: Decodable, Sendable {
    let card: Int
    let delayMS: Int
    let holdsMS: [Int]
    var valid: Bool {
        (1...32).contains(holdsMS.count) && (1...holdsMS.count).contains(card) &&
        holdsMS.allSatisfy { (1...120000).contains($0) } &&
        (0..<holdsMS[card-1]).contains(delayMS)
    }
}

/// Published source takes live outside the voice lookup for a dialogue.
/// They can never be substituted for an actor or for an unrelated scene.
struct ListeningClip: Decodable, Sendable, Identifiable {
    /// Older titles keep library recordings under SE. An explicit Japanese
    /// source is never resolved against SE or a translated replacement.
    enum Source: String, Decodable, Sendable {
        case effect, voiceJA, bonusWAV
    }
    enum Kind: String, Decodable, Sendable, CaseIterable {
        case startup, sample, take, effect
        var label: String {
            switch self {
            case .startup: return "开场语音"
            case .sample: return "角色试听"
            case .take: return "其他录音"
            case .effect: return "音效"
            }
        }
    }
    let key: String
    let title: String
    let kind: Kind
    let ms: Int
    /// Channel zero belongs to the shared group, never to an individual actor.
    var sampleChannel: Int?
    /// The stable title remains the mixer key, including before a name is revealed.
    struct ProgressLabel: Decodable, Sendable {
        let flag: Int
        let initial, revealed: String
        var valid: Bool {
            (1...999_999_999).contains(flag) && initial != revealed &&
            [initial, revealed].allSatisfy { $0.clean == $0 && !$0.isEmpty && $0.count <= 96 }
        }
        func text(in flags: Set<Int>) -> String { flags.contains(flag) ? revealed : initial }
    }
    var progressLabel: ProgressLabel?
    var source: Source?
    var librarySource: Source { source ?? .effect }
    var id: String { key }
    var valid: Bool {
        key.range(of:#"^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,95}\z"#,options:.regularExpression) != nil &&
        title.clean != nil && title.count <= 140 && (1...3600000).contains(ms) &&
        (progressLabel.map { $0.valid && (sampleChannel ?? 0) > 0 && kind == .sample } ?? true) &&
        (kind != .effect || librarySource == .effect) &&
        (librarySource != .bonusWAV || (kind == .take && sampleChannel == nil)) &&
        (sampleChannel.map { kind == .sample && (0...255).contains($0) } ?? true)
    }
}

/// A catalogue page is a real art composition, independent of a save point.
/// It may refer to layers that are not visible during a dialogue stop.
struct PicturePlate: Decodable, Sendable {
    let bg: String?
    let layers: [ArtLayer]?
    var details: [Detail]?

    /// These are manually stepped catalogue overlays. Reading progress and
    /// the timed sequence in the script are independent of this cursor.
    struct Detail: Decodable, Sendable {
        let layers: [ArtLayer]
        var dim: Bool?
        var valid: Bool {
            (1...24).contains(layers.count) &&
            layers.allSatisfy { $0.valid && MediaPaths.validGraphic($0.path) }
        }
    }

    var valid: Bool {
        (bg?.clean != nil || layers?.isEmpty == false)
            && (details.map { (1...64).contains($0.count) && $0.allSatisfy(\.valid) } ?? true)
            && (layers?.count ?? 0) <= 100 && (layers ?? []).allSatisfy(\.valid)
    }
    func frame(flags: [Int:Int]) -> FrameSpec {
        var art: [ArtLayer] = []
        for var item in layers ?? [] where (item.tests ?? []).allSatisfy({ $0.passes(flags) }) {
            item.tests = nil
            art.append(item)
        }
        return FrameSpec(base:bg,art:art)
    }
}

struct InitialMix: Decodable, Sendable {
    let speech: Double
    let effects: Double
    let music: Double
    struct Restored: Decodable, Sendable {
        let sha256: String
        let bytes: Int
        let factor: Double
    }
    var master: Double?
    /// Flat channel tables have no extra legacy gender bus above the groups.
    var independentChannels: Bool?
    var restored: [String:Restored]?
    var valid: Bool {
        let main = master ?? 1
        guard main > 0, [speech,effects,music,main].allSatisfy({ $0.isFinite && (0...1).contains($0) }),
              (restored?.count ?? 0) <= 4096 else { return false }
        return (restored ?? [:]).allSatisfy { key, item in
            key.range(of:#"^(BGM|SE)/[a-zA-Z0-9_.-]{1,160}\.m4a$"#,options:.regularExpression) != nil &&
            !key.contains("\n") && item.bytes > 0 && item.bytes <= 536870912 &&
            item.factor.isFinite && item.factor > 0 && item.factor <= 8 && item.factor * main <= 1 &&
            item.sha256.utf8.count == 64 && item.sha256.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
    }
    func gain(for key: String?, verifiedDigest: String?) -> Double {
        let base = master ?? 1
        guard let key, let entry = restored?[key], entry.sha256 == verifiedDigest else { return base }
        return base * entry.factor
    }
}

/// Proportions of the composition inside the original title artwork.
struct CoverProfile: Decodable, Sendable {
    let top: Double
    let width: Double
    let caption: Double
    let left: Double
    var valid: Bool {
        (0.25...0.70).contains(top) && (0.36...0.96).contains(width)
            && (0...top).contains(caption) && left >= 0 && left + width <= 1
    }
}

struct SettingsHint: Decodable, Sendable, Identifiable {
    let section: Int
    let key: String
    let title: String
    let body: String
    var id: String { key }
    var sourceLabel: String { "hintText_" + key }
    var sourceControl: String { "hintControl_" + key }

    struct Display: Sendable {
        let key, title, body, sourceLabel, sourceControl: String
        let sourcePlate: String?
    }

    /// Resolve only the exact original channel. Other settings may share its title.
    func display(for clip: ListeningClip?, flags: Set<Int>) -> Display {
        guard let clip, clip.title == title, section == 0, clip.kind == .sample,
              let channel = clip.sampleChannel, channel > 0, key == "reference-gain-\(channel)",
              let label = clip.progressLabel else {
            return Display(key:key, title:title, body:body, sourceLabel:sourceLabel,
                           sourceControl:sourceControl, sourcePlate:nil)
        }
        let active = flags.contains(label.flag)
        return Display(key:key, title:label.text(in:flags), body:body,
                       sourceLabel:active ? "hintTextAlt_" + key : sourceLabel,
                       sourceControl:active ? "hintControlAlt_" + key : sourceControl,
                       sourcePlate:active ? "hintPlateAlt_" + key : nil)
    }

    static func valid(_ hints: [SettingsHint]?) -> Bool {
        guard let hints else { return true }
        guard hints.count <= 128, Set(hints.map(\.key)).count == hints.count else { return false }
        return hints.allSatisfy { hint in
            (-1...6).contains(hint.section) && hint.key.clean != nil && hint.key.count <= 96 &&
            hint.title.clean != nil && hint.title.count <= 96 && hint.body.clean != nil && hint.body.count <= 512
        }
    }
}

struct GuidePage: Decodable, Sendable {
    let title: String
    let body: String
}

struct IntroFilm: Decodable, Sendable {
    let path: String
    var cues: [Cue]?
    struct Cue: Decodable, Sendable {
        let start: Double
        let end: Double
        let text: String
    }
    var valid: Bool {
        guard MediaPaths.validFilm(path), (cues?.count ?? 0) <= 4096 else { return false }
        var previous: Double = 0
        for cue in cues ?? [] {
            guard cue.start >= previous, cue.end > cue.start, cue.end <= 86400,
                  cue.text.clean != nil, cue.text.utf8.count <= 4096 else { return false }
            previous = cue.end
        }
        return true
    }
    func caption(at time: Double) -> String? {
        guard let cues else { return nil }
        var lo = 0, hi = cues.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if cues[mid].end <= time { lo = mid + 1 } else { hi = mid }
        }
        guard lo < cues.count, cues[lo].start <= time else { return nil }
        return cues[lo].text
    }
}

/// Standalone art from the original distribution. Its pixel dimensions need
/// not match the story canvas, and it never takes the place of a scene layer.
struct ArchiveCard: Decodable, Sendable {
    let group: String
    let title: String
    let path: String
    let width: Int
    let height: Int
    var canvas: CanvasSpec { CanvasSpec(width:width, height:height) }
    var valid: Bool {
        canvas.valid && group.clean != nil && group.count <= 64 &&
            title.clean != nil && title.count <= 120 && MediaPaths.validGraphic(path)
    }
}

/// A source-declared drawing in bottom-to-top order. It references existing
/// independent cards and cannot affect the player's flags or unlock ledger.
struct ArchiveComposition: Decodable, Sendable {
    let title: String
    let group: String
    let paths: [String]

    var frame: FrameSpec {
        FrameSpec(base:paths.first, art:paths.dropFirst().map { ArtLayer(path:$0) })
    }

    func label(in cards: [String:ArchiveCard]) -> ArchiveCard? {
        guard let path = paths.first, let base = cards[path] else { return nil }
        return ArchiveCard(group:group, title:title, path:path, width:base.width, height:base.height)
    }

    static func valid(_ drawings:[Self], cards:[ArchiveCard]) -> Bool {
        guard !drawings.isEmpty else { return true }
        guard drawings.count <= 4096 else { return false }
        let groups = Set(cards.map(\.group))
        let items = Dictionary(cards.map { ($0.path, $0) }, uniquingKeysWith:{ first,_ in first })
        var unique = Set<[String]>()
        guard items.count == cards.count else { return false }
        for row in drawings {
            guard (2...12).contains(row.paths.count), !groups.contains(row.group),
                  let base=row.label(in:items), base.valid,
                  Set(row.paths).count == row.paths.count, unique.insert(row.paths).inserted,
                  row.paths.allSatisfy({ path in
                      guard let item=items[path] else { return false }
                      return item.width==base.width && item.height==base.height
                  }) else { return false }
        }
        return true
    }
}

/// Each pose names the expression pages actually reachable from its own
/// selector. IDs refer to one deduplicated plane bank even for repeated
/// buttons. Resolving a slot only touches the two planes to be displayed.
struct PortraitAtlas: Decodable, Sendable {
    struct Pose: Decodable, Sendable {
        let body: Int
        let alternate: Int?
        let faces: [Int]
        let sheets: [Int]
        let retained: [Int]?
        let scripted: [Int]?
        /// Trailing buttons that select an empty slot in the original menu.
        /// Keep their indices separate from real plane references.
        let clearActions: [Int]?
        var actionCount: Int { faces.count + (clearActions?.count ?? 0) }

        init(body:Int, alternate:Int?, faces:[Int], sheets:[Int], retained:[Int]?,
             scripted:[Int]?, clearActions:[Int]? = nil) {
            self.body=body
            self.alternate=alternate
            self.faces=faces
            self.sheets=sheets
            self.retained=retained
            self.scripted=scripted
            self.clearActions=clearActions
        }

        private enum CodingKeys:String,CodingKey {
            case body, alternate, faces, sheets, retained, scripted, clearActions
        }
        init(from decoder:Decoder) throws {
            let c=try decoder.container(keyedBy:CodingKeys.self)
            body=try c.decode(Int.self,forKey:.body)
            alternate=try c.decodeIfPresent(Int.self,forKey:.alternate)
            faces=try c.decode([Int].self,forKey:.faces)
            sheets=try c.decode([Int].self,forKey:.sheets)
            retained=try c.decodeIfPresent([Int].self,forKey:.retained)
            scripted=try c.decodeIfPresent([Int].self,forKey:.scripted)
            clearActions=c.contains(.clearActions) ? try c.decode([Int].self,forKey:.clearActions) : nil
        }
        var extraCount: Int { (retained?.count ?? 0) + (scripted?.count ?? 0) }
        func extra(_ index:Int) -> Int? {
            guard index >= 0, index < extraCount else { return nil }
            let count = retained?.count ?? 0
            return index < count ? retained?[index] : scripted?[index-count]
        }
    }
    struct Variant: Decodable, Sendable {
        let poses: [Pose]
        let sheets: [Int]
    }
    struct Group: Decodable, Sendable {
        let name: String
        let variants: [Variant]
    }
    let planes: [String]
    let sheets: [[Int]]
    let home: [Int]
    let backgrounds: [Int]
    let groups: [Group]
    let standby: Int
    let displayFlag: Int

    func valid(in theme: ThemeSpec) -> Bool {
        let count = theme.backdrops?.count ?? 0
        guard theme.thirdInterface, theme.cast?.isEmpty != false,
              theme.sharedGalleryFlags?.contains(displayFlag) == true,
              (1...4096).contains(count), (1...32768).contains(planes.count),
              planes.allSatisfy(MediaPaths.validGraphic), Set(planes).count == planes.count,
              (1...1024).contains(sheets.count), (1...32).contains(groups.count)
        else { return false }
        var used = Set<Int>(), active = Set<Int>()
        func plane(_ i:Int) -> Bool {
            guard planes.indices.contains(i) else { return false }
            used.insert(i)
            return true
        }
        func pages(_ ids:[Int], _ expected:Int) -> Bool {
            guard ids.count == expected, ids.allSatisfy(sheets.indices.contains) else { return false }
            active.formUnion(ids)
            return true
        }
        guard plane(standby), sheets.allSatisfy({ $0.count == 2 && $0.allSatisfy(plane) }),
              pages(home,2), pages(backgrounds,(count+24)/25) else { return false }
        for group in groups {
            guard group.name.clean != nil, group.name.count <= 96, group.variants.count == 2 else { return false }
            for variant in group.variants {
                guard pages(variant.sheets,2), (1...10).contains(variant.poses.count) else { return false }
                for pose in variant.poses {
                    guard plane(pose.body), pose.alternate.map(plane) != false,
                          !pose.faces.isEmpty, (1...84).contains(pose.actionCount),
                          pages(pose.sheets,(pose.actionCount+27)/28),
                          pose.faces.allSatisfy(plane) else { return false }
                    if let clear=pose.clearActions {
                        guard !clear.isEmpty, clear.elementsEqual(pose.faces.count..<pose.actionCount)
                        else { return false }
                    }
                    var known = Set(pose.faces)
                    for section in [pose.retained,pose.scripted] {
                        guard let section else { continue }
                        guard section.count <= 512 else { return false }
                        for i in section where !plane(i) || !known.insert(i).inserted { return false }
                    }
                }
            }
        }
        return active.count == sheets.count && used.count == planes.count
    }
}

struct PortraitSet: Decodable, Sendable {
    struct Piece: Decodable, Sendable {
        let name: String
        let path: String
        var preview: String?
        /// Some original pickers change the face sample with the selected pose.
        var posePreviews: [String:String]?

        var valid: Bool {
            name.clean != nil && MediaPaths.validGraphic(path) &&
                (preview.map(MediaPaths.validGraphic) ?? true)
        }
    }
    let name: String
    let poses: [Piece]
    let faces: [Piece]
    var valid: Bool {
        poses.allSatisfy { $0.valid && $0.posePreviews == nil } &&
            faces.allSatisfy { face in
                face.valid && (face.posePreviews ?? [:]).allSatisfy { key, value in
                    guard let i = Int(key), String(i) == key, poses.indices.contains(i) else { return false }
                    return MediaPaths.validGraphic(value)
                }
            }
    }
    func facePreview(_ index: Int, pose: Int) -> String? {
        guard faces.indices.contains(index) else { return nil }
        return faces[index].posePreviews?[String(pose)] ?? faces[index].preview
    }
    func frame(background: String?, pose: Int, face: Int) -> FrameSpec {
        var art: [ArtLayer] = []
        if poses.indices.contains(pose) { art.append(ArtLayer(path:poses[pose].path)) }
        if faces.indices.contains(face) { art.append(ArtLayer(path:faces[face].path)) }
        return FrameSpec(base: background, art: art)
    }
}

struct ScriptSetting: Decodable, Identifiable {
    let flag: Int
    let label: String
    let enabled: Bool
    var id: Int { flag }
}

/// Choice and route captions are display text. Keep the original Chinese
/// label untouched for existing bookmarks and selection history.
private func caption(_ label: String, japanese: String?, in language: SubtitleLanguage) -> String {
    guard language != .zh, let translation = japanese?.clean else { return label }
    if language == .ja || label.clean == nil { return translation }
    return translation == label.clean ? label : label + "\n" + translation
}

/// A reproducible scene path. Choice keys survive edits to earlier chapters.
/// Offsets are indices in the visible list after all conditions are evaluated.
struct ChapterRoute: Decodable, Identifiable, Sendable {
    let id: String
    let title: String
    let detail: String
    var titleJa: String?
    var detailJa: String?
    let count: Int
    let flags: [Int:Int]
    let choices: [Int:Int]
    let nextScene: String?
    // A catalogue path may include consecutive in-script calls. A source
    // entry is a stable line id inside the first block, never an arbitrary PC.
    var children: [String]?
    var entryLine: String?
}

extension ChapterRoute {
    func title(in language: SubtitleLanguage) -> String { caption(title, japanese:titleJa, in:language) }
    func detail(in language: SubtitleLanguage) -> String { caption(detail, japanese:detailJa, in:language) }
    func matchesDirectory(_ query: String) -> Bool {
        title.localizedCaseInsensitiveContains(query) || detail.localizedCaseInsensitiveContains(query)
            || titleJa?.localizedCaseInsensitiveContains(query) == true
            || detailJa?.localizedCaseInsensitiveContains(query) == true
    }
}

/// Source notes never have a program counter, so reading one cannot advance
/// the main story, trigger a gallery unlock, or move a bookmark.
struct OriginalPage: Decodable, Identifiable, Sendable {
    let id: String
    let position: Int
    let name: String?
    let zh: String
}

struct SceneBook: Decodable, Identifiable {
    let id: String
    var title: String
    var titleJa: String?
    var section: String?
    /// Marks an original optional scene, independent of its localized section title.
    var interlude: Bool?
    var lines: [Dialogue]
    var routes: [ChapterRoute]?
    var originalPages: [OriginalPage]?
    /// Final fade belongs to the outgoing edge, after the last click.
    var closing: [String:StageCommand]?
    var recallClosing: [String:StageCommand]?
    let next: String?
    let choices: [ChapterChoice]?
    let available: Bool?
    var included: Bool { available != false }
    var displayTitle: String { title.clean ?? id.uppercased() }
    func title(in language: SubtitleLanguage) -> String {
        language == .ja ? (titleJa?.clean ?? displayTitle) : displayTitle
    }
}

struct ChapterChoice: Decodable {
    let label: String
    let target: String
    var labelJa: String?
    func matchesDirectory(_ query: String) -> Bool {
        label.localizedCaseInsensitiveContains(query) || labelJa?.localizedCaseInsensitiveContains(query) == true
    }
}

/// One complete visual state between captions. It carries no audio, text,
/// save address or side effects, so it cannot advance the script.
struct StageFrame: Decodable, Sendable, Equatable {
    let bg: String?
    let layers: [ArtLayer]?

    var valid: Bool {
        guard bg != nil || layers?.isEmpty == false,
              bg.map(MediaPaths.validGraphic) != false,
              (layers?.count ?? 0) <= 100 else { return false }
        return (layers ?? []).allSatisfy { $0.valid && MediaPaths.validGraphic($0.path) }
    }

    func resolve(_ flags: [Int:Int]) -> FrameSpec {
        FrameSpec(base:bg, art:FrameSpec.resolve(layers ?? [], flags:flags))
    }
}

/// Original display commands between two visible pages. A conditional list of
/// stable predecessor IDs is preserved across edits that move program counters.
struct StageCommand: Decodable, Sendable, Equatable {
    enum Kind: String, Decodable, Sendable {
        case color, blackout, fadeIn, flash, quake, fade, hold
    }
    let kind: Kind
    var color: Int?
    var stepMS: Int?
    var holdMS: Int?
    var pulseInMS: Int?
    var pulseOutMS: Int?
    var count: Int?
    var from: [String]?
    var flag: Int?
    var value: Int?
    var useTarget: Bool?
    var direct: Bool?
    var catalog: Bool?
    var bridge: Bool?
    var frame: StageFrame?
    /// Optional, relative to the start of an outgoing replay command.
    var stopScoreMS: Int?

    var valid: Bool {
        guard (0...0xffffff).contains(color ?? 0), (1...250).contains(stepMS ?? 20),
              (0...10000).contains(holdMS ?? 0), (0...64).contains(count ?? 0),
              (kind == .flash || count == nil),
              (pulseInMS == nil) == (pulseOutMS == nil),
              pulseInMS == nil || (kind == .flash && stepMS == nil && count == nil &&
                  (1...10000).contains(pulseInMS ?? 0) && (1...10000).contains(pulseOutMS ?? 0) && holdMS != nil),
              (flag == nil) == (value == nil),
              !(direct == true && from != nil),
              bridge != true || from != nil,
              stopScoreMS == nil || (0...max(0,duration)).contains(stopScoreMS ?? -1),
              frame == nil || ((kind == .fade || kind == .fadeIn) && useTarget != true && frame?.valid == true),
              kind != .color || color != nil else { return false }
        if let from {
            guard (1...256).contains(from.count), Set(from).count == from.count,
                  from.allSatisfy({ $0.clean != nil && $0.utf8.count <= 256 }) else { return false }
        }
        return duration > 0
    }
    var ramp: Int { 16 * (stepMS ?? 20) }
    var duration: Int {
        switch kind {
        case .color: return 2 * ramp + (holdMS ?? 1000)
        case .blackout: return ramp + (holdMS ?? 100)
        case .fadeIn: return ramp + (holdMS ?? 0)
        case .flash:
            if let pulseInMS, let pulseOutMS { return pulseInMS + (holdMS ?? 0) + pulseOutMS }
            return (holdMS ?? 133) + 2 * (stepMS ?? 34) * (count ?? 0)
        case .hold: return holdMS ?? 0
        case .quake: return holdMS ?? 500
        case .fade: return holdMS ?? 350
        }
    }
    func follows(_ previous: String?, flags: [Int:Int], independent: Bool) -> Bool {
        if let catalog, catalog != independent { return false }
        if let direct, direct != (previous == nil) { return false }
        if let flag, flags[flag,default:0] != value { return false }
        guard let from else { return true }
        guard let previous else { return false }
        return from.contains(previous)
    }
}

/// Events address the current line's validated music and effect keys.
/// No event carries a file path or a program to execute.
struct StageSoundRoute: Decodable, Sendable, Equatable {
    enum Mode: String, Decodable, Sendable { case story, catalog, bridge }
    enum Action: String, Decodable, Sendable {
        case playbgm, stopbgm, playse, stopse
        var music: Bool { self == .playbgm || self == .stopbgm }
    }
    struct Cue: Decodable, Sendable, Equatable {
        let atMS: Int
        let op: Action
        var reducedMS: Int?
    }
    let mode: Mode
    /// Empty means an actual cold entry, never an arbitrary predecessor.
    let from: [String]
    let durationMS: Int
    var reducedDurationMS: Int?
    let cues: [Cue]

    func duration(effects:Bool) -> Int {
        effects ? durationMS : reducedDurationMS ?? durationMS
    }
    func matches(_ origin:String?) -> Bool {
        guard let origin else { return from.isEmpty }
        return from.contains(origin)
    }

    static func valid(_ routes:[Self], bgm:String?, se:String?) -> Bool {
        guard (1...128).contains(routes.count) else { return false }
        var seen = [Mode:Set<String>]()
        for route in routes {
            let reduced = route.duration(effects:false)
            guard (0...60000).contains(route.durationMS), (0...route.durationMS).contains(reduced),
                  route.from.count <= 512, route.mode != .bridge || !route.from.isEmpty,
                  (1...64).contains(route.cues.count) else { return false }
            if route.from.isEmpty {
                guard seen[route.mode,default:[]].insert("").inserted else { return false }
            }
            for origin in route.from {
                guard origin.clean != nil, origin.utf8.count<=256,
                      seen[route.mode,default:[]].insert(origin).inserted else { return false }
            }
            var last = 0, reducedLast = 0
            for cue in route.cues {
                let cut = cue.reducedMS ?? cue.atMS
                guard cue.atMS >= last, cue.atMS <= route.durationMS,
                      cut >= reducedLast, cut <= min(cue.atMS,reduced),
                      cue.op != .playbgm || bgm?.clean != nil,
                      cue.op != .playse || se?.clean != nil else { return false }
                last = cue.atMS
                reducedLast = cut
            }
        }
        return true
    }
}

/// A short, monotonic timeline for one transition. Advancing consumes each
/// command once, including ordered stop/play pairs at the same time.
struct StageSoundCursor: Sendable {
    typealias Action = StageSoundRoute.Action
    struct Signal: Equatable, Sendable {
        let op: Action
        let key: String?
    }
    /// A register write between two visual instructions. Only the running
    /// reader holds these writes. Bookmarks retain the resolved registers.
    struct Write: Sendable {
        let after: Int
        let signal: Signal
    }
    private var route: StageSoundRoute
    private let signals: [Signal]?
    private let effects: Bool
    private let lead: Int
    private var next = 0
    private(set) var score: String?
    let bgm: String?
    let se: String?

    init(_ route:StageSoundRoute, effects:Bool, delay:Int, previous:String?, bgm:String?, se:String?) {
        self.route = route
        signals = nil
        self.effects = effects
        lead = max(0,min(60000,delay))
        score = previous
        self.bgm = bgm
        self.se = se
    }

    /// Read the same durations and the same disabled effects as the renderer.
    /// Addresses count previous *source* transitions, including removed ones.
    init?(writes:[Write], commands:[StageCommand], effects:Bool, delay:Int, previous:String?) {
        guard (1...64).contains(writes.count), commands.count <= 32 else { return nil }
        var offsets = [0]
        for command in commands {
            let filtered = !effects && (command.kind == .flash || command.kind == .quake)
            offsets.append((offsets.last ?? 0) + (filtered ? 0 : command.duration))
        }
        var cues = [StageSoundRoute.Cue]()
        var last = 0
        for write in writes {
            guard write.after >= last, offsets.indices.contains(write.after) else { return nil }
            cues.append(.init(atMS:offsets[write.after],op:write.signal.op))
            last = write.after
        }
        route = .init(mode:.story,from:[],durationMS:offsets.last ?? 0,cues:cues)
        signals = writes.map(\.signal)
        self.effects = effects
        lead = max(0,min(60000,delay))
        score = previous
        bgm = nil
        se = nil
    }

    var registerDriven: Bool { signals != nil }
    var duration:Int { lead + route.duration(effects:effects) }
    var controlsMusic:Bool { route.cues.contains { $0.op.music } }
    var controlsEffect:Bool { route.cues.contains { !$0.op.music } }
    private func time(_ cue: StageSoundRoute.Cue) -> Int {
        lead + (effects ? cue.atMS : (cue.reducedMS ?? cue.atMS))
    }
    func deadlines(merging visuals:[Int]) -> [Int] {
        var times = Set(visuals)
        for cue in route.cues {
            let t = time(cue)
            if t > 0 && t < duration { times.insert(t) }
        }
        return times.sorted()
    }
    /// Keep the consumed cue index and live score when a settings change
    /// shortens the transition. Commands that land together keep their
    /// original order. The recall delay is already part of the visual clock.
    mutating func removeEffectTime(_ project: (Int) -> Int) {
        guard effects else { return }
        let length = max(0, project(duration) - lead)
        let authored = route.reducedDurationMS == length
        let cues = route.cues.map { cue in
            let mapped = max(0, project(lead + cue.atMS) - lead)
            let at = authored ? (cue.reducedMS ?? cue.atMS) : mapped
            return StageSoundRoute.Cue(atMS:min(at, length), op:cue.op)
        }
        route = StageSoundRoute(mode:route.mode, from:route.from, durationMS:length, cues:cues)
    }

    mutating func drain(through ms:Int, finishing:Bool = false) -> [Signal] {
        var result = [Signal]()
        while next < route.cues.count, time(route.cues[next]) <= ms {
            let action = route.cues[next].op
            let signal = signals?[next] ?? Signal(op:action,key:action.music ? bgm : se)
            if action.music { score = action == .playbgm ? signal.key : nil }
            // Same-tick and overdue starts with no remaining audible interval
            // must not make a click. Keep explicit Stop → Play restarts.
            if registerDriven || (finishing && action == .stopse) {
                let start:Action = action.music ? .playbgm : .playse
                result.removeAll { $0.op == start }
            }
            result.append(signal)
            next += 1
        }
        return result
    }
    mutating func take(through ms:Int) -> [Action] {
        drain(through:ms).map(\.op)
    }
    mutating func finish() -> [Action] {
        drain(through:duration,finishing:true).map(\.op)
    }
}

/// An authored, silent click stop immediately before a caption. The stage
/// and score already match this caption. Effects and speech start separately.
struct PageWait: Decodable, Sendable, Equatable {
    let canSkip: Bool
    let stopEffect: Bool
}

/// Offsets in an imported Japanese script refer to its untrimmed UTF-16
/// representation. Never insert padding or reading text into speech or saves.
struct RubyJa: Decodable, Hashable, Sendable {
    let start: Int
    let length: Int
    let reading: String
}

struct RubyCaption: Hashable, Sendable {
    struct Mark: Hashable, Sendable {
        let characters: Range<Int>
        let reading: String
    }
    let text: String
    let secondary: Bool
    let marks: [Mark]

    init?(source: String, text: String, secondary: Bool, annotations: [RubyJa]) {
        guard !annotations.isEmpty, !text.isEmpty,
              let display = source.range(of:text,options:.literal) else { return nil }
        let origin = display.lowerBound.utf16Offset(in:source)
        let chars = Array(text)
        guard annotations.count <= chars.count else { return nil }
        // Only whole extended graphemes may carry a reading. This also
        // rejects offsets halfway through a surrogate pair or a kana mark.
        var offset = origin
        var byOffset = [origin:0]
        for (i, character) in chars.enumerated() {
            offset += String(character).utf16.count
            byOffset[offset] = i + 1
        }
        var result: [Mark] = []
        var end = origin
        for annotation in annotations.sorted(by:{ $0.start < $1.start }) {
            guard annotation.start >= end, annotation.start < offset,
                  annotation.length > 0, annotation.length <= offset - annotation.start,
                  let lower = byOffset[annotation.start], let upper = byOffset[annotation.start+annotation.length],
                  let reading = annotation.reading.clean, !reading.contains(where: \.isNewline),
                  !chars[lower..<upper].contains(where:\.isNewline),
                  chars[lower..<upper].contains(where:{ !$0.isWhitespace }) else { return nil }
            result.append(Mark(characters:lower..<upper,reading:reading))
            end = annotation.start + annotation.length
        }
        self.text = text
        self.secondary = secondary
        marks = result
    }
}

/// A switchable interface element. Deliberately excluded from FrameSpec and image export.
struct StageIndicator: Decodable, Sendable {
    let flag, x, y, minimum: Int
    let sprites: [String]

    // Persistent register 0 clears the overlay. Register 1 selects artwork
    // 000, which the source issues with a count of 1 just before clearing.
    func visibleKey(for slot:Int) -> String? {
        guard slot > 0, slot <= sprites.count, sprites.indices.contains(minimum) else { return nil }
        let number = max(1,slot-1)
        return number <= minimum+1 ? sprites[slot-1] : nil
    }

    /// Every write starts a fresh cue, including two consecutive equal
    /// numbers. Clearing keeps the very last image on this script edge.
    struct Change: Equatable, Sendable {
        let slot:Int
        let clearing:Bool
        init?(previous:Int, next:Int) {
            let slot = next == 0 ? previous : next
            guard slot > 0 else { return nil }
            self.slot = slot
            clearing = next == 0
        }
    }

    struct Fade: Hashable, Sendable {
        let slot:Int
        let clearing:Bool
        let began:Double
        let duration:Double

        init(_ change:Change, at start:Double, rate:Double) {
            slot = change.slot
            clearing = change.clearing
            began = start
            duration = 0.5 / rate.clamped(to:0.5...2)
        }
        var target:Double { clearing ? 0 : 1 }
        func remaining(at now:Double) -> Double {
            (duration - (now - began)).clamped(to:0...duration)
        }
        func opacity(at now:Double) -> Double {
            let left = remaining(at:now)/duration
            return clearing ? left : 1-left
        }
    }
    var valid: Bool {
        (2...256).contains(sprites.count) && Set(sprites).count == sprites.count &&
        sprites.indices.contains(minimum) && (0...16384).contains(x) && (0...16384).contains(y)
    }
}

/// Data-only animation and sound state. Each authored surface is shared by
/// every line that uses it. Standard saves hold integer slot values only.
final class StageTable: Decodable, Sendable {
    let firstSlot, depthFlag, musicFlag, effectFlag, eventFlag: Int
    let alternateFlag, suppressInsertFlag, insertFlag, motionFlag: Int
    let planes: [[ArtLayer]]
    let layout: [Int]
    let orders: [[Int]]
    let transitions: [StageCommand]
    let scores, sounds: [String]
    let inserts: [Int:[FrameSequence]]
    /// Optional backing plane captured before the next caption can replace it.
    let insertBaseFlag: Int?
    let movies: [String]?
    let suppressMotionFlag: Int?
    let indicator: StageIndicator?

    var valid: Bool {
        // Cache exact byte sequences only during this validation. Canonically
        // equal Swift strings need not have equal byte lengths or file names.
        var accepted = Set<Data>()
        func validPlanePath(_ path: String) -> Bool {
            guard path.utf8.count <= 128 else { return MediaPaths.validGraphic(path) }
            let key = Data(path.utf8)
            if accepted.contains(key) { return true }
            guard MediaPaths.validGraphic(path) else { return false }
            if accepted.count < 8192 { accepted.insert(key) }
            return true
        }
        var flags = [depthFlag,musicFlag,effectFlag,eventFlag,alternateFlag,
                     suppressInsertFlag,insertFlag,motionFlag]
        if let indicator {
            guard indicator.valid else { return false }
            flags.append(indicator.flag)
        }
        if let suppressMotionFlag { flags.append(suppressMotionFlag) }
        if let insertBaseFlag { flags.append(insertBaseFlag) }
        guard (1...32).contains(layout.count), (1...999_999_900).contains(firstSlot),
              Set(flags).count == flags.count,
              flags.allSatisfy({ (1...999_999_999).contains($0) &&
                  !(firstSlot..<(firstSlot + layout.count)).contains($0) }),
              Set(layout) == Set(layout.indices), orders.count <= 128,
              orders.allSatisfy({ $0.count == layout.count && Set($0) == Set(layout) }),
              !planes.isEmpty, planes.count <= 65_536,
              planes.allSatisfy({ (1...32).contains($0.count) &&
                    $0.allSatisfy { $0.valid && validPlanePath($0.path) } }),
              transitions.count <= 4096, transitions.allSatisfy(\.valid),
              scores.count <= 1024, sounds.count <= 8192, (movies?.count ?? 0) <= 1024,
              movies?.allSatisfy(MediaPaths.validFilm) != false,
              inserts.count <= 4096, inserts.allSatisfy({ id, variants in
                  id > 0 && (1...2).contains(variants.count) && variants.allSatisfy(\.valid)
              }) else { return false }
        let allowed = CharacterSet(charactersIn:"0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ-_.")
        return (scores + sounds).allSatisfy { key in
            !key.hasPrefix(".") && (1...160).contains(key.utf8.count)
                && key.unicodeScalars.allSatisfy(allowed.contains)
        }
    }

    func resolve(_ flags: [Int:Int]) -> [ArtLayer] {
        let depth = flags[depthFlag,default:0]
        let order = depth > 0 && depth <= orders.count ? orders[depth-1] : layout
        var layers = [ArtLayer]()
        layers.reserveCapacity(8)
        for slot in order {
            let code = flags[firstSlot+slot, default:0]
            if code > 0 && code <= planes.count {
                for var plane in planes[code-1] {
                    if let tests = plane.tests, !tests.allSatisfy({ $0.passes(flags) }) { continue }
                    plane.tests = nil
                    layers.append(plane)
                }
            }
        }
        return layers
    }

    func cue(_ code: Int) -> StageCommand? {
        code > 0 && code <= transitions.count ? transitions[code-1] : nil
    }

    func accepts(_ key: Int, value: Int) -> Bool {
        if let insertBaseFlag, key == insertBaseFlag { return (0...planes.count).contains(value) }
        if let indicator, key == indicator.flag { return (0...indicator.sprites.count).contains(value) }
        if (firstSlot..<(firstSlot + layout.count)).contains(key) { return (0...planes.count).contains(value) }
        switch key {
        case musicFlag: return (0...scores.count).contains(value)
        case effectFlag: return (-1...sounds.count).contains(value)
        case depthFlag: return (0...orders.count).contains(value)
        case motionFlag: return (0...(movies?.count ?? 0)).contains(value)
        case eventFlag: return cue(value) != nil
        case insertFlag: return value == 0 || inserts[value] != nil
        default: return true
        }
    }

    func baseCount(_ flags: [Int:Int]) -> Int {
        let gid = flags[firstSlot,default:0]
        guard gid > 0 && gid <= planes.count else { return 0 }
        return FrameSpec.resolve(planes[gid-1],flags:flags).count
    }

    func movie(_ flags: [Int:Int]) -> String? {
        let n = flags[motionFlag,default:0]
        guard let movies, n > 0, n <= movies.count else { return nil }
        return movies[n-1]
    }

    func insertion(_ flags: [Int:Int]) -> FrameSequence? {
        guard flags[suppressInsertFlag,default:0] == 0,
              let variants = inserts[flags[insertFlag,default:0]] else { return nil }
        return variants[flags[alternateFlag,default:0] != 0 && variants.count == 2 ? 1 : 0]
    }

    /// Store only nonzero, visible stage registers, plus the tests actually
    /// used by their layers. Omitted registers already default to zero.
    /// No texture, full cursor, audio, transition, movie or HUD is saved.
    func pictureKeys(_ flags: [Int:Int], staticKeys:[Int]) -> [Int] {
        var keys = Set(staticKeys)
        var layers = 0
        for slot in layout {
            let key = firstSlot+slot
            guard let id=flags[key], id>0, id<=planes.count else { continue }
            keys.insert(key)
            layers+=1
            for layer in planes[id-1] {
                guard let tests=layer.tests else { continue }
                for test in tests where flags[test.flag,default:0] != 0 { keys.insert(test.flag) }
            }
        }
        if layers>1, let depth=flags[depthFlag], depth>0, depth<=orders.count,
           orders[depth-1] != layout { keys.insert(depthFlag) }
        if let sequence=insertion(flags), sequence.flag.map({ flags[$0,default:0]==1 }) ?? true {
            keys.insert(insertFlag)
            if let key=insertBaseFlag, let base=flags[key], base != flags[firstSlot] {
                keys.insert(key)
                if base > 0 && base <= planes.count {
                    for layer in planes[base-1] {
                        for test in layer.tests ?? [] where flags[test.flag,default:0] != 0 { keys.insert(test.flag) }
                    }
                }
            }
            if flags[alternateFlag,default:0] != 0,
               inserts[flags[insertFlag,default:0]]?.count == 2 { keys.insert(alternateFlag) }
        }
        return keys.sorted()
    }

    func apply(to line: inout Dialogue, flags: [Int:Int]) {
        let music = flags[musicFlag,default:0], sound = flags[effectFlag,default:0]
        line.bgm = music > 0 && music <= scores.count ? scores[music-1] : nil
        if sound < 0 { line.se = "" }
        else { line.se = sound > 0 && sound <= sounds.count ? sounds[sound-1] : nil }
        if let sequence=insertion(flags) { line.insert=sequence }
    }
}

struct Dialogue: Decodable, Identifiable {
    let id: String
    var name: String?
    var nameJa: String?
    var zh: String
    var ja: String?
    var rubyJa: [RubyJa]?
    let voice: String?
    var voiceRole: String?
    var voiceChannel: Int?
    var localSpeech: SpeechPermit?
    /// Opaque layer-8 color active at this authored stop, in sRGB.
    var screenColor: Int?
    var audioIdentity: String { voiceRole?.clean ?? speaker }

    /// Compare the installed page after applying user translations. A changed
    /// line must stop read-only skip, even when its source marked it as shared.
    /// The stage table is project-wide and assigned by StoryIndex.line.
    func matchesReadPage(_ other: Dialogue) -> Bool {
        guard name == other.name, nameJa == other.nameJa, zh == other.zh, ja == other.ja,
              rubyJa == other.rubyJa, voice == other.voice, voiceRole == other.voiceRole,
              voiceChannel == other.voiceChannel, localSpeech == other.localSpeech,
              se == other.se, bgm == other.bgm, place == other.place, effect == other.effect,
              screenColor == other.screenColor, bg == other.bg, layers == other.layers,
              variant == other.variant, insert == other.insert, waitBefore == other.waitBefore,
              transitions == other.transitions, stageSounds == other.stageSounds else { return false }
        return true
    }
    var se: String?
    var bgm: String?
    let bg: String?
    let layers: [ArtLayer]?
    let variant: ArtVariant?
    let place: String?
    let effect: String?
    var insert: FrameSequence?
    var waitBefore: PageWait?
    var transitions: [StageCommand]?
    var stageSounds: [StageSoundRoute]?
    var stageTable: StageTable?

    /// A bookmark opens on the caption, after a transient effect whose
    /// original end point precedes that caption. Do not restart it on load.
    var captionEffect:String? {
        guard let routes = stageSounds, se?.clean != nil else { return se }
        let ended = routes.allSatisfy { route in
            route.cues.last(where:{ !$0.op.music })?.op == .stopse
        }
        return ended ? "" : se
    }

    func waitingFrame() -> Dialogue? {
        guard let waitBefore else { return nil }
        return Dialogue(id:id, zh:"", voice:nil, screenColor:screenColor,
                        se:waitBefore.stopEffect ? "" : nil, bgm:bgm, bg:bg,
                        layers:layers, variant:variant, place:place, effect:nil)
    }

    var speaker: String { name?.clean ?? nameJa?.clean ?? "" }
    func speaker(in language: SubtitleLanguage) -> String {
        language == .ja ? (nameJa?.clean ?? speaker) : speaker
    }

    func primary(in language: SubtitleLanguage) -> String {
        language == .ja ? (ja?.clean ?? zh) : (zh.clean ?? ja ?? "")
    }

    func secondary(in language: SubtitleLanguage) -> String? {
        guard language == .both, let text = ja?.clean, text != zh, zh.clean != nil else { return nil }
        return text
    }

    func ruby(in language: SubtitleLanguage) -> RubyCaption? {
        guard language != .zh, let annotations = rubyJa, !annotations.isEmpty,
              let source = ja, let japanese = source.clean else { return nil }
        let paired = secondary(in:language)
        let text = paired ?? primary(in:language)
        guard text.clean == japanese else { return nil }
        return RubyCaption(source:source,text:text,secondary:paired != nil,annotations:annotations)
    }

    /// A text-only localization edit cannot safely reuse the old UTF-16 ranges.
    mutating func replaceJapanese(_ text: String) {
        if ja?.utf16.elementsEqual(text.utf16) != true { rubyJa = nil }
        ja = text
    }
}

extension String {
    private static let surroundingSpace = CharacterSet.whitespacesAndNewlines

    var clean: String? {
        guard let first = unicodeScalars.first, let last = unicodeScalars.last else { return nil }
        if !Self.surroundingSpace.contains(first), !Self.surroundingSpace.contains(last) { return self }
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

struct ArtLayer: Decodable, Equatable, Hashable, Sendable {
    let path: String
    var x: Double?
    var y: Double?
    var width: Double?
    var height: Double?
    var tests: [FlagTest]?
    var valid: Bool {
        guard (tests?.count ?? 0) <= 16, (tests ?? []).allSatisfy(\.valid),
              [x,y,width,height].compactMap({ $0 }).allSatisfy({ $0.isFinite && abs($0) < 1_000_000 }),
              (width ?? 1) > 0, (height ?? 1) > 0 else { return false }
        return true
    }
}

struct FrameSequence: Decodable, Sendable, Equatable {
    struct Step: Decodable, Sendable, Equatable {
        let layers: [ArtLayer]
        let milliseconds: Int
    }
    let flag: Int?
    let steps: [Step]
    /// Do not infer an animation from a countdown, still or other timed insert.
    var animation: Bool?
    var valid: Bool {
        !steps.isEmpty && steps.count <= 64 && steps.allSatisfy {
            (40...12000).contains($0.milliseconds) && (1...24).contains($0.layers.count)
                && $0.layers.allSatisfy(\.valid)
        }
    }
}

/// Original timed overlays run before the caption. Some titles store a copy
/// of the underlying artwork in every step. The prefix must be consumed once.
struct InsertPlan: Decodable, Equatable, Sendable {
    let numbered: Int
    let tp: Bool
    let prefix: Int
    var previousID: String?
    var sourceTimed: Bool?

    func shade(for step:Int) -> UInt8 { sourceTimed != true && step < numbered ? 128 : 0 }

    func valid(for sequence:FrameSequence) -> Bool {
        guard sourceTimed != true || (!tp && prefix == 0 && previousID == nil),
              (0...64).contains(numbered), (0...23).contains(prefix),
              numbered+(tp ? 1:0)==sequence.steps.count,
              prefix==0 || previousID != nil, let first=sequence.steps.first else { return false }
        let artwork=first.layers.prefix(prefix)
        return sequence.steps.allSatisfy {
            $0.layers.count>prefix && $0.layers.prefix(prefix).elementsEqual(artwork)
        }
    }

    func frame(_ sequence:FrameSequence, base:FrameSpec, flags:[Int:Int],
               step:Int?, shade:UInt8) -> FrameSpec {
        guard base.screenColor==nil, sequence.flag.map({ flags[$0,default:0]==1 }) ?? true else { return base }
        var extra=[ArtLayer]()
        if let step, sequence.steps.indices.contains(step) {
            extra=FrameSpec.resolve(Array(sequence.steps[step].layers.dropFirst(prefix)),flags:flags)
        }
        return base.overlay(extra,shade:shade)
    }
}

struct ArtVariant: Decodable, Equatable {
    let flag: Int
    let value: Int
    var clear: Bool?
    var screenColor: Int?
    let bg: String?
    let layers: [ArtLayer]?
}

struct FrameSpec: Hashable, Sendable {
    let bg: String?
    let layers: [ArtLayer]
    private(set) var screenColor: Int? = nil
    // Index in the final draw order, including an optional background.
    private(set) var shadeBefore: Int? = nil
    private(set) var shadeOpacity: UInt8 = 127

    func overlay(_ extra:[ArtLayer], shade:UInt8) -> FrameSpec {
        guard screenColor==nil else { return self }
        var result = FrameSpec(base:bg,art:layers + extra)
        if shade != 0 {
            result.shadeBefore=layers.count + (bg == nil ? 0 : 1)
            result.shadeOpacity=shade
        }
        return result
    }

    func detail(_ step: PicturePlate.Detail, flags: [Int:Int]) -> FrameSpec? {
        guard screenColor == nil else { return nil }
        var overlay: [ArtLayer] = []
        for var layer in step.layers where (layer.tests ?? []).allSatisfy({ $0.passes(flags) }) {
            layer.tests = nil
            overlay.append(layer)
        }
        guard !overlay.isEmpty else { return nil }
        return self.overlay(overlay,shade:step.dim == true ? 127 : 0)
    }

    init(background: String) {
        bg = background
        layers = []
    }

    init(opaque rgb: Int) {
        screenColor = rgb
        bg = nil
        layers = []
    }

    init(base: String?, art: [ArtLayer]) {
        bg = base
        layers = art
    }

    init(_ line: Dialogue?, flags: [Int: Int], step: Int? = nil) {
        // Screen fades are authoritative even between two lines with the
        // same underlying background. Never expose an obscured image to
        // thumbnails, history, Photos or speculative texture loading.
        let alternate = line?.variant.flatMap { flags[$0.flag, default:0] == $0.value ? $0 : nil }
        if let opaque = line?.screenColor ?? alternate?.screenColor {
            screenColor = opaque
            bg = nil
            layers = []
            return
        }
        bg = alternate?.clear == true ? nil : (alternate?.bg ?? line?.bg)
        var list = alternate?.layers ?? line?.stageTable?.resolve(flags) ?? line?.layers ?? []
        if let step, let insert = line?.insert, insert.steps.indices.contains(step),
           insert.flag.map({flags[$0, default:0] == 1}) ?? true {
            list += insert.steps[step].layers
        }
        layers = Self.resolve(list, flags:flags)
    }

    /// Resolve only at script boundaries. Equivalent pictures share one cache key.
    static func resolve(_ list: [ArtLayer], flags: [Int:Int]) -> [ArtLayer] {
        guard list.contains(where:{ $0.tests != nil }) else { return list }
        return list.compactMap { layer in
            guard let tests = layer.tests else { return layer }
            guard tests.allSatisfy({ $0.passes(flags) }) else { return nil }
            var item = layer
            item.tests = nil
            return item
        }
    }
}

/// The source numbers pictures within each card. Keep the uncollected
/// pages in the ordinal space, but never build a frame from their contents.
struct GalleryPage: Sendable {
    struct Cell: Sendable {
        let position: Int
        let pages: Range<Int>
        let parts: [Range<Int>]
        let collected: Int
        let first: Int?
        let thumbnail: String?
    }
    let cells: [Cell]
    let frames: [FrameSpec]
    let available: Set<Int>
    let starts: [Int]
    let sequences: [Int:[FrameSpec]]
    let registerDriven: Bool

    init?(_ group: ControlAtlas.PictureGroup, catalogue: [PicturePlate],
          flags: [Int:Int], collected: Set<String>, unavailable: String?) {
        guard let progress=group.progress else { return nil }
        var cards = [Cell](), values = [FrameSpec](), opened = Set<Int>()
        registerDriven = unavailable == nil
        let closed=unavailable.map { FrameSpec(background:$0) } ?? FrameSpec(opaque:0)
        var scenes=[Int:[FrameSpec]]()
        for card in progress {
            if Task.isCancelled { return nil }
            let base=values.count
            var first: Int?
            let seen=opened.count
            var thumbnail: String?
            var parts=[Range<Int>]()
            for part in card.groups {
                parts.append(values.count..<(values.count+part.indices.count))
                let found=collected.contains(part.marker)
                var offsets=[Int:Int]()
                if let spans=part.steps, spans.count != part.indices.count { return nil }
                for (position,i) in part.indices.enumerated() {
                    guard catalogue.indices.contains(i) else { return nil }
                    if found {
                        let page=values.count
                        if first == nil { first=page }
                        opened.insert(page)
                        let base=catalogue[i].frame(flags:flags)
                        values.append(base)
                        if let sequence=catalogue[i].details {
                            let offset=offsets[i,default:0]
                            let length=part.steps?[position] ?? sequence.count
                            guard length>=0, length<=sequence.count-offset else { return nil }
                            let steps=sequence[offset..<(offset+length)].compactMap { base.detail($0,flags:flags) }
                            if !steps.isEmpty { scenes[page]=steps }
                            if part.steps != nil { offsets[i]=offset+length }
                        }
                    } else { values.append(closed) }
                    if thumbnail == nil && (found || unavailable != nil) { thumbnail=catalogue[i].bg }
                }
            }
            cards.append(Cell(position:card.position,pages:base..<values.count,parts:parts,
                              collected:opened.count-seen,first:first,thumbnail:thumbnail))
        }
        cells=cards.sorted { $0.position < $1.position }
        starts=cells.compactMap(\.first)
        frames=values
        sequences=scenes
        available=opened
    }

    func cell(_ page: Int) -> Cell? { cells.first { $0.pages.contains(page) } }

    func jump(_ number: String, from page: Int) -> Int? {
        guard let cell=cell(page) else { return nil }
        let text=number.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 18,
              text.allSatisfy({ $0.wholeNumberValue != nil }),
              let n=Int(text.compactMap { $0.wholeNumberValue }.map(String.init).joined()) else { return nil }
        if registerDriven {
            guard (1...cell.pages.count).contains(n) else { return nil }
            let target=cell.pages.lowerBound + n - 1
            return available.contains(target) ? target : nil
        }
        return cell.pages.lowerBound + min(max(n,1),cell.pages.count) - 1
    }

    func next(_ current: PlateNavigation.Cursor, step: Int, skip: Bool) -> PlateNavigation.Cursor? {
        let i=current.page
        guard step == 1 || step == -1, let n=cells.firstIndex(where: { $0.pages.contains(i) })
        else { return nil }
        if registerDriven {
            guard available.contains(i) else { return nil }
            if skip {
                var next=n+step
                while cells.indices.contains(next) {
                    if let first=cells[next].first { return .init(page:first,detail:0) }
                    next+=step
                }
                return nil
            }
        }
        if skip {
            // Prev/Next group stay inside the selected card, skipping every
            // variation of the current group and any uncollected groups.
            guard let part=cells[n].parts.first(where:{ $0.contains(i) }) else { return nil }
            var k=step<0 ? part.lowerBound-1 : part.upperBound
            while cells[n].pages.contains(k) {
                if available.contains(k) { return .init(page:k,detail:0) }
                k+=step
            }
            return nil
        }
        let depth = sequences[i]?.count ?? 0
        guard (0...depth).contains(current.detail) else { return nil }
        if (0...depth).contains(current.detail+step) { return .init(page:i,detail:current.detail+step) }
        var k=i+step
        while cells[n].pages.contains(k) {
            if available.contains(k) {
                return .init(page:k,detail:0)
            }
            k+=step
        }
        // Original next/previous search reverses at a card edge. This also
        // closes the final insert and recovers a manually selected locked page.
        if current.detail > 0 { return .init(page:i,detail:0) }
        guard !available.contains(i) else { return nil }
        let range = cells[n].pages
        let fallback = step > 0 ? range.last(where:available.contains) : range.first(where:available.contains)
        return fallback.map { .init(page:$0,detail:0) }
    }
}

/// Gallery navigation is stable even when a picture has many face layers.
enum PlateNavigation {
    struct Cursor: Equatable, Sendable {
        let page: Int
        let detail: Int  // zero selects the base illustration
    }

    /// Keep overlays associated with the resolved composition, not a page
    /// number that can disappear when conditional art is deduplicated.
    static func sequences(_ catalogue: [PicturePlate], flags: [Int:Int]) -> [FrameSpec:[FrameSpec]] {
        var result = [FrameSpec:[FrameSpec]]()
        for plate in catalogue {
            if Task.isCancelled { return [:] }
            guard let steps = plate.details else { continue }
            let base = plate.frame(flags:flags)
            let sequence = steps.compactMap { base.detail($0, flags:flags) }
            if !sequence.isEmpty, result[base] == nil { result[base] = sequence }
        }
        return result
    }

    static func advance(in values: [FrameSpec], details: [FrameSpec:[FrameSpec]],
                        from cursor: Cursor, step: Int, skip: Bool, cardStarts: [Int] = []) -> Cursor? {
        guard values.indices.contains(cursor.page), step == -1 || step == 1 else { return nil }
        let count = details[values[cursor.page]]?.count ?? 0
        guard (0...count).contains(cursor.detail) else { return nil }
        if !skip, (0...count).contains(cursor.detail+step) {
            return Cursor(page:cursor.page,detail:cursor.detail+step)
        }
        if skip, !cardStarts.isEmpty {
            guard let group=cardStarts.lastIndex(where:{ $0 <= cursor.page }),
                  cardStarts.indices.contains(group+step),
                  values.indices.contains(cardStarts[group+step]) else { return nil }
            return Cursor(page:cardStarts[group+step],detail:0)
        }
        guard let page = next(in:values,from:cursor.page,step:step,skipExpressions:skip) else { return nil }
        let last = step < 0 && !skip ? details[values[page]]?.count ?? 0 : 0
        return Cursor(page:page,detail:last)
    }

    /// A source index is a table of shortcuts. Selecting a group keeps the
    /// full-resolution frame and the complete sequence of its variations.
    static func shortcuts(_ frames: [FrameSpec], thumbnails: [String:String]) -> [Int] {
        guard !thumbnails.isEmpty else { return [] }
        var seen = Set<String>()
        return frames.indices.filter { n in
            guard let path = frames[n].bg, thumbnails[path] != nil else { return false }
            return seen.insert(path).inserted
        }
    }

    /// The source title card can cover several backgrounds. Resolve the
    /// grouping after applying the flags, so a hidden variant cannot shift
    /// every subsequent title by one.
    static func sourceAlbum(_ group: ControlAtlas.PictureGroup, in catalogue: [PicturePlate],
                            flags: [Int:Int]) -> (frames:[FrameSpec], starts:[Int]) {
        var frames = [FrameSpec]()
        var starts = [Int]()
        for card in group.cards {
            if Task.isCancelled { return ([],[]) }
            var seen = Set<FrameSpec>()
            let first = frames.count
            for i in card where catalogue.indices.contains(i) {
                let picture=catalogue[i].frame(flags:flags)
                if picture.bg == nil && picture.layers.isEmpty { continue }
                if seen.insert(picture).inserted { frames.append(picture) }
            }
            if frames.count > first { starts.append(first) }
        }
        return (frames,starts)
    }

    static func next(in values:[FrameSpec], from page:Int, step:Int, skipExpressions:Bool) -> Int? {
        guard values.indices.contains(page), step == -1 || step == 1 else { return nil }
        let base = values[page].bg ?? values[page].layers.first?.path
        var target = page + step
        while values.indices.contains(target) {
            guard skipExpressions, let base else { return target }
            let candidate = values[target].bg ?? values[target].layers.first?.path
            if candidate != base { return target }
            target += step
        }
        return nil
    }
}

extension Dialogue {
    /// Preserve only the flags which actually affect this picture. A gallery
    /// entry must never inherit a later route's outfit or story state.
    var artFlags: [Int] {
        if variant == nil && insert == nil && layers?.contains(where: { $0.tests != nil }) != true { return [] }
        var keys = Set<Int>()
        if let variant { keys.insert(variant.flag) }
        for layer in (layers ?? []) + (variant?.layers ?? []) {
            for test in layer.tests ?? [] { keys.insert(test.flag) }
        }
        if let insert {
            if let flag = insert.flag { keys.insert(flag) }
            for step in insert.steps {
                for layer in step.layers {
                    for test in layer.tests ?? [] { keys.insert(test.flag) }
                }
            }
        }
        return keys.sorted()
    }
    func frameRecord(flags: [Int:Int]) -> String? {
        let keys: [Int]
        if let stageTable {
            guard screenColor == nil else { return nil }
            if let variant, variant.screenColor != nil, flags[variant.flag,default:0]==variant.value { return nil }
            keys = stageTable.pictureKeys(flags,staticKeys:artFlags)
        } else {
            keys = artFlags
        }
        guard !keys.isEmpty else { return nil }
        let fields = keys.map { "\($0)=\(flags[$0,default:0])" }.joined(separator:",")
        return fields + ":" + id
    }
}

/// Existing saves predate the collection ledger. Recover only provable
/// groups once. A later replay can add to the transcript without earning art.
enum GalleryLedger {
    static let migrated = "@picture-history.1"

    static func recover(_ index: StoryIndex, read: Set<String>, history: Set<String>,
                        saved: Set<String>) -> Set<String> {
        guard let events=index.story.theme?.controls?.pictureMarks, !events.isEmpty,
              !saved.contains(migrated) else { return [] }
        var result: Set<String> = [migrated]
        guard !read.isEmpty else { return result }
        let marks = FrameHistory(history,index:index)
        for (key,event) in events where read.contains(key) {
            if event.flag == nil || event.regular == event.matching {
                if let badge=event.marker(flags:[:]) { result.insert(badge) }
            } else if let flag=event.flag {
                for state in marks.states(for:key) where state[flag] != nil {
                    if let badge=event.marker(flags:state) { result.insert(badge) }
                }
            }
        }
        return result
    }
}

struct FrameHistory {
    private var data: [String:[[Int:Int]]] = [:]
    init(_ records: Set<String>, index: StoryIndex) {
        for item in records.sorted() {
            let fields = item.split(separator:":",maxSplits:1)
            guard fields.count == 2 else { continue }
            let id = String(fields[1])
            guard let row = index.line(id) else { continue }
            if let variant = row.variant, fields[0]=="alt" || fields[0]=="base" {
                let value = fields[0]=="alt" ? variant.value : (variant.value == 0 ? 1 : 0)
                data[id, default:[]].append([variant.flag:value])
                continue
            }
            var flags: [Int:Int] = [:]
            for term in fields[0].split(separator:",") {
                let pair = term.split(separator:"=",maxSplits:1)
                if pair.count==2, let key = Int(pair[0]), let value = Int(pair[1]) {
                    flags[key]=value
                }
            }
            if let stage = row.stageTable, !flags.allSatisfy({ stage.accepts($0.key,value:$0.value) }) {
                continue
            }
            if !flags.isEmpty { data[id,default:[]].append(flags) }
        }
    }
    func states(for id: String) -> [[Int:Int]] { data[id] ?? [[:]] }
}

struct Flow: Decodable {
    let start: Int
    let additional: Int?
    let entries: [String: Int]
    var code: [Instruction]
    var limits: [String:Int]?
    /// An old bookmark may have been saved at a selector now handled by script tests.
    /// These are compiled outside the normal entry, jump and recall address space.
    var legacyMenus: [SavedMenu]?
}

struct SavedMenu: Decodable {
    let stopKey: Int
    let choices: [Choice]
}

struct Instruction: Decodable {
    var line: String?
    var choices: [Choice]?
    var preset: String?
    /// Stable key for a choice or final stop when a script update moves its PC.
    var stopKey: Int?
    var set: Int?
    var add: Int?
    var value: Int?
    var target: Int?
    var tests: [FlagTest]?
    var end: Bool?
    var unavailable: Bool?
}

struct Choice: Decodable, Equatable {
    let label: String
    let target: Int
    var tests: [FlagTest]? = nil
    var labelJa: String?
    func label(in language: SubtitleLanguage) -> String { caption(label, japanese:labelJa, in:language) }
}

struct FlagTest: Decodable, Hashable, Sendable {
    let flag: Int
    let op: String
    let value: Int

    var valid: Bool { ["==","!=",">","<",">=","<="].contains(op) }

    func passes(_ flags: [Int: Int]) -> Bool {
        let actual = flags[flag, default: 0]
        switch op {
        case "==": return actual == value
        case "!=": return actual != value
        case ">":  return actual > value
        case "<":  return actual < value
        case ">=": return actual >= value
        case "<=": return actual <= value
        default:   return false
        }
    }
}

enum ReaderError: LocalizedError {
    case empty, duplicate(String), target(String), line(String), operation(Int), loop, outdated, invalidSelection
    case invalidID, invalidCanvas, foreignPatch, invalidLocale(String)
    var errorDescription: String? {
        switch self {
        case .empty: return "当前故事没有可读的章节。"
        case .duplicate(let id): return "编号 \(id) 在故事中重复出现。"
        case .target(let id): return "找不到这个故事分支的目标位置（\(id)）。"
        case .line(let id): return "缺少台词 \(id)。请检查故事文件版本。"
        case .operation(let pc): return "故事指令 \(pc) 无法识别。请检查故事文件版本。"
        case .loop: return "连续执行的故事指令过多。已暂停，请从章节目录重新进入。"
        case .outdated: return "这个存档所在的段落已经变动，请从目录重新选择章节。"
        case .invalidSelection: return "这个选项目前不可用。"
        case .invalidCanvas: return "作品画布或图层尺寸不受支持。"
        case .invalidID: return "作品 ID 无效。请使用小写字母、数字、句点、下划线和短横线。"
        case .foreignPatch: return "更新包与作品 ID 不一致。未更改现有内容，请确认已导入对应作品的完整包。"
        case .invalidLocale(let id): return "语言更新包含无效的台词或章节（\(id)）。请检查包版本。"
        }
    }
}

struct Address {
    let scene: Int
    let row: Int
}

/// Immutable lookup tables. Script order and reading order are intentionally independent.
final class StoryIndex: Sendable {
    let rewindPositions:[String:Int]
    let story: Story
    let positions: [String: Address]
    private let readPeers: [String:[String]]
    let sceneNumbers: [String: Int]
    let speakers: [String]
    let samples: [String: String]
    let chineseSamples: [String: String]
    let chineseClips: Set<String>
    let sourceCount: Int
    let availableCount: Int
    let sections: [String]
    let hasJapanese: Bool
    let hasLocalizedChoices: Bool
    private let promptMenus: [String:[Choice]]
    let speechKeys: Set<String>
    let program: [Instruction]
    let presetNames: [String]
    let channelSamples: [ListeningClip]
    let referenceClips: [String:ListeningClip]
    let firstPC: Int
    let additionalPC: Int?
    let entries: [String: Int]
    let initialPC: [String: Int]
    let stopPC: [Int: Int]
    let recalls: [String:RecallProgram]
    let recallGroups: [String]
    let recallLedger: RecallLedger?
    let hasInterludes: Bool
    let readerFeatures: ReaderFeatures

    init(story: Story, chineseClips: Set<String> = []) throws {
        guard story.stageSize.valid, story.performance?.valid != false else { throw ReaderError.invalidCanvas }
        if let indicator = story.performance?.indicator {
            guard let sprites = story.theme?.sprites,
                  indicator.sprites.allSatisfy({ sprites[$0].map(MediaPaths.validGraphic) == true })
            else { throw ReaderError.invalidCanvas }
        }
        if let theme = story.theme {
            let shared = Set((story.toggles ?? []).map(\.flag))
            let extra = Set((theme.galleryToggles ?? []).map(\.flag))
            let replayFlags = theme.recallGalleryFlags ?? []
            guard Set(replayFlags).count==replayFlags.count, replayFlags.allSatisfy(extra.contains),
                  theme.staffMenu?.valid(sprites:theme.sprites ?? [:], tracks:theme.tracks ?? []) != false,
                  theme.controls?.valid(in:theme) != false else { throw ReaderError.invalidCanvas }
            let stored = story.documentSwitches
            let galleryBases = Set((theme.pictures ?? []).compactMap(\.bg))
            let backgrounds = Set(theme.backdrops ?? [])
            let layerPaths = Set(theme.sourceLayers ?? [])
            let cards = theme.archiveCards ?? []
            func validPicker(_ map: [String:String]?, for group: Set<String>) -> Bool {
                guard let map else { return true }
                return map.count <= group.count && map.allSatisfy {
                    group.contains($0.key) && MediaPaths.validGraphic($0.value)
                }
            }
            guard validPicker(theme.pictureIndex, for:galleryBases),
                  validPicker(theme.backdropIndex, for:backgrounds),
                  validPicker(theme.sourceLayerIndex, for:layerPaths),
                  validPicker(theme.sourceLayerOriginals, for:layerPaths),
                  (theme.sourceLayerOriginals ?? [:]).allSatisfy({ $0.key != $0.value }),
                  cards.count <= 4096, cards.allSatisfy(\.valid),
                  Set(cards.map(\.path)).count == cards.count,
                  ArchiveComposition.valid(theme.archiveCompositions ?? [], cards:cards),
                  (theme.cast ?? []).allSatisfy(\.valid),
                  theme.portraitAtlas?.valid(in:theme) != false
            else { throw ReaderError.invalidCanvas }
            let library = theme.listening ?? []
            guard library.count <= 32768, library.allSatisfy(\.valid),
                  Set(library.map(\.key)).count == library.count else { throw ReaderError.invalidCanvas }
            let launchKeys = Set(library.filter { $0.kind == .startup }.map(\.key))
            if let click = theme.titleEffect {
                guard theme.thirdInterface, library.contains(where: {
                    $0.key == click && $0.kind == .effect && $0.librarySource == .effect &&
                    (1...500).contains($0.ms)
                }) else { throw ReaderError.invalidCanvas }
            }
            if let timing = theme.launchTiming {
                guard timing.valid, theme.launchVoices?.isEmpty == false,
                      timing.holdsMS.indices.allSatisfy({ theme.sprites?["splash\($0+1)"] != nil }) else {
                    throw ReaderError.invalidCanvas
                }
            }
            guard (theme.launchVoices.map { (1...1024).contains($0.count) && $0.allSatisfy(launchKeys.contains) } ?? true),
                  theme.voicePreview.map(launchKeys.contains) != false else { throw ReaderError.invalidCanvas }
            guard (0...1000).contains(theme.recallDelayMS ?? 0),
                  stored.count <= 256, Set(stored.map(\.flag)).count == stored.count,
                  stored.allSatisfy({ $0.label.clean != nil && $0.label.count <= 96 }),
                  (theme.sharedGalleryFlags ?? []).allSatisfy(shared.contains),
                  (theme.sourceLayers?.count ?? 0) <= 32768,
                  (theme.sourceLayers ?? []).allSatisfy(MediaPaths.validGraphic),
                  theme.cover?.valid != false, theme.intro?.valid != false, theme.mix?.valid != false,
                  (theme.guide?.count ?? 0) <= 64, SettingsHint.valid(theme.settingsHelp),
                  (theme.creditPages?.count ?? 0) <= 256,
                  (theme.creditPages ?? []).allSatisfy({ theme.sprites?[$0] != nil }),
                  (theme.backdropLabels == nil || theme.backdropLabels?.count == theme.backdrops?.count),
                  (0...0.5).contains(theme.standingShift ?? 0.25),
                  (theme.choicePrompts?.count ?? 0) <= 128,
                  (theme.choicePrompts ?? [:]).values.allSatisfy({ $0.count == 3 && $0.allSatisfy { $0.clean != nil } }),
                  (theme.pictures?.count ?? 0) <= 32768,
                  (theme.pictures ?? []).allSatisfy(\.valid),
                  (theme.cast?.count ?? 0) <= 512,
                  (theme.cast ?? []).allSatisfy({ !$0.poses.isEmpty && $0.poses.count <= 512 && $0.faces.count <= 512 })
            else { throw ReaderError.invalidCanvas }
        }
        guard Story.validID(story.projectID) else { throw ReaderError.invalidID }
        guard let first = story.scenes.first else { throw ReaderError.empty }
        var addresses: [String: Address] = [:]
        addresses.reserveCapacity(story.scenes.reduce(0) { $0 + ($1.included ? $1.lines.count : 0) })
        var sceneIDs: [String: Int] = [:]
        sceneIDs.reserveCapacity(story.scenes.count)
        var names = Set<String>()
        var samples: [String: String] = [:]
        var identities: [Int:Set<String>] = [:]
        var chineseSamples: [String: String] = [:]
        var spoken = Set<String>()
        var japanese = 0
        var available = 0
        var hasAnimation = story.performance?.movies?.isEmpty == false
        var transitionSources = Set<String>()
        for (si, scene) in story.scenes.enumerated() {
            guard sceneIDs.updateValue(si, forKey: scene.id) == nil else {
                throw ReaderError.duplicate(scene.id)
            }
            if !scene.included { continue }
            available += 1
            for (forReplay,entry) in [(false,scene.closing),(true,scene.recallClosing)] {
                guard let closing=entry else { continue }
                let localIDs = Set(scene.lines.map(\.id))
                guard !closing.isEmpty, closing.count <= localIDs.count,
                      closing.allSatisfy({ id,cue in
                          localIDs.contains(id) && cue.valid &&
                          (cue.kind == .blackout || (forReplay && cue.kind == .hold)) &&
                          cue.from == nil && cue.flag == nil && cue.catalog == nil && cue.direct == nil &&
                          cue.bridge == nil && cue.useTarget == nil && (forReplay || cue.stopScoreMS == nil)
                      })
                else { throw ReaderError.line(scene.id) }
            }
            for (row, line) in scene.lines.enumerated() {
                if line.rubyJa?.isEmpty == false, line.ruby(in:.ja) == nil {
                    throw ReaderError.line(line.id)
                }
                if let sounds = line.stageSounds {
                    guard line.waitBefore == nil, StageSoundRoute.valid(sounds,bgm:line.bgm,se:line.se)
                    else { throw ReaderError.line(line.id) }
                    for route in sounds { transitionSources.formUnion(route.from) }
                }
                if let cues = line.transitions {
                    guard (1...32).contains(cues.count), cues.allSatisfy({ $0.valid && $0.stopScoreMS == nil }),
                          cues.reduce(0, { $0 + $1.duration }) <= 60000 else { throw ReaderError.line(line.id) }
                    for cue in cues { if let from = cue.from { transitionSources.formUnion(from) } }
                }
                guard line.insert?.valid != false,
                      (0...0xFFFFFF).contains(line.screenColor ?? 0),
                      (0...0xFFFFFF).contains(line.variant?.screenColor ?? 0) else { throw ReaderError.invalidCanvas }
                if line.insert?.animation == true { hasAnimation = true }
                for layers in [line.layers, line.variant?.layers] {
                    if let layers {
                        guard layers.count <= 100, layers.allSatisfy(\.valid) else { throw ReaderError.invalidCanvas }
                    }
                }
                let addr = Address(scene: si, row: row)
                guard addresses.updateValue(addr, forKey: line.id) == nil else {
                    throw ReaderError.duplicate(line.id)
                }
                if let channel = line.voiceChannel, !(0...255).contains(channel) {
                    throw ReaderError.line(line.id)
                }
                if let voice = line.voice?.clean {
                    spoken.insert(voice)
                    let identity = line.audioIdentity
                    if !identity.isEmpty {
                        names.insert(identity)
                        if let channel = line.voiceChannel, channel > 0 {
                            identities[channel, default: []].insert(identity)
                        }
                        if samples[identity] == nil { samples[identity] = line.id }
                        if chineseSamples[identity] == nil, chineseClips.contains(voice) {
                            chineseSamples[identity] = line.id
                        }
                    }
                }
                if line.ja?.clean != nil { japanese += 1 }
            }
        }
        guard !addresses.isEmpty else { throw ReaderError.empty }
        var features = story.theme?.readerFeatures ?? ReaderFeatures()
        if !hasAnimation { features.animations = nil }
        features.messageStyle = story.theme?.thirdInterface == true ? .third : nil
        features.countdown = story.theme?.thirdInterface == true && story.performance?.indicator != nil
        readerFeatures = features
        if let bad = transitionSources.first(where:{ addresses[$0] == nil }) { throw ReaderError.line(bad) }
        var byChannel = [Int:ListeningClip]()
        var byRole = [String:ListeningClip]()
        for clip in story.theme?.listening ?? [] {
            guard let channel = clip.sampleChannel else { continue }
            guard byChannel.updateValue(clip, forKey:channel) == nil else { throw ReaderError.invalidCanvas }
            if let label = clip.progressLabel {
                let key = "reference-gain-\(channel)"
                guard clip.valid, let theme = story.theme,
                      theme.controls?.unlocks?.contains(where: { $0.flag == label.flag }) == true,
                      theme.settingsHelp?.contains(where: {
                          $0.key == key && $0.title == clip.title && $0.section == 0
                      }) == true,
                      ["hintText_", "hintControl_", "hintTextAlt_", "hintControlAlt_", "hintPlateAlt_"]
                          .allSatisfy({ theme.sprites?[$0 + key].map(MediaPaths.validGraphic) == true })
                else { throw ReaderError.invalidCanvas }
            }
            if channel > 0 {
                guard identities[channel] == Set([clip.title]),
                      byRole.updateValue(clip, forKey:clip.title) == nil else { throw ReaderError.invalidCanvas }
            }
        }
        referenceClips = byRole
        channelSamples = byChannel.keys.sorted().compactMap { byChannel[$0] }

        let flow = story.flow
        var code = flow?.code ?? []
        var jumps = flow?.entries ?? [:]
        var appendChapters: [SceneBook] = []
        var tail = code.count
        // Stand-alone chapters remain readable even if the main route never visits them.
        for scene in story.scenes where scene.included && jumps[scene.id] == nil {
            jumps[scene.id] = tail
            tail += scene.lines.count + 1
            appendChapters.append(scene)
        }
        for scene in appendChapters {
            for line in scene.lines { code.append(Instruction(line: line.id)) }
            if let choices = scene.choices, !choices.isEmpty {
                let converted = try choices.map { choice -> Choice in
                    guard let target = jumps[choice.target] else { throw ReaderError.target(choice.target) }
                    return Choice(label: choice.label, target: target, labelJa:choice.labelJa)
                }
                code.append(Instruction(choices: converted))
            } else if let next = scene.next?.clean {
                guard let pc = jumps[next] else { throw ReaderError.target(next) }
                code.append(Instruction(target: pc))
            } else {
                code.append(Instruction(end: true))
            }
        }

        guard let entry = flow?.start ?? jumps[story.start ?? first.id] else {
            throw ReaderError.target(story.start ?? first.id)
        }
        let valid = code.indices
        guard valid.contains(entry) else { throw ReaderError.target(String(entry)) }
        if let pc = flow?.additional, !valid.contains(pc) { throw ReaderError.target(String(pc)) }
        for (id, pc) in jumps where !valid.contains(pc) { throw ReaderError.target(id) }
        var linePCs: [String: Int] = [:]
        linePCs.reserveCapacity(addresses.count)
        var stopPCs: [Int: Int] = [:]
        for (pc, op) in code.enumerated() {
            if let key = op.stopKey {
                guard key >= 0, op.choices != nil || op.end == true || op.unavailable == true,
                      stopPCs.updateValue(pc, forKey:key) == nil else { throw ReaderError.operation(pc) }
            }
            if let id = op.line {
                guard addresses[id] != nil else { throw ReaderError.line(id) }
                if linePCs[id] == nil { linePCs[id] = pc }
            } else if let options = op.choices {
                guard !options.isEmpty, options.count <= 64 else { throw ReaderError.operation(pc) }
                if let preset = op.preset {
                    guard options.count == 2, !preset.isEmpty, preset.utf8.count <= 64 else { throw ReaderError.operation(pc) }
                }
                guard options.allSatisfy({ valid.contains($0.target) && ($0.labelJa?.utf8.count ?? 0) <= 512 }) else {
                    throw ReaderError.operation(pc)
                }
            } else if let target = op.target {
                guard valid.contains(target) else { throw ReaderError.target(String(target)) }
            } else if op.set != nil || op.add != nil {
                guard let value = op.value else { throw ReaderError.operation(pc) }
                if let derived=story.performance?.insertBaseFlag, op.set == derived || op.add == derived {
                    throw ReaderError.operation(pc)
                }
                if let key = op.set, story.performance?.accepts(key,value:value) == false {
                    throw ReaderError.operation(pc)
                }
            } else if op.end != true && op.unavailable != true {
                throw ReaderError.operation(pc)
            }
        }
        let migration = flow?.legacyMenus ?? []
        guard migration.count <= 128 else { throw ReaderError.operation(code.count) }
        // A normal execution may never fall through to an archived save point.
        if !migration.isEmpty {
            guard let last = code.last, last.line == nil, last.set == nil, last.add == nil,
                  last.end == true || last.unavailable == true || last.choices != nil ||
                    (last.target != nil && (last.tests ?? []).isEmpty) else {
                throw ReaderError.operation(code.count)
            }
        }
        for menu in migration {
            guard menu.stopKey >= 0, stopPCs[menu.stopKey] == nil,
                  (1...64).contains(menu.choices.count),
                  menu.choices.allSatisfy({ valid.contains($0.target) && $0.label.clean != nil &&
                      $0.label.utf8.count <= 512 && ($0.labelJa?.utf8.count ?? 0) <= 512 && $0.tests == nil }) else {
                throw ReaderError.operation(code.count)
            }
            stopPCs[menu.stopKey] = code.count
            code.append(Instruction(choices: menu.choices, stopKey: menu.stopKey))
        }
        let listing = story.theme?.recalls ?? []
        if let run=story.theme?.presentation {
            guard (0...3000).contains(run.fadeMS), (0...120000).contains(run.musicFadeMS ?? 0),
                  (1...32).contains(run.openingMS.count),
                  run.creditsMS.count==story.theme?.creditPages?.count, !run.creditsMS.isEmpty,
                  (run.creditsMS+run.openingMS).allSatisfy({ (1...120000).contains($0) }),
                  run.openingMS.indices.allSatisfy({ story.theme?.sprites?["splash\($0+1)"] != nil }) else {
                throw ReaderError.invalidCanvas
            }
            for (source,targets) in run.creditEdges {
                guard addresses[source] != nil, !targets.isEmpty, targets.allSatisfy({ addresses[$0] != nil })
                else { throw ReaderError.operation(0) }
            }
            for (source,targets) in run.creditEndKeys {
                guard addresses[source] != nil, !targets.isEmpty,
                      targets.allSatisfy({ key in stopPCs[key].map { code[$0].end == true } == true })
                else { throw ReaderError.operation(0) }
            }
        }
        for (id,plan) in story.theme?.insertPlans ?? [:] {
            guard let point=addresses[id] else { throw ReaderError.line(id) }
            let line=story.scenes[point.scene].lines[point.row]
            guard let sequence=line.insert, plan.valid(for:sequence), line.waitBefore == nil else {
                throw ReaderError.line(id)
            }
            if let prior=plan.previousID {
                guard prior != id, addresses[prior] != nil else { throw ReaderError.line(id) }
            }
        }
        if let marks = story.theme?.controls?.pictureMarks {
            for id in marks.keys where addresses[id] == nil { throw ReaderError.line(id) }
        }
        if let registry=story.theme?.controls?.pictureRegister {
            guard registry.valid(in:code) else { throw ReaderError.operation(0) }
        }
        for rule in story.theme?.controls?.unlocks ?? [] {
            if let ends=rule.stopKeys {
                guard ends.allSatisfy({ key in stopPCs[key].map { code[$0].end == true } == true })
                else { throw ReaderError.operation(0) }
            } else if rule.from.flatMap({ addresses[$0] })==nil || rule.to.flatMap({ addresses[$0] })==nil {
                throw ReaderError.operation(0)
            }
        }
        guard listing.count <= 4096 else { throw ReaderError.operation(0) }
        let reserved = Set(story.documentSwitches.map(\.flag))
        var compiled = [String:RecallProgram]()
        var groups = [String]()
        var groupSet = Set<String>()
        var ends = [String:Int]()
        var beginnings = [String:Int]()
        var previousScene: String?
        var split = Set<String>()
        if !listing.isEmpty || story.scenes.contains(where: { $0.routes?.isEmpty == false }) {
            for (pc,op) in code.enumerated() {
                guard let id=op.line, let address=addresses[id] else { continue }
                let section=story.scenes[address.scene].id
                if section != previousScene && ends[section] != nil { split.insert(section) }
                if beginnings[section] == nil { beginnings[section] = pc }
                ends[section] = pc
                previousScene = section
            }
        }
        if let limits = flow?.limits {
            guard Set(limits.keys) == Set(ends.keys), Set(limits.keys) == Set(jumps.keys) else {
                throw ReaderError.operation(0)
            }
            let sorted = jumps.sorted { $0.value < $1.value }
            for (i,item) in sorted.enumerated() {
                let next = i + 1 < sorted.count ? sorted[i+1].value : code.count
                guard let boundary = limits[item.key], let last = ends[item.key],
                      last <= boundary, boundary < next else { throw ReaderError.target(item.key) }
            }
            ends = limits
        }
        func chapterRange(_ section: String) throws -> ClosedRange<Int> {
            guard let start=jumps[section], let first=beginnings[section], let end=ends[section],
                  start<=first, first<=end, !split.contains(section),
                  !code[start..<first].contains(where:{ $0.line != nil }) else { throw ReaderError.target(section) }
            return start...end
        }
        for route in listing {
            guard Story.validID(route.id), compiled[route.id] == nil,
                  route.group.clean != nil, route.group.count <= 64, (1...4096).contains(route.number),
                  (1...16).contains(route.chapters.count), route.flags.count <= 64,
                  route.flags.allSatisfy({ (0...999_999_999).contains($0.key) && !reserved.contains($0.key)
                      && (-1_000_000...1_000_000).contains($0.value) }) else { throw ReaderError.operation(0) }
            let ranges = try route.chapters.map(chapterRange)
            compiled[route.id] = RecallProgram(item:route,ranges:ranges)
            if groupSet.insert(route.group).inserted { groups.append(route.group) }
        }
        var pageIDs = Set<String>()
        for scene in story.scenes {
            var previous = 0
            for page in scene.originalPages ?? [] {
                guard Story.validID(page.id), addresses[page.id] == nil,
                      pageIDs.insert(page.id).inserted, page.position > previous,
                      page.position <= 10_000_000, page.zh.clean != nil, page.zh.utf8.count <= 65_536,
                      page.name.map({ $0.clean != nil && $0.utf8.count <= 512 }) ?? true
                else { throw ReaderError.line(page.id) }
                previous = page.position
            }
            guard let routes = scene.routes, !routes.isEmpty else { continue }
            guard scene.included, routes.count <= 4096, compiled.count + routes.count <= 65_536 else {
                throw ReaderError.target(scene.id)
            }
            let head = try chapterRange(scene.id)
            // A final transfer after the last dialogue returns to the caller.
            // Include only this transfer, never a following chapter's content.
            func throughReturn(_ upper: Int) -> Int {
                if flow?.limits != nil { return upper }
                let next = upper + 1
                if code.indices.contains(next), code[next].target != nil,
                   code[next].tests == nil { return next }
                return upper
            }
            for (offset, route) in routes.enumerated() {
                var lower = head.lowerBound
                if let anchor = route.entryLine {
                    guard let pc = linePCs[anchor], head.contains(pc), code[pc].line == anchor else {
                        throw ReaderError.target(route.id)
                    }
                    lower = pc
                }
                let children = route.children ?? []
                guard children.count <= 15 else { throw ReaderError.target(route.id) }
                var upper = head.upperBound
                var capacity = scene.lines.count
                for child in children {
                    let part = try chapterRange(child)
                    guard let row = sceneIDs[child], story.scenes[row].included,
                          part.lowerBound == throughReturn(upper) + 1 else {
                        throw ReaderError.target(route.id)
                    }
                    capacity += story.scenes[row].lines.count
                    upper = part.upperBound
                }
                if !children.isEmpty { upper = throughReturn(upper) }
                let range = lower...upper
                guard Story.validID(route.id), route.id.hasPrefix("catalog-"), compiled[route.id] == nil,
                      route.title.clean != nil, route.title.utf8.count <= 1024, route.detail.utf8.count <= 8192,
                      (route.titleJa?.utf8.count ?? 0) <= 1024, (route.detailJa?.utf8.count ?? 0) <= 8192,
                      route.count > 0, route.count <= capacity,
                      route.nextScene.map({ jumps[$0] != nil && sceneIDs[$0] != nil }) ?? true,
                      route.flags.count <= 64, route.flags.allSatisfy({
                          (-999_999_999...999_999_999).contains($0.key) && !(9991...9993).contains($0.key)
                              && (-1_000_000...1_000_000).contains($0.value)
                      }),
                      route.choices.count <= 128, route.choices.allSatisfy({ key, selected in
                          guard let pc = stopPCs[key], range.contains(pc), let options = code[pc].choices else { return false }
                          return options.indices.contains(selected)
                      }) else { throw ReaderError.target(route.id) }
                let item = RecallItem(id:route.id, group:scene.id, number:offset+1, chapters:[scene.id], flags:route.flags)
                compiled[route.id] = RecallProgram(item:item, ranges:[range], route:route)
            }
        }
        recalls = compiled
        recallGroups = groups
        if let mode=story.theme?.controls?.recallModeFlag {
            guard !reserved.contains(mode) else { throw ReaderError.operation(0) }
            recallLedger=try RecallLedger(mode:mode,items:listing,positions:jumps,code:code)
        } else { recallLedger=nil }
        self.story = story
        positions = addresses
        readPeers = try Self.buildReadPeers(story, positions:addresses)
        sceneNumbers = sceneIDs
        speakers = names.sorted()
        self.samples = samples
        self.chineseSamples = chineseSamples
        self.chineseClips = chineseClips.intersection(spoken)
        sourceCount = japanese
        availableCount = available
        var labels: [String] = []
        for scene in story.scenes where scene.included {
            if let name = scene.section?.clean, !labels.contains(name), labels.count < 12 { labels.append(name) }
        }
        sections=labels
        let translated = code.contains { operation in
            operation.choices?.contains { $0.labelJa?.clean != nil } == true
        }
        hasLocalizedChoices = translated
        hasJapanese = japanese > 0 || translated || compiled.values.contains { program in
            program.route?.titleJa?.clean != nil || program.route?.detailJa?.clean != nil
        }
        speechKeys = spoken
        firstPC = entry
        additionalPC = flow?.additional
        initialPC = linePCs
        stopPC = stopPCs
        hasInterludes = story.scenes.contains { $0.included && $0.interlude == true }
        presetNames = Set(code.compactMap(\.preset)).sorted()
        // A shared preset may appear in several menus. Reuse a translated
        // pair only when the declared pair and every use agree exactly.
        var localized = [String:[Choice]]()
        if translated, let prompts = story.theme?.choicePrompts {
            var ambiguous = Set<String>()
            for op in code {
                guard let key = op.preset, let prompt = prompts[key] else { continue }
                guard let pair = op.choices, pair.count == 2,
                      pair.map(\.label) == Array(prompt.dropFirst()),
                      pair.contains(where:{ $0.labelJa?.clean != nil }),
                      localized[key].map({ $0.map(\.labelJa) == pair.map(\.labelJa) }) != false
                else { ambiguous.insert(key); continue }
                localized[key] = pair
            }
            for key in ambiguous { localized.removeValue(forKey:key) }
        }
        promptMenus = localized
        program = code
        entries = jumps
        if let nav=story.theme?.navigation {
            guard nav.valid(code,entries:jumps) else { throw ReaderError.operation(0) }
            rewindPositions=Dictionary(uniqueKeysWithValues:nav.rewind.map { ($0.value,$0.key) })
        } else { rewindPositions=[:] }
    }


    func translatedPrompt(_ key: String, offset: Int, in language: SubtitleLanguage) -> String? {
        guard let options = promptMenus[key], options.indices.contains(offset) else { return nil }
        return options[offset].label(in:language)
    }

    private static func buildReadPeers(_ story: Story, positions: [String:Address]) throws -> [String:[String]] {
        guard let groups = story.sharedReadGroups, !groups.isEmpty else { return [:] }
        guard groups.count <= positions.count / 2 else { throw ReaderError.line("sharedReadGroups") }
        var claimed = Set<String>()
        var result = [String:[String]]()
        for group in groups {
            guard (2...32).contains(group.count) else { throw ReaderError.line("sharedReadGroups") }
            var first: Dialogue?
            var matches = true
            for id in group {
                guard let point = positions[id], claimed.insert(id).inserted else { throw ReaderError.line(id) }
                let row = story.scenes[point.scene].lines[point.row]
                if let first { matches = matches && first.matchesReadPage(row) }
                else { first = row }
            }
            // A per-installation edit invalidates only this equivalence, never
            // the book, and does not grant visits to the other positions.
            if matches { for id in group { result[id] = group } }
        }
        return result
    }

    func previouslyRead(_ id: String, visited: Set<String>) -> Bool {
        visited.contains(id) || readPeers[id]?.contains(where:visited.contains) == true
    }

    func line(_ id: String?) -> Dialogue? {
        guard let id, let address = positions[id] else { return nil }
        var line = story.scenes[address.scene].lines[address.row]
        line.stageTable = story.performance
        return line
    }

    /// Channel titles are persistent mixer identities. Show the translated
    /// name only for a channel with a verified one-to-one voice sample.
    func voiceLabel(_ identity: String, in language: SubtitleLanguage) -> String {
        guard story.theme?.mix?.independentChannels == true,
              let channel = referenceClips[identity]?.sampleChannel, channel > 0,
              let sample = line(samples[identity]), sample.voiceChannel == channel,
              sample.audioIdentity == identity else { return identity }
        return sample.speaker(in:language).clean ?? identity
    }

    func insertPlan(for line:Dialogue) -> InsertPlan? {
        if let fixed=story.theme?.insertPlans?[line.id] { return fixed }
        guard story.performance?.insertBaseFlag != nil, let sequence=line.insert else { return nil }
        return InsertPlan(numbered:sequence.steps.count,tp:false,prefix:0,sourceTimed:true)
    }

    func insertCanvas(_ plan:InsertPlan, for row:Dialogue, flags:[Int:Int]) -> FrameSpec {
        guard plan.sourceTimed == true, let table=story.performance, let key=table.insertBaseFlag,
              let saved=flags[key], saved != flags[table.firstSlot] else {
            return FrameSpec(line(plan.previousID) ?? row,flags:flags)
        }
        var captured=flags
        captured[table.firstSlot]=saved
        return FrameSpec(row,flags:captured)
    }

    func insertFrame(_ id:String?, flags:[Int:Int], position:Int) -> FrameSpec? {
        guard var row=line(id) else { return nil }
        story.performance?.apply(to:&row,flags:flags)
        guard let sequence=row.insert, sequence.steps.indices.contains(position),
              let plan=insertPlan(for:row), plan.valid(for:sequence) else { return nil }
        let base=insertCanvas(plan,for:row,flags:flags)
        return plan.frame(sequence,base:base,flags:flags,step:position,shade:plan.shade(for:position))
    }

    func scene(_ id: String?) -> SceneBook? {
        guard let id, let address = positions[id] else { return nil }
        return story.scenes[address.scene]
    }
}

extension StoryIndex {
    /// Catalogue, backgrounds and read history are separate sets. Grid
    /// navigation never has to walk all of the dialogue on the main thread.
    func album(_ section: Int, read: Set<String>, history: Set<String>,
               settings: [Int:Int], catalogue: [PicturePlate]? = nil,
               sourceGroup: String? = nil) -> [FrameSpec] {
        if section == 3, let sourceGroup {
            let drawings = (story.theme?.archiveCompositions ?? []).compactMap {
                $0.group == sourceGroup ? $0.frame : nil
            }
            if !drawings.isEmpty { return drawings }
            return (story.theme?.archiveCards ?? []).compactMap {
                $0.group == sourceGroup ? FrameSpec(background:$0.path) : nil
            }
        }
        if section == 0 || section == 3 {
            let paths = section == 3 ? story.theme?.sourceLayers : story.theme?.backdrops
            return (paths ?? []).map { FrameSpec(background:$0) }
        }
        var frames: [FrameSpec] = []
        var unique = Set<FrameSpec>()
        func add(_ spec: FrameSpec) {
            if spec.bg == nil && spec.layers.isEmpty { return }
            if unique.insert(spec).inserted { frames.append(spec) }
        }
        if section == 2 {
            // Registered books must be resolved through GalleryPage, which
            // is the sole owner of their per-cell eligibility checks.
            guard story.theme?.controls?.pictureRegister == nil else { return [] }
            for picture in catalogue ?? story.theme?.pictures ?? [] {
                if Task.isCancelled { return [] }
                add(picture.frame(flags:settings))
            }
        } else {
            let marks = FrameHistory(history,index:self)
            for chapter in story.scenes where chapter.included {
                if Task.isCancelled { return [] }
                for source in chapter.lines where read.contains(source.id) {
                    if Task.isCancelled { return [] }
                    for flags in marks.states(for:source.id) {
                        var line=source
                        if let stage=story.performance {
                            line.stageTable=stage
                            if let insert=stage.insertion(flags) { line.insert=insert }
                        }
                        add(FrameSpec(line,flags:flags))
                        if let motion = line.insert {
                            if let plan=insertPlan(for:line) {
                                let base=insertCanvas(plan,for:line,flags:flags)
                                if motion.flag.map({flags[$0,default:0]==1}) ?? true {
                                    for i in motion.steps.indices {
                                        add(plan.frame(motion,base:base,flags:flags,step:i,shade:plan.shade(for:i)))
                                    }
                                }
                            } else {
                                for i in motion.steps.indices { add(FrameSpec(line,flags:flags,step:i)) }
                            }
                        }
                    }
                }
            }
        }
        return frames
    }
}
