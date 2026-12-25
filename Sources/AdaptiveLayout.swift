/// Points are in the safe area. Original image coordinates are always 1280 x 720.
/// Hit targets are independent of the artwork displayed inside them.
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

enum ReaderPanel: String, Identifiable {
    case library, bookmarks, settings, history, speakers, menu, works, chronicle, manage, gallery, music, credits, appearance, readerHelp, deskHelp, about
    case sceneReturn
    var id: String { rawValue }
}

/// Keyboard shortcuts only operate within the reader or the transcript.
/// Text fields, sheet controls and confirmation dialogs keep their own keys.
enum ReaderKey {
    case enter, auto, fast, control, history, previous, next, left, right, up, down, hide, escape, space
    enum Action: Equatable {
        case advance, auto, oneStop, heldSkip, history, hide, endSkip, close, scroll(Int), line(Int)
    }
    func action(panel:ReaderPanel?, hidden:Bool, stopped:Bool, skipping:Bool) -> Action? {
        if panel == .history {
            switch self {
            case .enter,.escape,.space: return .close
            case .previous,.left: return .scroll(-1)
            case .next,.right: return .scroll(1)
            case .up:return .line(-1)
            case .down:return .line(1)
            default:return nil
            }
        }
        guard panel == nil else { return nil }
        if hidden {
            switch self {
            case .hide,.escape,.space,.enter:return .advance
            default:return nil
            }
        }
        if self == .history || self == .previous { return .history }
        guard !stopped else { return nil }
        switch self {
        case .enter:return .advance
        case .auto:return .auto
        case .fast:return skipping ? nil : .oneStop
        case .control:return skipping ? nil : .heldSkip
        case .hide,.escape,.space:return skipping ? .endSkip : .hide
        default:return nil
        }
    }
}

/// The desktop bindings used logical pad slots. Use the system's remapped
/// extended gamepad buttons and keep selection separate from confirmation.
enum ReadingPadButton: CaseIterable, Sendable {
    case up, down, left, right, accept, back, history

    func readerKey(panel: ReaderPanel?) -> ReaderKey? {
        guard panel == nil || panel == .history else { return nil }
        switch self {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .accept: return .enter
        case .back: return .escape
        case .history: return panel == .history ? .escape : .history
        }
    }
}

struct ConfirmationFocus {
    private(set) var selection: Bool?
    private(set) var answered = false

    /// Left focuses the affirmative, right the negative. A newly presented
    /// destructive prompt cannot be confirmed by a repeated press alone.
    mutating func press(_ key: ReadingPadButton) -> Bool? {
        guard !answered else { return nil }
        switch key {
        case .left: selection = true
        case .right: selection = false
        case .back: return submit(false)
        case .accept: return submit(selection)
        case .up, .down, .history: break
        }
        return nil
    }

    /// Keyboard, touch, and controller share a latch for this prompt.
    mutating func submit(_ value: Bool?) -> Bool? {
        guard !answered, let value else { return nil }
        answered = true
        return value
    }
}

/// Respond once to a discrete wheel movement over the reading canvas.
/// Native scrolling, finger drags and horizontal swipes remain independent.
struct ReaderWheel {
    private var issued = false
    mutating func begin() { issued=false }
    mutating func step(dx:CGFloat, dy:CGFloat) -> ReaderKey? {
        guard !issued, dx.isFinite, dy.isFinite, abs(dy) >= 1, abs(dy)>abs(dx) else { return nil }
        issued=true
        return dy>0 ? .history : .enter
    }
}

/// F advances to the next authored wait. Control continues while held and
/// also stops at a wait when released. Neither owns a touch-initiated skip.
struct KeyboardSkip {
    private var held: Bool?
    var shouldStop: Bool { held == false }
    mutating func begin(continuous:Bool) { held=continuous }
    mutating func release() { if held == true { held=false } }
    mutating func reset() { held=nil }
}

/// A lazy transcript may contain waits that have no visible row. Track only
/// mounted rows and select a real destination, even after a touch scroll.
final class HistoryViewport {
    private var visible=Set<Int>()
    func arrived(_ index:Int) { visible.insert(index) }
    func departed(_ index:Int) { visible.remove(index) }
    func target(_ direction:Int, rows:[Int], single:Bool=false) -> Int? {
        guard direction != 0, !rows.isEmpty else { return nil }
        let shown=rows.indices.filter { visible.contains(rows[$0]) }
        let count=single ? 1 : max(1,shown.count)
        if direction<0 { return rows[max(0,(shown.first ?? rows.count)-count)] }
        return rows[min(rows.count-1,(shown.last ?? -1)+count)]
    }
}

