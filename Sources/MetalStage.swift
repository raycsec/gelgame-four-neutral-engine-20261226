import SwiftUI
import MetalKit
import Darwin
#if canImport(MetalFX)
import MetalFX
#endif

/// A process footprint is billed to this task, including compressed pages.
/// Metal allocations overlap it on unified memory. Never add the two numbers.
private enum ProcessUsage {
    static func footprint() -> UInt64? {
        var info = task_vm_info_data_t()
        let capacity = MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<integer_t>.stride
        var count = mach_msg_type_number_t(capacity)
        let result = withUnsafeMutablePointer(to:&info) { pointer in
            pointer.withMemoryRebound(to:integer_t.self,capacity:capacity) {
                task_info(mach_task_self_,task_flavor_t(TASK_VM_INFO),$0,&count)
            }
        }
        guard result == KERN_SUCCESS, info.phys_footprint > 0 else { return nil }
        return UInt64(info.phys_footprint)
    }
}

/// Immutable after construction. Resources stay alive through the command buffer.
/// Source textures are premultiplied RGBA8, drawn back-to-front in a single render pass.
final class MetalPipeline: @unchecked Sendable {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let edr: MTLRenderPipelineState?
    private let linearSampler: MTLSamplerState
    private let nearestSampler: MTLSamplerState
    var supportsEDR: Bool { edr != nil }

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: "canvasQuad"),
              let fragment = library.makeFunction(name: "canvasInk") else { return nil }
        // One binding per render pass, shared by standard and EDR pipelines.
        let sampler = MTLSamplerDescriptor()
        sampler.sAddressMode = .clampToEdge
        sampler.tAddressMode = .clampToEdge
        sampler.minFilter = .linear
        sampler.magFilter = .linear
        guard let smooth = device.makeSamplerState(descriptor:sampler) else { return nil }
        sampler.minFilter = .nearest
        sampler.magFilter = .nearest
        guard let sharp = device.makeSamplerState(descriptor:sampler) else { return nil }
        linearSampler = smooth
        nearestSampler = sharp
        let setup = MTLRenderPipelineDescriptor()
        setup.vertexFunction = vertex
        setup.fragmentFunction = fragment
        guard let target = setup.colorAttachments[0] else { return nil }
        target.pixelFormat = .bgra8Unorm
        target.isBlendingEnabled = true
        target.sourceRGBBlendFactor = .one
        target.sourceAlphaBlendFactor = .one
        target.destinationRGBBlendFactor = .oneMinusSourceAlpha
        target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard let state = try? device.makeRenderPipelineState(descriptor: setup) else { return nil }
        self.device = device
        self.queue = queue
        self.pipeline = state
        target.pixelFormat = .rgba16Float
        if let display = library.makeFunction(name:"canvasEDR") {
            setup.fragmentFunction = display
            self.edr = try? device.makeRenderPipelineState(descriptor:setup)
        } else { self.edr = nil }
    }

    func makeTexture(_ image: CGImage) -> MTLTexture? {
        let w = image.width
        let h = image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let pixels = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                    bytesPerRow: w * 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                                CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
        pixels.setBlendMode(.copy)
        pixels.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                             width: w, height: h, mipmapped: false)
        spec.usage = .shaderRead
        spec.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: spec), let data = pixels.data else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                        withBytes: data, bytesPerRow: pixels.bytesPerRow)
        return texture
    }

    @discardableResult
    func submit(_ layers: [MetalPlane], pass: MTLRenderPassDescriptor,
                drawable: CAMetalDrawable? = nil, headroom: Float? = nil, nearest: Bool = false,
                extra: ((MTLCommandBuffer) -> Bool)? = nil,
                completed: (@Sendable (Bool) -> Void)? = nil) -> MTLCommandBuffer? {
        guard let buffer = queue.makeCommandBuffer(),
              let draw = buffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        if let headroom, let edr {
            var peak = min(max(headroom, 1), 1.6)
            draw.setRenderPipelineState(edr)
            draw.setFragmentBytes(&peak,length:MemoryLayout<Float>.size,index:0)
        } else {
            draw.setRenderPipelineState(pipeline)
        }
        draw.setFragmentSamplerState(nearest ? nearestSampler : linearSampler, index:0)
        for plane in layers {
            var rect = plane.rect
            draw.setVertexBytes(&rect, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            draw.setFragmentTexture(plane.texture, index: 0)
            draw.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        draw.endEncoding()
        if let extra, !extra(buffer) { return nil }
        if let completed {
            buffer.addCompletedHandler { result in completed(result.status == .completed) }
        }
        if let drawable { buffer.present(drawable) }
        buffer.commit()
        return buffer
    }
}

struct MetalPlane: @unchecked Sendable {
    let texture: MTLTexture
    let rect: SIMD4<Float>
    init(texture: MTLTexture, target: CGRect, canvas: CGSize) {
        self.texture = texture
        rect = SIMD4(Float(target.minX / canvas.width), Float(target.minY / canvas.height),
                     Float(target.width / canvas.width), Float(target.height / canvas.height))
    }
}

final class MetalPicture: @unchecked Sendable {
    let pipeline: MetalPipeline
    let planes: [MetalPlane]
    let fxSize: CanvasSpec?

    init(_ pipeline: MetalPipeline, planes: [MetalPlane], fxSize: CanvasSpec? = nil) {
        self.pipeline = pipeline
        self.planes = planes
        self.fxSize = fxSize
    }
}

private func surface(_ size: CanvasSpec, usage: MTLTextureUsage, format: MTLPixelFormat = .bgra8Unorm,
                     on device: MTLDevice) -> MTLTexture? {
    guard size.valid else { return nil }
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size.width,
                                                        height: size.height, mipmapped: false)
    desc.storageMode = .private
    desc.usage = usage
    return device.makeTexture(descriptor: desc)
}

