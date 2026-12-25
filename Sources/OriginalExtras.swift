import SwiftUI
import UIKit

// MARK: - Chronicle navigation and layout

private enum StaffDestination: Equatable {
  case chronicle, list, page(Int)

  mutating func enter(_ menu: StaffMenuSpec?) {
    if self == .chronicle && menu != nil { self = .list }
  }

  mutating func select(_ index: Int, in menu: StaffMenuSpec) {
    if self == .list && menu.items.indices.contains(index) { self = .page(index) }
  }

  mutating func back() {
    switch self {
    case .page: self = .list
    case .list, .chronicle: self = .chronicle
    }
  }
}

private struct ChronicleMetrics {
  let header: CGFloat
  let gap: CGFloat
  let row: CGFloat
  let scroll: Bool

  init(height: CGFloat, hasMessages: Bool, hasTips: Bool = false, hasMaintenance: Bool = false) {
    let count: CGFloat = 5 + (hasMessages ? 1 : 0) + (hasTips ? 1 : 0) + (hasMaintenance ? 1 : 0)
    header = max(45, height * 0.105)
    let spare = (height - header - 5 - count * 44) / (count - 1)
    gap = max(1, min(height * 0.009, spare))
    let available = (height - header - 5 - gap * (count - 1)) / count
    row = max(44, min(90, height * 0.135, available))
    scroll = available < 44 - 0.001
  }
}

/// The two original states share a full 1280 x 720 surface. The interactive
/// rectangle is expressed in source pixels, including its last column and row.
private struct ChronicleTipsBoard {
  let sheet: CGSize
  let back: CGRect

  static func available(_ region: [Int]?, normal: Bool, active: Bool) -> Bool {
    guard normal, active, let region, region.count == 4 else { return false }
    return region[0] >= 0 && region[0] < region[2] && region[2] < 1280 &&
      region[1] >= 0 && region[1] < region[3] && region[3] < 720
  }

  init?(in size: CGSize, region: [Int]) {
    guard Self.available(region, normal:true, active:true), size.width.isFinite, size.height.isFinite,
          size.width > 0, size.height > 0 else { return nil }
    let scale = min(size.width / 1280, size.height / 720)
    let board = CGSize(width:1280 * scale, height:720 * scale)
    func interval(_ a:Int, _ b:Int, within limit:CGFloat) -> (CGFloat,CGFloat) {
      let middle = CGFloat(a + b + 1) * scale * 0.5
      let extent = min(limit, max(44, CGFloat(b - a + 1) * scale))
      return (min(max(0, middle - extent / 2), limit - extent), extent)
    }
    let (x,w) = interval(region[0],region[2],within:board.width)
    let (y,h) = interval(region[1],region[3],within:board.height)
    sheet = board
    back = CGRect(x:x, y:y, width:w, height:h)
  }
}

private enum RegistrationAction: Equatable {
  case unlock, reset, confirmReset

  /// Ignore repeated taps delivered after the dialog has already changed.
  func confirm(_ pending: inout RegistrationAction?) -> Bool? {
    guard pending == self else { return nil }
    if self == .reset { pending = .confirmReset; return nil }
    pending = nil
    return self == .unlock
  }

  func prompt(includesRecall: Bool) -> (title: String, detail: String, accept: String) {
    let scope = includesRecall ? "图鉴和回想" : "图鉴"
    switch self {
    case .unlock:
      return ("开放全部\(scope)？", "本作的\(scope)将全部开放。存档和阅读进度会保留。", "全部开放")
    case .reset:
      return ("重置\(scope)？", "重置后需要重新收集本作的\(scope)。", "继续")
    case .confirmReset:
      return ("确定重置\(scope)？", "将清除本作\(scope)的全部登记。存档和阅读进度会保留。", "确定重置")
    }
  }
}

/// Keep the original board intact. In a narrow window move Back out of the
/// plate before it would overlap a tile. Only scroll below the 44-pt limit.
private struct StaffBoard {
  let scale: CGFloat
  let detachedBack: Bool
  var width: CGFloat { 1280 * scale }
  var height: CGFloat { 720 * scale }
  var back: CGRect { Self.backRect(scale) }

  init(size: CGSize, menu: StaffMenuSpec) {
    let fit = min(size.width / 1280, size.height / 720)
    let target = Self.backRect(fit)
    detachedBack = fit < 44.0 / 240 || menu.items.contains {
      Self.tileRect($0, fit).intersects(target)
    }
    scale = detachedBack ? max(44.0 / 240, min(fit, (size.height - 44) / 720)) : fit
  }

  func tile(_ item: StaffMenuSpec.Item) -> CGRect { Self.tileRect(item, scale) }

  private static func tileRect(_ item: StaffMenuSpec.Item, _ factor: CGFloat) -> CGRect {
    CGRect(x: CGFloat(item.x) * factor, y: CGFloat(item.y) * factor,
           width: 256 * factor, height: 240 * factor)
  }

  private static func backRect(_ factor: CGFloat) -> CGRect {
    let width = max(76, 152 * factor), height = max(44, 56 * factor)
    return CGRect(x: min(1280 * factor - width, 1188 * factor - width / 2),
                  y: max(0, 44 * factor - height / 2), width: width, height: height)
  }
}

// MARK: - Chronicle views

