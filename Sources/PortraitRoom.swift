import SwiftUI
import UIKit

@MainActor
struct ReadingGuide: View {
  let skin: ClassicSkin
  let layout: StageLayout
  let close: () -> Void
  @State private var original = false
  @State private var sheet: UIImage?
  @State private var unreadable = false
  var body: some View {
    ZStack {
      Color.black.opacity(0.8).contentShape(Rectangle()).onTapGesture(perform:close)
      VStack(spacing:0) {
        HStack {
          if layout.width >= 440 {
            GoldScript(text:original ? "原版手册" : "操作说明",size:layout.phone ? 18:22,spacing:3)
          }
          Spacer(minLength:0)
          if skin.hasGuideSheet {
            Button(original ? "触控说明" : "原版手册") {
              original.toggle()
              unreadable = false
              if !original { sheet = nil }
            }.buttonStyle(FileButtonStyle(skin:skin)).frame(width:layout.width<360 ? 88:(layout.phone ? 110:138))
              .accessibilityIdentifier("guide-switch")
          }
          Button("返回",action:close)
            .buttonStyle(FileButtonStyle(skin:skin)).frame(width:layout.width<360 ? 70:105)
            .accessibilityIdentifier("guide-close")
        }.padding(.horizontal,12).background(BrassBackdrop(skin:skin))
        if original {
          Group {
            if let sheet {
              ManualViewer(image:sheet)
            } else if unreadable {
              Text("手册读取失败，可切回触控说明。").foregroundColor(.white)
            } else {
              ProgressView().tint(Antique.gilt).accessibilityLabel("读取原版手册")
            }
          }.frame(maxWidth:.infinity,maxHeight:.infinity)
            .background(Color.black.opacity(0.7))
            .task {
              guard sheet == nil else { return }
              let source = await skin.guideImage()
              guard !Task.isCancelled, original else { return }
              sheet = source
              unreadable = source == nil
            }
        } else {
          instructions
        }
      }
      .frame(width:original ? layout.width*0.96 : min(820,layout.width*0.87),height:layout.height*0.9)
      .background(StoneBackdrop(skin:skin)).modifier(Beveled(metallic:true))
    }.accessibilityAddTraits(.isModal)
      .accessibilityAction(.escape) { close() }
  }

  private var instructions: some View {
    ScrollView {
          VStack(alignment:.leading,spacing:14) {
            ForEach(skin.guide.indices, id: \.self) { index in
              let item = skin.guide[index]
              VStack(alignment:.leading,spacing:6) {
                GoldScript(text:item.title,size:layout.phone ? 18:23)
                Text(item.body).font(Antique.type(layout.phone ? 16:20)).foregroundColor(.white)
                  .lineSpacing(4).fixedSize(horizontal:false,vertical:true)
              }.frame(maxWidth:.infinity,alignment:.leading)
              if index+1 < skin.guide.count { Divider().overlay(Antique.gilt.opacity(0.35)) }
            }
          }.padding(16)
    }
  }
}

@MainActor
struct OriginalKeySheet: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  @State private var image: UIImage?
  @State private var unavailable = false

  var body: some View {
    VStack(spacing:2) {
      HStack(spacing:6) {
        GoldScript(text:"原版按键",size:18)
        Spacer(minLength:4)
        Button("透明度") { shelf.show(.appearance) }
          .buttonStyle(SourceButtonStyle(skin:skin,key:"readerOpacity",family:.operation))
          .frame(width:96).accessibilityIdentifier("original-help-opacity")
        Button("返回帮助") { shelf.closePanel() }
          .buttonStyle(FileButtonStyle(skin:skin)).frame(width:108)
          .accessibilityIdentifier("original-help-back")
      }.padding(.horizontal,12)
      Group {
        if let image {
          ManualViewer(image:image,identifier:"desktop",caption:"原版按键说明")
        } else if unavailable {
          Text("原版说明图未能载入").foregroundColor(Antique.ivory)
        } else {
          ProgressView().tint(Antique.gilt).accessibilityLabel("正在读取按键说明")
        }
      }
      .frame(maxWidth:.infinity,maxHeight:.infinity)
      .background(Color.black.opacity(0.4))
    }
    .frame(width:layout.width,height:layout.height)
    .background(StoneBackdrop(skin:skin)).modifier(Beveled(metallic:true))
    .accessibilityAddTraits(.isModal)
    .task {
      guard image == nil else { return }
      let sheet = await skin.instructionImage("deskHelp")
      guard !Task.isCancelled else { return }
      image = sheet
      unavailable = sheet == nil
    }
  }
}

@MainActor
struct ManualViewer: UIViewRepresentable {
  let image: UIImage
  var identifier = "guide"
  var caption = "原版操作手册"

  final class Canvas: UIScrollView, UIScrollViewDelegate {
    let sheet = UIImageView()
    private var viewport: CGSize = .zero

    func display(_ image: UIImage) {
      guard sheet.image !== image else { return }
      zoomScale = 1
      sheet.image = image
      sheet.frame = CGRect(origin:.zero,size:image.size)
      contentSize = image.size
      viewport = .zero
      setNeedsLayout()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let source = sheet.image?.size, source.width > 0, source.height > 0,
            bounds.width > 0, bounds.height > 0, viewport != bounds.size else { return }
      viewport = bounds.size
      let fit = min(viewport.width/source.width,viewport.height/source.height)
      maximumZoomScale = max(1,fit*5)
      minimumZoomScale = fit
      zoomScale = fit
      centerSheet()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { sheet }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerSheet() }

