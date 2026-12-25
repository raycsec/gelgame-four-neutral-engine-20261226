import SwiftUI

/// Original save slots run top to bottom, then left to right. Only the
/// display order changes. The stored IDs, including quick and live, are stable.
struct FileGridLayout {
  static let rows = 6
  static let columns = 3
  let rowHeight: CGFloat
  let headerHeight: CGFloat
  let scrolls: Bool

  init(_ layout: StageLayout) {
    headerHeight = max(48,layout.slotHeader)
    rowHeight = max(74,layout.slotHeight)
    scrolls = headerHeight + rowHeight * CGFloat(Self.rows) > layout.height
  }

  static func slot(_ page:Int,row:Int,column:Int) -> Int? {
    guard (0..<rows).contains(row), (0..<columns).contains(column) else { return nil }
    return StageLayout.slot(page,column * rows + row)
  }

}

private struct FileArrowStyle: ButtonStyle {
  let skin: ClassicSkin
  let delta: Int
  @State private var hover = false
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    let state=ControlFrame.column(columns:4,enabled:enabled,selected:false,
                                  pressed:configuration.isPressed,hover:hover)
    return Group {
      if let arrow=skin.sprite(delta < 0 ? "slotsLeft" : "slotsRight",columns:4,state:state) {
        Image(uiImage:arrow).resizable().scaledToFit().frame(width:32,height:39)
      } else {
        configuration.label.foregroundColor(.black).opacity(enabled ? 1:0.52)
      }
    }
    .frame(width:44,height:44).contentShape(Rectangle())
    .onHover { hover=$0 }
  }
}

private struct FileTileStyle: ButtonStyle {
  let skin: ClassicSkin
  let selected: Bool
  let deleting: Bool
  let writing: Bool
  @State private var hover = false
  @Environment(\.isEnabled) private var enabled
  @ViewBuilder
  func makeBody(configuration: Configuration) -> some View {
    if skin.third {
      let state=ControlFrame.column(columns:3,enabled:enabled,selected:selected,
                                    pressed:configuration.isPressed,hover:hover)
      configuration.label
        .background {
          if let plate=skin.thirdFrame(writing ? "saveSlot":"loadSlot",state:state) {
            Image(uiImage:plate).resizable().overlay(Color.black.opacity(0.25))
          } else { Antique.deep }
        }
        .overlay(Rectangle().strokeBorder(deleting ? Color.red:Antique.gilt,
                                          lineWidth:selected || hover ? 2:0.45))
        .opacity(enabled ? 1:0.63)
        .onHover { hover=$0 }
    } else { earlier(configuration) }
  }
  private func earlier(_ configuration:Configuration) -> some View {
    let highlight = enabled && (hover || configuration.isPressed)
    let key = deleting ? "slotsDeleting" : selected ? "slotsOverlay" : "slotsActive"
    return configuration.label.overlay {
      if selected || highlight, let image=skin.image(key) {
        Image(uiImage:image).resizable().allowsHitTesting(false).accessibilityHidden(true)
      }
    }
    .onHover { hover=$0 }
  }
}

enum FileTextTarget: Hashable {
    case name(Int), note(Int), jump

    var title: String {
        switch self {
        case .name: return "修改存档名称"
        case .note(let page): return "第 \(page+1) 页备注"
        case .jump: return "前往存档页"
        }
    }
    var fields: (label: String, id: String, action: String, button: String) {
        switch self {
        case .name: return ("名称", "save-name", "确定", "rename-done")
        case .note: return ("本页备注", "page-note-field", "保存", "page-note-save")
        case .jump: return ("页码", "page-jump-field", "前往", "page-jump-go")
        }
    }
    var isJump: Bool {
        if case .jump = self { return true }
        return false
    }

    var message:String {
        switch self {
        case .name(let slot): return "存档 \(slot) · 留空恢复日期和时间"
        case .note: return "留空即可清除本页备注"
        case .jump: return "输入页码即可前往空白页或已有存档页"
        }
    }

