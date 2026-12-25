import Foundation

enum SubtitleLanguage: String, Codable, CaseIterable, Identifiable {
    case zh, ja, both
    var id: String { rawValue }
    var label: String {
        switch self {
        case .zh: return "简体中文"
        case .ja: return "日文"
        case .both: return "双语"
        }
    }
}

enum VoiceLanguage: String, Codable, CaseIterable, Identifiable {
    case ja, zh
    var id: String { rawValue }
    var label: String { self == .ja ? "日语原声" : "中文配音" }
    var short: String { self == .ja ? "日" : "中" }
}

/// Process-wide values set in iOS Settings. They are never stored in a title's
/// preferences, included in a save, or reset by the in-game defaults command.
struct SpeechOptions: Equatable, Sendable {
    let enabled: Bool
    let lookahead: Int

    init(defaults: UserDefaults = .standard) {
        enabled = defaults.bool(forKey: "SpeechLocalMandarin")
        let requested = defaults.string(forKey: "SpeechPreloadDepth").flatMap(Int.init) ?? 2
        lookahead = (1...3).contains(requested) ? requested : 2
    }
}

enum DisplayPace: String, CaseIterable, Sendable {
    case high, hz90, adaptive, standard, demand
    func target(limit: Int, active: Bool = true, moving: Bool = true,
                constrained: Bool = false) -> Int {
        guard active, limit > 0, self != .demand else { return 0 }
        if (self == .adaptive || constrained) && !moving { return 0 }
        return min(limit, constrained || self == .standard ? 60 : (self == .hz90 ? 90 : 120))
    }
}

enum DisplayResolution: String, CaseIterable, Sendable {
    case screen, source, p720, p1080, p1440
    var heightLimit: Int? {
        switch self {
        case .screen, .source: return nil
        case .p720: return 720
        case .p1080: return 1080
        case .p1440: return 1440
        }
    }
}

/// Mirrors the three native MTLFXSpatialScalerColorProcessingMode cases.
enum SpatialColor: String, CaseIterable, Sendable {
    case perceptual, linear, hdr
}

enum DisplayFilter: String, CaseIterable, Sendable {
    case auto, linear, nearest
}

struct RendererOptions: Equatable, Sendable {
    let pace: DisplayPace
    let resolution: DisplayResolution
    let metalFX: Bool
    let spatialColor: SpatialColor
    let hdrDisplay: Bool
    let appleHUD: Bool
    let counter: Bool
    let prefetch: Bool
    let freshCapture: Bool
    let nativeThumbnails: Bool
    let reducedFilter: DisplayFilter
    let fullFilter: DisplayFilter
    let software: Bool

    func displayFilter(fullscreen: Bool) -> DisplayFilter {
        fullscreen ? fullFilter : reducedFilter
    }

    init(defaults: UserDefaults = .standard) {
        pace = DisplayPace(rawValue: defaults.string(forKey: "RendererCadence") ?? "") ?? .high
        resolution = DisplayResolution(rawValue: defaults.string(forKey: "RendererResolution") ?? "") ?? .screen
        metalFX = (defaults.object(forKey: "RendererMetalFX") as? Bool) ?? true
        hdrDisplay = defaults.bool(forKey:"RendererHDRDisplay")
        spatialColor = SpatialColor(rawValue:defaults.string(forKey:"RendererColorMode") ?? "") ?? .perceptual
        appleHUD = defaults.bool(forKey: "MetalHUDForceEnabled")
        counter = defaults.bool(forKey: "RendererFrameCounter")
        prefetch = (defaults.object(forKey: "RendererPreload") as? Bool) ?? true
        freshCapture = defaults.bool(forKey: "RendererFreshCapture")
        nativeThumbnails = defaults.bool(forKey: "RendererNativeThumbnails")
        reducedFilter = DisplayFilter(rawValue: defaults.string(forKey: "RendererReducedFilter") ?? "") ?? .auto
        fullFilter = DisplayFilter(rawValue: defaults.string(forKey: "RendererFullFilter") ?? "") ?? .auto
        software = defaults.bool(forKey: "RendererSoftware")
    }
}

