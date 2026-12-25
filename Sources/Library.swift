import SwiftUI

extension ReaderPanel {
    func title(in skin: ClassicSkin?) -> String {
        guard let skin, skin.third else { return title }
        switch self {
        case .chronicle: return skin.chronicleTitle
        case .settings: return skin.settingsTitle
        default: return title
        }
    }
    var title: String {
        switch self {
        case .library: return "章节目录"
        case .bookmarks: return "存档与读取"
        case .settings: return "设置"
        case .appearance: return "界面调节"
        case .readerHelp: return "操作帮助"
        case .deskHelp: return "原版按键"
        case .about: return "版本信息"
        case .history: return "历史记录"
        case .speakers: return "角色配音"
        case .menu: return "阅读菜单"
        case .sceneReturn: return "退出回想"
        case .works: return "本机作品"
        case .chronicle: return "年代记"
        case .manage: return "资源管理"
        case .gallery: return "图鉴"
        case .music: return "音乐鉴赏"
        case .credits: return "制作人员"
        }
    }
}

@MainActor
struct ReaderSheet: View {
    @EnvironmentObject private var shelf: Shelf
    let panel: ReaderPanel

    var body: some View {
        NavigationStack {
            destination
                .navigationTitle(panel.title(in:shelf.classic))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { shelf.closePanel() }
                            .accessibilityIdentifier("panel-done")
                    }
                }
                .toolbarBackground(Steel.ink, for: .navigationBar)
        }
        .tint(Steel.scarlet)
    }

    @ViewBuilder
    private var destination: some View {
        switch panel {
        case .menu: MenuPanel()
        case .sceneReturn:
            if let skin = shelf.classic { SceneReturnPrompt(skin:skin) }
        case .readerHelp, .deskHelp, .about: ReadingHelp()
        case .bookmarks: BookmarkPanel()
        case .library: ChapterPanel()
        case .history: HistoryPanel()
        case .settings, .appearance: PreferencesPanel()
        case .speakers: SpeakerPanel()
        case .works: WorkPicker()
        case .chronicle, .manage, .gallery, .music, .credits: EmptyView()
        }
    }
}

@MainActor
private struct WorkPicker: View {
    @EnvironmentObject private var shelf: Shelf

    var body: some View {
        List {
            if let paths = shelf.paths {
                Section {
                    ForEach(paths.catalog.works) { item in
                        Button {
                            shelf.selectWork(item.id)
                        } label: {
                            HStack(spacing: 14) {
                                Crest().frame(width: 44, height: 44)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(item.title).font(.headline).foregroundColor(Steel.ivory)
                                    Text("\(item.chapterCount) 章  ·  \(item.id)")
                                        .font(.caption).foregroundColor(Steel.silver)
                                        .lineLimit(2)
                                }
                                Spacer()
                                if item.id == paths.catalog.selected {
                                    Image(systemName: "checkmark").foregroundColor(Steel.gold)
                                }
                            }.padding(.vertical, 5).contentShape(Rectangle())
                        }
                    }
                    if paths.hasLooseStory {
                        Button {
                            shelf.selectWork(nil)
                        } label: {
                            Label("打开本机 Content 文件夹", systemImage: "folder")
                                .frame(minHeight: 44)
                        }
                    }
                } footer: {
                    Text("每部作品单独保存进度、阅读设置和人声音调。完整资源包只替换相同作品 ID 的内容。")
                }
                .listRowBackground(Steel.panel)
            }
        }.scrollContentBackground(.hidden).background(Steel.ink)
    }
}

@MainActor
private struct MenuPanel: View {
    @EnvironmentObject private var shelf: Shelf

