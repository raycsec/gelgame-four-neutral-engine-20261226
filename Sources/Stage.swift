import SwiftUI
import UIKit
import ImageIO

enum StagePicture {
    case metal(MetalPicture)
    case raster(UIImage)
    case transitionColor(Int)
}

/// Straight sRGBA, checked against the original control layers at build time.
/// Transparent planes retain their source RGB but require no texture or draw.
enum ReaderLayerPalette {
    // reader_effects.py checks every source pixel before accepting these constants.
    static let ruleBlack: UInt32 = 0x000000FF
    static let ruleWhite: UInt32 = 0xFFFFFFFF
    static let ruleClear: UInt32 = 0x448EFF00
    static let messageFrame: UInt32 = 0x448EFF00

    static func authored(_ rgb: Int) -> UInt32 {
        switch rgb {
        case 0: return ruleBlack
        case 0xffffff: return ruleWhite
        default: return (UInt32(truncatingIfNeeded: rgb) << 8) | 0xff
        }
    }

    static func color(_ rgba: UInt32, opacity: Double = 1) -> Color {
        Color(.sRGB, red: Double(rgba >> 24) / 255,
              green: Double((rgba >> 16) & 255) / 255,
              blue: Double((rgba >> 8) & 255) / 255,
              opacity: opacity * (Double(rgba & 255) / 255))
    }