enum ConfirmationKind: String, CaseIterable, Identifiable, Sendable {
    case general, rewind, cut, jump, warp, title, exit, memory, save, load, overwrite, delete
    var sourceDialog: String? {
        switch self {
        case .overwrite: return "dlgOverwrite"
        case .delete: return "dlgDelete"
        case .title: return "dlgTitle"
        case .exit, .jump, .warp, .cut, .rewind, .memory, .save, .load: return "dialog_" + rawValue
        case .general: return nil
        }
    }
    var id: String { rawValue }
    static func available(chapters:Bool) -> [Self] {
        chapters ? allCases.filter { $0 != .warp } : allCases
    }
    func title(chapters:Bool) -> String {
        chapters && self == .cut ? "下一章" : title
    }
    var title: String {
        switch self {
        case .general: return "一般操作"
        case .rewind: return "回到开头"
        case .cut: return "下一段"
        case .jump: return "下一选项"
        case .warp: return "重要节点"
        case .title: return "返回标题"
        case .exit: return "结束本次游戏"
        case .memory: return "退出回想"
        case .save: return "写入新存档"
        case .load: return "读取存档"
        case .overwrite: return "覆盖存档"
        case .delete: return "删除存档"
        }
    }
}

enum DialogueFont: String, Codable, CaseIterable, Identifiable, Sendable {
    case song, hei, rounded
    var id: String { rawValue }
    var label: String {
        switch self {
        case .song: return "宋体"
        case .hei: return "黑体"
        case .rounded: return "圆体"
        }
    }
}

/// A page is measured once after line breaking. The original accumulates
/// horizontal advances at a fixed logical cadence, independently of display Hz.
/// Custom millisecond profiles retain their constant per-grapheme interval.
struct CaptionTiming: Equatable, Sendable {
    static let steps = [1, 2, 4, 6, 8, 12, 16, 32, 100]
    static let ticksPerSecond = 30.0
    let count: Int
    let duration: Double
    private let starts: [Double]?
    private let interval: Double

    init(rows:[String], preferences:Preferences, features:ReaderFeatures) {
        let rate = preferences.playbackRate
        let preset = preferences.textSpeed(for:features)
        if let preset, preset <= Self.steps.count {
            let advance = Self.steps[preset - 1]
            let hz = Self.ticksPerSecond * rate
            var times = [Double]()
            var ticks = 0
            for row in rows {
                var width = 0
                for glyph in row {
                    times.append(Double(ticks + width / advance) / hz)
                    width += Self.units(glyph) * 13
                }
                // An exact edge still belongs to this row. Discard overshoot.
                ticks += width / advance + 1
            }
            starts = times
            count = times.count
            interval = 0
            duration = Double(ticks) / hz
        } else {
            starts = nil
            count = rows.reduce(0) { $0 + $1.count }
            interval = preset == nil ? preferences.typeDelay / (1000 * rate) : 0
            duration = Double(count) * interval
        }
    }

    /// Match SubtitlePages.add before a width is known. A final newline
    /// terminates the current row without starting a new empty one.
    static func unwrappedRows(_ text:String) -> [String] {
        guard !text.isEmpty else { return [] }
        var rows = text.components(separatedBy:"\n")
        if rows.last == "" { rows.removeLast() }
        return rows
    }

    private static func units(_ glyph:Character) -> Int {
        if glyph.isASCII { return 1 }
        let scalars = glyph.unicodeScalars
        // Voiced half-width kana can be two source bytes in one grapheme.
        if scalars.allSatisfy({ (0xff61...0xff9f).contains($0.value) }) { return scalars.count }
        return 2
    }

    func visible(at elapsed:Double) -> Int {
        guard elapsed >= 0 else { return 0 }
        guard elapsed < duration else { return count }
        guard let starts else { return min(count, Int(elapsed / interval) + 1) }
        var lower = 0, upper = count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if starts[middle] <= elapsed { lower = middle + 1 }
            else { upper = middle }
        }
        return lower
    }

    func nextChange(afterVisible amount:Int) -> Double {
        guard count > 0, amount < count else { return duration }
        let index = max(0, amount)
        return starts?[index] ?? Double(index) * interval
    }
}