/// Two conversion passes are encoded only when the spatial effect needs
/// floating-point textures. They run once per scene, outside the refresh loop.
final class MetalColorBridge {
    let linear: MTLTexture
    let scaled: MTLTexture
    let decode: MTLComputePipelineState
    let encode: MTLComputePipelineState
    init?(device: MTLDevice, source: CanvasSpec, output: CanvasSpec,
          inputUsage: MTLTextureUsage, outputUsage: MTLTextureUsage) {
        let cost = source.width * source.height * 12 + output.width * output.height * 12
        guard cost <= 132 * 1024 * 1024, let library = device.makeDefaultLibrary(),
              let linearize = library.makeFunction(name:"canvasLinearize"),
              let finish = library.makeFunction(name:"canvasEncode"),
              let decode = try? device.makeComputePipelineState(function:linearize),
              let encode = try? device.makeComputePipelineState(function:finish),
              let from = surface(source,usage:inputUsage.union([.shaderWrite,.shaderRead]),
                                 format:.rgba16Float,on:device),
              let to = surface(output,usage:outputUsage.union(.shaderRead),format:.rgba16Float,
                               on:device) else { return nil }
        self.linear = from
        self.scaled = to
        self.decode = decode
        self.encode = encode
    }

    func convert(_ input: MTLTexture, to output: MTLTexture, using state: MTLComputePipelineState,
                 command: MTLCommandBuffer) -> Bool {
        guard input.width == output.width, input.height == output.height,
              let worker = command.makeComputeCommandEncoder() else { return false }
        worker.setComputePipelineState(state)
        worker.setTexture(input, index:0)
        worker.setTexture(output, index:1)
        let x = state.threadExecutionWidth
        let y = max(1,min(8,state.maxTotalThreadsPerThreadgroup / x))
        worker.dispatchThreadgroups(MTLSize(width:(output.width+x-1)/x,
                                            height:(output.height+y-1)/y,depth:1),
                                    threadsPerThreadgroup:MTLSize(width:x,height:y,depth:1))
        worker.endEncoding()
        return true
    }
}

