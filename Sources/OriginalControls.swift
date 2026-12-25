import SwiftUI
import UIKit

/// The opening notices and the story's staff pages share one click / timeout
/// state machine. No display link is needed while a card is holding still.
@MainActor
struct OriginalSlideshow: View {
  @EnvironmentObject private var shelf: Shelf
  @Environment(\.accessibilityReduceMotion) private var systemReduced
  let skin: ClassicSkin
  let keys: [String]
  let opening: Bool
  var onCard: (Int) -> Void = { _ in }
  let completion: () -> Void
  @State private var current = 0
  @State private var opacity = 0.0
  @State private var inputReady = false
  @State private var finished = false
  @State private var exiting = false
  @State private var skipAll = false
  @State private var remaining: Double?
  @State private var started: Double?
  @State private var cueRemaining: Double?
  @State private var scoreFade: CreditFade?

  private var advanceKey: String { "\(current)/\(shelf.foreground)/\(exiting)" }
  private var launch: LaunchTiming? { opening ? shelf.index?.story.theme?.launchTiming : nil }
  private var fade: Double {
    (shelf.prefs.reducedMotion || systemReduced) ? 0 : Double(shelf.index?.story.theme?.presentation?.fadeMS ?? 320)/1000
  }
  private var hold: Double {
    if let times=launch?.holdsMS, times.indices.contains(current) {
      return Double(times[current])/1000
    }
    if let plan=shelf.index?.story.theme?.presentation {
      let times=opening ? plan.openingMS:plan.creditsMS
      if times.indices.contains(current) { return Double(times[current])/1000 }
    }
    return opening || current>0 ? 4 : 6
  }
  private func step(skip: Bool) {
    guard inputReady, !exiting, !finished else { return }
    inputReady=false
    skipAll=skip
    scoreFade?.finish()
    exiting=true
  }
  private var caption: String {
    if !opening { return "\(current+1) / \(keys.count)" }
    switch current {
    case 0: return "本作纯属虚构，与现实中的团体、地名和设施无关。"
    case 1: return "现实中模仿本作的行为可能触犯法律，请勿模仿。"
    default: return ""
    }
  }
  var body: some View {
    ZStack(alignment:.bottom) {
      Color.black
      if keys.indices.contains(current) {
        OriginalBackground(skin:skin,key:keys[current]).opacity(opacity)
      }
      Color.clear.contentShape(Rectangle()).onTapGesture { step(skip:false) }
        .accessibilityLabel("下一页").accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(opening ? "intro-next":"staff-next")
      HStack(spacing:8) {
        Text(caption).font(Antique.type(16)).foregroundColor(.white)
          .lineLimit(2).minimumScaleFactor(0.78).allowsHitTesting(false)
        Spacer(minLength:3)
        Button { step(skip:true) } label: {
          Text("跳过  〉").font(Antique.type(16)).foregroundColor(Antique.ivory)
            .frame(minWidth:82,minHeight:44).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!inputReady)
         .accessibilityIdentifier(opening ? "skip-intro":"skip-staff")
      }.padding(.leading,12).background(Color.black.opacity(0.76))
    }
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape) { step(skip:true) }
    .onChange(of:shelf.foreground) { active in
      if !active {
        scoreFade?.pause(at:ProcessInfo.processInfo.systemUptime)
        inputReady=false
      }
      if !active, let start=started, let duration=remaining {
        remaining=max(0,duration-(ProcessInfo.processInfo.systemUptime-start))
        started=nil
        inputReady=false
      }
    }
    .task(id:advanceKey) { await run() }
  }
  private func wait(_ seconds: Double) async throws {
    if seconds>0 { try await Task.sleep(nanoseconds:UInt64(seconds*1_000_000_000)) }
    try Task.checkCancellation()
    if !shelf.foreground { throw CancellationError() }
  }
  private func run() async {
    guard !finished, shelf.foreground, !Task.isCancelled else { return }
    guard keys.indices.contains(current) else { finished=true; completion(); return }
    do {
      if exiting {
        withAnimation(fade>0 ? .linear(duration:fade):nil) { opacity=0 }
        try await wait(fade)
        if skipAll || current+1==keys.count {
          finished=true
          completion()
        } else {
          current+=1
          remaining=nil
          started=nil
          cueRemaining=nil
          exiting=false
        }
        return
      }
      if remaining==nil {
        let delay = opening && current==0 ? 0 : fade
        withAnimation(delay>0 ? .linear(duration:delay):nil) { opacity=1 }
        try await wait(delay)
        remaining = hold
        if let cue=launch, cue.card==current+1, cue.delayMS>0 {
          // Use the same clock as the card. Its remaining time survives backgrounding.
          cueRemaining=max(0,hold-Double(cue.delayMS)/1000)
        } else {
          onCard(current+1)
        }
      }
      inputReady=true
      started=ProcessInfo.processInfo.systemUptime
      if let cue=cueRemaining, let left=remaining {
        try await wait(max(0,left-cue))
        guard !exiting, !finished else { return }
        cueRemaining=nil
        let now=ProcessInfo.processInfo.systemUptime
        remaining=max(0,left-(now-(started ?? now)))
        started=now
        onCard(current+1)
      }
      try await wait(remaining ?? 0)
      guard !exiting, !finished else { return }
      remaining=0
      started=nil
      if !opening, current+1==keys.count,
         let length=shelf.index?.story.theme?.presentation?.musicFadeMS, length>0 {
        var tail=scoreFade ?? CreditFade(milliseconds:length)
        let delay=tail.resume(at:ProcessInfo.processInfo.systemUptime)
        scoreFade=tail
        shelf.fadeStoryCredits(tail)
        try await wait(delay)
      }
      step(skip:false)
    } catch { return }
  }
}

