import SwiftUI
import UIKit

// The original replay command replaces one unavailable save cell. Chapter
// entries share readingMemory, so use the reader's resolved replay program.
@MainActor
extension Shelf {
  var sceneReturnKey: String? {
    guard !hidden, !stopped, !prefs.controlsConcealed, let skin = classic,
          let key = ThirdInterface.sceneReturn(third:skin.third,originalRecall:engine?.originalRecall == true),
          skin.contains(key) else { return nil }
    return key
  }

  fileprivate func requestSceneReturn(from ticket: UUID) {
    guard page == ticket, canRead, acceptsGamepadInput, sceneReturnKey != nil else { return }
    if prefs.confirm(.memory) { show(.sceneReturn) }
    else { endSession(.memory) }
  }

  fileprivate func answerSceneReturn(_ accepted: Bool, from ticket: UUID) {
    guard panel == .sceneReturn, page == ticket else { return }
    guard accepted, acceptsGamepadInput, sceneReturnKey != nil else { closePanel(); return }
    endSession(.memory)
  }
}

@MainActor
struct SceneReturnButton: View {
  @EnvironmentObject private var shelf: Shelf
  var body: some View {
    let ticket = shelf.page
    Button("返回") { shelf.requestSceneReturn(from:ticket) }
      .accessibilityLabel("退出回想，返回场景列表")
      .accessibilityIdentifier("reader-scene-return")
  }
}

@MainActor
struct SceneReturnPrompt: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  var body: some View {
    let ticket = shelf.page
    GameConfirm(skin:skin,operation:.memory,title:ConfirmationKind.memory.title + "？",
                detail:"返回场景列表，保留原有存档和阅读进度。",accept:"退出回想",
                confirm:{ shelf.answerSceneReturn(true,from:ticket) },
                cancel:{ shelf.answerSceneReturn(false,from:ticket) })
  }
}

@MainActor
struct OriginalPanels: View {
  @EnvironmentObject private var shelf: Shelf
  @EnvironmentObject private var pads: ReaderGamepads
  let skin: ClassicSkin
  let panel: ReaderPanel
  let layout: StageLayout
  var body: some View {
    if panel == .library || panel == .menu || panel == .chronicle || shelf.storyCredits { content }
    else {
      content.accessibilityAction(.escape) {
        guard shelf.panel == panel, !pads.cancelTopPrompt() else { return }
        shelf.closePanel()
      }
    }
  }
  private var content: some View {
    Group {
      switch panel {
      case .bookmarks: ClassicFiles(skin: skin)
      case .settings, .speakers:
        OriginalSettings(skin: skin, layout: layout, speakersOnly: panel == .speakers)
      case .menu: PlayMenu(skin: skin, layout: layout)
      case .sceneReturn: SceneReturnPrompt(skin:skin)
      case .readerHelp: ReadingAssistance(skin:skin,layout:layout)
      case .deskHelp: OriginalKeySheet(skin:skin,layout:layout)
      case .about: OriginalAbout(skin:skin,layout:layout)
      case .appearance: LiveOpacityPanel(skin:skin,layout:layout)
      case .history: OriginalHistory(skin: skin, layout: layout)
      case .library: OriginalLibrary(skin: skin, layout: layout)
      case .manage, .chronicle: Chronicle(skin: skin, layout: layout, management: panel == .manage)
      case .music: MusicRoom(skin: skin, layout: layout)
      case .gallery: GalleryRoom(skin: skin, layout: layout)
      case .credits:
        if shelf.storyCredits {
          OriginalSlideshow(skin:skin,keys:skin.creditPages,opening:false,completion:shelf.finishStoryCredits)
        } else {
          CreditsRoom(skin:skin)
        }
      case .works: EmptyView()
      }
    }
    .frame(width: layout.width, height: layout.height)
    .background(Color.black.opacity(panel == .appearance ? 0 : 0.52).contentShape(Rectangle()).onTapGesture {})
  }
}

/// Child and parent share one physical button stream. The ticket prevents
/// the parent from handling the same press that just dismissed its child.
@MainActor
struct LocalMenuKeys: ViewModifier {
    @EnvironmentObject private var pads: ReaderGamepads
    @State private var ticket = UUID()
    let panel: ReaderPanel
    let enabled: Bool
    let pages: Bool
    let receive: (ReadingPadButton) -> Void

    init(panel: ReaderPanel, enabled: Bool, pages: Bool = false,
         receive: @escaping (ReadingPadButton) -> Void) {
        self.panel = panel
        self.enabled = enabled
        self.pages = pages
        self.receive = receive
    }

    func body(content: Content) -> some View {
        content.background {
            if enabled {
                Color.clear.allowsHitTesting(false).accessibilityHidden(true)
                    .onAppear { pads.mountMenu(panel,id:ticket,pages:pages) }
                    .onChange(of:pages) { value in pads.setMenuPages(panel,id:ticket,pages:value) }
                    .onDisappear { pads.unmountMenu(panel,id:ticket) }
                    .onReceive(pads.presses) { event in
                        if enabled && event.0 == ticket { receive(event.1) }
                    }
                    .id(panel)
            }
        }
    }
}

/// The SwiftUI layer retains the original button art and key equivalents.
/// Touch and VoiceOver share one concrete hit region, including any padding.
@MainActor
private struct PromptHitTarget: UIViewRepresentable {
  let identifier: String
  let label: String
  let selected: Bool
  let submit: () -> Void
  @Environment(\.isEnabled) private var enabled

  init(_ identifier: String, label: String, selected: Bool, submit: @escaping () -> Void) {
    self.identifier=identifier
    self.label=label
    self.selected=selected
    self.submit=submit
  }

  final class HitButton: UIButton {
    var action: (() -> Void)?
    @objc func activateChoice() { action?() }
    override var isHighlighted: Bool {
      didSet { backgroundColor = isHighlighted ? UIColor.white.withAlphaComponent(0.16) : .clear }
    }
    override var intrinsicContentSize: CGSize {
      CGSize(width: UIView.noIntrinsicMetric,height:44)
    }
  }

