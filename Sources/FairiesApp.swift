import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import UIKit
import GameController
import Combine

@main
@MainActor
final class FairiesApp: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let result = UISceneConfiguration(name: "Landscape", sessionRole: session.role)
        result.delegateClass = LandscapeScene.self
        return result
    }

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        LandscapeHost.windowMask
    }
}

@MainActor
final class LandscapeScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private let shelf = Shelf()
    private var host: LandscapeHost? { window?.rootViewController as? LandscapeHost }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let root = RootView().environmentObject(shelf)
            .preferredColorScheme(.dark).tint(Steel.scarlet)
        let host = LandscapeHost(rootView: AnyView(root), shelf:shelf)
        let window = UIWindow(windowScene: scene)
        window.backgroundColor = .black
        window.rootViewController = host
        self.window = window
        window.makeKeyAndVisible()
        host.requestLandscape()
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-VisitSettings"),
           let link = URL(string:UIApplication.openSettingsURLString) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                UIApplication.shared.open(link)
            }
        }
        #endif
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        shelf.activityChanged(true)
        host?.listenToControllers()
        host?.requestLandscape()
    }
    func sceneWillResignActive(_ scene: UIScene) {
        host?.pads.stop()
        shelf.activityChanged(false)
    }

    func sceneDidDisconnect(_ scene: UIScene) { host?.pads.stop() }

    @available(iOS 26.0, *)
    func windowScene(_ scene: UIWindowScene, didUpdateEffectiveGeometry previous: UIWindowScene.Geometry) {
        let current = scene.effectiveGeometry
        if current.interfaceOrientation != previous.interfaceOrientation {
            host?.syncLock()
        }
        #if targetEnvironment(simulator)
        host?.recordGeometry()
        #endif
    }
}

/// One owner per foreground window. Binding and teardown happen on the
/// main actor. A late callback from a detached device has no authority.
@MainActor
final class ReaderGamepads: NSObject, ObservableObject {
    let presses = PassthroughSubject<(UUID, ReadingPadButton), Never>()
    private struct Binding {
        let ticket: UUID
        let buttons: [GCControllerButtonInput]
    }
    private var connected = [ObjectIdentifier:Binding]()
    private var prompts = [UUID]()
    private var receive: ((ReadingPadButton) -> Void)?

    // Only an explicitly mounted menu owns these non-destructive commands.
    private var menuOwners = [ReaderPanel:(id:UUID, pages:Bool)]()
    func mountMenu(_ panel:ReaderPanel, id:UUID, pages:Bool) {
        menuOwners[panel] = (id, pages)
    }
    func unmountMenu(_ panel:ReaderPanel, id:UUID) {
        if menuOwners[panel]?.id == id { menuOwners[panel] = nil }
    }
    func setMenuPages(_ panel:ReaderPanel, id:UUID, pages:Bool) {
        if menuOwners[panel]?.id == id { menuOwners[panel]?.pages = pages }
    }
    private func owner(_ button:ReadingPadButton, in panel:ReaderPanel?) -> UUID? {
        guard let panel, let menu=menuOwners[panel] else { return nil }
        switch button {
        case .back: return menu.id
        case .left,.right: return menu.pages ? menu.id : nil
        default: return nil
        }
    }
    func menuKey(_ key:ReaderKey, to shelf:Shelf) -> Bool {
        guard prompts.isEmpty, shelf.acceptsGamepadInput else { return false }
        let button:ReadingPadButton
        switch key {
        case .escape: button = .back
        case .previous,.left: button = .left
        case .next,.right: button = .right
        default: return false
        }
        guard let id=owner(button,in:shelf.panel) else { return false }
        presses.send((id,button))
        return true
    }

    func showPrompt(_ id: UUID) {
        hidePrompt(id)
        prompts.append(id)
    }

    func hidePrompt(_ id: UUID) { prompts.removeAll { $0 == id } }