struct Preferences: Codable, Equatable {
    var subtitles: SubtitleLanguage = .zh
    var voice: VoiceLanguage = .ja
    var perSpeaker: [String: VoiceLanguage] = [:]
    private var pitchOffsets: [String: Double] = [:]
    var actorGains: [String:Double]?
    /// Original VolCV indices, independent of localized names and aliases.
    /// Channel zero stays in gameValues.others for existing profile documents.
    private var channelGains: [Int:Double]?
    var volume: Double = 0.86
    // Optional persisted fields allow in-place upgrades from earlier profiles.
    private var gameSwitches: [String:Bool]?
    private var gameValues: [String:Double]?
    private var face: DialogueFont?
    /// PostScript name of an optional local face. Keep the portable choice
    /// so the same settings still read correctly on a different device.
    var installedFont: String?
    private var decisions: [String:Int]?
    private var confirmations: [String:Bool]?
    private var quickConfirmations: [String:Bool]?
    var font: DialogueFont {
        get { face ?? .song }
        set { face = newValue; installedFont = nil }
    }
    private var validFontName: Bool {
        guard let installedFont else { return true }
        return installedFont.clean != nil && installedFont.utf8.count <= 192 &&
            installedFont.rangeOfCharacter(from:.controlCharacters) == nil &&
            !installedFont.contains("/") && !installedFont.contains("\\")
    }
    subscript(option key: String, default fallback: Bool) -> Bool {
        get { gameSwitches?[key] ?? fallback }
        set {
            if gameSwitches == nil { gameSwitches = [:] }
            gameSwitches?[key] = newValue
        }
    }
    private subscript(value key: String, default fallback: Double, range bounds: ClosedRange<Double>) -> Double {
        get { (gameValues?[key] ?? fallback).clamped(to:bounds) }
        set {
            if gameValues == nil { gameValues = [:] }
            gameValues?[key] = newValue.clamped(to:bounds)
        }
    }
    var stopOnTurn: Bool {
        get { self[option:"stopOnTurn",default:true] }
        set { self[option:"stopOnTurn",default:true] = newValue }
    }
    var hideDuringSpeech: Bool {
        get { self[option:"hideDuringSpeech",default:false] }
        set { self[option:"hideDuringSpeech",default:false] = newValue }
    }
    var singleClick: Bool {
        get { self[option:"singleClick",default:true] }
        set { self[option:"singleClick",default:true] = newValue }
    }
    var bold: Bool {
        get { self[option:"bold",default:false] }
        set { self[option:"bold",default:false] = newValue }
    }
    var highlightReadText: Bool {
        get { self[option:"readTextColor",default:true] }
        set { self[option:"readTextColor",default:true] = newValue }
    }
    func captionTint(wasRead:Bool, features:ReaderFeatures) -> UInt32? {
        wasRead && highlightReadText ? features.messageStyle?.readRGB : nil
    }
    var highlightChoices: Bool {
        get { self[option:"choiceColor",default:true] }
        set { self[option:"choiceColor",default:true] = newValue }
    }
    var previewInserts: Bool {
        get { self[option:"preview",default:true] }
        set { self[option:"preview",default:true] = newValue }
    }
    var pinCommandBar: Bool {
        get { self[option:"pin",default:true] }
        set { self[option:"pin",default:true] = newValue }
    }
    var fullscreen: Bool {
        get { self[option:"fullscreen",default:true] }
        set { self[option:"fullscreen",default:true] = newValue }
    }
    var graphicEffect: Bool {
        get { self[option:"graphicEffect",default:true] }
        set { self[option:"graphicEffect",default:true] = newValue }
    }
    var controlsConcealed: Bool { buttonsOpacity < 16.0/255 }
    mutating func restorePlate(for features:ReaderFeatures = ReaderFeatures()) {
        frameOpacity = features.messageStyle?.opacity ?? 128.0/255
        borderOpacity = 200.0/255
        buttonsOpacity = 200.0/255
    }
    var buttonsOpacity: Double {
        get { self[value:marginText ? "marginControls":"overlayControls",default:200.0/255,range:0...1] }
        set { self[value:marginText ? "marginControls":"overlayControls",default:200.0/255,range:0...1] = newValue }
    }
    var frameOpacity: Double {
        get { self[value:marginText ? "marginFrame":"overlayFrame",default:opacity,range:0...1] }
        set { self[value:marginText ? "marginFrame":"overlayFrame",default:opacity,range:0...1] = newValue }
    }
    // The source keeps independent opacity values for the two reader layouts.
    var borderOpacity: Double {
        get { self[value:marginText ? "marginBorder":"overlayBorder",default:200.0/255,range:0...1] }
        set { self[value:marginText ? "marginBorder":"overlayBorder",default:200.0/255,range:0...1] = newValue }
    }
    var femaleVolume: Double {
        get { self[value:"female",default:1,range:0...1] }
        set { self[value:"female",default:1,range:0...1] = newValue }
    }
    var maleVolume: Double {
        get { self[value:"male",default:1,range:0...1] }
        set { self[value:"male",default:1,range:0...1] = newValue }
    }
    var otherVolume: Double {
        get { self[value:"others",default:1,range:0...1] }
        set { self[value:"others",default:1,range:0...1] = newValue }
    }
    var typeDelay: Double {
        get { self[value:"textMS",default:5,range:0...100] }
        set {
            gameValues?["textPreset"] = nil
            self[value:"textMS",default:5,range:0...100] = newValue
        }
    }
    mutating func selectTextSpeed(_ level:Int) {
        guard (1...10).contains(level) else { return }
        gameValues?["textMS"] = nil
        self[value:"textPreset",default:7,range:1...10] = Double(level)
    }
    func textSpeed(for features:ReaderFeatures) -> Int? {
        guard features.messageStyle != nil, gameValues?["textMS"] == nil else { return nil }
        return Int(self[value:"textPreset",default:7,range:1...10])
    }
    // Only the slider thumb uses a nominal full-width character. Playback
    // keeps the preset until the user actually moves the custom slider.
    var thirdTextSlider: Double {
        get {
            if gameValues?["textMS"] != nil { return typeDelay }
            let level = Int(self[value:"textPreset",default:7,range:1...10])
            guard level <= CaptionTiming.steps.count else { return 0 }
            let step = Double(CaptionTiming.steps[level-1])
            return min(100, (26_000 / (step * CaptionTiming.ticksPerSecond)).rounded())
        }
        set { typeDelay = newValue }
    }
    var thirdAutoWait: Double {
        get { self[value:"autoMS",default:1000,range:0...8500] }
        set { self[value:"autoMS",default:1000,range:0...8500] = newValue }
    }
    func autoWait(for features:ReaderFeatures) -> Double {
        features.messageStyle == nil ? autoWait : thirdAutoWait
    }
    var autoWait: Double {
        get { self[value:"autoMS",default:1000,range:500...8500] }
        set { self[value:"autoMS",default:1000,range:500...8500] = newValue }
    }
    var insertWait: Double {
        get { self[value:"insertMS",default:1000,range:500...2000] }
        set { self[value:"insertMS",default:1000,range:500...2000] = newValue }
    }
    private static let quickKinds: [ConfirmationKind] = [.save, .overwrite, .load]
    func confirm(_ kind: ConfirmationKind, quick: Bool = false) -> Bool {
        // JSON settings materialize defaults for every normal operation.
        // Keep quick commands one-tap until an explicit user choice.
        if quick && Self.quickKinds.contains(kind) { return quickConfirmations?[kind.rawValue] ?? false }
        return confirmations?[kind.rawValue] ?? true
    }
    mutating func setConfirm(_ kind: ConfirmationKind, _ state: Bool, independent: Bool = false) {
        if confirmations == nil { confirmations = [:] }
        confirmations?[kind.rawValue] = state
        if !independent && Self.quickKinds.contains(kind) {
            if quickConfirmations == nil { quickConfirmations = [:] }
            quickConfirmations?[kind.rawValue] = state
        }
    }
    /// The dedicated quick slot has one write preference even when occupied.
    /// Keep the legacy overwrite lookup in sync for older callers.
    mutating func setQuickConfirm(_ kind: ConfirmationKind, _ state: Bool) {
        guard Self.quickKinds.contains(kind) else { return }
        if quickConfirmations == nil { quickConfirmations = [:] }
        if kind == .load {
            quickConfirmations?[ConfirmationKind.load.rawValue] = state
        } else {
            quickConfirmations?[ConfirmationKind.save.rawValue] = state
            quickConfirmations?[ConfirmationKind.overwrite.rawValue] = state
        }
    }
    mutating func setAllConfirmations(_ enabled: Bool, independent: Bool, chapters:Bool = false) {
        for kind in ConfirmationKind.available(chapters:chapters) {
            setConfirm(kind,enabled,independent:independent)
        }
        if independent {
            setQuickConfirm(.save,enabled)
            setQuickConfirm(.load,enabled)
        }
    }
    func allConfirmations(_ enabled: Bool, independent: Bool, chapters:Bool = false) -> Bool {
        ConfirmationKind.available(chapters:chapters).allSatisfy { confirm($0) == enabled }
            && (!independent || Self.quickKinds.allSatisfy { confirm($0,quick:true) == enabled })
    }
    func option(_ key: ReaderFeatures.Option, for features: ReaderFeatures) -> Bool {
        guard let fallback=features.initial(key) else { return key.fallback }
        return self[option:key.rawValue,default:fallback]
    }
    /// Check only at dispatch. An active sequence must run to its own end.
    func permitsAnimation(_ sequence: FrameSequence, for features: ReaderFeatures) -> Bool {
        sequence.animation != true || option(.animations,for:features)
    }
    mutating func setOption(_ key: ReaderFeatures.Option, _ value: Bool, for features: ReaderFeatures) {
        guard let fallback=features.initial(key) else { return }
        self[option:key.rawValue,default:fallback] = value
    }
    /// Apply title defaults only where the user has not already made a choice.
    /// No capabilities are serialized in a user-editable settings document.
    func configured(for features: ReaderFeatures) -> Preferences {
        var result=self
        if features.messageStyle == nil { result.gameValues?["textPreset"] = nil }
        if let initial=features.independentConfirmations {
            if let save=initial.save, confirmations?[ConfirmationKind.save.rawValue] == nil {
                result.setConfirm(.save,save,independent:true)
            }
            if let load=initial.load, confirmations?[ConfirmationKind.load.rawValue] == nil {
                result.setConfirm(.load,load,independent:true)
            }
            let save=quickConfirmations?[ConfirmationKind.save.rawValue] ?? initial.quickSave ?? confirm(.save,quick:true)
            let load=quickConfirmations?[ConfirmationKind.load.rawValue] ?? initial.quickLoad ?? confirm(.load,quick:true)
            result.setQuickConfirm(.save,save)
            result.setQuickConfirm(.load,load)
        }
        for key in ReaderFeatures.Option.allCases {
            if features.initial(key) != nil {
                result.setOption(key,option(key,for:features),for:features)
            } else {
                result.gameSwitches?[key.rawValue] = nil
            }
        }
        return result
    }
    func choice(_ group: String) -> Int { decisions?[group] ?? -1 }
    mutating func choose(_ group: String, _ item: Int) {
        if decisions == nil { decisions = [:] }
        decisions?[group] = item < 0 ? nil : item
    }
    var playbackRate: Double { speed.clamped(to:0.5...2) }
    var rateLabel: String {
        let percent = Int((playbackRate*100).rounded())
        if percent % 100 == 0 { return "\(percent/100)×" }
        return String(format:percent % 10 == 0 ? "%.1f×":"%.2f×",playbackRate)
    }
    static let rates: [Double] = [0.5,0.75,1,1.25,1.5,1.75,2]
    mutating func cycleSpeed() {
        speed = Self.rates.first(where:{ $0 > playbackRate+0.001 }) ?? 0.5
    }
    func groupGain(_ channel: Int?, reference: Bool = false, independent:Bool = false) -> Double {
        guard let channel, (0...255).contains(channel) else { return 1 }
        if independent { return self[voiceChannel:channel] }
        // configMode.ks setVolCV groups samples at 9. The main Speak macro
        // uses 12 for dialogue, including during replay and translated playback.
        let volume = channel < (reference ? 9 : 12) ? femaleVolume : maleVolume
        return volume * self[voiceChannel:channel]
    }