  func makeUIView(context: Context) -> HitButton {
    let button=HitButton(frame:.zero)
    button.isAccessibilityElement=true
    button.isPointerInteractionEnabled=true
    button.addTarget(button, action:#selector(HitButton.activateChoice), for:.primaryActionTriggered)
    return button
  }

  func updateUIView(_ button:HitButton, context:Context) {
    button.isEnabled=enabled
    button.accessibilityIdentifier=identifier
    button.accessibilityLabel=label
    button.accessibilityTraits=selected ? [.button,.selected] : .button
    button.action=submit
  }

  static func dismantleUIView(_ button:HitButton, coordinator:()) {
    button.action=nil
  }
}

struct GameConfirm: View {
  @EnvironmentObject private var pads: ReaderGamepads
  @State private var padToken = UUID()
  @State private var padFocus = ConfirmationFocus()
  let skin: ClassicSkin
  var operation: ConfirmationKind? = nil
  let title: String
  let detail: String
  let accept: String
  let confirm: () -> Void
  let cancel: () -> Void
  var body: some View {
    let key = operation?.sourceDialog ?? "dlgConfirm"
    return ZStack {
      Color.black.opacity(0.65).contentShape(Rectangle()).onTapGesture { answer(false) }
        .accessibilityHidden(true)
      VStack(spacing: 0) {
        VStack(spacing: 7) {
          Text(title).font(Antique.type(21)).foregroundColor(Antique.ivory)
          Text(detail).font(Antique.type(15)).foregroundColor(.white)
            .lineLimit(2).multilineTextAlignment(.center)
        }
        .padding(12).frame(maxWidth: .infinity, minHeight: 84)
        .background {
          if let top = skin.crop(key,3,3,24,62) ?? skin.crop("dlgConfirm",3,3,24,62) {
            Image(uiImage: top).resizable()
          } else {
            Antique.night
          }
        }
        HStack(spacing: 12) {
          ZStack {
            Button(accept) { answer(true) }
              .buttonStyle(SourceButtonStyle(skin:skin,key:"dlgYes",columns:3))
              .keyboardShortcut(.defaultAction)
              .allowsHitTesting(false)
              .accessibilityHidden(true)
            PromptHitTarget("confirm",label:accept,selected:padFocus.selection == true) { answer(true) }
              .frame(minWidth:44,maxWidth:.infinity,minHeight:44,maxHeight:44)
          }
          ZStack {
            Button("取消") { answer(false) }
              .buttonStyle(SourceButtonStyle(skin:skin,key:"dlgNo",columns:3))
              .keyboardShortcut(.cancelAction)
              .allowsHitTesting(false)
              .accessibilityHidden(true)
            PromptHitTarget("cancel",label:"取消",selected:padFocus.selection == false) { answer(false) }
              .frame(minWidth:44,maxWidth:.infinity,minHeight:44,maxHeight:44)
          }
        }
        // Keep the focus outline outside both buttons' accessibility trees.
        // An overlay on the individual button inherited its identifier in iOS 26.
        .overlay {
          HStack(spacing: 12) {
            padRing(true)
            padRing(false)
          }
          .allowsHitTesting(false)
          .accessibilityHidden(true)
        }
        .padding(.horizontal, 26)
          .frame(height: 62)
          .background {
            if let left = skin.crop(key,0,72,46,88),
               let middle = skin.crop(key,225,72,12,88),
               let right = skin.crop(key,418,72,46,88) {
              HStack(spacing:0) {
                Image(uiImage:left).resizable().frame(width:27)
                Image(uiImage:middle).resizable()
                Image(uiImage:right).resizable().frame(width:27)
              }
            } else if let paper = skin.paper {
              Image(uiImage: paper).resizable(resizingMode: .tile)
            } else {
              Antique.ivory
            }
          }
      }.frame(maxWidth: 460)
        .modifier(Beveled(metallic: true))
    }
    .accessibilityElement(children:.contain)
    .accessibilityAddTraits(.isModal)
    .onAppear { padFocus = ConfirmationFocus(); pads.showPrompt(padToken) }
    .onDisappear { pads.hidePrompt(padToken) }
    .onReceive(pads.presses) { event in
      guard event.0 == padToken, let result = padFocus.press(event.1) else { return }
      if result { confirm() } else { cancel() }
    }
  }

  private func answer(_ choice: Bool) {
    guard let accepted = padFocus.submit(choice) else { return }
    if accepted { confirm() } else { cancel() }
  }

  private func padRing(_ answer: Bool) -> some View {
    RoundedRectangle(cornerRadius: 3)
      .strokeBorder(Antique.gilt, lineWidth: 3)
      .opacity(padFocus.selection == answer ? 1 : 0)
  }
}

@MainActor
struct ReadingHelp: View {
  @EnvironmentObject private var shelf: Shelf

  var body: some View {
    ScrollView {
      LazyVGrid(columns: [GridItem(.adaptive(minimum:236),spacing:12,alignment:.topLeading)],
                alignment:.leading,spacing:12) {
        tip("hand.tap", "轻点画面", shelf.prefs.singleClick
            ? "轻点前进一页。快进中轻点会停在当前台词。"
            : "文字还在显示时，先轻点显示整句，再点一次翻页。")
        tip("arrow.left.and.right", "翻页手势", shelf.prefs.swipes
            ? "向左滑前进一页，向右滑返回上一页。"
            : "滑动翻页已关闭，可在\(shelf.classic?.settingsTitle ?? "设置")中开启。")
        if shelf.classic != nil {
          tip("text.alignleft", "台词与回看", "在台词区域上下滑动翻阅长句。轻点台词打开回看，可重播指定的有声台词或回到当时的进度。")
          tip("eye.slash", "隐藏与存图", "隐字只收起对白。隐藏全部后可双指缩放，轻点恢复。存图按原始尺寸保存场景，不含台词和按钮。")
        }
        tip("speaker.wave.2", "重播配音", "优先重播当前台词。当前无声时，最近配音只取本段已读的有声台词。回看按钮始终对应所在行。")
        tip("play.fill", "自动阅读", shelf.prefs.doubleTapAuto
            ? "双击画面开关自动阅读。自动翻页会等配音结束，遇到需要选择的分支时暂停。"
            : "用自动按钮连续阅读。双击自动阅读已关闭。")
        if shelf.readerFeatures.forceSkipUnread == true {
          tip("forward.fill", "快进", (shelf.prefs.holdSkip ? "长按画面或按住 Control 可跳过未读内容。" : "按住 Control 可跳过未读内容。") +
              (shelf.prefs.skipUnread ? "按钮快进也能跳过未读。" : "按钮快进遇到未读会停止。"))
        } else {
          tip("forward.fill", "快进", (shelf.prefs.holdSkip ? "长按画面快进，松手停止。" : "长按快进已关闭。") +
              (shelf.prefs.skipUnread ? "允许跳过未读内容。" : "遇到未读内容会停止。"))
        }
        tip("bookmark", "保存进度", "当前进度自动保存。快速档独立保存，其他存档可按时间查找、改名或删除。")
        tip("keyboard", "外接键盘", "回车前进或暂停自动，方向键选中分支后按回车确认。A 自动，F 快进到下句，按住 Control 连续快进。R、Page Up 或 Shift + ↑ 打开回看。回看时上下逐条，左右翻页，回车返回。")
        let target = shelf.readerFeatures.messageWindowKeys == true ? "台词" : "界面"
        tip("gamecontroller", "外接手柄", "A 前进或暂停，B 收起或恢复" + target +
            "，X 打开或关闭回看。方向键可选中分支，A 确认。回看时上下逐条，左右翻页。确认框里先用左右键选择再按 A，B 取消。")
        tip("computermouse", "鼠标与隐藏", "在画面上向上滚动打开回看，向下滚动继续或确认选中的分支。右键、空格或 Esc 可收起或恢复" + target + "。")
        if let credit=shelf.index?.story.theme?.menu?["translationNotice"]?.clean {
          tip("text.book.closed", "中文底稿署名与原说明", credit)
        }
      }.padding(12)
    }.accessibilityIdentifier("reading-help")
  }