    @ViewBuilder static func plane(_ rgba: UInt32) -> some View {
        if (rgba & 255) != 0 {
            color(rgba).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

#if canImport(Darwin)
import Darwin
#endif

/// Image decoding, blending and PNG encoding run away from the main actor. All render
/// paths consume the same source-space plan, including the choices affecting this frame.
actor Compositor {
    static let shared = Compositor()
    static let thumbnails = Compositor(memoryMB: 16)
    static let picker = Compositor(memoryMB: 8)
    static let gallery = Compositor(memoryMB: 24)
    static let export = Compositor(memoryMB: 8)
    private let bitmaps = NSCache<NSURL, UIImage>()
    private let gpu = PlaneStore()
    private struct CacheKey: Equatable {
        let plan: RenderPlan
        let roots: [URL]
        let scaleTo: CanvasSpec?
        let colorMode: SpatialColor
    }
    private var previous: (CacheKey, MetalPicture)?
    private var generation: UInt64 = 0

    /// One call owns a revision list, never a second copy of every layer.
    /// Checking the selected roots again also detects an edited override that
    /// appeared while a lower-priority source was being decoded.
    struct OriginalSet: Sendable {
        struct Revision: Equatable, Sendable {
            let url: URL
            let length: Int
            let inode: UInt64
            #if canImport(Darwin)
            let device: Int64
            let changeSeconds, changeNanos: Int64
            let writeSeconds, writeNanos: Int64
            #else
            let modified: Date
            #endif

            init?(_ url:URL) {
                guard url.isFileURL, !Task.isCancelled else { return nil }
                self.url = url
                #if canImport(Darwin)
                var info = stat()
                let valid = url.withUnsafeFileSystemRepresentation { path in
                    guard let path else { return false }
                    return lstat(path, &info) == 0
                }
                guard valid, UInt32(info.st_mode) & UInt32(S_IFMT) == UInt32(S_IFREG), info.st_size > 0,
                      let count = Int(exactly:info.st_size) else { return nil }
                length = count
                inode = UInt64(info.st_ino)
                device = Int64(info.st_dev)
                changeSeconds = Int64(info.st_ctimespec.tv_sec)
                changeNanos = Int64(info.st_ctimespec.tv_nsec)
                writeSeconds = Int64(info.st_mtimespec.tv_sec)
                writeNanos = Int64(info.st_mtimespec.tv_nsec)
                #else
                guard let attrs = try? FileManager.default.attributesOfItem(atPath:url.path),
                      attrs[.type] as? FileAttributeType == .typeRegular,
                      let size = attrs[.size] as? NSNumber, size.intValue > 0,
                      let file = attrs[.systemFileNumber] as? NSNumber,
                      let date = attrs[.modificationDate] as? Date else { return nil }
                length = size.intValue
                inode = file.uint64Value
                modified = date
                #endif
            }

            var current: Bool { Self(url) == self }

            /// This is the same per-file bound as the installer. An in-place
            /// write after validation must not mutate the bytes sent to Photos.
            func copyBytes() -> Data? {
                guard length <= 512 * 1024 * 1024, current,
                      let file = try? FileHandle(forReadingFrom:url) else { return nil }
                defer { try? file.close() }
                #if canImport(Darwin)
                var info = stat()
                guard fstat(file.fileDescriptor, &info) == 0,
                      UInt64(info.st_ino) == inode, Int64(info.st_dev) == device else { return nil }
                #endif
                var result = Data()
                result.reserveCapacity(length)
                while result.count < length {
                    guard !Task.isCancelled,
                          let part = try? file.read(upToCount:min(1 << 20,length-result.count)),
                          !part.isEmpty else { return nil }
                    result.append(part)
                }
                return current && result.count == length ? result : nil
            }
        }

        let layers: [String:Revision]
        private let film: Revision?

        init(_ plan:RenderPlan, media:MediaPaths, film:URL? = nil) throws {
            var table = [String:Revision]()
            for item in plan.items where table[item.path] == nil {
                try Task.checkCancellation()
                guard let url = media.graphic(item.path), let stamp = Revision(url) else { throw ArtworkError.render }
                table[item.path] = stamp
            }
            layers = table
            if let film {
                guard let stamp = Revision(film) else { throw ArtworkError.render }
                self.film = stamp
            } else { self.film = nil }
            try check(media)
        }

        func check(_ media: MediaPaths) throws {
            try Task.checkCancellation()
            guard film?.current != false else { throw ArtworkError.render }
            for (path, stamp) in layers {
                try Task.checkCancellation()
                guard media.graphic(path) == stamp.url, stamp.current else { throw ArtworkError.render }
            }
        }
    }

    init(memoryMB: Int = 40) {
        bitmaps.totalCostLimit = memoryMB * 1024 * 1024
        bitmaps.countLimit = 40
    }

    static func flushAll() async {
        await shared.flush()
        await thumbnails.flush()
        await picker.flush()
        await gallery.flush()
        await export.flush()
    }

    func flush() {
        generation &+= 1
        previous = nil
        bitmaps.removeAllObjects()
        gpu.clear()
    }

    /// Decode at the authored canvas size. The source is straight RGBA in
    /// top-down order. CoreGraphics converts alpha only at compositing time.
    /// A missing or malformed source never produces a cached partial frame.
    static func originalLayer(_ url: URL) -> CGImage? {
        guard !Task.isCancelled, let source = try? PacGraphicSource(url:url) else { return nil }
        return originalLayer(source)
    }

    private static func originalLayer(_ source: PacGraphicSource) -> CGImage? {
        let slice = PacGraphicSlice(offset:0, length:source.length)
        guard let bitmap = try? source.decode(slice, order:.rgba, storage:.canvas),
              !Task.isCancelled, CanvasSpec(width:bitmap.width,height:bitmap.height).valid,
              let provider = CGDataProvider(data:bitmap.bytes as CFData),
              let space = CGColorSpace(name:CGColorSpace.sRGB) else { return nil }
        let attributes = CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue))
        return CGImage(width:bitmap.width, height:bitmap.height, bitsPerComponent:8, bitsPerPixel:32,
                       bytesPerRow:bitmap.bytesPerRow, space:space, bitmapInfo:attributes,
                       provider:provider, decode:nil, shouldInterpolate:false, intent:.defaultIntent)
    }

    private func read(_ url: URL) -> CGImage? {
        if let hit = bitmaps.object(forKey: url as NSURL) { return hit.cgImage }
        if url.pathExtension.lowercased() == "grd" {
            guard let image = Self.originalLayer(url) else { return nil }
            remember(image, at:url)
            return image
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int,
              let h = properties[kCGImagePropertyPixelHeight] as? Int,
              CanvasSpec(width: w, height: h).valid else { return nil }
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let native = CGImageSourceCreateImageAtIndex(source, 0, options) else { return nil }
        remember(native, at:url)
        return native
    }

    private func remember(_ image:CGImage, at url:URL) {
        let cost = image.bytesPerRow * image.height
        guard !Task.isCancelled, cost <= bitmaps.totalCostLimit else { return }
        bitmaps.setObject(UIImage(cgImage:image),forKey:url as NSURL,cost:cost)
    }

    func display(_ plan: RenderPlan, media: MediaPaths, useMetal: Bool,
                 scaleTo: CanvasSpec? = nil, colorMode: SpatialColor = .perceptual) async -> StagePicture? {
        guard !plan.items.isEmpty, plan.canvas.valid, !Task.isCancelled else { return nil }
        if useMetal {
            let output = PresentationSize.canScale(from: plan.canvas, to: scaleTo) ? scaleTo : nil
            let key = CacheKey(plan:plan, roots:media.contentRoots, scaleTo:output,
                               colorMode:output == nil ? .perceptual : colorMode)
            generation &+= 1
            let request = generation
            if let old = previous, old.0 == key { return .metal(old.1) }
            if let picture = gpu.prepare(plan, media: media, read: read) {
                guard !Task.isCancelled else { return nil }
                let ready = await withCheckedContinuation { continuation in
                    gpu.bake(picture, canvas: plan.canvas, output: output, mode:key.colorMode) {
                        continuation.resume(returning: $0)
                    }
                }
                guard !Task.isCancelled else { return nil }
                if generation == request { previous = (key, ready) }
                return .metal(ready)
            }
        }
        if let bitmap = raster(plan, media: media, thumbnail: false) { return .raster(bitmap) }
        return nil
    }

    func preload(_ plan: RenderPlan, media: MediaPaths) async {
        guard plan.canvas.valid, plan.items.count <= 12 else { return }
        // Yield between textures so foreground work can preempt speculative decoding.
        for item in plan.items {
            guard !Task.isCancelled else { return }
            let fragment = RenderPlan(FrameSpec(background:item.path), canvas:plan.canvas)
            _ = gpu.prepare(fragment, media:media, read:read)
            await Task.yield()
        }
    }

    /// Decode author-supplied small thumbnails directly, without building a full canvas.
    func pickerArt(_ path: String, media: MediaPaths) -> UIImage? {
        guard !Task.isCancelled, let file = media.graphic(path) else { return nil }
        if let cached = bitmaps.object(forKey:file as NSURL) { return cached }
        if file.pathExtension.lowercased() == "grd" {
            guard let cg = Self.originalLayer(file), !Task.isCancelled else { return nil }
            let original = UIImage(cgImage:cg)
            let small = original.preparingThumbnail(of:CGSize(width:384, height:384)) ?? original
            guard !Task.isCancelled else { return nil }
            if let decoded = small.cgImage {
                bitmaps.setObject(small, forKey:file as NSURL, cost:decoded.bytesPerRow * decoded.height)
            }
            return small
        }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 384
              ] as CFDictionary), !Task.isCancelled else { return nil }
        let result = UIImage(cgImage:image)
        bitmaps.setObject(result, forKey:file as NSURL, cost:image.bytesPerRow * image.height)
        return result
    }