    var limit:Int {
        switch self {
        case .name: return 64
        case .note: return 140
        case .jump: return 20
        }
    }

    func accepts(_ input:String) -> Bool {
        if isJump { return StageLayout.displayIndex(input,last:StageLayout.maxPage) != nil }
        // Keep in-progress IME composition intact. Never store a truncated draft.
        return input.trimmingCharacters(in:.whitespacesAndNewlines).count <= limit
    }
}

/// One editor stays attached to the selected card, even when a keyboard or a
/// menu changes the system presentation window. Only this subtree observes typing.
@MainActor
private struct FileEditPrompt: View {
  @EnvironmentObject private var pads: ReaderGamepads
  @State private var ticket=UUID()
  @State private var answered=false
  @State private var draft:String
  @FocusState private var typing:Bool
  let skin:ClassicSkin
  let target:FileTextTarget
  let commit:(String)->Void
  let cancel:()->Void

  init(skin:ClassicSkin, target:FileTextTarget, initial:String,
       commit:@escaping (String)->Void, cancel:@escaping ()->Void) {
    self.skin=skin
    self.target=target
    self.commit=commit
    self.cancel=cancel
    _draft=State(initialValue:initial)
  }

  private func finish(_ accept:Bool) {
    guard !answered, !accept || target.accepts(draft) else { return }
    answered=true
    typing=false
    if accept { commit(draft) } else { cancel() }
  }

  var body:some View {
    let fields=target.fields
    let valid=target.accepts(draft)
    return GeometryReader { geo in
      let topAligned=typing && geo.size.height < 540
      ZStack(alignment:topAligned ? .top:.center) {
        Color.black.opacity(0.64).contentShape(Rectangle())
          .onTapGesture { finish(false) }.accessibilityHidden(true)
        VStack(spacing:6) {
          HStack(spacing:8) {
            Text(target.title).font(Antique.type(18)).foregroundColor(Antique.ivory)
            Spacer(minLength:4)
            if !target.isJump {
              Text("\(draft.count)/\(target.limit)").font(.caption.monospacedDigit())
                .foregroundColor(valid ? Antique.highlight:.red)
            }
          }
          if !topAligned {
            Text(target.message).font(Antique.type(14)).foregroundColor(.white)
              .frame(maxWidth:.infinity,alignment:.leading)
          }
          HStack(spacing:6) {
            TextField("",text:$draft,prompt:Text(fields.label).foregroundColor(.white.opacity(0.8)))
              .keyboardType(target.isJump ? .numberPad:.default)
              .autocorrectionDisabled().textInputAutocapitalization(.never)
              .font(Antique.type(16)).foregroundColor(.white)
              .focused($typing).textFieldStyle(.plain)
              .padding(.horizontal,9).frame(height:44)
              .background {
                if let panel=skin.image("slotsEdit") {
                  Image(uiImage:panel).resizable().accessibilityHidden(true)
                } else { Antique.indigo }
              }
              .submitLabel(.done).onSubmit { finish(true) }
              .accessibilityLabel(fields.label).accessibilityHint(target.message)
              .accessibilityIdentifier(fields.id)
            Button(fields.action) { finish(true) }
              .buttonStyle(FileButtonStyle(skin:skin)).frame(width:70)
              .disabled(!valid).accessibilityIdentifier(fields.button)
              .keyboardShortcut(.defaultAction)
            Button("取消") { finish(false) }
              .buttonStyle(FileButtonStyle(skin:skin)).frame(width:70)
              .accessibilityIdentifier("file-edit-cancel").keyboardShortcut(.cancelAction)
          }
        }
        .padding(.horizontal,12).padding(.vertical,topAligned ? 5:12).frame(maxWidth:508)
        .background {
          if let top=skin.crop("dlgConfirm",3,3,24,62) {
            Image(uiImage:top).resizable().accessibilityHidden(true)
          } else { Antique.night }
        }
        .modifier(Beveled(metallic:true))
        .padding(.horizontal,6).padding(.top,topAligned ? 6:0)
      }
      .accessibilityElement(children:.contain).accessibilityAddTraits(.isModal)
      .accessibilityAction(.escape) { finish(false) }
      .onAppear { pads.showPrompt(ticket) }
      .onDisappear { pads.hidePrompt(ticket) }
      .onReceive(pads.presses) { entry in
        guard entry.0 == ticket else { return }
        if entry.1 == .back { finish(false) }
        else if entry.1 == .accept { finish(true) }
      }
    }
  }
}

