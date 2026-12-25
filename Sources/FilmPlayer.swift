import SwiftUI
@preconcurrency import AVFoundation

/// A local video has its own timebase. Captions are display-only and remain
/// editable in the book. There is no web view, script engine or network URL.
@MainActor
private final class FilmSurfaceView: UIView {
  override class var layerClass: AnyClass { AVPlayerLayer.self }
  var picture: AVPlayerLayer { layer as! AVPlayerLayer }
}

@MainActor
private struct FilmSurface: UIViewRepresentable {
  let player: AVPlayer
  var transparent = false
  func makeUIView(context: Context) -> FilmSurfaceView {
    let v = FilmSurfaceView()
    v.backgroundColor = transparent ? .clear : .black
    v.isOpaque = !transparent
    v.picture.videoGravity = .resizeAspect
    v.picture.player = player
    return v
  }
  func updateUIView(_ surface: FilmSurfaceView, context: Context) {
    if surface.picture.player !== player { surface.picture.player = player }
  }
  static func dismantleUIView(_ surface: FilmSurfaceView, coordinator: ()) {
    surface.picture.player = nil
  }
}

/// Movie cues in a scene are background layers. They never own the
/// dialogue clock, change audio sessions, advance the story or draw captions.
struct SceneFilmMoment: Sendable {
    let url: URL
    let time: CMTime
}

@MainActor
final class SceneFilmClock: ObservableObject {
    let player = AVQueuePlayer()
    private var loop: AVPlayerLooper?
    private var asset: URL?
    private var path: String?
    private var owner: UUID?

    func bind(_ key: String, media: MediaPaths?, owner token: UUID, active: Bool) {
        guard let file = media?.film(key), file.isFileURL else { clear(); return }
        if asset != file {
            clear()
            asset = file
            player.isMuted = true
            player.allowsExternalPlayback = false
            player.preventsDisplaySleepDuringVideoPlayback = false
            let template = AVPlayerItem(url:file)
            template.preferredForwardBufferDuration = 1
            loop = AVPlayerLooper(player:player, templateItem:template)
        }
        // Several script keys may resolve to the same physical clip.
        path = key
        owner = token
        activity(active, owner:token)
    }

    func activity(_ active: Bool, owner token: UUID) {
        guard owner == token else { return }
        if active { player.play() } else { player.pause() }
    }

    func close(owner token: UUID) {
        if owner == token { clear() }
    }

    private func clear() {
        player.pause()
        loop?.disableLooping()
        loop = nil
        player.removeAllItems()
        asset = nil
        path = nil
        owner = nil
    }

    func moment(for key: String, media: MediaPaths) -> SceneFilmMoment? {
        guard let asset, key == path, media.film(key) == asset,
              let item = player.currentItem, item.status == .readyToPlay else { return nil }
        var now = item.currentTime()
        if !now.isNumeric || now < .zero { now = .zero }
        if item.duration.isNumeric && now >= item.duration { now = .zero }
        return SceneFilmMoment(url:asset,time:now)
    }
}

@MainActor
struct InlineSceneFilm: View {
    let path: String
    let overlay: FrameSpec
    let active: Bool
    let media: MediaPaths?
    let canvas: CanvasSpec
    let clock: SceneFilmClock
    @State private var owner = UUID()
    @State private var pending: UIImage?
    @State private var shown: OverlayRequest?
    private struct OverlayRequest: Equatable {
        let frame: FrameSpec
        let roots: [URL]
        let canvas: CanvasSpec
    }

    private struct Resource: Equatable {
        let path: String
        let roots: [URL]
    }
    var body: some View {
        let resource = Resource(path:path, roots:media?.contentRoots ?? [])
        let request = OverlayRequest(frame:overlay, roots:resource.roots, canvas:canvas)
        ZStack {
            FilmSurface(player:clock.player, transparent:true)
            if shown == request, let pending {
                Image(uiImage:pending).resizable().scaledToFit()
            }
        }
        .aspectRatio(canvas.aspect,contentMode:.fit)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { clock.bind(path,media:media,owner:owner,active:active) }
        .onChange(of:resource) { _ in clock.bind(path,media:media,owner:owner,active:active) }
        .onChange(of:active) { value in clock.activity(value,owner:owner) }
        .onDisappear { clock.close(owner:owner) }
        .task(id:request) {
            guard let media, !overlay.layers.isEmpty else {
                pending = nil
                shown = nil
                return
            }
            let image = await Compositor.shared.frame(overlay,media:media,canvas:canvas)
            guard !Task.isCancelled else { return }
            pending = image
            shown = request
        }
    }
}