    var body: some View {
        List {
            if let scene = shelf.scene {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Eyebrow(text: scene.id.uppercased())
                        Text(scene.title(in: shelf.prefs.subtitles)).font(.title3.weight(.semibold))
                        Text(shelf.line?.zh ?? "").font(.callout).foregroundColor(Steel.silver)
                            .lineLimit(2)
                    }
                    .padding(.vertical, 8)
                }
                .listRowBackground(Steel.panel)
            }
            Section {
                NavigationLink {
                    ChapterPanel().navigationTitle("章节目录")
                } label: { Label("章节目录", systemImage: "list.bullet") }
                NavigationLink {
                    if let skin = shelf.classic {
                        ClassicFiles(skin: skin).navigationTitle("存档与读取")
                    } else {
                        BookmarkPanel().navigationTitle("存档与读取")
                    }
                } label: { Label("存档与读取", systemImage: "bookmark") }
                .accessibilityIdentifier("menu-saves")
                NavigationLink {
                    HistoryPanel().navigationTitle("历史记录")
                } label: { Label("历史记录", systemImage: "clock.arrow.circlepath") }
                NavigationLink {
                    ReadingHelp().background(Steel.ink).navigationTitle("操作帮助")
                } label: { Label("操作帮助", systemImage:"questionmark.circle") }
                .accessibilityIdentifier("menu-help")
                if shelf.index?.speakers.isEmpty == false {
                    NavigationLink {
                        SpeakerPanel().navigationTitle("角色配音")
                    } label: { Label("角色配音", systemImage: "waveform") }
                }
                NavigationLink {
                    PreferencesPanel().navigationTitle("设置")
                } label: { Label("设置", systemImage: "slider.horizontal.3") }
                .accessibilityIdentifier("menu-settings")
            }
            .listRowBackground(Steel.panel)
            Section {
                Button {
                    shelf.returnHome()
                } label: {
                    Label("保存进度并返回标题", systemImage: "house")
                }
                .accessibilityIdentifier("return-title")
            }
            .listRowBackground(Steel.panel)
        }
        .scrollContentBackground(.hidden).background(Steel.ink)
    }
}

enum ChapterFilter: String, Codable {
    case all, branches, originals

    var title: String {
        switch self {
        case .all: return "全部"
        case .branches: return "分支"
        case .originals: return "保留页"
        }
    }
}

extension SceneBook {
    var hasRouteList: Bool { routes?.isEmpty == false }
    var hasOriginalPages: Bool { originalPages?.isEmpty == false }
    var hasSceneDirectory: Bool { hasRouteList || hasOriginalPages }
    var hasBranchRoutes: Bool {
        (routes?.count ?? 0) > 1 || choices?.isEmpty == false
            || routes?.contains(where: { !$0.choices.isEmpty }) == true
    }

    func canStart(in index: StoryIndex?) -> Bool {
        included && !lines.isEmpty && index?.entries[id] != nil
    }

    func listed(in index: StoryIndex, filter: ChapterFilter, query: String) -> Bool {
        guard canStart(in: index) || hasSceneDirectory else { return false }
        switch filter {
        case .all: break
        case .branches: guard hasBranchRoutes else { return false }
        case .originals: guard hasOriginalPages else { return false }
        }
        guard !query.isEmpty else { return true }
        return title.localizedCaseInsensitiveContains(query) || id.localizedCaseInsensitiveContains(query)
            || titleJa?.localizedCaseInsensitiveContains(query) == true
            || choices?.contains { $0.matchesDirectory(query) } == true
            || routes?.contains { $0.matchesDirectory(query) } == true
    }
}

/// The chapter list and details are mutually exclusive. Keep the filters
/// and the selected route across the independent replay in this window.
@MainActor
struct ChapterDirectory: DynamicProperty {
    @State var search = ""
    @State var routeSearch = ""
    @State var filter = ChapterFilter.all
    @State var group = 0
    @State var unreadOnly = false
    @State private(set) var selected: SceneBook?
    @State private(set) var focus: String?
    @State private var returnChapter: String?
    @SceneStorage("chapterDirectory.return") private var resume = ""

    private struct ReturnPoint: Codable {
        let project: String
        let chapter: String
        let route: String
        let search: String
        let routeSearch: String
        let group: Int
        let filter: ChapterFilter
        let unreadOnly: Bool
    }