@MainActor
private struct SlotCommentPrompt: View {
  @EnvironmentObject private var pads: ReaderGamepads
  @State private var ticket=UUID()
  let skin: ClassicSkin
  let slot: Int
  let operation: ConfirmationKind
  let detail: String
  // Editing should not regenerate the whole page menu and its slot list on every keystroke.
  @State private var draft: String
  @FocusState private var typing: Bool
  let save: (String, Bool) -> Void
  let cancel: () -> Void

  init(skin: ClassicSkin, slot: Int, operation: ConfirmationKind, detail: String,
       draft: String, save: @escaping (String, Bool) -> Void, cancel: @escaping () -> Void) {
    self.skin=skin
    self.slot=slot
    self.operation=operation
    self.detail=detail
    _draft=State(initialValue:draft)
    self.save=save
    self.cancel=cancel
  }

  var body: some View {
    let overwrite = operation == .overwrite
    let key = operation.sourceDialog ?? "dlgConfirm"
    ZStack(alignment:typing ? .top:.center) {
      Color.black.opacity(0.65).contentShape(Rectangle()).onTapGesture(perform:cancel)
      VStack(spacing:6) {
        if !typing {
          HStack {
            Text((overwrite ? "覆盖存档 " : "写入存档 ") + String(slot))
              .font(Antique.type(20)).foregroundColor(Antique.ivory)
            Spacer(minLength:8)
            Text("\(draft.count)/\(Bookmark.commentLimit)").font(.caption.monospacedDigit())
              .foregroundColor(Antique.highlight)
          }
        }
        if !detail.isEmpty && !typing {
          Text(detail).font(Antique.type(14)).foregroundColor(.white).lineLimit(1)
            .frame(maxWidth:.infinity,alignment:.leading)
        }
        TextField("",text:$draft,prompt:Text("存档备注（可留空）").foregroundColor(.white.opacity(0.78)))
          .font(Antique.type(16)).foregroundColor(.white)
          .focused($typing)
          .textFieldStyle(.plain).padding(.horizontal,9).frame(height:44)
          .background {
            if let back=skin.image("slotsEdit") {
              Image(uiImage:back).resizable()
            } else { Antique.indigo }
          }
          .onChange(of:draft) { text in
            if text.count > Bookmark.commentLimit { draft=String(text.prefix(Bookmark.commentLimit)) }
          }
          .submitLabel(.done)
          .onSubmit { save(draft,false) }
          .accessibilityLabel("存档备注")
          .accessibilityIdentifier("slot-comment-field")
        HStack(spacing:6) {
          Button(overwrite ? "覆盖并继续" : "保存并继续") { save(draft,false) }
            .buttonStyle(SourceButtonStyle(skin:skin,key:"dlgYes",columns:3))
            .accessibilityIdentifier("confirm").keyboardShortcut(.defaultAction)
          Button(overwrite ? "覆盖并留在本页" : "保存并留在本页") { save(draft,true) }
            .buttonStyle(FileButtonStyle(skin:skin)).accessibilityIdentifier("save-and-stay")
          Button("取消",action:cancel)
            .buttonStyle(SourceButtonStyle(skin:skin,key:"dlgNo",columns:3))
            .accessibilityIdentifier("cancel").keyboardShortcut(.cancelAction)
        }
      }
      .padding(.horizontal,12).padding(.vertical,typing ? 0 : 12).frame(maxWidth:490)
      .background {
        if let top=skin.crop(key,3,3,24,62) {
          Image(uiImage:top).resizable()
        } else { Antique.night }
      }
      .modifier(Beveled(metallic:true))
    }
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape) { cancel() }
    .onAppear { pads.showPrompt(ticket) }
    .onDisappear { pads.hidePrompt(ticket) }
    .onReceive(pads.presses) { event in
      if event.0 == ticket && event.1 == .back { cancel() }
    }
  }
}