    /// The safe margins are outside the prompt view. Send their tap to
    /// the same one-shot cancellation path while a prompt owns the menu.
    func cancelTopPrompt() -> Bool {
        guard let id = prompts.last else { return false }
        presses.send((id, .back))
        return true
    }

    func dispatch(_ button: ReadingPadButton, to shelf: Shelf) {
        if let id = prompts.last ?? owner(button,in:shelf.panel) {
            presses.send((id, button))
        } else if let key = button.readerKey(panel: shelf.panel) {
            _ = shelf.keyDown(key)
        }
    }

    func listen(_ callback: @escaping (ReadingPadButton) -> Void) {
        guard receive == nil else { return }
        receive = callback
        let center = NotificationCenter.default
        center.addObserver(self, selector:#selector(refresh(_:)), name:.GCControllerDidConnect, object:nil)
        center.addObserver(self, selector:#selector(refresh(_:)), name:.GCControllerDidDisconnect, object:nil)
        synchronize()
    }

    @objc nonisolated private func refresh(_ note: Notification) {
        Task { @MainActor [weak self] in self?.synchronize() }
    }

    private func synchronize() {
        guard receive != nil else { return }
        let controllers = GCController.controllers()
        let active = Set(controllers.map(ObjectIdentifier.init))
        for id in Array(connected.keys) where !active.contains(id) { detach(id) }
        for device in controllers {
            let id = ObjectIdentifier(device)
            guard connected[id] == nil, let pad = device.extendedGamepad else { continue }
            let keys: [(GCControllerButtonInput, ReadingPadButton)] = [
                (pad.dpad.up, .up), (pad.dpad.down, .down),
                (pad.dpad.left, .left), (pad.dpad.right, .right),
                (pad.buttonA, .accept), (pad.buttonB, .back), (pad.buttonX, .history)
            ]
            let ticket = UUID()
            connected[id] = Binding(ticket:ticket, buttons:keys.map { $0.0 })
            for (button, key) in keys {
                button.pressedChangedHandler = { [weak self] _, _, pressed in
                    guard pressed else { return }
                    Task { @MainActor [weak self] in
                        guard let self, self.connected[id]?.ticket == ticket else { return }
                        self.receive?(key)
                    }
                }
            }
        }
    }

    private func detach(_ id: ObjectIdentifier) {
        guard let binding = connected.removeValue(forKey:id) else { return }
        for button in binding.buttons { button.pressedChangedHandler = nil }
    }

    func stop() {
        guard receive != nil else { return }
        receive = nil
        NotificationCenter.default.removeObserver(self, name:.GCControllerDidConnect, object:nil)
        NotificationCenter.default.removeObserver(self, name:.GCControllerDidDisconnect, object:nil)
        for id in Array(connected.keys) { detach(id) }
    }
}

/// The game is always a landscape view. A resizable iPadOS window and the game's
/// coordinate space can differ. Never project a landscape rectangle into a small
/// strip across the middle of a tall display. Give it the long axis of the display.
@MainActor
final class LandscapeHost: UIViewController, UIGestureRecognizerDelegate {
    private let content: UIHostingController<AnyView>
    private let shelf:Shelf
    fileprivate let pads: ReaderGamepads
    private var playingRight = true
    private var observing = false

    static var windowMask: UIInterfaceOrientationMask {
        // On iPadOS 26 a restrictive outer window causes system letterboxing even
        // if isInterfaceOrientationLocked is true. Only the window can resize.
        if #available(iOS 26.0,*), UIDevice.current.userInterfaceIdiom == .pad { return .all }
        return .landscape
    }

    init(rootView:AnyView,shelf:Shelf) {
        self.shelf=shelf
        let controllers = ReaderGamepads()
        pads = controllers
        content = UIHostingController(rootView:AnyView(rootView.environmentObject(controllers)))
        super.init(nibName:nil,bundle:nil)
    }
    @available(*,unavailable)
    required init?(coder:NSCoder) { fatalError() }

    func listenToControllers() {
        guard viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive else { return }
        pads.listen { [weak self] button in
            guard let self, self.viewIfLoaded?.window?.isKeyWindow == true,
                  self.presentedViewController == nil, self.content.presentedViewController == nil,
                  self.shelf.acceptsGamepadInput else { return }
            self.pads.dispatch(button, to:self.shelf)
        }
    }

    private func readingKey(_ key:UIKey) -> ReaderKey? {
        let usage=key.keyCode
        let mods=key.modifierFlags
        guard mods.intersection([.command,.alternate]).isEmpty else { return nil }
        if usage == .keyboardLeftControl || usage == .keyboardRightControl { return .control }
        guard !mods.contains(.control) else { return nil }
        switch usage {
        case .keyboardReturnOrEnter,.keypadEnter,.keyboardReturn:return .enter
        case .keyboardA:return .auto
        case .keyboardF:return .fast
        case .keyboardR:return .history
        case .keyboardPageUp:return .previous
        case .keyboardPageDown:return .next
        case .keyboardLeftArrow:return .left
        case .keyboardRightArrow:return .right
        case .keyboardUpArrow where mods.contains(.shift):return .history
        case .keyboardUpArrow:return .up
        case .keyboardDownArrow:return .down
        case .keyboardEscape:return .escape
        case .keyboardSpacebar:return .space
        case .keyboardDeleteOrBackspace,.keyboardDeleteForward:return .hide
        default:return nil
        }
    }

    override func pressesBegan(_ presses:Set<UIPress>,with event:UIPressesEvent?) {
        var unhandled=presses
        if presentedViewController == nil && content.presentedViewController == nil {
            for press in presses {
                if let key=press.key, let shortcut=readingKey(key),
                   pads.menuKey(shortcut,to:shelf) || shelf.keyDown(shortcut) {
                    unhandled.remove(press)
                }
            }
        }
        if !unhandled.isEmpty { super.pressesBegan(unhandled,with:event) }
    }

    override func pressesEnded(_ presses:Set<UIPress>,with event:UIPressesEvent?) {
        if presses.contains(where:{ $0.key?.keyCode == .keyboardLeftControl || $0.key?.keyCode == .keyboardRightControl }) {
            shelf.releaseKeyboardSkip()
        }
        super.pressesEnded(presses,with:event)
    }

    override func pressesCancelled(_ presses:Set<UIPress>,with event:UIPressesEvent?) {
        shelf.releaseKeyboardSkip()
        super.pressesCancelled(presses,with:event)
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { Self.windowMask }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }
    @available(iOS 26.0,*)
    override var prefersInterfaceOrientationLocked: Bool {
        UIDevice.current.userInterfaceIdiom == .pad
    }
    override var prefersStatusBarHidden: Bool { true }
    // UIKit owns the bottom-edge affordance. Auto-hiding the indicator
    // changes this back to single-swipe exit, so let the system keep it dim.
    override var prefersHomeIndicatorAutoHidden: Bool { false }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .bottom }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        addChild(content)
        content.view.backgroundColor = .black
        view.addSubview(content.view)
        content.didMove(toParent:self)

        let button=UITapGestureRecognizer(target:self,action:#selector(secondaryButton(_:)))
        button.buttonMaskRequired = .secondary
        button.allowedTouchTypes=[NSNumber(value:UITouch.TouchType.indirectPointer.rawValue)]
        button.delegate=self
        content.view.addGestureRecognizer(button)
        let wheel=UIPanGestureRecognizer(target:self,action:#selector(turnWheel(_:)))
        wheel.allowedScrollTypesMask = .discrete
        wheel.allowedTouchTypes=[]
        wheel.delegate=self
        content.view.addGestureRecognizer(wheel)
    }

    private var wheelState=ReaderWheel()
    func gestureRecognizerShouldBegin(_ gestureRecognizer:UIGestureRecognizer) -> Bool {
        guard presentedViewController==nil, content.presentedViewController==nil, shelf.engine != nil,
              !shelf.resumePrompt, !shelf.storyCredits, shelf.alert == nil, !shelf.selectFile,
              !shelf.loading, shelf.progress == nil else { return false }
        if gestureRecognizer is UITapGestureRecognizer { return shelf.panel == nil || shelf.panel == .history }
        guard shelf.panel == nil, !shelf.hidden else { return false }
        // Let a long dialogue, a list of choices or a scrollable side rail
        // handle input within its own viewport without also turning a page.
        let point=gestureRecognizer.location(in:content.view)
        var current=content.view.hitTest(point,with:nil)
        while let node=current {
            if let scroll=node as? UIScrollView, scroll.isScrollEnabled,
               scroll.contentSize.height+scroll.adjustedContentInset.top+scroll.adjustedContentInset.bottom
                 > scroll.bounds.height+1 { return false }
            if node === content.view { break }
            current=node.superview
        }
        return true
    }
    @objc private func secondaryButton(_ gesture:UITapGestureRecognizer) {
        if gesture.state == .ended { _=shelf.keyDown(.escape) }
    }
    @objc private func turnWheel(_ gesture:UIPanGestureRecognizer) {
        if gesture.state == .began { wheelState.begin() }
        guard gesture.state == .began || gesture.state == .changed || gesture.state == .ended else { return }
        let delta=gesture.translation(in:content.view)
        if let key=wheelState.step(dx:delta.x,dy:delta.y) { _=shelf.keyDown(key) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        positionGame()
    }

    private func positionGame() {
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        let window = view.window?.windowScene
        let system = window?.interfaceOrientation ?? .unknown
        let tall = bounds.height > bounds.width
        let angle:CGFloat
        if tall {
            let reverse = system == .portraitUpsideDown
            angle = (playingRight != reverse) ? .pi/2 : -.pi/2
        } else if #available(iOS 26.0,*), UIDevice.current.userInterfaceIdiom == .pad,
                  system.isLandscape {
            angle = (playingRight == (system == .landscapeRight)) ? 0 : .pi
        } else { angle = 0 }
        let size = CGSize(width:max(bounds.width,bounds.height),height:min(bounds.width,bounds.height))
        let transform = CGAffineTransform(rotationAngle:angle)
        let game = content.view!
        let center = CGPoint(x:bounds.midX,y:bounds.midY)
        UIView.performWithoutAnimation {
            if game.bounds.size != size { game.bounds = CGRect(origin:.zero,size:size) }
            if game.center != center { game.center = center }
            if game.transform != transform { game.transform = transform }
        }
    }

    override func viewDidAppear(_ animated:Bool) {
        super.viewDidAppear(animated)
        listenToControllers()
        if !observing {
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            NotificationCenter.default.addObserver(self, selector:#selector(physicalOrientationChanged),
                name:UIDevice.orientationDidChangeNotification, object:nil)
            observing = true
        }
        physicalOrientationChanged()
        requestLandscape()
    }

    override func viewDidDisappear(_ animated:Bool) {
        super.viewDidDisappear(animated)
        pads.stop()
        if observing {
            NotificationCenter.default.removeObserver(self, name:UIDevice.orientationDidChangeNotification, object:nil)
            UIDevice.current.endGeneratingDeviceOrientationNotifications()
            observing = false
        }
    }

    func requestLandscape() {
        guard let scene = viewIfLoaded?.window?.windowScene else { return }
        setNeedsUpdateOfSupportedInterfaceOrientations()
        if #available(iOS 26.0,*) {
            syncLock()
        }
        if Self.windowMask == .landscape && !scene.interfaceOrientation.isLandscape {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations:.landscape)) { _ in }
        }
    }

