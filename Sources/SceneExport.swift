import Foundation
import Photos
import UniformTypeIdentifiers

enum ArtworkError: LocalizedError {
    case empty, render, denied
    var errorDescription: String? {
        switch self {
        case .empty: return "当前没有可保存的场景图。"
        case .render: return "场景图层没有完整载入，未保存图片。"
        case .denied: return "请在系统设置中允许本应用仅添加照片，再点「存图」。"
        }
    }
}

/// Only a deliberate save or long press reaches Photos. Never enumerate the photo library.
enum AlbumWriter {
    static func add(_ png: Data) async throws {
        var status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        }
        guard status == .authorized || status == .limited else { throw ArtworkError.denied }
        try await PHPhotoLibrary.shared().performChanges {
            let asset = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.uniformTypeIdentifier = UTType.png.identifier
            options.originalFilename = "Scene-\(UUID().uuidString).png"
            asset.addResource(with: .photo, data: png, options: options)
        }
    }
}

extension Shelf {
    func exportOriginal(_ gallery: FrameSpec? = nil, sourceCanvas: CanvasSpec? = nil) {
        guard !exporting, let paths else { return }
        // Capture before stopping skip: changing pace can expose a different
        // layer or resume the next insert. A gallery never borrows a story movie.
        let scene = gallery ?? activeFrame
        let motion = gallery == nil && sceneFilmVisible ? sceneFilm : nil
        let moment = motion.flatMap { sceneFilmClock.moment(for:$0, media:paths) }
        let overlay = moment == nil ? nil : sceneFilmOverlay
        let plan = RenderPlan(scene, canvas: sourceCanvas ?? canvas)
        let options = renderer
        stopPace()
        if motion != nil && moment == nil {
            showNote("动画正在载入，请稍后再保存。")
            return
        }
        guard moment != nil || !plan.items.isEmpty else { showNote(ArtworkError.empty.localizedDescription); return }
        exporting = true
        Task {
            defer { exporting = false }
            do {
                let data: Data
                if let moment, let overlay {
                    if options.freshCapture {
                        data = try await Compositor.export.moviePNG(moment,foreground:overlay,media:paths,
                                                                    canvas:plan.canvas,freshCapture:true)
                    } else {
                        data = try await Compositor.export.moviePNG(moment,foreground:overlay,media:paths,canvas:plan.canvas)
                    }
                } else if options.freshCapture {
                    data = try await Compositor.export.png(plan,media:paths,freshCapture:true)
                } else {
                    data = try await Compositor.export.png(plan, media: paths)
                }
                try Task.checkCancellation()
                try await AlbumWriter.add(data)
                #if targetEnvironment(simulator)
                if ProcessInfo.processInfo.arguments.contains("-PhotoProof") {
                    let reference = paths.packaged.appendingPathComponent("reference.png")
                    guard try InterfaceDemo.samePixels(data,reference:reference) else { throw ArtworkError.render }
                    lastExportCheck = hidden ? "clean-hidden" : "clean-visible"
                }
                #endif
                haptic()
                showNote("已存入相册 · \(plan.canvas.width) × \(plan.canvas.height) PNG")
            } catch { showNote(error.localizedDescription) }
        }
    }
}