#if canImport(MetalFX)
private extension SpatialColor {
    var metal: MTLFXSpatialScalerColorProcessingMode {
        switch self {
        case .perceptual: return .perceptual
        case .linear: return .linear
        case .hdr: return .hdr
        }
    }
}

/// Only the compositor actor encodes work on these private surfaces. A new
/// output is allocated for each distinct scene so crossfades remain immutable.
private final class SpatialPass {
    let source: CanvasSpec
    let extent: CanvasSpec
    let effect: MTLFXSpatialScaler
    let input: MTLTexture
    let mode: SpatialColor
    let bridge: MetalColorBridge?

    init?(_ source: CanvasSpec, _ extent: CanvasSpec, mode: SpatialColor, device: MTLDevice) {
        guard PresentationSize.canScale(from: source, to: extent),
              MTLFXSpatialScalerDescriptor.supportsDevice(device) else { return nil }
        let descriptor = MTLFXSpatialScalerDescriptor()
        descriptor.colorTextureFormat = mode == .perceptual ? .bgra8Unorm : .rgba16Float
        descriptor.outputTextureFormat = descriptor.colorTextureFormat
        descriptor.colorProcessingMode = mode.metal
        descriptor.inputWidth = source.width
        descriptor.inputHeight = source.height
        descriptor.outputWidth = extent.width
        descriptor.outputHeight = extent.height
        guard let fx = descriptor.makeSpatialScaler(device: device) else { return nil }
        let usage: MTLTextureUsage
        if mode == .perceptual {
            bridge = nil
            usage = fx.colorTextureUsage.union(.renderTarget)
        } else {
            guard let converter = MetalColorBridge(device:device,source:source,output:extent,
                inputUsage:fx.colorTextureUsage,outputUsage:fx.outputTextureUsage) else { return nil }
            bridge = converter
            usage = [.renderTarget,.shaderRead]
        }
        guard let pixels = surface(source,usage:usage,on:device) else { return nil }
        self.mode = mode
        self.source = source
        self.extent = extent
        self.effect = fx
        self.input = pixels
    }

    func newResult(device: MTLDevice) -> MTLTexture? {
        if bridge != nil {
            return surface(extent,usage:[.shaderRead,.shaderWrite],format:.rgba8Unorm,on:device)
        }
        return surface(extent,usage:effect.outputTextureUsage.union(.shaderRead),on:device)
    }

    func encode(buffer: MTLCommandBuffer, into target: MTLTexture) -> Bool {
        if let bridge, !bridge.convert(input,to:bridge.linear,using:bridge.decode,command:buffer) { return false }
        effect.inputContentWidth = source.width
        effect.inputContentHeight = source.height
        effect.colorTexture = bridge?.linear ?? input
        effect.outputTexture = bridge?.scaled ?? target
        effect.encode(commandBuffer: buffer)
        if let bridge {
            return bridge.convert(bridge.scaled,to:target,using:bridge.encode,command:buffer)
        }
        return true
    }
}
#endif

/// Small, cost-bounded cache. A scene change normally replaces only the expression texture.
final class PlaneStore {
    private let textures = NSCache<NSURL, AnyObject>()
    private lazy var pipeline = MetalPipeline()
    private var shades: [UInt8:MTLTexture] = [:]

