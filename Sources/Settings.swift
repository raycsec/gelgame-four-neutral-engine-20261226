import SwiftUI
import CoreText
import UIKit

extension ThirdInterface.Visibility {
    func binding(_ flag:Binding<Bool>) -> Binding<Bool> {
        Binding(get:{ self.shown(flag.wrappedValue) },set:{ flag.wrappedValue=self.raw($0) })
    }
}

/// Discover local fonts off the main actor. Check glyphs on each face itself:
/// Core Text's automatic fallback would otherwise make Latin-only fonts look usable.
private actor InstalledDialogueFonts {
    struct Face: Identifiable, Sendable {
        let id: String
        let family: String
    }
    static let shared = InstalledDialogueFonts()
    private var cached: [Face]?

    func list(refresh: Bool = false) -> [Face] {
        if !refresh, let cached { return cached }
        let names = (CTFontManagerCopyAvailablePostScriptNames() as? [String]) ?? []
        let characters = Array("中文阅读对话时间，。".utf16)
        var faces: [String:Face] = [:]
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        for name in names.sorted() where !name.hasPrefix(".") {
            let font = CTFontCreateWithName(name as CFString, 18, nil)
            guard CTFontCopyPostScriptName(font) as String == name,
                  CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count) else { continue }
            let family = CTFontCopyFamilyName(font) as String
            // One regular face per family. The separate bold switch resolves
            // a matching heavy variant through the selected font descriptor.
            if faces[family] == nil || name.hasSuffix("-Regular") || name == family {
                faces[family] = Face(id:name, family:family)
            }
        }
        let result = faces.values.sorted { $0.family.localizedStandardCompare($1.family) == .orderedAscending }
        cached = result
        return result
    }
}

@MainActor
struct LocalFontMenu: View {
    var skin: ClassicSkin?
    @EnvironmentObject private var shelf: Shelf
    @State private var fonts: [InstalledDialogueFonts.Face] = []
    @State private var ready = false

    private var caption: String {
        guard ready else { return "检测本机字体…" }
        if let name = shelf.prefs.installedFont {
            if let face = fonts.first(where: { $0.id == name }) { return face.family }
            return UIFont(name:name, size:16)?.familyName ?? "沿用" + shelf.prefs.font.label
        }
        return fonts.isEmpty ? "未检测到中文字体" : "本机中文字体"
    }

    var open: (() -> Void)?

    var body: some View {
        Group {
            if let open {
                if let skin, skin.third {
                    Button(action:open) { pickerCaption }
                        .buttonStyle(ThirdButtonStyle(skin:skin,key:"settings_0205_0"))
                } else { Button(action:open) { pickerCaption }.buttonStyle(.plain) }
            } else {
                Menu {
                    if shelf.prefs.installedFont != nil {
                        Button("恢复" + shelf.prefs.font.label) { shelf.bind(\.installedFont).wrappedValue = nil }
                    }
                    ForEach(fonts) { face in
                        Button {
                            shelf.bind(\.installedFont).wrappedValue = face.id
                        } label: {
                            if shelf.prefs.installedFont == face.id {
                                Label(face.family, systemImage:"checkmark")
                            } else { Text(face.family) }
                        }.accessibilityIdentifier("local-font-" + face.id)
                    }
                    Button("重新检测本机字体") {
                        Task { await load(refresh:true) }
                    }
                } label: { pickerCaption }
            }
        }.disabled(!ready).accessibilityIdentifier("font-installed")
            .accessibilityValue(caption)
            .task { await load(refresh:false) }
    }

