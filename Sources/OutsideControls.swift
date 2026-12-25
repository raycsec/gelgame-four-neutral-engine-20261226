import SwiftUI

private extension ReaderMargins.Action {
    var thirdSlot: String {
        switch self {
        case .save: return "dock_save"
        case .load: return "dock_load"
        case .auto: return "dock_auto"
        case .history: return "dock_back"
        case .dialogue: return "readerWindow"
        default: return ""
        }
    }
    var caption: String {
        ["存档", "读档", "隐藏", "存图", "自动", "回看", "菜单", "下页", "隐字", "上页", "倍速"][rawValue]
    }
    var key: String {
        ["dock_save", "dock_load", "dock_cut", "dock_picture",
         "dock_auto", "dock_back", "blue", "dock_jump", "dock_cut", "dock_back", "dock_auto"][rawValue]
    }
    var identifier: String {
        ["classic-save", "classic-load", "hide", "export-png",
         "automatic", "history", "reader-menu", "next-line", "toggle-dialogue", "previous-line", "playback-rate"][rawValue]
    }
}

struct Chamfer: Shape {
    func path(in r: CGRect) -> Path {
        let d = min(4, min(r.width, r.height) / 6)
        var p = Path()
        p.addLines([
            CGPoint(x:r.minX+d, y:r.minY), CGPoint(x:r.maxX-d, y:r.minY),
            CGPoint(x:r.maxX, y:r.minY+d), CGPoint(x:r.maxX, y:r.maxY-d),
            CGPoint(x:r.maxX-d, y:r.maxY), CGPoint(x:r.minX+d, y:r.maxY),
            CGPoint(x:r.minX, y:r.maxY-d), CGPoint(x:r.minX, y:r.minY+d)])
        p.closeSubpath()
        return p
    }
}

