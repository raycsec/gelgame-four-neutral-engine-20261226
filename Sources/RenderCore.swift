import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// All times are measured from one monotonic origin. Skipped display frames
/// change neither the duration nor the scene that follows a color cover.
struct StageSequence: Sendable {
    struct Sample: Equatable, Sendable {
        var rgb = 0
        var opacity = 0.0
        var dx = 0.0
        var dy = 0.0
    }

    /// A nil picture commits the destination caption's resolved artwork.
    /// Only actual picture changes invalidate the drawing task.
    struct Change: Sendable, Equatable {
        let at: Int
        let picture: FrameSpec?
        let fade: Int

        func remainingFade(at milliseconds: Int) -> Int {
            max(0, fade - max(0, milliseconds - at))
        }
    }

    let commands: [StageCommand]
    let duration: Int
    let changes: [Change]
    let pulse: Bool
    let hasOverlay: Bool
    let fades: Bool
    // The original quake timer moves the base layer every 50 ms. Freeze its
    // integer offsets once per entrance so 60, 90 and 120 Hz see the same path.
    private static let quakeInterval = 50
    private let quakeSteps: [SIMD2<Int8>]
    var changeAt: Int { changes.first?.at ?? duration }

    init?(_ source: [StageCommand], motion: Bool, allowPulse: Bool, flags: [Int:Int] = [:],
          graphicEffect: Bool = true, fades: Bool = true) {
        guard motion, !source.isEmpty, source.count <= 32,
              source.allSatisfy(\.valid) else { return nil }
        // Disabling the source effect omits its timing as well. The separate
        // flash cooldown only suppresses light, keeping the authored timing.
        let instructions = graphicEffect ? source : source.filter { $0.kind != .flash && $0.kind != .quake }
        guard !instructions.isEmpty else { return nil }
        let total = instructions.reduce(0) { $0 + $1.duration }
        guard total <= 60000 else { return nil }
        commands = instructions
        duration = total
        pulse = allowPulse
        self.fades = fades
        hasOverlay = instructions.contains {
            $0.kind != .hold && $0.kind != .fade && ($0.kind != .flash || allowPulse)
        }
        var timeline: [Change] = []
        var steps: [SIMD2<Int8>] = []
        var time = 0
        func draw(_ frame: StageFrame?, at start: Int, fade: Int = 0, opaque: Int? = nil) {
            let picture = opaque.map { FrameSpec(opaque:$0) } ?? frame?.resolve(flags)
            if let prior = timeline.last, prior.picture == picture { return }
            timeline.append(Change(at:start,picture:picture,fade:fades ? fade : 0))
        }
        for (index, command) in instructions.enumerated() {
            let rest = instructions.dropFirst(index+1)
            if command.useTarget == true { draw(nil,at:time) }
            switch command.kind {
            case .fade:
                draw(command.frame,at:time,fade:command.duration)
            case .fadeIn:
                draw(command.frame,at:time)
            case .blackout:
                // Prepare the next surface while it is fully occluded.
                let reveal = rest.first { $0.kind != .hold }
                if reveal?.kind == .fade {
                    // An instant release followed by an ordinary fade must
                    // blend from the covered surface, not the earlier pose.
                    draw(nil,at:time + command.ramp,opaque:command.color ?? 0)
                } else {
                    draw(reveal?.kind == .fadeIn ? reveal?.frame : nil,at:time + command.ramp)
                }
            case .color:
                // A color pulse between two distinct foreground fades
                // covers the first pose until the explicit second fade.
                if !rest.contains(where: { $0.kind == .fade || $0.kind == .fadeIn }) {
                    draw(nil,at:time + command.ramp)
                }
            case .quake:
                // Equal horizontal/vertical limits select a one-sided random
                // displacement on both axes. The first tick starts at 50 ms.
                steps.append(.zero)
                for _ in stride(from: Self.quakeInterval, to: command.duration, by: Self.quakeInterval) {
                    let x = Int8(Double.random(in: 0..<30) - 30)
                    let y = Int8(Double.random(in: 0..<30) - 30)
                    steps.append(SIMD2(x, y))
                }
            case .flash, .hold:
                break
            }
            time += command.duration
        }
        changes = timeline
        quakeSteps = steps
    }

    /// Convert a position on this clock when graphic effects are disabled
    /// partway through a transition. Fades, holds and colour covers keep
    /// their authored timing, even if the pause occurred during a quake.
    func withoutEffectTime(_ milliseconds: Int) -> Int {
        var remaining = min(duration, max(0, milliseconds))
        var kept = 0
        for command in commands {
            let part = min(remaining, command.duration)
            if command.kind != .flash && command.kind != .quake { kept += part }
            remaining -= part
            if remaining == 0 { break }
        }
        return kept
    }

    func deadlines(scoreStop: Int?) -> [Int] {
        var result=changes.map(\.at).filter { $0>0 && $0<duration }
        if let stop=scoreStop, stop>0, stop<duration, !result.contains(stop) {
            result.insert(stop,at:result.firstIndex(where:{ $0>stop }) ?? result.endIndex)
        }
        return result
    }

