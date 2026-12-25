import SwiftUI

@MainActor
struct ReadingView: View {
    @EnvironmentObject private var shelf: Shelf

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let split = h > w * 0.84 && h >= 490
            let compact = h < 460
            let dual = shelf.prefs.subtitles == .both
            let desk = deskHeight(w, h, split, dual)
            let offset: CGFloat = split && !shelf.hidden ? 52 : 0
            let stage = split && !shelf.hidden ? max(112, h - desk - offset) : h
            ZStack(alignment: .top) {
                Steel.ink.ignoresSafeArea()
                PictureStage(swipeRegion:SwipeRegion(CGRect(x:0,y:offset,width:w,height:stage),in:geo.size))
                    .frame(width: w, height: stage)
                    .offset(y: offset)
                if !shelf.hidden && !shelf.stopped {
                    VStack(spacing: 0) {
                        ReaderTools(width: w)
                            .frame(height: 52)
                            .background(
                                LinearGradient(colors: [Steel.ink.opacity(0.86), Steel.ink.opacity(split ? 0.94 : 0.48)],
                                               startPoint: .top, endPoint: .bottom)
                            )
                        Spacer(minLength: 0)
                        if !shelf.textConcealed {
                            DialogueCard(stacked: split, compact: compact)
                                .frame(maxWidth: split ? .infinity : 1050)
                                .padding(.horizontal, split ? 0 : (compact ? 8 : 23))
                                .padding(.bottom, split ? 0 : (compact ? 5 : 15))
                                .frame(height: desk)
                        }
                    }
                } else if shelf.stopped {
                    DecisionsView()
                }
            }
            .frame(width: w, height: h)
        }
        .onDisappear { shelf.stopPace() }
        .accessibilityAction(named: "历史记录") { shelf.show(.history) }
    }

    private func deskHeight(_ width: CGFloat, _ height: CGFloat, _ stacked: Bool, _ dual: Bool) -> CGFloat {
        let font = CGFloat(shelf.prefs.textSize)
        if stacked {
            if shelf.line?.bg?.clean == nil && (shelf.line?.layers ?? []).isEmpty {
                // The vector setting can occupy the extra height without cropping any supplied art.
                return (height * (dual ? 0.48 : 0.41)).clamped(to: min(225, height * 0.46) ... 460)
            }
            let space = height - 52 - width * 9 / 16
            return space.clamped(to: height * 0.36 ... height * 0.62)
        }
        let lines: CGFloat = dual ? 4.8 : 3.6
        let wanted = (font + 6) * lines + (height < 460 ? 51 : 88)
        return wanted.clamped(to: min(122, height * 0.51) ... max(123, height * 0.49))
    }
}

/// Only the command group scrolls. The scene and the subtitle surface keep
/// their own hit regions, and each control remains an accessibility element.
@MainActor
struct CommandScroll<Content: View>: View {
    let height: CGFloat
    let identifier: String
    let content: Content

    init(height: CGFloat, identifier: String, @ViewBuilder content: () -> Content) {
        self.height = height
        self.identifier = identifier
        self.content = content()
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators:true) { content }
            .frame(height:height)
            .accessibilityElement(children:.contain)
            .accessibilityLabel("阅读工具栏")
            .accessibilityHint("上下滑动查看更多按钮")
            .accessibilityIdentifier(identifier)
    }
}

@MainActor
private struct ReaderTools: View {
    @EnvironmentObject private var shelf: Shelf
    let width: CGFloat

    var body: some View {
        if StageLayout.toolbarNeedsScroll(width) {
            let columns = Array(repeating: GridItem(.flexible(minimum:44), spacing:0),
                                count:StageLayout.toolbarColumns(width))
            CommandScroll(height:52, identifier:"reader-tools-scroll") {
                LazyVGrid(columns:columns, spacing:0) { buttons }
                    .padding(.horizontal,5)
            }
        } else {
            HStack(spacing:0) { buttons }.padding(.horizontal,5)
        }
    }