    @available(iOS 26.0,*)
    func syncLock() {
        setNeedsUpdateOfPrefersInterfaceOrientationLocked()
        viewIfLoaded?.setNeedsLayout()
        #if targetEnvironment(simulator)
        DispatchQueue.main.asyncAfter(deadline:.now()+0.4) { [weak self] in self?.recordGeometry() }
        #endif
    }

    @objc private func physicalOrientationChanged() {
        guard #available(iOS 26.0,*), UIDevice.current.userInterfaceIdiom == .pad else { return }
        switch UIDevice.current.orientation {
        case .landscapeLeft: playingRight = true
        case .landscapeRight: playingRight = false
        default: return
        }
        positionGame()
    }

    #if targetEnvironment(simulator)
    @available(iOS 26.0, *)
    func recordGeometry() {
        guard let scene = viewIfLoaded?.window?.windowScene else { return }
        let g = scene.effectiveGeometry
        let bounds = g.coordinateSpace.bounds
        let f = g.coordinateSpace.convert(bounds, to: scene.screen.fixedCoordinateSpace)
        let playable = content.view.bounds
        guard playable.width > 0, playable.height > 0 else { return }
        let data: [String:Any] = ["landscape":playable.width > playable.height,
             "bottomDeferred":preferredScreenEdgesDeferringSystemGestures == .bottom && !prefersHomeIndicatorAutoHidden,
             "locked":g.isInterfaceOrientationLocked,"content":[playable.width,playable.height],
             "container":[bounds.width,bounds.height],
             "window":[f.width,f.height],"orientation":g.interfaceOrientation.rawValue]
        if let doc = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask).first,
           let json = try? JSONSerialization.data(withJSONObject:data) {
            try? json.write(to:doc.appendingPathComponent("orientation-proof.json"),options:.atomic)
        }
    }
    #endif
}