    private func centerSheet() {
      let x = max(0,(bounds.width-contentSize.width)/2)
      let y = max(0,(bounds.height-contentSize.height)/2)
      contentInset = UIEdgeInsets(top:y,left:x,bottom:y,right:x)
      if minimumZoomScale > 0 {
        let magnification = Int((zoomScale/minimumZoomScale*100).rounded())
        sheet.accessibilityValue = "\(magnification)%"
      }
    }

    @objc func toggleZoom(_ tap: UITapGestureRecognizer) {
      if zoomScale > minimumZoomScale * 1.01 {
        setZoomScale(minimumZoomScale,animated:!UIAccessibility.isReduceMotionEnabled)
      } else {
        let focus = tap.location(in:sheet)
        let factor = min(maximumZoomScale,minimumZoomScale*3)
        let w = bounds.width/factor, h = bounds.height/factor
        zoom(to:CGRect(x:focus.x-w/2,y:focus.y-h/2,width:w,height:h),
             animated:!UIAccessibility.isReduceMotionEnabled)
      }
    }
  }

  func makeUIView(context: Context) -> Canvas {
    let canvas = Canvas(frame:.zero)
    canvas.accessibilityIdentifier = identifier + "-original"
    canvas.contentInsetAdjustmentBehavior = .never
    canvas.sheet.isAccessibilityElement = true
    canvas.sheet.accessibilityIdentifier = identifier + "-sheet"
    canvas.sheet.accessibilityLabel = caption
    canvas.sheet.accessibilityHint = "双指缩放，放大后可拖动查看"
    canvas.addSubview(canvas.sheet)
    canvas.delegate = canvas
    let tap = UITapGestureRecognizer(target:canvas,action:#selector(Canvas.toggleZoom(_:)))
    tap.numberOfTapsRequired = 2
    canvas.addGestureRecognizer(tap)
    return canvas
  }

  func updateUIView(_ canvas: Canvas, context: Context) { canvas.display(image) }
}

/// The catalogue stores each variant as a complete pose. Match only one
/// unambiguous pair in this actor's own pose list, retaining every other tag.
private struct PortraitVariant: Identifiable {
  let id: String
  let title: String
  let enabled: Bool
  let target: Int

  static func choices(poses: [PortraitSet.Piece], current: Int) -> [PortraitVariant] {
    guard poses.indices.contains(current), poses.count > 1 else { return [] }
    let tags = poses.map { $0.name.split(separator: "·", omittingEmptySubsequences: false) }
    let keys: [(String, Substring)] = [("hair", "体毛"), ("accessory", "饰物")]
    return keys.compactMap { id, title in
      let base = tags[current].filter { $0 != title }
      guard !base.isEmpty, !base.contains(where: \.isEmpty) else { return nil }
      var off: Int?
      var on: Int?
      for i in tags.indices {
        if tags[i] == base {
          guard off == nil else { return nil }
          off = i
        } else if tags[i].count == base.count + 1, tags[i].filter({ $0 != title }) == base {
          guard on == nil else { return nil }
          on = i
        }
      }
      guard let off, let on, current == off || current == on, poses[off].path != poses[on].path else { return nil }
      return PortraitVariant(id: id, title: String(title), enabled: current == on,
                             target: current == on ? off : on)
    }
  }
}

/// Cropping the original 1280-pixel canvas by 320 pixels on each side
/// corresponds to a quarter-width translation. The stage remains fullscreen.
@MainActor
struct PortraitRoom: View {
  typealias Field = PortraitBoard.Field
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  let close: () -> Void
  @State private var stage = PortraitBoard()
  @State private var picker: Field?
  @State private var hidden = false
  @State private var guided = false

  private var actor: PortraitSet? {
    guard let i = stage.current.actor, skin.cast.indices.contains(i) else { return nil }
    return skin.cast[i]
  }
  private var frame: FrameSpec {
    stage.frame(cast:skin.cast,backdrops:skin.backdrops,canvas:shelf.canvas,shift:skin.standingShift)
  }
  private var panelAtRight: Bool { stage.active == 0 }

  private func count(_ field: Field) -> Int {
    switch field {
    case .actor: return skin.cast.count
    case .pose: return actor?.poses.count ?? 0
    case .face: return actor?.faces.count ?? 0
    case .background: return skin.backdrops.count
    }
  }
  private func label(_ field: Field, _ i: Int) -> String {
    guard (0..<count(field)).contains(i) else { return "未放置" }
    switch field {
    case .actor: return skin.cast[i].name
    case .pose: return actor?.poses[i].name ?? ""
    case .face: return actor?.faces[i].name ?? ""
    case .background: return skin.backdropLabels[i]
    }
  }
  private func preview(_ field: Field, _ i: Int) -> String? {
    guard (0..<count(field)).contains(i) else { return nil }
    switch field {
    case .actor: return skin.cast[i].facePreview(0,pose:0)
    case .face: return actor?.facePreview(i,pose:stage.current.pose)
    case .background: return skin.backdropIndex[skin.backdrops[i]]
    case .pose: return actor?.poses[i].preview
    }
  }