struct FileButtonStyle: ButtonStyle {
  let skin: ClassicSkin
  var selected = false
  var multiline = false
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(Antique.type(16)).foregroundColor(Antique.ivory)
      .lineLimit(multiline ? nil : 1).minimumScaleFactor(0.66)
      .shadow(color: .black, radius: 0.7, x: 1, y: 1)
      .padding(.horizontal, 3)
      .frame(minWidth: 44, maxWidth: .infinity, minHeight: 37)
      .background(BrassBackdrop(skin: skin))
      .overlay { if selected { Antique.gilt.opacity(0.25) } }
      .modifier(Beveled(metallic: true, inset: configuration.isPressed || selected))
      .frame(minHeight: 44).contentShape(Rectangle())
      .opacity(enabled ? 1 : 0.5)
  }
}
@MainActor
struct ClassicFiles: View {
  @EnvironmentObject private var shelf: Shelf
  let skin: ClassicSkin
  @State private var pending: Int?
  @State private var pendingRevision=UUID()
  @State private var operation: ConfirmationKind = .load
  @State private var comment = ""
  @State private var viewingNote: Int?
  @State private var deleting = false
  @State private var renaming = false
  @State private var editor: FileTextTarget?
  private var obscured:Bool { pending != nil || editor != nil }
  private var write: Bool { shelf.engine != nil && shelf.classicWrite }
  private var writingNote: Bool { operation == .save || operation == .overwrite }
  private var sheet: String { write ? "slots" : "slotsLoad" }

  var body: some View {
    GeometryReader { geo in
      let layout = StageLayout(geo.size)
      let gridLayout = FileGridLayout(layout)
      let recent = shelf.recentManual
      let pageBar:CGFloat=skin.third ? 46:0
      ZStack {
        if let paper = skin.paper {
          Image(uiImage: paper).resizable(resizingMode: .tile)
        } else {
          Antique.ivory
        }
        VStack(spacing: 0) {
          VStack(spacing:0) {
            if obscured {
              HStack {
                filePlate(layout)
                Spacer(minLength:0)
                Text("第\(shelf.filePage+1)页")
                  .font(Antique.type(17)).foregroundColor(.black)
              }.padding(.horizontal,6)
                .frame(height:gridLayout.headerHeight)
                .accessibilityHidden(true)
              if skin.third { Color.clear.frame(height:pageBar) }
            } else {
              header(layout).frame(height:gridLayout.headerHeight)
              if skin.third { originalPages.frame(height:pageBar) }
            }
          }.frame(height:gridLayout.headerHeight + pageBar)
          if gridLayout.scrolls || (skin.third && gridLayout.headerHeight + pageBar +
                                    gridLayout.rowHeight*CGFloat(FileGridLayout.rows)>layout.height) {
            ScrollView {
              grid(layout, height:gridLayout.rowHeight, recent:recent)
            }.id(shelf.filePage)
          } else {
            grid(layout, height:gridLayout.rowHeight, recent:recent)
            Spacer(minLength: 0)
          }
        }
        .disabled(obscured)
        .allowsHitTesting(!obscured)
        .accessibilityElement(children:obscured ? .ignore:.contain)
        .accessibilityHidden(obscured)
        if let number = pending, !writingNote {
          let revision=pendingRevision
          let heading=SaveBank.slotName(number)
          let verb = operation == .delete ? "删除" : "读取"
          GameConfirm(
            skin:skin,operation:operation,title:verb+heading+"？",
            detail:shelf.slots[number]?.comment?.clean
              ?? shelf.slots[number]?.preview(in:shelf.prefs.subtitles,index:shelf.index) ?? "",accept:verb
          ) {
            guard pending == number, pendingRevision == revision else { return }
            pending=nil
            apply(number,operation)
          } cancel: {
            if pending == number && pendingRevision == revision { pending=nil }
          }.id(revision)
        }
      }
      .frame(width: layout.width, height: layout.height)
      .alert("存档备注",isPresented:Binding(get:{ viewingNote != nil },set:{ if !$0 { viewingNote=nil } })) {
        Button("关闭",role:.cancel) { viewingNote=nil }
      } message: { Text(viewingNote.flatMap { shelf.slots[$0]?.comment } ?? "") }
    }
    .overlay {
      if let target=editor {
        FileEditPrompt(skin:skin,target:target,initial:initialInput(target)) { input in
          guard editor == target else { return }
          switch target {
          case .name(let number):
            shelf.rename(number,to:input)
            renaming=false
          case .note(let page):
            shelf.changeMemo(input,page:page)
          case .jump:
            guard let page=StageLayout.displayIndex(input,last:StageLayout.maxPage) else { return }
            shelf.filePageChanged(page)
          }
          editor=nil
        } cancel: {
          if editor == target { editor=nil }
        }.id(target)
      } else if let slot=pending, writingNote {
        let revision=pendingRevision
        let record=shelf.slots[slot]
        let detail=[record?.label,record?.place,record?.clockText].compactMap { $0 }.joined(separator:" · ")
        SlotCommentPrompt(skin:skin,slot:slot,operation:operation,detail:detail,draft:comment) { text,stay in
          guard pending == slot, pendingRevision == revision else { return }
          pending=nil
          shelf.save(slot,comment:text,stayOnPage:stay)
          comment=""
        } cancel: {
          guard pending == slot, pendingRevision == revision else { return }
          pending=nil
          comment=""
        }.id(revision)
      }
    }
  }