    func sample(milliseconds: Int) -> Sample {
        guard milliseconds >= 0 && milliseconds < duration else { return Sample() }
        var t = milliseconds
        var pulseUsed = !pulse
        var quakeStart = 0
        var covered: Int?
        for command in commands {
            if t >= command.duration {
                t -= command.duration
                if command.kind == .quake {
                    quakeStart += 1 + (command.duration - 1) / Self.quakeInterval
                }
                if command.kind == .flash { pulseUsed = true }
                if command.kind == .blackout { covered = command.color ?? 0 }
                if command.kind == .fadeIn || command.kind == .fade { covered = nil }
                continue
            }
            let color = command.color ?? (command.kind == .flash ? 0xffffff : 0)
            // The original accumulator changes by 16 on a 0...255 scale.
            func ramp(_ time: Int) -> Double {
                Double(min(255,16 * max(0,time / (command.stepMS ?? 20)))) / 255
            }
            switch command.kind {
            case .color:
                let release = t - command.ramp - (command.holdMS ?? 1000)
                // Snap the blend without moving any source cue, held color or
                // picture change on the shared audio/visual clock.
                if !fades { return Sample(rgb:color,opacity:release < 0 ? 1 : 0) }
                return Sample(rgb:color,opacity:release < 0 ? ramp(t) : 1 - ramp(release))
            case .blackout: return Sample(rgb:color,opacity:fades ? ramp(t) : 1)
            case .fadeIn:
                let reveal = t - (command.holdMS ?? 0)
                return Sample(rgb:color,opacity:fades ? 1 - ramp(reveal) : (reveal < 0 ? 1 : 0))
            case .flash:
                // Carry the complete pulse train's timing. The display uses
                // one low-contrast envelope, even on high-refresh screens.
                guard !pulseUsed else { return Sample() }
                if let attack = command.pulseInMS, let release = command.pulseOutMS {
                    let amount = min(1, Double(t) / Double(attack),
                                     Double(command.duration - t) / Double(release))
                    return Sample(rgb:color,opacity:0.19 * amount)
                }
                let progress = Double(t) / Double(command.duration)
                return Sample(rgb:color,opacity:0.19 * sin(Double.pi * progress))
            case .quake:
                let offset = quakeSteps[quakeStart + t / Self.quakeInterval]
                return Sample(dx:Double(offset.x), dy:Double(offset.y))
            case .fade: return Sample()
            case .hold:
                if let covered { return Sample(rgb:covered,opacity:1) }
                return Sample()
            }
        }
        return Sample()
    }
}

/// The script, the screen and the exported bitmap have independent coordinate systems.
/// The core only works in source pixels and points. Backends implement drawing and storage.
struct CanvasSpec: Codable, Hashable, Sendable {
    let width: Int
    let height: Int
    static let standard = CanvasSpec(width: 1280, height: 720)
    var valid: Bool {
        (1...8192).contains(width) && (1...8192).contains(height) && width * height <= 16_777_216
    }
    var size: CGSize { CGSize(width: width, height: height) }
    var aspect: CGFloat { CGFloat(width) / CGFloat(max(1, height)) }
    var bounds: CGRect { CGRect(origin: .zero, size: size) }
    func fit(in outer: CGSize) -> CGRect {
        Self.fit(size, into: CGRect(origin: .zero, size: outer))
    }
    static func fit(_ source: CGSize, into box: CGRect) -> CGRect {
        guard source.width > 0, source.height > 0, box.width > 0, box.height > 0 else { return .zero }
        let scale = min(box.width / source.width, box.height / source.height)
        let w = source.width * scale
        let h = source.height * scale
        return CGRect(x: box.midX - w * 0.5, y: box.midY - h * 0.5, width: w, height: h)
    }
}

/// Control only the Metal drawable. The scene rectangle, UI and exported
/// source PNG are independent of these settings.
struct PresentationSize {
    static func resolve(_ canvas: CanvasSpec, inside bounds: CGSize, scale: CGFloat,
                        limit: DisplayResolution) -> CanvasSpec? {
        guard canvas.valid, scale.isFinite, scale > 0, bounds.width.isFinite,
              bounds.height.isFinite, bounds.width > 0, bounds.height > 0 else { return nil }
        if limit == .source { return canvas }
        let fit = canvas.fit(in: bounds)
        let height = min(fit.height * scale, CGFloat(limit.heightLimit ?? 8192))
        let ceiling = min(CGFloat(8192) / canvas.aspect,
                          (CGFloat(16_777_216) / canvas.aspect).squareRoot())
        let pixels = min(height, ceiling)
        guard pixels.isFinite, pixels >= 1 else { return nil }
        let output = CanvasSpec(width: Int((pixels * canvas.aspect).rounded()), height: Int(pixels.rounded()))
        return output.valid ? output : canvas
    }

    static func canScale(from source: CanvasSpec, to target: CanvasSpec?) -> Bool {
        guard let target, source.valid, target.valid else { return false }
        return target.width > source.width && target.height > source.height
    }
}

/// Measurements come from Metal presentation timestamps. No target FPS is
/// used to infer that a drawable was presented or a frame limit was reached.
struct FrameMeter {
    private var previous: Double = 0
    private var start: Double = 0
    private var count: Int = 0
    private var longest: Double = 0

    mutating func present(_ t: Double) -> (Int, Double)? {
        guard t.isFinite, t > previous else { return nil }
        if previous == 0 || t - previous > 0.55 {
            start = t
            count = 0
            longest = 0
        } else {
            longest = max(longest, t - previous)
            count += 1
        }
        previous = t
        guard t - start >= 0.98 else { return nil }
        let result = (Int((Double(count) / (t-start)).rounded()), longest * 1000)
        start = t
        count = 0
        longest = 0
        return result
    }
}