  private func tip(_ icon:String, _ title:String, _ detail:String) -> some View {
    VStack(alignment:.leading,spacing:5) {
      Label(title,systemImage:icon).font(.headline).foregroundColor(Antique.gilt)
      Text(detail).font(.callout).foregroundColor(Antique.ivory)
        .lineSpacing(3).fixedSize(horizontal:false,vertical:true)
    }.frame(maxWidth:.infinity,alignment:.leading).padding(12)
      .background(Color.black.opacity(0.36),in:RoundedRectangle(cornerRadius:8))
      .accessibilityElement(children:.combine)
  }
}

/// Changing the alpha here only affects the active reader layout. Keep the
/// editor and its return key visible even when all controls have zero alpha.
@MainActor
private struct LiveOpacityPanel: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  @State private var atBottom=false

  var body: some View {
    ZStack(alignment: atBottom ? .bottom : .top) {
      Color.clear.contentShape(Rectangle()).onTapGesture { shelf.closePanel() }
      VStack(spacing:2) {
        HStack(spacing:5) {
          GoldScript(text:shelf.prefs.marginText ? "边栏调节":"画内调节",size:17,spacing:2)
          Spacer(minLength:2)
          Button(atBottom ? "移到顶部":"移到底部") { atBottom.toggle() }.frame(width:88)
            .accessibilityIdentifier("live-opacity-move")
          Button("默认") { shelf.restorePlate() }.frame(width:66)
            .accessibilityIdentifier("live-opacity-reset")
          Button("返回") { shelf.closePanel() }.frame(width:66)
            .accessibilityIdentifier("live-opacity-back")
        }.buttonStyle(SlateButtonStyle(height:44,pointSize:15))
        slider("底板",\.frameOpacity,"plate")
        slider("外框",\.borderOpacity,"border")
        slider("按钮",\.buttonsOpacity,"buttons")
      }
      .padding(.horizontal,12).padding(.vertical,7)
      .frame(width:min(layout.width-28,464))
      .background(StoneBackdrop(skin:skin)).modifier(Beveled(metallic:true))
      .padding(.vertical,8)
    }
  }

  private func slider(_ name:String,_ key:WritableKeyPath<Preferences,Double>,_ suffix:String) -> some View {
    HStack(spacing:8) {
      Text(name).font(Antique.type(16)).foregroundColor(Antique.ivory)
      SettingSlider(label:name+"不透明度",identifier:"live-opacity-"+suffix,
                    value:shelf.bind(key),bounds:0...1,step:1.0/255,skin:skin)
        .tint(Antique.gilt)
      Text("\(Int((shelf.prefs[keyPath:key]*255).rounded()))/255")
        .font(.system(size:14).monospacedDigit()).foregroundColor(Antique.ivory)
        .frame(width:72,alignment:.trailing)
        .accessibilityIdentifier("live-opacity-"+suffix+"-value")
    }
  }
}

@MainActor
private struct ReadingAssistance: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  var body: some View {
    let titleEntry=skin.third && shelf.engine == nil && !shelf.menuInPath
    ZStack {
      Color.black.opacity(0.67).contentShape(Rectangle()).onTapGesture { shelf.closePanel() }
      VStack(spacing:0) {
        HStack(spacing:5) {
          GoldScript(text:"操作帮助",size:layout.phone ? 17:21,spacing:1)
          Spacer(minLength:0)
          if skin.contains("deskHelp") {
            Button("原版按键") { shelf.show(.deskHelp) }
              .accessibilityIdentifier("help-original")
          }
          if !titleEntry {
            Button("透明度") { shelf.show(.appearance) }
              .buttonStyle(SourceButtonStyle(skin:skin,key:"readerOpacity",family:.operation))
              .accessibilityIdentifier("help-opacity")
          }
          if skin.contains("aboutSheet") && skin.contains("aboutClose") {
            Button("版本信息") { shelf.show(.about) }
              .accessibilityIdentifier("help-about")
          }
          Button(titleEntry ? "返回标题":"返回菜单") { shelf.closePanel() }.accessibilityIdentifier("help-done")
        }
        .buttonStyle(FileButtonStyle(skin:skin))
        .padding(.horizontal,10).padding(.top,6)
        ReadingHelp()
      }
      .frame(width:min(layout.width*0.94,800),height:min(layout.height*0.91,540))
      .background(StoneBackdrop(skin:skin)).modifier(Beveled(metallic:true))
    }.accessibilityAddTraits(.isModal)
  }
}

@MainActor
private struct OriginalAbout: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  var body: some View {
    let width = min(layout.width-28,(layout.height-22)*1.78,560)
    let factor = width/356
    return ZStack {
      Color.black.opacity(0.73).contentShape(Rectangle()).onTapGesture { shelf.closePanel() }
      ZStack(alignment:.topLeading) {
        if let sheet = skin.image("aboutSheet") {
          Image(uiImage:sheet).resizable().accessibilityHidden(true)
        }
        Text(skin.name("aboutName",shelf.index?.story.title ?? ""))
          .font(Antique.type(18*factor))
          .frame(width:308*factor,alignment:.leading)
          .offset(x:24*factor,y:48*factor)
          .accessibilityIdentifier("about-name")
        Text(skin.name("aboutRights",""))
          .font(.system(size:12*factor))
          .frame(width:296*factor,alignment:.leading)
          .offset(x:36*factor,y:96*factor)
          .accessibilityIdentifier("about-rights")
        Button("确定") { shelf.closePanel() }
          .buttonStyle(SourceButtonStyle(skin:skin,key:"aboutClose",columns:3,pointSize:17))
          .frame(width:max(94,80*factor),height:44)
          .position(x:178*factor,y:166*factor)
          .accessibilityIdentifier("about-back")
      }
      .foregroundColor(.black).lineLimit(1).minimumScaleFactor(0.63)
      .frame(width:width,height:200*factor)
      .background(Antique.ivory)
      .shadow(radius:8)
    }.accessibilityAddTraits(.isModal)
  }
}

/// Both original layouts display the current state. The setting and the
/// reader control use the same persisted script flag.
struct ReaderInsertCommand {
  static let flag = 9993
  let active: Bool
  let sidebar: Bool
  let compact: Bool
  let enabled: Bool

  init(active: Bool, sidebar: Bool, width: CGFloat, manual: Bool, transitioning: Bool) {
    self.active = active
    self.sidebar = sidebar
    compact = width < 620
    enabled = manual && !transitioning
  }

  var key: String { ControlFrame.command(active ? "cutin_on" : "cutin_off", sidebar:sidebar) }
  var value: String { active ? "开" : "关" }
  var label: String { (compact ? "特写 " : "动态特写 ") + value }
}