/// Only the original on-disk control sheet is read here. It is completely
/// separate from the gallery's compositing and full-size photo pipeline.
@MainActor
struct ControlStamp: View {
  let skin: ClassicSkin
  let slot: String
  var selected = false
  @Environment(\.isEnabled) private var enabled
  @Environment(\.controlPressed) private var pressed
  @State private var loaded: Sheet?
  private struct Key: Hashable, Sendable {
    let skin: ObjectIdentifier
    let slot: String
    let cells: Int
  }
  private struct Sheet: @unchecked Sendable {
    let key: Key
    let frames: [UIImage]
  }

  var body: some View {
    let request = Key(skin:ObjectIdentifier(skin),slot:slot,cells:skin.controls?.cells[slot] ?? 0)
    let state = !enabled && request.cells == 4 ? 3 : pressed ? 1 : selected ? 2 : 0
    return ZStack {
      if let sheet=loaded, sheet.key==request, !sheet.frames.isEmpty {
        Image(uiImage:sheet.frames[min(state,sheet.frames.count-1)])
          .resizable().scaledToFit()
      }
    }
    .accessibilityHidden(true)
    .allowsHitTesting(false)
    .task(id:request) {
      guard request.cells>0 else { loaded=nil; return }
      let art=skin
      let work = Task.detached(priority:.userInitiated) { () -> Sheet? in
        var frames = [UIImage]()
        for cell in 0..<request.cells {
          guard !Task.isCancelled, let image=art.sprite(request.slot,columns:request.cells,state:cell)
          else { return nil }
          frames.append(image)
        }
        return Sheet(key:request,frames:frames)
      }
      let result = await withTaskCancellationHandler(operation:{ await work.value },
                                                     onCancel:{ work.cancel() })
      if !Task.isCancelled { loaded=result }
    }
  }
}

private struct ControlPress: EnvironmentKey {
  static let defaultValue = false
}

private extension EnvironmentValues {
  var controlPressed: Bool {
    get { self[ControlPress.self] }
    set { self[ControlPress.self]=newValue }
  }
}

/// Localized keys keep the beveled borders, lighting and interaction state
/// of the title's own control sheets. Labels remain native dynamic text.
@MainActor
struct SourceBezel: View {
  let skin: ClassicSkin
  let key: String
  let columns: Int
  let column: Int
  var body: some View {
    if let bitmap = skin.image(key)?.cgImage, columns > 0, bitmap.width % columns == 0,
       column >= 0, column < columns {
      let width = bitmap.width / columns
      let x = width * column
      let edge = min(5,width/4)
      if edge >= 3,
         let leading = skin.crop(key,x,0,edge,bitmap.height),
         let fill = skin.crop(key,x+edge,0,2,bitmap.height),
         let trailing = skin.crop(key,x+width-edge,0,edge,bitmap.height) {
        HStack(spacing:0) {
          Image(uiImage:leading).resizable().frame(width:CGFloat(edge))
          Image(uiImage:fill).resizable()
          Image(uiImage:trailing).resizable().frame(width:CGFloat(edge))
        }.allowsHitTesting(false).accessibilityHidden(true)
      }
    }
  }
}

