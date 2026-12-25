#if targetEnvironment(simulator)
import Foundation
import CryptoKit
@preconcurrency import AVFoundation
import UIKit

/// Only simulator UI automation opts into this isolated, generated document.
/// No application data, file picker history or production saves are used by the checks.
extension InterfaceDemo {
    /// These flat, blank test swatches exercise real-size atlas slicing and the local image
    /// loader. They are built in the simulator cache and never shipped as app artwork.
    @MainActor
    static func atlas(movie: URL? = nil) -> ClassicSkin {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("SyntheticAtlas",isDirectory:true)
        let paths = MediaPaths(documents:tmp, packaged:tmp,storage:tmp)
        let directory = tmp.appendingPathComponent("Art",isDirectory:true)
        do {
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            var sprites: [String:String] = [:]
            func sheet(_ key:String,_ width:Int,_ height:Int,_ colors:[UIColor]) throws {
                let output = directory.appendingPathComponent(key+".png")
                if !FileManager.default.fileExists(atPath:output.path) {
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 1
                    format.opaque = true
                    let image = UIGraphicsImageRenderer(size:CGSize(width:width,height:height),format:format)
                    let data = image.pngData { ctx in
                        let tile = CGFloat(width)/CGFloat(colors.count)
                        for (i,shade) in colors.enumerated() {
                            shade.setFill()
                            ctx.fill(CGRect(x:CGFloat(i)*tile,y:0,width:tile,height:CGFloat(height)))
                        }
                    }
                    try data.write(to:output,options:.atomic)
                }
                sprites[key] = "Art/"+key+".png"
            }
            let base = UIColor(red:0.13,green:0.18,blue:0.28,alpha:1)
            let dark = UIColor(red:0.07,green:0.085,blue:0.15,alpha:1)
            try sheet("dialogue",1280,720,[base])
            try sheet("new",2088,56,[base,.gray,.brown])
            try sheet("blue",656,32,[.lightGray,.systemBlue,.blue,.darkGray])
            try sheet("selBody",992,56,[base])
            try sheet("settings1",1280,720,[dark])
            try sheet("settings2",1280,720,[base])
            if ProcessInfo.processInfo.arguments.contains("-MediaDemo") {
                try sheet("guideSheet",1600,800,[base,.systemTeal,.systemIndigo,dark])
                try sheet("manual",1488,56,[base,.gray,.brown])
                try sheet("deskHelp",1280,720,[dark,.systemIndigo,base])
                for group in 1...3 {
                    try sheet("tabGroup\(group)",96,120,[base,.gray,.brown,.systemIndigo])
                    try sheet("frameGroup\(group)",160,360,[dark])
                }
                for fixed in [false,true] {
                    for role in ReaderEdge.allCases {
                        try sheet(role.key(pinned:fixed),role.vertical ? 72:480,
                                  role.vertical ? 288:24,[base,.gray,.brown])
                    }
                }
                try sheet("aboutSheet",356,200,[.systemGray5])
                try sheet("aboutClose",240,24,[base,.gray,.brown])
                try sheet("readerOpacity",320,28,[.lightGray,.blue,.cyan,.darkGray])
                try sheet("readerWindow",320,32,[.lightGray,.blue,.cyan,.darkGray])
                for slot in ["livePlate","liveBorder","liveControls"] {
                    try sheet(slot,326,24,[dark,base,dark])
                }
                try sheet("liveThumb",56,16,[.systemYellow])
            }
            if ProcessInfo.processInfo.arguments.contains("-LaunchVoiceProof") ||
               ProcessInfo.processInfo.arguments.contains("-MediaDemo") {
                try sheet("trackBar",272,48,[base])
                try sheet("trackKnob",32,48,[.systemOrange])
                for side in ["Left","Right"] {
                    try sheet("trackBar"+side,168,64,[base,.gray,.brown])
                }
                try sheet("gaugeThumb",24,40,[.systemOrange])
                for slot in ["gaugeMusic","gaugeEffects","gaugeVoice","gaugeChannel1",
                             "gaugeText","gaugeAuto","gaugeInsert"] {
                    try sheet(slot,292,60,[base])
                    let speed = ["gaugeText","gaugeAuto","gaugeInsert"].contains(slot)
                    for side in ["Left","Right"] {
                        try sheet(slot+side,speed ? 120:156,speed ? 48:60,[base,.gray,.brown])
                    }
                }
            }
            if ProcessInfo.processInfo.arguments.contains("-LaunchVoiceProof") {
                // Only this test runs the three ordinary splash cards. Reuse
                // local swatches and keep all other test launch times unchanged.
                sprites["splash1"] = sprites["settings1"]
                sprites["splash2"] = sprites["settings2"]
                sprites["splash3"] = sprites["dialogue"]
            }
            try sheet("captain",150,150,[.systemTeal])
            try sheet("river",201,113,[.systemIndigo])
            for i in 1...5 {
                try sheet("speedSample\(i)",275,184,[i%2==0 ? .systemIndigo : .systemTeal])
            }
            try sheet("extras",1280,720,[dark])
            try sheet("library",1280,720,[dark])
            for name in ["load","config","exit","additional","chronicle"] { sprites[name]=sprites["new"] }
            let staffDemo = ProcessInfo.processInfo.arguments.contains("-MediaDemo")
            if staffDemo {
                try sheet("hintText_settings-music",352,32,[base])
                try sheet("hintControl_settings-music",512,48,[dark])
                try sheet("sampleStaffTile",768,240,[base,.systemBlue,.brown])
                try sheet("sampleStaffBack",456,56,[base,.gray,.brown])
                try sheet("sampleStaffEntry",3072,94,[base,.gray,.brown])
                sprites["sampleHintTile"] = sprites["sampleStaffTile"]
                sprites["sampleStaffExit"] = sprites["sampleStaffBack"]
            }
            if ProcessInfo.processInfo.arguments.contains("-CollectionProof") {
                try sheet("galleryPending",1280,720,[dark])
                try sheet("testHarbor",198,46,[base])
                for i in 0..<20 {
                    try sheet("galleryClosed_\(i)",199,112,[dark])
                    try sheet("galleryCounter_\(i)",199,28,[base])
                }
            }
            var theme = ThemeSpec(style:"original", titleArt:nil, messageArt:nil, slotArt:nil,
                                  stripArt:nil, choiceArt:nil, titleBgm:nil, menu:nil, sprites:sprites,
                                  backdrops:[], tracks:(staffDemo || ProcessInfo.processInfo.arguments.contains("-LaunchVoiceProof")) ? ["b0","b1"] : [])
            if staffDemo {
                theme.staffMenu = StaffMenuSpec(
                    music:"b1",entry:"sampleStaffEntry",background:"extras",
                    back:"sampleStaffBack",exit:"sampleStaffExit",rows:[2],items:[
                        .init(kind:.message,button:"sampleStaffTile",page:"settings1",x:376,y:112),
                        .init(kind:.hint,button:"sampleHintTile",page:"settings2",x:648,y:112)
                    ])
                precondition(theme.staffMenu?.valid(sprites:sprites,tracks:theme.tracks ?? []) == true)
                theme.cover = CoverProfile(top:0.566,width:0.542,caption:0.526,left:0.034375)
                let first = PicturePlate(bg:"Art/settings1.png",layers:nil,details:[
                    .init(layers:[ArtLayer(path:"Art/captain.png")],dim:true),
                    .init(layers:[ArtLayer(path:"Art/river.png")],dim:false)])
                theme.pictures = [first,.init(bg:"Art/settings2.png",layers:nil)]
                theme.pictureIndex = ["Art/settings1.png":"Art/river.png"]
                theme.guide = [GuidePage(title:"沿岸",body:"点画面继续，右滑返回。")]
                theme.settingsHelp = [
                    SettingsHint(section:0,key:"settings-music",title:"音乐",body:"调整背景音乐的音量。"),
                    SettingsHint(section:4,key:"graphicEffect",title:"画面效果",body:"控制闪光与震动。"),
                    SettingsHint(section:-1,key:"settings-reset",title:"重置",body:"还原默认设置。")
                ]
                theme.creditPages = ["settings1","settings2"]
                let day = PortraitSet.Piece(name:"潮汐",path:"Art/settings1.png")
                let night = PortraitSet.Piece(name:"钟楼",path:"Art/settings2.png",preview:"Art/captain.png")
                let decorated = PortraitSet.Piece(name:day.name + "·饰物",path:night.path)
                theme.cast = [PortraitSet(name:"海港",poses:[day,night,decorated],faces:[night]),
                              PortraitSet(name:"渡口",poses:[night],faces:[day,night])]
                if movie != nil {
                    theme.intro = IntroFilm(path:"Movie/intro.mp4",cues:[.init(start:0,end:1.5,text:"暮色下的潮汐钟"), .init(start:1.5,end:45,text:"潮声渐近")])
                }
            }
            if ProcessInfo.processInfo.arguments.contains("-CollectionProof") {
                let fixture=try InterfaceDemo.sample().story.theme
                theme.controls=fixture?.controls
                theme.pictures=fixture?.pictures
                theme.pictureIndex=fixture?.pictureIndex
            }
            let result = ClassicSkin(theme:theme,media:paths)
            precondition(result.stone?.cgImage?.width == 976)
            precondition(result.sprite("new",columns:3,state:2)?.cgImage?.width == 696)
            precondition(result.sprite("blue",columns:4,state:3)?.cgImage?.height == 32)
            return result
        } catch { preconditionFailure("Simulator fixture failed: \(error)") }
    }