@MainActor
struct Chronicle: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  let management: Bool
  @State private var showFilm = false
  @State private var standing = false
  @State private var showingTips = false
  @State private var registrationAction: RegistrationAction?
  @State private var destination = StaffDestination.chronicle
  private var menu: StaffMenuSpec? { management ? nil : skin.staffMenu }
  private var hasTips: Bool {
    !management && ChronicleTipsBoard.available(skin.controls?.tipsReturn,
      normal:skin.contains("chronicleTips"), active:skin.contains("chronicleTipsActive"))
  }
  private var hasMaintenance: Bool {
    !management && shelf.hasRecallLedger && skin.controls?.pictureRegister != nil
  }
  private var metrics: ChronicleMetrics {
    ChronicleMetrics(height:layout.height, hasMessages:menu != nil, hasTips:hasTips, hasMaintenance:hasMaintenance)
  }
  private var barWidth: CGFloat { min(113, max(44, (layout.width - 20) / 3)) }

  var body: some View {
    if showingTips, hasTips, let region=skin.controls?.tipsReturn {
      ChronicleTips(skin:skin,region:region) { showingTips = false }
    } else if destination != .chronicle, let menu {
      StaffMessages(skin: skin, layout: layout, menu: menu, destination: $destination)
        .onAppear { shelf.setStaffMenuMusic(active: true) }
        .onDisappear { shelf.setStaffMenuMusic(active: false) }
    } else {
      chronicle
    }
  }

  private var chronicle: some View {
    ZStack {
      OriginalBackground(skin: skin, key: "extras")
      VStack(spacing: 0) {
        HStack(spacing: 4) {
          if management {
            GoldScript(text: "资源管理", size: 20).padding(7).background(StoneBackdrop(skin: skin))
          }
          if !management && skin.introURL != nil {
            Button("片头回放") { showFilm = true }
              .buttonStyle(FileButtonStyle(skin:skin)).frame(width:barWidth)
              .accessibilityIdentifier("replay-intro")
          }
          if !management && (!skin.cast.isEmpty || skin.portraitAtlas != nil) {
            Button("立绘鉴赏") { standing = true }
              .buttonStyle(FileButtonStyle(skin:skin)).frame(width:barWidth)
              .accessibilityIdentifier("show-cast")
          }
          Spacer(minLength: 0)
          Button("返回") { shelf.closePanel() }
            .buttonStyle(FileButtonStyle(skin: skin)).frame(width: management ? 93 : min(93, barWidth))
            .accessibilityIdentifier("panel-done")
        }
        .padding(.trailing,7)
        .padding(.leading, management ? 0 : min(layout.width * 0.33, max(0, layout.width - 360)))
        .frame(height: metrics.header)
        Spacer(minLength: 1)
        if management {
          ScrollView(.vertical) {
            manager.frame(maxWidth: .infinity)
          }.frame(maxHeight: min(316, layout.height - 54))
        } else if metrics.scroll {
          ScrollView(.vertical) { entries.frame(maxWidth: .infinity) }
        } else { entries }
        Spacer(minLength: 4)
      }
      .accessibilityHidden(showFilm || standing || registrationAction != nil)
      .allowsHitTesting(!showFilm && !standing && registrationAction == nil)
      .accessibilityAction(.escape) {
        if registrationAction != nil { registrationAction = nil }
        else if !showFilm && !standing { shelf.closePanel() }
      }
      .modifier(LocalMenuKeys(panel:.chronicle,enabled:skin.third && !management &&
                               !standing && !showFilm && registrationAction == nil) { _ in
        if !standing && !showFilm && registrationAction == nil { shelf.closePanel() }
      })
      if let action = registrationAction, hasMaintenance {
        RegistrationPrompt(skin:skin,action:action,includesRecall:true,selection:$registrationAction) {
          shelf.setGalleryUnlocked($0)
        }
      }
      if showFilm, let intro = skin.intro, let url = skin.introURL {
        FilmPlayer(film:intro,url:url) { showFilm = false }
      }
      if standing {
        if let atlas = skin.portraitAtlas {
          IndexedPortraitRoom(skin:skin,layout:layout,atlas:atlas) { standing = false }
        } else {
          PortraitRoom(skin:skin,layout:layout) { standing = false }
        }
      }
    }
  }

  private var entries: some View {
    VStack(spacing: metrics.gap) {
      entry("图鉴", "Gallery", "extrasArt", "album") { shelf.show(.gallery) }
      entry("音乐鉴赏", "Music", "extrasMusic", "music") { shelf.show(.music) }
      entry(skin.third ? "原版回想" : "章节回想", "Memory", "extrasRead", "chapters-index") { shelf.show(.library) }
      if hasTips {
        entry("攻略提示", "Tips", "extrasTips", "chronicle-tips") { showingTips = true }
      }
      if hasMaintenance {
        HStack(spacing: 6) {
          entry("全部开放", "Full Open", "extrasOpen", "chronicle-unlock-all") { registrationAction = .unlock }
          entry("重置登记", "Reset", "extrasReset", "chronicle-reset") { registrationAction = .reset }
        }
      }
      entry("制作人员", "Staff", "extrasStage", "staff") { shelf.show(.credits) }
      if let menu {
        entry("制作组留言", "Messages", menu.entry, "staff-messages") { destination.enter(menu) }
      }
      entry("资源管理", "Library", "extrasMusic", "manage-works") { shelf.show(.manage) }
    }.frame(width: layout.width * 0.8)
  }

  private var manager: some View {
    VStack(spacing: 5) {
      Text(shelf.index?.story.title ?? "").font(Antique.type(22)).foregroundColor(Antique.ivory)
      if let index = shelf.index {
        Text("已收录 \(index.availableCount) 章　·　\(index.positions.count) 句")
          .font(.system(size: 16, design: .serif)).foregroundColor(.white)
        Text("日语原声 \(index.speechKeys.count) 条　·　中文录音 \(index.chineseClips.count) 条")
          .font(.system(size: 15, design: .serif)).foregroundColor(.white)
      }
      HStack(spacing: 4) {
        Button("导入资源包") {
          shelf.requestImport()
        }.accessibilityIdentifier("update-pack")
        Button("重新载入") {
          Task { await shelf.reload() }
        }
        if shelf.paths?.catalog.works.isEmpty == false {
          Button("切换作品") { shelf.show(.works) }
        }
      }.buttonStyle(FileButtonStyle(skin: skin)).disabled(shelf.isDemo)
      HStack(spacing: 4) {
        Button("导出存档") { shelf.transferSaves() }.accessibilityIdentifier("export-saves")
        Button("导入存档") { shelf.requestSaveImport() }.accessibilityIdentifier("import-saves")
        Button("读取设置") { shelf.readSettings() }.accessibilityIdentifier("read-settings")
      }.buttonStyle(FileButtonStyle(skin: skin)).disabled(shelf.isDemo)
      Text(shelf.fileReport ?? "在「文件」的「游戏数据」中编辑设置.json、备份存档。导入 .vnsave 只会新增存档。资源包使用 .ffpack。")
        .accessibilityIdentifier("files-report")
        .font(.footnote).foregroundColor(Antique.ivory)
        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
    }
    .padding(15).background(StoneBackdrop(skin: skin)).modifier(Beveled(metallic: true))
    .frame(width: min(640, layout.width * 0.86))
  }

  private func entry(
    _ label: String, _ latin: String, _ key: String, _ id: String,
    _ action: @escaping () -> Void
  ) -> some View {
    let h = metrics.row
    return Button(action: action) {
      VStack(spacing: 0) {
        GoldScript(text: label, size: min(30, h * 0.46), spacing: 6)
        GoldScript(text: latin, size: max(10, h * 0.22), spacing: 1.4, roman: true)
      }
      .frame(maxWidth: .infinity).frame(height: h)
      .background {
        if let left = skin.crop(key, 0, 0, 210, 94), let right = skin.crop(key, 835, 0, 189, 94) {
          GeometryReader { geo in
            HStack(spacing: 0) {
              Image(uiImage: left).resizable().frame(width: geo.size.width * 0.226)
              StoneBackdrop(skin: skin, opacity: 0.95).frame(width: geo.size.width * 0.548)
              Image(uiImage: right).resizable().frame(width: geo.size.width * 0.226)
            }
          }
        } else {
          StoneBackdrop(skin: skin)
        }
      }
      .contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityIdentifier(id).accessibilityLabel(label)
  }
}

@MainActor
private struct RegistrationPrompt: View {
  let skin: ClassicSkin
  let action: RegistrationAction
  let includesRecall: Bool
  @Binding var selection: RegistrationAction?
  let apply: (Bool) -> Void

  var body: some View {
    let text = action.prompt(includesRecall:includesRecall)
    return GameConfirm(skin:skin,title:text.title,detail:text.detail,accept:text.accept,
      confirm:{
        if let unlock = action.confirm(&selection) { apply(unlock) }
      }, cancel:{ selection = nil })
      .id(action == .confirmReset ? "confirm-gallery-reset" : "confirm-gallery-action")
      .accessibilityAddTraits(.isModal)
      .accessibilityAction(.escape) { selection = nil }
  }
}

@MainActor
private struct ChronicleTips: View {
  let skin: ClassicSkin
  let region: [Int]
  let back: () -> Void
  @State private var pages: (normal: UIImage, active: UIImage)?
  @State private var failed = false