    func frame(_ specification: FrameSpec, media: MediaPaths, canvas: CanvasSpec = .standard,
               thumbnail: Bool = false, nativeThumbnails: Bool = false,
               originals: OriginalSet? = nil) -> UIImage? {
        guard !Task.isCancelled, canvas.valid else { return nil }
        let plan = RenderPlan(specification, canvas:canvas)
        guard thumbnail && nativeThumbnails else {
            return raster(plan,media:media,thumbnail:thumbnail,originals:originals)
        }
        // This synchronous pass is serialized by the thumbnail actor. One
        // native surface (<= 16,777,216 standard-range pixels) is temporary.
        // No full-size composite is retained after the 320 by 180 result.
        return autoreleasepool { () -> UIImage? in
            guard let full = raster(plan,media:media,thumbnail:false,originals:originals),
                  !Task.isCancelled else { return nil }
            let target = Self.thumbnailSize(canvas)
            guard target != canvas.size else { return full }
            let result = Self.surface(target).image { context in
                context.cgContext.interpolationQuality = .high
                full.draw(in:CGRect(origin:.zero,size:target))
            }
            return Task.isCancelled ? nil : result
        }
    }

    static func thumbnailSize(_ canvas: CanvasSpec) -> CGSize {
        let size = canvas.size
        let scale: CGFloat = min(1,min(320/size.width,180/size.height))
        return CGSize(width:max(1,(size.width*scale).rounded()),height:max(1,(size.height*scale).rounded()))
    }