    var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    func toggle(_ scope: ChapterFilter) {
        filter = filter == scope ? .all : scope
    }

    func open(_ chapter: SceneBook) {
        let term = query
        focus = term.isEmpty || filter == .originals ? nil : chapter.routes?.first { $0.matchesDirectory(term) }?.id
        routeSearch = ""
        selected = chapter
    }

    func close() {
        returnChapter = selected?.id
        selected = nil
        focus = nil
        routeSearch = ""
    }

    func play(_ route: ChapterRoute, shelf: Shelf) {
        guard let selected, let project = shelf.index?.story.projectID else { return }
        let point = ReturnPoint(project: project, chapter: selected.id, route: route.id, search: search,
                                routeSearch: routeSearch,
                                group: group, filter: filter, unreadOnly: unreadOnly)
        let encoded = (try? JSONEncoder().encode(point)).map { String(decoding:$0,as:UTF8.self) }
        shelf.directoryReturn = encoded
        resume = encoded ?? ""
        shelf.beginRoute(route)
        if shelf.panel == .library {
            shelf.directoryReturn = nil
            resume = ""
        }
    }

    func restore(shelf: Shelf) -> String? {
        if let chapter = returnChapter {
            returnChapter = nil
            return chapter
        }
        let pending = shelf.directoryReturn ?? resume
        guard !pending.isEmpty, let index = shelf.index, shelf.recallGroup == nil,
              let saved = try? JSONDecoder().decode(ReturnPoint.self, from: Data(pending.utf8)),
              saved.project == index.story.projectID, shelf.recallFocus == saved.route,
              shelf.engine?.cursor.recall?.id != saved.route,
              let scene = index.story.scenes.first(where: { $0.id == saved.chapter }),
              scene.routes?.contains(where: { $0.id == saved.route }) == true else { return nil }
        shelf.directoryReturn = nil
        resume = ""
        search = saved.search
        routeSearch = saved.routeSearch
        filter = saved.filter
        group = saved.group
        unreadOnly = saved.unreadOnly
        selected = scene
        focus = saved.route
        return scene.id
    }
}

/// One scroll surface for route triggers and authored text outside normal play.
/// Only route rows invoke the engine. Reading an original page cannot move it.
@MainActor
struct ChapterScenes: View {
    @EnvironmentObject private var shelf: Shelf
    let chapter: SceneBook
    let skin: ClassicSkin?
    let compact: Bool
    let focus: String?
    let startWithPages: Bool
    @Binding var routeSearch: String
    @FocusState private var typing: Bool
    let back: () -> Void
    let play: (ChapterRoute) -> Void

    private var gold: Color { skin == nil ? Steel.gold : Antique.gilt }
    private var titleFont: Font {
        skin == nil ? .headline : Antique.type(compact ? 17 : 20)
    }
    private var textFont: Font {
        skin == nil ? .body : Antique.type(compact ? 16 : 18)
    }
    private var longList: Bool { (chapter.routes?.count ?? 0) > 6 }
    private var visibleRoutes: [ChapterRoute] {
        let all = chapter.routes ?? []
        guard let term = routeSearch.clean else { return all }
        return all.filter { $0.matchesDirectory(term) }
    }