    subscript(voiceChannel channel: Int) -> Double {
        get {
            if channel == 0 { return otherVolume }
            guard let gain = channelGains?[channel] else { return 1 }
            return gain.clamped(to:0...1)
        }
        set {
            guard (0...255).contains(channel), newValue.isFinite else { return }
            let gain = newValue.clamped(to:0...1)
            if channel == 0 { otherVolume = gain; return }
            if gain == 1 { channelGains?[channel] = nil; return }
            if channelGains == nil { channelGains = [:] }
            channelGains?[channel] = gain
        }
    }

    func gain(for speaker:String) -> Double {
        guard !speaker.isEmpty, let gain = actorGains?[speaker] else { return 1 }
        return gain.clamped(to:0 ... 1)
    }

    func effectiveVolume(_ speaker:String, channel:Int? = nil, reference:Bool = false,
                         independent:Bool = false) -> Double {
        volume.clamped(to:0 ... 1) * gain(for:speaker)
            * groupGain(channel,reference:reference,independent:independent)
    }

    mutating func setGain(_ gain:Double, speaker:String) {
        guard !speaker.isEmpty, gain.isFinite else { return }
        if gain >= 1 { actorGains?[speaker] = nil; return }
        if actorGains == nil { actorGains = [:] }
        actorGains?[speaker] = max(0,gain)
    }
    static func defaults(for mix: InitialMix?, features:ReaderFeatures = ReaderFeatures()) -> Preferences {
        var p = Preferences()
        if let style=features.messageStyle { p.opacity=style.opacity }
        if let mix, mix.valid {
            p.volume=mix.speech
            p.effectVolume=mix.effects
            p.musicVolume=mix.music
        }
        return p
    }
    var musicVolume: Double = 0.3
    var effectVolume: Double = 0.55
    var textSize: Double = 20
    var speed: Double = 1
    var opacity: Double = 128.0/255
    var haptics = true
    var swipes = true
    var doubleTapAuto = false
    var holdSkip = true
    var reducedMotion = false
    var skipUnread = false
    var useMarginText: Bool? = nil
    var marginText: Bool { useMarginText ?? true }
    var toggles: [Int: Bool] = [:]