  private func move(_ field: Field, _ delta: Int) {
    let n=count(field)
    stage.move(field,count:n,by:delta)
  }
  private func dismiss() {
    if guided { guided=false }
    else if picker != nil { picker=nil }
    else if hidden { hidden=false }
    else { close() }
  }

  var body: some View {
    ZStack {
      Color.black
      GalleryImage(specification:frame,thumbnail:false)
        .frame(width:layout.width,height:layout.height)
        .contentShape(Rectangle())
        .onTapGesture { if picker != nil { picker=nil } else { hidden.toggle() } }
        .gesture(DragGesture(minimumDistance:36).onEnded { gesture in
          guard picker == nil else { return }
          let d = gesture.translation
          if abs(d.width)>abs(d.height) {
            move(.actor,d.width < 0 ? 1 : -1)
          } else {
            move(.face,d.height<0 ? 1 : -1)
          }
        })
        .accessibilityIdentifier("portrait-stage")
      if !hidden && !guided {
        HStack(spacing:0) {
          if panelAtRight { tools } else { panel }
          Spacer()
          if panelAtRight { panel } else { tools }
        }
        .allowsHitTesting(picker == nil)
        .accessibilityHidden(picker != nil)
      }
      if let picker { chooser(picker) }
      if guided, let atlas=skin.controls, atlas.standing?.isEmpty==false {
        GuidedPortrait(skin:skin,layout:layout,atlas:atlas,close:{ guided=false })
      }
    }
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape) { dismiss() }
    .onAppear { stage.centreFront = skin.centreFront }
  }

  private var tools: some View {
    ScrollView(showsIndicators:false) {
      VStack(spacing: 5) {
      Button("返回", action: close).accessibilityIdentifier("portrait-close")
      Button("隐藏") { hidden = true }.accessibilityIdentifier("portrait-hide")
      Button("存图") { shelf.exportOriginal(frame) }.disabled(shelf.exporting)
        .accessibilityIdentifier("portrait-export")
      if skin.controls?.standing?.isEmpty == false {
        Button("分步布置") { guided=true }.accessibilityIdentifier("portrait-setup")
      }
      if let actor {
        ForEach(PortraitVariant.choices(poses: actor.poses, current: stage.current.pose)) { option in
          Button(option.title + (option.enabled ? " · 开" : " · 关")) {
            stage.choose(.pose, option.target)
          }
          .buttonStyle(FileButtonStyle(skin: skin, selected: option.enabled))
          .accessibilityIdentifier("portrait-variant-" + option.id)
          .accessibilityLabel(option.title)
          .accessibilityValue(option.enabled ? "开" : "关")
        }
      }
      Spacer(minLength: 0)
      }
    }
    .buttonStyle(FileButtonStyle(skin: skin))
    .frame(width: 84,height:max(44,layout.height-12)).padding(6)
  }

  private var panel: some View {
    ScrollView(showsIndicators:false) {
      VStack(spacing:5) {
        GoldScript(text:"立绘鉴赏",size:layout.phone ? 19:26,spacing:4)
          .frame(height:layout.phone ? 29:50)
        HStack(spacing:2) {
          ForEach(0..<3,id: \.self) { slot in
            Button {
              stage.active=slot
            } label: {
              Text(["左","中","右"][slot]+(stage.slots[slot].actor != nil ? " ◆" : ""))
            }
            .buttonStyle(SlateButtonStyle(active:stage.active == slot))
            .accessibilityIdentifier("portrait-position-\(slot)")
          }
        }
        ForEach(Field.allCases) { field in
          if field == .actor || count(field) > 0 { control(field) }
        }
        HStack(spacing:2) {
          Button("清空") { stage.choose(.actor,-1) }.disabled(!stage.visible)
            .accessibilityIdentifier("portrait-clear")
          Button(stage.centreFront ? "中位在前" : "中位在后") { stage.centreFront.toggle() }
            .accessibilityIdentifier("portrait-order")
        }.buttonStyle(SlateButtonStyle(pointSize:15))
      }.padding(.horizontal,5).padding(.vertical,6)
    }
    .frame(width:max(183,min(284,layout.width*0.295)),height:layout.height)
    .background(StoneBackdrop(skin:skin,opacity:0.965))
    .modifier(Beveled(metallic:true))
  }