/// Three actual states. Keep the art's edges and tone while replacing the
/// printed caption with accessible, scalable native text. Controls with no
/// corresponding desktop role receive a matching mobile-only frame.
struct ThirdControlLabel<Label:View>: View {
  let skin: ClassicSkin
  let key: String
  let pressed: Bool
  let active: Bool
  let height: CGFloat
  let point: CGFloat
  let label: Label
  @Environment(\.isEnabled) private var enabled
  @State private var hover=false

  var body: some View {
    let state=ControlFrame.column(columns:3,enabled:enabled,selected:active,pressed:pressed,hover:hover)
    let inset=pressed && enabled
    let selected=(active || hover) && enabled
    return label.font(Antique.type(point)).lineLimit(2).minimumScaleFactor(0.65)
      .foregroundColor(selected ? Antique.gilt : Antique.ivory)
      .shadow(color:.black.opacity(0.9),radius:0.7,x:0.65,y:0.7)
      .padding(.horizontal,3).frame(maxWidth:.infinity).frame(height:max(36,height-5))
      .background {
        ZStack {
          Antique.deep
          if let image=skin.thirdFrame(key,state:state) {
            SourceBezel(skin:skin,key:key,columns:3,column:state)
            // Also retain the source's long horizontal ornaments without
            // painting the desktop Japanese caption under the translated one.
            Image(uiImage:image).resizable()
              .mask(Rectangle().strokeBorder(lineWidth:2.5))
            Color.black.opacity(inset ? 0.18:0.33).padding(2)
          } else {
            LinearGradient(colors:[Antique.indigo,Antique.deep,Antique.night],
                           startPoint:.top,endPoint:.bottom)
          }
        }
        .overlay(Rectangle().strokeBorder(Antique.gilt.opacity(selected ? 0.95:0.50),
                                           lineWidth:selected ? 1.25:0.6))
        .allowsHitTesting(false).accessibilityHidden(true)
      }
      .brightness(inset ? 0.12:0).opacity(enabled ? 1:0.46)
      .frame(minWidth:44,minHeight:max(44,height)).contentShape(Rectangle())
      .onHover { hover=$0 }
  }
}

/// The numbered buttons have the same meaning in both languages. Preserve
/// the complete letterform and all three states within a 44 pt tap target.
struct ThirdNumberStyle: ButtonStyle {
  let skin:ClassicSkin
  let key:String
  let active:Bool
  @State private var hover=false
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration:Configuration) -> some View {
    let state=ControlFrame.column(columns:3,enabled:enabled,selected:active,
                                  pressed:configuration.isPressed,hover:hover)
    return Group {
      if let face=skin.thirdFrame(key,state:state) {
        Image(uiImage:face).resizable().scaledToFit().frame(height:42)
      } else { configuration.label.foregroundColor(Antique.ivory) }
    }
    .frame(minWidth:44,maxWidth:.infinity,minHeight:44)
    .background(Antique.deep.opacity(0.72))
    .overlay(Rectangle().strokeBorder(Antique.gilt.opacity(active ? 1:0.16),lineWidth:active ? 1.5:0.6))
    .contentShape(Rectangle()).onHover { hover=$0 }
  }
}

struct ThirdButtonStyle: ButtonStyle {
  let skin:ClassicSkin
  let key:String
  var active=false
  var height:CGFloat=44
  var point:CGFloat=16
  func makeBody(configuration:Configuration) -> some View {
    ThirdControlLabel(skin:skin,key:key,pressed:configuration.isPressed,active:active,
                      height:height,point:point,label:configuration.label)
  }
}

@MainActor
struct SourceButtonStyle: ButtonStyle {
  enum Family { case setting, operation }
  let skin: ClassicSkin
  let key: String
  var columns = 4
  var family: Family = .setting
  var selected = false
  var height: CGFloat = 44
  var pointSize: CGFloat = 16
  @Environment(\.isEnabled) private var enabled
  @State private var hover = false