/// Remember how each panel was reached. A direct action, such as loading a
/// save or rewinding to a line, replaces the route and closes all panels.
struct ReaderPanels {
    private var stack: [ReaderPanel] = []
    var current: ReaderPanel? { stack.last }
    var containsMenu: Bool { stack.contains(.menu) }
    mutating func open(_ destination: ReaderPanel) {
        if let index = stack.firstIndex(of:destination) {
            stack.removeSubrange((index + 1)..<stack.endIndex)
        } else {
            stack.append(destination)
        }
    }
    mutating func back() { _ = stack.popLast() }
    mutating func dismiss() { stack.removeAll(keepingCapacity:true) }
}

/// A protected Home swipe can still reach the game recognizer. Also guard
/// the physical short edges when iPadOS hosts a rotated landscape view in
/// a tall window. Ordinary taps are unaffected.
struct SwipeRegion {
    let viewport: CGSize
    let frame: CGRect
    init(_ frame: CGRect, in viewport: CGSize) {
        self.frame = frame
        self.viewport = viewport
    }

    func accepts(_ local: CGPoint) -> Bool {
        let x = frame.minX + local.x
        let y = frame.minY + local.y
        let inset = min(20, viewport.height * 0.045)
        return x >= inset && x <= viewport.width - inset && y <= viewport.height - inset && y >= 0
    }
}

/// Readings occupy an independent lane. The typewriter and progress clock
/// count only the visible base glyphs. All positions are along the text axis.
struct RubyLayout {
    struct Glyph {
        let character: Character
        let extent: CGFloat
    }
    struct Item {
        let glyph: Character
        let center: CGFloat
        let extent: CGFloat
        let reading: Bool
    }
    struct Word {
        let body: ArraySlice<Glyph>
        let guide: ArraySlice<Glyph>
        let bodySize: CGFloat
        let guideSize: CGFloat
        var extent: CGFloat { max(bodySize,guideSize) }
        var newline: Bool { body.first?.character.isNewline == true }
        init(_ body:ArraySlice<Glyph>, _ guide:ArraySlice<Glyph> = []) {
            self.body=body
            self.guide=guide
            bodySize=body.reduce(0) { $0+$1.extent }
            guideSize=guide.reduce(0) { $0+$1.extent }
        }
    }
    struct Row {
        let words: ArraySlice<Word>
        let limit: CGFloat
        var text: String { String(words.flatMap { $0.body.map(\.character) }) }
        var extent: CGFloat { words.reduce(0) { $0+min(limit,$1.extent) } }
        /// Show the reading only when its base is complete. Positions always
        /// refer to the full word so revealing text never shifts earlier glyphs.
        func visit(visible: Int, draw: (Item) -> Void) {
            var leading:CGFloat=0
            var remaining=visible
            for word in words {
                if remaining<=0 { break }
                let width=min(limit,word.extent)
                func place(_ run:ArraySlice<Glyph>, full:CGFloat, reading:Bool) {
                    let factor=min(1,width/max(0.001,full))
                    var edge=leading+(width-full*factor)/2
                    for glyph in run {
                        let length=glyph.extent*factor
                        draw(Item(glyph:glyph.character,center:edge+length/2,extent:length,reading:reading))
                        edge+=length
                    }
                }
                place(word.body.prefix(remaining),full:word.bodySize,reading:false)
                remaining-=word.body.count
                if remaining>=0 && !word.guide.isEmpty {
                    place(word.guide,full:word.guideSize,reading:true)
                }
                leading+=width
            }
        }
    }
    private let words: [Word]
    let idealExtent: CGFloat