  private func initialInput(_ target:FileTextTarget) -> String {
    switch target {
    case .name(let number): return shelf.slots[number]?.displayName ?? ""
    case .note(let page): return shelf.fileMemos[page] ?? ""
    case .jump: return ""
    }
  }

  @ViewBuilder
  private func filePlate(_ layout: StageLayout) -> some View {
    if let plate = skin.crop(sheet, 15, 7, 240, 39) {
      Image(uiImage: plate).resizable().scaledToFit().frame(width: layout.width * (layout.phone ? 0.13:0.17))
        .accessibilityLabel(write ? "存档" : "读档")
    } else {
      Text(write ? "存档" : "读档").font(Antique.type(19)).foregroundColor(.black)
    }
  }

  private func header(_ layout: StageLayout) -> some View {
    HStack(spacing: layout.phone ? 3 : 7) {
      filePlate(layout)
      if deleting && shelf.slots[Shelf.quickSlot] != nil {
        Button("快速档") { request(Shelf.quickSlot,.delete) }
          .accessibilityLabel("删除快速档").accessibilityIdentifier("delete-quick")
      } else {
        Button {
          editor = .note(shelf.filePage)
        } label: {
          HStack(spacing:4) {
            Image(systemName:shelf.pageMemo.isEmpty ? "square.and.pencil" : "note.text")
            if !layout.phone || layout.width>625 {
              Text(shelf.pageMemo.clean ?? "备注").lineLimit(1).truncationMode(.tail)
            }
          }.frame(maxWidth:.infinity)
        }.accessibilityLabel("本页备注").accessibilityValue(shelf.pageMemo)
          .accessibilityIdentifier("page-note")
      }
      if shelf.slots[0] != nil && !write {
        Button("自动档") {
          request(0,deleting ? .delete:.load)
        }.disabled(renaming).accessibilityIdentifier("load-0")
      }
      Button(renaming ? "取消" : "改名") { renaming.toggle(); deleting = false }
        .buttonStyle(FileButtonStyle(skin: skin, selected: renaming))
        .accessibilityIdentifier("rename-mode")
        .accessibilityHidden(obscured)
      Button(deleting ? "取消" : "删除") { deleting.toggle(); renaming = false }
        .buttonStyle(SourceButtonStyle(skin:skin,key:skin.third ? (write ? "saveDelete":"loadDelete"):"slotsDelete",
                                       columns:3,selected:deleting))
        .accessibilityIdentifier("delete-mode")
      if shelf.engine != nil {
        Button(write ? "读档" : "存档") {
          deleting = false
          renaming = false
          shelf.classicWrite.toggle()
        }.buttonStyle(SourceButtonStyle(skin:skin,key:write ? "slotsSwitch" : "slotsWrite"))
          .accessibilityIdentifier("switch-slots")
      }
      step(-1)
      Menu {
        Button("输入页码…") { editor = .jump }
          .accessibilityIdentifier("type-page")
        ForEach(shelf.pageNumbers, id: \.self) { page in
          let suffix=shelf.fileMemos[page].map { "　"+String($0.prefix(12)) } ?? ""
          Button("第 \(page + 1) 页"+suffix) { shelf.filePageChanged(page) }
        }
      } label: {
        Text("第\(shelf.filePage+1)页")
          .font(.system(size: 15, weight: .semibold, design: .serif))
          .foregroundColor(Antique.ivory)
          .lineLimit(1).minimumScaleFactor(0.58)
          .frame(width: layout.phone ? 60 : 86, height: 36)
          .background(Antique.night).modifier(Beveled(metallic: true, inset: true))
          .frame(height: 44).contentShape(Rectangle())
      }
      .buttonStyle(.plain).accessibilityIdentifier("pick-page")
      step(1)
      Button("返回") { shelf.closePanel() }
        .buttonStyle(SourceButtonStyle(skin:skin,key:skin.third ? (write ? "saveReturn":"loadReturn"):"slotsBack",
                                       columns:3))
        .accessibilityIdentifier("panel-done")
    }
    .buttonStyle(FileButtonStyle(skin: skin)).padding(.horizontal, 6)
  }