    private var pickerCaption: some View {
            HStack(spacing: 6) {
                Image(systemName:"textformat")
                Text(caption).lineLimit(1).minimumScaleFactor(0.7)
                    .font(shelf.prefs.installedFont.map { Font.custom($0,size:17) } ?? Antique.type(16))
                    .foregroundColor(skin?.contains("cfgFontBase") == true ? .black:Antique.ivory)
                    .frame(maxWidth:.infinity,minHeight:40,alignment:.leading)
                    .padding(.horizontal,4)
                    .background {
                        if let strip = skin?.image("cfgFontBase") {
                            Image(uiImage:strip).resizable().allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                Spacer(minLength:0)
                if let arrow = skin?.sprite("cfgFont",columns:4,state:ready ? 0:3) {
                    Image(uiImage:arrow).resizable().frame(width:40,height:40).accessibilityHidden(true)
                } else {
                    Image(systemName:"chevron.down")
                }
            }.frame(minHeight:44).foregroundColor(Antique.ivory)
                .contentShape(Rectangle())
    }

    private func load(refresh: Bool) async {
        ready = false
        let list = await InstalledDialogueFonts.shared.list(refresh:refresh)
        guard !Task.isCancelled else { return }
        fonts = list
        ready = true
    }
}

private struct FontListOffset: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// The list scrolls natively. The original scrollbar additionally permits a
/// one-row tap, direct scrubbing and VoiceOver adjustment on the same range.
@MainActor
struct InstalledFontPanel: View {
    @EnvironmentObject private var shelf: Shelf
    let skin: ClassicSkin
    let layout: StageLayout
    let close: () -> Void
    @State private var faces: [InstalledDialogueFonts.Face] = []
    @State private var first = 0
    @State private var revision = 0
    @State private var ready = false

    var body: some View {
        let metrics = FaceListMetrics(count:faces.count,availableHeight:layout.height-76)
        return ZStack {
            Color.black.opacity(0.66).contentShape(Rectangle()).onTapGesture(perform:close)
            VStack(spacing:4) {
                HStack(spacing:5) {
                    GoldScript(text:"本机中文字体",size:17,spacing:1)
                    Spacer(minLength:0)
                    Button("恢复内置") { select(nil) }
                        .disabled(shelf.prefs.installedFont == nil)
                        .accessibilityIdentifier("font-default")
                    Button("重新检测") { revision += 1 }
                        .disabled(!ready).accessibilityIdentifier("font-refresh")
                    Button("返回",action:close).accessibilityIdentifier("font-back")
                }.buttonStyle(FileButtonStyle(skin:skin))
                if !ready {
                    ProgressView().tint(Antique.ivory).frame(height:88)
                } else if faces.isEmpty {
                    Text("未检测到支持中文的本机字体").foregroundColor(Antique.ivory).frame(height:88)
                } else {
                    list(metrics)
                }
            }
            .padding(9).frame(width:min(584,layout.width-26))
            .background(StoneBackdrop(skin:skin)).modifier(Beveled(metallic:true))
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { close() }
        .task(id:revision) {
            ready = false
            let found = await InstalledDialogueFonts.shared.list(refresh:revision>0)
            guard !Task.isCancelled else { return }
            faces = found
            first = 0
            ready = true
        }
    }

    private func select(_ name:String?) {
        shelf.bind(\.installedFont).wrappedValue = name
        close()
    }

    private func list(_ metrics:FaceListMetrics) -> some View {
        ScrollViewReader { reader in
            HStack(spacing:4) {
                ScrollView(.vertical, showsIndicators:false) {
                    LazyVStack(spacing:0) {
                        ForEach(faces.indices,id: \.self) { index in
                            row(faces[index]).id(index)
                        }
                    }
                    .background {
                        GeometryReader { box in
                            Color.clear.preference(key:FontListOffset.self,
                                value:-box.frame(in:.named("installed-font-list")).minY)
                        }
                    }
                }
                .coordinateSpace(name:"installed-font-list")
                .onPreferenceChange(FontListOffset.self) { y in
                    guard y.isFinite else { return }
                    let start = metrics.clamp(Int((y/44).rounded()))
                    if first != start { first = start }
                }
                .accessibilityIdentifier("font-list")
                .onAppear {
                    if let selection = faces.firstIndex(where:{ $0.id == shelf.prefs.installedFont }) {
                        reader.scrollTo(selection,anchor:.center)
                    }
                }
                if metrics.firstLimit > 0 {
                    thumb(metrics) { row in
                        reader.scrollTo(metrics.clamp(row),anchor:.top)
                    }
                }
            }.frame(height:metrics.viewport)
        }
    }

    private func row(_ face:InstalledDialogueFonts.Face) -> some View {
        let selected = shelf.prefs.installedFont == face.id
        return Button { select(face.id) } label: {
            HStack(spacing:6) {
                Text(face.family).font(.custom(face.id,size:18))
                Spacer()
                Text("中文阅读").font(.custom(face.id,size:17))
                Image(systemName:"checkmark").opacity(selected ? 1:0)
            }
            .lineLimit(1).minimumScaleFactor(0.72)
            .foregroundColor(selected ? Antique.gilt:Antique.ivory)
            .padding(.horizontal,10).frame(height:44)
            .background(selected ? Antique.bronze.opacity(0.68):Color.black.opacity(0.32))
            .overlay(alignment:.bottom) { Antique.gilt.opacity(0.33).frame(height:1) }
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("local-font-"+face.id)
            .accessibilityAddTraits(selected ? .isSelected:[])
    }

    private func thumb(_ metrics:FaceListMetrics, jump:@escaping (Int)->Void) -> some View {
        ZStack(alignment:.top) {
            Color.black.opacity(0.4)
            if let thumb = skin.image("cfgFontThumb") ?? skin.image("slider") {
                Image(uiImage:thumb).resizable().frame(width:44,height:44)
                    .offset(y:metrics.offset(first))
            } else {
                Antique.gilt.frame(width:9,height:44).offset(y:metrics.offset(first))
            }
        }
        .frame(width:44,height:metrics.viewport)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance:0)
            .onChanged { value in
                if abs(value.translation.height) >= 3 { jump(metrics.first(at:value.location.y)) }
            }
            .onEnded { value in
                if abs(value.translation.height) < 3 {
                    jump(metrics.stepped(first,tap:value.location.y))
                } else { jump(metrics.first(at:value.location.y)) }
            })
        .accessibilityElement(children:.ignore)
        .accessibilityIdentifier("font-thumb")
        .accessibilityLabel("字体列表位置")
        .accessibilityValue("\(first+1) 至 \(first+metrics.capacity)，共 \(metrics.count) 项")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: jump(first+1)
            case .decrement: jump(first-1)
            @unknown default: break
            }
        }
    }
}

