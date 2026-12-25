import SwiftUI

/// Keep a movable iPad window's title and rotated home edge outside both
/// side rails. A full-screen phone can still use the space around its sensor.
private struct ReaderSurface {
  let size:CGSize
  let safeAreaInsets:EdgeInsets

  init(_ size:CGSize, insets:EdgeInsets, pad:Bool, canvas:CanvasSpec) {
    self.size=size
    guard pad, size.width>0, size.height>0,
          insets.top>0 || insets.leading>0 || insets.trailing>0 else {
      safeAreaInsets=insets
      return
    }
    let whole=CGSize(width:size.width+insets.leading+insets.trailing,
                     height:size.height+insets.top+insets.bottom)
    let original=Playfield(whole,canvas:canvas,edge:max(insets.leading,insets.trailing),
                           bottom:insets.bottom,top:insets.top)
    safeAreaInsets=original.dock == .sides ? EdgeInsets() : insets
  }
}

/// Keep the stage in a landscape coordinate space even when the OS supplies a narrow window.
@MainActor
struct OriginalStage: View {
  @EnvironmentObject private var shelf: Shelf
  @EnvironmentObject private var pads: ReaderGamepads
  let skin: ClassicSkin
  @State private var splash: Int?
  @State private var launchKey: String?
  @State private var hasEntered = false
  @State private var guideVisible = false

  @State private var cameraRight = false