  /// The ten original page keys are shortcuts. The arrows, page picker and
  /// arbitrary page entry remain available beyond the desktop page count.
  private var originalPages: some View {
    HStack(spacing:3) {
      ForEach(0..<10,id:\.self) { page in
        if let key=ThirdInterface.fileKey(writing:write,page:page) {
          Button(String(page+1)) { shelf.filePageChanged(page) }
            .buttonStyle(ThirdNumberStyle(skin:skin,key:key,active:page == shelf.filePage))
            .accessibilityLabel("第\(page+1)页")
            .accessibilityIdentifier("file-page-\(page+1)")
            .accessibilityAddTraits(page == shelf.filePage ? .isSelected:[])
        }
      }
    }.padding(.horizontal,7)
  }

  private func step(_ delta: Int) -> some View {
    let goal = shelf.filePage + delta
    let allowed = (0...StageLayout.maxPage).contains(goal)
    return Button {
      shelf.filePageChanged(goal)
    } label: {
      Image(systemName:delta < 0 ? "chevron.left" : "chevron.right")
    }
    .buttonStyle(FileArrowStyle(skin:skin,delta:delta)).disabled(!allowed)
    .accessibilityLabel(delta < 0 ? "上一页" : "下一页")
    .accessibilityIdentifier(delta < 0 ? "previous-page" : "next-page")
  }