    func initialFlags(_ settings: [ScriptSetting]?) -> [Int: Int] {
        var values: [Int: Int] = [:]
        for option in settings ?? [] {
            values[option.flag] = (toggles[option.flag] ?? option.enabled) ? 1 : 0
        }
        return values
    }

    func language(for speaker: String) -> VoiceLanguage {
        perSpeaker[speaker] ?? voice
    }

    func pitch(for speaker: String, language: VoiceLanguage) -> Double {
        pitchOffsets[language.rawValue + ":" + speaker, default: 0].clamped(to: -4 ... 4)
    }

    mutating func setPitch(_ value: Double, speaker: String, language: VoiceLanguage) {
        let key = language.rawValue + ":" + speaker
        let semitones = (value.clamped(to: -4 ... 4) * 10).rounded() / 10
        if semitones == 0 { pitchOffsets.removeValue(forKey: key) }
        else { pitchOffsets[key] = semitones }
    }

    /// Materialize optional defaults for an editable, self-documenting JSON file.
    func expanded(flags: [Int: Bool], features: ReaderFeatures = ReaderFeatures()) -> Preferences {
        var copy = configured(for:features)
        copy.face = font
        copy.useMarginText = marginText
        copy.stopOnTurn = stopOnTurn
        copy.hideDuringSpeech = hideDuringSpeech
        copy.singleClick = singleClick
        copy.bold = bold
        copy.highlightChoices = highlightChoices
        if features.messageStyle != nil { copy.highlightReadText=highlightReadText }
        copy.previewInserts = previewInserts
        copy.pinCommandBar = pinCommandBar
        copy.fullscreen = fullscreen
        copy.graphicEffect = graphicEffect
        copy.actorGains = actorGains ?? [:]
        copy.channelGains = channelGains ?? [:]
        copy.femaleVolume = femaleVolume
        copy.maleVolume = maleVolume
        copy.otherVolume = otherVolume
        if let level = textSpeed(for:features) { copy.selectTextSpeed(level) }
        else { copy.typeDelay = typeDelay }
        if features.messageStyle != nil { copy.thirdAutoWait = thirdAutoWait }
        else { copy.autoWait = autoWait }
        copy.insertWait = insertWait
        for name in ["marginFrame", "overlayFrame"] where gameValues?[name] == nil {
            copy[value: name, default: opacity, range: 0...1] = opacity
        }
        for name in ["marginBorder", "overlayBorder", "marginControls", "overlayControls"] where gameValues?[name] == nil {
            copy[value: name, default: 200.0/255, range: 0...1] = 200.0/255
        }
        let standard = ConfirmationKind.allCases.map { ($0.rawValue, copy.confirm($0)) }
        let quickKinds: [ConfirmationKind] = features.independentConfirmations == nil ? Self.quickKinds : [.save,.load]
        let quick = quickKinds.map { ($0.rawValue, copy.confirm($0,quick:true)) }
        copy.confirmations = Dictionary(uniqueKeysWithValues: standard)
        copy.quickConfirmations = Dictionary(uniqueKeysWithValues: quick)
        copy.decisions = Dictionary(uniqueKeysWithValues: (1...5).map { ("choice\($0)", choice("choice\($0)")) })
        copy.toggles = flags.mapValues { $0 }.merging(toggles) { _, rhs in rhs }
        return copy
    }