    private var routeField: some View {
        HStack(spacing: 0) {
            TextField("搜索选项", text: $routeSearch)
                .font(textFont).textInputAutocapitalization(.never).disableAutocorrection(true)
                .focused($typing).submitLabel(.search).onSubmit { typing = false }
                .padding(.leading, 8).accessibilityIdentifier("route-search")
            if !routeSearch.isEmpty {
                Button { routeSearch = ""; typing = false } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }.accessibilityIdentifier("route-clear").accessibilityLabel("清除选项搜索")
            }
        }
        .frame(width: compact ? 154 : 245, height: 44).background(panel)
    }

    var body: some View {
        let matches = visibleRoutes
        return ScrollViewReader { proxy in
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Button(action: back) {
                        Label("返回", systemImage: "chevron.backward")
                            .font(textFont).frame(width: 80, height: 44)
                            .background(panel).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("chapter-scenes-back")
                    Text(chapter.title(in: shelf.prefs.subtitles))
                        .font(titleFont).foregroundColor(gold)
                        .lineLimit(2).minimumScaleFactor(0.76)
                    Spacer(minLength: 0)
                    if longList { routeField }
                    if chapter.hasRouteList && (chapter.hasOriginalPages || longList) {
                        jump("场景", anchor: "route-start", proxy: proxy)
                    }
                    if chapter.hasRouteList && chapter.hasOriginalPages {
                        jump("保留页", anchor: "original-start", proxy: proxy)
                    }
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 7) {
                        if chapter.hasRouteList {
                            Text("场景与触发条件").font(titleFont).foregroundColor(gold)
                                .padding(.vertical, 3).id("route-start")
                            if matches.isEmpty {
                                Text("没有匹配的场景").font(textFont).padding(.vertical, 8)
                            }
                            ForEach(matches) { route in
                                routeRow(route).id("route-" + route.id)
                            }
                        }
                        if let pages = chapter.originalPages, !pages.isEmpty {
                            Text("原作保留 · 正常流程跳过").font(titleFont).foregroundColor(gold)
                                .padding(.vertical, 4).accessibilityIdentifier("chapter-originals-title")
                                .id("original-start")
                            ForEach(pages) { page in originalRow(page) }
                        }
                    }
                }
                .accessibilityIdentifier("chapter-scene-list")
                .scrollDismissesKeyboard(.immediately)
                .onChange(of: routeSearch) { _ in proxy.scrollTo("route-start", anchor: .top) }
                .task {
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    if let focus { proxy.scrollTo("route-" + focus, anchor: .center) }
                    else if startWithPages { proxy.scrollTo("original-start", anchor: .top) }
                }
            }
            .buttonStyle(.plain)
            .foregroundColor(.white)
            .padding(.horizontal, compact ? 12 : 24).padding(.vertical, 8)
            .background(skin == nil ? Steel.ink : Antique.night.opacity(0.96))
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { back() }
    }

    @ViewBuilder private var panel: some View {
        if let skin {
            StoneBackdrop(skin: skin).modifier(Beveled(metallic: true))
        } else {
            RoundedRectangle(cornerRadius: 9).fill(Steel.panel)
        }
    }

    private func jump(_ title: String, anchor: String, proxy: ScrollViewProxy) -> some View {
        Button { typing = false; proxy.scrollTo(anchor, anchor: .top) } label: {
            Text(title).font(textFont).frame(minWidth: 76, minHeight: 44)
                .background(panel).contentShape(Rectangle())
        }
        .accessibilityIdentifier("chapter-jump-" + anchor)
    }

    private func routeRow(_ route: ChapterRoute) -> some View {
        Button { typing = false; play(route) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(route.title(in:shelf.prefs.subtitles)).font(titleFont).foregroundColor(gold)
                    if let detail = route.detail(in:shelf.prefs.subtitles).clean {
                        Text(detail).font(textFont).lineSpacing(3)
                    }
                }.fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                VStack(spacing: 3) {
                    Label("回放", systemImage: "play.fill").font(textFont)
                    if route.count > 0 {
                        Text("\(route.count) 框").font(.caption.monospacedDigit()).foregroundColor(gold)
                    }
                }.fixedSize()
            }
            .padding(.horizontal, 13).padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .background(panel)
            .overlay(Rectangle().strokeBorder(gold.opacity(focus == route.id ? 0.85 : 0.12))
                .allowsHitTesting(false))
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("chapter-route-" + route.id)
        .accessibilityLabel([route.title(in:shelf.prefs.subtitles),
                             route.detail(in:shelf.prefs.subtitles), "回放"].joined(separator: "，"))
    }

    private func originalRow(_ page: OriginalPage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if let name = page.name?.clean { Text(name).font(titleFont) }
                Spacer(minLength: 4)
                Text("原稿第 \(page.position) 框").font(.caption.monospacedDigit())
            }
            .foregroundColor(gold)
            Text(page.zh).font(textFont).lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("chapter-original-" + page.id)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(13).background(panel)
    }
}