extension Compositor {
    /// Sample the original stream at the tap time. Composite only source
    /// layers, never the UI, system overlays, MetalFX output or performance HUD.
    func moviePNG(_ moment: SceneFilmMoment, foreground: FrameSpec, media: MediaPaths,
                  canvas: CanvasSpec, freshCapture: Bool = false) async throws -> Data {
        try Task.checkCancellation()
        guard canvas.valid, moment.url.isFileURL else { throw ArtworkError.render }
        let originals = freshCapture ? try OriginalSet(RenderPlan(foreground,canvas:canvas),
                                                       media:media,film:moment.url) : nil
        let generator = AVAssetImageGenerator(asset:AVURLAsset(url:moment.url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let result = try await generator.image(at:moment.time)
        guard result.image.width == canvas.width, result.image.height == canvas.height else {
            throw ArtworkError.render
        }
        try Task.checkCancellation()
        try originals?.check(media)
        var overlay: UIImage?
        if !foreground.layers.isEmpty {
            guard let image = frame(foreground,media:media,canvas:canvas,originals:originals) else { throw ArtworkError.render }
            overlay = image
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let renderer = UIGraphicsImageRenderer(size:canvas.size,format:format)
        let bytes = renderer.pngData { context in
            context.cgContext.interpolationQuality = .none
            UIImage(cgImage:result.image).draw(in:canvas.bounds)
            overlay?.draw(in:canvas.bounds)
        }
        try Task.checkCancellation()
        try originals?.check(media)
        return bytes
    }
}

@MainActor
private final class FilmSession: ObservableObject {
  let player = AVPlayer()
  @Published private(set) var caption = ""
  @Published private(set) var paused = false
  @Published private(set) var done = false
  private var observer: Any?
  private var state: NSKeyValueObservation?
  private var generation = UUID()

  func start(_ film: IntroFilm, url: URL, volume: Double, active: Bool) {
    guard player.currentItem == nil, url.isFileURL else { return }
    let ticket = UUID()
    generation = ticket
    done = false
    player.volume = Float(min(1,max(0,volume)))
    player.actionAtItemEnd = .pause
    let item = AVPlayerItem(url: url)
    state = item.observe(\.status,options:[.initial,.new]) { [weak self] item,_ in
      if item.status == .failed {
        Task { @MainActor in
          guard self?.generation == ticket else { return }
          self?.done = true
        }
      }
    }
    player.replaceCurrentItem(with:item)
    if let cues = film.cues, !cues.isEmpty {
      let moments = Set(cues.flatMap { [$0.start,$0.end] }).sorted().map {
        NSValue(time:CMTime(seconds:$0,preferredTimescale:600))
      }
      caption = film.caption(at:0) ?? ""
      observer = player.addBoundaryTimeObserver(forTimes:moments,queue:.main) { [weak self] in
        Task { @MainActor in
          guard let self, self.generation == ticket else { return }
          self.caption = film.caption(at:self.player.currentTime().seconds + 0.012) ?? ""
        }
      }
    }
    setActivity(active)
  }

  func toggle(active: Bool) {
    paused.toggle()
    setActivity(active)
  }

  func setActivity(_ active: Bool) {
    if active && !paused && !done { player.play() }
    else { player.pause() }
  }

  func finish() {
    generation = UUID()
    player.pause()
    if let token = observer { player.removeTimeObserver(token) }
    observer = nil
    state?.invalidate()
    state = nil
    player.replaceCurrentItem(with:nil)
  }
}

@MainActor
struct FilmPlayer: View {
  let film: IntroFilm
  let url: URL
  let close: () -> Void
  @EnvironmentObject private var shelf: Shelf
  @StateObject private var session = FilmSession()
  @State private var showTranslation = true
  @State private var controls = true
  @State private var exited = false
  private func end() {
    guard !exited else { return }
    exited = true
    session.finish()
    close()
  }
  var body: some View {
    GeometryReader { geo in
      ZStack {
        FilmSurface(player:session.player)
          .frame(width:geo.size.width,height:geo.size.height)
          .contentShape(Rectangle())
          .onTapGesture { controls.toggle() }
          .accessibilityLabel("显示或隐藏片头控制")
        if showTranslation && !session.caption.isEmpty {
          VStack {
            Spacer()
            Text(session.caption)
              .font(Antique.type(min(24,max(15,geo.size.height * 0.037))))
              .lineSpacing(3).multilineTextAlignment(.center)
              .foregroundColor(.white)
              .padding(.horizontal,14).padding(.vertical,8)
              .background(Color.black.opacity(0.82))
              .overlay(alignment:.top) { Antique.gilt.frame(height:1) }
              .frame(maxWidth:geo.size.width*0.94)
              .padding(.bottom, max(12,geo.size.height * 0.045))
              .accessibilityIdentifier("film-caption")
          }.allowsHitTesting(false)
        }
        if controls || session.paused {
          VStack {
            HStack(spacing:3) {
              Button(session.paused ? "播放" : "暂停") {
                session.toggle(active: shelf.foreground)
              }.accessibilityIdentifier("film-pause")
              if film.cues?.isEmpty == false {
                Button(showTranslation ? "隐字" : "显字") { showTranslation.toggle() }
                  .accessibilityIdentifier("film-captions")
              }
              Spacer()
              Button("跳过  〉",action:end)
                .accessibilityIdentifier("film-skip")
            }
            .buttonStyle(FilmControl())
            .padding(.horizontal,10).padding(.top,4)
            Spacer()
          }
        }
      }
      .background(Color.black)
    }
    .onAppear {
      shelf.filmPresentation(true)
      session.start(film,url:url,volume:shelf.prefs.musicVolume,active:shelf.foreground)
    }
    .onDisappear {
      session.finish()
      shelf.filmPresentation(false)
    }
    .onChange(of:shelf.foreground) { session.setActivity($0) }
    .onChange(of:session.done) { if $0 { end() } }
    .onReceive(NotificationCenter.default.publisher(for:.AVPlayerItemDidPlayToEndTime)) { signal in
      if let item = signal.object as? AVPlayerItem, session.player.currentItem === item { end() }
    }
    .onReceive(NotificationCenter.default.publisher(for:.AVPlayerItemFailedToPlayToEndTime)) { signal in
      if let item = signal.object as? AVPlayerItem, session.player.currentItem === item { end() }
    }
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape) { end() }
  }
}

private struct FilmControl: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(Antique.type(16))
      .foregroundColor(configuration.isPressed ? .white : Antique.ivory)
      .padding(.horizontal,13).frame(minWidth:65,minHeight:44)
      .background(Color.black.opacity(configuration.isPressed ? 0.9 : 0.68))
      .overlay(alignment:.bottom) { Antique.gilt.opacity(0.7).frame(height:1) }
      .contentShape(Rectangle())
  }
}