struct BorderKeyStyle: ButtonStyle {
    let skin: ClassicSkin
    let key: String
    let size: CGSize
    let active: Bool
    let gold: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        if skin.third {
            ThirdControlLabel(skin:skin,key:key,pressed:configuration.isPressed,active:active || gold,
                              height:size.height,point:size.width < 69 ? 15:17,label:configuration.label)
                .frame(width:size.width,height:size.height)
        } else { classic(configuration) }
    }
    private func classic(_ configuration: Configuration) -> some View {
        let down = configuration.isPressed
        let lit = active || down || gold
        let state = ControlFrame.column(columns:4,enabled:enabled,selected:false,
                                        pressed:down,hover:active || hovered)
        return configuration.label
            .font(Antique.type(size.width < 58 ? 15 : size.width < 82 ? 16 : size.width < 110 ? 18 : 21))
            .lineLimit(1).minimumScaleFactor(0.78)
            .foregroundColor(lit ? Antique.ivory : Color(red: 0.055, green: 0.08, blue: 0.15))
            .shadow(color: lit ? .black : .white.opacity(0.85), radius: 0.4, x: 0.6, y: 1)
            .frame(width: size.width - 2, height: size.height - 6)
            .background {
                if gold {
                    BrassBackdrop(skin: skin)
                } else if let sheet = skin.image(key)?.cgImage {
                    let w = sheet.width / 4
                    let tip = max(3, w / 8)
                    HStack(spacing: 0) {
                        if let l = skin.crop(key, state * w, 0, tip, sheet.height) {
                            Image(uiImage: l).resizable()
                        }
                        if let r = skin.crop(key, (state+1)*w-tip, 0, tip, sheet.height) {
                            Image(uiImage: r).resizable()
                        }
                    }
                } else {
                    lit ? Antique.indigo : Color(red: 0.54, green: 0.64, blue: 0.77)
                }
            }
            .modifier(Beveled(metallic: gold, inset: down))
            .clipShape(Chamfer())
            .overlay(Chamfer().stroke(Antique.gilt.opacity(0.7), lineWidth: 0.8))
            .shadow(color: .black.opacity(0.7), radius: 2, y: 1)
            .opacity(enabled ? 1 : 0.58)
            .brightness(down ? 0.18 : 0)
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

/// Keep the entire nameplate tappable. Only the texture changes while
/// speaking or pressed, without altering the text or the reserved space.
private struct ThirdNameStyle: ButtonStyle {
    let skin:ClassicSkin
    let replay:Bool
    let sounding:Bool
    let opacity:Double
    @State private var hover=false
    func makeBody(configuration:Configuration) -> some View {
        let key=replay ? "dock_voice":"dock_back"
        let state=ControlFrame.column(columns:3,enabled:true,selected:sounding,
                                      pressed:configuration.isPressed,hover:hover)
        return configuration.label
            .background {
                ZStack {
                    Antique.deep
                    if skin.thirdFrame(key,state:state) != nil {
                        SourceBezel(skin:skin,key:key,columns:3,column:state)
                        Color.black.opacity(configuration.isPressed ? 0.20:0.46)
                    }
                }.opacity(opacity).clipShape(Chamfer()).allowsHitTesting(false)
            }
            .brightness(configuration.isPressed ? 0.12:0)
            .onHover { hover=$0 }
    }
}

struct OriginalTrim: View {
    let skin: ClassicSkin
    let margins: ReaderMargins
    var body: some View {
        ZStack {
            Antique.night
            if let image = skin.stone {
                Image(uiImage: image).resizable(resizingMode: .tile)
            }
            LinearGradient(colors: [.black.opacity(0.6), .clear, .black.opacity(0.6)],
                           startPoint: .leading, endPoint: .trailing)
            Rectangle().stroke(Antique.bronze, lineWidth: 3.5)
                .frame(width: margins.scene.width + 3.5, height: margins.scene.height + 3.5)
                .overlay(Rectangle().stroke(Antique.gilt, lineWidth: 0.9))
                .position(x: margins.scene.midX, y: margins.scene.midY)
            let bars = margins.trimRects
            ForEach(bars.indices, id: \.self) { i in
                let bar = bars[i]
                ZStack {
                    LinearGradient(colors:[.clear,Antique.gilt,.clear], startPoint:.top,endPoint:.bottom)
                        .frame(width:1, height:bar.height)
                    ForEach(-1...1, id: \.self) { mark in
                        Rectangle().fill(mark == 0 ? Antique.night : Antique.bronze)
                            .overlay(Rectangle().stroke(Antique.gilt,lineWidth:1))
                            .frame(width:mark == 0 ? 10 : 5, height:mark == 0 ? 10 : 5)
                            .rotationEffect(.degrees(45)).offset(y:CGFloat(mark) * bar.height * 0.31)
                    }
                }
                .position(x:bar.midX, y:bar.midY)
            }
        }
        .frame(width: margins.base.screen.width, height: margins.base.screen.height)
        .clipped().allowsHitTesting(false).accessibilityHidden(true)
    }
}

@MainActor
struct OutsideControls: View {
    @EnvironmentObject private var shelf: Shelf
    let skin: ClassicSkin
    let margins: ReaderMargins
    @State private var expanded = false
    private var compact:Bool { !shelf.prefs.pinCommandBar && !expanded }

    var body: some View {
        ZStack {
            if shelf.hidden {
                let hits=margins.interactiveGutter
                ForEach(hits.indices, id: \.self) { i in
                    let square = hits[i]
                    Color.clear.frame(width: square.width, height: square.height)
                        .contentShape(Rectangle())
                        .gesture(LongPressGesture(minimumDuration: 0.5).exclusively(before: TapGesture())
                            .onEnded { value in
                                switch value {
                                case .first: shelf.exportOriginal()
                                case .second: shelf.toggleHidden()
                                }
                            })
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("显示控制栏，长按存图")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { shelf.toggleHidden() }
                        .accessibilityAction(named: "保存原图") { shelf.exportOriginal() }
                        .position(x: square.midX, y: square.midY)
                }
            } else {
                ForEach(ReaderMargins.Action.allCases) { id in
                    if let square = margins.commands[id] {
                        if shelf.prefs.controlsConcealed {
                            if id == .menu {
                                Button("调节") { shelf.show(.appearance) }
                                    .buttonStyle(BorderKeyStyle(skin:skin,key:"blue",size:square.size,
                                                                active:false,gold:true))
                                    .accessibilityIdentifier("restore-controls")
                                    .accessibilityLabel("调节界面不透明度")
                                    .position(x:square.midX,y:square.midY)
                            }
                        } else if compact && id == .menu {
                            menuHandle(square,opening:false)
                        } else if !compact && id == .menu {
                            menuHandle(square,opening:true)
                        } else if !compact || id == .turn || id == .previous || (id == .auto && shelf.pace != .manual) {
                            if id == .save, let key = shelf.sceneReturnKey {
                                SceneReturnButton()
                                    .buttonStyle(BorderKeyStyle(skin:skin,key:key,size:square.size,
                                                                active:false,gold:false))
                                    .opacity(shelf.prefs.buttonsOpacity)
                                    .position(x:square.midX,y:square.midY)
                            } else {
                                edgeButton(id,square)
                            }
                        }
                    }
                }
                if let location = margins.location, let place = shelf.line?.place?.clean {
                    locationTag(place, square:location)
                }
                if !shelf.textConcealed, let speaker = margins.speaker {
                    nameplate(speaker)
                }
                if let text = margins.text, !shelf.textConcealed {
                    TextPlate(size: text.size, vertical: margins.sideText, compact: margins.sideText,
                              identifier: margins.commands[.history] == nil ? "history" : "subtitle-text",
                              alignTop:true, swipeRegion:SwipeRegion(text,in:margins.base.screen))
                        .background {
                            ZStack {
                                if skin.third { ThirdDialoguePlate(skin:skin,opacity:shelf.prefs.frameOpacity) }
                                else { Antique.night.opacity(shelf.prefs.frameOpacity * 0.56) }
                                OriginalTextBorder(skin:skin,opacity:shelf.prefs.borderOpacity)
                            }
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                        .position(x: text.midX, y: text.midY)
                } else if let text = margins.text, shelf.dialogueHidden {
                    Button("显字") { shelf.toggleDialogue() }
                        .buttonStyle(BorderKeyStyle(skin:skin, key:skin.third ? "readerWindow":"dock_cut",
                            size: CGSize(width:min(118,text.width), height:min(text.height,62)),
                            active:true, gold:true))
                        .accessibilityIdentifier("restore-dialogue")
                        .position(x:text.midX, y:text.midY)
                }
            }
        }
        .frame(width: margins.base.screen.width, height: margins.base.screen.height)
        .onChange(of:shelf.page) { _ in expanded=false }
        .task(id:expanded) {
            guard expanded else { return }
            do { try await Task.sleep(nanoseconds:6_000_000_000) } catch { return }
            if !Task.isCancelled { expanded=false }
        }
    }

    private func menuHandle(_ rect: CGRect, opening: Bool) -> some View {
        Button(opening ? "菜单" : "展开") {
            if opening { shelf.show(.menu) }
            else { expanded = true }
        }
        .buttonStyle(EdgeCommandStyle(skin:skin,edge:.expand,pinned:shelf.prefs.pinCommandBar,
                                      height:rect.height,point:rect.width < 58 ? 15:17))
        .frame(width:rect.width,height:rect.height)
        .opacity(opening ? shelf.prefs.buttonsOpacity : 1)
        .accessibilityIdentifier(opening ? "reader-menu":"expand-dock")
        .position(x:rect.midX,y:rect.midY)
    }

    private func locationTag(_ place: String, square: CGRect) -> some View {
        Group {
            if margins.sideText && square.height > square.width {
                let text = place.replacingOccurrences(of: " · ", with: " ")
                Text(text.map(String.init).joined(separator:"\n"))
                    .font(Antique.type(13)).lineSpacing(0)
                    .multilineTextAlignment(.center).minimumScaleFactor(0.61)
                    .foregroundColor(Antique.gilt)
            } else if margins.sideText {
                Text(place.replacingOccurrences(of:" · ",with:" "))
                    .font(Antique.type(13)).lineLimit(1).minimumScaleFactor(0.66)
                    .foregroundColor(Antique.gilt)
            } else {
                GoldScript(text:place, size:19, spacing:2)
            }
        }
        .frame(width:square.width, height:square.height)
        .accessibilityLabel(place).allowsHitTesting(false)
        .position(x:square.midX, y:square.midY)
    }

    @ViewBuilder private func nameplate(_ rect: CGRect) -> some View {
        let name = shelf.line?.speaker(in: shelf.prefs.subtitles) ?? ""
        let cue = shelf.replayCue
        let available = cue != nil
        let prior = available && cue?.id != shelf.line?.id
        let replayName = cue?.speaker(in:shelf.prefs.subtitles).clean ?? "旁白"
        let replayLabel = prior ? "重播最近配音，" + replayName : "重播配音"
        let side = margins.sideText
        let tab=Button {
            if available { shelf.replay() } else { shelf.show(.history) }
        } label: {
            VStack(spacing: 1) {
                Text(name.clean ?? "旁白")
                    .font(Antique.type(side ? 15 : 20))
                    .multilineTextAlignment(.center)
                    .lineLimit(side ? 2 : 1).minimumScaleFactor(0.68)
                if available {
                    HStack(spacing: 4) {
                        Image(systemName: "play.fill").font(.system(size: side ? 12 : 15))
                        Text(prior ? "最近配音" : "重播").font(Antique.type(side ? 15 : 18))
                            .lineLimit(1).minimumScaleFactor(0.72)
                    }
                    .foregroundColor(Antique.ivory)
                }
            }
            .foregroundColor(Antique.gilt)
            .padding(.horizontal,3)
            .frame(width: rect.width, height: rect.height)
            .background {
                if !skin.third { OriginalNameTab(skin:skin,opacity:shelf.prefs.frameOpacity).clipShape(Chamfer()) }
            }
            .overlay(Chamfer().stroke(Antique.gilt.opacity((available ? 0.85 : 0.28) * shelf.prefs.borderOpacity),lineWidth:1))
            .contentShape(Rectangle())
        }
        .accessibilityLabel((name.clean ?? "旁白") + "，" + (available ? replayLabel : "台词回看"))
        .accessibilityIdentifier(available ? "replay" : "speaker-history")
        Group {
            if skin.third {
                tab.buttonStyle(ThirdNameStyle(skin:skin,replay:available,
                    sounding:available && shelf.soundingID==cue?.id,opacity:shelf.prefs.frameOpacity))
            } else { tab.buttonStyle(.plain) }
        }
        .position(x:rect.midX,y:rect.midY)
    }

    private func edgeButton(_ id: ReaderMargins.Action, _ square: CGRect) -> some View {
        let running = id == .auto && shelf.pace != .manual
        let label = id == .rate ? shelf.prefs.rateLabel : (running ? "暂停" : (id == .dialogue && shelf.dialogueHidden ? "显字" : id.caption))
        let speech = shelf.line?.primary(in: shelf.prefs.subtitles) ?? ""
        return Button {
            switch id {
            case .save: shelf.showSlots(writing:true)
            case .load: shelf.showSlots(writing:false)
            case .hide: shelf.toggleHidden()
            case .export: shelf.exportOriginal()
            case .auto:
                if running { shelf.pauseReading() } else { shelf.toggleAutomatic() }
            case .history: shelf.show(.history)
            case .menu: shelf.show(.menu)
            case .turn: shelf.advance()
            case .dialogue: shelf.toggleDialogue()
            case .previous: shelf.previousPage()
            case .rate: shelf.cycleSpeed()
            }
        } label: {
            HStack(spacing: 3) {
                if id == .previous && square.width > 56 {
                    Image(systemName: "arrowtriangle.left.fill").font(.system(size: 8))
                }
                Text(label)
                if id == .turn && square.width > 56 {
                    Image(systemName: "arrowtriangle.right.fill").font(.system(size: 8))
                }
            }
        }
        .buttonStyle(BorderKeyStyle(skin: skin, key: skin.third ? id.thirdSlot:id.key, size: square.size,
                                    active: running || (id == .dialogue && shelf.dialogueHidden), gold: id == .turn || id == .previous))
        .disabled((id == .export && shelf.exporting) || (id == .previous && !shelf.canGoBack) ||
                  ((id == .save || id == .load) && shelf.engine?.manualSlotsLocked == true))
        .accessibilityIdentifier(id.identifier)
        .opacity(shelf.prefs.buttonsOpacity)
        .accessibilityLabel(id == .turn ? "下页，" + speech : (id == .rate ? "语音与自动播放倍速" : label))
        .accessibilityValue(id == .rate ? shelf.rateDescription : "")
        .position(x: square.midX, y: square.midY)
    }
}