    init(text:String, marks:[(Range<Int>,String)], measure:(Character,Bool)->CGFloat) {
        var baseWidths=[Character:CGFloat]()
        var noteWidths=[Character:CGFloat]()
        func glyph(_ char:Character,reading:Bool) -> Glyph {
            if let value=reading ? noteWidths[char] : baseWidths[char] {
                return Glyph(character:char,extent:value)
            }
            let value=char.isNewline ? 0 : max(0.001,measure(char,reading))
            if reading { noteWidths[char]=value } else { baseWidths[char]=value }
            return Glyph(character:char,extent:value)
        }
        let base=text.map { glyph($0,reading:false) }
        var tokens=[Word]()
        var offset=0
        for (range,note) in marks {
            guard range.lowerBound>=offset, !range.isEmpty, range.upperBound<=base.count else { continue }
            while offset<range.lowerBound {
                tokens.append(Word(base[offset...offset]))
                offset+=1
            }
            tokens.append(Word(base[range],note.map { glyph($0,reading:true) }[...]))
            offset=range.upperBound
        }
        while offset<base.count {
            tokens.append(Word(base[offset...offset]))
            offset+=1
        }
        words=tokens
        idealExtent=max(1,tokens.reduce(0) { $0+$1.extent })
    }

    func rows(limit available: CGFloat) -> [Row] {
        let limit=max(1,available)
        var parts=[Word]()
        for word in words {
            guard word.bodySize>limit && word.body.count>1 else { parts.append(word); continue }
            // Divide only words too long for an empty row. Both streams wrap
            // on whole graphemes, keeping every character exactly once.
            var first=word.body.startIndex
            var readingStart=word.guide.startIndex
            while first<word.body.endIndex {
                var end=first
                var width:CGFloat=0
                while end<word.body.endIndex {
                    let next=width+word.body[end].extent
                    if end>first && next>limit { break }
                    width=next
                    end+=1
                }
                let fraction=Double(end-word.body.startIndex)/Double(word.body.count)
                let count=Int((fraction*Double(word.guide.count)).rounded())
                let readingEnd=word.guide.startIndex+count
                parts.append(Word(word.body[first..<end],word.guide[readingStart..<readingEnd]))
                first=end
                readingStart=readingEnd
            }
        }
        var rows=[Row]()
        var first=0
        while first<parts.count {
            var end=first
            var width:CGFloat=0
            while end<parts.count && !parts[end].newline {
                let next=width+min(limit,parts[end].extent)
                if end>first && next>limit { break }
                width=next
                end+=1
            }
            while end<parts.count && !parts[end].newline && end-first>1,
                  let after=parts[end].body.first?.character,
                  let before=parts[end-1].body.last?.character,
                  "，。？！；：、」』）》】〕…!?,.:;)]”’〉".contains(after) ||
                  "「『（《【〔([“‘〈".contains(before) || (before=="—" && after=="—") {
                end-=1
            }
            rows.append(Row(words:parts[first..<end],limit:limit))
            first=end
            if first<parts.count && parts[first].newline { first+=1 }
        }
        return rows
    }
}

/// Text stays in spoken order. A column fills from its top edge, then the
/// next column starts on the right, even when the rail is on the left.
struct SubtitleColumnGrid {
    let columns: Int
    let cells: Int
    let pitch: CGFloat
    let advance: CGFloat
    let noteWidth: CGFloat

    init(size: CGSize, point: CGFloat, noteWidth: CGFloat = 0) {
        let font = max(1, point)
        let width = font*1.09 + noteWidth
        columns = max(1, Int((size.width - 2) / width))
        // Keep leftover space on the right. A single column stays at the same
        // left inset as a full page, including when the rail changes sides.
        pitch = min(width, max(1, size.width - 2) / CGFloat(columns))
        self.noteWidth = min(pitch*0.5,max(0,noteWidth))
        advance = ceil(font * 1.065)
        cells = max(1, Int((size.height - 19) / advance))
    }

    func center(column: Int, row: Int) -> CGPoint {
        CGPoint(x: 1 + (CGFloat(column) + 0.5) * pitch - noteWidth/2,
                y: 2 + (CGFloat(row) + 0.5) * advance)
    }
    func noteCenter(column:Int) -> CGFloat { center(column:column,row:0).x + pitch/2 }

    static func breakBefore(_ end: Int, start: Int, in text: [Character]) -> Int {
        guard end < text.count, text[end] != "\n" else { return end }
        var boundary = end
        while boundary - start > 1 {
            let next = text[boundary], previous = text[boundary - 1]
            let splitDash = next == "—" && previous == "—"
            let opener = "「『（《【〔([“‘〈".contains(previous)
            let closer = "，。？！；：、」』）》】〕…!?,.:;)]”’〉".contains(next)
            if !splitDash && !opener && !closer { break }
            boundary -= 1
        }
        return boundary
    }
}