@MainActor
private struct PlayMenu: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  @State private var confirm: ConfirmationKind?

  private func apply(_ kind:ConfirmationKind) {
    switch kind {
    case .cut,.rewind,.jump,.warp: shelf.navigate(kind)
    case .title,.exit,.memory: shelf.endSession(kind)
    case .save,.overwrite: shelf.save(Shelf.quickSlot)
    case .load: shelf.load(Shelf.quickSlot)
    default: break
    }
  }
  @State private var group: ReaderCommandGroup = .all

  private func edge(_ role:ReaderEdge) -> EdgeCommandStyle {
    EdgeCommandStyle(skin:skin,edge:role,pinned:shelf.prefs.pinCommandBar,
                     height:layout.phone ? 44:52,point:layout.phone ? 15:18)
  }

  @ViewBuilder
  private var dialogueControl: some View {
    let key = Button(shelf.dialogueHidden ? "显示台词" : "隐藏台词") {
      shelf.closePanelForAction()
      shelf.toggleDialogue()
    }
    if shelf.prefs.marginText && !skin.third {
      key.buttonStyle(edge(.dialogue))
    } else {
      key.buttonStyle(SourceButtonStyle(skin:skin,key:"readerWindow",family:.operation,
                                        selected:shelf.dialogueHidden))
    }
  }

  private var groupSelector: some View {
    HStack(spacing:4) {
      ForEach(ReaderCommandGroup.allCases) { target in
        Button(target.label) { group = target }
          .buttonStyle(CommandGroupTab(skin:skin,group:target,active:target == group))
          .accessibilityIdentifier("menu-tab-" + String(target.id))
          .accessibilityAddTraits(group == target ? .isSelected : [])
      }
    }.frame(width:layout.phone ? 210 : 256)
  }

  @ViewBuilder private var frameOverlay: some View {
    if let key = group.frame, let border = skin.crop(key,0,group.blankRow*40,160,40) {
      Image(uiImage:border).resizable(capInsets:EdgeInsets(top:4,leading:6,bottom:4,trailing:6))
        .mask(Rectangle().strokeBorder(lineWidth:4))
        .allowsHitTesting(false).accessibilityHidden(true)
    }
  }

  private func command(_ name:String) -> SourceButtonStyle {
    let key=skin.third ? (ThirdInterface.command(name) ?? "") :
      ControlFrame.command(name,sidebar:shelf.prefs.marginText)
    return SourceButtonStyle(skin:skin,key:key,
                      family:.operation,height:layout.phone ? 44:52,pointSize:layout.phone ? 15:18)
  }

  @ViewBuilder private func layerCommand(_ flag:Int) -> some View {
    if let item=shelf.index?.story.toggles?.first(where:{ $0.flag == flag }) {
      let binding=shelf.flagBinding(item)
      let active=binding.wrappedValue
      let slot=skin.third ? ThirdInterface.displaySlot(flag,active:active) :
        ControlFrame.layerCommand(flag,active:active,sidebar:shelf.prefs.marginText)
      if let key=slot,
         skin.contains(key) {
        let visible=skin.third ? ThirdInterface.Visibility(flag) : nil
        let value = visible.map { $0.shown(active) ? "有":"无" } ?? (active ? "开":"关")
        let title=visible?.title ?? item.label
        let ready = shelf.engine != nil && shelf.entrance == nil && shelf.authoredInsert == nil && shelf.pace == .manual
        Button(title + " " + value) {
          guard shelf.engine != nil, shelf.entrance == nil, shelf.authoredInsert == nil, shelf.pace == .manual else { return }
          shelf.toggleReaderDisplay(item)
        }
        .buttonStyle(SourceButtonStyle(skin:skin,key:key,family:.operation,
                                      height:layout.phone ? 44:52,pointSize:layout.phone ? 15:18))
        .disabled(!ready)
        .accessibilityIdentifier("menu-layer-"+String(flag))
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(value))
      }
    }
  }

  @ViewBuilder private var insertCommand: some View {
    if let setting = shelf.index?.story.toggles?.first(where: { $0.flag == ReaderInsertCommand.flag }) {
      let binding = shelf.flagBinding(setting)
      let control = ReaderInsertCommand(active:binding.wrappedValue, sidebar:shelf.prefs.marginText,
                                        width:layout.width, manual:shelf.pace == .manual,
                                        transitioning:shelf.entrance != nil)
      Button(control.label) {
        guard shelf.engine != nil, shelf.pace == .manual, shelf.entrance == nil else { return }
        binding.wrappedValue.toggle()
      }
      .buttonStyle(SourceButtonStyle(skin:skin,key:control.key,family:.operation,
                                     height:layout.phone ? 44:52,pointSize:layout.phone ? 15:18))
      .disabled(!control.enabled || shelf.engine == nil)
      .accessibilityLabel("动态特写")
      .accessibilityValue(Text(control.value))
      .accessibilityIdentifier("menu-cutin")
    }
  }

  private func request(_ kind:ConfirmationKind, quick:Bool=false) {
    if shelf.prefs.confirm(kind,quick:quick) { confirm=kind } else { apply(kind) }
  }
  private var chapterNavigation: Bool { shelf.index?.story.theme?.usesChapterNavigation == true }
  private var navigationActions: [ConfirmationKind] {
    chapterNavigation ? [.rewind, .cut, .jump] : [.rewind, .cut, .jump, .warp]
  }
  private func prompt(_ kind:ConfirmationKind) -> String {
    switch kind {
    case .save: return "写入快速档？"
    case .overwrite: return "覆盖快速档？"
    case .load: return "读取快速档？"
    default: return kind.title(chapters:chapterNavigation)+"？"
    }
  }
  private func summary(_ kind:ConfirmationKind) -> String {
    switch kind {
    case .save: return "保存到独立的快速档。"
    case .load,.overwrite: return shelf.slots[Shelf.quickSlot]?.clockText ?? "快速档"
    case .title,.memory,.exit: return "当前进度会自动归档。"
    case .rewind: return "回到这组剧情的开头，恢复进入时的分支状态。"
    case .cut: return chapterNavigation
      ? "跳至下一章开头。遇到需要手动选择的分支时停下。"
      : "跳至下一段。遇到需要你选择的分支时停下。"
    case .jump: return chapterNavigation
      ? "沿当前路线跳到下一处需要手动选择的分支。没有后续选项时停在结尾。"
      : "跳至下一处需要选择的分支或剧情停顿。"
    case .warp: return "跳至下一个重要节点。遇到需要你选择的分支时停下。"
    default: return "遇到选项时停下，略过的台词保留未读状态。"
    }
  }
  // Remove inactive buttons from the accessibility tree. Retaining only
  // the ScrollView and its measured extent also preserves the menu position.
  @State private var actionHeight: CGFloat = 0

  private var actionGrid: some View {
    let columns = Array(repeating: GridItem(.flexible(minimum: 44), spacing: 4), count: 4)
    return LazyVGrid(columns: columns, spacing: 2) {
      if group.includes(.game) {
        if shelf.engine?.originalRecall != true {
          Group {
            Button("存档") { shelf.showSlots(writing: true) }.buttonStyle(command("save")).accessibilityIdentifier("menu-saves")
            Button("读取存档") { shelf.showSlots(writing: false) }.buttonStyle(command("load")).accessibilityIdentifier("menu-load")
            Button("快速存档") {
              request(shelf.slots[Shelf.quickSlot] == nil ? .save:.overwrite, quick:true)
            }.buttonStyle(command("qsave")).accessibilityIdentifier("quick-save")
            Button("快速读取") { request(.load,quick:true) }
              .disabled(shelf.slots[Shelf.quickSlot] == nil).buttonStyle(command("qload")).accessibilityIdentifier("quick-load")
          }.disabled(shelf.engine?.manualSlotsLocked == true)
        }
      }
      if group.includes(.text) {
        Button("回看") { shelf.show(.history) }.buttonStyle(command("back")).accessibilityIdentifier("menu-history")
        Button("上页") { shelf.previousPage() }
          .disabled(!shelf.canGoBack)
        Button("自动") {
          shelf.closePanel()
          shelf.toggleAutomatic()
        }.buttonStyle(command("auto")).disabled(shelf.stopped)
        Button("快进") {
          shelf.closePanelForAction()
          shelf.beginSkip()
        }.buttonStyle(command("skip")).disabled(shelf.stopped)
        Button(shelf.line?.voice?.clean == nil && shelf.replayCue != nil ? "重播最近配音":"重播配音") {
          shelf.closePanelForAction()
          shelf.replay()
        }.disabled(shelf.replayCue == nil).buttonStyle(command("voice")).accessibilityIdentifier("menu-replay")
      }
      if group.includes(.extras) {
        Button("角色调音") { shelf.show(.speakers) }.accessibilityIdentifier("menu-speakers")
        if !skin.third { insertCommand }
      }
      if group.includes(.game) {
        Button(skin.settingsTitle) { shelf.show(.settings) }.buttonStyle(command("config")).accessibilityIdentifier("game-settings")
      }
      if group.includes(.extras) {
        if shelf.engine?.originalRecall != true {
          Button("章节目录") { shelf.show(.library) }.accessibilityIdentifier("menu-library")
          Button(skin.chronicleTitle) { shelf.show(.chronicle) }.accessibilityIdentifier("menu-chronicle")
        }
      }
      if group.includes(.extras) {
        Button(shelf.prefs.marginText ? "画面叠加" : "边栏台词") {
          shelf.toggleTextLayout()
          shelf.closePanel()
        }.buttonStyle(edge(.layout)).accessibilityIdentifier("text-placement")
        Button("存图") {
          shelf.closePanel()
          shelf.exportOriginal()
        }.disabled(shelf.exporting)
        dialogueControl.disabled(shelf.stopped).accessibilityIdentifier("menu-dialogue")
        Button("隐藏全部") {
          shelf.closePanelForAction()
          shelf.toggleHidden()
        }.disabled(shelf.stopped)
      }
      if group.includes(.text) {
        Button("倍速 " + shelf.prefs.rateLabel) { shelf.cycleSpeed() }.accessibilityIdentifier("menu-rate")
      }
      if group.includes(.game) {
        if shelf.engine?.originalRecall != true {
          Button("返回标题") { request(.title) }.buttonStyle(command("title")).accessibilityIdentifier("return-home")
        }
      }
      Button("继续游戏") { shelf.dismissPanels() }.buttonStyle(edge(.collapse)).accessibilityIdentifier("panel-done")
      if group.includes(.extras) {
        Button("界面调节") { shelf.show(.appearance) }
          .buttonStyle(SourceButtonStyle(skin:skin,key:"readerOpacity",family:.operation))
          .accessibilityIdentifier("live-opacity")
        Button("操作帮助") { shelf.show(.readerHelp) }.buttonStyle(edge(.help)).accessibilityIdentifier("menu-help")
        if skin.third {
          ForEach(ThirdInterface.displayFlags,id:\.self) { layerCommand($0) }
        } else {
          layerCommand(9991)
          layerCommand(9992)
        }
      }
      if group.includes(.game) {
        if shelf.engine?.originalRecall != true && !skin.tracks.isEmpty {
          Button("音乐鉴赏") { shelf.show(.music) }.buttonStyle(command("music")).accessibilityIdentifier("menu-music")
        }
        if shelf.engine?.originalRecall != true && !skin.catalogue.isEmpty {
          Button("图鉴") { shelf.show(.gallery) }.buttonStyle(command("picture")).accessibilityIdentifier("menu-gallery")
        }
      }
      if group.includes(.text) {
        if shelf.engine?.originalRecall != true {
          ForEach(navigationActions) { operation in
            Button(operation.title(chapters:chapterNavigation)) { request(operation) }.buttonStyle(command(operation.rawValue))
              .disabled((shelf.stopped && operation != .rewind) ||
                        shelf.engine?.permitsNavigation(operation) != true)
              .accessibilityIdentifier("nav-"+operation.rawValue)
          }
        }
      }
      if group.includes(.game) {
        if shelf.readingMemory {
          // A chapter opened independently also sets readingMemory.
          // Only an actual replay has a scene-list parent.
          let done = Button("退出回想") { request(.memory) }
          Group {
            if let key=ThirdInterface.sceneReturn(third:skin.third,originalRecall:shelf.engine?.originalRecall==true) {
              done.buttonStyle(SourceButtonStyle(skin:skin,key:key,family:.operation))
            } else { done }
          }.accessibilityIdentifier("end-recall")
        }
        if shelf.engine?.originalRecall != true {
          Button("结束本次游戏") { request(.exit) }.buttonStyle(command("exit")).accessibilityIdentifier("finish-session")
        }
      }
    }
    .buttonStyle(
      SlateButtonStyle(height: layout.phone ? 44 : 52, pointSize: layout.phone ? 15 : 18))
  }

  var body: some View {
    return ZStack {
      Color.black.opacity(0.1).contentShape(Rectangle()).onTapGesture { shelf.closePanel() }
      VStack(spacing: 3) {
        HStack {
          GoldScript(text: shelf.index?.story.title ?? "游戏菜单", size: layout.phone ? 17 : 21, spacing: 2)
            .lineLimit(1).minimumScaleFactor(0.66)
          Spacer(minLength:2)
          if shelf.panel == .menu && skin.contains("tabGroup1") { groupSelector }
          Spacer(minLength:2)
          Text(shelf.scene?.title(in:shelf.prefs.subtitles) ?? "").lineLimit(1)
            .font(Antique.type(16)).foregroundColor(.white)
        }.padding(.horizontal, 4).frame(height: skin.contains("tabGroup1") ? 44 : 33)
        ScrollView(showsIndicators:true) {
          if shelf.panel == .menu {
            actionGrid.background {
              GeometryReader { measured in
                Color.clear
                  .onAppear { actionHeight = measured.size.height }
                  .onChange(of: measured.size.height) { height in
                    if height > 0 { actionHeight = height }
                  }
              }
            }
          } else {
            Color.clear.frame(height: actionHeight).accessibilityHidden(true)
          }
        }.id(group.id)
          .frame(maxHeight:min(layout.height-75,layout.phone ? 320:390))
          .accessibilityIdentifier("menu-actions")
      }
      .padding(12).background(StoneBackdrop(skin: skin))
      .modifier(Beveled(metallic: true)).overlay(frameOverlay)
      .frame(width: min(layout.width * 0.90, 795))
      .allowsHitTesting(confirm == nil).accessibilityHidden(confirm != nil)
      if let which = confirm {
        GameConfirm(
          skin:skin,operation:which,title:prompt(which),detail:summary(which),accept:"确定"
        ) {
          apply(which)
          confirm = nil
        } cancel: {
          confirm = nil
        }
      }
    }.accessibilityAction(.escape) {
      if confirm != nil { confirm = nil }
      else { shelf.closePanel() }
    }
    .modifier(LocalMenuKeys(panel:.menu,enabled:skin.third && confirm == nil) { _ in
      if confirm == nil && shelf.panel == .menu { shelf.closePanel() }
    })
  }
}