struct CanvasItem: Hashable, Sendable {
    let path: String
    let layer: ArtLayer?
    func destination(_ native: CGSize, on canvas: CanvasSpec) -> CGRect {
        guard let layer else { return CanvasSpec.fit(native, into: canvas.bounds) }
        let w = layer.width.map { CGFloat($0) } ?? native.width
        let h = layer.height.map { CGFloat($0) } ?? native.height
        return CGRect(x: layer.x ?? 0, y: layer.y ?? 0, width: w, height: h)
    }
}

/// Authored before-caption sequence. A nil duration waits for a real tap.
/// The clock lives outside the renderer so changing displays, frame rates or
/// actors does not change the number of pictures or start the next voice.
struct InsertTimeline: Sendable {
    struct Phase: Equatable, Sendable {
        let step: Int?
        let shade: UInt8
        let fade: Int
        enum Hold: Sendable { case ramp, interval, tap, none }
        let hold: Hold
        var sourceMS: Int?

        func duration(interval:Int, automatic:Bool, skipping:Bool) -> Int? {
            if let sourceMS { return skipping ? min(sourceMS,200) : sourceMS }
            if hold == .tap && !automatic && !skipping { return nil }
            if hold == .ramp { return 20 }
            if hold == .none { return fade }
            return fade + (skipping ? 200 : min(2000,max(500,interval)))
        }
        func acceptsTap(elapsed:Int) -> Bool {
            (hold == .interval || hold == .tap) && elapsed >= fade
        }
    }
    let phases:[Phase]
    init(plan:InsertPlan, motion:Bool, sequence:FrameSequence?=nil) {
        if plan.sourceTimed == true {
            phases = (sequence?.steps ?? []).enumerated().map { step, frame in
                Phase(step:step,shade:0,fade:0,hold:.interval,sourceMS:frame.milliseconds)
            }
            return
        }
        var list=[Phase]()
        let fade=motion ? 350 : 0
        if plan.numbered>0 {
            if motion {
                for i in 1...8 { list.append(Phase(step:nil,shade:UInt8(16*i),fade:0,hold:.ramp)) }
            }
            for index in 0..<plan.numbered {
                list.append(Phase(step:index,shade:128,fade:fade,hold:.interval))
            }
            list.append(Phase(step:nil,shade:128,fade:fade,hold:.interval))
            if motion {
                for i in (0..<8).reversed() { list.append(Phase(step:nil,shade:UInt8(16*i),fade:0,hold:.ramp)) }
            }
        }
        if plan.tp {
            list.append(Phase(step:plan.numbered,shade:0,fade:fade,hold:.tap))
            list.append(Phase(step:nil,shade:0,fade:fade,hold:.none))
        }
        phases=list
    }
}

struct InsertPlayback: Sendable {
    let plan:InsertPlan
    let sequence:FrameSequence
    let origin:Cursor?
    let base:FrameSpec
    let flags:[Int:Int]
    let timeline:InsertTimeline
    private(set) var offset:Int
    private(set) var savePosition:Int
    private(set) var frame:FrameSpec
    private var parkedMS=0
    private(set) var began:TimeInterval?
    var phase:InsertTimeline.Phase? {
        timeline.phases.indices.contains(offset) ? timeline.phases[offset] : nil
    }

    init?(plan:InsertPlan, sequence:FrameSequence, origin:Cursor?, base:FrameSpec, flags:[Int:Int],
          motion:Bool, resuming:Int?) {
        guard plan.valid(for:sequence), base.screenColor==nil,
              sequence.flag.map({flags[$0,default:0]==1}) ?? true else { return nil }
        self.plan=plan
        self.sequence=sequence
        self.origin=origin
        self.base=base
        self.flags=flags
        timeline=InsertTimeline(plan:plan,motion:motion,sequence:sequence)
        if let resuming {
            guard let restart=timeline.phases.firstIndex(where:{ $0.step==resuming }) else { return nil }
            offset=restart
        } else { offset=0 }
        savePosition=resuming ?? 0
        guard timeline.phases.indices.contains(offset) else { return nil }
        let first=timeline.phases[offset]
        frame=plan.frame(sequence,base:base,flags:flags,step:first.step,shade:first.shade)
    }
    func elapsed(at now:TimeInterval) -> Int {
        parkedMS + (began.map { max(0,Int((now-$0)*1000)) } ?? 0)
    }
    func remainingFade(at now:TimeInterval) -> Int {
        max(0,(phase?.fade ?? 0) - elapsed(at:now))
    }
    mutating func pause(at now:TimeInterval) {
        parkedMS=elapsed(at:now)
        began=nil
    }
    mutating func resume(at now:TimeInterval) {
        if began==nil { began=now }
    }
    mutating func increment(at now:TimeInterval) {
        guard phase != nil else { return }
        offset += 1
        began=now
        parkedMS=0
        guard let phase else { return }
        if let index=phase.step { savePosition=index }
        frame=plan.frame(sequence,base:base,flags:flags,step:phase.step,shade:phase.shade)
    }
    /// Change the authored art without restarting the step's clock. The
    /// replacement is always parked until the owning reader resumes it.
    func selecting(_ replacement:FrameSequence, plan:InsertPlan,
                   base:FrameSpec, flags:[Int:Int], at now:TimeInterval) -> InsertPlayback? {
        guard self.plan.sourceTimed==true, plan.sourceTimed==true, phase != nil,
              !replacement.steps.isEmpty else { return nil }
        let position=min(savePosition,replacement.steps.count-1)
        guard var changed=InsertPlayback(plan:plan,sequence:replacement,origin:origin,base:base,
                                         flags:flags,motion:false,resuming:position) else { return nil }
        changed.parkedMS=min(elapsed(at:now),replacement.steps[position].milliseconds)
        return changed
    }
    mutating func skipToEnd() { offset=timeline.phases.count }
}