    func checkDocument(flags: [Int: Bool], features: ReaderFeatures = ReaderFeatures()) throws {
        let normal = 0.0...1.0
        var bounds: [String: ClosedRange<Double>] = [
            "female":normal, "male":normal, "others":normal,
            "textMS":0...100, "autoMS":500...8500, "insertMS":500...2000,
            "marginFrame":normal, "overlayFrame":normal, "marginBorder":normal, "overlayBorder":normal,
            "marginControls":normal, "overlayControls":normal
        ]
        if features.messageStyle != nil {
            bounds["autoMS"] = 0...8500
            bounds["textPreset"] = 1...10
        }
        if let level = gameValues?["textPreset"] {
            guard gameValues?["textMS"] == nil, level.rounded() == level else {
                throw ProfileDocuments.Issue.invalid
            }
        }
        let full = Preferences().expanded(flags: flags, features: features)
        let switches = Set((full.gameSwitches ?? [:]).keys)
        let confirms = Set(ConfirmationKind.allCases.map(\.rawValue))
        let names = Set((1...5).map { "choice\($0)" })
        guard validFontName, [musicVolume, effectVolume, volume].allSatisfy(normal.contains),
              normal.contains(opacity), (0.5...2).contains(speed), (16...32).contains(textSize),
              toggles.keys.allSatisfy({ flags[$0] != nil }),
              (gameSwitches ?? [:]).keys.allSatisfy(switches.contains),
              (confirmations ?? [:]).keys.allSatisfy(confirms.contains),
              (quickConfirmations ?? [:]).keys.allSatisfy({ key in Self.quickKinds.contains { $0.rawValue == key } }),
              features.independentConfirmations == nil || quickConfirmations?["overwrite"] == nil ||
                  quickConfirmations?["overwrite"] == quickConfirmations?["save"],
              (decisions ?? [:]).allSatisfy({ names.contains($0.key) && (-1...1).contains($0.value) }),
              (actorGains ?? [:]).values.allSatisfy(normal.contains),
              (channelGains ?? [:]).allSatisfy({ (1...255).contains($0.key) && normal.contains($0.value) }),
              (gameValues ?? [:]).allSatisfy({ bounds[$0.key]?.contains($0.value) == true }),
              pitchOffsets.allSatisfy({ ($0.key.hasPrefix("ja:") || $0.key.hasPrefix("zh:"))
                && (-4...4).contains($0.value) }) else { throw ProfileDocuments.Issue.invalid }
    }