    /// A tiny clip built inside the isolated simulator. A constant swatch is
    /// sufficient to exercise movie lifecycle, cues, backgrounding and skip.
    static func movieFixture() async throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SyntheticAtlas/Movie",isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let out = folder.appendingPathComponent("intro.mp4")
        if FileManager.default.fileExists(atPath:out.path) { return out }
        let writer = try AVAssetWriter(outputURL:out,fileType:.mp4)
        let track = AVAssetWriterInput(mediaType:.video,outputSettings:[
            AVVideoCodecKey:AVVideoCodecType.h264, AVVideoWidthKey:160, AVVideoHeightKey:96
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:track,sourcePixelBufferAttributes:[
            kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String:160,kCVPixelBufferHeightKey as String:96
        ])
        writer.add(track)
        guard writer.startWriting() else { throw ReaderError.empty }
        writer.startSession(atSourceTime:.zero)
        guard let pool = adaptor.pixelBufferPool else { throw ReaderError.empty }
        for i in 0..<60 {
            var tries = 0
            while !track.isReadyForMoreMediaData && tries < 500 {
                try await Task.sleep(nanoseconds:10_000_000)
                tries += 1
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil,pool,&buffer)
            guard let pixel = buffer else { throw ReaderError.empty }
            CVPixelBufferLockBaseAddress(pixel,[])
            if let data = CVPixelBufferGetBaseAddress(pixel) {
                let words = data.bindMemory(to:UInt32.self,capacity:CVPixelBufferGetBytesPerRow(pixel)*96/4)
                for j in 0..<(CVPixelBufferGetBytesPerRow(pixel)*96/4) {
                    words[j]=0xff183456 + UInt32(i % 20)
                }
            }
            CVPixelBufferUnlockBaseAddress(pixel,[])
            guard adaptor.append(pixel,withPresentationTime:CMTime(value:Int64(i),timescale:1)) else {
                throw ReaderError.empty
            }
        }
        track.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw ReaderError.empty }
        return out
    }

    static var simulatorPaths: MediaPaths? {
        guard let key = ProcessInfo.processInfo.environment["FAIRIES_SIMULATOR_PROFILE"],
              let token = UUID(uuidString: key) else { return nil }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(token.uuidString)
        return MediaPaths(documents: base.appendingPathComponent("Documents"),
                          packaged: base.appendingPathComponent("Empty"),
                          storage: base.appendingPathComponent("State"))
    }

    @MainActor static var counterObserver: ((Bool) -> Void)?
    @MainActor static var speechObserver: ((String) -> Void)?
    @MainActor static func recordSpeechProof(_ value:String) { speechObserver?(value) }

    /// Merge with the sample theme so its recall groups survive. Inserting a
    /// second JSON theme member makes decoder behavior depend on key order.
    static func speechFixture(from data: Data) throws -> Data {
        guard var book = try JSONSerialization.jsonObject(with:data) as? [String:Any],
              var theme = book["theme"] as? [String:Any],
              var scenes = book["scenes"] as? [[String:Any]],
              let chapter = scenes.firstIndex(where:{ ($0["id"] as? String) == "demo-a" }),
              var lines = scenes[chapter]["lines"] as? [[String:Any]] else { throw ReaderError.empty }
        let library: [[String:Any]] = [
            ["key":"library-check","title":"守钟人","kind":"startup","ms":4000],
            ["key":"effect-check","title":"钟声","kind":"effect","ms":3000],
            ["key":"sample-check","title":"守钟人","kind":"sample","ms":3600,"sampleChannel":1],
            ["key":"launch-check","title":"海港标识","kind":"startup","ms":1500],
            ["key":"master-check","title":"总音量样音","kind":"startup","ms":4000]
        ]
        theme["listening"] = library
        theme["launchVoices"] = ["launch-check", "launch-check"]
        theme["voicePreview"] = "master-check"
        theme["sampleEffect"] = "effect-check"
        book["theme"] = theme
        for i in 0...2 {
            guard let row = lines.firstIndex(where:{ ($0["id"] as? String) == "a.\(i+1)" })
            else { throw ReaderError.empty }
            lines[row]["voice"] = "t\(i)"
            lines[row]["bgm"] = "b0"
            if i != 1 { lines[row]["voiceChannel"] = 1 }
        }
        scenes[chapter]["lines"] = lines
        book["scenes"] = scenes
        return try JSONSerialization.data(withJSONObject:book,options:[.sortedKeys])
    }

    // Built locally on the simulator, using the same native folder layout and AAC
    // codec as a real project. No microphone or external files are accessed.
    static func prepareSpeechProof(in paths:MediaPaths) throws {
        let fm=FileManager.default
        func tone(_ path:String, frequency:Double, seconds:Double, rate:Int = 44100) throws {
            let url=paths.packaged.appendingPathComponent(path)
            try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            let settings: [String:Any] = [AVFormatIDKey:kAudioFormatMPEG4AAC,AVNumberOfChannelsKey:1,
                AVSampleRateKey:rate,AVEncoderBitRateKey:128000]
            let file = try AVAudioFile(forWriting:url,settings:settings)
            let length = AVAudioFrameCount(seconds * Double(rate))
            let b = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:length)!
            b.frameLength=length
            let samples=b.floatChannelData![0]
            for i in 0..<Int(length) {
                let taper=min(1.0,Double(min(i,Int(length)-i))/512)
                samples[i]=Float(0.18 * taper * sin(Double(i) * 2 * .pi * frequency / Double(rate)))
            }
            try file.write(from:b)
        }
        try tone("Voice/ja/t0.m4a",frequency:441,seconds:1.8)
        try tone("Voice/zh/t1.m4a",frequency:520,seconds:4.5,rate:48000)
        try tone("Voice/ja/t2.m4a",frequency:660,seconds:2.2)
        try tone("BGM/b0.m4a",frequency:215,seconds:3)
        try tone("BGM/b1.m4a",frequency:330,seconds:3)
        try tone("SE/library-check.m4a",frequency:550,seconds:4)
        try tone("SE/effect-check.m4a",frequency:770,seconds:3)
        try tone("SE/sample-check.m4a",frequency:615,seconds:3.6)
        try tone("SE/launch-check.m4a",frequency:970,seconds:1.5)
        try tone("SE/master-check.m4a",frequency:735,seconds:4)
        // A damaged override is distinct from a missing override. The
        // unmodified take must still play when it exists.
        try Data("incomplete".utf8).write(to:paths.packaged.appendingPathComponent("Voice/zh/t0.m4a"))
        if ProcessInfo.processInfo.arguments.contains("-BadVoice") {
            try Data("incomplete".utf8).write(to:paths.packaged.appendingPathComponent("Voice/zh/t1.m4a"))
        }
        try speechFixture(from:data).write(to:paths.packaged.appendingPathComponent("story.json"),options:.atomic)
        try pitchProof()
        Task { @MainActor in recordSpeechProof("pitch-ok") }
    }

    /// Render through the engine's actual time-pitch unit. Ignore filter start-up
    /// and count positive zero crossings across a stationary centre segment.
    static func pitchProof() throws {
        let rate=48000.0
        let format=AVAudioFormat(standardFormatWithSampleRate:rate,channels:1)!
        let frames=AVAudioFrameCount(3*rate)
        let tone=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:frames)!
        tone.frameLength=frames
        for i in 0..<Int(frames) {
            tone.floatChannelData![0][i]=Float(0.22*sin(2 * Double.pi * 440 * Double(i)/rate))
        }
        for (speed,shift) in [(0.5,0.0),(1.25,0.0),(2.0,0.0),(1.5,3.0),(0.75,-2.0)] {
            let engine=AVAudioEngine(), player=AVAudioPlayerNode(), unit=AVAudioUnitTimePitch()
            engine.attach(player)
            engine.attach(unit)
            engine.connect(player,to:unit,format:format)
            engine.connect(unit,to:engine.mainMixerNode,format:format)
            try engine.enableManualRenderingMode(.offline,format:format,maximumFrameCount:1024)
            VoiceTimeStretch.configure(unit,rate:speed,semitones:shift)
            let block=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:1024)!
            player.scheduleBuffer(tone)
            try engine.start()
            player.play()
            var previous:Float = 0
            var up=0,samples=0
            var square=0.0
            for _ in 0..<110 {
                guard try engine.renderOffline(1024,to:block) == .success else { continue }
                for i in 0..<Int(block.frameLength) {
                    let a=block.floatChannelData![0][i]
                    if samples >= 12000 {
                        if a>0 && previous<=0 { up += 1 }
                        square += Double(a*a)
                    }
                    previous=a
                    samples+=1
                }
                if samples>=48000 { break }
            }
            engine.stop()
            let measured = Double(up)*rate/Double(max(1,samples-12000))
            let expected = 440*pow(2.0,shift/12.0)
            print("PITCH-CHECK \(speed)x \(shift)st \(measured)Hz expected \(expected)Hz")
            precondition(samples>=48000 && square>1 && abs(measured/expected-1) < 0.025,"voice pitch drift")
        }
    }

    static func simulatorPack(in location: MediaPaths) throws -> URL {
        let fresh = location.installed.isEmpty
        let revision = #"{"lines":{"a.1":{"text":"钟声响了。风从海上吹来。"}}}"#
        let body = fresh ? data : Data(revision.utf8)
        let sha = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        let item: [String: Any] = ["path": fresh ? "story.json" : "Locales/zh.json",
                                   "size": body.count, "sha256": sha]
        let manifest: [String: Any] = ["files": [item], "project": "local.fairies.sample",
                                       "mode": fresh ? "full" : "patch"]
        let bytes = try JSONSerialization.data(withJSONObject: manifest)
        var archive = Data("FFPACK01".utf8)
        var length = UInt64(bytes.count).littleEndian
        withUnsafeBytes(of: &length) { archive.append(contentsOf: $0) }
        archive.append(bytes)
        archive.append(body)
        try location.files.createDirectory(at: location.documents, withIntermediateDirectories: true)
        let url = location.documents.appendingPathComponent("Fixture.ffpack")
        try archive.write(to: url, options: .atomic)
        return url
    }
}
#endif