@MainActor
private struct OriginalHistory: View {
  @EnvironmentObject private var shelf: Shelf
  @State private var viewport=HistoryViewport()
  @State private var lastScroll=0
  let skin: ClassicSkin
  let layout: StageLayout
  var body: some View {
    let rows = shelf.engine?.trail ?? []
    let current = shelf.transcriptLine
    let events=shelf.engine?.transcriptPositions(includeCurrent:current != nil) ?? []
    return ZStack {
      VStack(spacing: 0) {
        HStack {
          GoldScript(text: "台词回看", size: 19, spacing: 2)
          Text(shelf.historyFeedback).lineLimit(1).minimumScaleFactor(0.66)
            .font(Antique.type(15)).foregroundColor(.white)
            .accessibilityIdentifier("history-feedback").accessibilityValue(Text(shelf.historyValue))
          Spacer()
          Button("返回") { shelf.closePanel() }.buttonStyle(SlateButtonStyle(key:skin.third ? "historyReturn":"blue"))
            .frame(width: 80).accessibilityIdentifier("panel-done")
        }
        .padding(.leading, 10).background(StoneBackdrop(skin: skin))
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 0) {
              if events.isEmpty {
                Text("当前没有更早的台词。").foregroundColor(Antique.ivory).padding(23)
              }
              ForEach(events.indices, id: \.self) { position in
                let event=events[position]
                Group {
                  if let i=event.anchor {
                    if let choices = rows[i].labels(in:shelf.prefs.subtitles,index:shelf.index) {
                      let action = Button("回到选项 · " + choices.joined(separator: " / ")) { shelf.rewind(i) }
                      Group {
                        if rows[i].translatedMenu(shelf.index) != nil {
                          action.buttonStyle(FileButtonStyle(skin:skin,multiline:true))
                            .multilineTextAlignment(.leading)
                        } else {
                          action.buttonStyle(SlateButtonStyle())
                        }
                      }.accessibilityIdentifier("rewind-choice-\(i)")
                    } else if let line=shelf.index?.line(rows[i].lineID) {
                      historyRow(line,event)
                    }
                  } else if let current { historyRow(current,event) }
                }.id(position)
                  .onAppear { viewport.arrived(position) }.onDisappear { viewport.departed(position) }
              }
            }
          }
          .onAppear {
            lastScroll=shelf.historyScroll
            if let latest=events.indices.last { proxy.scrollTo(latest,anchor:.bottom) }
          }
          .onChange(of:shelf.historyScroll) { number in
            let delta=number &- lastScroll
            lastScroll=number
            let ids=Array(events.indices)
            if let target=viewport.target(delta,rows:ids,single:shelf.historySingleStep) {
              proxy.scrollTo(target,anchor:delta<0 ? .top : .bottom)
            }
          }
          .background {
            if let image = skin.crop("history", 5, 34, 975, 511) {
              Image(uiImage: image).resizable()
            } else {
              StoneBackdrop(skin: skin)
            }
          }
        }
      }
      .modifier(Beveled())
      .frame(
        width: layout.width, height: layout.height)
    }
  }

  private func historyText(_ line: Dialogue) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      let name = line.speaker(in: shelf.prefs.subtitles)
      if !name.isEmpty { GoldScript(text: name, size: 16, spacing: 1.5) }
      Text(line.primary(in: shelf.prefs.subtitles))
        .font(Font(shelf.prefs.dialogueTypeface(CGFloat(shelf.prefs.textSize))))
        .foregroundColor(.white)
        .readingGuide(line,language:shelf.prefs.subtitles,
                      font:shelf.prefs.dialogueTypeface(CGFloat(shelf.prefs.textSize)),tint:.white)
      if let second = line.secondary(in: shelf.prefs.subtitles) {
        Text(second).foregroundColor(Antique.ivory).font(.system(size: 15, design: .serif))
          .readingGuide(line,language:shelf.prefs.subtitles,secondary:true,
                        font:shelf.prefs.dialogueTypeface(15),tint:Antique.ivory)
      }
    }.multilineTextAlignment(.leading)
      .fixedSize(horizontal:false,vertical:true)
      .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
      .contentShape(Rectangle())
  }

  private func historyRow(_ line: Dialogue, _ event: ReaderCore.TranscriptPosition) -> some View {
    let offset=event.anchor
    let suffix=event.suffix
    let active = shelf.previewing && shelf.soundingID == line.id
    let preparing = shelf.previewing && shelf.spokenID == line.id &&
      shelf.playback == nil && shelf.playbackNote == nil && !active
    return HStack(spacing: 9) {
      if line.voice?.clean != nil {
        Button { shelf.replay(line) } label: { historyText(line) }
          .buttonStyle(.plain)
          .accessibilityIdentifier("history-line-" + suffix)
          .accessibilityHint("重播这句配音")
        Button { shelf.replay(line) } label: {
          HStack(spacing: 4) {
            Image(systemName: preparing ? "hourglass" : (active ? "speaker.wave.2.fill" : "play.fill"))
              .font(.system(size: 12))
            Text(preparing ? "准备中" : (active ? "重听" : "重播"))
              .lineLimit(1).minimumScaleFactor(0.74)
          }
        }
        .buttonStyle(BorderKeyStyle(skin:skin, key:skin.third ? "historyReplay":"dock_back",
            size:CGSize(width:layout.phone ? 80 : 102,height:layout.phone ? 50 : 56),
            active:active,gold:active))
        .contentShape(Rectangle())
        .accessibilityIdentifier("history-replay-" + suffix)
        .accessibilityLabel(preparing ? "正在准备配音" : (active ? "正在播放，点按从头重播" : "重播配音"))
      } else {
        historyText(line).accessibilityIdentifier("history-silent-" + suffix)
      }
      if let offset {
        Button("回退") { shelf.rewind(offset) }.buttonStyle(SlateButtonStyle())
          .frame(width: 63).accessibilityIdentifier("rewind-"+suffix)
      } else if event.copy > 0 {
        Color.clear.frame(width:63,height:1).accessibilityHidden(true)
      } else {
        Text("当前").font(Antique.type(16)).foregroundColor(Antique.gilt)
          .frame(width:63).accessibilityIdentifier("current-transcript")
      }
    }
    .padding(.vertical, 6).padding(.horizontal, 10)
    .overlay(alignment: .bottom) { Color.white.opacity(0.27).frame(height: 0.65) }
  }
}