/// A settings visit is a separate undo boundary from the factory defaults.
enum SettingsRestore: String, Identifiable {
    case entry, defaults

    var id: String { rawValue }
    var title: String { self == .entry ? "还原本次改动？" : "恢复默认设定？" }
    var detail: String {
        self == .entry
            ? "所有设置将恢复到本次打开面板时的值。存档不受影响。"
            : "音量、角色音高、触控与字幕等将恢复默认值。存档不受影响。"
    }
    var action: String { self == .entry ? "还原" : "重置" }

    @MainActor func apply(to shelf: Shelf) {
        switch self {
        case .entry: shelf.revertSettings()
        case .defaults: shelf.resetPreferences()
        }
    }
}

/// Direct endpoints use the same binding as a drag. Trigger expensive previews
/// once at release, never for every intermediate step of the slider.
@MainActor
struct SettingSlider: View {
    let label: String
    let identifier: String
    @Binding var value: Double
    var bounds: ClosedRange<Double> = 0...1
    var step: Double = 0.01
    var endpoints: Endpoints = .none
    var commit: (() -> Void)?
    var skin: ClassicSkin?

    enum Endpoints { case none, volume, interval }

    private var position: Binding<Double> {
        guard endpoints == .interval else { return $value }
        let axis = IntervalControl(bounds:bounds)
        return Binding(get:{ axis.position(for:value) },set:{ value=axis.milliseconds(at:$0) })
    }

    var body: some View {
        HStack(spacing: 2) {
            if endpoints != .none { endpoint(high: false) }
            control.frame(minWidth: 62, minHeight: 44)
            if endpoints != .none { endpoint(high: true) }
        }
    }