/// The same ordered list drives Metal, software, thumbnails and lossless export.
/// Sheet and text decorations do not belong to a render plan.
struct RenderPlan: Hashable, Sendable {
    let canvas: CanvasSpec
    let items: [CanvasItem]
    let shadeBefore: Int?
    let shadeOpacity: UInt8
    init(_ scene: FrameSpec, canvas: CanvasSpec) {
        shadeBefore = scene.shadeBefore
        shadeOpacity = scene.shadeOpacity
        self.canvas = canvas
        var drawList: [CanvasItem] = []
        if let file = scene.bg?.clean { drawList.append(CanvasItem(path: file, layer: nil)) }
        drawList += scene.layers.map { CanvasItem(path: $0.path, layer: $0) }
        items = drawList
    }
}

struct Playfield: Equatable {
    enum Dock { case sides, bottom, inline }
    let screen: CGSize
    let scene: CGRect
    let dock: Dock
    let keys: [CGRect]
    let bottomInset: CGFloat
    let topInset: CGFloat
    let sensorInset: CGFloat
    var outside: Bool { dock != .inline }
    var topSpace: CGFloat { max(0, scene.minY - topInset) }
    var sideSpace: CGFloat { max(0, scene.minX) }

    init(_ size: CGSize, canvas: CanvasSpec = .standard, edge: CGFloat = 0, bottom: CGFloat = 0,
         top: CGFloat = 0) {
        screen = size
        bottomInset = max(0, bottom)
        topInset = max(0, top)
        let safeEdge = max(0, edge)
        sensorInset = safeEdge
        let olderNotch = safeEdge > 0 && safeEdge <= 53 && size.height < 520
        let full = canvas.fit(in: size)
        let ideal: CGRect
        if olderNotch && full.minX >= 68 {
            let box = CGRect(x: edge + 55, y: 0, width: size.width - 2 * (edge + 55), height: size.height)
            ideal = CanvasSpec.fit(canvas.size, into: box)
        } else {
            ideal = full
        }
        let sideSpace = ideal.minX
        let gap = size.height - ideal.height
        let tabletBar = max(73, bottom + 53)
        // The two banks leave a continuous clear zone around the camera in either rotation.
        if sideSpace >= max(68, safeEdge + 6), size.height >= 370, size.width > size.height,
           max(topInset,bottomInset) <= (size.height - 144) / 2 - 91 {
            dock = .sides
            scene = ideal
            let outerEdge: CGFloat = olderNotch ? (safeEdge + 2) : 15
            let keyW = floor(min(100, max(44, sideSpace - 8 - outerEdge)))
            let keyH = floor(min(55, max(44, (size.height - 212) / 4)))
            let inset: CGFloat = max(topInset, bottomInset, size.height < 390 ? 21 : 25)
            let l = sideSpace - 8 - keyW
            let r = ideal.maxX + 8
            var rects = [CGRect]()
            for i in 0..<8 {
                let j = i % 4
                let top = inset + CGFloat(j) * (keyH + 3)
                let bottom = size.height - inset - keyH - CGFloat(3 - j) * (keyH + 3)
                rects.append(CGRect(x: i < 4 ? l : r, y: j < 2 ? top : bottom,
                                    width: keyW, height: keyH))
            }
            keys = rects
        } else if gap >= tabletBar + 20, size.width >= 568, size.width > size.height {
            dock = .bottom
            let split = gap >= (86 + bottomInset) && size.width >= 820
            // Keep both 44-point rows inside the safe area. An iPad mini or
            // a window with a title bar may be just short of the required gap.
            let row: CGFloat = split ? 45 : 0
            let available = CGRect(x:safeEdge, y:topInset + row, width:max(1, size.width - 2 * safeEdge),
                height:max(1,size.height - topInset - bottomInset - 45 - row))
            let fitted = CanvasSpec.fit(canvas.size, into:available)
            let preferred = max(topInset, min(ideal.minY, gap - tabletBar))
            let y0 = split ? fitted.minY : min(preferred, available.maxY - fitted.height)
            scene = CGRect(x:fitted.minX, y:y0, width:fitted.width, height:fitted.height)
            let keyW = floor(min(114, (size.width - 2 * max(20,edge) - 63) / 8))
            let start = 0.5 * (size.width - 8 * keyW - 63)
            let room = size.height - scene.maxY - bottomInset
            let h = min(56, max(44, room - 8))
            let y = scene.maxY + max(0, (room - h) / 2)
            keys = (0..<8).map { i in
                CGRect(x: start + CGFloat(i) * (keyW + 9), y: y, width: keyW, height: h)
            }
        } else {
            dock = .inline
            let box = CGRect(x: safeEdge, y: topInset, width: max(1, size.width - 2 * safeEdge),
                             height: max(1, size.height - bottomInset - topInset))
            scene = CanvasSpec.fit(canvas.size, into: box)
            keys = []
        }
    }
}