@MainActor
private struct ChapterPanel: View {
    @EnvironmentObject private var shelf: Shelf
    private var directory = ChapterDirectory()
    @FocusState private var searching: Bool
    @State private var pending: SceneBook?

    private var chapters: [SceneBook] {
        guard let index = shelf.index else { return [] }
        let term = directory.query
        return index.story.scenes.filter { scene in
            scene.listed(in: index, filter: directory.filter, query: term)
                && (!directory.unreadOnly || scene.lines.contains { !shelf.visited.contains($0.id) })
        }
    }

    var body: some View {
        ZStack {
            if let chapter = directory.selected {
                ChapterScenes(chapter: chapter, skin: nil, compact: true, focus: directory.focus,
                              startWithPages: directory.filter == .originals, routeSearch: directory.$routeSearch,
                              back: directory.close,
                              play: { directory.play($0, shelf: shelf) })
            } else {
                listing
            }
        }
        .interactiveDismissDisabled(directory.selected != nil)
        .toolbar(directory.selected == nil ? .visible : .hidden, for: .navigationBar)
    }

    private var listing: some View {
        let all = shelf.index?.story.scenes ?? []
        let visible = chapters
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    Text("从目录进入将从本章起点开始，分支条件恢复初始值。要延续原选择，请读取存档。")
                        .font(.footnote).foregroundColor(Steel.silver)
                        .fixedSize(horizontal: false, vertical: true)
                    TextField("搜索章节、编号或选项", text: directory.$search)
                        .textInputAutocapitalization(.never).disableAutocorrection(true)
                        .textFieldStyle(.roundedBorder).focused($searching)
                        .accessibilityIdentifier("chapter-search")
                    if all.contains(where: { $0.hasBranchRoutes || $0.hasOriginalPages }) {
                        Picker("显示范围", selection: directory.$filter) {
                            Text("全部").tag(ChapterFilter.all)
                            if all.contains(where: \.hasBranchRoutes) { Text("分支").tag(ChapterFilter.branches) }
                            if all.contains(where: \.hasOriginalPages) { Text("保留页").tag(ChapterFilter.originals) }
                        }.pickerStyle(.segmented)
                    }
                    Toggle("仅显示未读完的章节", isOn: directory.$unreadOnly)
                        .font(.callout)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 172, maximum: 290), spacing: 10)],
                              alignment: .leading, spacing: 10) {
                        ForEach(visible) { scene in
                            chapterCard(scene).id(scene.id)
                        }
                    }
                    if visible.isEmpty {
                        Text("没有匹配的章节").font(.callout).foregroundColor(Steel.silver)
                    }
                }.padding(16)
            }
            .scrollDismissesKeyboard(.immediately)
            .onAppear {
                if let chapter = directory.restore(shelf: shelf), directory.selected == nil {
                    proxy.scrollTo(chapter, anchor: .center)
                }
            }
        }
        .background(Steel.ink)
        .confirmationDialog("从本章重新开始？", isPresented: Binding(get: { pending != nil }, set: {
            if !$0 { pending = nil }
        }), titleVisibility: .visible, presenting: pending) { chapter in
            Button("进入本章") { shelf.beginChapter(chapter) }
            Button("取消", role: .cancel) { }
        } message: { _ in
            Text("自动存档将更新到新的位置，手动存档保留。")
        }
    }

    private func chapterCard(_ scene: SceneBook) -> some View {
        let read = scene.lines.reduce(0) { $0 + (shelf.visited.contains($1.id) ? 1 : 0) }
        let total = scene.lines.count
        let here = scene.id == shelf.scene?.id
        let canStart = scene.canStart(in: shelf.index)
        return VStack(spacing: 5) {
            Button {
                searching = false
                if !canStart {
                    directory.open(scene)
                } else if shelf.engine != nil || shelf.slots[0] != nil {
                    pending = scene
                } else {
                    shelf.beginChapter(scene)
                }
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Eyebrow(text: scene.id.uppercased())
                        Spacer()
                        if here {
                            Image(systemName: "book.fill").foregroundColor(Steel.scarlet)
                        } else if read == total && total > 0 {
                            Image(systemName: "checkmark").foregroundColor(Steel.gold)
                        }
                    }
                    Text(scene.title(in: shelf.prefs.subtitles)).font(.system(size: 15, weight: .medium))
                        .foregroundColor(Steel.ivory)
                        .lineLimit(2, reservesSpace: true)
                        .multilineTextAlignment(.leading)
                    if canStart {
                        ProgressView(value: Double(read), total: Double(total))
                            .tint(here ? Steel.scarlet : Steel.gold)
                        Text("已读 \(read) / \(total)").font(.caption2.monospacedDigit()).foregroundColor(Steel.silver)
                    }
                }
                .padding(13).contentShape(Rectangle())
            }.accessibilityIdentifier("chapter-start-" + scene.id)
            if scene.hasSceneDirectory {
                Button {
                    searching = false
                    directory.open(scene)
                } label: {
                    Label(scene.hasRouteList ? "场景" : "保留页", systemImage: "list.bullet")
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundColor(Steel.gold).background(Steel.raised)
                        .contentShape(Rectangle())
                }.accessibilityIdentifier("chapter-scenes-" + scene.id)
            }
        }
        .modifier(PanelSurface(active: here))
        .buttonStyle(.plain)
    }
}