@MainActor
struct RootView: View {
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Steel.ink.ignoresSafeArea()
            // Preserve the current menu's state until a switch has succeeded.
            if let skin = shelf.classic, !shelf.loading || shelf.panel != nil {
                OriginalStage(skin: skin)
                    .id(shelf.index?.story.projectID)
                    .allowsHitTesting(!shelf.loading && shelf.progress == nil)
                    .accessibilityHidden(shelf.loading || shelf.progress != nil)
            } else if !shelf.loading {
                if shelf.engine != nil { ReadingView() } else { CoverView() }
            }
            if shelf.loading {
                ZStack {
                    Color.black.ignoresSafeArea()
                    ProgressView().tint(.white)
                }
            } else if let progress = shelf.progress {
                installOverlay(progress)
            } else if let note = shelf.note {
                VStack {
                    Text(note)
                        .font(.callout)
                        .padding(.vertical, 10).padding(.horizontal, 16)
                        .foregroundColor(Steel.ivory)
                        .background(Steel.panel.opacity(0.97), in: Capsule())
                        .padding(.top, 6)
                    Spacer()
                }
                .allowsHitTesting(false)
            }
        }
        .animation(reduceMotion || shelf.prefs.reducedMotion ? nil : .easeOut(duration: 0.19), value: shelf.note)
        .task { await shelf.launch() }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            shelf.updatePerformance()
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            shelf.updatePerformance()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            shelf.releaseSpareAudio(memoryWarning: true)
            shelf.classic?.purge()
            Task { await Compositor.flushAll() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) {
            shelf.audioInterrupted($0)
        }
        .sheet(item: sheetSelection) { panel in
            ReaderSheet(panel: panel).environmentObject(shelf).preferredColorScheme(.dark)
        }
        .fileImporter(isPresented: $shelf.selectFile, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url): shelf.receiveFile(url)
            case .failure(let error): shelf.alert = error.localizedDescription
            }
        }
        .alert("无法完成操作", isPresented: Binding(get: { shelf.alert != nil }, set: {
            if !$0 { shelf.alert = nil }
        })) {
            Button("知道了", role: .cancel) { shelf.alert = nil }
        } message: {
            Text(shelf.alert ?? "")
        }
    }

    private var sheetSelection: Binding<ReaderPanel?> {
        Binding(get: {
            if shelf.classic != nil && shelf.panel != .works { return nil }
            return shelf.panel
        }, set: { destination in
            if let destination { shelf.show(destination) }
            else if shelf.panel == .works || shelf.classic == nil { shelf.closePanel() }
        })
    }

    private func installOverlay(_ progress: ImportProgress) -> some View {
        ZStack {
            Color.black.opacity(0.78).ignoresSafeArea().contentShape(Rectangle()).onTapGesture {}
            VStack(spacing: 17) {
                Crest().frame(width: 60, height: 60)
                Text(shelf.transferring ? "正在处理存档" : "正在导入资源").font(.headline)
                if shelf.transferring { ProgressView().tint(Steel.scarlet) }
                else { ProgressView(value: progress.fraction).tint(Steel.scarlet) }
                Text(progress.message)
                    .font(.caption.monospacedDigit()).foregroundColor(Steel.silver)
                if !shelf.transferring {
                    Button("取消导入", role: .cancel) { shelf.cancelImport() }
                        .frame(minHeight: 44)
                }
            }
            .padding(24).frame(maxWidth: 340)
            .modifier(PanelSurface())
            .padding(.horizontal, 18)
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }
}