/// Control regions are outside the authored rectangle, in screen points. The larger text bank
/// always occupies the long edge opposite the sensor housing. The turn button stays on the right.
struct ReaderMargins {
    enum Action: Int, CaseIterable, Identifiable {
        case save, load, hide, export, auto, history, menu, turn, dialogue, previous, rate
        var id: Int { rawValue }
    }
    let base: Playfield
    let scene: CGRect
    let commands: [Action: CGRect]
    let speaker: CGRect?
    let text: CGRect?
    let location: CGRect?
    let sideText: Bool
    let rightCamera: Bool

    var separate: Bool { base.outside }
    var textOutside: Bool { text != nil }
    var gutter: [CGRect] {
        let s = base.screen
        if base.dock == .sides {
            return [CGRect(x: 0, y: 0, width: scene.minX, height: s.height),
                    CGRect(x: scene.maxX, y: 0, width: s.width - scene.maxX, height: s.height)]
        }
        if base.dock == .bottom {
            return [CGRect(x: 0, y: 0, width: s.width, height: scene.minY),
                    CGRect(x: 0, y: scene.maxY, width: s.width, height: s.height - scene.maxY)]
        }
        return []
    }

    /// Only the interactive part of the trim avoids the Home gesture. The
    /// decorative part still extends to the edge while the controls are hidden.
    var interactiveGutter: [CGRect] {
        let viewport=base.screen
        let bottom=max(base.bottomInset,min(20,viewport.height*0.045))
        let edge=max(base.dock == .bottom ? base.sensorInset : 0,min(20,viewport.height*0.045))
        let safe=CGRect(x:edge,y:base.topInset,width:viewport.width - 2*edge,
                        height:viewport.height - base.topInset - bottom)
        return gutter.compactMap { bank in
            let hit=bank.intersection(safe)
            return !hit.isNull && hit.width >= 44 && hit.height >= 44 ? hit : nil
        }
    }

    /// Each ornament fits between the two button groups, including their shadows.
    /// No vertical stroke is ever painted beneath a control or the sensor label.
    var trimRects: [CGRect] {
        guard base.dock == .sides && !sideText else { return [] }
        return gutter.compactMap { bank in
            let cells = commands.values.filter { bank.contains(CGPoint(x: $0.midX, y: $0.midY)) }
            guard !cells.contains(where: { $0.minY <= bank.midY && $0.maxY >= bank.midY }) else { return nil }
            let start = (cells.filter { $0.midY < bank.midY }.map(\.maxY).max() ?? 0) + 12
            let end = (cells.filter { $0.midY > bank.midY }.map(\.minY).min() ?? bank.height) - 12
            guard end - start >= 44 else { return nil }
            let x = bank == gutter.first ? bank.maxX - 18 : bank.minX + 18
            let height = min(156, end-start)
            return CGRect(x: x-8, y:(start+end-height)*0.5, width:16, height:height)
        }
    }