    private func raster(_ plan: RenderPlan, media: MediaPaths, thumbnail: Bool,
                        originals: OriginalSet? = nil) -> UIImage? {
        guard !plan.items.isEmpty, plan.canvas.valid, !Task.isCancelled else { return nil }
        let native = plan.canvas.size
        let output = thumbnail ? Self.thumbnailSize(plan.canvas) : native
        var complete = true
        let bitmap = Self.surface(output).image { surface in
            surface.cgContext.scaleBy(x: output.width / native.width, y: output.height / native.height)
            func shade() {
                surface.cgContext.setFillColor(UIColor.black.withAlphaComponent(CGFloat(plan.shadeOpacity)/255).cgColor)
                surface.cgContext.fill(plan.canvas.bounds)
            }
            for (number, item) in plan.items.enumerated() {
                if number == plan.shadeBefore { shade() }
                let drawn = autoreleasepool { () -> Bool in
                    guard !Task.isCancelled, let url = media.graphic(item.path) else { return false }
                    let decoded: CGImage?
                    if let originals {
                        guard let stamp = originals.layers[item.path], stamp.url == url,
                              stamp.current else { return false }
                        if url.pathExtension.lowercased() == "grd" {
                            guard UInt64(stamp.length) <= PacGraphicLimits().maxPackedBytes + 32,
                                  let data = stamp.copyBytes() else { return false }
                            decoded = Self.originalLayer(PacGraphicSource(data:data))
                        } else {
                            guard let data = stamp.copyBytes() else { return false }
                            decoded = Self.decodeBytes(data)
                        }
                        guard stamp.current else { return false }
                    } else {
                        decoded = read(url)
                    }
                    guard !Task.isCancelled, let image = decoded else { return false }
                    let size = CGSize(width:image.width,height:image.height)
                    let rect = item.destination(size,on:plan.canvas)
                    guard rect.intersects(plan.canvas.bounds) else { return true }
                    surface.cgContext.interpolationQuality = (!thumbnail && size == rect.size) ? .none : .high
                    UIImage(cgImage:image).draw(in:rect)
                    return true
                }
                guard drawn else { complete = false; return }
            }
            if plan.shadeBefore == plan.items.count { shade() }
        }
        return complete && !Task.isCancelled ? bitmap : nil
    }

    private static func surface(_ size: CGSize) -> UIGraphicsImageRenderer {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size:size,format:format)
    }

    /// Use the bytes just read, without touching the display or export caches.
    private static func decodeBytes(_ data:Data) -> CGImage? {
        guard !Task.isCancelled, let source = CGImageSourceCreateWithData(data as CFData,nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              CanvasSpec(width:width,height:height).valid,
              let image = CGImageSourceCreateImageAtIndex(source,0,[kCGImageSourceShouldCacheImmediately:true] as CFDictionary),
              CGImageSourceGetStatusAtIndex(source,0) == .statusComplete,
              image.width == width, image.height == height, !Task.isCancelled else { return nil }
        return image
    }

    func png(_ plan: RenderPlan, media: MediaPaths, freshCapture: Bool = false) throws -> Data {
        try Task.checkCancellation()
        guard !plan.items.isEmpty, plan.canvas.valid else { throw ArtworkError.empty }
        let originals = freshCapture ? try OriginalSet(plan,media:media) : nil
        // The exact-size path verifies the very bytes returned to Photos.
        // Neither a cached size nor a second opening can validate another PNG.
        if plan.shadeBefore == nil, plan.items.count == 1, let only = plan.items.first, only.layer == nil,
           let url = media.graphic(only.path), url.pathExtension.lowercased() == "png" {
            guard let stamp = originals?.layers[only.path] ?? OriginalSet.Revision(url),
                  stamp.url == url else { throw ArtworkError.render }
            let bytes = freshCapture ? stamp.copyBytes() : try? Data(contentsOf:url,options:.mappedIfSafe)
            guard let data = bytes, let image = Self.decodeBytes(data),
                  stamp.current, media.graphic(only.path) == stamp.url else { throw ArtworkError.render }
            if image.width == plan.canvas.width, image.height == plan.canvas.height,
               data.starts(with:[137,80,78,71,13,10,26,10]) {
                try Task.checkCancellation()
                return data
            }
        }
        guard let bitmap = raster(plan, media:media, thumbnail:false, originals:originals),
              bitmap.cgImage?.width == plan.canvas.width,
              bitmap.cgImage?.height == plan.canvas.height,
              let data = bitmap.pngData() else { throw ArtworkError.render }
        try Task.checkCancellation()
        try originals?.check(media)
        return data
    }
}