  private func control(_ field: Field) -> some View {
    let n=count(field), selected=stage.index(field)
    return VStack(spacing:0) {
      HStack {
        Text(field.title)
        Spacer()
        Text("\(selected+1) / \(n)").monospacedDigit()
      }
      .font(Antique.type(layout.phone ? 13:16)).foregroundColor(Antique.ivory)
      .padding(.horizontal,8).frame(height:19).background(Antique.night.opacity(0.84))
      HStack(spacing:1) {
        Button("〈") { move(field,-1) }
          .accessibilityLabel("上一项" + field.title).accessibilityIdentifier(field.id+"-previous")
          .buttonStyle(SlateButtonStyle()).frame(width:44).disabled(n<2 && selected>=0)
        Button {
          picker=field
        } label: {
          Text(label(field,selected)).lineLimit(2).minimumScaleFactor(0.72)
            .font(Antique.type(layout.phone ? 15:18)).foregroundColor(.white)
            .frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier(field.id+"-list")
        Button("〉") { move(field,1) }
          .accessibilityLabel("下一项" + field.title).accessibilityIdentifier(field.id+"-next")
          .buttonStyle(SlateButtonStyle()).frame(width:44).disabled(n<2 && selected>=0)
      }
    }
  }

  private func chooser(_ field: Field) -> some View {
    ZStack {
      Color.black.opacity(0.76).contentShape(Rectangle()).onTapGesture { picker=nil }
      VStack(spacing:4) {
        HStack {
          GoldScript(text:"选择"+field.title,size:21,spacing:3)
          Spacer()
          Button("返回") { picker=nil }
            .buttonStyle(FileButtonStyle(skin:skin)).frame(width:96)
        }
        ScrollViewReader { proxy in
          ScrollView {
            LazyVGrid(columns:[GridItem(.adaptive(minimum:layout.phone ? 159:201),spacing:6)],spacing:4) {
              ForEach(0..<count(field),id: \.self) { i in
                Button {
                  stage.choose(field,i)
                  picker=nil
                } label: {
                  HStack(spacing:5) {
                    if let path = preview(field,i) {
                      PickerImage(path:path)
                        .frame(width:field == .background ? 76 : 52, height:52)
                        .accessibilityHidden(true)
                    }
                    Text(label(field,i)).lineLimit(2).multilineTextAlignment(.leading)
                      .frame(maxWidth:.infinity,alignment:preview(field,i) == nil ? .center : .leading)
                  }.padding(.horizontal,4)
                }
                .buttonStyle(SlateButtonStyle(active:i==stage.index(field),
                                              height:field == .pose ? 48 : 68, pointSize: layout.phone ? 15 : 17))
                .accessibilityLabel(label(field,i))
                .accessibilityIdentifier(field.id+"-item-\(i)").id(i)
              }
            }
          }.onAppear {
            if stage.index(field)>0 { proxy.scrollTo(stage.index(field),anchor:.center) }
          }
        }
      }
      .padding(.horizontal,12).padding(.vertical,6)
      .frame(width:layout.width*0.86,height:layout.height*0.91)
      .background(StoneBackdrop(skin:skin))
      .modifier(Beveled(metallic:true))
    }.accessibilityAddTraits(.isModal)
  }
}

/// Menu sheets and stage layers are separate. A thumbnail uses the exact
/// original button region; the composition never contains menu pixels.
@MainActor
struct IndexedPortraitRoom: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  let atlas: PortraitAtlas
  let close: () -> Void
  @State private var tour = PortraitTour()
  @State private var hidden = false
  @State private var normal: UIImage?
  @State private var selected: UIImage?
  @State private var loaded: Int?

  private var option: ScriptSetting? {
    shelf.index?.story.catalogueSwitches.first { $0.flag == atlas.displayFlag }
  }
  private var alternate: Bool { option.map { shelf.flagBinding($0).wrappedValue } ?? false }
  private var sheet: Int? { tour.sheet(atlas,alternate:alternate) }
  private var frame: FrameSpec {
    tour.frame(atlas,backdrops:skin.backdrops,canvas:shelf.canvas,
               shift:skin.standingShift,alternate:alternate)
  }
  private var heading: String {
    switch tour.step {
    case .home: return "立绘鉴赏"
    case .pose: return ["左侧","中间","右侧"][tour.active] + " · " + atlas.groups[tour.draft.group].name
    case .expression: return "选择表情"
    case .reserved: return "原稿保留"
    case .background: return "选择背景"
    case .preview: return "预览"
    }
  }
  private func dismiss() {
    if hidden { hidden = false }
    else if tour.step == .home { close() }
    else { tour.back() }
  }
  private func prepare(_ id: Int?) async {
    loaded = nil
    normal = nil
    selected = nil
    guard let id else { return }
    let first = await skin.portraitSheet(id,selected:false)
    guard !Task.isCancelled, sheet == id else { return }
    normal = first
    loaded = id
    let active = await skin.portraitSheet(id,selected:true)
    guard !Task.isCancelled, sheet == id else { return }
    selected = active
  }