  var body: some View {
    GeometryReader { geo in
      ZStack {
        Color.black
        if let pages, let board = ChronicleTipsBoard(in:geo.size,region:region) {
          ZStack(alignment:.topLeading) {
            Image(uiImage:pages.normal).resizable()
              .frame(width:board.sheet.width,height:board.sheet.height)
              .accessibilityLabel("攻略提示")
            Button(action:back) {
              Color.clear.frame(width:board.back.width,height:board.back.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(TipsBackStyle(board:board,active:pages.active))
            .position(x:board.back.midX,y:board.back.midY)
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("chronicle-tips-back")
            .accessibilityLabel(skin.returnToChronicle)
          }.frame(width:board.sheet.width,height:board.sheet.height)
        } else if failed {
          VStack(spacing: 12) {
            Text("攻略页读取失败").foregroundColor(Antique.ivory)
            Button(skin.returnToChronicle,action:back)
              .buttonStyle(FileButtonStyle(skin:skin)).keyboardShortcut(.cancelAction)
          }
        } else {
          ProgressView().tint(Antique.gilt).accessibilityLabel("正在读取攻略页")
        }
      }.frame(width:geo.size.width,height:geo.size.height)
    }
    .accessibilityAction(.escape) { back() }
    .task(id:ObjectIdentifier(skin)) {
      failed = false
      pages = nil
      // Load large pages off the main thread. Only this panel owns the pair.
      guard let normal = await skin.instructionImage("chronicleTips"), !Task.isCancelled,
            let active = await skin.instructionImage("chronicleTipsActive"), !Task.isCancelled,
            normal.cgImage?.width == 1280, normal.cgImage?.height == 720,
            active.cgImage?.width == 1280, active.cgImage?.height == 720 else {
        if !Task.isCancelled { failed = true }
        return
      }
      pages = (normal,active)
    }
  }
}

@MainActor
private struct TipsBackStyle: ButtonStyle {
  let board: ChronicleTipsBoard
  let active: UIImage
  @State private var hover = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .background(alignment:.topLeading) {
        if configuration.isPressed || hover {
          Image(uiImage:active).resizable()
            .frame(width:board.sheet.width,height:board.sheet.height)
            .offset(x:-board.back.minX,y:-board.back.minY)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
      }
      .contentShape(Rectangle())
      .onHover { hover = $0 }
  }
}

@MainActor
private struct StaffMessages: View {
  let skin: ClassicSkin
  let layout: StageLayout
  let menu: StaffMenuSpec
  @Binding var destination: StaffDestination
  @State private var ready = false

  var body: some View {
    ZStack {
      Color.black
      if case .page(let index) = destination, menu.items.indices.contains(index) {
        VStack(spacing: 0) {
          bar(label(index), backKey: menu.back, detail: true)
          StaffPage(skin: skin, key: menu.items[index].page, caption: label(index)).id(index)
        }
      } else if ready {
        list(StaffBoard(size: layout.size, menu: menu))
      } else {
        ProgressView().tint(Antique.gilt).accessibilityLabel("正在读取制作组留言")
        VStack {
          HStack {
            Spacer(minLength: 0)
            Button("返回") { destination.back() }
              .buttonStyle(FileButtonStyle(skin: skin)).frame(width: 108)
              .keyboardShortcut(.cancelAction)
              .accessibilityIdentifier("staff-loading-back")
          }.padding(.horizontal, 7)
          Spacer(minLength: 0)
        }
      }
    }
    .frame(width: layout.width, height: layout.height)
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape) { destination.back() }
    .task {
      guard !ready else { return }
      // Load only the small selector sheets here. Each actual message is
      // decoded off the UI thread when opened, then released on Back.
      let warmup = Task.detached(priority: .userInitiated) { [skin, menu] in
        for key in [menu.background, menu.exit, menu.back] + menu.items.map(\.button) {
          if Task.isCancelled { return }
          _ = skin.image(key)
        }
      }
      await withTaskCancellationHandler(operation: { await warmup.value }, onCancel: { warmup.cancel() })
      if !Task.isCancelled { ready = true }
    }
  }

  private func label(_ index: Int) -> String {
    menu.items[index].kind == .hint ? "操作提示" : "制作组留言 \(index + 1)"
  }

  private func bar(_ title: String, backKey: String, detail: Bool) -> some View {
    HStack(spacing: 4) {
      if layout.width >= 292 {
        GoldScript(text: title, size: layout.phone ? 16 : 20)
      }
      Spacer(minLength: 0)
      if detail && layout.width >= 480 {
        Text("双指或双击缩放").font(.footnote).foregroundColor(Antique.ivory).lineLimit(1)
      }
      back(key: backKey, detail: detail)
        .frame(width: layout.phone ? 108 : 128, height: layout.phone ? 44 : 48)
    }.padding(.horizontal, 7).background(StoneBackdrop(skin: skin))
  }

  private func back(key: String, detail: Bool) -> some View {
    Button("返回") { destination.back() }
      .buttonStyle(StaffButtonStyle(skin: skin, key: key))
      .keyboardShortcut(.cancelAction)
      .accessibilityLabel(detail ? "返回留言列表" : skin.returnToChronicle)
      .accessibilityIdentifier(detail ? "staff-page-back" : "staff-list-back")
  }

  @ViewBuilder
  private func list(_ board: StaffBoard) -> some View {
    if board.detachedBack {
      VStack(spacing: 0) {
        bar("制作组留言", backKey: menu.exit, detail: false)
        if board.height > layout.height - 44 + 0.001 || board.width > layout.width + 0.001 {
          ScrollView([.vertical, .horizontal]) { plate(board) }
        } else {
          plate(board).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
    } else { plate(board) }
  }

  private func plate(_ board: StaffBoard) -> some View {
    ZStack(alignment: .topLeading) {
      OriginalBackground(skin: skin, key: menu.background)
      ForEach(menu.items.indices, id: \.self) { index in
        let item = menu.items[index]
        let rect = board.tile(item)
        Button(action: { destination.select(index, in: menu) }) { Text(label(index)) }
          .buttonStyle(StaffButtonStyle(skin: skin, key: item.button))
          .frame(width: rect.width, height: rect.height)
          .accessibilityLabel(label(index))
          .accessibilityIdentifier("staff-item-\(index)")
          .position(x: rect.midX, y: rect.midY)
      }
      if !board.detachedBack {
        back(key: menu.exit, detail: false)
          .frame(width: board.back.width, height: board.back.height)
          .position(x: board.back.midX, y: board.back.midY)
      }
    }.frame(width: board.width, height: board.height)
  }
}

@MainActor
private struct StaffButtonStyle: ButtonStyle {
  let skin: ClassicSkin
  let key: String
  @State private var hover = false

  @ViewBuilder
  func makeBody(configuration: Configuration) -> some View {
    let cell = ControlFrame.column(columns: 3, enabled: true, selected: false,
                                   pressed: configuration.isPressed, hover: hover)
    if let image = skin.sprite(key, columns: 3, state: cell) {
      Image(uiImage: image).resizable().scaledToFit()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle()).onHover { hover = $0 }
    } else {
      FileButtonStyle(skin: skin).makeBody(configuration: configuration)
    }
  }
}

@MainActor
private struct StaffPage: View {
  let skin: ClassicSkin
  let key: String
  let caption: String
  @State private var sheet: UIImage?
  @State private var failed = false

  var body: some View {
    Group {
      if let sheet {
        ManualViewer(image: sheet, identifier: "staff", caption: caption)
      } else if failed {
        Text("页面读取失败").foregroundColor(Antique.ivory)
      } else {
        ProgressView().tint(Antique.gilt).accessibilityLabel("正在读取页面")
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .task(id: key) {
      let image = await skin.instructionImage(key)
      guard !Task.isCancelled else { return }
      sheet = image
      failed = image == nil
    }
  }
}

@MainActor
struct MusicRoom: View {
  @EnvironmentObject private var shelf: Shelf
  @State private var library = false
  let skin: ClassicSkin
  let layout: StageLayout
  var body: some View {
    ZStack {
      OriginalBackground(skin: skin, key: "tracks")
      if library {
        ListeningRoom(skin:skin,layout:layout) { shelf.stopAudition(); library = false }
      } else {
      VStack(spacing: 0) {
        musicBar
        if skin.tracks.isEmpty {
          Spacer()
          Text("尚未导入音乐。").font(Antique.type(19)).padding(10)
            .background(StoneBackdrop(skin: skin))
          Spacer()
        } else if layout.phone {
          Spacer()
          ScrollView {
          LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 4) {
            ForEach(skin.tracks.indices, id: \.self) { number in
              track(number)
            }
          }.padding(.horizontal, 10)
          }.frame(maxHeight:CGFloat((skin.tracks.count+1)/2)*50)
          Spacer()
        } else {
          HStack(alignment: .top) {
            ScrollView {
            LazyVStack(spacing: 0) {
              ForEach(skin.tracks.indices, id: \.self) { number in
                track(number)
              }
            }
            }.frame(width: layout.width * 0.4625)
            Spacer()
          }.padding(.leading, layout.width * 0.0422)
          Spacer(minLength: 0)
        }
      }
      .padding(.top, layout.phone ? 0 : layout.height * 0.094)
      }
    }
  }

  private var musicBar: some View {
    let compact = layout.width < (layout.phone ? 648 : 875)
    return VStack(spacing: 0) {
      HStack(spacing: 4) {
        if !compact { musicLevel }
        Group {
          transport("上一首", "trackPrev") { shelf.stepTrack(-1) }
          transport("播放", "trackPlay") { shelf.playSelectedTrack() }
          transport("暂停", "trackPause") { shelf.pauseTrack() }
            .disabled(shelf.musicIndex == nil)
          transport("停止", "trackStop") { shelf.stopTrack() }
            .disabled(shelf.musicIndex == nil)
          transport("下一首", "trackNext") { shelf.stepTrack(1) }
        }
        .disabled(skin.tracks.isEmpty)
        Spacer(minLength: 2)
        if shelf.index?.story.theme?.listening?.isEmpty == false {
          Button("原声库") {
            shelf.stopTrack()
            library = true
          }.buttonStyle(FileButtonStyle(skin: skin)).frame(width: layout.phone ? 76 : 120)
            .accessibilityIdentifier("sound-library")
        }
        Button("返回") { shelf.closePanel() }.buttonStyle(FileButtonStyle(skin: skin))
          .frame(width: layout.phone ? 62 : 118).accessibilityIdentifier("panel-done")
      }
      .frame(minHeight: layout.phone ? 45 : layout.height * 0.098)
      if compact { musicLevel }
    }
    .padding(.horizontal, 6)
    .background(StoneBackdrop(skin: skin, opacity: 0.93))
  }

  private var musicLevel: some View {
    HStack(spacing: 4) {
      Text("\(Int((shelf.prefs.musicVolume * 100).rounded()))%")
        .font(.system(size: 14, weight: .medium, design: .monospaced))
        .foregroundColor(Antique.ivory)
        .frame(width: 42)
        .accessibilityIdentifier("music-volume-value")
      SettingSlider(label: "背景音乐音量", identifier: "music-volume",
                    value: shelf.bind(\.musicVolume), endpoints: .volume, skin:skin)
        .tint(Antique.gilt)
    }
  }

  private func transport(_ name: String, _ key: String, _ action: @escaping () -> Void) -> some View
  {
    Button(action: action) {
      Group {
        if let tile = skin.sprite(key, columns: 4) {
          Image(uiImage: tile).resizable().scaledToFit()
        } else {
          Text(name).font(Antique.type(14))
        }
      }
      .frame(width: layout.phone ? 49 : 70, height: 44)
      .contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityLabel(name).accessibilityIdentifier(key)
  }
  private func track(_ number: Int) -> some View {
    let selected = shelf.selectedTrack == number
    let id = "track\(number)"
    return Button {
      shelf.listen(number)
    } label: {
      ZStack {
        if let image = skin.sprite(id, columns: 4, state: selected ? 3 : 0) {
          Image(uiImage: image).resizable()
        } else {
          StoneBackdrop(skin: skin)
          GoldScript(text: skin.name(id,skin.tracks[number]), size: 18)
        }
      }
      .frame(height: layout.phone ? 39 : layout.height * 0.0888)
      .overlay(alignment: .trailing) {
        if shelf.musicIndex == number {
          Image(systemName: shelf.musicPaused ? "pause.fill" : "speaker.wave.2.fill")
            .foregroundColor(.white).shadow(radius: 2).padding(6)
        }
      }
      .frame(height: layout.phone ? 46 : layout.height * 0.1)
      .contentShape(Rectangle())
    }.buttonStyle(.plain)
      .accessibilityIdentifier(id).accessibilityLabel(skin.name(id,"曲目 \(number+1)"))
      .accessibilityAddTraits(selected ? .isSelected : [])
      .accessibilityValue(shelf.musicIndex != number ? (selected ? "已停止" : "") :
                          (shelf.musicPaused ? "已暂停" : "正在播放"))
  }
}

@MainActor
private struct ListeningRoom: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  let back: () -> Void
  @State private var category: ListeningClip.Kind?
  private var all: [ListeningClip] { shelf.index?.story.theme?.listening ?? [] }
  var body: some View {
    let categories = ListeningClip.Kind.allCases.filter { k in all.contains { $0.kind == k } }
    let chosen = category ?? categories.first
    let records = all.filter { $0.kind == chosen }
    return VStack(spacing:6) {
      HStack(spacing:3) {
        ForEach(categories,id: \.self) { group in
          Button(group.label) {
            shelf.stopAudition()
            category = group
          }
          .buttonStyle(FileButtonStyle(skin:skin,selected:chosen == group))
          .accessibilityIdentifier("sound-section-" + group.rawValue)
        }
        Button("返回",action:back).buttonStyle(FileButtonStyle(skin:skin))
          .accessibilityIdentifier("sound-back")
      }.frame(height:48)
      HStack {
        Text("\(chosen?.label ?? "原声库")  ·  \(records.count) 段")
          .font(Antique.type(17)).foregroundColor(Antique.gilt)
          .accessibilityIdentifier("sound-count").accessibilityValue(Text(shelf.historyValue))
        Spacer()
        Button("停止试听") { shelf.stopAudition() }
          .buttonStyle(SlateButtonStyle(height:44,pointSize:16)).frame(width:108)
          .disabled(shelf.soundingID == nil).accessibilityIdentifier("sound-stop")
      }.padding(.horizontal,12)
      ScrollView {
        LazyVGrid(columns:[GridItem(.adaptive(minimum:layout.phone ? 246 : 310),spacing:7)],spacing:6) {
          ForEach(records.indices,id: \.self) { i in
            let clip = records[i]
            let active = shelf.soundingID == "!" + clip.key
            Button { shelf.audition(clip) } label: {
              HStack(spacing:10) {
                Image(systemName:active ? "speaker.wave.2.fill" : "play.fill")
                  .foregroundColor(Antique.gilt).frame(width:20)
                Text((clip.sampleChannel ?? 0) > 0 ? shelf.voiceLabel(clip.title) : clip.title)
                  .lineLimit(2).minimumScaleFactor(0.78)
                  .multilineTextAlignment(.leading).font(Antique.type(16))
                Spacer(minLength:2)
                Text(String(format:"%.1f 秒",Double(clip.ms)/1000)).font(.caption.monospacedDigit())
              }
              .padding(.horizontal,10).frame(maxWidth:.infinity,minHeight:56)
              .background(active ? Antique.bronze.opacity(0.66) : Antique.night.opacity(0.78))
              .modifier(Beveled(metallic:active)).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityIdentifier("sound-item-\(i)")
          }
        }.padding(.horizontal,8)
      }.id(chosen)
    }.foregroundColor(.white).background(StoneBackdrop(skin:skin))
  }
}

/// The 5-by-4 menu uses fixed positions. Some originals leave a hole
/// between two cards, so an array offset is not a display coordinate.
@MainActor
private struct CollectedGalleryGrid: View {
  let skin: ClassicSkin
  let page: GalleryPage
  let open: (Int)->Void

  private func thumbnail(_ position: Int, _ cell: GalleryPage.Cell?) -> some View {
    ZStack {
      Color.clear
      if let cell, let first=cell.first {
        GalleryImage(specification:page.frames[first], thumbnail:true,
                     preview:cell.thumbnail.flatMap { skin.pictureIndex[$0] })
      } else if page.registerDriven, cell != nil {
        StoneBackdrop(skin:skin)
        Image(systemName:"lock.fill").font(.headline).foregroundColor(Antique.gilt)
      } else if let image=skin.image("galleryClosed_\(position)") {
        Image(uiImage:image).resizable().scaledToFit()
      }
    }.aspectRatio(199.0/112,contentMode:.fit)
  }

  private func counter(_ position: Int, _ cell: GalleryPage.Cell?) -> some View {
    Color.clear.aspectRatio(199.0/28,contentMode:.fit).overlay {
      if let cell {
        ZStack {
          if let plate=skin.image("galleryCounter_\(position)") {
            Image(uiImage:plate).resizable()
          } else if page.registerDriven {
            Antique.deep.opacity(0.88)
          }
          Text("\(cell.collected) / \(cell.pages.count)")
            .font(Antique.type(17).monospacedDigit())
            .foregroundColor(Antique.ivory).shadow(color:.black,radius:1,y:1)
            .lineLimit(1).minimumScaleFactor(0.6)
        }
      }
    }
  }

  var body: some View {
    LazyVGrid(columns:Array(repeating:GridItem(.flexible(minimum:44),spacing:5),count:5),spacing:6) {
      ForEach(0..<20, id: \.self) { position in
        let cell=page.cells.first { $0.position == position }
        let first=cell?.first
        Button { if let first { open(first) } } label: {
          VStack(spacing:2) {
            thumbnail(position,cell)
            counter(position,cell)
          }.frame(minHeight:44).contentShape(Rectangle())
          .overlay {
            if page.registerDriven, cell != nil {
              Rectangle().strokeBorder(Antique.gilt.opacity(first == nil ? 0.34 : 0.72),lineWidth:1)
                .allowsHitTesting(false)
            }
          }
        }
        .buttonStyle(.plain)
        .disabled(first == nil)
        .accessibilityHidden(cell == nil)
        .accessibilityLabel("第 \(position+1) 组")
        .accessibilityValue(Text(cell.map { "\($0.collected) / \($0.pages.count)" } ?? ""))
        .accessibilityIdentifier(first.map { "gallery-item-\($0)" } ?? "gallery-locked-\(position)")
      }
    }.frame(maxWidth:1020)
  }
}

/// The original panel has four image apertures and a printed slash. Keep
/// those proportions while making every active touch target at least 44 pt.
private struct GalleryNavLayout {
  enum Move: String, CaseIterable {
    case previousGroup = "prev-set", previous = "prev", next = "next", nextGroup = "next-set"

    var step: Int { self == .previous || self == .previousGroup ? -1 : 1 }
    var grouped: Bool { self == .previousGroup || self == .nextGroup }
    var slot: String {
      switch self {
      case .previousGroup: return "galleryNavPrevGroup"
      case .previous: return "galleryNavPrev"
      case .next: return "galleryNavNext"
      case .nextGroup: return "galleryNavNextGroup"
      }
    }
    var start: Int {
      switch self {
      case .previousGroup: return 5
      case .previous: return 123
      case .next: return 323
      case .nextGroup: return 389
      }
    }
    var width: Int { grouped ? 112 : 60 }
    func title(_ language: SubtitleLanguage) -> String {
      let pair: (String,String)
      switch self {
      case .previousGroup: pair = ("上一组","前の組")
      case .previous: pair = ("上一幅","前の絵")
      case .next: pair = ("下一幅","次の絵")
      case .nextGroup: pair = ("下一组","次の組")
      }
      return GalleryNavLayout.label(pair.0,pair.1,in:language)
    }
  }
  let scale: CGFloat
  var size: CGSize { CGSize(width:506*scale,height:66*scale) }
  var entry: CGRect { CGRect(x:192*scale,y:5*scale,width:122*scale,height:56*scale) }

  init?(width: CGFloat, phone: Bool, dimensions: (String) -> CGSize?) {
    guard width.isFinite else { return nil }
    let ratio = min(phone ? 0.87 : 1, (width - 12)/506)
    guard ratio*56 >= 44,
          dimensions("galleryNavPlate") == CGSize(width:1518,height:66),
          Move.allCases.allSatisfy({ move in
            dimensions(move.slot) == CGSize(width:CGFloat(move.width*3),height:56)
          }) else { return nil }
    scale = ratio
  }

  func frame(_ move: Move) -> CGRect {
    CGRect(x:CGFloat(move.start)*scale,y:5*scale,width:CGFloat(move.width)*scale,height:56*scale)
  }

  static func numberLabel(_ current: String, _ total: String, detail: Bool) -> String {
    current + (detail ? "/" : " / ") + total
  }

  static func label(_ zh: String, _ ja: String, in language: SubtitleLanguage) -> String {
    switch language {
    case .zh: return zh
    case .ja: return ja
    case .both: return zh + "\n" + ja
    }
  }
}

@MainActor
private struct GalleryNavStyle: ButtonStyle {
  let skin: ClassicSkin
  let move: GalleryNavLayout.Move
  let box: CGRect
  @State private var hovering = false
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration: Configuration) -> some View {
    let state = ControlFrame.column(columns:3,enabled:enabled,selected:false,
                                    pressed:configuration.isPressed,hover:hovering)
    return configuration.label
      .lineLimit(2).minimumScaleFactor(0.70).multilineTextAlignment(.center)
      .font(Antique.type(move.grouped ? 17 : 14))
      .foregroundColor(state == 1 ? .black : (state == 2 ? Antique.gilt : .white))
      .padding(.horizontal,2)
      .frame(width:box.width,height:box.height)
      .background {
        // Full-height colour from the text-free part of the selected state.
        // Native captions describe actions, independent of desktop filenames.
        if let tint = skin.crop(move.slot,move.width*state+2,0,2,56) {
          Image(uiImage:tint).resizable().accessibilityHidden(true)
        }
      }
      .overlay {
        if state == 2 { Rectangle().strokeBorder(Antique.gilt,lineWidth:1).allowsHitTesting(false) }
      }
      .opacity(enabled ? 1 : 0.50).contentShape(Rectangle())
      .onHover { hovering = $0 }
  }
}

@MainActor
struct GalleryRoom: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  @State private var mode = 0
  @State private var index: Int?
  @State private var pages: [FrameSpec] = []
  @State private var sequences: [FrameSpec:[FrameSpec]] = [:]
  @State private var detail = 0
  @State private var shortcuts: [Int] = []
  @State private var grouped = false
  @State private var collection: GalleryPage?
  @State private var sourceGroup: String?
  @State private var pictureSlot: String?
  @State private var showMaster = false
  @State private var registrationAction: RegistrationAction?
  @State private var registrationRevision = 0
  private var registered: Bool { skin.controls?.pictureRegister != nil }
  private var showingIndex: Bool { mode == 2 && grouped && (section?.progress != nil || !shortcuts.isEmpty) }

  private func thumbnail(_ frame: FrameSpec) -> String? {
    guard let bg = frame.bg else { return nil }
    if showingIndex { return skin.pictureIndex[bg] }
    if mode == 3 { return frame.layers.isEmpty ? skin.sourceLayerIndex[bg] : nil }
    return mode == 0 ? skin.backdropIndex[bg] : nil
  }
  private func card(_ frame: FrameSpec) -> ArchiveCard? {
    guard mode == 3, sourceGroup != nil, let path = frame.bg else { return nil }
    if !frame.layers.isEmpty { return skin.archiveCompositions[frame] }
    return skin.archiveCards[path]
  }
  private func master(_ page: Int) -> String? {
    guard mode == 3, sourceGroup == nil, let path = pages[page].bg else { return nil }
    return skin.sourceLayerOriginals[path]
  }
  @State private var loading = true
  @State private var query = ""
  @State private var choosing = false
  @State private var controls = true
  private var hasPictures: Bool { !skin.catalogue.isEmpty }
  private var displayOptions:[ScriptSetting] { shelf.index?.story.catalogueSwitches ?? [] }
  private var sections: [ControlAtlas.PictureGroup] { skin.controls?.pictures ?? [] }
  private var section: ControlAtlas.PictureGroup? {
    guard mode == 2 else { return nil }
    if let pictureSlot, let item=sections.first(where: { $0.slot == pictureSlot }) { return item }
    return registered ? sections.first : nil
  }
  private var hasLayers:Bool { shelf.index?.story.theme?.sourceLayers?.isEmpty == false || !skin.archiveGroups.isEmpty }
  private var refresh:String {
    let flags=shelf.prefs.initialFlags(displayOptions)
    let album = mode == 3 ? (sourceGroup ?? "") : (section?.slot ?? "")
    return "\(mode)/\(album)/\(grouped && section?.progress != nil)/\(registrationRevision)/" + flags.keys.sorted().map { "\($0)-\(flags[$0] ?? 0)" }.joined(separator:",")
  }
  private var artworkOptions:some View {
    GallerySwitches(skin:skin,options:displayOptions,slotFlags:shelf.controlFlags)
  }
  private var galleryFilters: some View {
    ScrollView(.horizontal,showsIndicators:false) {
      HStack(spacing:4) {
        if hasPictures {
          Button("人物原画") { mode = 2 }.buttonStyle(FileButtonStyle(skin:skin,selected:mode == 2))
            .accessibilityIdentifier("catalogue-tab")
        }
        if !registered || !skin.backdrops.isEmpty {
          Button("场景背景") { mode = 0 }.buttonStyle(FileButtonStyle(skin: skin, selected: mode == 0))
        }
        Button("已读画面") { mode = 1 }.buttonStyle(FileButtonStyle(skin: skin, selected: mode == 1))
        Button(collection.map { "\($0.available.count)/\($0.frames.count)" } ?? "\(pages.count) 幅") { inputNumber() }
          .disabled(pages.isEmpty || collection != nil || loading).accessibilityIdentifier("gallery-count")
          .frame(minWidth:44,minHeight:44).lineLimit(1).font(Antique.type(16))
          .foregroundColor(.white).padding(.horizontal, 9).frame(height: 44)
          .background(StoneBackdrop(skin: skin))
        if mode == 2 && !registered && !skin.pictureIndex.isEmpty {
          Button {
            grouped.toggle()
          } label: {
            Image(systemName:showingIndex ? "rectangle.grid.3x2.fill":"square.stack.3d.up")
              .font(.system(size:17, weight:.medium))
              .foregroundColor(Antique.ivory)
              .frame(width:44,height:44).background(StoneBackdrop(skin:skin))
          }.accessibilityLabel(showingIndex ? "展开所有原画" : "原版缩略目录")
            .accessibilityIdentifier("gallery-groups")
        }
        if mode == 2 && !displayOptions.isEmpty { artworkOptions }
        if mode == 2 && registered {
          Button("全部开放") { registrationAction = .unlock }
            .buttonStyle(FileButtonStyle(skin:skin)).accessibilityIdentifier("gallery-unlock-all")
          Button(shelf.hasRecallLedger ? "重置登记" : "重置图鉴") { registrationAction = .reset }
            .buttonStyle(FileButtonStyle(skin:skin)).accessibilityIdentifier("gallery-reset")
            .accessibilityLabel(shelf.hasRecallLedger ? "重置图鉴和回想" : "重置图鉴")
        }
        if hasLayers {
          Button("原始图层") {
            if mode != 3 && shelf.index?.story.theme?.sourceLayers?.isEmpty != false {
              sourceGroup = skin.archiveGroups.first
            }
            mode = 3
          }
            .buttonStyle(FileButtonStyle(skin:skin,selected:mode == 3))
            .accessibilityIdentifier("source-layer-tab")
        }
      }.fixedSize(horizontal:true,vertical:false)
    }.frame(height:48)
     .accessibilityIdentifier("gallery-filters")
  }
  private var pictureFilters: some View {
    ScrollView(.horizontal,showsIndicators:false) {
      HStack(spacing:5) {
        if !registered {
          ArtFilter(skin:skin,slot:nil,label:"全部",selected:pictureSlot == nil) { pictureSlot=nil }
            .accessibilityIdentifier("picture-group-all")
        }
        ForEach(sections, id: \.slot) { item in
          let slot=skin.controls?.key(item.slot,with:shelf.controlFlags)
          ArtFilter(skin:skin,slot:slot,label:item.title,selected:pictureSlot==item.slot) {
            pictureSlot=item.slot
            grouped=true
          }.accessibilityIdentifier("picture-group-"+item.slot)
        }
      }
    }.frame(maxWidth:835,minHeight:44,maxHeight:48)
  }
  private var numberLimit: Int {
    if let i=index, let cell=collection?.cell(i) { return cell.pages.count }
    return pages.count
  }
  private var jump: Int? {
    if let collection {
      guard let i=index else { return nil }
      return collection.jump(query,from:i)
    }
    return StageLayout.displayIndex(query,last:pages.count-1)
  }
  private func open(_ page: Int) {
    guard !loading, pages.indices.contains(page) else { return }
    if mode == 2 && registered && collection?.available.contains(page) != true { return }
    controls=true
    showMaster=false
    detail=0
    index=page
  }
  private func inputNumber() {
    query=""
    choosing=true
  }
  private func confirmation(_ action: RegistrationAction) -> some View {
    RegistrationPrompt(skin:skin,action:action,includesRecall:shelf.hasRecallLedger,
                       selection:$registrationAction) { unlock in
      index=nil
      pages=[]
      collection=nil
      loading=true
      shelf.setGalleryUnlocked(unlock)
      registrationRevision+=1
    }
  }
  private func target(_ current:Int,_ step:Int,skip:Bool) -> PlateNavigation.Cursor? {
    if let collection {
      return collection.next(.init(page:current,detail:detail),step:step,skip:skip)
    }
    return PlateNavigation.advance(in:pages,details:sequences,from:.init(page:current,detail:detail),step:step,
                            skip:skip,cardStarts:section == nil ? [] : shortcuts)
  }
  private func turn(_ current:Int,_ step:Int,skip:Bool=false) {
    guard !loading, let result=target(current,step,skip:skip) else { return }
    showMaster=false
    detail=result.detail
    index=result.page
  }
  private func showing(_ page:Int) -> FrameSpec {
    let base=pages[page]
    if showMaster, let path = master(page) { return FrameSpec(background:path) }
    guard let alternatives=collection?.sequences[page] ?? sequences[base], alternatives.indices.contains(detail-1) else { return base }
    return alternatives[detail-1]
  }
  private func navText(_ zh:String,_ ja:String) -> String {
    GalleryNavLayout.label(zh,ja,in:shelf.prefs.subtitles)
  }
  private func counter(_ page:Int,_ count:Int) -> (current:String,total:String) {
    if detail > 0, let frames = collection?.sequences[page] ?? sequences[pages[page]] {
      return (navText("特写","詳細") + " \(detail)", String(frames.count))
    }
    if let cell = collection?.cell(page) {
      return (String(page-cell.pages.lowerBound+1),String(cell.pages.count))
    }
    return (String(page+1),String(count))
  }
  private func position(_ page: Int, _ count: Int) -> String {
    let values = counter(page,count)
    return GalleryNavLayout.numberLabel(values.current,values.total,detail:detail > 0)
  }
  @ViewBuilder private func pageButton(_ current:Int,_ move:GalleryNavLayout.Move,
                                       strip:GalleryNavLayout? = nil) -> some View {
    let title = move.title(shelf.prefs.subtitles)
    let button = Button(title) { turn(current,move.step,skip:move.grouped) }
    Group {
      if let strip {
        button.buttonStyle(GalleryNavStyle(skin:skin,move:move,box:strip.frame(move)))
      } else {
        button.buttonStyle(FileButtonStyle(skin:skin))
      }
    }
    .disabled(loading || target(current,move.step,skip:move.grouped) == nil)
    .accessibilityLabel(Text(title))
    .accessibilityIdentifier("gallery-"+move.rawValue)
  }
  @ViewBuilder private func toolbar(_ i:Int,_ count:Int) -> some View {
    if mode == 2, !skin.third,
       let strip = GalleryNavLayout(width:layout.width,phone:layout.phone,dimensions:{ skin.image($0)?.size }),
       let plate = skin.sprite("galleryNavPlate",columns:3,state:2) {
      let digits = counter(i,count)
      ZStack(alignment:.topLeading) {
        Image(uiImage:plate).resizable()
          .frame(width:strip.size.width,height:strip.size.height)
          .accessibilityHidden(true).allowsHitTesting(false)
        ForEach(GalleryNavLayout.Move.allCases,id:\.self) { move in
          let box = strip.frame(move)
          pageButton(i,move,strip:strip).position(x:box.midX,y:box.midY)
        }
        Button { inputNumber() } label: {
          HStack(spacing:16*strip.scale) {
            Text(digits.current).lineLimit(2).frame(width:54*strip.scale)
            Text(digits.total).lineLimit(1).frame(width:52*strip.scale)
          }
          .font(.body.monospacedDigit()).minimumScaleFactor(0.56)
          .multilineTextAlignment(.center).foregroundColor(.white)
          .frame(width:strip.entry.width,height:strip.entry.height)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("gallery-index")
        .accessibilityLabel(Text(position(i,count)))
        .accessibilityHint(Text(navText("输入编号","番号を入力")))
        .position(x:strip.entry.midX,y:strip.entry.midY)
      }
      .frame(width:strip.size.width,height:strip.size.height)
      .background(Color.black.opacity(0.66))
    } else {
      HStack(spacing:3) {
        if mode != 0 { pageButton(i,.previousGroup) }
        pageButton(i,.previous)
        Button(position(i,count)) { inputNumber() }
          .font(.callout.monospacedDigit()).foregroundColor(.white)
          .frame(minWidth:102,minHeight:44)
          .accessibilityIdentifier("gallery-index")
          .accessibilityLabel(Text(position(i,count)))
          .accessibilityHint(Text(navText("输入编号","番号を入力")))
        pageButton(i,.next)
        if mode != 0 { pageButton(i,.nextGroup) }
      }.padding(.horizontal,6).frame(maxWidth:430)
       .background(StoneBackdrop(skin:skin)).modifier(Beveled(metallic:true))
    }
  }
  var body: some View {
    let values = pages
    return ZStack {
      OriginalBackground(skin: skin, key: "album")
      VStack(spacing: 4) {
        HStack(spacing: 4) {
          galleryFilters
          Button("返回") { shelf.closePanel() }.buttonStyle(FileButtonStyle(skin: skin)).frame(width:68)
            .accessibilityIdentifier("panel-done")
        }.frame(maxWidth: hasLayers ? 835 : 710)
        if mode == 2 && !sections.isEmpty { pictureFilters }
        if mode == 3 && !skin.archiveGroups.isEmpty {
          ScrollView(.horizontal,showsIndicators:false) {
            HStack(spacing:5) {
              if shelf.index?.story.theme?.sourceLayers?.isEmpty == false {
                Button("分层原图") { sourceGroup = nil }
                  .buttonStyle(FileButtonStyle(skin:skin,selected:sourceGroup == nil))
                  .accessibilityIdentifier("source-group-layers")
              }
              ForEach(skin.archiveGroups, id: \.self) { group in
                Button(group) { sourceGroup = group }
                  .buttonStyle(FileButtonStyle(skin:skin,selected:sourceGroup == group))
              }
            }.fixedSize(horizontal:true,vertical:false)
          }.frame(maxWidth:835, minHeight:44, maxHeight:48)
        }
        ScrollView {
          if let collection {
            CollectedGalleryGrid(skin:skin,page:collection,open:open).id(refresh)
          } else {
            LazyVGrid(
              columns: Array(
                repeating: GridItem(.flexible(), spacing: 5), count: layout.phone ? 3 : 4), spacing: 5
            ) {
              ForEach(showingIndex ? shortcuts : Array(values.indices), id: \.self) { n in
                Button { open(n) } label: {
                  let item = card(values[n])
                  VStack(spacing:2) {
                    GalleryImage(specification:values[n], thumbnail:true, preview:thumbnail(values[n]), sourceCanvas:item?.canvas)
                      .aspectRatio(shelf.canvas.aspect,contentMode:.fit)
                      .modifier(Beveled(metallic:true))
                    if let item {
                      Text(item.title).font(Antique.type(15)).foregroundColor(Antique.ivory)
                        .lineLimit(1).minimumScaleFactor(0.7)
                    }
                  }
                }.buttonStyle(.plain).accessibilityLabel(Text(card(values[n])?.title ?? "第 \(n+1) 幅"))
                  .accessibilityIdentifier("gallery-item-\(n)")
              }
            }.id(refresh + (showingIndex ? "-index":"-all"))
          }
          if loading {
            ProgressView().tint(.white).padding()
          } else if values.isEmpty {
            Text("阅读后可在这里查看已解锁的画面。").font(Antique.type(17))
              .padding(16).background(StoneBackdrop(skin: skin))
          }
        }
      }.padding(.horizontal, 12).padding(.bottom, 7)
       .allowsHitTesting(index == nil && registrationAction == nil)
       .accessibilityHidden(index != nil || registrationAction != nil)
      if let i = index, values.indices.contains(i) {
        let selected = showing(i)
        let nativeCanvas = card(selected)?.canvas
        GalleryImage(specification:selected, thumbnail:false, sourceCanvas:nativeCanvas,
                     crossfade:collection?.available.contains(i) == true)
          .frame(width: layout.width, height: layout.height)
          .contentShape(Rectangle()).onTapGesture { controls.toggle() }
          .gesture(
            DragGesture(minimumDistance: 35).onEnded { delta in
              if abs(delta.translation.width) > 40 {
                turn(i,delta.translation.width < 0 ? 1:-1)
              }
            }
          )
          .overlay(alignment: .bottom) {
            if controls { toolbar(i,values.count).padding(.bottom,4) }
          }
          .overlay(alignment: .topLeading) {
            if controls {
              HStack(spacing:3) {
                Button("存图") { shelf.exportOriginal(selected,sourceCanvas:nativeCanvas) }
                  .disabled(shelf.exporting || loading || collection?.available.contains(i) == false)
                  .frame(width:72,height:44).background(Color.black.opacity(0.75))
                  .accessibilityLabel("保存这幅原图到相册")
                  .accessibilityIdentifier("gallery-export")
                if master(i) != nil {
                  Button(showMaster ? "还原显示" : "原色稿") { showMaster.toggle() }
                    .frame(width:88,height:44).background(Color.black.opacity(0.75))
                    .accessibilityIdentifier("source-colour-master")
                }
              }.font(Antique.type(16)).foregroundColor(Antique.ivory)
            }
          }
          .overlay(alignment: .top) {
            if controls && mode == 2 && !displayOptions.isEmpty { artworkOptions }
          }
          .overlay(alignment: .topTrailing) {
            if controls {
            Button("关闭  ×") { detail = 0; index = nil }
              .font(.callout).foregroundColor(.white)
              .padding(.horizontal, 12).frame(height: 44).background(Color.black.opacity(0.74))
              .accessibilityIdentifier("gallery-close")
            }
          }
      }
      if let pending=registrationAction { confirmation(pending) }
    }
    .alert(navText("前往原画","原画に移動"),isPresented:$choosing) {
      TextField(navText("编号","番号"),text:$query).keyboardType(.numberPad)
        .accessibilityIdentifier("gallery-jump-field")
      Button(navText("取消","キャンセル"),role:.cancel) {}
      Button(navText("前往","移動")) {
        if let jump { open(jump) }
      }.disabled(jump == nil)
        .accessibilityIdentifier("gallery-jump-go")
    } message: { Text(navText("可输入 1 至 \(numberLimit) 之间的编号。","1〜\(numberLimit)の番号を入力してください。")) }
    .onAppear {
      if hasPictures {
        mode=2
        if pictureSlot == nil, let first=sections.first, first.progress != nil {
          pictureSlot=first.slot
          grouped=true
        }
      }
    }
    .task(id:refresh) {
      guard let index = shelf.index else { return }
      let selected = mode
      let group = sourceGroup
      let chosen = section
      let settings = shelf.prefs.initialFlags(displayOptions)
      let catalogue = skin.catalogue
      let read = shelf.visited, history = shelf.seenVariants, badges = shelf.choiceHistory
      let needsRegister = registered && selected == 2
      let pending = needsRegister ? nil : index.story.theme?.sprites?["galleryPending"]
      let wantsProgress = (grouped || needsRegister) && chosen?.progress != nil
      loading = true
      if self.index == nil { pages = []; shortcuts = []; sequences = [:]; collection=nil }
      let previews = skin.pictureIndex
      let job = Task.detached(priority:.userInitiated) {
        let grid: GalleryPage?
        if wantsProgress, let chosen, pending != nil || needsRegister {
          grid = GalleryPage(chosen,catalogue:catalogue,flags:settings,collected:badges,unavailable:pending)
        } else { grid = nil }
        // A cancelled or malformed registered page must never fall through
        // to the unrestricted gallery used by older books.
        if needsRegister && grid == nil {
          return ([FrameSpec](),[Int](),[FrameSpec:[FrameSpec]](),grid)
        }
        let grouped = grid == nil ? chosen.map { PlateNavigation.sourceAlbum($0,in:catalogue,flags:settings) } : nil
        let frames = grid?.frames ?? grouped?.frames ?? index.album(selected,read:read,history:history,settings:settings,catalogue:catalogue,sourceGroup:group)
        let links = grid?.starts ?? grouped?.starts ?? (selected == 2 ? PlateNavigation.shortcuts(frames, thumbnails:previews) : [])
        let selectedPlates = chosen.map { $0.indices.map { catalogue[$0] } } ?? catalogue
        let animations: [FrameSpec:[FrameSpec]] = selected == 2 && grid == nil ? PlateNavigation.sequences(selectedPlates,flags:settings) : [:]
        return (frames,links,animations,grid)
      }
      let (frames,links,animations,grid) = await withTaskCancellationHandler(operation:{ await job.value }, onCancel:{ job.cancel() })
      guard !Task.isCancelled, mode == selected else { return }
      showMaster=false
      if let old = self.index {
        if needsRegister {
          self.index = grid?.available.contains(old) == true ? old : nil
        } else {
          self.index = frames.isEmpty ? nil : min(old,frames.count-1)
        }
      }
      detail=0
      sequences=animations
      collection=grid
      shortcuts=links
      pages=frames
      loading=false
    }
  }
}

/// Standalone authored previews do not participate in the scene or export pipeline.
@MainActor
struct PickerImage: View {
  @EnvironmentObject private var shelf: Shelf
  let path: String
  @State private var bitmap: UIImage?
  var body: some View {
    ZStack {
      if let bitmap { Image(uiImage:bitmap).resizable().scaledToFit() }
    }.task(id:path) {
      bitmap = nil
      guard let paths = shelf.classic?.resources ?? shelf.paths else { return }
      let result = await Compositor.picker.pickerArt(path, media: paths)
      if !Task.isCancelled { bitmap = result }
    }
  }
}

@MainActor
struct GalleryImage: View {
  @EnvironmentObject private var shelf: Shelf
  let specification: FrameSpec
  let thumbnail: Bool
  var preview: String?
  var sourceCanvas: CanvasSpec?
  var clear: Bool = false
  var crossfade: Bool = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var bitmap: UIImage?
  private struct Load: Hashable {
    let crossfade: Bool
    let specification: FrameSpec
    let preview: String?
    let canvas: CanvasSpec
    let roots: [URL]
    let thumbnail: Bool
    let native: Bool
  }
  @State private var completed: Load?
  var body: some View {
    let paths = shelf.classic?.resources ?? shelf.paths
    let key = Load(crossfade:crossfade,specification:specification,preview:preview,
                   canvas:sourceCanvas ?? shelf.canvas,roots:paths?.contentRoots ?? [],
                   thumbnail:thumbnail,native:thumbnail && shelf.renderer.nativeThumbnails)
    return ZStack {
      if !clear { Color.black }
      if let bitmap, completed == key ||
          (crossfade && !thumbnail && completed?.thumbnail == false && completed?.roots == key.roots) {
        Image(uiImage: bitmap).resizable().scaledToFit()
          .id(ObjectIdentifier(bitmap)).transition(.opacity)
      } else {
        ProgressView().tint(.white)
      }
    }
    .task(id:key) {
      guard !Task.isCancelled else { return }
      guard let paths else { bitmap=nil; completed=nil; return }
      if !crossfade || thumbnail { bitmap=nil }
      if thumbnail, let preview, let result = await Compositor.picker.pickerArt(preview, media:paths) {
        if !Task.isCancelled { completed=key; bitmap=result }
        return
      }
      guard !Task.isCancelled else { return }
      let result = await (thumbnail ? Compositor.thumbnails : Compositor.gallery).frame(specification,
              media:paths,canvas:key.canvas,thumbnail:thumbnail,nativeThumbnails:key.native)
      guard !Task.isCancelled else { return }
      let fade = crossfade && !thumbnail && bitmap != nil && result != nil &&
                 !reduceMotion && !shelf.prefs.reducedMotion
      withAnimation(fade ? .linear(duration:0.30) : nil) { completed=key; bitmap=result }
    }
  }
}

@MainActor
struct CreditsRoom: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  @State private var sheet = 0
  @State private var playing = true
  @State private var visible = true
  private var canRun: Bool { playing && shelf.foreground && sheet+1 < skin.creditPages.count }
  private func step(_ delta: Int) {
    sheet = max(0,min(skin.creditPages.count-1,sheet+delta))
  }
  var body: some View {
    ZStack(alignment: .bottom) {
      OriginalBackground(skin:skin,key:skin.creditPages[sheet])
        .id(sheet).transition(.opacity)
      Color.clear.contentShape(Rectangle())
        .onTapGesture { visible.toggle() }
        .gesture(DragGesture(minimumDistance:28).onEnded { gesture in
          if abs(gesture.translation.width)>32 { step(gesture.translation.width<0 ? 1 : -1) }
        })
      if visible {
      HStack {
        GoldScript(text: shelf.index?.story.title ?? "", size: 21, spacing: 3)
        Spacer()
        if skin.creditPages.count>1 {
          HStack(spacing:2) {
            Button("上页") { step(-1) }.disabled(sheet==0).accessibilityIdentifier("credit-prev")
            Text("\(sheet+1) / \(skin.creditPages.count)").monospacedDigit().foregroundColor(.white)
              .frame(minWidth:64).accessibilityIdentifier("credit-page")
            Button(playing && canRun ? "暂停" : "播放") {
              if sheet+1 == skin.creditPages.count { sheet = 0; playing = true }
              else { playing.toggle() }
            }.accessibilityIdentifier("credit-play")
            Button("下页") { step(1) }.disabled(sheet+1==skin.creditPages.count).accessibilityIdentifier("credit-next")
          }.buttonStyle(FileButtonStyle(skin:skin)).frame(maxWidth:300)
        }
        Button(skin.returnToChronicle) { shelf.closePanel() }
          .buttonStyle(FileButtonStyle(skin: skin)).frame(width: 130)
          .accessibilityIdentifier("panel-done")
      }
      .padding(.horizontal, 9).padding(.vertical, 3).background(StoneBackdrop(skin: skin))
      }
    }
    .task(id:canRun ? sheet : -1) {
      guard canRun else { return }
      do { try await Task.sleep(nanoseconds:4_000_000_000) } catch { return }
      if canRun && !Task.isCancelled {
        withAnimation(shelf.prefs.reducedMotion ? nil : .easeInOut(duration:0.36)) { step(1) }
      }
    }
  }
}