  @ViewBuilder
  func makeBody(configuration: Configuration) -> some View {
    if skin.third {
      ThirdControlLabel(skin:skin,key:key,pressed:configuration.isPressed,active:selected,
                        height:height,point:pointSize,label:configuration.label)
    } else if skin.contains(key) {
      let state = ControlFrame.column(columns:columns,enabled:enabled,selected:selected,
                                      pressed:configuration.isPressed,hover:hover)
      let menu = family == .operation
      let dark = menu && state != 1
      configuration.label
        .font(Antique.type(pointSize)).lineLimit(1).minimumScaleFactor(0.67)
        .foregroundColor(dark ? Color(red:0.025,green:0.04,blue:0.095) : (selected ? Antique.gilt : Antique.ivory))
        .shadow(color:dark ? .white.opacity(0.60) : .black.opacity(0.95),radius:0.55,x:0.65,y:0.85)
        .padding(.horizontal,3)
        .frame(maxWidth:.infinity).frame(height:max(34,height-5))
        .background {
          (menu ? Antique.indigo : Antique.bronze)
            .overlay(SourceBezel(skin:skin,key:key,columns:columns,column:state))
        }
        .overlay { if selected { Antique.gilt.opacity(0.12) } }
        .opacity(enabled ? 1 : 0.64)
        .frame(minWidth:44,minHeight:max(44,height))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    } else if family == .operation {
      SlateButtonStyle(active:selected,height:height,pointSize:pointSize).makeBody(configuration:configuration)
    } else {
      FileButtonStyle(skin:skin,selected:selected).makeBody(configuration:configuration)
    }
  }
}

/// A text-free band preserves the original colour ramp of a narrow desktop
/// command. The touch label stays horizontal even for the 24×288 pull tab.
@MainActor
struct EdgeCommandStyle: ButtonStyle {
  let skin: ClassicSkin
  let edge: ReaderEdge
  let pinned: Bool
  var height: CGFloat = 44
  var point: CGFloat = 16
  @Environment(\.isEnabled) private var enabled
  @State private var hovering = false

  func makeBody(configuration: Configuration) -> some View {
    let key = edge.key(pinned:pinned)
    let cell = ControlFrame.column(columns:3,enabled:enabled,selected:false,
                                   pressed:configuration.isPressed,hover:hovering)
    return configuration.label
      .font(Antique.type(point)).lineLimit(1).minimumScaleFactor(0.7)
      .foregroundColor(Antique.ivory)
      .shadow(color:.black,radius:0.75,x:0.5,y:1)
      .frame(maxWidth:.infinity).frame(height:max(34,height-5))
      .background {
        ZStack {
          Antique.indigo
          if let sheet = skin.image(key)?.cgImage {
            let w = sheet.width/3
            if edge.vertical, let band = skin.crop(key,cell*w,11,w,2) {
              Image(uiImage:band).resizable().overlay(Color.black.opacity(0.40))
            } else if !edge.vertical, let band = skin.crop(key,cell*w+w/6,0,2,sheet.height) {
              Image(uiImage:band).resizable().overlay(Color.black.opacity(0.44))
            }
          }
        }.accessibilityHidden(true).allowsHitTesting(false)
      }
      .modifier(Beveled(inset:configuration.isPressed))
      .frame(minWidth:44,minHeight:max(44,height))
      .contentShape(Rectangle()).opacity(enabled ? 1:0.6)
      .onHover { hovering = $0 }
  }
}

@MainActor
struct CommandGroupTab: ButtonStyle {
  let skin: ClassicSkin
  let group: ReaderCommandGroup
  let active: Bool
  @State private var hover = false

  func makeBody(configuration: Configuration) -> some View {
    let cell = ControlFrame.column(columns:4,enabled:true,selected:active,
                                   pressed:configuration.isPressed,hover:hover)
    return configuration.label.font(Antique.type(15)).lineLimit(1)
      .foregroundColor(active ? Antique.gilt : Antique.ivory)
      .shadow(color:.black,radius:0.4,x:0.5,y:0.5)
      .frame(maxWidth:.infinity).frame(height:34)
      .background {
        ZStack {
          Antique.bronze
          if let key = group.tab, let band = skin.crop(key,cell*24,22,24,2) {
            Image(uiImage:band).resizable()
          }
          Color.black.opacity(active ? 0.53 : 0.40)
        }
      }
      .modifier(Beveled(metallic:active,inset:active || configuration.isPressed))
      .overlay(alignment:.bottom) { if active { Antique.gilt.frame(height:2) } }
      .frame(minWidth:44,minHeight:44)
      .contentShape(Rectangle())
      .onHover { hover = $0 }
  }
}

/// The three original checkbox cells already contain the tick symbol.
/// The surrounding button retains a minimum 44-point accessibility area.
@MainActor
struct OriginalCheckStyle: ButtonStyle {
  let skin: ClassicSkin
  let name: String
  let checked: Bool
  var showCaption = false
  @State private var hover = false