    @ViewBuilder private var control: some View {
        if let skin, skin.third, let key=ThirdInterface.settingThumb(identifier),
           let thumb=skin.thirdFrame(key,state:0) {
            SourceSlider(label:label,identifier:identifier,position:position,
                         scale:GaugeScale(bounds:bounds,step:step),thumb:thumb,interval:false,commit:commit,
                         pressedThumb:skin.thirdFrame(key,state:1),focusedThumb:skin.thirdFrame(key,state:2))
                .frame(height:44)
                .background {
                    Capsule().fill(Antique.gilt.opacity(0.70)).frame(height:4)
                        .padding(.horizontal,8).allowsHitTesting(false)
                }
        } else if let skin, let part = GaugeArt(identifier),
           let track = part.live ? skin.crop(part.track,64,0,262,24) : skin.image(part.track),
           let thumb = skin.image(part.thumb) {
            // The part before x=64 contains a desktop label. The separate
            // localized heading remains legible at all supported widths.
            SourceSlider(label:label, identifier:identifier, position:position,
                         scale:GaugeScale(bounds:bounds,step:step), thumb:thumb,
                         interval:endpoints == .interval, commit:commit)
                .frame(height:part.track == "trackBar" ? 48 : 44)
                .background {
                    Image(uiImage:track).resizable().frame(height:part.live ? 24 : (part.track == "trackBar" ? 48 : 44))
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
        } else {
            Slider(value: position, in: bounds, step: step, onEditingChanged: { changing in
                if !changing { commit?() }
            })
            .accessibilityLabel(label)
            .accessibilityIdentifier(identifier)
        }
    }

    private func endpoint(high: Bool) -> some View {
        let maximum = endpoints == .interval ? !high : high
        let target = maximum ? bounds.upperBound : bounds.lowerBound
        let text = endpoints == .interval ? (high ? "最快" : "最慢") : (high ? "100%" : "0%")
        return Button {
            value = target
            commit?()
        } label: {
            Text(text).font(.system(size: 13, weight: .semibold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.8)
                .foregroundColor(Antique.ivory)
                .frame(width: 43, height: 32)
                .background(Antique.bronze.opacity(value == target ? 0.9 : 0.44))
                .modifier(Beveled(metallic: true, inset: value == target))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(GaugeEndStyle(skin:skin,key:GaugeArt(identifier)?.endpoint(high:high),
                                   localized:endpoints == .interval ? (high ? "快":"慢") : nil,
                                   selected:value == target))
        .accessibilityLabel(label + " " + text)
        .accessibilityIdentifier(identifier + (maximum ? "-max" : "-min"))
    }
}

@MainActor
private struct GaugeEndStyle: ButtonStyle {
    let skin: ClassicSkin?
    let key: String?
    let localized: String?
    let selected: Bool
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let column = configuration.isPressed ? 1 : (selected || hovered ? 2 : 0)
        return Group {
            if let skin, let key, let button = skin.sprite(key,columns:3,state:column) {
                ZStack {
                    if let localized, button.size == CGSize(width:40,height:48),
                       let top = skin.crop(key,column*40,0,40,6),
                       let center = skin.crop(key,column*40,5,40,2),
                       let bottom = skin.crop(key,column*40,42,40,6) {
                        // Keep the active source bevel and replace its desktop glyph.
                        VStack(spacing:0) {
                            Image(uiImage:top).resizable().frame(height:6)
                            Image(uiImage:center).resizable()
                            Image(uiImage:bottom).resizable().frame(height:6)
                        }.frame(width:38,height:44)
                        Text(localized).font(Antique.type(19)).bold()
                            .foregroundStyle(configuration.isPressed ? Color.red : Antique.ivory)
                            .shadow(color:.black,radius:0.7,x:1,y:1)
                    } else {
                        Image(uiImage:button).resizable().scaledToFit()
                    }
                }
                .frame(width:44,height:44).contentShape(Rectangle())
                .onHover { hovered = $0 }
            } else {
                configuration.label
            }
        }
    }
}

/// Retains native adjustable controls, keyboard focus and a full-height hit
/// area even for the original narrow thumb. The source groove sits behind it.
@MainActor
private struct SourceSlider: UIViewRepresentable {
    let label: String
    let identifier: String
    @Binding var position: Double
    let scale: GaugeScale
    let thumb: UIImage
    let interval: Bool
    let commit: (() -> Void)?
    var pressedThumb: UIImage?
    var focusedThumb: UIImage?

    func spokenValue(_ offset: Double) -> String {
        if interval {
            let ms = IntervalControl(bounds:scale.bounds).milliseconds(at:offset)
            return "\(Int(ms.rounded())) 毫秒"
        }
        if identifier.hasPrefix("live-opacity-") { return "\(Int((offset*255).rounded())) / 255" }
        return "\(Int((offset*100).rounded()))%"
    }

    final class Control: UISlider {
        var settings: SourceSlider?

        override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
            let track = trackRect(forBounds:bounds)
            let contact = touch.location(in:self)
            let thumb = thumbRect(forBounds:bounds,trackRect:track,value:value)
            if !thumb.contains(contact), let settings {
                let lower = thumbRect(forBounds:bounds,trackRect:track,value:minimumValue)
                let upper = thumbRect(forBounds:bounds,trackRect:track,value:maximumValue)
                if let x = settings.scale.tapped(at:Double(contact.x),start:Double(lower.midX),end:Double(upper.midX)) {
                    value = x
                }
            }
            guard super.beginTracking(touch,with:event) else {
                interrupted()
                return false
            }
            valueDidChange()
            return true
        }

        @objc func valueDidChange() {
            guard let settings else { return }
            let snapped = settings.scale.value(value)
            if settings.position != snapped { settings.position = snapped }
            accessibilityValue = settings.spokenValue(snapped)
        }

        @objc func released() {
            guard let settings else { return }
            valueDidChange()
            value = settings.scale.fraction(settings.scale.value(value))
            settings.commit?()
        }

        // An interrupted drag keeps the last live value. Never start an
        // audition when a panel is dismissed or scrolling takes the touch.
        @objc func interrupted() {
            guard let settings else { return }
            value = settings.scale.fraction(settings.position)
            accessibilityValue = settings.spokenValue(settings.position)
        }

        private func adjust(_ direction: Double) {
            guard let settings else { return }
            value = settings.scale.fraction(settings.position + direction * settings.scale.step)
            released()
        }

        override func accessibilityIncrement() { adjust(1) }
        override func accessibilityDecrement() { adjust(-1) }
    }

    func makeUIView(context: Context) -> Control {
        let slider = Control(frame:.zero)
        slider.semanticContentAttribute = .forceLeftToRight
        slider.minimumTrackTintColor = .clear
        slider.maximumTrackTintColor = .clear
        slider.setContentHuggingPriority(.defaultLow, for:.horizontal)
        slider.setContentCompressionResistancePriority(.defaultLow, for:.horizontal)
        slider.addTarget(slider,action:#selector(Control.valueDidChange),for:.valueChanged)
        slider.addTarget(slider,action:#selector(Control.released),for:[.touchUpInside,.touchUpOutside])
        slider.addTarget(slider,action:#selector(Control.interrupted),for:.touchCancel)
        return slider
    }

    func updateUIView(_ slider: Control, context: Context) {
        if slider.settings?.thumb !== thumb || slider.settings?.pressedThumb !== pressedThumb ||
           slider.settings?.focusedThumb !== focusedThumb {
            let texture = thumb.withRenderingMode(.alwaysOriginal)
            slider.setThumbImage(texture,for:.normal)
            slider.setThumbImage(pressedThumb?.withRenderingMode(.alwaysOriginal) ?? texture,for:.highlighted)
            slider.setThumbImage(focusedThumb?.withRenderingMode(.alwaysOriginal),for:.focused)
        }
        slider.settings = self
        slider.accessibilityIdentifier = identifier
        slider.accessibilityLabel = label
        if !slider.isTracking { slider.interrupted() }
    }

    static func dismantleUIView(_ slider: Control, coordinator: ()) {
        slider.settings = nil
    }
}

@MainActor
extension Shelf {
    func voiceLabel(_ identity: String) -> String {
        if let label = index?.referenceClips[identity]?.progressLabel {
            return label.text(in:controlFlags)
        }
        return index?.voiceLabel(identity, in: prefs.subtitles) ?? identity
    }

    func matchesVoiceLabel(_ identity: String, query: String) -> Bool {
        if query.isEmpty || voiceLabel(identity).localizedCaseInsensitiveContains(query) { return true }
        // Do not let the stable key reveal a locked name through search.
        return index?.referenceClips[identity]?.progressLabel == nil &&
            identity.localizedCaseInsensitiveContains(query)
    }

    var canPreviewReference: Bool { panel == .settings || panel == .speakers }

    /// A zeroed bus should stop the prior audition without reporting a missing file.
    func previewChannel(_ clip: ListeningClip) {
        guard canPreviewReference, let channel = clip.sampleChannel else { return }
        let actor = channel == 0 ? "" : clip.title
        guard prefs.effectiveVolume(actor,channel:channel,reference:true,
                                    independent:index?.story.theme?.mix?.independentChannels == true)>0
        else { stopAudition(); return }
        previewReference(clip)
    }

    /// Explicit language controls never audition another language. Channel zero
    /// is available only on the shared group control, not through a name lookup.
    func previewAdjustment(for actor: String, language: VoiceLanguage? = nil) {
        guard canPreviewReference || panel == .menu else { return }
        if canPreviewReference, language != .zh, let clip = index?.referenceClips[actor] {
            previewReference(clip)
            return
        }
        guard let sample = previewLine(for: actor) else { return }
        if let language, paths?.clips(sample.voice, preferred: language).first?.language != language { return }
        play(sample, preferred: language)
    }
}

@MainActor
struct PreferencesPanel: View {
    @EnvironmentObject private var shelf: Shelf
    @State private var restore: SettingsRestore?

    var body: some View {
        Form {
            reading
            sound
            controls
            if shelf.independentConfirmations {
                Section("存读档确认") {
                    Toggle("写入新存档", isOn:shelf.confirmBinding(.save))
                    Toggle("读取存档", isOn:shelf.confirmBinding(.load))
                    Toggle("覆盖存档", isOn:shelf.confirmBinding(.overwrite))
                    Toggle("删除存档", isOn:shelf.confirmBinding(.delete))
                    Toggle("快速存档和覆盖", isOn:shelf.confirmBinding(.save,quick:true))
                    Toggle("快速读档", isOn:shelf.confirmBinding(.load,quick:true))
                }.listRowBackground(Steel.panel)
            }
            if let switches = shelf.index?.story.toggles, !switches.isEmpty {
                Section {
                    ForEach(switches) { option in
                        let raw=shelf.flagBinding(option)
                        if shelf.index?.story.theme?.thirdInterface==true,
                           let display=ThirdInterface.Visibility(option.flag) {
                            Toggle(display.title,isOn:display.binding(raw))
                        } else {
                            Toggle(option.label,isOn:raw)
                        }
                    }
                } header: { Text("剧情设置") }
                footer: { Text("从头开始或从目录进入章节时生效。读取存档会恢复存档中的设置。") }
                .listRowBackground(Steel.panel)
            }
            if shelf.panel == .settings {
                Section {
                    Button("还原本次改动") { restore = .entry }
                        .disabled(!shelf.canRevertSettings)
                    Button("恢复默认设定") { restore = .defaults }
                }.listRowBackground(Steel.panel)
            }
        }
        .scrollContentBackground(.hidden).background(Steel.ink)
        .alert(item: $restore) { pending in
            Alert(title: Text(pending.title), message: Text(pending.detail),
                  primaryButton: .default(Text(pending.action)) { pending.apply(to: shelf) },
                  secondaryButton: .cancel(Text("取消")))
        }
    }

    @ViewBuilder
    private var reading: some View {
        Section {
            if shelf.index?.hasJapanese == true {
                Picker("字幕语言", selection: shelf.bind(\.subtitles)) {
                    ForEach(SubtitleLanguage.allCases) { language in
                        Text(language.label).tag(language)
                    }
                }.pickerStyle(.segmented).accessibilityIdentifier("language-selector")
                if let index = shelf.index, index.sourceCount < index.positions.count {
                    Text("日文文本覆盖 \(index.sourceCount) / \(index.positions.count) 句。其余台词显示中文。")
                        .font(.footnote).foregroundColor(Steel.silver)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                LabeledContent("字幕语言", value: "简体中文")
            }
            Picker("内置字体", selection:shelf.bind(\.font)) {
                ForEach(DialogueFont.allCases) { Text($0.label).tag($0) }
            }
            LocalFontMenu()
            Toggle("加粗字体", isOn:shelf.bind(\.bold))
            VStack(alignment: .leading, spacing: 10) {
                Text("阅读字号  \(Int(shelf.prefs.textSize)) pt").font(.callout)
                Slider(value: shelf.bind(\.textSize), in: 16 ... 32, step: 1)
                    .accessibilityLabel("阅读字号")
                Text("月光穿过林间，落在铠甲上。")
                    .font(Font(shelf.prefs.dialogueTypeface(shelf.prefs.textSize)))
                    .foregroundColor(Steel.ivory)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Steel.ink.opacity(shelf.prefs.opacity), in: RoundedRectangle(cornerRadius: 8))
            }.padding(.vertical, 6)
            percent("横屏对话框不透明度", \.opacity, range: 0 ... 1)
            VStack(alignment: .leading, spacing: 5) {
                Text("语音与自动播放倍速  " + shelf.prefs.rateLabel)
                Slider(value: shelf.bind(\.speed), in: 0.5 ... 2.0, step: 0.05)
                    .accessibilityLabel("语音与自动播放倍速")
            }.font(.callout).padding(.vertical, 4)
        } header: { Text("文字与阅读") }
        footer: { Text("自动阅读会等当前语音结束，并在需要选择时暂停。") }
        .listRowBackground(Steel.panel)
    }

    @ViewBuilder
    private var sound: some View {
        Section {
            Picker("默认配音", selection: shelf.bind(\.voice)) {
                ForEach(VoiceLanguage.allCases) { language in Text(language.label).tag(language) }
            }
            if let index = shelf.index, !index.speechKeys.isEmpty {
                LabeledContent("本机中文配音", value: "\(index.chineseClips.count) / \(index.speechKeys.count) 句")
                    .font(.footnote).foregroundColor(Steel.silver)
            }
            if shelf.index?.speakers.isEmpty == false {
                NavigationLink {
                    SpeakerPanel().navigationTitle("角色配音")
                } label: {
                    Label("角色语言与音调", systemImage: "waveform")
                }
            }
            percent("配音", \.volume)
            percent("背景音乐", \.musicVolume)
            percent("音效", \.effectVolume)
            if let clips = shelf.index?.channelSamples, !clips.isEmpty {
                DisclosureGroup("原版声道") {
                    if shelf.index?.story.theme?.mix?.independentChannels != true {
                        percent("女声音量", \.femaleVolume)
                        percent("男声音量", \.maleVolume)
                    }
                    ForEach(clips) { clip in
                        if let channel = clip.sampleChannel { channelRow(clip, channel:channel) }
                    }
                    Text("同一声道的角色会一起调整。角色音量可在角色调音中独立设置。")
                        .font(.footnote).foregroundColor(Steel.silver)
                }
            }
        } header: { Text("声音") }
        footer: { Text("中文语音包含 AI 试配。优先使用导入录音，中文未就绪时播放日语原声，并使用该角色的日语音调。") }
        .listRowBackground(Steel.panel)
    }

    private func channelRow(_ clip: ListeningClip, channel: Int) -> some View {
        let title = channel == 0 ? clip.title : shelf.voiceLabel(clip.title)
        let gain = shelf.bind(\.[voiceChannel: channel])
        return VStack(alignment:.leading, spacing:4) {
            HStack {
                Text(title).lineLimit(2)
                Spacer(minLength:4)
                Text("\(Int((gain.wrappedValue * 100).rounded()))%")
                    .monospacedDigit().foregroundColor(Steel.silver)
                Button("试听") { shelf.previewReference(clip) }
                    .buttonStyle(.borderless).frame(minWidth:44,minHeight:44)
                    .accessibilityLabel("试听" + title)
                    .accessibilityIdentifier("form-reference-play-\(channel)")
            }
            SettingSlider(label:title,identifier:"form-reference-gain-\(channel)",value:gain,
                          endpoints:.volume,commit:{ shelf.previewChannel(clip) })
        }.font(.callout).padding(.vertical,4)
    }

    @ViewBuilder
    private var controls: some View {
        Section {
            Toggle("上滑查阅历史，下滑隐藏文字", isOn: shelf.bind(\.swipes))
            Toggle("双击画面切换自动阅读", isOn: shelf.bind(\.doubleTapAuto))
            Toggle("长按画面快进", isOn: shelf.bind(\.holdSkip))
            if shelf.readerFeatures.messageStyle != nil {
                Toggle("已读台词变色", isOn:shelf.bind(\.highlightReadText))
            }
            if shelf.index?.hasLocalizedChoices == true {
                Toggle("已选分支变色", isOn:shelf.bind(\.highlightChoices))
            }
            if shelf.readerFeatures.forceSkipUnread == true {
                Toggle("按钮快进可跳过未读", isOn:shelf.bind(\.skipUnread))
                Text(shelf.prefs.holdSkip ? "按住 Control 或长按画面可跳过未读，松开即停。" :
                      "按住 Control 可跳过未读，松开即停。").font(.footnote)
            } else if shelf.prefs.holdSkip {
                Toggle("允许跳过未读台词", isOn: shelf.bind(\.skipUnread))
            }
            if shelf.readerFeatures.resumeAfterChoice != nil {
                Toggle("选择后继续自动", isOn:shelf.readerBinding(.resumeAutomatic))
                Toggle("选择后继续快进", isOn:shelf.readerBinding(.resumeSkip))
            }
            if shelf.readerFeatures.countdown {
                Toggle("倒数提示", isOn:shelf.readerBinding(.countdown))
                    .accessibilityIdentifier("countdown")
            }
            if shelf.readerFeatures.fades != nil {
                Toggle("画面淡入淡出", isOn:shelf.readerBinding(.fades))
            }
            if shelf.readerFeatures.animations != nil {
                Toggle("播放动画（下一段生效）", isOn:shelf.readerBinding(.animations))
            }
            Toggle("轻触反馈", isOn: shelf.bind(\.haptics))
            Toggle("减少动态效果", isOn: shelf.bind(\.reducedMotion))
        } header: { Text("操作") }
        footer: { Text("单击画面或文字继续阅读。隐藏文字后可以双指缩放和拖动画面，轻点恢复。外接键盘支持空格前进、A 自动、H 历史、R 重听。") }
        .listRowBackground(Steel.panel)
    }

    private func percent(_ label: String, _ key: WritableKeyPath<Preferences, Double>,
                         range: ClosedRange<Double> = 0 ... 1) -> some View {
        let binding = shelf.bind(key)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                Spacer()
                Text("\(Int((binding.wrappedValue * 100).rounded()))%")
                    .monospacedDigit().foregroundColor(Steel.silver)
            }
            SettingSlider(label: label, identifier: "form-" + label, value: binding,
                          bounds: range, endpoints: range.lowerBound == 0 ? .volume : .none)
        }
        .font(.callout).padding(.vertical, 4)
    }
}

@MainActor
struct SpeakerPanel: View {
    @EnvironmentObject private var shelf: Shelf
    @State private var query = ""

    private var names: [String] {
        let current = shelf.line?.audioIdentity
        var speakers = shelf.index?.speakers ?? []
        if let current, let pos = speakers.firstIndex(of: current) {
            speakers.remove(at: pos)
            speakers.insert(current, at: 0)
        }
        return speakers.filter { shelf.matchesVoiceLabel($0, query:query) }
    }

    var body: some View {
        List {
            Section {
                Picker("默认配音", selection: shelf.bind(\.voice)) {
                    ForEach(VoiceLanguage.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
            } footer: {
                Text("选择角色，独立调整中、日语配音的音高。没有中文配音的台词会自动回退日语。")
            }.listRowBackground(Steel.panel)
            Section {
                ForEach(names, id: \.self) { speaker in
                    NavigationLink {
                        VoiceInspector(speaker: speaker).navigationTitle(shelf.voiceLabel(speaker))
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: shelf.line?.audioIdentity == speaker ? "waveform" : "person")
                                .foregroundColor(Steel.gold).frame(width: 24)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(shelf.voiceLabel(speaker)).font(.headline)
                                if shelf.index?.chineseSamples[speaker] != nil {
                                    Text("可试听中文").font(.caption).foregroundColor(Steel.gold)
                                }
                                let zh = shelf.prefs.pitch(for: speaker, language: .zh)
                                let ja = shelf.prefs.pitch(for: speaker, language: .ja)
                                if zh != 0 || ja != 0 {
                                    Text(String(format: "中 %+.1f   日 %+.1f", zh, ja))
                                        .font(.caption.monospacedDigit()).foregroundColor(Steel.silver)
                                }
                            }
                            Spacer(minLength: 4)
                            Text(shelf.prefs.perSpeaker[speaker]?.label ?? "跟随默认")
                                .font(.footnote).foregroundColor(Steel.silver)
                        }.frame(minHeight: 44)
                    }
                }
            }.listRowBackground(Steel.panel)
        }
        .scrollContentBackground(.hidden).background(Steel.ink)
        .searchable(text: $query, prompt: "查找角色")
    }
}

@MainActor
private struct VoiceInspector: View {
    @EnvironmentObject private var shelf: Shelf
    let speaker: String