@MainActor
struct CoverView: View {
    @EnvironmentObject private var shelf: Shelf

    var body: some View {
        GeometryReader { geo in
            let split = geo.size.width >= 600 && geo.size.width > geo.size.height * 1.20
            let small = geo.size.height < 460
            ZStack {
                NightSky(centerMoon: !split).ignoresSafeArea()
                LinearGradient(colors: [Steel.ink.opacity(split ? 0.55 : 0.25), .clear, Steel.ink.opacity(0.42)],
                               startPoint: .leading, endPoint: .trailing).ignoresSafeArea()
                if split {
                    HStack(spacing: 24) {
                        identity(compact: small).frame(maxWidth: .infinity)
                        ScrollView(showsIndicators: false) {
                            actions(compact: small).padding(.vertical, 10)
                                .frame(minHeight: geo.size.height)
                        }
                        .frame(width: min(374, geo.size.width * 0.45))
                    }
                    .padding(.horizontal, min(86, geo.size.width * 0.065))
                } else {
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 18) {
                            Spacer(minLength: 4)
                            identity(compact: geo.size.height < 710)
                            Spacer(minLength: 10)
                            actions(compact: geo.size.height < 620)
                                .frame(maxWidth: 424)
                        }
                        .padding(.vertical, 16)
                        .padding(.horizontal, 22)
                        .frame(maxWidth: .infinity, minHeight: geo.size.height)
                    }
                }
            }
        }
    }

    private func identity(compact: Bool) -> some View {
        VStack(spacing: compact ? 6 : 13) {
            Crest().frame(width: compact ? 68 : 100, height: compact ? 68 : 100)
            Text(shelf.index?.story.title?.clean ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Fairies")
                .font(.system(size: compact ? 48 : 70, weight: .semibold, design: .serif))
                .tracking(5)
                .minimumScaleFactor(0.48).lineLimit(2)
                .multilineTextAlignment(.center)
                .foregroundColor(Steel.ivory)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 12) {
                Rectangle().fill(Steel.gold).frame(width: 23, height: 1)
                Text(shelf.index?.story.subtitle?.clean ?? "FAIRIES")
                    .font(.system(size: 12, weight: .medium, design: .serif))
                    .tracking(3.5)
                    .lineLimit(1).minimumScaleFactor(0.62)
                Rectangle().fill(Steel.gold).frame(width: 23, height: 1)
            }
            .foregroundColor(Steel.ivory)
        }
        .shadow(color: .black.opacity(0.91), radius: 7, x: 0, y: 2)
        .padding(.horizontal, 6)
    }

    @ViewBuilder
    private func actions(compact: Bool) -> some View {
        VStack(spacing: compact ? 7 : 11) {
            if let index = shelf.index {
                if let saved = shelf.slots[0], !saved.cursor.ended {
                    RowAction(title: "继续阅读", icon: "play.fill", primary: true, detail: saved.title) {
                        shelf.load(0)
                    }
                    .accessibilityIdentifier("resume")
                    RowAction(title: "从头开始", icon: "book") { shelf.start() }
                } else {
                    RowAction(title: "开始阅读", icon: "play.fill", primary: true) { shelf.start() }
                        .accessibilityIdentifier("start")
                }
                if let extra = index.additionalPC {
                    RowAction(title: "追加篇", icon: "sparkles") { shelf.start(extra) }
                }
                HStack(spacing: 8) {
                    ValueButton(title: "章节", icon: "list.bullet") { shelf.show(.library) }
                    ValueButton(title: "存档", icon: "bookmark") { shelf.show(.bookmarks) }
                        .accessibilityIdentifier("title-saves")
                }
                HStack(spacing: 8) {
                    ValueButton(title: "设置", icon: "slider.horizontal.3") { shelf.show(.settings) }
                        .accessibilityIdentifier("title-settings")
                    if !shelf.isDemo {
                        ValueButton(title: "导入", icon: "square.and.arrow.down") { shelf.requestImport() }
                            .accessibilityIdentifier("update-pack")
                    }
                }
                HStack(spacing: 8) {
                    if shelf.isDemo { Eyebrow(text: "界面示例") }
                    Text("\(index.availableCount) 章")
                    Text("·")
                    Text("已读 \(percentage(index))%")
                    if !shelf.isDemo {
                        Spacer()
                        if shelf.paths?.catalog.works.isEmpty == false {
                            Button {
                                shelf.show(.works)
                            } label: {
                                Label("作品", systemImage: "books.vertical").frame(minHeight: 44)
                            }
                            .foregroundColor(Steel.gold)
                        }
                        Button {
                            Task { await shelf.reload() }
                        } label: {
                            Label("重新载入", systemImage: "arrow.clockwise")
                                .frame(minHeight: 44)
                        }
                        .foregroundColor(Steel.silver)
                    }
                }
                .font(.footnote.monospacedDigit()).foregroundColor(Steel.silver)
                .padding(.horizontal, 6)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Eyebrow(text: "本地资源")
                    Text("添加故事").font(.title2.weight(.medium)).foregroundColor(Steel.ivory)
                    Text("在“文件”中选择 .ffpack 资源包，也可通过电脑把 Content 文件夹复制到本应用。")
                        .font(.callout).foregroundColor(Steel.silver)
                        .fixedSize(horizontal: false, vertical: true)
                    RowAction(title: "选择资源包", icon: "square.and.arrow.down", primary: true) {
                        shelf.requestImport()
                    }
                    .accessibilityIdentifier("choose-pack")
                    ValueButton(title: "已复制到本机，重新载入", icon: "arrow.clockwise") {
                        Task { await shelf.reload() }
                    }
                    if shelf.paths?.catalog.works.isEmpty == false {
                        ValueButton(title: "切换作品", icon: "books.vertical") { shelf.show(.works) }
                    }
                    if let message = shelf.loadingMessage, message != MediaPaths.ContentError.missing.localizedDescription {
                        Text(message).font(.footnote).foregroundColor(Steel.scarlet)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(18)
                .modifier(PanelSurface(radius: 16))
            }
        }
    }

    private func percentage(_ index: StoryIndex) -> Int {
        let readCount = shelf.visited.reduce(0) { $0 + (index.positions[$1] == nil ? 0 : 1) }
        return readCount * 100 / max(index.positions.count, 1)
    }
}