  @ViewBuilder
  func makeBody(configuration: Configuration) -> some View {
    let key = "confirmation_" + name + (checked ? "_on" : "_off")
    let cell = ControlFrame.column(columns:3,enabled:true,selected:false,
                                   pressed:configuration.isPressed,hover:hover)
    if let frame = skin.sprite(key,columns:3,state:cell) {
      HStack(spacing:5) {
        Image(uiImage:frame).resizable().scaledToFit().frame(width:36,height:36)
          .accessibilityHidden(true)
        if showCaption {
          configuration.label.font(Antique.type(16)).lineLimit(1).minimumScaleFactor(0.73)
            .foregroundColor(Antique.ivory).shadow(color:.black,radius:0.6,x:1,y:1)
        }
      }
      .padding(.horizontal,4).frame(minWidth:44,maxWidth:.infinity,minHeight:44)
      .background { if showCaption { BrassBackdrop(skin:skin) } }
      .contentShape(Rectangle())
      .onHover { hover = $0 }
    } else {
      SlateButtonStyle(active:checked).makeBody(configuration:configuration)
    }
  }
}

struct OriginalPress: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .environment(\.controlPressed, configuration.isPressed)
      .brightness(configuration.isPressed ? 0.08 : 0)
  }
}

/// Text stays available in the selected language even for the old labels
/// which were drawn straight onto the Japanese button sheet.
@MainActor
struct ArtFilter: View {
  let skin: ClassicSkin
  let slot: String?
  let label: String
  let selected: Bool
  let action: () -> Void
  var body: some View {
    Button(action:action) {
      HStack(spacing:5) {
        if let slot, skin.controls?.cells[slot] != nil {
          ControlStamp(skin:skin,slot:slot,selected:selected).frame(width:77,height:39)
        }
        Text(label).font(Antique.type(15)).lineLimit(1).foregroundColor(selected ? Antique.gilt : Antique.ivory)
          .fixedSize(horizontal:true,vertical:false)
      }
      .padding(.horizontal,9).frame(minWidth:60,minHeight:44)
      .background(StoneBackdrop(skin:skin))
      .modifier(Beveled(metallic:selected,inset:selected))
      .contentShape(Rectangle())
    }
    .buttonStyle(OriginalPress()).accessibilityLabel(label)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

@MainActor
struct GallerySwitches: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  let options: [ScriptSetting]
  var slotFlags: Set<Int> = []
  @State private var visible = false
  var body: some View {
    Button { visible=true } label: {
      Label("图层",systemImage:"square.3.layers.3d")
        .font(Antique.type(15)).foregroundColor(Antique.ivory)
        .frame(minWidth:72,minHeight:44).background(StoneBackdrop(skin:skin))
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("catalogue-options")
    .sheet(isPresented:$visible) {
      VStack(spacing:6) {
        HStack {
          GoldScript(text:"图层设置",size:21,spacing:3)
          Spacer()
          Button("返回") { visible=false }.buttonStyle(FileButtonStyle(skin:skin)).frame(width:90)
            .accessibilityIdentifier("catalogue-options-close")
        }
        ScrollView {
          LazyVGrid(columns:[GridItem(.adaptive(minimum:256),spacing:6)],spacing:6) {
            ForEach(options) { option in toggle(option) }
          }
        }
      }.padding(12).background(StoneBackdrop(skin:skin).ignoresSafeArea())
    }
  }

  private func toggle(_ option: ScriptSetting) -> some View {
    let binding=shelf.flagBinding(option)
    let active=binding.wrappedValue
    let base="gallerySwitch_\(option.flag)_"+(active ? "on":"off")
    let key=skin.controls?.key(base,with:slotFlags) ?? base
    return Button { binding.wrappedValue.toggle() } label: {
      HStack(spacing:6) {
        if skin.controls?.cells[key] != nil {
          ControlStamp(skin:skin,slot:key).frame(width:88,height:42)
        }
        Text(option.label).font(Antique.type(16)).foregroundColor(Antique.ivory)
          .multilineTextAlignment(.leading).lineLimit(2).minimumScaleFactor(0.8)
        Spacer(minLength:2)
        Image(systemName:active ? "checkmark.square.fill":"square")
          .foregroundColor(active ? Antique.gilt : Antique.ivory)
      }.padding(.horizontal,9).frame(maxWidth:.infinity,minHeight:56)
       .background(StoneBackdrop(skin:skin)).modifier(Beveled(metallic:active))
       .contentShape(Rectangle())
    }.buttonStyle(OriginalPress()).accessibilityLabel(option.label)
     .accessibilityValue(active ? "开" : "关")
     .accessibilityIdentifier("catalogue-option-\(option.flag)")
  }
}