  var body: some View {
    GeometryReader { proxy in
      let area=ReaderSurface(proxy.size,insets:proxy.safeAreaInsets,
                             pad:UIDevice.current.userInterfaceIdiom == .pad,
                             canvas:shelf.engine == nil ? .standard : shelf.canvas)
      let insets = area.safeAreaInsets
      let screen = CGSize(width: area.size.width + insets.leading + insets.trailing,
                          height: area.size.height + insets.top + insets.bottom)
      let playing = shelf.engine != nil
      let field = readerField(screen,edge:max(insets.leading,insets.trailing),bottom:insets.bottom,top:insets.top)
      let layout = ReaderMargins(field, marginText: playing && shelf.prefs.marginText,
                                 cameraRight: cameraRight)
      ZStack {
        OriginalTrim(skin: skin, margins: layout)
        if playing {
          ClassicReader(skin: skin, margins: layout)
            .frame(width: layout.scene.width, height: layout.scene.height)
            .clipped()
            .position(x: layout.scene.midX + (screen.width - field.screen.width)/2,
                      y: layout.scene.midY + (screen.height - field.screen.height)/2)
            .allowsHitTesting(shelf.panel == nil && splash == nil)
            .accessibilityHidden(shelf.panel != nil || splash != nil)
          if layout.separate && !shelf.stopped && (shelf.panel == nil || shelf.panel == .appearance) && splash == nil {
            OutsideControls(skin: skin, margins: layout)
              .allowsHitTesting(shelf.panel == nil)
              .accessibilityHidden(shelf.panel != nil)
          }
        } else {
          let bottom = max(0,layout.scene.maxY - (screen.height-insets.bottom))
          inPanel(layout.scene, title:true) { art in
            if let picker = shelf.launchSelector {
              LaunchSelectorView(skin:skin,layout:art,spec:picker)
            } else {
              ClassicCover(skin:skin,layout:art,bottomInset:bottom) { guideVisible = true }
            }
          }
          .allowsHitTesting(shelf.panel == nil && splash == nil && !shelf.resumePrompt && !guideVisible)
          .accessibilityHidden(shelf.panel != nil || splash != nil || shelf.resumePrompt || guideVisible)
          if guideVisible {
            // The manual always occupies the safe window, independent of the title.
            let safe = StageLayout(area.size,aspect:max(1,area.size.width)/max(1,area.size.height))
            ReadingGuide(skin:skin,layout:safe) { guideVisible = false }
              .frame(width:area.size.width,height:area.size.height)
              .position(x:insets.leading+area.size.width/2,y:insets.top+area.size.height/2)
          }
        }
        // Keep the menu mounted underneath its subpanels. Returning restores
        // the same scroll offset on a compact landscape display.
        if shelf.menuInPath {
          let box = Playfield(screen, edge:max(insets.leading,insets.trailing), bottom:insets.bottom, top:insets.top)
          ZStack {
            Color.clear.contentShape(Rectangle()).onTapGesture {
              guard shelf.panel == .menu, !pads.cancelTopPrompt() else { return }
              shelf.closePanel()
            }
            inPanel(box.scene) { art in OriginalPanels(skin: skin, panel: .menu, layout: art) }
          }
          .frame(width:screen.width,height:screen.height)
          .allowsHitTesting(shelf.panel == .menu)
          .accessibilityHidden(shelf.panel != .menu)
          .opacity(shelf.panel == .menu ? 1 : 0)
        }
        if let panel = shelf.panel, panel != .works && panel != .menu {
          let box = Playfield(screen, edge:max(insets.leading,insets.trailing), bottom:insets.bottom, top:insets.top)
          inPanel(box.scene, editsText:panel == .bookmarks || panel == .library) { art in
            OriginalPanels(skin: skin, panel: panel, layout: art)
          }
        } else if shelf.resumePrompt, let prior = shelf.slots[0] {
          resumeQuestion(prior)
        } else if let page = splash {
          inPanel(layout.scene, interactive:false) { _ in
            if page == 4, let intro = skin.intro, let url = skin.introURL {
              FilmPlayer(film:intro,url:url) { splash = nil; shelf.endOpening() }
            } else { splashPage() }
          }
        }
      }
      .frame(width:screen.width, height:screen.height)
      .position(x:screen.width/2 - insets.leading, y:screen.height/2 - insets.top)
    }
    .environment(\.localArt, skin)
    .statusBarHidden(true)
    .onAppear {
      updateRotation()
      if !hasEntered && !shelf.resumePrompt && skin.original && shelf.engine == nil && skin.image("splash1") != nil {
        splash = 1
      } else if splash == nil {
        shelf.endOpening()
      }
      hasEntered = true
    }
    .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
      updateRotation()
      DispatchQueue.main.asyncAfter(deadline:.now() + 0.48) { updateRotation() }
    }
    .onChange(of: shelf.engine != nil) { entered in
      if entered {
        stopLaunchVoice()
        guideVisible = false
        splash = nil
      }
    }
    .onDisappear { stopLaunchVoice() }
  }

  private func readerField(_ screen:CGSize, edge:CGFloat, bottom:CGFloat, top:CGFloat) -> Playfield {
    #if targetEnvironment(simulator)
    if shelf.isDemo && shelf.engine != nil &&
        ProcessInfo.processInfo.arguments.contains("-CompactDockProof") {
      // Keep the test scene inside the real safe area, including the notch.
      return Playfield(CGSize(width:320,height:180),canvas:shelf.canvas)
    }
    #endif
    return Playfield(screen,canvas:shelf.engine == nil ? .standard : shelf.canvas,edge:edge,bottom:bottom,top:top)
  }

  private func updateRotation() {
    let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first {
      $0.activationState == .foregroundActive
    } ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    if let direction = scene?.interfaceOrientation, direction.isLandscape {
      cameraRight = direction == .landscapeLeft
    }
  }

  private func inPanel<V: View>(_ bounds: CGRect, interactive: Bool = true, title: Bool = false,
                                editsText: Bool = false,
                                @ViewBuilder content: (StageLayout) -> V) -> some View {
    let viewport = PanelViewport(bounds, interactive:interactive, title:title)
    let art = viewport.layout
    let panel = content(art).frame(width:art.width,height:art.height).clipped()
    return Group {
      // Keep the same parent across software-keyboard height changes.
      // Switching branches would recreate the panel and its text field.
      if viewport.scrolls || editsText {
        ScrollView([.horizontal,.vertical]) { panel }
      } else {
        panel
      }
    }
      .frame(width:viewport.visible.width, height:viewport.visible.height)
      .position(x:bounds.midX,y:bounds.midY)
  }

  private func resumeQuestion(_ save: Bookmark) -> some View {
    ZStack {
      Color.black.opacity(0.65)
      VStack(spacing:12) {
        GoldScript(text:"上次读到这里",size:23,spacing:3)
        Text(save.place?.clean ?? save.title)
          .font(Antique.type(17)).foregroundColor(Antique.ivory)
        Text(save.clockText)
          .font(.system(size:15).monospacedDigit()).foregroundColor(.white)
        Text(save.preview(in:shelf.prefs.subtitles,index:shelf.index))
          .font(Antique.type(15)).foregroundColor(.white)
          .multilineTextAlignment(.center).lineLimit(2)
        HStack(spacing:5) {
          if !save.cursor.ended && save.cursor.unavailable != true {
            Button("继续上次") { shelf.chooseResume(true) }.accessibilityIdentifier("resume-auto")
          }
          Button("重新开始") { shelf.chooseResume(false) }.accessibilityIdentifier("restart-new")
          Button("存档管理") { shelf.showSlots(writing:false) }.accessibilityIdentifier("archive-list")
          Button("标题") { if shelf.preserveSession() { shelf.resumePrompt = false } }
        }.buttonStyle(SlateButtonStyle())
      }
      .padding(15).background(StoneBackdrop(skin:skin))
      .modifier(Beveled(metallic:true)).frame(maxWidth:540)
    }.accessibilityAddTraits(.isModal)
  }

  private func playLaunchVoice(on page: Int) {
    // A weighted choice is made only when the logo cue is actually reached.
    guard let theme = shelf.index?.story.theme,
          page == (theme.launchTiming?.card ?? 3), launchKey == nil,
          let key = theme.launchVoices?.randomElement() else { return }
    launchKey = key
    shelf.playSystemVoice(key)
  }

  private func stopLaunchVoice() {
    guard let key = launchKey else { return }
    launchKey = nil
    if shelf.panel == nil, shelf.spokenID == "!" + key { shelf.stopAudition() }
  }

  private func splashPage() -> some View {
    let theme = shelf.index?.story.theme
    let count = theme?.launchTiming?.holdsMS.count ?? theme?.presentation?.openingMS.count ?? 3
    let keys = (0..<count).map { "splash\($0+1)" }
    return OriginalSlideshow(skin:skin,keys:keys,opening:true,onCard:{ page in
      playLaunchVoice(on:page)
    }) {
      stopLaunchVoice()
      if skin.introURL != nil && skin.intro != nil { splash = 4 }
      else { splash=nil; shelf.endOpening() }
    }
  }
}