/// Index the horizontal subtitle rows from one stable baseline. On tablets
/// a short page begins at the top of the lower margin. The optional overlay
/// keeps its original vertical centering.
struct SubtitleRowGrid {
    let rows: Int
    private let height: CGFloat
    let pitch: CGFloat
    private let padding: CGFloat
    let noteHeight: CGFloat
    init(height: CGFloat, lineHeight: CGFloat, noteHeight: CGFloat = 0) {
        self.height = max(1, height)
        pitch = min(max(1, height), max(1, lineHeight + 1 + noteHeight))
        self.noteHeight = min(pitch*0.5,max(0,noteHeight))
        rows = max(1, Int(max(1, height) / pitch))
        padding = min(4, max(0, (height - CGFloat(rows) * pitch) / 2))
    }
    func center(_ index: Int, count: Int, alignTop: Bool) -> CGFloat {
        let inset = alignTop ? padding : max(0, (height - CGFloat(count) * pitch) / 2)
        return inset + (CGFloat(index) + 0.5) * pitch + noteHeight/2
    }
    func noteCenter(_ index:Int,count:Int,alignTop:Bool) -> CGFloat {
        center(index,count:count,alignTop:alignTop) - pitch/2
    }
}

struct StageLayout {
  let size: CGSize
  var width: CGFloat { size.width }
  var height: CGFloat { size.height }
  var scale: CGFloat { width / 1280 }
  var phone: Bool { height < 503 }
  var titleColumns: Int { phone ? 2 : 1 }
  var titleWidth: CGFloat { width * (phone ? 0.565 : 0.544) }
  var titleTop: CGFloat { height * 0.459 }
  var titleRow: CGFloat { max(44, min(phone ? 70 : 82, (height * 0.526) / CGFloat(phone ? 3 : 6))) }
  var titleY: CGFloat { min(titleTop, max(0, height - titleRow * CGFloat(phone ? 3 : 6) - 2)) }
  var titleButtonWidth: CGFloat {
    (titleWidth - CGFloat(titleColumns - 1) * 4) / CGFloat(titleColumns)
  }
  // Keep the classic 3 × 3 grid whenever the dialogue, name and replay
  // button fit beside it. Smaller windows scroll in whole 44-point rows.
  var dockColumns: Int { width >= 384 ? 3 : width >= 292 ? 2 : 1 }
  var dockRows: Int { (9 + dockColumns - 1) / dockColumns }
  var dockWidth: CGFloat { max(0.19375 * width, CGFloat(dockColumns * 54)) }
  var dockHeight: CGFloat { max(CGFloat(dockRows * 44), height * 0.218) }
  var dockRow: CGFloat { dockHeight / CGFloat(dockRows) }
  var dockInset: CGFloat { max(4, height * 0.025) }
  var dockViewport: CGFloat {
    let available = max(44, height - dockInset - 44 - 4)
    if dockHeight <= available { return dockHeight }
    return min(dockHeight, max(1, floor(available / dockRow)) * dockRow)
  }
  var needsDockScroll: Bool { dockViewport + 0.01 < dockHeight }
  var dialogueWidth: CGFloat { width - dockWidth - max(8, width * 0.04375) - 5 }
  func dialogueHeight(_ desired: CGFloat, header: CGFloat, separate: Bool) -> CGFloat {
    let inset = separate ? max(21, dockInset) : dockInset
    return max(44,min(desired, height - 44 - 4 - inset - header))
  }
  static func toolbarColumns(_ width: CGFloat) -> Int {
    max(1,min(3,Int(max(1,width - 10) / 44)))
  }
  static func toolbarNeedsScroll(_ width: CGFloat) -> Bool { width < 276 }
  var slotHeight: CGFloat { 104 * scale }
  var slotWidth: CGFloat { 424 * scale }
  var slotHeader: CGFloat { 76 * scale }
  var needsTallGrid: Bool { slotHeight < 52 || slotHeader < 44 }

  init(_ size: CGSize, aspect: CGFloat = 16.0/9.0) {
    let width = max(1, min(size.width, size.height * aspect))
    self.size = CGSize(width: width, height: width / aspect)
  }

  static let perPage = 18
  static let maxPage = (Int.max - perPage) / perPage
  static func displayIndex(_ text:String, last:Int) -> Int? {
    let value = text.trimmingCharacters(in:.whitespacesAndNewlines)
    guard !value.isEmpty, value.count <= 20, value.allSatisfy({ $0.wholeNumberValue != nil }),
          let page = Int(value.compactMap { $0.wholeNumberValue }.map(String.init).joined()),
          page > 0, page-1 <= last else { return nil }
    return page-1
  }