    func seconds(for text: String, features: ReaderFeatures = ReaderFeatures()) -> TimeInterval {
        let rows = features.messageStyle == nil ? [text] : CaptionTiming.unwrappedRows(text)
        return CaptionTiming(rows:rows,preferences:self,features:features).duration
            + autoWait(for:features) / (1000 * playbackRate)
    }

    mutating func sanitize(hasJapanese: Bool) {
        if !validFontName { installedFont = nil }
        if !hasJapanese { subtitles = .zh }
        volume = volume.clamped(to: 0 ... 1)
        musicVolume = musicVolume.clamped(to: 0 ... 1)
        effectVolume = effectVolume.clamped(to: 0 ... 1)
        textSize = textSize.clamped(to: 16 ... 32)
        speed = speed.clamped(to: 0.5 ... 2)
        opacity = opacity.clamped(to: 0 ... 1)
    }
}

/// On each original speed control, moving right shortens the interval.
/// The stored unit remains milliseconds, including after profile edits.
struct IntervalControl {
    let bounds: ClosedRange<Double>
    func position(for ms: Double) -> Double {
        bounds.lowerBound + (bounds.upperBound - ms.clamped(to:bounds))
    }
    func milliseconds(at position: Double) -> Double {
        bounds.upperBound - floor(position.clamped(to:bounds) - bounds.lowerBound)
    }
}