    init(_ field: Playfield, marginText: Bool, cameraRight: Bool) {
        base = field
        rightCamera = cameraRight
        let w = field.screen.width, h = field.screen.height
        let free = w - field.scene.width
        let roomy = field.dock == .sides && marginText && free >= max(146, field.sensorInset + 90)
        sideText = roomy
        var actions = [Action: CGRect]()
        var original = field.scene
        var tag: CGRect?, words: CGRect?, named: CGRect?
        if roomy {
            let narrow = min(max(65, field.sensorInset, free * 0.427), free - 90)
            let wide = free - narrow
            let readingBank = cameraRight ? 0 : w - wide
            let tools = cameraRight ? w - narrow : 0
            original.origin.x = cameraRight ? wide : narrow
            let bh: CGFloat = max(44, min(54, floor((h - 212) / 4)))
            let y: CGFloat = max(field.bottomInset,field.topInset,h < 390 ? 20 : 27)
            let bytes = min(92, max(44, floor(narrow - 18)))
            let left = tools + (cameraRight ? 7 : narrow - 7 - bytes)
            let commandList: [Action] = cameraRight ? [.save, .load, .hide, .turn] : [.save, .load, .hide, .previous]
            let anchors = [y, y + bh + 3, h - y - 2 * bh - 3, h - y - bh]
            for (i,kind) in commandList.enumerated() {
                actions[kind] = CGRect(x: left, y: anchors[i], width: bytes, height: bh)
            }
            let centreHeight = anchors[2] - anchors[1] - bh
            let inlineTag = narrow < field.sensorInset + 18.5
            if inlineTag {
                tag = CGRect(x:readingBank + 5,y:field.topInset + 3,width:wide - 10,height:18)
            } else {
                tag = CGRect(x: tools + (cameraRight ? 1.5 : narrow - 16.5),
                             y: (h - centreHeight) / 2 + 3, width: 15, height: centreHeight - 6)
            }
            let rows: [[Action]] = cameraRight ? [[.auto, .menu], [.previous, .export]]
                                                  : [[.auto, .menu], [.export, .turn]]
            let pw = min(95, (wide - 2) / 2)
            let x0 = readingBank + (wide - 2 * pw - 1) / 2
            for (row,pair) in rows.enumerated() {
                for (i,kind) in pair.enumerated() {
                    actions[kind] = CGRect(x: x0 + CGFloat(i) * (pw + 1), y: anchors[2 + row],
                                           width: pw, height: bh)
                }
            }
            let rowY = anchors[2] - bh - 3
            actions[.rate] = CGRect(x:x0,y:rowY,width:pw,height:bh)
            actions[.dialogue] = CGRect(x:x0+pw+1,y:rowY,width:pw,height:bh)
            named = CGRect(x: readingBank + (cameraRight ? 9 : 4), y: field.topInset + (inlineTag ? 24 : 16),
                           width: wide - 13, height: inlineTag ? 52 : 60)
            words = CGRect(x: readingBank + 6, y: field.topInset + 81, width: wide - 12,
                           height: rowY - field.topInset - 88)
        } else if field.dock == .bottom && field.topSpace >= 44 && w >= 820 && marginText {
            let top = field.topSpace
            let left = max(field.sensorInset, min(25, 0.023 * w))
            let bw = min(126, floor((w - 2 * left - 170) / 9))
            let height = min(72, top)
            let y = field.topInset + max(0, (top - height) / 2)
            let commands: [Action] = [.save, .load, .hide, .export, .rate, .auto, .history, .menu]
            for (i,kind) in commands.enumerated() {
                let x = i < 4 ? left + CGFloat(i) * (bw + 5) :
                    w - left - bw - CGFloat(7 - i) * (bw + 5)
                actions[kind] = CGRect(x: x, y: y, width: bw, height: height)
            }
            let start = left + (bw + 5) * 4
            tag = CGRect(x: start, y: y, width: w - (bw + 5) * 8 - 2 * left,
                         height: height)
            let th = max(44, min(96, h - field.scene.maxY - field.bottomInset))
            let ty = field.scene.maxY + max(0, (h - field.scene.maxY - field.bottomInset - th) / 2)
            let tw: CGFloat = min(132, max(95, w * 0.108))
            let speakerWidth: CGFloat = min(198, max(160, w * 0.155))
            let nextHeight = min(th,72)
            let side = max(20,field.sensorInset)
            actions[.turn] = CGRect(x:w - tw - side, y:ty + (th - nextHeight)/2, width:tw, height:nextHeight)
            actions[.previous] = CGRect(x:side, y:ty + (th - nextHeight)/2, width:tw, height:nextHeight)
            named = CGRect(x:tw + side + 10, y:ty, width:speakerWidth, height:th)
            words = CGRect(x:tw + speakerWidth + side + 23, y:ty,
                           width:w - speakerWidth - 2 * (tw + side) - 40, height:th)
        } else if field.dock == .sides {
            let order: [Action] = [.save, .load, .hide, .previous, .auto, .dialogue, .menu, .turn]
            for (i,kind) in order.enumerated() { actions[kind] = field.keys[i] }
            let rail = field.keys[cameraRight ? 0 : 4]
            actions[.export] = CGRect(x:rail.minX, y:h/2-rail.height-1.5, width:rail.width, height:rail.height)
            actions[.rate] = CGRect(x:rail.minX, y:h/2+1.5, width:rail.width, height:rail.height)
        } else if field.dock == .bottom {
            let order: [Action] = [.previous, .save, .load, .hide, .export, .rate, .auto, .dialogue, .menu, .turn]
            let bw = min(126, floor((w - 54 - 2 * max(6,field.sensorInset))/10))
            let height = max(44, min(72, h - original.maxY - field.bottomInset))
            let left = 0.5 * (w - bw * 10 - 54)
            for (i,kind) in order.enumerated() {
                actions[kind] = CGRect(x: left + CGFloat(i)*(bw+6),
                    y: original.maxY + max(0,(h-original.maxY-field.bottomInset-height)/2),
                    width: bw, height: height)
            }
            if field.topSpace >= 25 {
                let left = max(10,field.sensorInset)
                tag = CGRect(x:left, y:field.topInset, width:w - 2 * left, height:field.topSpace)
            }
        }
        scene = original
        commands = actions
        speaker = named
        text = words
        location = tag
    }
}

/// A portrait menu in which pose, expression and background are authored
/// menu actions. No Cartesian product of actor and expression lists is made.
struct PortraitTour {
    enum Step { case home, pose, expression, reserved, background, preview }
    enum Preview { case people, backdrop, combined }
    struct Position: Equatable {
        var group = 0
        var mode = 0
        var pose = 0
        var face = 0
        var supplement: Int?
    }
    private(set) var step = Step.home
    private(set) var preview = Preview.people
    private(set) var slots: [Position?] = [nil,nil,nil]
    private(set) var active = 1
    private(set) var draft = Position()
    private(set) var background: Int?
    private(set) var page = 0
    private var expressionPage = 0