  static func slot(_ page: Int, _ cell: Int) -> Int? {
    guard page >= 0, page <= maxPage, cell >= 0, cell < perPage else { return nil }
    let n = page * perPage + cell + 1
    return n
  }
}

/// Title regions are provided by the individual work. Small displays group
/// controls into pairs, preserving a hit box even below the artwork's scale.
/// Keep panel tap targets at their designed point size, even in compact
/// landscape windows. Noninteractive media always fits without scrolling.
struct PanelViewport {
  let visible: CGSize
  let layout: StageLayout
  var scrolls: Bool { layout.width > visible.width + 0.01 || layout.height > visible.height + 0.01 }
  init(_ bounds: CGRect, interactive: Bool = true, title: Bool = false) {
    let fit = StageLayout(bounds.size)
    visible = fit.size
    // Six title actions fit in two columns of three 44-point rows. Denser
    // panels, including settings and saves, retain their full scroll canvas.
    let minimum: CGFloat = title ? 320 : 568
    let expanded = StageLayout(CGSize(width:minimum,height:minimum*9/16))
    layout = interactive && fit.width + 0.01 < minimum ? expanded : fit
  }
}

/// The original three command tabs share the same actions as the complete menu.
enum ReaderCommandGroup: Int, CaseIterable, Identifiable {
  case all, game, text, extras
  var id: Int { rawValue }
  var label: String { ["全部","基本","阅读","追加"][rawValue] }
  var tab: String? { self == .all ? nil : "tabGroup" + String(rawValue) }
  var frame: String? { self == .all ? nil : "frameGroup" + String(rawValue) }
  // The desktop art for tabs two and three contains printed, inactive
  // commands above its blank rows. Stretch one blank bezel to the group.
  var blankRow: Int { [0,0,1,6][rawValue] }
  func includes(_ item: ReaderCommandGroup) -> Bool { self == .all || self == item }
}

/// A full six-row window on a regular landscape viewport, with fewer rows
/// when the safe area is shorter. The thumb always represents a real row.
struct FaceListMetrics {
    let count: Int
    let capacity: Int
    init(count: Int, availableHeight: CGFloat) {
        self.count = max(0,count)
        let height = availableHeight.isFinite ? min(264,max(88,availableHeight)) : 264
        capacity = Int(height/44)
    }
    var firstLimit: Int { max(0,count-capacity) }
    var viewport: CGFloat { CGFloat(min(max(1,count),capacity))*44 }
    var travel: CGFloat { max(0,viewport-44) }
    func clamp(_ first:Int) -> Int { min(firstLimit,max(first,0)) }
    func offset(_ first:Int) -> CGFloat {
        guard firstLimit > 0 else { return 0 }
        return travel * CGFloat(clamp(first)) / CGFloat(firstLimit)
    }
    func first(at point: CGFloat) -> Int {
        guard firstLimit > 0, travel > 0, point.isFinite else { return 0 }
        let fraction = min(1,max(0,(point-22)/travel))
        return clamp(Int((CGFloat(firstLimit)*fraction + 1e-8).rounded(.down)))
    }
    func stepped(_ first:Int,tap:CGFloat) -> Int {
        let start=offset(first)
        return clamp(first + (tap < start ? -1 : tap > start+44 ? 1 : 0))
    }
}

enum ReaderEdge: CaseIterable {
  case layout, help, expand, collapse, dialogue
  func key(pinned:Bool) -> String {
    switch self {
    case .layout: return pinned ? "edgeLayoutFixed":"edgeLayout"
    case .help: return pinned ? "edgeHelpFixed":"edgeHelp"
    case .expand: return pinned ? "edgeExpandFixed":"edgeExpand"
    case .collapse: return "edgeCollapse"
    case .dialogue: return pinned ? "edgeHideFixed":"closeText"
    }
  }
  var vertical: Bool { self == .layout || self == .expand }
}

