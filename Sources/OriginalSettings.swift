import SwiftUI

@MainActor
struct OriginalSettings: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  let speakersOnly: Bool
  @State private var section = 0
  @State private var chosen = ""
  @State private var restore: SettingsRestore?
  @State private var showingHints = false
  @State private var compareHints = false
  @State private var fontListOpen = false
  @State private var fontVersion = 0
  @State private var hovered: String?
  private let tabs = ["声音", "字幕", "触控", "调音", "画面", "选项", "确认"]
  private var names: [String] { shelf.index?.speakers ?? [] }
  private var speaker: String {
    if names.contains(chosen) { return chosen }
    if let now = shelf.line?.audioIdentity, names.contains(now) { return now }
    return names.first ?? ""
  }

  var body: some View {
    ZStack {
      if let paper = skin.paper {
        Image(uiImage: paper).resizable(resizingMode: .tile)
      } else {
        Antique.ivory
      }
      VStack(spacing: 3) {
        toolbar
        if skin.third { tabStrip }
        ZStack {
          // The supplied picture contains its original printed labels. Use the blank
          // architectural and parchment areas around them for localized controls.
          if let interior = skin.crop("settings1", 620, 55, 650, 205) {
            Image(uiImage: interior).resizable().scaledToFill()
              .frame(width: layout.width - 14, height: layout.height - 59).clipped()
          }
          Group {
            switch section {
            case 0: audio
            case 1: subtitles
            case 2: touch
            case 3: character
            case 4: visual
            case 5: branches
            default: confirmations
            }
          }
          .padding(layout.phone ? 7 : 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(Beveled(metallic: true, inset: true))
      }
      .padding(.horizontal, 7).padding(.bottom, 7)
      .frame(width: layout.width, height: layout.height)
      .accessibilityHidden(restore != nil || showingHints || fontListOpen)
      .allowsHitTesting(restore == nil && !showingHints && !fontListOpen)
      if fontListOpen {
        InstalledFontPanel(skin:skin,layout:layout) { fontListOpen=false; fontVersion += 1 }
      } else if showingHints {
        hintPage
      } else if let hovered, let entry = skin.hintsByKey[hovered], restore == nil {
        VStack {
          Spacer()
          Text(entry.body).font(Antique.type(15)).foregroundColor(Antique.ivory)
            .fixedSize(horizontal:false,vertical:true).padding(10)
            .frame(maxWidth:min(layout.width-28,720))
            .background(StoneBackdrop(skin:skin)).modifier(Beveled(metallic:true))
        }.padding(.bottom,12).allowsHitTesting(false).accessibilityHidden(true)
      }
      if let pending = restore {
        GameConfirm(skin: skin, title: pending.title, detail: pending.detail, accept: pending.action) {
          pending.apply(to: shelf)
          restore = nil
        } cancel: { restore = nil }
        .accessibilityAction(.escape) { restore = nil }
      }
    }
    .modifier(LocalMenuKeys(panel:speakersOnly ? .speakers : .settings,
                            enabled:skin.third && restore == nil) { _ in
      if fontListOpen { fontListOpen = false; fontVersion += 1 }
      else if showingHints { showingHints = false }
      else if restore == nil { shelf.closePanel() }
    })
    .onAppear { if speakersOnly { section = 3 } }
    .onChange(of: showingHints) { open in if !open { compareHints = false } }
    .onChange(of: section) { _ in hovered=nil; shelf.stopAudition() }
    .onChange(of: chosen) { _ in shelf.stopAudition() }
  }

  /// Render the source tooltip only on request. All slots are scoped to
  /// this title, so newly added mobile preferences have no synthetic art.
  @ViewBuilder private func comparison(_ hint: SettingsHint.Display) -> some View {
    if compareHints, hint.key == "pinCommandBar", !skin.third {
      // In these three source tables this label is the idle background.
      // Only the original control has a distinct visual for the setting.
      if let control = skin.image(hint.sourceControl) {
        Image(uiImage:control).resizable().scaledToFit()
          .frame(width:min(layout.width * 0.80,control.size.width))
          .allowsHitTesting(false).accessibilityHidden(true)
      }
    } else if compareHints, let label = skin.image(hint.sourceLabel) {
      let preview = skin.image(hint.sourceControl)
      let plate = hint.sourcePlate.flatMap { skin.image($0) }
      let width = min(760,layout.width*0.90) - 42
      let captionWidth = min(width, label.size.width)
      let controlWidth = max(preview?.size.width ?? 0, plate?.size.width ?? 0)
      let compact = controlWidth + captionWidth + 12 > width
      let flow = compact ? AnyLayout(VStackLayout(alignment:.leading,spacing:4))
                         : AnyLayout(HStackLayout(alignment:.center,spacing:12))
      flow {
        if preview != nil || plate != nil {
          VStack(alignment:.leading,spacing:4) {
            if let plate {
              Image(uiImage:plate).resizable().scaledToFit()
                .frame(width:min(width,plate.size.width))
            }
            if let preview {
              Image(uiImage:preview).resizable().scaledToFit()
                .frame(width:min(width,preview.size.width))
            }
          }
        }
        Image(uiImage:label).resizable().scaledToFit().frame(width:captionWidth)
      }
      .fixedSize(horizontal:false,vertical:true)
      .padding(6)
      .background(Color.black.opacity(0.32))
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }
  }

  private var hintPage: some View {
    let hints = skin.settingsHelp.filter { $0.section == section || $0.section == -1 }
    let flags = shelf.controlFlags
    return ZStack {
      Color.black.opacity(0.68).contentShape(Rectangle()).onTapGesture { showingHints=false }
      VStack(spacing:0) {
        HStack {
          GoldScript(text:tabs[section]+"说明",size:20,spacing:3)
          Spacer()
          if hints.contains(where:{ skin.contains($0.sourceLabel) }) {
            Button(compareHints ? "收起原图" : "原版对照") { compareHints.toggle() }
              .buttonStyle(FileButtonStyle(skin:skin,selected:compareHints)).frame(width:112)
              .accessibilityIdentifier("settings-help-original")
              .accessibilityValue(compareHints ? "已展开":"已收起")
          }
          Button("返回设置") { showingHints=false }
            .buttonStyle(FileButtonStyle(skin:skin)).frame(width:112)
            .accessibilityIdentifier("settings-help-close")
        }.padding(.horizontal,12).background(BrassBackdrop(skin:skin))
        ScrollView {
          LazyVStack(alignment:.leading,spacing:12) {
            ForEach(hints) { item in
              let hint = item.display(for:shelf.index?.referenceClips[item.title], flags:flags)
              VStack(alignment:.leading,spacing:4) {
                Text(hint.title).font(Antique.type(layout.phone ? 17:19)).foregroundColor(Antique.gilt)
                Text(hint.body).font(Antique.type(layout.phone ? 16:18)).lineSpacing(3)
                  .foregroundColor(.white).fixedSize(horizontal:false,vertical:true)
                comparison(hint)
              }
              .frame(maxWidth:.infinity,alignment:.leading)
              .accessibilityElement(children:.combine)
              .accessibilityIdentifier("help-row-"+hint.key)
              Divider().overlay(Antique.gilt.opacity(0.24))
            }
          }.padding(14)
        }
      }
      .frame(width:min(760,layout.width*0.90),height:layout.height*0.92)
      .background(StoneBackdrop(skin:skin)).modifier(Beveled(metallic:true))
    }
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape) { showingHints=false }
  }

  private func hint(_ key: String, _ entered: Bool) {
    if entered {
      hovered = skin.hintsByKey[key] == nil ? nil : key
    } else if hovered == key { hovered = nil }
  }

  private var tabStrip: some View {
    HStack(spacing: 3) {
      ForEach(tabs.indices, id: \.self) { i in
        if !skin.third || ThirdInterface.settingPage(i) == ThirdInterface.settingPage(section) {
          Button(tabs[i]) { section = i }
            .buttonStyle(FileButtonStyle(skin: skin, selected: section == i))
            .accessibilityAddTraits(section == i ? .isSelected : [])
            .accessibilityIdentifier("settings-tab-\(i)")
        }
      }
    }
  }

  private var thirdPages: some View {
    HStack(spacing:3) {
      ForEach(0..<3,id:\.self) { page in
        let key="settings_9901_"+String(page)
        let current=ThirdInterface.settingPage(section) == page
        Button(skin.name(key,["声音","系统","其他"][page])) {
          if !current { section = [0,1,5][page] }
        }
        .buttonStyle(ThirdButtonStyle(skin:skin,key:key,active:current))
        .accessibilityAddTraits(current ? .isSelected:[])
        .accessibilityIdentifier("third-settings-page-\(page)")
      }
    }
  }

  private var toolbar: some View {
    HStack(spacing: 3) {
      if skin.third { thirdPages } else { tabStrip }
      if !skin.settingsHelp.isEmpty {
        Button("说明") { hovered=nil; shelf.stopAudition(); showingHints=true }
          .buttonStyle(FileButtonStyle(skin:skin))
          .accessibilityIdentifier("settings-help")
          .accessibilityLabel(tabs[section]+"设置说明")
          .frame(width:actionWidth)
      }
      Button("还原") { restore = .entry }
        .buttonStyle(SourceButtonStyle(skin:skin,key:"cfgRetry",columns:3))
        .disabled(!shelf.canRevertSettings)
        .accessibilityHint("恢复打开设置时的所有数值")
        .accessibilityIdentifier("settings-revert")
        .onHover { hint("settings-revert",$0) }
        .frame(width: actionWidth)
      Button("重置") { restore = .defaults }
        .buttonStyle(SourceButtonStyle(skin:skin,key:"cfgInit",columns:3))
        .accessibilityHint("恢复本作的默认设定")
        .accessibilityIdentifier("settings-reset")
        .onHover { hint("settings-reset",$0) }
        .frame(width: actionWidth)
      Button("返回") { shelf.closePanel() }
        .buttonStyle(SourceButtonStyle(skin:skin,key:skin.third ? "settings_9902_0":"cfgExit",columns:3))
        .accessibilityIdentifier("panel-done")
        .frame(width: actionWidth)
    }
    .frame(height: 46)
  }

  private var actionWidth: CGFloat {
    let count: CGFloat = skin.settingsHelp.isEmpty ? 10:11
    return min(105,max(44,(layout.width-14-3*(count-1))/count))
  }

  private var masterReference: ListeningClip? {
    guard let theme = shelf.index?.story.theme, let key = theme.voicePreview else { return nil }
    return theme.listening?.first { $0.kind == .startup && $0.key == key }
  }

  private func previewMasterVoice() {
    if let key = shelf.index?.story.theme?.voicePreview { shelf.playSystemVoice(key) }
  }

  @ViewBuilder
  private var audio: some View {
    HStack(alignment: .top, spacing: 9) {
      ScrollView {
        VStack(spacing: 5) {
          HStack(spacing:4) {
            Button("试听音乐") { shelf.previewMusic() }
              .disabled(shelf.index?.story.theme?.titleBgm == nil || shelf.prefs.musicVolume <= 0)
              .accessibilityIdentifier("settings-preview-music")
            Button("试听音效") { shelf.previewEffect() }
              .disabled(shelf.index?.story.theme?.sampleEffect == nil || shelf.prefs.effectVolume <= 0)
              .accessibilityIdentifier("settings-preview-effect")
          }.buttonStyle(FileButtonStyle(skin:skin))
          control("音乐音量", shelf.bind(\.musicVolume), id: "settings-music", endpoints: .volume)
          control("音效音量", shelf.bind(\.effectVolume), id: "settings-effects", endpoints: .volume,
                  commit: { if shelf.prefs.effectVolume > 0 { shelf.previewEffect() } })
          control("配音音量", shelf.bind(\.volume), id: "settings-voice", endpoints: .volume,
                  reference: masterReference, commit: previewMasterVoice)
          control("播放倍速", shelf.bind(\.speed), 0.5...2, 0.05, "×")
          HStack(spacing: 4) {
            ForEach(VoiceLanguage.allCases) { language in
              Button(language.label) { shelf.bind(\.voice).wrappedValue = language }
                .buttonStyle(FileButtonStyle(skin: skin, selected: shelf.prefs.voice == language))
            }
          }
          let have = shelf.index?.chineseClips.count ?? 0
          let all = shelf.index?.speechKeys.count ?? 0
          note("中文语音 \(have) / \(all)，含 AI 试配。优先使用导入录音。没有就绪的中文语音时，立即播放日语原声。调速保留音高。")
          if shelf.index?.story.theme?.mix?.independentChannels != true {
            control("女声音量", shelf.bind(\.femaleVolume), endpoints: .volume)
            control("男声音量", shelf.bind(\.maleVolume), endpoints: .volume)
          }
          if shelf.index?.channelSamples.contains(where: { $0.sampleChannel == 0 }) != true {
            control("其他角色", shelf.bind(\.otherVolume), endpoints: .volume)
          }
          toggle("翻页停止配音",shelf.bind(\.stopOnTurn),option:"stopOnTurn")
          toggle("播放配音时隐字",shelf.bind(\.hideDuringSpeech),option:"hideDuringSpeech")
        }
      }
      actorVolumes
    }
  }

  private var actorVolumes: some View {
    let clips = shelf.index?.channelSamples ?? []
    let others = names.filter { shelf.index?.referenceClips[$0] == nil }
    return VStack(spacing: 4) {
      HStack(spacing: 3) {
        Text(clips.isEmpty ? "角色音量" : "原版声道").font(Antique.type(16)).foregroundColor(Antique.gilt)
          .padding(.leading, 10)
        Spacer(minLength: 0)
        Button("停止试听") { shelf.stopAudition() }
          .buttonStyle(FileButtonStyle(skin: skin)).frame(width: 92)
          .disabled(!shelf.canStopAudition)
          .accessibilityIdentifier("reference-stop")
      }
      .background(StoneBackdrop(skin: skin))
      ScrollView {
        LazyVStack(spacing: 4) {
          ForEach(clips) { clip in
            if let channel = clip.sampleChannel {
              let gain = shelf.bind(\.[voiceChannel: channel])
              control(channel == 0 ? clip.title : shelf.voiceLabel(clip.title), gain, id: "reference-gain-\(channel)", endpoints: .volume,
                      reference: clip, commit: { shelf.previewChannel(clip) })
            }
          }
          if !clips.isEmpty {
            note("调节声道会影响使用该声道的所有角色。在「角色调音」里可以单独微调。")
          }
          if !others.isEmpty && !clips.isEmpty {
            Text("单独角色").font(Antique.type(16)).foregroundColor(Antique.gilt)
              .padding(.leading, 10).frame(maxWidth:.infinity,minHeight:38,alignment:.leading)
              .background(StoneBackdrop(skin:skin))
          }
          ForEach(others, id: \.self) { name in
            control(shelf.voiceLabel(name), shelf.gainBinding(name), id: "actor-gain-" + name, endpoints: .volume,
                    commit: { shelf.previewAdjustment(for: name) })
          }
          if names.isEmpty && clips.isEmpty { note("当前没有可调节的角色录音。") }
        }
      }
    }
  }

  private var subtitles: some View {
    HStack(alignment: .top, spacing: 10) {
      ScrollView {
        VStack(spacing: 5) {
          HStack(spacing: 3) {
            ForEach(SubtitleLanguage.allCases) { language in
              Button(language.label) { shelf.bind(\.subtitles).wrappedValue = language }
                .buttonStyle(
                  FileButtonStyle(skin: skin, selected: shelf.prefs.subtitles == language)
                )
                .disabled(language != .zh && shelf.index?.hasJapanese != true)
            }
          }
          HStack(spacing: 4) {
            ForEach([true, false], id: \.self) { margin in
              Button(margin ? "边栏台词" : "画面叠加") { shelf.setTextLayout(margin: margin) }
                .buttonStyle(SourceButtonStyle(skin:skin,key:margin ? "option_layoutOne_on":"option_layoutOne_off",
                                               selected:shelf.prefs.marginText == margin))
                .accessibilityAddTraits(shelf.prefs.marginText == margin ? .isSelected : [])
                .accessibilityIdentifier(margin ? "layout-margin" : "layout-overlay")
                .onHover { hint("marginText",$0) }
            }
          }
          control("文字大小", shelf.bind(\.textSize), 16...32, 1, "pt")
          control("底板不透明度", shelf.bind(\.frameOpacity), 0...1, 1.0/255, id:"plate-opacity")
          control("外框不透明度", shelf.bind(\.borderOpacity), 0...1, 1.0/255, id:"border-opacity")
          control("按钮不透明度", shelf.bind(\.buttonsOpacity), 0...1, 1.0/255, id:"button-opacity")
          HStack(spacing:3) {
            ForEach(DialogueFont.allCases) { item in
              Button(item.label) { shelf.bind(\.font).wrappedValue=item }
                .buttonStyle(FileButtonStyle(skin:skin,selected:shelf.prefs.installedFont == nil && shelf.prefs.font == item))
                .accessibilityIdentifier("font-"+item.rawValue)
            }
          }
          LocalFontMenu(skin:skin,open:{ hovered=nil; fontListOpen=true })
            .id(fontVersion).padding(.horizontal,8).background(StoneBackdrop(skin:skin))
            .onHover { hint("font",$0) }
          toggle("加粗字体",shelf.bind(\.bold),option:"bold")
          if skin.third {
            control("文字速度",shelf.bind(\.thirdTextSlider),0...100,1,"ms",id: "text-interval",endpoints: .interval)
            speeds("text-interval",shelf.bind(\.thirdTextSlider))
            control("自动等待",shelf.bind(\.thirdAutoWait),0...8500,1,"ms",id: "auto-interval",endpoints: .interval)
            speeds("auto-interval",shelf.bind(\.thirdAutoWait))
          } else {
            control("逐字间隔",shelf.bind(\.typeDelay),0...100,1,"ms",id: "text-interval",endpoints: .interval)
            control("自动等待",shelf.bind(\.autoWait),500...8500,1,"ms",id: "auto-interval",endpoints: .interval)
          }
          control("播放倍速", shelf.bind(\.speed), 0.5...2, 0.05, "×")
          if let index = shelf.index {
            note("日文可对照 \(index.sourceCount) / \(index.positions.count) 句，其他句子显示中文。")
          }
        }
      }.accessibilityIdentifier("subtitle-controls")
      ScrollView {
        VStack(alignment: .leading, spacing: 9) {
          let sample = shelf.line ?? shelf.index?.story.scenes.first?.lines.first
          GoldScript(text: sample?.speaker(in: shelf.prefs.subtitles).clean ?? "预览", size: 19)
          Text(sample?.primary(in: shelf.prefs.subtitles) ?? "")
            .font(Font(shelf.prefs.dialogueTypeface(shelf.prefs.textSize))).lineSpacing(4)
            .readingGuide(sample,language:shelf.prefs.subtitles,
                          font:shelf.prefs.dialogueTypeface(shelf.prefs.textSize),tint:.white,spacing:4)
          if let extra = sample?.secondary(in: shelf.prefs.subtitles) {
            Text(extra).font(.system(size: shelf.prefs.textSize * 0.85, design: .serif))
              .foregroundColor(Antique.ivory)
              .readingGuide(sample,language:shelf.prefs.subtitles,secondary:true,
                            font:shelf.prefs.dialogueTypeface(shelf.prefs.textSize*0.85),tint:Antique.ivory)
          }
        }
        .foregroundColor(.white).frame(maxWidth: .infinity, minHeight: 115, alignment: .topLeading)
        .padding(12).background(StoneBackdrop(skin: skin, opacity: shelf.prefs.frameOpacity))
        .overlay(Rectangle().strokeBorder(Antique.gilt.opacity(0.85 * shelf.prefs.borderOpacity),
                                          lineWidth: 1.5).allowsHitTesting(false))
        note(shelf.prefs.marginText
          ? "优先使用画面外的留白。长台词上下滑动，轻点查看全文，点人名可重播。"
          : "对白横排叠在画面下方。点「隐字」收起，点「显字」恢复。")
      }
    }
  }

  private var touch: some View {
    ScrollView {
      LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible())], spacing: 5) {
        toggle("滑动翻页和回看", shelf.bind(\.swipes))
        toggle("双击自动阅读", shelf.bind(\.doubleTapAuto))
        toggle("长按快进", shelf.bind(\.holdSkip))
        toggle(shelf.readerFeatures.forceSkipUnread == true ? "按钮快进可跳未读" : "允许跳过未读",
               shelf.bind(\.skipUnread),option:"onlyRead",help:"skipUnread")
        toggle("触控反馈", shelf.bind(\.haptics))
        toggle("单击直接翻页", shelf.bind(\.singleClick),option:"singleClick")
        toggle("固定操作栏",shelf.bind(\.pinCommandBar),option:"pinCommandBar")
        if shelf.readerFeatures.messageStyle != nil {
          toggle("已读台词变色",shelf.bind(\.highlightReadText),option:"highlightReadText")
        }
        toggle("已选分支变色",shelf.bind(\.highlightChoices),option:"highlightChoices")
        if shelf.readerFeatures.resumeAfterChoice != nil {
          toggle("选择后继续自动",shelf.readerBinding(.resumeAutomatic),option:"resumeAutomatic")
          toggle("选择后继续快进",shelf.readerBinding(.resumeSkip),option:"resumeSkip")
        }
      }
      if shelf.readerFeatures.forceSkipUnread == true {
        note(shelf.prefs.holdSkip
             ? "按住 Control 或长按画面时可跳过未读内容。松开即停，遇到选项也会停。"
             : "按住 Control 可跳过未读内容。松开即停，遇到选项也会停。")
      }
      note("关闭单击直接翻页后，逐字显示中第一次轻点会显示整句。操作栏可固定，也可以在边缘收起。")
      note("点画面或左滑翻到下页，右滑返回上页。点台词全屏回看，上下滑动翻阅长台词。「自动」连续播放，遇到选项暂停。「隐字」只收起对白，「隐藏」收起全部界面。全部隐藏后可双指缩放，轻点恢复，长按边栏存图。")
    }
  }

  private var visual: some View {
    HStack(alignment:.top,spacing:9) {
      ScrollView {
        VStack(spacing:5) {
          toggle("全屏显示",shelf.bind(\.fullscreen),option:"fullscreen")
          toggle("闪光与震动",shelf.bind(\.graphicEffect),option:"graphicEffect")
          if shelf.readerFeatures.countdown {
            toggle("倒数提示",shelf.readerBinding(.countdown),option:"countdown")
          }
          if shelf.readerFeatures.fades != nil {
            toggle("画面淡入淡出",shelf.readerBinding(.fades),option:"fades")
          }
          if shelf.readerFeatures.animations != nil {
            toggle("播放动画",shelf.readerBinding(.animations),option:"animations")
            note("关闭后从下一段动画生效，正在播放的动画会继续。")
          }
          toggle("减少动态效果",shelf.bind(\.reducedMotion))
          ForEach(shelf.index?.story.toggles ?? []) { setting in
            let value=shelf.flagBinding(setting)
            if skin.third, let display=ThirdInterface.Visibility(setting.flag) {
              toggle(display.title,display.binding(value),option:display.key,help:"drawingVariants")
            } else {
              toggle(setting.label,value,option:ControlFrame.option(setting.flag),
                     help:setting.flag == 9993 ? "dynamicInserts" : (setting.flag == 9999 ? "contentSwitch" : "drawingVariants"))
            }
          }
          if shelf.index?.story.toggles?.contains(where: { $0.flag == 9993 }) == true {
            control("特写间隔",shelf.bind(\.insertWait),500...2000,1,"ms",id: "insert-interval",endpoints: .interval)
            toggle("特写预览",shelf.bind(\.previewInserts),option:"previewInserts")
          }
        }
      }.accessibilityIdentifier("visual-controls")
      ScrollView {
        VStack(spacing:6) {
          note("全屏优先利用屏幕长边。关闭后会在画面四周留出边框，两种方式都保留完整构图。")
          if shelf.prefs.previewInserts, let line=shelf.line, let insert=line.insert,
             shelf.engine?.cursor.flags[insert.flag ?? 9993] != 0 {
            InsertSample(line:line,sequence:insert)
              .onHover { hint("insertPreview",$0) }
          } else if shelf.prefs.previewInserts && skin.hasSpeedPreview {
            SettingsSpeedPreview(skin:skin,interval:Int(shelf.prefs.insertWait),
                                 reduced:shelf.prefs.reducedMotion)
              .onHover { hint("insertPreview",$0) }
          }
          note("分辨率、帧率、MetalFX、HDR 和性能显示位于系统「设置」的 App 页面。")
        }
      }
    }
  }

  private var branches: some View {
    ScrollView {
      VStack(spacing:6) {
        let available=shelf.index?.presetNames ?? []
        if available.isEmpty { note("当前作品没有可预设的选项。") }
        ForEach(available,id: \.self) { group in
          let labels=shelf.index?.story.theme?.choicePrompts?[group]
          let name=labels?.first ?? group
          let selected=shelf.prefs.choice(group)
          HStack(spacing:4) {
            Text(name).font(Antique.type(layout.phone ? 15:18)).lineLimit(2).minimumScaleFactor(0.66)
              .foregroundColor(Antique.ivory).frame(width:layout.width*0.25)
            ForEach([-1,0,1],id: \.self) { i in
              let caption=i < 0 ? "每次询问" : ((labels?.count==3 ? labels?[i+1] : nil) ?? (i==0 ? "第一项":"第二项"))
              let localized = shelf.index?.translatedPrompt(group,offset:i,in:shelf.prefs.subtitles)
              let action = Button(localized ?? caption) { shelf.setChoice(group,i) }
              Group {
                if skin.third, let slot=ThirdInterface.presetSlot(group,offset:i) {
                  action.buttonStyle(ThirdButtonStyle(skin:skin,key:slot,active:selected == i))
                } else if localized != nil {
                  action.buttonStyle(FileButtonStyle(skin:skin,selected:selected == i,multiline:true))
                } else if let key = ControlFrame.preset(group,offset:i), skin.contains(key) {
                  action.buttonStyle(SourceButtonStyle(skin:skin,key:key,selected:selected == i))
                } else {
                  action.buttonStyle(FileButtonStyle(skin:skin,selected:selected == i))
                }
              }
              .accessibilityIdentifier("default-"+group+"-"+String(i))
              .accessibilityValue(selected == i ? "已选":"未选")
              .accessibilityAddTraits(selected == i ? .isSelected : [])
            }
          }.padding(5).background(StoneBackdrop(skin:skin)).onHover { hint(group,$0) }
        }
        if !available.isEmpty {
          if skin.third && available.contains(where: { key in
            shelf.index?.story.theme?.choicePrompts?[key]?.suffix(2).elementsEqual(["第一项","第二项"]) == true
          }) {
            note("同组选项的内容可能不同。「第一项」和「第二项」按每次出现时的排列顺序选择。")
          }
          note("仅用于原作允许预设的二选一。其他选项和结局始终由你决定。上页可回到刚才的选项。")
          Button("全部恢复每次询问") { for key in available { shelf.setChoice(key,-1) } }
            .buttonStyle(FileButtonStyle(skin:skin)).frame(maxWidth:290)
        }
      }
    }
  }

  private var confirmations: some View {
    let chapters = shelf.index?.story.theme?.usesChapterNavigation == true
    return ScrollView {
      HStack(spacing:5) {
        let all = shelf.prefs.allConfirmations(true,independent:shelf.independentConfirmations,chapters:chapters)
        let none = shelf.prefs.allConfirmations(false,independent:shelf.independentConfirmations,chapters:chapters)
        Button("全部开启") { shelf.setAllConfirmations(true) }
          .buttonStyle(OriginalCheckStyle(skin:skin,name:"allOn",checked:all,showCaption:true))
          .accessibilityIdentifier("confirm-all").accessibilityValue(all ? "已选":"未选")
        Button("全部关闭") { shelf.setAllConfirmations(false) }
          .buttonStyle(OriginalCheckStyle(skin:skin,name:"allOff",checked:none,showCaption:true))
          .accessibilityIdentifier("confirm-none").accessibilityValue(none ? "已选":"未选")
      }
      .onHover { hint("confirm-all",$0) }
      LazyVGrid(columns:[GridItem(.flexible(),spacing:6),GridItem(.flexible())],spacing:5) {
        ForEach(ConfirmationKind.available(chapters:chapters)) { kind in
          toggle(kind.title(chapters:chapters),shelf.confirmBinding(kind),confirmation:kind)
        }
        if shelf.independentConfirmations {
          toggle("快速存档",shelf.confirmBinding(.save,quick:true),option:"quickSave")
          toggle("快速读档",shelf.confirmBinding(.load,quick:true),option:"quickLoad")
        }
      }
      if shelf.independentConfirmations {
        note("快速存读和普通存读分别设置。快速覆盖沿用快速存档确认。自动保存不受影响。")
      } else {
        note("快速存读默认一步完成。手动设置写入、覆盖或读取确认后，快速档也会跟随。关闭删除或覆盖确认后，点击存档即生效。自动保存不受影响。")
      }
    }
  }

  @ViewBuilder
  private var character: some View {
    if speaker.isEmpty {
      note("导入含有角色语音的资源后即可调音。")
    } else {
      HStack(alignment: .top, spacing: 9) {
        ScrollView {
          LazyVStack(spacing: 1) {
            ForEach(names, id: \.self) { name in
              Button(shelf.voiceLabel(name)) { chosen = name }
                .buttonStyle(FileButtonStyle(skin: skin, selected: speaker == name))
            }
          }
        }.frame(width: max(116, layout.width * 0.23))
        ScrollView {
          VStack(spacing: 6) {
            HStack(spacing: 4) {
              Button("跟随默认") { shelf.speakerBinding(speaker).wrappedValue = nil }
                .buttonStyle(
                  FileButtonStyle(skin: skin, selected: shelf.prefs.perSpeaker[speaker] == nil))
              ForEach(VoiceLanguage.allCases) { language in
                Button(language.label) { shelf.speakerBinding(speaker).wrappedValue = language }
                  .buttonStyle(
                    FileButtonStyle(
                      skin: skin, selected: shelf.prefs.perSpeaker[speaker] == language))
              }
            }
            HStack(spacing: 4) {
              if let reference = shelf.index?.referenceClips[speaker] {
                Button("原版样音") { shelf.previewReference(reference) }
                  .accessibilityIdentifier("tuning-reference")
                  .accessibilityValue(Text(shelf.historyValue))
              }
              Button("停止试听") { shelf.stopAudition() }
                .accessibilityIdentifier("tuning-stop").disabled(!shelf.canStopAudition)
            }.buttonStyle(FileButtonStyle(skin: skin))
            control("角色音量", shelf.gainBinding(speaker), id: "tuning-gain", endpoints: .volume,
                    commit: { shelf.previewAdjustment(for: speaker) })
            tuning(.ja)
            tuning(.zh)
            if let line = shelf.previewLine(for: speaker) {
              note(line.zh)
              if shelf.spokenID == line.id, let result = shelf.playbackNote { note(result) }
            }
            note("每种语言都可以单独调节 ±4 半音，每步 0.1 半音。调音不会改变语速，也不会生成中文配音。")
          }
        }.id(speaker)
      }
    }
  }

  private func tuning(_ language: VoiceLanguage) -> some View {
    let sample = shelf.previewLine(for: speaker)
    let ready = shelf.paths?.clips(sample?.voice, preferred: language).first?.language == language
    let binding = shelf.pitchBinding(speaker, language: language)
    return VStack(spacing: 1) {
      control(language == .ja ? "日语音高" : "中文音高", binding, -4...4, 0.1, "st",
              id: "tuning-pitch-" + language.rawValue,
              commit: { shelf.previewAdjustment(for: speaker, language: language) })
      HStack(spacing: 3) {
        Button("归零") {
          binding.wrappedValue = 0
          shelf.previewAdjustment(for: speaker, language: language)
        }
        Button("原调") {
          if let sample { shelf.play(sample, preferred: language, originalPitch: true) }
        }
        .disabled(!ready)
        Button(ready ? "试听" : "暂无录音") { if let sample { shelf.play(sample, preferred: language) } }
          .disabled(!ready)
      }.buttonStyle(SlateButtonStyle())
    }
  }

  private func note(_ value: String) -> some View {
    Text(value).font(.system(size: layout.phone ? 14 : 16, design: .serif))
      .foregroundColor(.white).lineSpacing(3)
      .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
      .padding(9).frame(maxWidth: .infinity, alignment: .leading)
      .background(StoneBackdrop(skin: skin, opacity: 0.96))
      .modifier(Beveled(metallic: true))
  }

  @ViewBuilder
  private func speeds(_ identifier:String,_ value:Binding<Double>) -> some View {
    if let speed=ThirdInterface.Speed(identifier) {
      VStack(alignment:.leading,spacing:2) {
        Text("原作档位  ·  1 慢  /  10 快  ·  滑杆可自定")
          .font(Antique.type(14)).foregroundColor(Antique.ivory)
        LazyVGrid(columns:[GridItem(.adaptive(minimum:44),spacing:2)],spacing:2) {
          ForEach(1..<11,id:\.self) { level in
            let wait=speed.automaticWait(level)
            let selected=wait.map { Double($0)==value.wrappedValue } ??
              (level==shelf.prefs.textSpeed(for:shelf.readerFeatures))
            let hint=wait.map { "自动等待第\(level)档，\($0)毫秒" } ??
              (level==10 ? "文字第10档，立即显示":"文字第\(level)档")
            Button(String(level)) {
              if let wait { value.wrappedValue=Double(wait) }
              else { shelf.selectTextSpeed(level) }
            }
            .buttonStyle(ThirdNumberStyle(skin:skin,key:speed.slot(level),active:selected))
            .accessibilityIdentifier(identifier+"-preset-"+String(level))
            .accessibilityLabel(hint)
            .accessibilityAddTraits(selected ? .isSelected:[])
          }
        }
      }.padding(4).background(StoneBackdrop(skin:skin))
    }
  }

  private func toggle(_ label: String, _ binding: Binding<Bool>, option: String? = nil,
                      confirmation: ConfirmationKind? = nil, help: String? = nil) -> some View {
    let helpKey = help ?? confirmation.map { "confirm-"+$0.rawValue } ?? option ?? ""
    return HStack(spacing: 5) {
      Text(label).font(Antique.type(layout.phone ? 15 : 17))
        .foregroundColor(.white).lineLimit(2).minimumScaleFactor(0.73)
      Spacer(minLength: 0)
      let enabled = binding.wrappedValue
      let key=confirmation?.rawValue ?? option
      let face=skin.third ? ThirdInterface.settingFace(key,active:enabled) : nil
      let fallback=enabled ? "开":"关"
      let caption=face.map { skin.name($0,fallback) } ?? fallback
      let button = Button(caption) { binding.wrappedValue.toggle() }
      Group {
        if let face {
          button.buttonStyle(ThirdButtonStyle(skin:skin,key:face,active:enabled))
            .accessibilityIdentifier(confirmation.map { "confirm-option-"+$0.rawValue } ??
                                     "setting-option-"+(option ?? helpKey))
        } else if let confirmation {
          button.buttonStyle(OriginalCheckStyle(skin:skin,name:confirmation.rawValue,checked:enabled))
            .accessibilityIdentifier("confirm-option-"+confirmation.rawValue)
        } else if let option {
          // The mobile caption asks whether *unread* lines can be skipped.
          let state = option == "onlyRead" ? !enabled : enabled
          let slot = "option_" + option + (state ? "_on":"_off")
          button.buttonStyle(SourceButtonStyle(skin:skin,key:slot,
                                             columns:ControlFrame.optionColumns(option),selected:enabled))
            .accessibilityIdentifier("setting-option-"+option)
        } else {
          button.buttonStyle(SlateButtonStyle(active:enabled))
        }
      }
      .frame(width:65).accessibilityLabel(label)
      .accessibilityValue(caption)
      .accessibilityHint(skin.hintsByKey[helpKey]?.body ?? "")
    }.padding(.horizontal, 9).frame(minHeight: 48)
      .background(BrassBackdrop(skin: skin)).modifier(Beveled(metallic: true))
      .onHover { hint(helpKey,$0) }
  }

  private func control(
    _ label: String, _ binding: Binding<Double>,
    _ bounds: ClosedRange<Double> = 0...1, _ step: Double = 0.01,
    _ unit: String = "%", id: String? = nil, endpoints: SettingSlider.Endpoints = .none,
    reference: ListeningClip? = nil, commit: (() -> Void)? = nil
  ) -> some View {
    let value = binding.wrappedValue
    let identifier = id ?? "settings-" + label
    let display: String
    switch unit {
    case "pt": display = String(format: "%.0f pt", value)
    case "ms":
      if identifier=="text-interval", let level=shelf.prefs.textSpeed(for:shelf.readerFeatures) {
        display = level==10 ? "10 档 · 立即" : "原作 \(level) 档"
      } else { display = value == 0 ? "立即" : String(Int(value))+" ms" }
    case "×": display = shelf.prefs.rateLabel
    case "st": display = String(format: "%+.1f", value)
    default: display = "\(Int((value*100).rounded()))%"
    }
    let indicator = VStack(spacing: 0) {
      Text(label).font(Antique.type(layout.phone ? 14 : 16))
        .lineLimit(reference?.progressLabel == nil ? 1 : 2).minimumScaleFactor(0.67)
        .multilineTextAlignment(.center)
      HStack(spacing: 3) {
        if let reference {
          Image(systemName: shelf.soundingID == "!" + reference.key ? "speaker.wave.2.fill" : "play.fill")
            .font(.system(size: 11)).foregroundColor(Antique.gilt)
        }
        Text(display).font(.system(size: 13, weight: .medium, design: .monospaced))
          .lineLimit(1).minimumScaleFactor(0.75)
          .accessibilityIdentifier(identifier + "-value")
      }
    }
    .foregroundColor(.white).shadow(color: .black, radius: 0.6, x: 1, y: 1)
    .padding(.horizontal, 3)
    .frame(maxWidth: .infinity, minHeight: 46)
    .background(BrassBackdrop(skin: skin)).contentShape(Rectangle())
    let heading = Group {
      if let reference {
        Button {
          if reference.kind == .startup { previewMasterVoice() }
          else { shelf.previewReference(reference) }
        } label: { indicator }
          .buttonStyle(.plain)
          .accessibilityLabel("试听" + label + "原版样音")
          .accessibilityIdentifier(reference.sampleChannel.map { "reference-play-\($0)" } ?? "voice-preview")
          .accessibilityValue(Text(shelf.historyValue.isEmpty ? display : shelf.historyValue))
      } else {
        indicator
      }
    }
    let slider = SettingSlider(label: label, identifier: identifier, value: binding,
                               bounds: bounds, step: step, endpoints: endpoints, commit: commit, skin: skin)
      .tint(Antique.gilt)
    // The menu canvas is at least 568 points wide. Budget 242 per column,
    // preserving both 44-point endpoints and the live level on narrow phones.
    return HStack(spacing: 4) {
      heading.frame(width: layout.phone ? 80 : 114)
      slider
    }
    .padding(.trailing, 4)
    .onHover { hint(identifier,$0) }
    .background {
      if let field = skin.crop("settings2", 200, 185, 360, 36) {
        Image(uiImage: field).resizable()
      } else {
        Antique.deep
      }
    }
    .modifier(Beveled(metallic: true))
  }
}