/// Start choices use the original plate and hit areas. Only the answer is
/// committed to the new game, so returning here cannot change a prior save.
private struct LaunchSelectorView: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  let spec: ControlAtlas.LaunchChoice
  @State private var selected = 0
  @State private var plate: UIImage?
  @State private var pressed: UIImage?
  @State private var shown: Int?
  private var sx: CGFloat { layout.width / CGFloat(spec.width) }
  private var sy: CGFloat { layout.height / CGFloat(spec.height) }

  var body: some View {
    ZStack(alignment:.topLeading) {
      Antique.night
      if let plate {
        Image(uiImage:plate).resizable().frame(width:layout.width,height:layout.height)
          .accessibilityHidden(true)
      }
      if shown != selected {
        ProgressView().tint(.white).position(x:layout.width/2,y:layout.height/2)
      }
      ForEach(spec.items.indices,id:\.self) { item in
        selection(item)
      }
      Button("返回标题") { shelf.cancelLaunchSelection() }
        .buttonStyle(SlateButtonStyle(height:44,pointSize:16))
        .frame(width:max(94,144*sx)).offset(x:8,y:5)
        .accessibilityIdentifier("launch-cancel")
      let target = spec.confirm
      let width = max(90,CGFloat(target[2])*sx)
      let height = max(44,CGFloat(target[3])*sy)
      Button("开始游戏") { shelf.start(launchValue:selected) }
        .buttonStyle(SlateButtonStyle(height:height,pointSize:16))
        .frame(width:width,height:height)
        .position(x:min(layout.width-width/2-6,CGFloat(target[0]+target[2]/2)*sx),
                  y:max(height/2+5,CGFloat(target[1]+target[3]/2)*sy))
        .disabled(shown != selected)
        .accessibilityIdentifier("launch-confirm")
    }
    .frame(width:layout.width,height:layout.height)
    .accessibilityAddTraits(.isModal)
    .task(id:selected) {
      let requested = selected
      let option = spec.items[requested]
      let decoded = await skin.instructionImage(option.plate)
      guard !Task.isCancelled, selected == requested else { return }
      guard let decoded else {
        shelf.cancelLaunchSelection()
        shelf.showNote("服装选择画面读取失败")
        return
      }
      plate = decoded
      pressed = nil
      shown = requested
      let other = await skin.instructionImage(option.active)
      if !Task.isCancelled && selected == requested { pressed = other }
    }
  }

  private func selection(_ index: Int) -> some View {
    let item = spec.items[index]
    let on = selected == index
    let r = item.area
    let x = CGFloat(r[0]+r[2]/2)*sx
    let top = max(50,CGFloat(r[1])*sy)
    let width = max(44,CGFloat(r[2])*sx)
    let bottom = max(top+44,layout.height-5)
    return Button {
      guard !on else { return }
      shelf.haptic()
      selected = index
    } label: {
      VStack(spacing:0) {
        Spacer(minLength:0)
        Label(item.label,systemImage:on ? "checkmark.circle.fill" : "circle")
          .lineLimit(1).minimumScaleFactor(0.6).font(Antique.type(16))
          .foregroundColor(on ? Antique.gilt : .white)
          .frame(maxWidth:.infinity,minHeight:min(44,84*sy))
          .background(Antique.night.opacity(0.84)).modifier(Beveled(metallic:on))
      }
      .frame(width:width,height:bottom-top).contentShape(Rectangle())
    }
    .buttonStyle(PlateHighlight(image:shown == selected && !on ? pressed : nil,
        canvas:layout.size,x:x,y:(top+bottom)/2))
    .position(x:x,y:(top+bottom)/2)
    .accessibilityIdentifier("launch-option-\(index)")
    .accessibilityAddTraits(on ? .isSelected : [])
  }
}