/// Verified command roles for the third interface. It uses three horizontal
/// states throughout, including the reader controls and the file grid.
enum ThirdInterface {
  static let displayFlags=[50200,50220]
  /// The script stores a suppression flag. Keep that value in saves, files
  /// and shortcuts. In Settings, present the original positive visibility.
  struct Visibility {
    let key:String
    let title:String
    init?(_ flag:Int) {
      switch flag {
      case 50200: title="显示毛发"
      case 50220: title="显示插图叠层"
      case 50222: title="显示排泄场景"
      default: return nil
      }
      key="layer"+String(flag)
    }
    func shown(_ suppressed:Bool) -> Bool { !suppressed }
    func raw(_ shown:Bool) -> Bool { !shown }
  }
  static let primaryTitle=["new","load","config","chronicle","exit"]
  static func titleAction(_ role:String) -> String {
    switch role {
    case "config": return "settings"
    case "chronicle": return "chapters"
    default: return role
    }
  }
  static func titleFallback(_ role:String) -> String {
    switch role {
    case "new": return "开始游戏"
    case "load": return "读取存档"
    case "config": return "游戏设置"
    case "chronicle": return "附加内容"
    case "exit": return "结束游戏"
    case "resume": return "继续游戏"
    case "manual": return "操作帮助"
    case "manage": return "资源管理"
    case "extra": return "追加内容"
    default: return role
    }
  }

  static func cell(_ size:[Int]?,columns:Int?,pixelWidth:Int,pixelHeight:Int,
                   state:Int) -> CGRect? {
    guard columns==3, let size, size.count==2,
          (1...2730).contains(size[0]), (1...8192).contains(size[1]),
          pixelWidth==size[0]*3, pixelHeight==size[1], (0...2).contains(state) else { return nil }
    return CGRect(x:size[0]*state,y:0,width:size[0],height:size[1])
  }
  static func displaySlot(_ flag:Int,active:Bool) -> String? {
    guard let index=displayFlags.firstIndex(of:flag) else { return nil }
    return (index==0 ? "readerDisplayA":"readerDisplayB") + (active ? "" : "Alt")
  }
  static func command(_ name:String) -> String? {
    switch name {
    case "auto","back","voice","skip","save","load","qsave","qload","config","title","exit":
      return "dock_"+name
    case "dialogue": return "readerWindow"
    default: return nil
    }
  }
  static func fileKey(writing:Bool,page:Int) -> String? {
    guard (0..<10).contains(page) else { return nil }
    return (writing ? "savePage":"loadPage") + String(page+1)
  }
  static func settingThumb(_ id:String) -> String? {
    switch id {
    case "settings-music": return "settings_0101_0"
    case "settings-effects": return "settings_0101_1"
    case "settings-voice": return "settings_0101_2"
    case "plate-opacity","live-opacity-plate": return "settings_0211_0"
    default: return nil
    }
  }
  static func settingPage(_ section:Int) -> Int {
    switch section {
    case 0,3: return 0
    case 1,2,4: return 1
    default: return 2
    }
  }
  static func presetSlot(_ group:String,offset:Int) -> String? {
    guard let row=["choice1","choice2","choice3","choice4"].firstIndex(of:group),
          (-1...1).contains(offset) else { return nil }
    return "settings_030\(row+1)_\(offset+1)"
  }

  /// UI levels are 1-based. The source switches and image names are 0-based.
  struct Speed {
    private static let automaticMS = [3000, 2500, 2000, 1750, 1500, 1250, 1000, 750, 500, 0]
    let section:String
    var isAuto:Bool { section == "0201" }
    init?(_ id:String) {
      switch id {
      case "auto-interval": section="0201"
      case "text-interval": section="0202"
      default: return nil
      }
    }
    func automaticWait(_ level:Int) -> Int? {
      guard isAuto, (1...Self.automaticMS.count).contains(level) else { return nil }
      return Self.automaticMS[level-1]
    }
    func slot(_ level:Int) -> String { "settings_\(section)_\(level-1)" }
  }

  /// Face order varies by original setting. The first row is "continue"
  /// for choice continuation and "on" for animations, but "off" for fades.
  static func settingFace(_ key:String?, active:Bool) -> String? {
    let part:String
    let firstEnabled:Bool
    switch key {
    case "resumeAutomatic","resumeSkip": (part,firstEnabled)=("0203",true)
    case "onlyRead": (part,firstEnabled)=("0204",false) // UI binds skipUnread
    case "highlightReadText": (part,firstEnabled)=("0206",false)
    case "stopOnTurn": (part,firstEnabled)=("0207",false)
    case "countdown": (part,firstEnabled)=("0208",false)
    case "fades": (part,firstEnabled)=("0209",false)
    case "fullscreen": (part,firstEnabled)=("0210",false)
    case "layer50222": (part,firstEnabled)=("0305",true)
    case "animations","layer50200","layer50220": (part,firstEnabled)=("0306",true)
    case "save","load","quickSave","quickLoad": (part,firstEnabled)=("0307",false)
    default: return nil
    }
    return "settings_"+part+"_"+(active==firstEnabled ? "0":"1")
  }