    @ViewBuilder private var buttons: some View {
            Button {
                shelf.show(.library)
            } label: {
                if StageLayout.toolbarNeedsScroll(width) {
                    Image(systemName:"list.bullet").frame(width:44,height:44).contentShape(Rectangle())
                } else {
                  VStack(alignment: .leading, spacing: 3) {
                    Text(shelf.line?.place?.clean ?? shelf.scene?.title(in: shelf.prefs.subtitles) ?? "章节")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Steel.ivory).lineLimit(1)
                    if let reader = shelf.engine, let scene = reader.scene {
                        Text("\(reader.currentRow + 1) / \(scene.lines.count)")
                            .font(.system(size: 10, design: .monospaced)).foregroundColor(Steel.gold)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.leading, 12)
                .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("选择章节")
            if width >= 520 || StageLayout.toolbarNeedsScroll(width) {
                ToolButton(icon: "bookmark", label: "存档和读取") { shelf.show(.bookmarks) }
                    .keyboardShortcut("s", modifiers: [])
            }
            ToolButton(icon: "clock.arrow.circlepath", label: "历史记录") { shelf.show(.history) }
                .keyboardShortcut("h", modifiers: [])
            ToolButton(icon: shelf.pace == .automatic ? "pause.fill" : "play.fill",
                       label: shelf.pace == .automatic ? "暂停自动阅读" : "自动阅读",
                       active: shelf.pace == .automatic) { shelf.toggleAutomatic() }
            ToolButton(icon: "eye.slash", label: "隐藏对话框") { shelf.toggleHidden() }
            ToolButton(icon: "line.3.horizontal", label: "菜单") { shelf.show(.menu) }
                .accessibilityIdentifier("reader-menu")
    }
}

@MainActor
private struct DialogueCard: View {
    @EnvironmentObject private var shelf: Shelf
    let stacked: Bool
    let compact: Bool

    var body: some View {
        let radius: CGFloat = stacked ? 0 : (compact ? 11 : 16)
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(LinearGradient(colors: [Steel.scarlet, Steel.gold.opacity(0.50), .clear],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(height: 1)
            if let line = shelf.line {
                metadata(line)
                GeometryReader { geo in
                    ScrollView(showsIndicators: true) {
                        Button {
                            shelf.advance()
                        } label: {
                            transcript(line)
                                .frame(maxWidth: .infinity, minHeight: max(8, geo.size.height - 8), alignment: .topLeading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(line.primary(in: shelf.prefs.subtitles))
                        .accessibilityValue(line.secondary(in: shelf.prefs.subtitles) ?? "")
                        .accessibilityIdentifier("next-line")
                    }
                    .id(shelf.page)
                }
            }
            if stacked { footer }
        }
        .background(Steel.ink.opacity(stacked ? 1 : shelf.prefs.opacity))
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
            .strokeBorder(stacked ? Color.clear : Steel.line, lineWidth: 0.8))
    }

    @ViewBuilder
    private var footer: some View {
        if let scene = shelf.scene, let reader = shelf.engine {
            HStack(spacing: 12) {
                Text(scene.title(in: shelf.prefs.subtitles))
                    .font(.caption).foregroundColor(Steel.silver).lineLimit(1)
                    .frame(maxWidth: 260, alignment: .leading)
                ProgressView(value: Double(reader.currentRow + 1), total: Double(max(scene.lines.count, 1)))
                    .tint(Steel.gold.opacity(0.8))
                    .accessibilityLabel("本章进度")
            }
            .padding(.horizontal, 22)
            .padding(.top, 4)
            .padding(.bottom, 5)
        }
        HStack(spacing: 5) {
            ToolButton(icon: "bookmark", label: "存档和读取") { shelf.show(.bookmarks) }
            ToolButton(icon: "textformat.size", label: "阅读设置") { shelf.show(.settings) }
            if shelf.index?.hasJapanese == true {
                Menu {
                    Picker("字幕语言", selection: shelf.bind(\.subtitles)) {
                        ForEach(SubtitleLanguage.allCases) { language in
                            Text(language.label).tag(language)
                        }
                    }
                } label: {
                    Image(systemName: "character.book.closed")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundColor(Steel.ivory)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }.accessibilityLabel("切换字幕语言")
            }
            if shelf.index?.speakers.isEmpty == false {
                ToolButton(icon: "waveform", label: "角色配音") { shelf.show(.speakers) }
            }
            Spacer()
            Button { shelf.advance() } label: {
                HStack(spacing: 7) {
                    Text("下一句").font(.callout)
                    Image(systemName: "chevron.right").font(.footnote)
                }
                .foregroundColor(Steel.ivory).padding(.horizontal, 14)
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 9).padding(.bottom, 5)
    }

    private func metadata(_ line: Dialogue) -> some View {
        let speaker = line.speaker(in: shelf.prefs.subtitles)
        return HStack(spacing: 9) {
            Rectangle().fill(Steel.scarlet).frame(width: 3, height: compact ? 13 : 17)
            Text(speaker.isEmpty ? "旁白" : speaker)
                .font(.system(size: compact ? 15 : 18, weight: .semibold, design: .serif))
                .foregroundColor(Steel.gold)
                .lineLimit(1).minimumScaleFactor(0.72)
            if shelf.pace != .manual {
                Eyebrow(text: shelf.pace == .automatic ? "自动" : "快进")
            }
            Spacer(minLength: 3)
            if let voice = line.voice, !voice.isEmpty {
                if shelf.spokenID == line.id, shelf.playback?.requested == .zh, shelf.playback?.language == .ja {
                    Text("中文缺失 · 日语").font(.caption2).foregroundColor(Steel.gold)
                } else if let language = shelf.playback?.language, shelf.spokenID == line.id {
                    Text(language.label).font(.caption2).foregroundColor(Steel.silver)
                } else if shelf.spokenID == line.id, shelf.playback == nil {
                    Text(shelf.prefs.volume == 0 ? "静音" : "缺少语音").font(.caption2).foregroundColor(Steel.silver)
                }
                ToolButton(icon: "speaker.wave.2", label: "重播语音") { shelf.replay() }
            } else {
                if let cue = shelf.replayCue {
                    let source = cue.speaker(in:shelf.prefs.subtitles).clean ?? "旁白"
                    ToolButton(icon: "gobackward", label: "重播最近配音，" + source) { shelf.replay() }
                        .accessibilityIdentifier("replay-recent")
                }
                if !stacked {
                    ToolButton(icon: "chevron.forward", label: "下一句") { shelf.advance() }
                }
            }
        }
        .frame(minHeight: 44)
        .padding(.leading, compact ? 15 : 22)
        .padding(.trailing, 9)
    }

    private func transcript(_ line: Dialogue) -> some View {
        let first = line.primary(in: shelf.prefs.subtitles)
        let secondary = line.secondary(in: shelf.prefs.subtitles)
        let point = CGFloat(shelf.prefs.textSize)
        return VStack(alignment: .leading, spacing: 10) {
            Text(first.isEmpty ? "⋯" : first)
                .font(Font(shelf.prefs.dialogueTypeface(point)))
                .foregroundColor(Steel.ivory)
                .lineSpacing(compact ? 3.5 : 7)
                .readingGuide(line,language:shelf.prefs.subtitles,
                              font:shelf.prefs.dialogueTypeface(point),tint:Steel.ivory,spacing:compact ? 3.5:7)
                .fixedSize(horizontal: false, vertical: true)
            if let secondary {
                Text(secondary)
                    .font(Font(shelf.prefs.dialogueTypeface(max(14,point * 0.80))))
                    .foregroundColor(Steel.silver)
                    .lineSpacing(4)
                    .readingGuide(line,language:shelf.prefs.subtitles,secondary:true,
                                  font:shelf.prefs.dialogueTypeface(max(14,point*0.80)),tint:Steel.silver,spacing:4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, compact ? 15 : 22)
        .padding(.bottom, compact ? 8 : 14)
    }
}

/// Focus is independent from the game's "already chosen" decoration.
@MainActor
struct FocusedOption: ViewModifier {
    @EnvironmentObject private var shelf:Shelf
    let row:Int
    func body(content:Content) -> some View {
        let token=shelf.page
        let active=shelf.choiceFocus == row
        return content
            .overlay {
                if active {
                    RoundedRectangle(cornerRadius:5)
                        .inset(by:2)
                        .stroke(Color(red:1,green:0.83,blue:0.42),lineWidth:3)
                        .shadow(color:.black.opacity(0.82),radius:2)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityAddTraits(active ? .isSelected : [])
            .onHover { shelf.pointToChoice(row,active:$0,page:token) }
            .id("option-\(row)")
    }
}

@MainActor
struct ChoiceScrolling: ViewModifier {
    @EnvironmentObject private var shelf:Shelf
    func body(content:Content) -> some View {
        ScrollViewReader { proxy in
            content.onChange(of:shelf.keyboardChoice) { selected in
                if let selected { proxy.scrollTo("option-\(selected)") }
            }
        }
    }
}

@MainActor
private struct DecisionsView: View {
    @EnvironmentObject private var shelf: Shelf

    var body: some View {
        ZStack {
            Steel.ink.opacity(0.72).ignoresSafeArea()
            GeometryReader { geo in
                ScrollView {
                    VStack(spacing: 12) {
                        if let engine = shelf.engine, engine.awaitingChoice {
                            Eyebrow(text: "分支选择").padding(.bottom, 2)
                            if let question = shelf.line?.primary(in: shelf.prefs.subtitles).clean {
                                Text(question)
                                    .font(.system(size: 17, design: .serif))
                                    .foregroundColor(Steel.ivory)
                                    .readingGuide(shelf.line,language:shelf.prefs.subtitles,
                                                  font:shelf.prefs.dialogueTypeface(17),tint:Steel.ivory)
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.bottom, 9)
                                if let note=shelf.line?.ruby(in:shelf.prefs.subtitles), note.secondary {
                                    RubyParagraph(caption:note,face:shelf.prefs.dialogueTypeface(15),tint:Steel.silver,spacing:2)
                                }
                            }
                            ForEach(engine.choices.indices, id: \.self) { n in
                                let marked = engine.index.hasLocalizedChoices &&
                                    engine.highlight(n,history:shelf.choiceHistory,preferences:shelf.prefs)
                                RowAction(title: engine.choices[n].label(in:shelf.prefs.subtitles),
                                          icon: "\(n + 1).circle", primary:marked) {
                                    shelf.haptic()
                                    shelf.advance(n)
                                }
                                .accessibilityValue(marked ? "已选过" : "")
                                .accessibilityIdentifier("choice-\(n)")
                                .modifier(FocusedOption(row:n))
                            }
                            HStack {
                                ValueButton(title: "存档", icon: "bookmark") { shelf.show(.bookmarks) }
                                ValueButton(title: "菜单", icon: "line.3.horizontal") { shelf.show(.menu) }
                            }
                        } else {
                            Crest().frame(width: 64, height: 64)
                            Eyebrow(text: "本段结束")
                            Text(shelf.scene?.title(in: shelf.prefs.subtitles) ?? "章节目录")
                                .font(.title2.weight(.medium)).foregroundColor(Steel.ivory)
                            RowAction(title: "章节目录", icon: "list.bullet", primary: true) { shelf.show(.library) }
                            HStack {
                                ValueButton(title: "历史记录", icon: "clock") { shelf.show(.history) }
                                ValueButton(title: "返回标题", icon: "house") { shelf.returnHome() }
                            }
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: 520)
                    .frame(maxWidth: .infinity, minHeight: geo.size.height)
                }
                .modifier(ChoiceScrolling())
            }
        }
    }
}