  var body: some View {
    ZStack {
      Color.black
      if tour.step == .preview {
        display
      } else {
        VStack(spacing:5) {
          header
          if tour.step == .pose { actors }
          ScrollView(.vertical,showsIndicators:false) {
            choices
          // Supplemental pages have no sheet. Give each a separate scroll position.
          }.id(sheet ?? -(tour.page + 1)).frame(maxHeight:.infinity)
        }
        .padding(7)
        .background(StoneBackdrop(skin:skin,opacity:0.98))
        .modifier(Beveled(metallic:true))
      }
    }
    .frame(width:layout.width,height:layout.height)
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape) { dismiss() }
    .modifier(LocalMenuKeys(panel:.chronicle,enabled:skin.third,pages:tour.pageCount(atlas)>1) { key in
      switch key {
      case .back: dismiss()
      case .left,.right: tour.turn(key == .left ? -1 : 1,in:atlas)
      default: break
      }
    })
    .task(id:sheet) { await prepare(sheet) }
  }

  private var display: some View {
    ZStack(alignment:.topTrailing) {
      GalleryImage(specification:frame,thumbnail:false)
        .frame(width:layout.width,height:layout.height)
        .contentShape(Rectangle())
        .onTapGesture { if hidden { hidden = false } else { tour.back() } }
        .accessibilityIdentifier("portrait-stage")
      if !hidden {
        HStack(spacing:4) {
          Button("隐藏") { hidden = true }.accessibilityIdentifier("portrait-hide")
          Button("存图") { shelf.exportOriginal(frame) }
            .disabled(shelf.exporting).accessibilityIdentifier("portrait-export")
          Button("返回",action:dismiss).accessibilityIdentifier("portrait-preview-close")
        }
        .buttonStyle(SlateButtonStyle())
        .frame(width:min(layout.width-12,260)).padding(6)
      }
    }
  }

  private var header: some View {
    HStack(spacing:5) {
      GoldScript(text:heading,size:layout.phone ? 17 : 22,spacing:2)
        .lineLimit(1).minimumScaleFactor(0.7)
      Spacer(minLength:0)
      if tour.step == .expression, tour.currentPose(atlas).extraCount > 0 {
        Button("原稿保留") { tour.openSupplement(atlas) }
          .buttonStyle(SlateButtonStyle(pointSize:15)).frame(width:94)
          .accessibilityIdentifier("portrait-reserved")
      }
      if tour.pageCount(atlas) > 1 {
        Button("〈") { tour.turn(-1,in:atlas) }
          .accessibilityLabel("上一页").accessibilityIdentifier("portrait-previous")
          .buttonStyle(SlateButtonStyle()).frame(width:48)
        Text("\(tour.page+1) / \(tour.pageCount(atlas))")
          .monospacedDigit().foregroundColor(Antique.ivory)
        Button("〉") { tour.turn(1,in:atlas) }
          .accessibilityLabel("下一页").accessibilityIdentifier("portrait-next")
          .buttonStyle(SlateButtonStyle()).frame(width:48)
      }
      if tour.step == .pose {
        Button("清空") { tour.clear() }
          .disabled(tour.slots[tour.active] == nil)
          .buttonStyle(SlateButtonStyle()).frame(width:74)
          .accessibilityIdentifier("portrait-clear")
      }
      Button("返回",action:dismiss)
        .buttonStyle(FileButtonStyle(skin:skin)).frame(width:90)
        .accessibilityIdentifier(tour.step == .home ? "portrait-close" : "portrait-back")
    }.frame(minHeight:44)
  }

  private var actors: some View {
    ScrollView(.horizontal,showsIndicators:false) {
      HStack(spacing:4) {
        Button(tour.draft.mode == 0 ? "姿态 A" : "姿态 B") { tour.toggleVariant() }
          .buttonStyle(SlateButtonStyle(active:tour.draft.mode == 1)).frame(width:84)
          .accessibilityIdentifier("portrait-variant")
        if let option {
          let value = shelf.flagBinding(option)
          Button(option.label) { value.wrappedValue.toggle() }
            .buttonStyle(SlateButtonStyle(active:value.wrappedValue)).frame(width:100)
            .accessibilityValue(value.wrappedValue ? "开" : "关")
            .accessibilityIdentifier("portrait-option")
        }
        ForEach(atlas.groups.indices,id:\.self) { n in
          Button(atlas.groups[n].name) { tour.selectGroup(n,in:atlas) }
            .buttonStyle(SlateButtonStyle(active:tour.draft.group == n)).frame(width:108)
            .accessibilityIdentifier("portrait-actor-\(n)")
        }
      }
    }.frame(height:46)
  }

  @ViewBuilder private var choices: some View {
    if tour.step == .home {
      LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:6),count:3),spacing:6) {
        ForEach(0..<3,id:\.self) { slot in tile(slot) }
      }
      HStack(spacing:6) {
        tile(3)
        if tour.background != nil { tile(4) }
      }
    } else if tour.step == .reserved {
      LazyVGrid(columns:[GridItem(.adaptive(minimum:layout.phone ? 144 : 202),spacing:6)],spacing:6) {
        ForEach(tour.entries(atlas,backdrops:skin.backdrops.count),id:\.self) { item in
          reserveTile(item)
        }
      }
    } else {
      let width:CGFloat = tour.step == .background ? 142 : (tour.step == .expression ? 83 : 98)
      LazyVGrid(columns:[GridItem(.adaptive(minimum:width),spacing:5)],spacing:6) {
        ForEach(tour.entries(atlas,backdrops:skin.backdrops.count),id:\.self) { i in tile(i) }
      }
    }
  }
  private func caption(_ i:Int) -> String {
    switch tour.step {
    case .home:
      if i < 3 {
        let side = ["左侧","中间","右侧"][i]
        return side + (tour.slots[i].map { " · " + atlas.groups[$0.group].name } ?? "")
      }
      return i == 3 ? "背景" : "组合预览"
    case .pose: return "姿势 \(i+1)"
    case .expression: return "表情 \(i+1)"
    case .background: return skin.backdropLabels[i]
    case .reserved:
      let declared = tour.currentPose(atlas).retained?.count ?? 0
      return i < declared ? "原版鉴赏声明 \(i+1)" : "原稿独立组合 \(i-declared+1)"
    case .preview: return ""
    }
  }
  private func isChosen(_ i:Int) -> Bool {
    switch tour.step {
    case .home: return i < 3 ? tour.slots[i] != nil : (i == 3 && tour.background != nil)
    case .background: return tour.background == i
    case .pose, .expression, .reserved:
      guard let current = tour.slots[tour.active],
            current.group == tour.draft.group, current.mode == tour.draft.mode else { return false }
      if tour.step == .pose { return current.pose == i }
      if tour.step == .reserved { return current.pose == tour.draft.pose && current.supplement == i }
      return current.pose == tour.draft.pose && current.supplement == nil && current.face == i
    case .preview: return false
    }
  }
  @ViewBuilder private func reserveTile(_ i:Int) -> some View {
    if let original = tour.supplementalFrame(atlas,item:i,alternate:alternate) {
      Button {
        tour.choose(i,in:atlas,backdrops:skin.backdrops.count)
      } label: {
        VStack(spacing:3) {
          GalleryImage(specification:original,thumbnail:true).aspectRatio(16.0/9,contentMode:.fit)
          Text(caption(i)).font(Antique.type(15)).lineLimit(1).minimumScaleFactor(0.75)
            .foregroundColor(isChosen(i) ? Antique.gilt : Antique.ivory)
        }
        .padding(4).background(Antique.night.opacity(0.83))
        .overlay(Rectangle().stroke(Antique.gilt.opacity(isChosen(i) ? 1 : 0.32)))
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(caption(i))
      .accessibilityIdentifier("portrait-preserved-\(i)")
    }
  }
  private func tile(_ i:Int) -> some View {
    let item = caption(i)
    let region = tour.rect(i)
    let height:CGFloat = tour.step == .pose ? (layout.phone ? 122 : 180)
        : (tour.step == .home ? (layout.phone ? 77 : 120) : (layout.phone ? 68 : 97))
    let ready = sheet != nil && loaded == sheet
    return Button {
      tour.choose(i,in:atlas,backdrops:skin.backdrops.count)
    } label: {
      Text(item).font(Antique.type(layout.phone ? 14:17)).lineLimit(1).minimumScaleFactor(0.75)
    }
    .buttonStyle(PortraitSheetStyle(normal:ready ? normal : nil, active:ready ? selected : nil,
                                   region:region, chosen:isChosen(i), height:height))
    .accessibilityLabel(item)
    .accessibilityIdentifier("portrait-\(tour.step)-\(i)")
  }
}