  private func grid(_ layout: StageLayout, height:CGFloat, recent: Int?) -> some View {
    let width = layout.slotWidth
    return ZStack(alignment: .topLeading) {
      if let image = skin.crop(sheet, 4, 76, 1272, 624) {
        Image(uiImage: image).resizable().frame(width: width * 3, height: height * 6)
      } else {
        Antique.indigo
      }
      VStack(spacing: 0) {
        ForEach(0..<6, id: \.self) { row in
          HStack(spacing: 0) {
            ForEach(0..<3, id: \.self) { col in
              if let n = FileGridLayout.slot(shelf.filePage,row:row,column:col) {
                // Covered cards must not expose stale actions to an editor,
                // a save comment, or a read/delete confirmation.
                if obscured {
                  tileFace(n,recent:recent,width:width,height:height,small:layout.phone)
                    .background(Antique.deep)
                    .accessibilityHidden(true)
                } else {
                  tile(n, recent: recent, width: width, height: height, small: layout.phone)
                }
              } else {
                Color.black.opacity(0.65).frame(width: width, height: height)
              }
            }
          }
        }
      }
    }
    .frame(width: width * 3, height: height * 6)
    .simultaneousGesture(
      DragGesture(minimumDistance: 40).onEnded { movement in
        if abs(movement.translation.width) > max(55, abs(movement.translation.height) * 1.7) {
          shelf.filePageChanged(shelf.filePage + (movement.translation.width < 0 ? 1 : -1))
        }
      })
  }

  private func request(_ slot:Int,_ action:ConfirmationKind, editNote:Bool=false) {
    guard !obscured else { return }
    guard editNote || shelf.prefs.confirm(action) else { apply(slot,action); return }
    if action == .save || action == .overwrite {
      comment=shelf.slots[slot]?.comment ?? ""
    }
    operation=action
    pendingRevision=UUID()
    pending=slot
  }
  private func apply(_ slot:Int,_ action:ConfirmationKind) {
    switch action {
    case .delete:
      shelf.erase(slot)
      if shelf.slots[slot] == nil { deleting=false }
    case .save,.overwrite: shelf.save(slot)
    case .load: shelf.load(slot)
    default: break
    }
  }