#if targetEnvironment(simulator)
import Metal
#if canImport(MetalFX)
import MetalFX
#endif

extension InterfaceDemo {
    /// Exercise source coordinates with two otherwise empty swatches. The test uses an
    /// isolated directory. No Photos access or user book is needed.
    private static func finish(_ buffer: MTLCommandBuffer) { buffer.waitUntilCompleted() }
    private static func verifyColorBridge(on device: MTLDevice) throws {
        let size = CanvasSpec(width:8,height:1)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:8,height:1,mipmapped:false)
        desc.storageMode = .shared
        desc.usage = [.shaderRead,.shaderWrite]
        guard let bridge = MetalColorBridge(device:device, source:size, output:size,
                       inputUsage:.shaderRead,outputUsage:.shaderWrite),
              let src = device.makeTexture(descriptor:desc), let dst = device.makeTexture(descriptor:desc),
              let command = device.makeCommandQueue()?.makeCommandBuffer() else { throw ArtworkError.render }
        let reference: [UInt8] = [0,0,0,255, 1,2,3,255, 7,11,19,255, 32,45,57,255,
                                  79,107,128,255, 147,159,179,255, 199,211,237,255, 252,254,255,255]
        reference.withUnsafeBytes { raw in
            src.replace(region:MTLRegionMake2D(0,0,8,1),mipmapLevel:0,withBytes:raw.baseAddress!,bytesPerRow:32)
        }
        guard bridge.convert(src,to:bridge.linear,using:bridge.decode,command:command),
              bridge.convert(bridge.linear,to:dst,using:bridge.encode,command:command) else { throw ArtworkError.render }
        command.commit()
        finish(command)
        guard command.status == .completed else { throw ArtworkError.render }
        var restored = [UInt8](repeating:0,count:32)
        restored.withUnsafeMutableBytes { raw in
            dst.getBytes(raw.baseAddress!,bytesPerRow:32,from:MTLRegionMake2D(0,0,8,1),mipmapLevel:0)
        }
        for (a,b) in zip(reference,restored) where abs(Int(a)-Int(b))>1 { throw ArtworkError.render }
    }

    /// Sample two adjacent texels at quarter-pixel offsets through both real
    /// display pipelines. Compositing and PNG export do not receive this flag.
    private static func verifyDisplayFilters(on pipeline: MetalPipeline) throws {
        let input = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:2,height:1,mipmapped:false)
        input.storageMode = .shared
        input.usage = .shaderRead
        guard let stripe = pipeline.device.makeTexture(descriptor:input) else { throw ArtworkError.render }
        let blackWhite: [UInt32] = [0xff000000, 0xffffffff]
        blackWhite.withUnsafeBytes {
            stripe.replace(region:MTLRegionMake2D(0,0,2,1),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:8)
        }
        let bounds = CGRect(x:0,y:0,width:4,height:1)
        let quad = MetalPlane(texture:stripe,target:bounds,canvas:bounds.size)
        for edr in [false,true] {
            let target = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat:edr ? .rgba16Float : .bgra8Unorm,width:4,height:1,mipmapped:false)
            target.usage = .renderTarget
            target.storageMode = .shared
            guard let result = pipeline.device.makeTexture(descriptor:target) else { throw ArtworkError.render }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = result
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            for sharp in [false,true,false] {
                guard let command = pipeline.submit([quad],pass:pass,headroom:edr ? 1:nil,nearest:sharp)
                else { throw ArtworkError.render }
                finish(command)
                guard command.status == .completed else { throw ArtworkError.render }
                let pixels: [Float]
                if edr {
                    var out = [Float16](repeating:0,count:16)
                    out.withUnsafeMutableBytes {
                        result.getBytes($0.baseAddress!,bytesPerRow:32,from:MTLRegionMake2D(0,0,4,1),mipmapLevel:0)
                    }
                    pixels = out.map { Float($0) }
                } else {
                    var out = [UInt8](repeating:0,count:16)
                    out.withUnsafeMutableBytes {
                        result.getBytes($0.baseAddress!,bytesPerRow:16,from:MTLRegionMake2D(0,0,4,1),mipmapLevel:0)
                    }
                    pixels = out.map { Float($0) / 255 }
                }
                let expected: [Float] = sharp ? [0,0,1,1] : (edr ? [0,0.0509,0.5225,1] : [0,0.25,0.75,1])
                for x in 0..<4 {
                    for c in 0..<4 {
                        let value: Float = c == 3 ? 1 : expected[x]
                        guard abs(pixels[4*x+c]-value) < 0.012 else { throw ArtworkError.render }
                    }
                }
            }
        }
    }

    /// Verify output values above reference white without requiring an HDR
    /// simulator display. The same shader runs on the real EDR drawable.
    private static func verifyHighlights(on pipeline: MetalPipeline) throws {
        let source = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:4,height:1,mipmapped:false)
        source.storageMode = .shared
        source.usage = .shaderRead
        let dest = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba16Float,width:4,height:1,mipmapped:false)
        dest.storageMode = .shared
        dest.usage = .renderTarget
        guard pipeline.supportsEDR, let a = pipeline.device.makeTexture(descriptor:source),
              let b = pipeline.device.makeTexture(descriptor:dest) else { throw ArtworkError.render }
        // The last texel is a premultiplied white edge over the black canvas.
        let values: [UInt8] = [0,0,0,255, 128,128,128,255, 255,255,255,255, 128,128,128,128]
        values.withUnsafeBytes { bytes in
            a.replace(region:MTLRegionMake2D(0,0,4,1),mipmapLevel:0,withBytes:bytes.baseAddress!,bytesPerRow:16)
        }
        let rectangle = CGRect(x:0,y:0,width:4,height:1)
        let quad = MetalPlane(texture:a,target:rectangle,canvas:rectangle.size)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = b
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        for room: Float in [1,1.3,4] {
            guard let command = pipeline.submit([quad],pass:pass,headroom:room) else { throw ArtworkError.render }
            finish(command)
            guard command.status == .completed else { throw ArtworkError.render }
            var out = [Float16](repeating:0,count:16)
            out.withUnsafeMutableBytes { bytes in
                b.getBytes(bytes.baseAddress!,bytesPerRow:32,from:MTLRegionMake2D(0,0,4,1),mipmapLevel:0)
            }
            for i in 0..<3 {
                guard abs(Float(out[i])) < 0.002,
                      abs(Float(out[i+4])-0.216) < 0.006,
                      abs(Float(out[i+12])-Float(out[i+4])) < 0.002,
                      out[15] == 1,
                      abs(Float(out[i+8])-min(room,1.6)) < 0.009 else { throw ArtworkError.render }
            }
        }
    }

    static func samePixels(_ png: Data, reference:URL) throws -> Bool {
        func pixels(_ bytes:Data) throws -> Data {
            guard let image = UIImage(data:bytes)?.cgImage, image.width == 1280, image.height == 720,
                  let cs = CGColorSpace(name:CGColorSpace.sRGB),
                  let ctx = CGContext(data:nil,width:1280,height:720,bitsPerComponent:8,bytesPerRow:1280*4,
                      space:cs,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                  let ptr = ctx.data else { throw ArtworkError.render }
            ctx.draw(image,in:CGRect(x:0,y:0,width:1280,height:720))
            return Data(bytes:ptr,count:1280*720*4)
        }
        return try pixels(png) == pixels(Data(contentsOf:reference))
    }

    static func renderProof() async throws -> MediaPaths {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("CanvasCheck",isDirectory:true)
        let folder = root.appendingPathComponent("Art",isDirectory:true)
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        let paths = MediaPaths(documents:root, packaged:root, storage:root)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        format.preferredRange = .standard
        let base = UIGraphicsImageRenderer(size:CGSize(width:1280,height:720),format:format)
        let back = base.pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x:0,y:0,width:1280,height:720))
            UIColor.red.setFill()
            context.fill(CGRect(x:0,y:0,width:80,height:80))
        }
        let front = base.pngData { context in
            UIColor.green.setFill()
            context.fill(CGRect(x:410,y:500,width:62,height:84))
        }
        try back.write(to:folder.appendingPathComponent("base.png"))
        try front.write(to:folder.appendingPathComponent("overlay.png"))
        let art = FrameSpec(background:"Art/base.png")
        let clean = try await Compositor.shared.png(RenderPlan(art,canvas:.standard),media:paths)
        guard clean == back else { throw ArtworkError.render }
        let sample = #"{"id":"sample","zh":"UI must stay out of the bitmap","bg":"Art/base.png","layers":[{"path":"Art/overlay.png","x":-200,"y":0}]}"#
        let line = try JSONDecoder().decode(Dialogue.self,from:Data(sample.utf8))
        let plan = RenderPlan(FrameSpec(line,flags:[:]),canvas:.standard)
        let png = try await Compositor.shared.png(plan,media:paths)
        try png.write(to:root.appendingPathComponent("reference.png"),options:.atomic)
        guard let bitmap = UIImage(data:png)?.cgImage,bitmap.width == 1280,bitmap.height == 720 else {
            throw ArtworkError.render
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let rgba = CGContext(data:nil,width:1280,height:720,bitsPerComponent:8,bytesPerRow:1280*4,space:space,
                             bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue|CGBitmapInfo.byteOrder32Big.rawValue)!
        rgba.draw(bitmap,in:CGRect(x:0,y:0,width:1280,height:720))
        let raw = rgba.data!.assumingMemoryBound(to:UInt8.self)
        let points = [(9,9,0),(222,525,1),(444,525,2),(1278,718,2),(80,1,2)]
        for (x,y,channel) in points {
            guard raw[(1280*y+x)*4+channel]>248 else { throw ArtworkError.render }
        }
        // Gallery export uses the same source-space dimming and foreground as
        // its preview, even with no menu visible and a shifted foreground.
        let step = PicturePlate.Detail(layers:[ArtLayer(path:"Art/overlay.png",x:-200,y:0)],dim:true)
        guard let detail = art.detail(step,flags:[:]) else { throw ArtworkError.render }
        let detailPlan = RenderPlan(detail,canvas:.standard)
        let export = try await Compositor.export.png(detailPlan,media:paths)
        guard let inspection = UIImage(data:export)?.cgImage, inspection.width == 1280, inspection.height == 720
        else { throw ArtworkError.render }
        rgba.draw(inspection,in:CGRect(x:0,y:0,width:1280,height:720))
        guard raw[(1280*525+222)*4+1] > 248,
              (124...132).contains(Int(raw[(1280*9+9)*4])),
              (124...132).contains(Int(raw[(1280*718+1278)*4+2])) else { throw ArtworkError.render }
        let rendered = await Compositor.shared.display(plan, media:paths,useMetal:true)
        var report = ["catalogue-detail":"native canvas with shaded base and bright overlay","export":"1280x720 PNG","single":"byte-identical","source-pixel-probes":"5",
                      "renderer":"CPU (simulator without Metal)"]
        switch rendered {
        case .metal(let picture):
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:1280,height:720,mipmapped:false)
            desc.usage = .renderTarget
            desc.storageMode = .shared
            guard let texture = picture.pipeline.device.makeTexture(descriptor:desc) else { throw ArtworkError.render }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,1)
            guard let command = picture.pipeline.submit(picture.planes,pass:pass) else { throw ArtworkError.render }
            finish(command)
            guard command.status == .completed else { throw ArtworkError.render }
            for (x,y,channel) in points {
                var pixel: UInt32 = 0
                texture.getBytes(&pixel,bytesPerRow:4,from:MTLRegionMake2D(x,y,1,1),mipmapLevel:0)
                guard (pixel >> (8*(2-channel))) & 255 > 248 else { throw ArtworkError.render }
            }
            guard picture.planes.count == 1,
                  case .metal(let same) = await Compositor.shared.display(plan, media:paths, useMetal:true),
                  same === picture else { throw ArtworkError.render }
            try verifyColorBridge(on:picture.pipeline.device)
            try verifyHighlights(on:picture.pipeline)
            try verifyDisplayFilters(on:picture.pipeline)
            report["display-filters"] = "linear / nearest / linear x SDR and EDR"
            report["EDR-probes"] = "black, mid-grey, translucent white and headroom 1.0 / 1.3 / 1.6"
            report["color-conversion"] = "sRGB-float-sRGB within one level"
            report["renderer"] = "Metal"
            report["retained-planes"] = "1"
            let large = CanvasSpec(width:1920,height:1080)
            guard case .metal(let scaled) = await Compositor.shared.display(plan,media:paths,useMetal:true,scaleTo:large)
            else { throw ArtworkError.render }
            #if canImport(MetalFX)
            let supportsFX = MTLFXSpatialScalerDescriptor.supportsDevice(scaled.pipeline.device)
            report["gpu-supports-MetalFX"] = String(supportsFX)
            if let extent = scaled.fxSize {
                guard extent == large, supportsFX else { throw ArtworkError.render }
                report["scaler"] = "MetalFX"
            } else {
                report["scaler"] = "Metal fallback"
            }
            #else
            guard scaled.fxSize == nil else { throw ArtworkError.render }
            report["gpu-supports-MetalFX"] = "false"
            report["scaler"] = "Metal fallback"
            #endif
            let largeTexture = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,
                width:large.width,height:large.height,mipmapped:false)
            largeTexture.usage = .renderTarget
            largeTexture.storageMode = .shared
            guard let display = scaled.pipeline.device.makeTexture(descriptor:largeTexture) else { throw ArtworkError.render }
            pass.colorAttachments[0].texture = display
            guard let output = scaled.pipeline.submit(scaled.planes,pass:pass) else { throw ArtworkError.render }
            finish(output)
            guard output.status == .completed else { throw ArtworkError.render }
            for (x,y,channel) in points.prefix(3) {
                var pixel: UInt32 = 0
                display.getBytes(&pixel,bytesPerRow:4,from:MTLRegionMake2D(x*3/2,y*3/2,1,1),mipmapLevel:0)
                guard (pixel >> (8*(2-channel))) & 255 > 236 else { throw ArtworkError.render }
            }
            report["scaled-pixel-probes"] = "3"
            for mode in SpatialColor.allCases {
                let request = await Compositor.shared.display(plan,media:paths,useMetal:true,scaleTo:large,colorMode:mode)
                guard case .metal(let tested) = request else { throw ArtworkError.render }
                report["scale-" + mode.rawValue] = tested.fxSize == large ? "MetalFX" : "Metal"
            }
            guard try await Compositor.export.png(plan,media:paths) == png else { throw ArtworkError.render }
            _ = await Compositor.shared.display(plan,media:paths,useMetal:true)
        case .raster:
            guard MTLCreateSystemDefaultDevice() == nil else { throw ArtworkError.render }
        case .transitionColor, nil: throw ArtworkError.render
        }

        // The reading stage, and only the stage, paints an opaque transition.
        // The compositor and photo export must not expose the previous cached frame.
        for color in [0,0xFFFFFF,0x113355] {
            var curtain = line
            curtain.screenColor = color
            let masked = RenderPlan(FrameSpec(curtain, flags:[:]),canvas:.standard)
            guard masked.items.isEmpty else { throw ArtworkError.render }
            for gpu in [true,false] {
                if let _ = await Compositor.shared.display(masked,media:paths,useMetal:gpu) {
                    throw ArtworkError.render
                }
            }
            do {
                _ = try await Compositor.export.png(masked,media:paths)
                throw ArtworkError.render
            } catch ArtworkError.empty {}
        }
        guard try await Compositor.export.png(plan,media:paths) == png else { throw ArtworkError.render }
        report["transition-isolation"] = "3 masks + clean restore"
        let settings = RendererOptions()
        report["resolution"] = settings.resolution.rawValue
        report["cadence"] = settings.pace.rawValue
        report["counter"] = String(settings.counter)
        report["enable-fx"] = String(settings.metalFX)
        let clock = CFAbsoluteTimeGetCurrent()
        for _ in 0..<20 {
            _ = await Compositor.shared.display(plan,media:paths,useMetal:true)
        }
        report["cached-20-requests-ms"] = String(format:"%.2f",(CFAbsoluteTimeGetCurrent()-clock)*1000)
        let docs = try fm.url(for:.documentDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
        try JSONEncoder().encode(report).write(to:docs.appendingPathComponent("render-proof.json"),options:.atomic)
        return paths
    }
}
#endif