    mutating func begin(_ index: Int) {
        guard step == .home, slots.indices.contains(index) else { return }
        active = index
        draft = slots[index] ?? Position()
        page = 0
        step = .pose
    }
    mutating func selectGroup(_ index: Int, in bank: PortraitAtlas) {
        guard step == .pose, bank.groups.indices.contains(index) else { return }
        draft = Position(group:index,mode:draft.mode)
    }
    mutating func toggleVariant() {
        guard step == .pose else { return }
        draft = Position(group:draft.group,mode:1-draft.mode)
    }
    mutating func clear() {
        guard step == .pose else { return }
        slots[active] = nil
        back()
    }
    mutating func chooseBackground() {
        guard step == .home else { return }
        step = .background
        page = 0
    }
    mutating func show() {
        guard step == .home, background != nil else { return }
        preview = .combined
        step = .preview
    }
    mutating func back() {
        if step == .reserved {
            step = .expression
            page = expressionPage
            return
        }
        step = step == .expression ? .pose : .home
        page = 0
    }
    func currentPose(_ bank:PortraitAtlas) -> PortraitAtlas.Pose {
        bank.groups[draft.group].variants[draft.mode].poses[draft.pose]
    }
    mutating func openSupplement(_ bank:PortraitAtlas) {
        guard step == .expression, currentPose(bank).extraCount > 0 else { return }
        expressionPage = page
        page = 0
        step = .reserved
    }
    func supplementalFrame(_ bank:PortraitAtlas, item:Int, alternate:Bool) -> FrameSpec? {
        guard step == .reserved else { return nil }
        let pose=currentPose(bank)
        guard let face=pose.extra(item) else { return nil }
        let body = alternate ? pose.alternate ?? pose.body : pose.body
        return FrameSpec(base:bank.planes[bank.standby],
                         art:[ArtLayer(path:bank.planes[body]),ArtLayer(path:bank.planes[face])])
    }
    func pageCount(_ bank: PortraitAtlas) -> Int {
        switch step {
        case .expression: return currentPose(bank).sheets.count
        case .reserved: return (currentPose(bank).extraCount+11)/12
        case .background: return bank.backgrounds.count
        default: return 1
        }
    }
    mutating func turn(_ delta: Int, in bank: PortraitAtlas) {
        guard delta == -1 || delta == 1 else { return }
        let n = pageCount(bank)
        page = (page + delta + n) % n
    }
    func sheet(_ bank: PortraitAtlas, alternate: Bool) -> Int? {
        switch step {
        case .home: return bank.home[background == nil ? 0 : 1]
        case .pose: return bank.groups[draft.group].variants[draft.mode].sheets[alternate ? 1 : 0]
        case .expression: return bank.groups[draft.group].variants[draft.mode].poses[draft.pose].sheets[page]
        case .background: return bank.backgrounds[page]
        case .reserved, .preview: return nil
        }
    }
    func entries(_ bank: PortraitAtlas, backdrops: Int) -> Range<Int> {
        switch step {
        case .home: return 0..<(background == nil ? 4 : 5)
        case .pose: return bank.groups[draft.group].variants[draft.mode].poses.indices
        case .expression:
            let poses = bank.groups[draft.group].variants[draft.mode].poses
            return page*28..<min((page+1)*28,poses[draft.pose].actionCount)
        case .reserved: return page*12..<min((page+1)*12,currentPose(bank).extraCount)
        case .background: return page*25..<min((page+1)*25,backdrops)
        case .preview: return 0..<0
        }
    }

    mutating func choose(_ number: Int, in bank: PortraitAtlas, backdrops: Int) {
        guard entries(bank,backdrops:backdrops).contains(number) else { return }
        switch step {
        case .home:
            if number < 3 { begin(number) }
            else if number == 3 { chooseBackground() }
            else { show() }
        case .pose:
            draft.pose = number
            draft.face = 0
            draft.supplement = nil
            step = .expression
        case .expression, .reserved:
            if step == .reserved { draft.supplement = number }
            else { draft.face = number }
            slots[active] = draft
            preview = .people
            step = .preview
        case .background:
            background = number
            preview = .backdrop
            step = .preview
        case .preview: return
        }
        page = 0
    }

    /// Rectangles describe pre-existing button regions, never scene crops.
    func rect(_ item: Int) -> CGRect? {
        switch step {
        case .home:
            if (0..<3).contains(item) { return CGRect(x:417+296*item,y:189,width:256,height:144) }
            if item == 3 { return CGRect(x:713,y:373,width:256,height:144) }
            return item == 4 && background != nil ? CGRect(x:296,y:632,width:800,height:80) : nil
        case .pose:
            guard (0..<10).contains(item) else { return nil }
            return CGRect(x:265+192*(item%5),y:85+316*(item/5),width:182,height:306)
        case .expression:
            let columns = [91,249,408,565,723,881,1039]
            let i = item-page*28
            guard (0..<28).contains(i) else { return nil }
            return CGRect(x:columns[i%7],y:84+158*(i/7),width:150,height:150)
        case .background:
            let i = item-page*25
            guard (0..<25).contains(i) else { return nil }
            return CGRect(x:120+210*(i%5),y:95+123*(i/5),width:200,height:112)
        case .reserved, .preview: return nil
        }
    }