/// Apply authored motion only to the fitted scene. Captions and controls
/// stay outside this pass, and it never alters the exported render plan.
@MainActor
private struct AuthoredMotion: ViewModifier {
    let entrance: Shelf.Entrance?
    let scale: CGFloat
    let rate: Int
    func body(content: Content) -> some View {
        TimelineView(.animation(minimumInterval:1.0/Double(rate),
                                paused:entrance?.sequence.hasOverlay != true)) { _ in
            let sample = entrance?.sample() ?? StageSequence.Sample()
            let rgb = sample.rgb
            content
                .offset(x:CGFloat(sample.dx) * scale,y:CGFloat(sample.dy) * scale)
                .overlay {
                    if sample.opacity > 0 {
                        ReaderLayerPalette.color(ReaderLayerPalette.authored(rgb), opacity:sample.opacity)
                            .allowsHitTesting(false)
                    }
                }
        }
    }
}

/// A dialogue may be drawn on top of a full-size scene. Give assistive
/// technology only the unobstructed frame, leaving texture and gestures intact.
private struct SceneReadingShape: Shape {
    let exposed:CGRect?
    func path(in rect:CGRect) -> Path {
        guard let exposed else { return Path(rect) }
        let region=exposed.offsetBy(dx:rect.minX,dy:rect.minY).intersection(rect)
        return region.isEmpty ? Path() : Path(region)
    }
}

private struct SceneReadingFocus: ViewModifier {
    let area:CGRect?
    @ViewBuilder func body(content:Content) -> some View {
        if #available(iOS 17.0, *) {
            content.contentShape(.accessibility, SceneReadingShape(exposed:area))
        } else {
            content
        }
    }
}

/// The original full-size and inset views can use different filters.
/// The fallback is sticky for the life of a failed drawable. A user preference
/// can be switched back without resetting that safety net.
struct PicturePresentation: Equatable, Sendable {
    let filter: DisplayFilter
    let software: Bool
    let useMetalFX: Bool
    let prefetch: Bool

    init(_ options: RendererOptions, fullscreen: Bool, failed: Bool) {
        filter = options.displayFilter(fullscreen: fullscreen)
        software = failed || options.software
        useMetalFX = !software && filter == .auto && options.metalFX
        prefetch = !software && options.prefetch
    }
}

@MainActor
struct PictureStage: View {
    var swipeRegion: SwipeRegion? = nil
    var readingArea: CGRect? = nil
    var stageScale: CGFloat = 1
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var scale
    @State private var frame: StagePicture?
    @State private var softwareOnly = false
    @State private var transitionKey = UUID()
    @State private var zoom: CGFloat = 1
    @State private var shift = CGSize.zero
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag: CGSize = .zero
    @State private var holding = false
    @GestureState private var pressActive = false
    @State private var blockInputUntil = 0.0
    @State private var glow = 0.0
    @State private var shiftX: CGFloat = 0
    @State private var lastGlow = Date.distantPast

    private struct DrawingRequest: Hashable {
        let specification: FrameSpec
        let software: Bool
        let canvas: CanvasSpec
        let scaleTo: CanvasSpec?
        let colorMode: SpatialColor
        let roots: [URL]
    }

    private struct PreloadRequest: Hashable {
        let page: UUID
        let allowed: Bool
    }