@MainActor
private struct BookmarkPanel: View {
    @EnvironmentObject private var shelf: Shelf
    @State private var pending: Operation?
    @State private var editor: FileTextTarget = .jump
    @State private var editing = false
    @State private var input = ""

    private struct Operation {
        let slot: Int
        let kind: ConfirmationKind

        var verb: String {
            switch kind {
            case .delete: return "删除"
            case .load: return "读取"
            case .overwrite: return "覆盖"
            default: return "写入"
            }
        }

        var title: String { verb + SaveBank.slotName(slot) + "？" }
    }

    var body: some View {
        VStack(spacing: 0) {
            pageControls.padding(.horizontal, 14)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 10)], spacing: 10) {
                    if let live = shelf.slots[0] { card(0, entry: live) }
                    if shelf.engine != nil || shelf.slots[Shelf.quickSlot] != nil {
                        card(Shelf.quickSlot, entry: shelf.slots[Shelf.quickSlot])
                    }
                    ForEach(0..<StageLayout.perPage, id: \.self) { cell in
                        if let slot = StageLayout.slot(shelf.filePage, cell) {
                            card(slot, entry: shelf.slots[slot])
                        }
                    }
                }
                .padding(14)
            }.id(shelf.filePage)
        }
        .background(Steel.ink)
        .alert(pending?.title ?? "", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { action in
            Button(action.verb, role: action.kind == .delete || action.kind == .overwrite ? .destructive : nil) {
                perform(action)
            }
            Button("取消", role: .cancel) { }
        } message: { action in
            Text(shelf.slots[action.slot]?.clockText ?? "")
        }
        .alert(editor.title, isPresented: $editing) {
            TextField(editor.fields.label, text: $input)
                .keyboardType(editor.isJump ? .numberPad : .default)
                .accessibilityIdentifier(editor.fields.id)
            Button("取消", role: .cancel) {}
            Button(editor.fields.action) { submit() }
                .disabled(!editor.accepts(input))
                .accessibilityIdentifier(editor.fields.button)
        }
    }

    private var pageControls: some View {
        HStack(spacing: 6) {
            ToolButton(icon:"chevron.left", label:"上一页") { shelf.filePageChanged(shelf.filePage - 1) }
                .disabled(shelf.filePage == 0).accessibilityIdentifier("previous-page")
            Menu {
                Button("输入页码…") { edit(.jump) }.accessibilityIdentifier("type-page")
                ForEach(shelf.pageNumbers, id: \.self) { page in
                    let note = shelf.fileMemos[page].map { "　" + String($0.prefix(12)) } ?? ""
                    Button("第 \(page+1) 页" + note) { shelf.filePageChanged(page) }
                }
            } label: {
                Label("第 \(shelf.filePage+1) 页", systemImage: "chevron.down")
                    .lineLimit(1).minimumScaleFactor(0.7).frame(minHeight: 44)
            }.accessibilityIdentifier("pick-page")
            ToolButton(icon:"chevron.right", label:"下一页") { shelf.filePageChanged(shelf.filePage + 1) }
                .disabled(shelf.filePage == StageLayout.maxPage).accessibilityIdentifier("next-page")
            Spacer(minLength: 0)
            Button { edit(.note(shelf.filePage), value:shelf.pageMemo) } label: {
                Label(shelf.pageMemo.clean ?? "备注", systemImage:"square.and.pencil")
                    .lineLimit(1).frame(minHeight: 44)
            }.accessibilityLabel("本页备注").accessibilityValue(shelf.pageMemo)
                .accessibilityIdentifier("page-note")
        }
        .foregroundColor(Steel.ivory)
    }

    private var pageIndex: Int? { StageLayout.displayIndex(input, last:StageLayout.maxPage) }

    private func edit(_ field: FileTextTarget, value: String = "") {
        editor = field
        input = value
        editing = true
    }

    private func submit() {
        switch editor {
        case .name(let slot): shelf.rename(slot, to:input)
        case .note(let page): shelf.changeMemo(input, page:page)
        case .jump: if let pageIndex { shelf.filePageChanged(pageIndex) }
        }
    }

    private func request(_ slot: Int, _ kind: ConfirmationKind) {
        let action = Operation(slot:slot, kind:kind)
        if shelf.prefs.confirm(kind, quick:slot == Shelf.quickSlot) { pending = action }
        else { perform(action) }
    }

    private func perform(_ action: Operation) {
        switch action.kind {
        case .load: shelf.load(action.slot)
        case .save, .overwrite: shelf.save(action.slot)
        case .delete: shelf.erase(action.slot)
        default: break
        }
    }

    private func card(_ number: Int, entry: Bookmark?) -> some View {
        let quick = number == Shelf.quickSlot
        let archived = number > 0 && entry?.automatic == true
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Eyebrow(text: (archived ? "自动 · " : "") + SaveBank.slotName(number))
                Spacer(minLength: 0)
                if let entry {
                    Text(entry.clockText)
                        .font(.caption2.monospacedDigit()).foregroundColor(Steel.silver)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            Text(entry?.label?.clean ?? entry?.title ?? "空白存档")
                .lineLimit(1).font(.headline)
                .foregroundColor(entry == nil ? Steel.silver : Steel.ivory)
            if let entry {
                Text(entry.place?.clean ?? entry.title)
                    .lineLimit(1).font(.caption).foregroundColor(Steel.gold)
                Text(entry.preview(in:shelf.prefs.subtitles,index:shelf.index))
                    .font(.footnote).foregroundColor(Steel.silver)
                    .lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
            }
            HStack(spacing: 6) {
                if entry != nil {
                    ValueButton(title: "读取", icon: "play.fill", primary: number == 0) {
                        request(number,.load)
                    }.accessibilityIdentifier(quick ? "quick-load" : "load-\(number)")
                }
                if number != 0 && shelf.engine != nil {
                    ValueButton(title: "保存", icon: "square.and.arrow.down") {
                        request(number,entry == nil ? .save:.overwrite)
                    }.accessibilityIdentifier(quick ? "quick-save" : "save-\(number)")
                }
                if let entry {
                    Menu {
                        if number > 0 {
                            Button("改名") { edit(.name(number), value:entry.label ?? "") }
                                .accessibilityIdentifier("rename-\(number)")
                        }
                        Button("删除", role:.destructive) { request(number,.delete) }
                            .accessibilityIdentifier(quick ? "delete-quick" : "delete-\(number)")
                    } label: {
                        Image(systemName:"ellipsis.circle").frame(width:44,height:44)
                            .contentShape(Rectangle())
                    }.accessibilityLabel(SaveBank.slotName(number) + "操作")
                        .accessibilityIdentifier("slot-actions-\(number)")
                }
            }
        }
        .padding(13).modifier(PanelSurface(active: number == 0))
    }
}