    private func shadeTexture(on device: MTLDevice, opacity:UInt8) -> MTLTexture? {
        if let shade=shades[opacity] { return shade }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat:.bgra8Unorm, width:1, height:1, mipmapped:false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor:descriptor) else { return nil }
        var pixel: UInt32 = UInt32(opacity) << 24
        texture.replace(region:MTLRegionMake2D(0,0,1,1), mipmapLevel:0, withBytes:&pixel, bytesPerRow:4)
        shades[opacity] = texture
        return texture
    }
    #if canImport(MetalFX)
    private var scaler: SpatialPass?
    #endif
    init() {
        textures.countLimit = 50
        textures.totalCostLimit = 96 * 1024 * 1024
    }
    func clear() {
        textures.removeAllObjects()
        shades.removeAll(keepingCapacity:true)
        #if canImport(MetalFX)
        scaler = nil
        #endif
    }

    /// Flatten ordinary multilayer scenes once. During continuous presentation
    /// the GPU only samples one retained image. Unsupported scaling uses the
    /// ordinary Metal path. If encoding fails, original planes remain drawable.
    func bake(_ scene: MetalPicture, canvas: CanvasSpec, output: CanvasSpec?,
              mode: SpatialColor, completion: @escaping @Sendable (MetalPicture) -> Void) {
        let device = scene.pipeline.device
        var target: MTLTexture?
        var input: MTLTexture?
        var process: ((MTLCommandBuffer) -> Bool)?
        var fxSize: CanvasSpec?
        #if canImport(MetalFX)
        if let output, PresentationSize.canScale(from: canvas, to: output) {
            if scaler?.source != canvas || scaler?.extent != output || scaler?.mode != mode {
                scaler = SpatialPass(canvas, output, mode:mode, device:device)
            }
            if let pass = scaler,
               let result = pass.newResult(device:device) {
                input = pass.input
                target = result
                fxSize = output
                process = { buffer in pass.encode(buffer: buffer, into: result) }
            }
        } else {
            scaler = nil
        }
        #endif
        if target == nil && scene.planes.count > 1 {
            target = surface(canvas, usage: [.shaderRead, .renderTarget], on: device)
            input = target
        }
        guard let target, let input, !Task.isCancelled else { completion(scene); return }
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = input
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,1)
        let plane = MetalPlane(texture: target, target: canvas.bounds, canvas: canvas.size)
        let result = MetalPicture(scene.pipeline, planes: [plane], fxSize: fxSize)
        let command = scene.pipeline.submit(scene.planes, pass: descriptor, extra: process, completed: {
            completion($0 ? result : scene)
        })
        if command == nil { completion(scene) }
    }

    func prepare(_ plan: RenderPlan, media: MediaPaths,
                 read: (URL) -> CGImage?) -> MetalPicture? {
        guard let pipeline else { return nil }
        var planes: [MetalPlane] = []
        var bytes = 0
        for (number,item) in plan.items.enumerated() {
            if number == plan.shadeBefore {
                guard let mask = shadeTexture(on:pipeline.device,opacity:plan.shadeOpacity) else { return nil }
                planes.append(MetalPlane(texture:mask,target:plan.canvas.bounds,canvas:plan.canvas.size))
            }
            guard !Task.isCancelled, let url = media.graphic(item.path) else { return nil }
            let texture: MTLTexture
            if let hit = textures.object(forKey: url as NSURL) as? MTLTexture {
                texture = hit
            } else {
                guard let bitmap = read(url),
                      bytes + bitmap.width * bitmap.height * 4 <= 160 * 1024 * 1024,
                      let value = pipeline.makeTexture(bitmap) else { return nil }
                texture = value
                textures.setObject(value, forKey: url as NSURL, cost: value.width * value.height * 4)
            }
            bytes += texture.width * texture.height * 4
            guard bytes <= 160 * 1024 * 1024 else { return nil }
            let size = CGSize(width: texture.width, height: texture.height)
            let target = item.destination(size, on: plan.canvas)
            if target.intersects(plan.canvas.bounds) {
                planes.append(MetalPlane(texture: texture, target: target, canvas: plan.canvas.size))
            }
        }
        if plan.shadeBefore == plan.items.count, !planes.isEmpty {
            guard let mask=shadeTexture(on:pipeline.device,opacity:plan.shadeOpacity) else { return nil }
            planes.append(MetalPlane(texture:mask,target:plan.canvas.bounds,canvas:plan.canvas.size))
        }
        return planes.isEmpty ? nil : MetalPicture(pipeline, planes: planes)
    }
}