private struct PortraitSheetStyle: ButtonStyle {
  let normal: UIImage?
  let active: UIImage?
  let region: CGRect?
  let chosen: Bool
  let height: CGFloat
  func makeBody(configuration: Configuration) -> some View {
    let highlighted = configuration.isPressed || chosen
    let bitmap = (highlighted ? (active ?? normal) : normal)?.cgImage
    return VStack(spacing:2) {
      Group {
        if let region, let bitmap, CGRect(x:0,y:0,width:bitmap.width,height:bitmap.height).contains(region),
           let sample = bitmap.cropping(to:region) {
          Image(uiImage:UIImage(cgImage:sample)).resizable().scaledToFit()
        } else {
          Color.clear
        }
      }.frame(maxWidth:.infinity).frame(height:height)
      configuration.label.frame(maxWidth:.infinity).frame(height:24)
        .foregroundColor(highlighted ? Antique.gilt : Antique.ivory)
    }
    .padding(3)
    .background(Antique.night.opacity(highlighted ? 0.95 : 0.67))
    .overlay(Rectangle().stroke(Antique.gilt.opacity(highlighted ? 1 : 0.32),
                                lineWidth:highlighted ? 2 : 1))
    .contentShape(Rectangle())
  }
}

/// The original multi-step picker is available alongside direct editing.
/// A cancelled setup never overwrites the player's current composition.
@MainActor
private struct GuidedPortrait: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let layout: StageLayout
  let atlas: ControlAtlas
  let close: () -> Void
  @State private var draft: PortraitSetup
  @State private var choosing = false
  @State private var displaying = false
  @State private var resultBar = true
  @State private var group = 0
  @State private var large = false
  @State private var hair = true
  @State private var page = 0

  init(skin: ClassicSkin,layout: StageLayout,atlas: ControlAtlas,close: @escaping () -> Void) {
    self.skin=skin
    self.layout=layout
    self.atlas=atlas
    self.close=close
    _draft=State(initialValue:PortraitSetup(centreFront:skin.centreFront))
  }
  private var phase: Int { draft.step.rawValue }
  private var header: String { ["选择姿态","选择表情","选择背景","确认布置"][phase] }
  private var category: String { ["pose","expression","background","background"][phase] }
  private var field: String { choosing ? "standing_\(category)Base" : "standing_stageBase" }
  private var groups: [ControlAtlas.Selection] { atlas.standing ?? [] }
  private var preview: FrameSpec {
    draft.stage.frame(cast:skin.cast,backdrops:skin.backdrops,canvas:shelf.canvas,shift:skin.standingShift)
  }
  private func selectSlot(_ i: Int) {
    draft.edit(i)
    page=0
    choosing=true
  }
  private func back() {
    if displaying { displaying=false }
    else if choosing { choosing=false }
    else if draft.step == .pose { close() }
    else { draft.back() }
  }
  var body: some View {
    ZStack {
      if displaying {
        GalleryImage(specification:preview,thumbnail:false)
          .frame(width:layout.width,height:layout.height)
          .contentShape(Rectangle()).onTapGesture { resultBar.toggle() }
          .overlay(alignment:.top) {
            if resultBar {
              HStack {
                Button("存图") { shelf.exportOriginal(preview) }.disabled(shelf.exporting).frame(width:85)
                Spacer()
                Button("返回") { displaying=false }.frame(width:85)
              }.buttonStyle(FileButtonStyle(skin:skin)).padding(6)
            }
          }
      } else {
        OriginalBackground(skin:skin,key:field)
        Color.black.opacity(0.27).allowsHitTesting(false)
        VStack(spacing:4) {
          HStack(spacing:5) {
            GoldScript(text:header,size:layout.phone ? 17:21,spacing:2)
            Spacer()
            if choosing && draft.step == .pose {
              toggle("standing_type_"+(large ? "large":"normal"),large ? "近景":"普通",large) {
                large.toggle()
                page=0
              }
              if atlas.standingHair?.isEmpty == false {
                toggle("standing_hair_"+(hair ? "on":"off"),hair ? "体毛开":"体毛关",hair) {
                  hair.toggle()
                }
              }
              toggle("standing_clear","清空",false) {
                draft.setPose(nil)
                choosing=false
              }
            }
            Button(choosing ? "返回":"退出") {
              if choosing { choosing=false } else { close() }
            }.buttonStyle(FileButtonStyle(skin:skin)).frame(width:72)
              .accessibilityIdentifier("setup-close")
          }.padding(.horizontal,7).background(StoneBackdrop(skin:skin))
          if choosing {
            choices
          } else {
            slots
            controls
          }
        }.padding(6)
      }
    }
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape) { back() }
  }
  private func toggle(_ key:String,_ title:String,_ selected:Bool,_ action:@escaping ()->Void) -> some View {
    ArtFilter(skin:skin,slot:key,label:title,selected:selected,action:action)
      .accessibilityIdentifier(key)
  }

  @ViewBuilder private var slots: some View {
    if draft.step == .confirm {
      GalleryImage(specification:preview,thumbnail:true)
        .aspectRatio(shelf.canvas.aspect,contentMode:.fit)
        .modifier(Beveled(metallic:true))
    } else if draft.step == .background {
      Button { choosing=true; page=0 } label: {
        ZStack {
          if draft.hasBackground {
            GalleryImage(specification:FrameSpec(background:skin.backdrops[draft.stage.setting]),thumbnail:true)
          } else {
            ControlStamp(skin:skin,slot:"standing_background")
          }
          Text(draft.hasBackground ? "更换背景":"选择背景")
            .padding(6).background(Color.black.opacity(0.77)).foregroundColor(.white)
        }
        .aspectRatio(shelf.canvas.aspect,contentMode:.fit).modifier(Beveled(metallic:true))
      }.buttonStyle(OriginalPress()).accessibilityIdentifier("setup-background")
    } else {
      HStack(spacing:5) {
        ForEach(0..<3, id: \.self) { i in position(i) }
      }.frame(maxHeight:.infinity)
    }
  }
  private func position(_ slot:Int) -> some View {
    let pos=draft.stage.slots[slot], side=["left","center","right"][slot]
    let person=pos.actor.map { skin.cast[$0] }
    let valid=draft.step == .pose || person != nil
    return Button { selectSlot(slot) } label: {
      VStack(spacing:2) {
        ZStack {
          ControlStamp(skin:skin,slot:"standing_preview_\(side)")
          if let person {
            GalleryImage(specification:person.frame(background:nil,pose:pos.pose,
                         face:draft.faceSelected(slot) ? pos.face:-1),thumbnail:true,clear:true)
          }
          ControlStamp(skin:skin,slot:"standing_\(category)_\(side)")
        }.aspectRatio(shelf.canvas.aspect,contentMode:.fit)
        Text(["左侧","中间","右侧"][slot]+" · "+(person?.name ?? "空位"))
          .font(Antique.type(15)).foregroundColor(Antique.ivory)
          .lineLimit(1).minimumScaleFactor(0.7)
        if draft.step == .expression, let person {
          Text(draft.faceSelected(slot) ? person.faces[pos.face].name:"选择表情")
            .font(Antique.type(14)).foregroundColor(Antique.gilt)
        }
      }.padding(4).frame(maxWidth:.infinity,minHeight:56)
        .background(StoneBackdrop(skin:skin)).modifier(Beveled(metallic:valid))
    }.buttonStyle(OriginalPress()).disabled(!valid).opacity(valid ? 1:0.48)
     .accessibilityIdentifier("setup-position-\(slot)")
  }

  private var controls: some View {
    HStack(spacing:8) {
      if phase>0 { toggle("standing_back_\(phase-1)","上一步",false) { draft.back() } }
      Spacer(minLength:2)
      if phase<3 {
        ControlStamp(skin:skin,slot:"standing_step_\(phase)").frame(width:80,height:55)
        Spacer(minLength:2)
        toggle("standing_next_\(phase)","下一步",draft.ready) { draft.next() }
          .disabled(!draft.ready)
      } else {
        Button {
          resultBar=true
          displaying=true
        } label: {
          HStack(spacing:6) {
            ControlStamp(skin:skin,slot:"standing_confirm").frame(maxWidth:310,maxHeight:44)
            Text("查看立绘").foregroundColor(Antique.ivory).fixedSize()
          }.padding(.horizontal,10).frame(minHeight:44)
            .background(StoneBackdrop(skin:skin)).modifier(Beveled(metallic:true))
        }.buttonStyle(OriginalPress()).accessibilityIdentifier("setup-confirm")
      }
    }.frame(height:56)
  }

  private func poses(_ number:Int) -> [ControlAtlas.Position] {
    guard groups.indices.contains(number) else { return [] }
    let group=groups[number]
    let base=large ? group.large:group.normal
    guard hair, let pairs=atlas.standingHair else { return base }
    return base.map { pose in
      guard let match=pairs.first(where:{ $0.actorIndex==pose.actorIndex && $0.poseIndex==pose.poseIndex })
      else { return pose }
      return ControlAtlas.Position(actorIndex:pose.actorIndex,poseIndex:match.hairPoseIndex)
    }
  }
  private func groupName(_ i: Int) -> String {
    guard let pos=groups[i].normal.first ?? groups[i].large.first else { return "第 \(i+1) 组" }
    let name=skin.cast[pos.actorIndex].name
    return name.components(separatedBy:" · ").first ?? name
  }
  private var filters: some View {
    ScrollView(.horizontal,showsIndicators:false) {
      HStack(spacing:4) {
        ForEach(groups.indices, id: \.self) { i in
          let key=atlas.key("standingGroup_\(i)",with:shelf.controlFlags)
          ArtFilter(skin:skin,slot:key,label:groupName(i),selected:i==group) {
            group=i
            page=0
          }.accessibilityIdentifier("setup-group-\(i)")
        }
      }
    }.frame(height:45)
  }
  private var pages: [[Int]] {
    if draft.step == .background { return atlas.standingBackgrounds ?? [] }
    let values: [Int]
    let strideLength: Int
    if draft.step == .pose {
      values=Array(poses(group).indices)
      strideLength=atlas.posePageSize ?? 10
    } else if let person=draft.stage.current.actor {
      values=atlas.standingExpressions?[person] ?? Array(skin.cast[person].faces.indices)
      strideLength=atlas.expressionPageSize ?? 28
    } else { return [] }
    return stride(from:0,to:values.count,by:strideLength).map { start in
      Array(values[start..<min(values.count,start+strideLength)])
    }
  }

  private func arrow(_ delta:Int,last:Int) -> some View {
    let slot="standing_\(category)"+(delta<0 ? "Left":"Right")
    return Button { page+=delta } label: {
      ControlStamp(skin:skin,slot:slot)
        .frame(width:44).frame(maxHeight:.infinity)
        .background(Color.black.opacity(0.45)).contentShape(Rectangle())
    }.buttonStyle(OriginalPress()).accessibilityLabel(delta<0 ? "上一页":"下一页")
      .accessibilityIdentifier(slot).disabled(!(0...last).contains(page+delta))
      .opacity((0...last).contains(page+delta) ? 1:0.38)
  }
  private var choices: some View {
    let lists=pages
    let options=poses(group)
    let columns = draft.step == .expression ? 7:5
    return VStack(spacing:3) {
      if draft.step == .pose { filters }
      HStack(spacing:4) {
        arrow(-1,last:max(0,lists.count-1))
        ScrollView {
          if lists.indices.contains(page) {
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:4),count:columns),spacing:5) {
              ForEach(lists[page], id: \.self) { item in
                choice(item,poses:options)
              }
            }.padding(3)
          }
        }.id("\(phase)/\(group)/\(large)/\(page)")
        arrow(1,last:max(0,lists.count-1))
      }
      Text("\(min(page+1,lists.count)) / \(lists.count)").monospacedDigit()
        .foregroundColor(Antique.ivory).padding(.horizontal,12)
        .background(StoneBackdrop(skin:skin))
    }
  }

  @ViewBuilder private func choice(_ index:Int,poses:[ControlAtlas.Position]) -> some View {
    if draft.step == .pose, poses.indices.contains(index) {
      let position=poses[index]
      let actor=skin.cast[position.actorIndex]
      let piece=actor.poses[position.poseIndex]
      tile(preview:nil,frame:actor.frame(background:nil,pose:position.poseIndex,face:0),label:piece.name) {
        draft.setPose(position)
        choosing=false
      }
    } else if draft.step == .expression, let id=draft.stage.current.actor {
      let actor=skin.cast[id]
      let pose=draft.stage.current.pose
      tile(preview:actor.facePreview(index,pose:pose),frame:actor.frame(background:nil,pose:pose,face:index),
           label:actor.faces[index].name) {
        draft.setFace(index)
        choosing=false
      }
    } else if draft.step == .background {
      let file=skin.backdrops[index]
      tile(preview:skin.backdropIndex[file],frame:FrameSpec(background:file),label:skin.backdropLabels[index]) {
        draft.setBackground(index)
        choosing=false
      }
    }
  }
  private func tile(preview:String?,frame:FrameSpec,label:String,action:@escaping ()->Void) -> some View {
    Button(action:action) {
      VStack(spacing:2) {
        GalleryImage(specification:frame,thumbnail:true,preview:preview)
          .aspectRatio(draft.step == .expression ? 1:shelf.canvas.aspect,contentMode:.fit)
          .frame(minHeight:40)
        Text(label).lineLimit(1).minimumScaleFactor(0.65)
          .font(Antique.type(layout.phone ? 13:16)).foregroundColor(Antique.ivory)
      }.padding(3).frame(maxWidth:.infinity,minHeight:55).background(StoneBackdrop(skin:skin))
        .modifier(Beveled(metallic:true))
    }.buttonStyle(OriginalPress()).accessibilityLabel(label)
  }
}