/// The reader uses normalized slider positions. Quantize once in the stored
/// units, so the same source step survives Float conversion on every device.
struct GaugeScale {
    let bounds: ClosedRange<Double>
    let step: Double
    private var span: Double { bounds.upperBound - bounds.lowerBound }
    func fraction(_ value: Double) -> Float {
        guard value.isFinite, span > 0 else { return 0 }
        return Float((value.clamped(to:bounds) - bounds.lowerBound) / span)
    }
    func value(_ fraction: Float) -> Double {
        guard fraction.isFinite, fraction > 0, step > 0, span > 0 else { return bounds.lowerBound }
        guard fraction < 1 else { return bounds.upperBound }
        let ticks = Double(fraction) * span / step
        // The source truncates fractional ticks. An exact tick such as
        // 57/100 can fall slightly below itself on the native Float axis.
        let nearest = ticks.rounded()
        let tick = Float(nearest * step / span) == fraction ? nearest : ticks.rounded(.down)
        return (bounds.lowerBound + tick * step).clamped(to:bounds)
    }
    func tapped(at x: Double, start: Double, end: Double) -> Float? {
        guard x.isFinite, start.isFinite, end.isFinite, end>start else { return nil }
        return Float(((x-start)/(end-start)).clamped(to:0...1))
    }
}

struct GaugeArt: Equatable {
    let track: String
    let live: Bool
    var thumb: String { live ? "liveThumb" : (track == "trackBar" ? "trackKnob" : "gaugeThumb") }
    func endpoint(high: Bool) -> String { track + (high ? "Right" : "Left") }

    init?(_ id: String) {
        live = id.hasPrefix("live-opacity-")
        switch id {
        case "live-opacity-plate": track = "livePlate"
        case "live-opacity-border": track = "liveBorder"
        case "live-opacity-buttons": track = "liveControls"
        case "settings-music": track = "gaugeMusic"
        case "music-volume": track = "trackBar"
        case "settings-effects": track = "gaugeEffects"
        case "settings-voice": track = "gaugeVoice"
        case "text-interval": track = "gaugeText"
        case "auto-interval": track = "gaugeAuto"
        case "insert-interval": track = "gaugeInsert"
        default:
            let prefix = "reference-gain-"
            guard id.hasPrefix(prefix), let n = Int(id.dropFirst(prefix.count)), n >= 0,
                  id == prefix + String(n) else { return nil }
            track = "gaugeChannel\(n)"
        }
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