  /// An authored page counter, not a clock. Values can jump, repeat or clear
  /// explicitly. Only the reader UI may draw it, never the scene renderer.
  static func indicatorKey(_ source:StageIndicator, flags:[Int:Int], enabled:Bool,
                           hidden:Bool, panel:ReaderPanel?, transitioning:Bool, finished:Bool,
                           fade:StageIndicator.Fade?=nil, now:Double=0) -> String? {
    guard enabled, !hidden, panel == nil, !transitioning, !finished else { return nil }
    let raw=flags[source.flag,default:0]
    if raw == 0, let fade, fade.clearing, fade.remaining(at:now)>0 {
      return source.visibleKey(for:fade.slot)
    }
    return source.visibleKey(for:raw)
  }

  static func indicatorRect(_ source:StageIndicator, image:CGSize, canvas:CanvasSpec,
                            viewport:CGSize) -> CGRect {
    guard canvas.valid, image.width>0, image.height>0 else { return .zero }
    let fit=canvas.fit(in:viewport)
    let scale=fit.width/CGFloat(canvas.width)
    return CGRect(x:fit.minX+CGFloat(source.x)*scale,y:fit.minY+CGFloat(source.y)*scale,
                  width:image.width*scale,height:image.height*scale)
  }

  static func sceneReturn(third:Bool,originalRecall:Bool) -> String? {
    third && originalRecall ? "readerSceneReturn":nil
  }

  /// Preserve the original right-side manual column and keep all additional
  /// iOS actions outside the title's main rows, even on a short phone.
  struct TitleLayout {
    let actions:[String]
    let rects:[CGRect]
    init(_ layout:StageLayout,grid:CoverGrid,canResume:Bool,extra:Bool) {
      var items=[String]()
      if canResume { items.append("resume") }
      if extra { items.append("extra") }
      items.append(contentsOf:["manage","manual"])
      actions=items
      let left=max(grid.x+grid.width+CoverGrid.sideGap,CoverGrid.sideOrigin(layout))
      let columns=CoverGrid.sideColumns(items.count,guideY:grid.guideY)
      let rows=(items.count+columns-1)/columns
      let height=min(grid.guideHeight,max(44,(grid.usableHeight-4)/CGFloat(rows)))
      let gaps=CGFloat(columns-1)*CoverGrid.sideSpacing
      let width=max(44,(layout.width-left-CoverGrid.sideInset-gaps)/CGFloat(columns))
      let last=max(height*(CGFloat(rows)-0.5),min(grid.usableHeight-height/2-1,grid.guideY))
      rects=items.indices.map { index in
        let y=last-height/2-CGFloat(rows-1-index/columns)*height
        let x=left+CGFloat(index%columns)*(width+CoverGrid.sideSpacing)
        return CGRect(x:x,y:y,width:width,height:height)
      }
    }
  }
}

enum ControlFrame {
  static func column(columns: Int, enabled: Bool, selected: Bool, pressed: Bool, hover: Bool) -> Int {
    guard columns == 3 || columns == 4 else { return 0 }
    if columns == 4 && (!enabled || selected) { return 3 }
    if !enabled { return 0 }
    if pressed { return 1 }
    return hover || selected ? 2 : 0
  }

  // The PC scripts store 1 for the first choice and 0 for the second.
  // Native decisions use their visible offsets. Keep those offsets stable.
  static func preset(_ group: String, offset: Int) -> String? {
    guard ["choice1","choice2","choice3","choice4"].contains(group),
          (-1...1).contains(offset) else { return nil }
    return "preset_" + group + "_" + ["ask","first","second"][offset+1]
  }

  static func option(_ flag: Int) -> String? {
    switch flag {
    case 9991: return "primaryLayer"
    case 9992: return "secondaryLayer"
    case 9993: return "cutIn"
    case 9999: return "sourceSwitch"
    default: return nil
    }
  }

  static func optionColumns(_ name: String) -> Int {
    (name == "primaryLayer" || name == "secondaryLayer") ? 3 : 4
  }