private struct PlateHighlight: ButtonStyle {
  let image: UIImage?
  let canvas: CGSize
  let x,y: CGFloat
  @State private var hover = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.background {
      if let image, configuration.isPressed || hover {
        Image(uiImage:image).resizable().frame(width:canvas.width,height:canvas.height)
          .offset(x:canvas.width/2-x,y:canvas.height/2-y)
          .allowsHitTesting(false)
      }
    }.clipped().onHover { hover = $0 }
  }
}

private struct CoverEntry: Identifiable {
  let id: String
  let label: String
  let english: String
  let image: String
  init(_ id: String, _ label: String, _ english: String, _ image: String) {
    self.id = id
    self.label = label
    self.english = english
    self.image = image
  }
}

@MainActor
struct ClassicCover: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  let bottomInset: CGFloat
  let openGuide: () -> Void
  @State private var askRestart = false
  @State private var confirmRestart = false
  @State private var confirmEnd = false
  @State private var finishedSession = false

  private var mayContinue: Bool {
    guard let cursor = shelf.slots[0]?.cursor else { return false }
    return !cursor.ended && cursor.unavailable != true
  }

  private var entries: [CoverEntry] {
    var items: [CoverEntry] = []
    if mayContinue { items.append(CoverEntry("resume", "继续游戏", "Continue", "new")) }
    items.append(CoverEntry("new", "开始游戏", "New Game", "new"))
    items.append(CoverEntry("load", "读取存档", "Load Game", "load"))
    items.append(CoverEntry("settings", "游戏设定", "Configuration", "config"))
    items.append(CoverEntry("chapters", "年代记", "Chronicle", "chronicle"))
    if shelf.index?.additionalPC != nil {
      items.append(CoverEntry("extra", "追加篇", "Addition", "additional"))
    }
    if !mayContinue { items.append(CoverEntry("manage", "资源管理", "Library", "exit")) }
    return items
  }

  var body: some View {
    let items = entries
    let grid = CoverGrid(layout,profile:skin.cover,
                         entries:skin.third ? ThirdInterface.primaryTitle.count:items.count,bottomInset:bottomInset)
    return ZStack(alignment: .topLeading) {
      if let title = skin.title {
        Image(uiImage: title).resizable().scaledToFit()
          .frame(width: layout.width, height: layout.height)
          .allowsHitTesting(false)
          .accessibilityLabel(shelf.index?.story.title ?? "标题画面")
      } else {
        // The public simulator fixture has no user art.
        Color.black.allowsHitTesting(false)
        GoldScript(
          text: shelf.index?.story.title ?? "Fairies", size: layout.height * 0.12, spacing: 4
        )
        .position(x: layout.width * 0.29, y: layout.height * 0.23)
        .allowsHitTesting(false)
      }
      if skin.title != nil {
        HStack(spacing: 10) {
          GoldScript(
            text: shelf.index?.story.title ?? "", size: max(15, layout.height * 0.037), spacing: 4)
          GoldScript(
            text: shelf.index?.story.subtitle ?? "", size: max(10, layout.height * 0.019),
            spacing: 1, roman: true)
        }
        .position(x: skin.cover == nil ? layout.width * 0.294 : grid.x + grid.width / 2, y: grid.captionY)
        .allowsHitTesting(false)
      }
      if skin.third {
        titleActions(grid)
      } else {
        // There are at most six entries. Keeping them mounted avoids a lazy
        // container whose unshifted viewport can clip hits after a resize.
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
          let rect = grid.buttonFrame(at: index)
          Button {
            activate(item.id)
          } label: {
            VStack(spacing: 0) {
              GoldScript(
                text: skin.name(item.id, item.label), size: min(36, grid.row * (item.id == "load" ? 0.49 : 0.465)),
                spacing: layout.phone ? 3 : 9)
              GoldScript(
                text: item.english, size: max(10, grid.row * 0.215), spacing: 0.7,
                roman: true)
            }
            .frame(maxWidth: .infinity)
            .lineLimit(1)
            .minimumScaleFactor(0.65)
          }
          .buttonStyle(StripStyle(skin: skin, key: item.image, height: rect.height))
          .frame(width: rect.width, height: rect.height)
          .contentShape(Rectangle())
          .accessibilityIdentifier(item.id == "new" ? "start" : item.id)
          .accessibilityLabel(skin.name(item.id, item.label))
          .position(x: rect.midX, y: rect.midY)
        }
        if !skin.guide.isEmpty {
          Button {
            openGuide()
          } label: {
            GoldScript(text:"操作说明",size:max(16,min(24,grid.row*0.40)),spacing:3)
              .frame(maxWidth:.infinity,minHeight:44)
          }
          .buttonStyle(StripStyle(skin:skin,key:"manual",height:grid.guideHeight))
          .frame(width:layout.width*0.263, height:grid.guideHeight)
          .contentShape(Rectangle())
          .accessibilityIdentifier("show-guide")
          .position(x:layout.width*0.826, y:grid.guideY)
        }
      }
      if confirmRestart {
        GameConfirm(skin:skin,operation:.general,title:"从头开始？",
                    detail:"当前进度会先单独归档，已有存档都会保留。",accept:"开始游戏") {
          confirmRestart=false
          shelf.start()
        } cancel: { confirmRestart=false }
      } else if confirmEnd {
        GameConfirm(skin:skin,operation:.exit,title:"结束本次游戏？",
                    detail:"进度和已有存档都会保留。",accept:"结束") {
          confirmEnd=false
          endTitleSession()
        } cancel: { confirmEnd=false }
      } else if finishedSession {
        ZStack {
          Antique.night
          Button("返回标题") {
            finishedSession=false
            shelf.returnHome()
          }.buttonStyle(ThirdButtonStyle(skin:skin,key:"dock_title"))
            .frame(width:190).accessibilityIdentifier("wake-title")
        }
        .accessibilityAddTraits(.isModal)
      }
    }
    .frame(width: layout.width, height: layout.height)
    .alert("从头开始？", isPresented: $askRestart) {
      Button("取消", role: .cancel) {}
      Button("开始游戏") { shelf.start() }
    } message: {
      Text("当前进度会先单独归档，已有存档都会保留。")
    }
  }

  private func titleActions(_ grid:CoverGrid) -> some View {
    let side=ThirdInterface.TitleLayout(layout,grid:grid,canResume:mayContinue,
                                        extra:shelf.index?.additionalPC != nil)
    return ZStack(alignment:.topLeading) {
      ForEach(ThirdInterface.primaryTitle.indices,id:\.self) { index in
        let role=ThirdInterface.primaryTitle[index]
        let action=ThirdInterface.titleAction(role)
        let text=skin.name(role,ThirdInterface.titleFallback(role))
        let rect=grid.buttonFrame(at:index)
        Button(text) { activate(action) }
          .buttonStyle(ThirdButtonStyle(skin:skin,key:role,height:grid.row,point:min(27,grid.row*0.40)))
          .frame(width:rect.width,height:rect.height)
          .contentShape(Rectangle())
          .accessibilityIdentifier(role=="new" ? "start":action)
          .position(x:rect.midX,y:rect.midY)
      }
      ForEach(side.actions.indices,id:\.self) { index in
        let key=side.actions[index]
        let frame=side.rects[index]
        let caption=skin.name(key,ThirdInterface.titleFallback(key))
        Button(caption) { activate(key) }
          .buttonStyle(ThirdButtonStyle(skin:skin,key:key,height:frame.height,point:min(23,frame.height*0.39)))
          .frame(width:frame.width,height:frame.height)
          .contentShape(Rectangle())
          .accessibilityIdentifier(key=="manual" ? "show-guide":key)
          .position(x:frame.midX,y:frame.midY)
      }
    }
    .frame(width:layout.width,height:layout.height,alignment:.topLeading)
    .allowsHitTesting(!confirmRestart && !confirmEnd && !finishedSession)
    .accessibilityHidden(confirmRestart || confirmEnd || finishedSession)
  }

  private func endTitleSession() {
    guard shelf.preserveSession() else { return }
    shelf.endSession(.exit)
    finishedSession=true
  }

  private func activate(_ id: String) {
    shelf.haptic()
    switch id {
    case "resume":
      if skin.third { shelf.chooseResume(true) } else { shelf.load(0) }
    case "new":
      if mayContinue && shelf.prefs.confirm(.general) {
        if skin.third { confirmRestart=true } else { askRestart=true }
      } else { shelf.start() }
    case "extra": if let pc = shelf.index?.additionalPC { shelf.start(pc) }
    case "load": shelf.showSlots(writing: false)
    case "chapters": shelf.show(.chronicle)
    case "settings": shelf.show(.settings)
    case "manage": shelf.show(.manage)
    case "exit": if shelf.prefs.confirm(.exit) { confirmEnd=true } else { endTitleSession() }
    case "manual": if skin.guide.isEmpty { shelf.show(.readerHelp) } else { openGuide() }
    default: break
    }
    // SwiftUI Button calls activate only on a completed activation. Start
    // the cue after scene teardown, so an immediate stopAll cannot eat it.
    if skin.third { shelf.playTitleEffect(for:id) }
  }
}