/// Menu sprites are independent of the reader. Restart an interrupted sample
/// when the interval changes and release the task when leaving this panel.
@MainActor
private struct SettingsSpeedPreview: View {
  let skin: ClassicSkin
  let interval: Int
  let reduced: Bool
  @EnvironmentObject private var shelf: Shelf
  @Environment(\.accessibilityReduceMotion) private var accessibilityReduced
  @State private var frame = 1
  @State private var ticket = 0
  private var automatic: Bool { !reduced && !accessibilityReduced }
  private var request: String { "\(interval)-\(ticket)-\(automatic)-\(shelf.foreground)" }
  var body: some View {
    VStack(spacing:4) {
      if let source = skin.image("speedSample\(frame)") {
        Image(uiImage:source).resizable().scaledToFit()
          .frame(maxWidth:275,maxHeight:154).modifier(Beveled(metallic:true))
          .accessibilityElement(children:.ignore)
          .accessibilityLabel("预览帧 \(frame)")
          .accessibilityIdentifier("settings-speed-frame")
      }
      Button(automatic ? "重播预览" : "下一帧") {
        if automatic { ticket += 1 } else { frame = frame % 5 + 1 }
      }.buttonStyle(SlateButtonStyle()).frame(minHeight:44)
       .accessibilityIdentifier("settings-speed-replay")
    }
    .task(id:request) {
      guard automatic, shelf.foreground else { return }
      frame=1
      for n in 2...5 {
        let delay = max(500,min(2000,interval)) + (n == 2 ? 350 : 0)
        do { try await Task.sleep(nanoseconds:UInt64(delay)*1_000_000) } catch { return }
        guard !Task.isCancelled else { return }
        frame=n
      }
    }
  }
}