    private var presentation: PicturePresentation {
        PicturePresentation(shelf.renderer, fullscreen:shelf.prefs.fullscreen, failed:softwareOnly)
    }

    private var canPreload: Bool {
        shelf.foreground && presentation.prefetch && !shelf.constrained && shelf.pace != .skip &&
            shelf.canRead
    }

    private var specification: FrameSpec {
        if let clip=shelf.authoredInsert, clip.phase?.hold == .ramp { return clip.base }
        return shelf.activeFrame
    }

    private var ramp: Double {
        guard let phase=shelf.authoredInsert?.phase, phase.hold == .ramp else { return 0 }
        return Double(phase.shade)/255
    }

    var body: some View {
        GeometryReader { geo in
            let target = PresentationSize.resolve(shelf.canvas, inside: geo.size, scale: scale,
                                                  limit: shelf.renderer.resolution)
            let display = presentation
            let request = DrawingRequest(specification: specification, software: display.software,
                                         canvas: shelf.canvas, scaleTo: display.useMetalFX ? target : nil,
                                         colorMode:shelf.renderer.spatialColor, roots: shelf.paths?.contentRoots ?? [])
            ZStack {
                if shelf.classic != nil {
                    ReaderLayerPalette.color(ReaderLayerPalette.ruleBlack)
                } else if frame != nil { Steel.ink } else { NightSky(centerMoon: true) }
                Group {
                    switch frame {
                    case .metal(let picture) where !display.software:
                        MetalStage(picture: picture, output: target, options: shelf.renderer,
                                   active: shelf.foreground, reading: shelf.panel == nil && !shelf.stopped,
                                   constrained: shelf.constrained, diagnostics: !shelf.hidden && shelf.panel == nil,
                                   page: shelf.page, subpage: shelf.subpage, speechWindow:shelf.speechWindow,
                                   counterArea:CounterPlacement.localArea(readingArea,size:geo.size,scale:stageScale),
                                   filter:display.filter) {
                            softwareOnly = true
                        }
                            .aspectRatio(shelf.canvas.aspect, contentMode: .fit)
                            .frame(width: geo.size.width, height: geo.size.height)
                    case .transitionColor(let rgb):
                        ReaderLayerPalette.color(ReaderLayerPalette.authored(rgb))
                            .aspectRatio(shelf.canvas.aspect, contentMode:.fit)
                            .frame(width:geo.size.width,height:geo.size.height)
                    case .raster(let image):
                        Image(uiImage: image).resizable()
                            .interpolation(display.filter == .nearest ? .none : (display.filter == .linear ? .low : .high))
                            .scaledToFit()
                            .frame(width: geo.size.width, height: geo.size.height)
                    case .metal, nil:
                        ReaderLayerPalette.plane(ReaderLayerPalette.ruleClear)
                    }
                }
                .id(transitionKey).transition(.opacity)
                if let path = shelf.sceneFilm {
                    InlineSceneFilm(path:path,overlay:shelf.sceneFilmOverlay,
                                    active:shelf.foreground && shelf.panel == nil && shelf.sceneFilmVisible,
                                    media:shelf.paths, canvas:shelf.canvas, clock:shelf.sceneFilmClock)
                        .opacity(shelf.sceneFilmVisible ? 1 : 0)
                }
                if ramp>0 {
                    ReaderLayerPalette.color(ReaderLayerPalette.ruleBlack,opacity:ramp)
                        .aspectRatio(shelf.canvas.aspect,contentMode:.fit)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .scaleEffect((zoom * pinch).clamped(to: 1 ... 4))
            .offset(x: shift.width + drag.width + shiftX, y: shift.height + drag.height)
            .modifier(AuthoredMotion(entrance:reduceMotion || !shelf.foreground || shelf.panel != nil ? nil : shelf.entrance,
                                     scale:min(geo.size.width/CGFloat(shelf.canvas.width),
                                               geo.size.height/CGFloat(shelf.canvas.height)),
                                     rate:max(60,shelf.renderer.pace.target(limit:120,constrained:shelf.constrained))))
            .overlay(Steel.ivory.opacity(glow).allowsHitTesting(false))
            // Fit only the picture. A smaller picture keeps the same gesture
            // and accessibility surface, even on a 44-point reading strip.
            .clipped()
            .scaleEffect(stageScale)
            .contentShape(Rectangle())
            .clipped()
            .gesture(press)
            .simultaneousGesture(slide(geo.size))
            .simultaneousGesture(magnify(geo.size))
            .simultaneousGesture(taps)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(shelf.hidden ? "显示对话框" : "继续阅读")
            .accessibilityIdentifier("scene-surface")
            .modifier(SceneReadingFocus(area:readingArea))
            .accessibilityValue(Text(shelf.exportCheck))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { shelf.advance() }
            .task(id: request) { await show(request) }
        }
        .clipped()
        .onChange(of: shelf.hidden) { if !$0 { resetTransform() } }
        // SwiftUI can cancel a gesture without invoking onEnded. Release
        // only the fast-forward started by this finger, never menu playback.
        .onChange(of: pressActive) { if !$0 { finishHold() } }
        .onChange(of: shelf.foreground) { if !$0 { finishHold(cancelled:true) } }
        .onChange(of: shelf.panel) { if $0 != nil { finishHold(cancelled:true) } }
        .onDisappear { finishHold(cancelled:true) }
        .task(id: shelf.page) { await applyEffect() }
        .task(id: PreloadRequest(page: shelf.page, allowed: canPreload), priority: .utility) {
            guard canPreload else { return }
            do { try await Task.sleep(nanoseconds: 130_000_000) } catch { return }
            guard !Task.isCancelled, canPreload, let paths = shelf.paths,
                  let preview = shelf.engine?.upcomingFrame() else { return }
            await Compositor.shared.preload(RenderPlan(preview, canvas:shelf.canvas), media:paths)
        }
    }

    private func show(_ request: DrawingRequest) async {
        guard let paths = shelf.paths else { return }
        let plan = RenderPlan(request.specification, canvas: request.canvas)
        let rendered: StagePicture?
        if let rgb = request.specification.screenColor {
            rendered = .transitionColor(rgb)
        } else if plan.items.isEmpty {
            rendered = nil
        } else {
            rendered = await Compositor.shared.display(plan, media:paths, useMetal: !request.software,
                                                        scaleTo:request.scaleTo, colorMode:request.colorMode)
        }
        guard !Task.isCancelled else { return }
        let insert=shelf.authoredInsert
        let animate = shelf.fadesEnabled && !reduceMotion && !shelf.prefs.reducedMotion &&
            (insert != nil || shelf.pace != .skip)
        // Waiting frames and register-driven scenes can carry their fade
        // on the active entrance without copying it onto the caption.
        let usesScript = shelf.entrance != nil || shelf.line?.transitions != nil
        let cross = insert?.remainingFade(at:ProcessInfo.processInfo.systemUptime)
            ?? (usesScript ? (shelf.entrance?.remainingFade ?? 0) : (shelf.line?.effect == "fade" ? 340 : 0))
        let duration = cross > 0 ? Double(cross)/1000 : (usesScript || insert != nil ? 0 : 0.12)
        let curve:Animation = insert == nil ? .easeOut(duration:duration) : .linear(duration:duration)
        withAnimation(animate && duration>0 ? curve : nil) {
            frame = rendered
            if animate && cross > 0 { transitionKey = UUID() }
        }
    }

    private func applyEffect() async {
        glow = 0
        shiftX = 0
        guard shelf.line?.transitions == nil, shelf.prefs.graphicEffect, !reduceMotion, !shelf.prefs.reducedMotion,
              shelf.pace != .skip, !shelf.hidden else { return }
        if shelf.line?.effect == "flash", Date().timeIntervalSince(lastGlow) > 1.25 {
            // A single soft pulse, with a cooldown even when the player taps quickly.
            lastGlow = Date()
            withAnimation(.easeIn(duration: 0.13)) { glow = 0.19 }
            do { try await Task.sleep(nanoseconds: 130_000_000) } catch { return }
            withAnimation(.easeOut(duration: 0.33)) { glow = 0 }
        } else if shelf.line?.effect == "quake" {
            for x: CGFloat in [5, -4, 2, 0] {
                withAnimation(.easeInOut(duration: 0.065)) { shiftX = x }
                do { try await Task.sleep(nanoseconds: 65_000_000) } catch { return }
            }
        }
    }

    private var acceptsTurn: Bool {
        !holding && pinch == 1 && ProcessInfo.processInfo.systemUptime >= blockInputUntil
    }

    private func finishHold(cancelled: Bool = false) {
        guard holding else { return }
        holding=false
        // A simultaneous drag may finish after the long press in this event.
        blockInputUntil=cancelled ? 0 : ProcessInfo.processInfo.systemUptime + 0.08
        if cancelled || !shelf.foreground || shelf.panel != nil {
            if shelf.pace == .skip { shelf.stopPace() }
        } else {
            shelf.endSkip()
        }
    }

    private var taps: some Gesture {
        let single = TapGesture().onEnded { _ in
            if acceptsTurn { shelf.advance() }
        }
        if shelf.prefs.doubleTapAuto && !shelf.hidden {
            return AnyGesture(TapGesture(count: 2).exclusively(before: single)
                .onEnded { value in
                    if case .first = value, acceptsTurn { shelf.toggleAutomatic() }
                }.map { _ in () })
        }
        return AnyGesture(single.map { _ in () })
    }

    private var press: some Gesture {
        LongPressGesture(minimumDuration: 0.46, maximumDistance: 12)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .updating($pressActive) { value, active, _ in
                if case .second(true, _) = value { active=true }
            }
            .onChanged { change in
                guard shelf.prefs.holdSkip, !shelf.hidden, shelf.foreground,
                      shelf.panel == nil, shelf.pace != .skip else { return }
                if case .second(true, let touch?) = change, !holding,
                   swipeRegion?.accepts(touch.startLocation) != false {
                    holding = true
                    shelf.beginSkip(source:.longPress)
                }
            }
            .onEnded { value in
                if shelf.hidden, !holding, zoom == 1, pinch == 1,
                   case .second(true, let touch?) = value,
                   swipeRegion?.accepts(touch.startLocation) != false,
                   abs(touch.translation.width) < 12, abs(touch.translation.height) < 12 {
                    shelf.exportOriginal()
                }
                finishHold()
            }
    }

    private func slide(_ size: CGSize) -> some Gesture {
        let region = swipeRegion ?? SwipeRegion(CGRect(origin:.zero,size:size),in:size)
        return DragGesture(minimumDistance: 18)
            .updating($drag) { value, state, _ in
                if shelf.hidden && zoom > 1 && region.accepts(value.startLocation) { state = value.translation }
            }
            .onEnded { value in
                guard region.accepts(value.startLocation) else { return }
                if shelf.hidden && zoom > 1 {
                    let combined = CGSize(width: shift.width + value.translation.width,
                                          height: shift.height + value.translation.height)
                    shift = bounded(combined, size: size, scale: zoom)
                } else if shelf.prefs.swipes && acceptsTurn && !shelf.hidden {
                    let difference = value.translation
                    if abs(difference.width) >= 40 && abs(difference.width) > abs(difference.height) * 1.35 {
                        if difference.width < 0 { shelf.advance() } else { shelf.previousPage() }
                    } else if abs(difference.height) > 45 && abs(difference.height) > abs(difference.width) * 1.35 {
                        shelf.browseText(difference.height < 0 ? 1 : -1)
                    }
                }
            }
    }

    private func magnify(_ size: CGSize) -> some Gesture {
        MagnificationGesture()
            .updating($pinch) { value, state, _ in if shelf.hidden { state = value } }
            .onEnded { value in
                guard shelf.hidden else { return }
                zoom = (zoom * value).clamped(to: 1 ... 4)
                shift = bounded(shift, size: size, scale: zoom)
            }
    }

    private func bounded(_ position: CGSize, size: CGSize, scale: CGFloat) -> CGSize {
        let x = size.width * (scale - 1) / 2
        let y = size.height * (scale - 1) / 2
        return CGSize(width: position.width.clamped(to: -x ... x), height: position.height.clamped(to: -y ... y))
    }

    private func resetTransform() {
        zoom = 1
        shift = .zero
    }
}