/// Core Animation delivers presentation events on a system thread. Only the
/// low-frequency aggregate reaches UIKit. No frame counter runs when disabled.
private final class PresentationMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var meter = FrameMeter()
    func observe(_ time: Double) -> (Int, Double)? {
        lock.lock()
        defer { lock.unlock() }
        return meter.present(time)
    }
}

/// Diagnostics live in a UIKit subview, in local points rather than drawable
/// pixels. Keep the label out of the reader's buttons, subtitles and margins.
struct CounterPlacement {
    let frame:CGRect
    let lines:Int

    static func localArea(_ space:CGRect?, size:CGSize, scale:CGFloat) -> CGRect? {
        guard let space, scale.isFinite, scale>0, scale != 1 else { return space }
        let center=CGPoint(x:size.width/2,y:size.height/2)
        let inverse=CGRect(x:center.x+(space.minX-center.x)/scale,
                           y:center.y+(space.minY-center.y)/scale,
                           width:space.width/scale,height:space.height/scale)
        return space.intersection(inverse)
    }

    init(bounds:CGRect, area:CGRect?, resources:String) {
        let clear=bounds.intersection(area ?? bounds)
        let top=max(bounds.minY+8,clear.minY+4)
        let free=clear.maxY-top-4
        guard !clear.isEmpty, clear.width>=96, free>=24 else {
            frame = .zero
            lines=0
            return
        }
        let width=min(297,clear.width-16)
        lines=resources.isEmpty || free<38 ? 1 : (resources.contains("\n") && free>=52 ? 3:2)
        let height:CGFloat=lines==3 ? 52 : (lines==2 ? 38:24)
        frame=CGRect(x:clear.maxX-width-8,y:top,width:width,height:height)
    }

    static func text(metric:String, resources:String, lines:Int) -> String {
        guard lines>1, !resources.isEmpty else { return metric }
        let extra=lines==2 ? String(resources.prefix(while:{ $0 != "\n" })) : resources
        return metric.isEmpty ? extra : metric+"\n"+extra
    }
}

@MainActor
struct MetalStage: UIViewRepresentable {
    let picture: MetalPicture
    let output: CanvasSpec?
    let options: RendererOptions
    let active: Bool
    let reading: Bool
    let constrained: Bool
    let diagnostics: Bool
    let page: UUID
    let subpage: Int
    let speechWindow: VoiceWindow
    var counterArea: CGRect? = nil
    var filter: DisplayFilter = .auto
    let failed: () -> Void