    /// Slot numbers on the original stage are centre 1, left 2, right 3.
    /// The default compositor processes them in descending order.
    func frame(_ bank: PortraitAtlas, backdrops:[String], canvas:CanvasSpec,
               shift:Double, alternate:Bool) -> FrameSpec {
        let backdrop = background.flatMap { backdrops.indices.contains($0) ? backdrops[$0] : nil }
        let base = preview == .people ? bank.planes[bank.standby] : backdrop
        var layers: [ArtLayer] = []
        if preview != .backdrop {
            for n in [2,0,1] {
                guard let placed = slots[n] else { continue }
                let variant = bank.groups[placed.group].variants[placed.mode]
                let pose = variant.poses[placed.pose]
                // A recognised menu action can intentionally leave this position
                // empty. Keep the selection for the next preview and other slots.
                let face: Int
                if let item=placed.supplement {
                    guard let plane=pose.extra(item) else { continue }
                    face=plane
                } else {
                    guard pose.faces.indices.contains(placed.face) else { continue }
                    face=pose.faces[placed.face]
                }
                let body = alternate ? pose.alternate ?? pose.body : pose.body
                for plane in [body,face] {
                    var layer = ArtLayer(path:bank.planes[plane])
                    layer.x = (Double((n-1)*canvas.width)*shift).rounded()
                    layers.append(layer)
                }
            }
        }
        return FrameSpec(base:base,art:layers)
    }
}

/// Scene composition uses the same native canvas as regular play. A pose
/// and its expression always move together. All offsets are in source pixels.
struct PortraitBoard {
    enum Field: String, CaseIterable, Identifiable {
        case actor, pose, face, background
        var id: String { rawValue }
        var title: String {
            switch self {
            case .actor: return "人物"
            case .pose: return "服装"
            case .face: return "表情"
            case .background: return "背景"
            }
        }
    }
    struct Position {
        var actor: Int?
        var pose = 0
        var face = 0
    }
    private(set) var slots: [Position] = [Position(),Position(actor:0),Position()]
    var active = 1
    var centreFront = true
    private(set) var setting = 0
    var current: Position { slots[active] }
    var visible: Bool { current.actor != nil }

    func index(_ field: Field) -> Int {
        switch field {
        case .actor: return current.actor ?? -1
        case .pose: return current.pose
        case .face: return current.face
        case .background: return setting
        }
    }
    mutating func choose(_ field: Field, _ value: Int) {
        switch field {
        case .actor: slots[active] = Position(actor:value < 0 ? nil : value)
        case .pose: slots[active].pose = value
        case .face: slots[active].face = value
        case .background: setting = value
        }
    }
    mutating func move(_ field: Field, count: Int, by delta: Int) {
        guard count > 0 else { return }
        let start = index(field)
        let choice = start < 0 ? (delta < 0 ? count-1 : 0) : (start+delta+count) % count
        choose(field,choice)
    }
    func frame(cast: [PortraitSet], backdrops: [String], canvas: CanvasSpec, shift: Double = 0.25) -> FrameSpec {
        let background = backdrops.indices.contains(setting) ? backdrops[setting] : nil
        var layers: [ArtLayer] = []
        for i in centreFront ? [0,2,1] : [1,0,2] {
            let slot=slots[i]
            guard let character=slot.actor, cast.indices.contains(character) else { continue }
            let art=cast[character].frame(background:nil,pose:slot.pose,face:slot.face)
            for var layer in art.layers {
                layer.x=(Double((i-1)*canvas.width)*shift).rounded()
                layers.append(layer)
            }
        }
        return FrameSpec(base:background,art:layers)
    }
}

/// A guided session stages its edits separately from the existing composition.
/// Numeric selection indices always refer to the unmodified source-order arrays.
struct PortraitSetup {
    enum Step: Int { case pose, expression, background, confirm }
    private(set) var step = Step.pose
    private(set) var stage = PortraitBoard()
    private(set) var hasBackground = false
    private var readyFaces = Set<Int>()

    init(centreFront: Bool) {
        stage.centreFront=centreFront
        stage.choose(.actor,-1)
    }

    var occupied: [Int] { stage.slots.indices.filter { stage.slots[$0].actor != nil } }
    var ready: Bool {
        switch step {
        case .pose: return true
        case .expression: return occupied.allSatisfy(readyFaces.contains)
        case .background, .confirm: return hasBackground
        }
    }

    mutating func edit(_ slot: Int) {
        guard stage.slots.indices.contains(slot),
              step == .pose || (step == .expression && stage.slots[slot].actor != nil) else { return }
        stage.active=slot
    }

    mutating func setPose(_ pose: ControlAtlas.Position?) {
        guard step == .pose else { return }
        stage.choose(.actor,pose?.actorIndex ?? -1)
        if let pose { stage.choose(.pose,pose.poseIndex) }
        readyFaces.remove(stage.active)
    }

    mutating func setFace(_ index: Int) {
        guard step == .expression, stage.visible else { return }
        stage.choose(.face,index)
        readyFaces.insert(stage.active)
    }

    mutating func setBackground(_ index: Int) {
        guard step == .background else { return }
        stage.choose(.background,index)
        hasBackground=true
    }

    func faceSelected(_ index: Int) -> Bool { readyFaces.contains(index) }

    mutating func next() {
        guard ready else { return }
        switch step {
        case .pose:
            if let first=occupied.first {
                stage.active=first
                step = .expression
            } else { step = .background }
        case .expression: step = .background
        case .background: step = .confirm
        case .confirm: break
        }
    }

    mutating func back() {
        switch step {
        case .pose: break
        case .expression: step = .pose
        case .background: step = occupied.isEmpty ? .pose : .expression
        case .confirm: step = .background
        }
    }
}