    var body: some View {
        let sample = shelf.previewLine(for: speaker)
        return ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                Eyebrow(text: "角色配音")
                Picker("角色配音", selection: shelf.speakerBinding(speaker)) {
                    Text("跟随默认").tag(VoiceLanguage?.none)
                    ForEach(VoiceLanguage.allCases) { language in
                        Text(language.label).tag(Optional(language))
                    }
                }.pickerStyle(.segmented)
                SettingSlider(label: "角色音量", identifier: "inspector-gain", value: shelf.gainBinding(speaker),
                              endpoints: .volume, commit: { shelf.previewAdjustment(for: speaker) })
                if shelf.canPreviewReference, let clip = shelf.index?.referenceClips[speaker] {
                    ValueButton(title: "原版样音", icon: "speaker.wave.2") { shelf.previewReference(clip) }
                }
                if let sample {
                    VStack(alignment: .leading, spacing: 8) {
                        Eyebrow(text: "试听台词")
                        Text(sample.zh).font(.system(size: 17, design: .serif))
                            .foregroundColor(Steel.ivory).lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                        if shelf.spokenID == sample.id, let note = shelf.playbackNote {
                            Text(note).font(.footnote).foregroundColor(Steel.scarlet)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(15)
                    .modifier(PanelSurface())
                }
                tuning(.zh, sample: sample)
                tuning(.ja, sample: sample)
                Text("调整范围为 −4 到 +4 半音，步进 0.1 半音。语速保持不变。设置仅影响所选角色和语言，下一次播放时生效。")
                    .font(.footnote).foregroundColor(Steel.silver)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
        }
        .background(Steel.ink)
    }

    private func tuning(_ language: VoiceLanguage, sample: Dialogue?) -> some View {
        let setting = shelf.pitchBinding(speaker, language: language)
        let clips = shelf.paths?.clips(sample?.voice, preferred: language) ?? []
        let exact = clips.first?.language == language
        let preview = { shelf.previewAdjustment(for: speaker, language: language) }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(language.label).font(.headline).foregroundColor(Steel.ivory)
                Spacer()
                Text(String(format: "%+.1f 半音", setting.wrappedValue))
                    .font(.callout.monospacedDigit()).foregroundColor(Steel.gold)
                ToolButton(icon: "arrow.counterclockwise", label: "重置\(language.label)音高") {
                    setting.wrappedValue = 0
                    preview()
                }
            }
            HStack(spacing: 0) {
                ToolButton(icon: "minus", label: "降低 0.1 半音") {
                    setting.wrappedValue -= 0.1
                    preview()
                }
                SettingSlider(label: "\(language.label)音高", identifier: "inspector-pitch-" + language.rawValue,
                              value: setting, bounds: -4...4, step: 0.1,
                              commit: preview)
                ToolButton(icon: "plus", label: "升高 0.1 半音") {
                    setting.wrappedValue += 0.1
                    preview()
                }
            }
            if let sample, exact {
                HStack(spacing: 8) {
                    ValueButton(title: "A 原调", icon: "play.fill") {
                        shelf.play(sample, preferred: language, originalPitch: true)
                    }
                    ValueButton(title: "B 调整后", icon: "waveform", primary: true) {
                        shelf.play(sample, preferred: language)
                    }
                }
            } else {
                Text("这句还没有\(language.label)，可先保存音调设置。")
                    .font(.footnote).foregroundColor(Steel.silver)
            }
        }
        .padding(15).modifier(PanelSurface())
    }
}