  private func tileFace(_ slot: Int, recent: Int?, width: CGFloat, height: CGFloat, small: Bool)
    -> some View
  {
    let record = shelf.slots[slot]
    let number = String(format: "%03lld", Int64(slot))
    return HStack(spacing: 0) {
      ZStack {
        if record != nil {
          ClassicThumbnail(entry: record)
        } else if let empty = skin.image("slotsEmpty") {
          Image(uiImage: empty).resizable().scaledToFit()
        } else {
          Text("空").foregroundColor(.white)
        }
      }
      .frame(width: width * (skin.third ? 144.0/424:0.335),
             height: height * (skin.third ? 81.0/104:0.77))
      .clipped()
      .padding(.leading, width * (skin.third ? 7.0/424:0.019)).padding(.trailing, width * 0.02)
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 2) {
          if let record {
            Text((record.automatic == true ? "自动 · " : "") + (record.label?.clean ?? ("No." + number)))
              .font(Antique.type(small ? 11 : 14)).lineLimit(1)
            Spacer(minLength: 1)
            if recent == slot, let badge = skin.image("slotsNew") {
              Image(uiImage: badge).resizable().scaledToFit().frame(width: width * 0.139)
            }
          } else {
            Text("No.\(number)").font(Antique.type(small ? 11 : 14))
            Spacer(minLength: 1)
          }
        }
        .lineLimit(1).minimumScaleFactor(0.67)
        .foregroundColor(.white).shadow(color: .black, radius: 0.7, x: 1, y: 1)
        .frame(height: height * 0.30)
        details(record, small:small)
          .frame(maxWidth:.infinity,alignment:.leading)
          .frame(height:height * 0.64)
          .background {
            if record != nil, let back=skin.image("slotsEdit") {
              Image(uiImage:back).resizable().accessibilityHidden(true)
            }
          }
      }
      .padding(.horizontal, width * 0.014)
      .frame(maxWidth: .infinity)
    }
    .frame(width: width, height: height)
    .clipped().contentShape(Rectangle())
  }

  private func tile(_ slot: Int, recent: Int?, width: CGFloat, height: CGFloat, small: Bool)
    -> some View
  {
    let record = shelf.slots[slot]
    return Button {
      guard !obscured else { return }
      if renaming, record != nil {
        editor = .name(slot)
      } else if deleting { request(slot,.delete) }
      else if write { request(slot,record != nil ? .overwrite:.save) }
      else { request(slot,.load) }
    } label: {
      tileFace(slot,recent:recent,width:width,height:height,small:small)
    }
    .buttonStyle(FileTileStyle(skin:skin,selected:pending == slot && (writingNote || deleting),
                               deleting:deleting && record != nil,writing:write))
    .contextMenu {
      if !renaming && !deleting {
        if record?.comment?.clean != nil {
          Button("查看存档备注") { viewingNote=slot }
            .accessibilityIdentifier("view-slot-comment")
        }
        if write {
          Button("填写备注并保存") { request(slot,record == nil ? .save:.overwrite,editNote:true) }
            .accessibilityIdentifier("write-slot-comment")
        }
      }
    }
    .disabled(record == nil && (!write || deleting || renaming))
    .accessibilityLabel("存档 \(slot) " + (record?.displayName ?? "空白"))
    .accessibilityValue([record?.label,record?.place,record?.clockText,record?.comment].compactMap { $0 }.joined(separator:" "))
    .accessibilityHint(write && !deleting && !renaming ? "长按可填写备注并保存" : "")
    .accessibilityIdentifier((write ? "save-" : "load-") + String(slot))
    .accessibilityHidden(obscured)
  }

  private func details(_ entry: Bookmark?, small: Bool) -> some View {
    let line = shelf.index?.line(entry?.cursor.lineID)
    let title = shelf.index?.scene(entry?.cursor.lineID)?.title(in: shelf.prefs.subtitles)
    return VStack(alignment: .leading, spacing: 1) {
      if let entry {
        Text(entry.place?.clean ?? line?.place?.clean ?? title ?? entry.title)
          .font(Antique.type(small ? 12 : 16))
          .lineLimit(1).minimumScaleFactor(0.70).foregroundColor(Antique.ivory)
        Text(entry.clockText).font(.system(size: small ? 11 : 14).monospacedDigit())
          .lineLimit(1).minimumScaleFactor(0.78).foregroundColor(Antique.highlight)
        if let note=entry.comment?.clean {
          Text(note).font(Antique.type(small ? 11 : 13))
            .lineLimit(1).truncationMode(.tail).foregroundColor(.white)
        }
      } else {
        Text("空白存档").font(Antique.type(small ? 12 : 15))
          .lineLimit(1).foregroundColor(Antique.highlight.opacity(0.8))
      }
    }
    .padding(.horizontal,3)
    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
  }
}
@MainActor
private struct ClassicThumbnail: View {
  @EnvironmentObject private var shelf: Shelf
  let entry: Bookmark?
  private struct Options: Equatable {
    let canvas: CanvasSpec
    let roots: [URL]
    let native: Bool
  }
  private struct Request: Equatable {
    let spec: FrameSpec
    let options: Options
    let populated: Bool
  }
  @State private var preview: (spec:FrameSpec,options:Options,image:UIImage)?

  var body: some View {
    let line = shelf.index?.line(entry?.cursor.lineID)
    let spec = entry?.previewFrame(in:shelf.index) ?? FrameSpec(nil,flags:[:])
    let paths = shelf.paths
    let options = Options(canvas:shelf.canvas,roots:paths?.contentRoots ?? [],
                          native:shelf.renderer.nativeThumbnails)
    let key = Request(spec:spec,options:options,populated:line != nil)
    return ZStack {
      Color(red: 0.34, green: 0.40, blue: 0.42)
      if let preview, preview.spec == spec, preview.options == options, key.populated {
        Image(uiImage: preview.image).resizable().scaledToFit()
      } else if line != nil {
        Color.black
      }
    }
    .task(id:key) {
      guard !Task.isCancelled else { return }
      guard let paths, key.populated else {
        preview = nil
        return
      }
      let image = await Compositor.thumbnails.frame(spec,media:paths,canvas:options.canvas,
                                                     thumbnail:true,nativeThumbnails:options.native)
      if !Task.isCancelled { preview = image.map { (spec:spec,options:options,image:$0) } }
    }
    .accessibilityHidden(true)
  }
}