  static func layerCommand(_ flag: Int, active: Bool, sidebar: Bool) -> String? {
    guard flag == 9991 || flag == 9992, let name=option(flag) else { return nil }
    return command(name + (active ? "_on":"_off"), sidebar:sidebar)
  }

  static func command(_ name: String, sidebar: Bool) -> String {
    if sidebar { return "sidebar_" + name }
    switch name {
    case "save": return "blueSmall"
    case "config": return "blue"
    default: return "dock_" + name
    }
  }
}

struct CoverGrid {
  let columns: Int
  let x, y, width, buttonWidth, row, captionY: CGFloat
  let guideY, guideHeight: CGFloat
  fileprivate let usableHeight: CGFloat
  fileprivate static let sideGap: CGFloat = 5, sideSpacing: CGFloat = 3, sideInset: CGFloat = 6

  fileprivate static func sideOrigin(_ layout: StageLayout) -> CGFloat {
    layout.width * 776 / 1280
  }

  fileprivate static func sideColumns(_ count: Int, guideY: CGFloat) -> Int {
    44 * (CGFloat(count) - 0.5) > guideY ? 2 : 1
  }

  /// Use the same rectangle for artwork, touch input and accessibility.
  /// The origin is relative to the visible title panel in both orientations.
  func buttonFrame(at index: Int) -> CGRect {
    CGRect(x: x + CGFloat(index % columns) * (buttonWidth + 4),
           y: y + CGFloat(index / columns) * row,
           width: buttonWidth, height: row)
  }

  init(_ layout: StageLayout, profile: CoverProfile?, entries: Int, bottomInset: CGFloat = 0) {
    let lowerEdge = layout.height - max(0,bottomInset)
    usableHeight = lowerEdge
    let count = min(8,max(1,entries))
    let availableRows = max(2,Int(floor(lowerEdge/44)))
    let minimumColumns = (count+availableRows-1)/availableRows
    guard let p = profile, p.valid else {
      columns=max(layout.titleColumns,minimumColumns)
      x=layout.width*0.034375
      width=layout.titleWidth
      let rows=CGFloat((count+columns-1)/columns)
      row=min(layout.titleRow,max(44,lowerEdge/rows))
      y = max(0,min(layout.titleY,lowerEdge-row*rows-2))
      buttonWidth=(width-CGFloat(columns-1)*4)/CGFloat(columns)
      captionY=min(y-10,layout.height*0.43)
      guideHeight=max(44,row*0.85)
      guideY=min(layout.height-max(31,row*0.58),lowerEdge-guideHeight/2-2)
      return
    }
    let origin = CGFloat(p.top)*layout.height
    let free = max(1,lowerEdge-origin-3)
    let columnLimit = layout.width < 464 ? 2 : 3
    let preferred = max(layout.phone ? 2 : 1, Int(ceil(CGFloat(count) / max(1,floor(free/44)))))
    columns = max(minimumColumns,min(columnLimit,preferred))
    let rows = CGFloat((count+columns-1)/columns)
    row = max(44,min(layout.phone ? 68 : layout.height/11.2,free/rows))
    y = max(0,min(origin,lowerEdge-row*rows-3))
    guideHeight=max(44,row*0.85)
    guideY=min(layout.height-max(31,row*0.58),lowerEdge-guideHeight/2-2)
    captionY = min(y-max(10,0.022*layout.height), CGFloat(p.caption)*layout.height)
    // Plan for resume and extra before they become available. Leave room for
    // four characters and the label padding, up to the normal side column.
    let side = CGFloat(Self.sideColumns(4,guideY:guideY))
    let labelWidth = ceil(4 * min(23,guideHeight*0.39) + 6)
    let rightStart = layout.width - Self.sideInset - side*labelWidth - (side-1)*Self.sideSpacing
    let limit = max(Self.sideOrigin(layout),rightStart) - Self.sideGap
    // Reduce the left margin and strip in proportion, retaining full tap targets.
    let scale = min(layout.width,limit/CGFloat(p.left+p.width))
    let minimumWidth = CGFloat(columns)*44 + CGFloat(columns-1)*4
    width = max(minimumWidth,CGFloat(p.width)*scale)
    x = max(0,min(CGFloat(p.left)*scale,limit-width))
    buttonWidth = (width-CGFloat(columns-1)*4)/CGFloat(columns)
  }
}