/// Use each source row's own edges and pressed state. Only the lettered centre is replaced.
struct StripStyle: ButtonStyle {
  let skin: ClassicSkin
  let key: String
  let height: CGFloat
  @State private var hovered = false
  func makeBody(configuration: Configuration) -> some View {
    let manual = key == "manual"
    let x = (configuration.isPressed ? 1 : (hovered ? 2 : 0)) * (manual ? 496 : 696)
    return configuration.label
      .frame(height: height * 0.89)
      .background {
        if manual, let a = skin.crop(key,x,0,52,56), let b = skin.crop(key,x+452,0,44,56) {
          GeometryReader { box in
            HStack(spacing:0) {
              Image(uiImage:a).resizable().frame(width:box.size.width*0.17)
              StoneBackdrop(skin:skin)
              Image(uiImage:b).resizable().frame(width:box.size.width*0.17)
            }
          }
        } else if let left = skin.crop(key, x, 0, 202, 56),
          let centre = skin.crop(key, x + 202, 0, 14, 56),
          let right = skin.crop(key, x + 426, 0, 270, 56)
        {
          GeometryReader { geo in
            HStack(spacing: 0) {
              Image(uiImage: left).resizable().frame(width: geo.size.width * 0.287)
              Image(uiImage: centre).resizable().frame(width: geo.size.width * 0.332)
              Image(uiImage: right).resizable().frame(width: geo.size.width * 0.381)
            }
          }
        } else {
          StoneBackdrop(skin: skin)
        }
      }
      .overlay(alignment: .top) { Color.white.opacity(0.36).frame(height: 0.7) }
      .overlay(alignment: .bottom) { Color.black.opacity(0.73).frame(height: 1) }
      .frame(height: max(44, height))
      .contentShape(Rectangle()).onHover { hovered = $0 }
  }
}