@MainActor
private struct HistoryPanel: View {
    @EnvironmentObject private var shelf: Shelf
    @State private var jumping: Int?

    var body: some View {
        let history = shelf.engine?.trail ?? []
        let current=shelf.transcriptLine
        let events=shelf.engine?.transcriptPositions(includeCurrent:current != nil) ?? []
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if events.isEmpty {
                        Text("还没有上一句。")
                            .font(.callout).foregroundColor(Steel.silver)
                            .frame(maxWidth: .infinity).padding(24)
                    }
                    ForEach(events.indices, id: \.self) { position in
                        let entry=events[position]
                        if let pos=entry.anchor {
                            if history[pos].choiceLabels != nil {
                                if let options = history[pos].translatedMenu(shelf.index) {
                                    let text = options.map { $0.label(in:shelf.prefs.subtitles) }.joined(separator:" / ")
                                    Button("回到选项 · " + text) { jumping = pos }
                                        .multilineTextAlignment(.leading)
                                        .frame(minHeight:44)
                                } else {
                                    Button("回到选项") { jumping = pos }
                                }
                            } else if let line = shelf.index?.line(history[pos].lineID) {
                                item(line, at:pos)
                            }
                        } else if let current {
                            item(current,at:nil,current:entry.copy==0)
                        }
                    }
                    Color.clear.frame(height: 1).id("last")
                }
                .padding(16)
            }
            .background(Steel.ink)
            .onAppear { proxy.scrollTo("last", anchor: .bottom) }
        }
        .confirmationDialog("回到这句对话？", isPresented: Binding(get: { jumping != nil }, set: {
            if !$0 { jumping = nil }
        }), titleVisibility: .visible, presenting: jumping) { position in
            Button("确认回到这里") { shelf.rewind(position) }
            Button("取消", role: .cancel) { }
        } message: { _ in
            Text("将恢复到当时的分支状态，之后的阅读历史会从此处重写。")
        }
    }

    private func item(_ line: Dialogue, at pos: Int?, current:Bool=true) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(line.speaker(in: shelf.prefs.subtitles).clean ?? "旁白")
                    .font(.headline).foregroundColor(Steel.gold)
                Spacer()
                if line.voice?.clean != nil {
                    ToolButton(icon: "speaker.wave.2", label: "重听") { shelf.replay(line) }
                }
                if let pos {
                    ToolButton(icon: "arrow.uturn.backward", label: "回到此处") { jumping = pos }
                } else if current { Text("当前").foregroundColor(Steel.gold) }
            }
            Text(line.primary(in: shelf.prefs.subtitles))
                .font(Font(shelf.prefs.dialogueTypeface(17))).lineSpacing(4)
                .foregroundColor(Steel.ivory)
                .readingGuide(line,language:shelf.prefs.subtitles,
                              font:shelf.prefs.dialogueTypeface(17),tint:Steel.ivory,spacing:4)
            if let secondary = line.secondary(in: shelf.prefs.subtitles) {
                Text(secondary).font(.callout).foregroundColor(Steel.silver)
                    .readingGuide(line,language:shelf.prefs.subtitles,secondary:true,
                                  font:shelf.prefs.dialogueTypeface(16),tint:Steel.silver)
            }
            if line.id == shelf.spokenID && shelf.previewing, let status = shelf.playbackNote {
                Text(status).font(.caption).foregroundColor(Steel.silver)
            }
        }
        .padding(.horizontal, 15).padding(.vertical, 10)
        .modifier(PanelSurface(active: line.id == shelf.spokenID && shelf.previewing))
    }
}