    func makeUIView(context: Context) -> FieldView {
        let view = FieldView(frame: .zero, device: picture.pipeline.device)
        view.framebufferOnly = true
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.autoResizeDrawable = false
        view.isUserInteractionEnabled = false
        view.colorPixelFormat = .bgra8Unorm
        (view.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.clearColor = MTLClearColorMake(0, 0, 0, 1)
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: FieldView, context: Context) {
        view.setCounterArea(counterArea)
        view.configure(self)
    }

    static func dismantleUIView(_ view: FieldView, coordinator: ()) {
        view.shutdown()
    }

    final class FieldView: MTKView {
        private var picture: MetalPicture?
        private var output: CanvasSpec?
        private var didFail: (() -> Void)?
        private var mode: DisplayPace = .demand
        private var active = false
        private var constrained = false
        private var page: UUID?
        private var subpage = 0
        private var cooldown: Task<Void, Never>?
        private var monitor: PresentationMonitor?
        private var hud: Bool?
        private var nearest = false
        private var hdrRequested = false
        private var usesEDR = false
        private var wakeDisplay: Task<Void, Never>?
        private var retryQueued = false
        private let permits = DispatchSemaphore(value: 3)
        private var misses = 0
        #if targetEnvironment(simulator)
        private var needsProof = ProcessInfo.processInfo.arguments.contains("-RenderProof")
        #endif
        private var resourceTask: Task<Void,Never>?
        private var measuredFootprint: UInt64?
        private var resourceText = ""
        private var frameText = ""
        private var counterArea: CGRect?
        private var measuredTarget: Int?
        private weak var speechWindow: VoiceWindow?
        private func showTiming(_ text:String) {
            frameText = text
            let metric = [resolution, text].filter { !$0.isEmpty }.joined(separator: " · ")
            let value=CounterPlacement.text(metric:metric,resources:resourceText,lines:counter.numberOfLines)
            if counter.text != value { counter.text = value }
        }
        private func sampleResources() {
            measuredFootprint = ProcessUsage.footprint()
            var memory: [String] = []
            if let bytes = measuredFootprint { memory.append("内存 \(bytes >> 20) MiB") }
            if let allocated = device?.currentAllocatedSize, allocated > 0 {
                memory.append("Metal \(allocated >> 20) MiB")
            }
            let diagnostics = speechWindow?.diagnosticText ?? []
            resourceText = [memory, diagnostics].filter { !$0.isEmpty }
                .map { $0.joined(separator: " · ") }.joined(separator: "\n")
            sizeCounter()
            showTiming(frameText)
        }
        private func updateSampling() {
            guard monitor != nil, window != nil, active else {
                resourceTask?.cancel()
                resourceTask = nil
                return
            }
            guard resourceTask == nil else { return }
            sampleResources()
            resourceTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds:1_000_000_000) } catch { return }
                    guard let self, self.monitor != nil, self.active, self.window != nil,
                          !Task.isCancelled else { return }
                    self.sampleResources()
                }
            }
        }
        private lazy var counter: UILabel = {
            let label = UILabel()
            label.textColor = .white
            label.backgroundColor = UIColor.black.withAlphaComponent(0.74)
            label.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.6
            label.numberOfLines = 3
            label.textAlignment = .center
            label.layer.cornerRadius = 5
            label.clipsToBounds = true
            label.isUserInteractionEnabled = false
            label.isAccessibilityElement = false
            addSubview(label)
            return label
        }()

        func configure(_ settings: MetalStage) {
            speechWindow = settings.speechWindow
            let options = settings.options
            let pace = settings.reading ? options.pace : DisplayPace.demand
            let show = settings.diagnostics && settings.active
            let needHUD = show && options.appleHUD
            let measure = show && options.counter
            let newContent = picture !== settings.picture || output != settings.output
            let useNearest = settings.filter == .nearest
            let update = newContent || nearest != useNearest || page != settings.page || subpage != settings.subpage ||
                active != settings.active || constrained != settings.constrained || mode != pace ||
                hud != needHUD || measure != (monitor != nil) || hdrRequested != options.hdrDisplay
            picture = settings.picture
            output = settings.output
            didFail = settings.failed
            active = settings.active
            constrained = settings.constrained
            mode = pace
            page = settings.page
            subpage = settings.subpage
            guard update else { return }
            nearest = useNearest
            hdrRequested = options.hdrDisplay
            updateDisplayRange()
            if hud != needHUD, let metalLayer = layer as? CAMetalLayer {
                metalLayer.developerHUDProperties = ["mode": needHUD ? "main" : "disabled",
                                                     "logging": "disabled", "positionX": 10, "positionY": 12]
                hud = needHUD
            }
            if measure {
                if monitor == nil {
                    monitor = PresentationMonitor()
                    measuredTarget = nil
                    frameText = ""
                }
                counter.isHidden = false
            } else if monitor != nil {
                monitor = nil
                counter.isHidden = true
            }
            #if targetEnvironment(simulator)
            if !measure { reportCounterVisibility() }
            #endif
            if newContent { misses = 0 }
            updateSize()
            scheduleBurst()
        }

        /// This affects the presentation drawable only. The engine and photo
        /// writer continue to reference the original scene textures.
        private func updateDisplayRange() {
            guard let metal = layer as? CAMetalLayer else { return }
            let capable = (window?.windowScene?.screen.potentialEDRHeadroom ?? 1) > 1
            // EDR is a final display transform. When a multi-plane bake fails,
            // retain SDR source-over blending until a composited scene is ready.
            let next = hdrRequested && capable && picture?.pipeline.supportsEDR == true
                && picture?.planes.count == 1 && active
            guard next != usesEDR else { return }
            usesEDR = next
            wakeDisplay?.cancel()
            releaseDrawables()
            colorPixelFormat = next ? .rgba16Float : .bgra8Unorm
            metal.colorspace = CGColorSpace(name: next ? CGColorSpace.extendedLinearSRGB : CGColorSpace.sRGB)
            metal.wantsExtendedDynamicRangeContent = next
            if next {
                // A paused display may gain headroom a little after EDR is
                // requested. Allow it to settle without a permanent polling loop.
                wakeDisplay = Task { @MainActor [weak self] in
                    for delay: UInt64 in [300_000_000, 700_000_000, 1_200_000_000] {
                        do { try await Task.sleep(nanoseconds:delay) } catch { return }
                        if self?.usesEDR == true && self?.isPaused == true { self?.setNeedsDisplay() }
                    }
                }
            }
        }

        @objc private func brightnessChanged() {
            updateDisplayRange()
            if active && isPaused && hdrRequested { setNeedsDisplay() }
        }

        private func updateSize() {
            guard let output else { return }
            if drawableSize != output.size { drawableSize = output.size }
            sizeCounter()
        }

        // A change of caption size or location must be applied even on the
        // same page and must not restart the pacing loop or re-bake a texture.
        func setCounterArea(_ area:CGRect?) {
            guard area != counterArea else { return }
            counterArea=area
            sizeCounter()
        }

        #if targetEnvironment(simulator)
        private var reportedCounter:Bool?
        private func reportCounterVisibility() {
            guard InterfaceDemo.counterObserver != nil else { return }
            let visible=monitor != nil && !counter.isHidden && !counter.frame.isEmpty
            guard reportedCounter != visible else { return }
            reportedCounter=visible
            DispatchQueue.main.async { InterfaceDemo.counterObserver?(visible) }
        }
        #endif

        private func sizeCounter() {
            guard monitor != nil else { return }
            let fit=CounterPlacement(bounds:bounds,area:counterArea,resources:resourceText)
            counter.isHidden=fit.lines==0
            if counter.frame != fit.frame { counter.frame=fit.frame }
            let count=max(1,fit.lines)
            if counter.numberOfLines != count {
                counter.numberOfLines=count
                showTiming(frameText)
            }
            #if targetEnvironment(simulator)
            reportCounterVisibility()
            #endif
        }

        private func scheduleBurst() {
            cooldown?.cancel()
            cooldown = nil
            updateSampling()
            applyPacing(moving: true)
            guard active, window != nil, constrained || mode == .adaptive, mode != .demand else { return }
            cooldown = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds: 1_300_000_000) } catch { return }
                self?.applyPacing(moving: false)
            }
        }

        private var resolution: String {
            guard let output else { return "" }
            let mode = usesEDR ? " EDR" : ""
            return "\(picture?.fxSize == nil ? "Metal" : "MetalFX")\(mode) \(output.width)×\(output.height)"
        }

        private func applyPacing(moving: Bool) {
            let limit = window?.windowScene?.screen.maximumFramesPerSecond ?? 0
            let fps = mode.target(limit: limit, active: active && window != nil, moving: moving,
                                  constrained: constrained)
            if fps > 0 {
                if preferredFramesPerSecond != fps { preferredFramesPerSecond = fps }
                if enableSetNeedsDisplay { enableSetNeedsDisplay = false }
                if isPaused { isPaused = false }
            } else {
                if !isPaused { isPaused = true }
                if !enableSetNeedsDisplay { enableSetNeedsDisplay = true }
                if window != nil && active { setNeedsDisplay() }
            }
            if monitor != nil {
                if measuredTarget != fps {
                    // Reject late presentation callbacks from the previous cadence.
                    if measuredTarget != nil { monitor = PresentationMonitor() }
                    measuredTarget = fps
                    frameText = fps == 0 ? "按需绘制" : ""
                }
                showTiming(frameText)
            }
        }

        func shutdown() {
            active = false
            isPaused = true
            wakeDisplay?.cancel()
            NotificationCenter.default.removeObserver(self, name:UIScreen.brightnessDidChangeNotification,object:nil)
            cooldown?.cancel()
            cooldown = nil
            monitor = nil
            updateSampling()
            picture = nil
            didFail = nil
            releaseDrawables()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            updateSize()
            if active && isPaused { setNeedsDisplay() }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            NotificationCenter.default.removeObserver(self, name:UIScreen.brightnessDidChangeNotification,object:nil)
            if window != nil {
                NotificationCenter.default.addObserver(self, selector:#selector(brightnessChanged),
                    name:UIScreen.brightnessDidChangeNotification,object:nil)
            }
            updateDisplayRange()
            updateSize()
            scheduleBurst()
        }

        // A missing drawable during rotation or foregrounding is transient. Retry
        // on the next display opportunity without blocking the reader or main queue.
        private func retry() {
            guard active, window != nil, !retryQueued else { return }
            misses += 1
            if misses > 12 { reportFailure(picture); return }
            if !isPaused { return }
            retryQueued = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { [weak self] in
                guard let self else { return }
                self.retryQueued = false
                if self.active && self.isPaused { self.setNeedsDisplay() }
            }
        }

        private func reportFailure(_ failed: MetalPicture?) {
            guard picture === failed, active else { return }
            isPaused = true
            DispatchQueue.main.async { [weak self] in
                if self?.picture === failed, self?.active == true { self?.didFail?() }
            }
        }

        override func draw(_ rect: CGRect) {
            guard active, let picture, output != nil, window != nil,
                  bounds.width > 0, bounds.height > 0 else { return }
            let gate = permits
            guard gate.wait(timeout: .now()) == .success else {
                if isPaused { retry() }
                return
            }
            guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable else {
                gate.signal()
                retry()
                return
            }
            misses = 0
            #if targetEnvironment(simulator)
            // Simulator does not expose MTLDrawable presentation callbacks. Test the
            // drawable and GPU completion separately. Never claim display FPS here.
            let capture = needsProof
            needsProof = false
            let size = [drawable.texture.width, drawable.texture.height]
            let options = [preferredFramesPerSecond, isPaused ? 0 : 1, monitor == nil ? 0 : 1]
            if monitor != nil && !isPaused && capture { showTiming("模拟器") }
            let footprint = measuredFootprint ?? 0
            let metrics = resourceText
            #else
            if let monitor, !isPaused {
                drawable.addPresentedHandler { [weak self] frame in
                    guard let (fps,interval) = monitor.observe(frame.presentedTime) else { return }
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.monitor === monitor, !self.isPaused else { return }
                        let timing = String(format: "%d FPS · max %.1f ms", fps, interval)
                        self.showTiming(timing)
                    }
                }
            }
            #endif
            let light: Float? = usesEDR ? Float(window?.windowScene?.screen.currentEDRHeadroom ?? 1) : nil
            let buffer = picture.pipeline.submit(picture.planes, pass: pass, drawable: drawable,
                                                  headroom: light, nearest: nearest, completed: { [weak self] ok in
                gate.signal()
                #if targetEnvironment(simulator)
                if capture, let docs = FileManager.default.urls(for: .documentDirectory, in:.userDomainMask).first {
                    let info: [String:Any] = ["pixels": size, "options": options, "completed":ok,
                                              "footprint":footprint, "metrics":metrics]
                    if let json = try? JSONSerialization.data(withJSONObject:info) {
                        try? json.write(to:docs.appendingPathComponent("display-proof.json"), options:.atomic)
                    }
                }
                #endif
                if !ok {
                    DispatchQueue.main.async { [weak self] in self?.reportFailure(picture) }
                }
            })
            if buffer == nil { gate.signal(); reportFailure(picture) }
        }
    }
}