@MainActor
private struct InsertSample: View {
  @EnvironmentObject private var shelf:Shelf
  let line:Dialogue
  let sequence:FrameSequence
  @State private var sample:Int?
  @State private var scripted:FrameSpec?
  @State private var run=0
  var body:some View {
    VStack {
      GalleryImage(specification:scripted ?? FrameSpec(line,flags:shelf.engine?.cursor.flags ?? [:],step:sample),
                   thumbnail:false)
        .aspectRatio(shelf.canvas.aspect,contentMode:.fit)
      Button("按当前间隔预览") { run+=1 }
        .buttonStyle(SlateButtonStyle()).disabled(sample != nil || scripted != nil)
    }
    .task(id:run) {
      guard run>0 else { return }
      defer { sample=nil; scripted=nil }
      if let index=shelf.index, let plan=index.insertPlan(for:line) {
        let flags=shelf.engine?.cursor.flags ?? [:]
        let base=index.insertCanvas(plan,for:line,flags:flags)
        let timeline=InsertTimeline(plan:plan,motion:!shelf.prefs.reducedMotion,sequence:sequence)
        for phase in timeline.phases {
          guard !Task.isCancelled else { return }
          scripted=plan.frame(sequence,base:base,flags:flags,step:phase.step,shade:phase.shade)
          let ms=phase.duration(interval:Int(shelf.prefs.insertWait),automatic:true,skipping:false) ?? 0
          do { try await Task.sleep(nanoseconds:UInt64(ms)*1_000_000) } catch { return }
        }
        return
      }
      for (i,step) in sequence.steps.enumerated() {
        guard !Task.isCancelled else { return }
        sample=i
        let duration=Double(step.milliseconds)*shelf.prefs.insertWait/1000
        do { try await Task.sleep(nanoseconds:UInt64(duration*1_000_000)) } catch { return }
      }
    }
  }
}