@MainActor
private struct OriginalLibrary: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  private var directory = ChapterDirectory()

  init(skin: ClassicSkin, layout: StageLayout) {
    self.skin = skin
    self.layout = layout
  }

  @FocusState private var searching: Bool
  @State private var pending: SceneBook?
  private var supportsRecall: Bool { shelf.index?.recallGroups.isEmpty == false }
  private var inRecall: Bool { supportsRecall && shelf.recallGroup != nil }
  private var recalls: [RecallItem] {
    guard let index=shelf.index else { return [] }
    let query = directory.query
    return (index.story.theme?.recalls ?? []).filter { item in
      if let group=shelf.recallGroup?.clean, group != item.group { return false }
      if query.isEmpty || item.group.localizedCaseInsensitiveContains(query) ||
          String(item.number)==query { return true }
      return item.chapters.contains { chapter in
        guard let number=index.sceneNumbers[chapter] else { return false }
        return index.story.scenes[number].title(in:shelf.prefs.subtitles).localizedCaseInsensitiveContains(query)
      }
    }
  }
  private var groups: [String] {
    guard let index = shelf.index else { return ["全部"] }
    if !index.sections.isEmpty { return ["全部"] + index.sections + ["已读"] }
    return index.additionalPC == nil ? ["全部","已读"] : ["全部","主篇","追加篇","已读"]
  }
  private var scenes: [SceneBook] {
    guard let index = shelf.index else { return [] }
    let labels=groups
    let term = directory.query
    let group = directory.group
    return index.story.scenes.filter { scene in
      guard scene.listed(in: index, filter: directory.filter, query: term) else { return false }
      if group == 0 || !labels.indices.contains(group) { return true }
      if group == labels.count-1 { return scene.lines.contains { shelf.visited.contains($0.id) } }
      if !index.sections.isEmpty { return scene.section?.clean == labels[group] }
      let pc = index.entries[scene.id]
      let extra = pc.map { $0 >= (index.additionalPC ?? Int.max) } ?? false
      return group == 2 ? extra : !extra
    }
  }

  private func back() {
    if pending != nil { pending = nil }
    else if directory.selected != nil { directory.close() }
    else { shelf.closePanel() }
  }

  var body: some View {
    ZStack {
      OriginalBackground(skin: skin, key: "library")
      if let chapter = directory.selected {
        ChapterScenes(chapter: chapter, skin: skin, compact: layout.phone, focus: directory.focus,
                      startWithPages: directory.filter == .originals, routeSearch: directory.$routeSearch,
                      back: directory.close,
                      play: { directory.play($0, shelf: shelf) })
      } else {
        // A UIKit-backed text field can stay focusable under a SwiftUI overlay.
        // Remove the entire previous level while browsing one chapter's scenes.
        VStack(spacing: 4) {
          header
          if inRecall && skin.controls?.recallGroupSizes != nil { recallFilters }
          directoryGrid
        }.padding(.horizontal, layout.width * 0.036).padding(.vertical, 8)
          .accessibilityHidden(pending != nil)
          .allowsHitTesting(pending == nil)
      }
      if let chapter = pending {
        GameConfirm(
          skin: skin, title: "进入「\(chapter.title(in:shelf.prefs.subtitles))」？",
          detail: "将以新进度进入该章节。要接续已有分支，请读取存档。", accept: "进入"
        ) {
          shelf.beginChapter(chapter)
        } cancel: {
          pending = nil
        }
      }
    }
    .accessibilityAction(.escape) { back() }
  }

  private var header: some View {
    let all = shelf.index?.story.scenes ?? []
    let branches = all.contains(where: \.hasBranchRoutes)
    let pages = all.contains(where: \.hasOriginalPages)
    let compact = layout.width < 760
    return HStack(spacing: 4) {
      if supportsRecall {
        Button(inRecall ? "章节目录" : "原版回想") {
          searching = false
          shelf.recallGroup = inRecall ? nil : ""
          directory.group = 0
          directory.filter = .all
          directory.search = ""
        }
        .buttonStyle(FileButtonStyle(skin: skin)).frame(width: compact ? 83 : 103)
        .accessibilityIdentifier("recall-toggle")
      }
      if inRecall {
        Menu {
          Button("全部角色") { shelf.recallGroup = "" }
          ForEach(shelf.index?.recallGroups ?? [], id: \.self) { name in
            Button(name) { shelf.recallGroup = name }
          }
        } label: {
          Label(shelf.recallGroup?.clean ?? "全部角色", systemImage: "person.2.fill")
            .font(Antique.type(16)).lineLimit(1).minimumScaleFactor(0.77)
            .foregroundColor(Antique.ivory)
            .frame(minWidth: 108, minHeight: 44).padding(.horizontal, 6)
            .background(StoneBackdrop(skin: skin)).modifier(Beveled(metallic: true))
        }.accessibilityIdentifier("recall-groups")
      } else {
        if groups.count <= (compact ? 3 : 5) && !branches && !pages {
          ForEach(groups.indices, id: \.self) { i in groupButton(i) }
        } else {
          Menu {
            ForEach(groups.indices, id: \.self) { i in
              Button(groups[i]) { directory.group = i }
            }
          } label: {
            HStack(spacing: 4) {
              Text(groups.indices.contains(directory.group) ? groups[directory.group] : "全部")
                .font(Antique.type(16)).lineLimit(1).minimumScaleFactor(0.7)
              Image(systemName: "chevron.down").font(.caption)
            }
            .foregroundColor(Antique.ivory).frame(width: compact ? 84 : 112, height: 44)
            .background(StoneBackdrop(skin: skin)).modifier(Beveled(metallic: true))
          }.accessibilityIdentifier("chapter-groups")
        }
        if branches { scopeButton(.branches).frame(width: compact ? 53 : 74) }
        if pages { scopeButton(.originals).frame(width: compact ? 63 : 86) }
      }
      HStack(spacing: 0) {
        TextField(!inRecall && branches ? "搜索章节或选项" : "搜索章节", text: directory.$search)
          .foregroundColor(.white).font(Antique.type(compact ? 15 : 17))
          .accessibilityIdentifier("chapter-search")
          .textInputAutocapitalization(.never).disableAutocorrection(true)
          .focused($searching).submitLabel(.search).onSubmit { searching = false }
          .padding(.leading, 8).frame(minWidth: 83, minHeight: 44)
        if !directory.search.isEmpty {
          Button { directory.search = ""; searching = false } label: {
            Image(systemName: "xmark.circle.fill").foregroundColor(Antique.ivory)
              .frame(width: 44, height: 44).contentShape(Rectangle())
          }
          .buttonStyle(.plain).accessibilityLabel("清除搜索").accessibilityIdentifier("chapter-search-clear")
        }
      }.background(StoneBackdrop(skin: skin)).modifier(Beveled(inset: true))
      Button("返回", action: back)
        .buttonStyle(FileButtonStyle(skin: skin)).frame(width: compact ? 61 : 84)
        .accessibilityIdentifier("panel-done")
    }
  }

  private var recallFilters: some View {
    let names = shelf.index?.recallGroups ?? []
    let settings = shelf.index?.story
    let options = settings?.catalogueSwitches.filter { option in
      settings?.recallSwitches.contains { $0.flag == option.flag } == true
    } ?? []
    return HStack(spacing:5) {
      ScrollView(.horizontal,showsIndicators:false) {
        HStack(spacing:4) {
          ArtFilter(skin:skin,slot:nil,label:"全部",selected:shelf.recallGroup=="") { shelf.recallGroup="" }
          ForEach(names.indices, id: \.self) { i in
            let name = names[i]
            let key = skin.controls?.cells["recallGroup_\(i)"] != nil ? "recallGroup_\(i)" : "galleryGroup_\(i)"
            let slot = skin.controls?.key(key,with:shelf.controlFlags)
            ArtFilter(skin:skin,slot:slot,label:name,selected:shelf.recallGroup==name) {
              shelf.recallGroup=name
            }.accessibilityIdentifier("recall-group-\(i)")
          }
        }
      }
      if !options.isEmpty { GallerySwitches(skin:skin,options:options,slotFlags:shelf.controlFlags) }
    }.frame(minHeight:44,maxHeight:48)
  }

  private func scopeButton(_ scope: ChapterFilter) -> some View {
    let active = directory.filter == scope
    return Button(scope.title) {
      searching = false
      directory.toggle(scope)
    }
    .buttonStyle(FileButtonStyle(skin: skin, selected: active))
    .accessibilityIdentifier("chapter-" + scope.rawValue)
    .accessibilityAddTraits(active ? .isSelected : [])
    .accessibilityValue(active ? "已选" : "未选")
  }

  private var directoryGrid: some View {
    let items = inRecall ? [] : scenes
    let original = inRecall ? recalls : []
    return ScrollViewReader { proxy in
      ScrollView {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: layout.phone ? 235 : 292), spacing: 6)], spacing: 5) {
          if inRecall {
            ForEach(original) { item in recallRow(item).id(item.id) }
          } else {
            ForEach(items) { chapter in row(chapter).id(chapter.id) }
          }
        }
        if items.isEmpty && original.isEmpty {
          Text("没有匹配的章节").foregroundColor(Antique.ivory)
            .padding(14).background(StoneBackdrop(skin: skin))
        }
      }
      .scrollDismissesKeyboard(.immediately)
      .onAppear {
        if inRecall, let key = shelf.recallFocus { proxy.scrollTo(key, anchor: .center) }
        else if let restored = directory.restore(shelf: shelf) {
          if directory.selected == nil { proxy.scrollTo(restored, anchor: .center) }
        } else if let key = shelf.scene?.id { proxy.scrollTo(key, anchor: .center) }
      }
    }
  }

  private func recallRow(_ item: RecallItem) -> some View {
    let available=shelf.isRecallUnlocked(item)
    let titles=item.chapters.compactMap { key -> String? in
      guard let index=shelf.index, let n=index.sceneNumbers[key] else { return nil }
      return index.story.scenes[n].title(in:shelf.prefs.subtitles)
    }
    return Button { shelf.beginRecall(item) } label: {
      HStack(spacing:9) {
        if let key=skin.recallButton[item.id], skin.controls?.cells[key] != nil {
          ControlStamp(skin:skin,slot:key,selected:shelf.recallFocus==item.id)
            .frame(width:layout.phone ? 85:114,height:52)
        }
        VStack(alignment:.leading,spacing:3) {
          Text(item.group + "  " + String(format:"%02d",item.number))
            .font(Antique.type(14)).foregroundColor(Antique.gilt)
          Text(available ? titles.joined(separator:"  ›  ") : "未解锁")
            .font(Antique.type(layout.phone ? 16 : 18)).foregroundColor(.white)
            .lineLimit(2).minimumScaleFactor(0.8)
        }
        Spacer(minLength:2)
        Image(systemName:available ? "play.fill" : "lock.fill").foregroundColor(Antique.ivory).font(.system(size:15))
      }
      .padding(.horizontal,12).padding(.vertical,7).frame(minHeight:62)
      .background(StoneBackdrop(skin:skin,opacity:0.96))
      .modifier(Beveled(metallic:shelf.recallFocus==item.id)).contentShape(Rectangle())
    }.buttonStyle(OriginalPress()).disabled(!available)
      .opacity(available ? 1 : 0.72)
      .accessibilityIdentifier("recall-item-"+item.id)
  }

  private func groupButton(_ i: Int) -> some View {
    Button(groups[i]) { directory.group = i }
      .buttonStyle(FileButtonStyle(skin:skin,selected:directory.group == i))
      .accessibilityIdentifier("chapter-group-\(i)")
  }

  private func showScenes(_ chapter: SceneBook) {
    searching = false
    directory.open(chapter)
  }

  private func row(_ chapter: SceneBook) -> some View {
    let canRead = chapter.canStart(in: shelf.index)
    let visited = chapter.lines.reduce(0) { $0 + (shelf.visited.contains($1.id) ? 1 : 0) }
    let query = directory.query
    let match = query.isEmpty ? nil : chapter.routes?.first { $0.matchesDirectory(query) }
    let name = chapter.title(in: shelf.prefs.subtitles)
    return HStack(spacing: 3) {
      Button {
        searching = false
        if !canRead { showScenes(chapter) }
        else if shelf.slots[0] == nil || !shelf.prefs.confirm(.general) { shelf.beginChapter(chapter) }
        else { pending = chapter }
      } label: {
        VStack(alignment: .leading, spacing: 4) {
          Text(name).font(Antique.type(layout.phone ? 16 : 18))
            .foregroundColor(.white).lineLimit(2).minimumScaleFactor(0.74)
          if let match {
            Label(match.title(in:shelf.prefs.subtitles), systemImage: "arrow.triangle.branch")
              .font(.caption).lineLimit(shelf.prefs.subtitles == .both && match.titleJa?.clean != nil ? 2:1)
              .foregroundColor(Antique.gilt)
          } else if canRead {
            Text("已读 \(visited) / \(chapter.lines.count)")
              .font(.caption.monospacedDigit()).foregroundColor(Antique.gilt)
          }
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 59, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain).accessibilityIdentifier("chapter-start-" + chapter.id)
      if chapter.hasSceneDirectory {
        Button { showScenes(chapter) } label: {
          VStack(spacing: 2) {
            Text("场景").font(Antique.type(16))
            if chapter.hasOriginalPages {
              Text("含保留页").font(.caption2)
            } else if let count = chapter.routes?.count, count > 0 {
              Text("\(count) 条").font(.caption.monospacedDigit())
            }
          }
          .foregroundColor(Antique.ivory)
          .frame(width: layout.phone ? 66 : 78, height: 51)
          .background(BrassBackdrop(skin: skin)).modifier(Beveled(metallic: true))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(.trailing, 4)
        .accessibilityIdentifier("chapter-scenes-" + chapter.id)
        .accessibilityLabel(name + "，场景" + (chapter.hasOriginalPages ? "，含原作保留页" : ""))
      }
    }
    .background(StoneBackdrop(skin: skin, opacity: 0.96))
    .modifier(Beveled(metallic: shelf.scene?.id == chapter.id))
  }
}
