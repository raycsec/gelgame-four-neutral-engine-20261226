import SwiftUI
import UIKit

extension Preferences {
    func dialogueTypeface(_ size: CGFloat) -> UIFont {
        if let installedFont, let selected = UIFont(name: installedFont, size: size) {
            let traits = selected.fontDescriptor.symbolicTraits
            if bold, !traits.contains(.traitBold),
               let heavy = selected.fontDescriptor.withSymbolicTraits(traits.union(.traitBold)) {
                return UIFont(descriptor:heavy, size:size)
            }
            return selected
        }
        let weight: UIFont.Weight = bold ? .bold : .regular
        let base = UIFont.systemFont(ofSize:size,weight:weight)
        if font == .song, let song=UIFont(name:bold ? "SongtiSC-Bold":"SongtiSC-Regular",size:size) {
            return song
        }
        let design:UIFontDescriptor.SystemDesign
        switch font {
        case .hei: return base
        case .song: design = .serif
        case .rounded: design = .rounded
        }
        return base.fontDescriptor.withDesign(design).map { UIFont(descriptor:$0,size:size) } ?? base
    }
}

/// Measurements shared by the paged overlay, margin text and transcript.
struct RubyMeasure {
    let font: UIFont
    let guide: UIFont
    init(_ font:UIFont) {
        self.font=font
        guide=font.withSize(max(6,round(font.pointSize*0.5)))
    }
    func paragraph(_ caption:RubyCaption, vertical:Bool) -> RubyLayout {
        RubyLayout(text:caption.text,marks:caption.marks.map { ($0.characters,$0.reading) }) { char, reading in
            let face=reading ? guide : font
            if vertical { return ceil(face.pointSize*1.065) }
            return (String(char) as NSString).size(withAttributes:[.font:face]).width
        }
    }
}

/// Static text plates never move with their texture. Split into visible rows or columns,
/// accounting for paired punctuation, combined emoji and author-specified line breaks.
struct SubtitlePages {
    struct Row {
        let text: String
        let secondary: Bool
        var annotated: RubyLayout.Row?
    }

    let pages: [[Row]]
    let point: CGFloat
    let guidePoint: CGFloat
    let grid: SubtitleColumnGrid
    let horizontal: SubtitleRowGrid
    let vertical: Bool
    let size: CGSize

    var lengths: [Int] { pages.map { $0.reduce(0) { $0 + $1.text.count } } }

    init(line: Dialogue, style: Preferences, size: CGSize, vertical: Bool, compact: Bool) {
        self.size = size
        self.vertical = vertical
        let annotation=line.ruby(in:style.subtitles)
        let requested = max(15, min(32, CGFloat(style.textSize) * (compact ? 0.88 : 1)))
        let fitting = vertical ? (size.width-2)/1.75 : (size.height-3)/1.95
        let pts = annotation == nil ? requested : min(requested,max(8,fitting))
        point = pts
        let font = style.dialogueTypeface(pts)
        let measure=annotation == nil ? nil : RubyMeasure(font)
        guidePoint=measure?.guide.pointSize ?? 0
        let grid = SubtitleColumnGrid(size:size,point:pts,noteWidth:measure.map { ceil($0.guide.pointSize*1.12)+1 } ?? 0)
        self.grid = grid
        let horizontal = SubtitleRowGrid(height:size.height,lineHeight:font.lineHeight,
                                         noteHeight:measure.map { ceil($0.guide.lineHeight)+1 } ?? 0)
        self.horizontal = horizontal
        let limit = vertical ? grid.columns : horizontal.rows
        let cells = grid.cells
        var rows: [Row] = []
        func add(_ string: String, secondary: Bool) {
            if let annotation, let measure, annotation.secondary == secondary, annotation.text == string {
                let flow=measure.paragraph(annotation,vertical:vertical)
                let extent=vertical ? CGFloat(cells)*grid.advance : max(1,size.width-54)
                for row in flow.rows(limit:extent) {
                    rows.append(Row(text:row.text,secondary:secondary,annotated:row))
                }
                return
            }
            let chars = Array(string)
            var start = 0
            let width = max(1, size.width - 54)
            while start < chars.count {
                var end = start
                var total: CGFloat = 0
                while end < chars.count && chars[end] != "\n" {
                    if vertical {
                        if end - start == cells { break }
                    } else {
                        let glyph = String(chars[end]) as NSString
                        let next = glyph.size(withAttributes: [.font: font]).width
                        if total + next > width && end > start { break }
                        total += next
                    }
                    end += 1
                }
                if vertical {
                    end = SubtitleColumnGrid.breakBefore(end, start:start, in:chars)
                } else if end < chars.count && chars[end] != "\n" && end - start > 1 {
                    while end - start > 1 &&
                        ("，。？！；：、」』）》】〕…!?,.:;)]".contains(chars[end]) ||
                         "「『（《【〔([".contains(chars[end-1])) {
                        end -= 1
                    }
                }
                rows.append(Row(text: String(chars[start..<end]), secondary: secondary))
                start = end
                if start < chars.count && chars[start] == "\n" { start += 1 }
            }
        }
        add(line.primary(in: style.subtitles), secondary: false)
        if let other = line.secondary(in: style.subtitles) { add(other, secondary: true) }
        var result = [[Row]]()
        for i in stride(from: 0, to: rows.count, by: limit) {
            result.append(Array(rows[i..<min(rows.count, i + limit)]))
        }
        pages = result.isEmpty ? [[]] : result
    }

    static let punctuation: [Character: String] = [
        "「":"﹁", "」":"﹂", "『":"﹃", "』":"﹄", "（":"︵", "）":"︶",
        "【":"︻", "】":"︼", "《":"︽", "》":"︾", "…":"︙", "—":"︱",
        "，":"︐", "。":"︒", "、":"︑", "：":"︓", "！":"︕", "？":"︖",
    ]
}

/// Keep the current line and its page clocks across redraws and drag updates.
/// No global cache, caption history or retained media are needed.
private final class RubyPageCache {
    struct Key:Equatable {
        let id:String
        let zh:String
        let ja:String?
        let marks:[RubyJa]
        let language:SubtitleLanguage
        let font:DialogueFont
        let custom:String?
        let bold:Bool
        let point:Double
        let size:CGSize
        let vertical:Bool
        let compact:Bool
    }
    private struct TimingKey:Equatable {
        let level:Int?
        let interval:Double
        let rate:Double
    }
    private var last:(Key,SubtitlePages)?
    private var clocks:(TimingKey,[CaptionTiming])?
    func layout(_ line:Dialogue,style:Preferences,size:CGSize,vertical:Bool,compact:Bool) -> SubtitlePages {
        func make() -> SubtitlePages {
            SubtitlePages(line:line,style:style,size:size,vertical:vertical,compact:compact)
        }
        let marks = line.rubyJa ?? []
        let key=Key(id:line.id,zh:line.zh,ja:line.ja,marks:marks,language:style.subtitles,
                    font:style.font,custom:style.installedFont,bold:style.bold,point:style.textSize,
                    size:size,vertical:vertical,compact:compact)
        if let last, last.0 == key { return last.1 }
        let measured=make()
        last=(key,measured)
        clocks=nil
        return measured
    }
    func timings(_ layout:SubtitlePages,preferences:Preferences,features:ReaderFeatures) -> [CaptionTiming] {
        let key = TimingKey(level:preferences.textSpeed(for:features),
                            interval:preferences.typeDelay,rate:preferences.playbackRate)
        if let clocks, clocks.0 == key { return clocks.1 }
        let computed = layout.pages.map {
            CaptionTiming(rows:$0.map(\.text),preferences:preferences,features:features)
        }
        clocks=(key,computed)
        return computed
    }
}

/// Draw each base and its guide within one measured cell. A long reading is
/// fitted to the available axis, never over the adjacent row or column.
private enum RubyInk {
    static func paint(_ row:RubyLayout.Row, visible:Int, into context:GraphicsContext,
                      vertical:Bool, body:CGFloat, note:CGFloat, pitch:CGFloat, lane:CGFloat,
                      inset:CGFloat, font:Font, guide:Font, tint:Color) {
        row.visit(visible:visible) { item in
            if item.glyph.isWhitespace { return }
            let text=vertical ? (SubtitlePages.punctuation[item.glyph] ?? String(item.glyph)) : String(item.glyph)
            let glyph=context.resolve(Text(text).font(item.reading ? guide:font).foregroundColor(tint))
            let measured=glyph.measure(in:CGSize(width:512,height:512))
            let cross = item.reading ? note : body
            let along = item.center + inset
            let thickness=max(0.1,item.reading ? lane-0.5 : pitch-lane)
            let width=vertical ? thickness : item.extent
            let height=vertical ? item.extent : thickness
            var cell=context
            cell.translateBy(x:vertical ? cross:along,y:vertical ? along:cross)
            cell.scaleBy(x:min(1,width/max(0.01,measured.width)),y:min(1,height/max(0.01,measured.height)))
            cell.draw(glyph,at:.zero,anchor:.center)
        }
    }
}

/// A history row has an unrestricted height. Measure it before placing its
/// canvas so opening a transcript never requires a second scroll adjustment.
private struct RubyBlock: Layout {
    let flow:RubyLayout
    let pitch:CGFloat
    func sizeThatFits(proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) -> CGSize {
        let desired=proposal.width ?? flow.idealExtent
        let width=max(1,desired.isFinite ? desired : flow.idealExtent)
        return CGSize(width:width,height:CGFloat(flow.rows(limit:width).count)*pitch)
    }
    func placeSubviews(in bounds:CGRect,proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) {
        subviews.first?.place(at:bounds.origin,anchor:.topLeading,proposal:ProposedViewSize(bounds.size))
    }
}

struct RubyParagraph: View {
    let caption:RubyCaption
    let face:UIFont
    let tint:Color
    let spacing:CGFloat
    var body: some View {
        let measure=RubyMeasure(face)
        let flow=measure.paragraph(caption,vertical:false)
        let lane=ceil(measure.guide.lineHeight)+1
        let pitch=lane+ceil(face.lineHeight)+spacing
        let baseFont=Font(face)
        let guideFont=Font(measure.guide)
        return RubyBlock(flow:flow,pitch:pitch) {
            Canvas { context,size in
                for (number,row) in flow.rows(limit:size.width).enumerated() {
                    let top=CGFloat(number)*pitch
                    RubyInk.paint(row,visible:Int.max,into:context,vertical:false,
                                  body:top+lane+ceil(face.lineHeight)/2,note:top+lane/2,
                                  pitch:pitch-spacing,lane:lane,inset:0,font:baseFont,guide:guideFont,tint:tint)
                }
            }
        }
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(Text(caption.text))
        .allowsHitTesting(false)
    }
}

extension View {
    /// Keep the existing SwiftUI text exactly as authored on unannotated rows.
    @MainActor @ViewBuilder
    func readingGuide(_ line:Dialogue?, language:SubtitleLanguage, secondary:Bool=false,
                      font:@autoclosure () -> UIFont, tint:Color, spacing:CGFloat=2) -> some View {
        if let caption=line?.ruby(in:language), caption.secondary == secondary {
            RubyParagraph(caption:caption,face:font(),tint:tint,spacing:spacing)
        } else { self }
    }
}

/// Canvas draws glyphs, but the entire plate, including the blank area under
/// a short line, is interactive. Keep one stable native control independent of
/// the reveal clock, slide animation, accessibility tree and subtitle length.
@MainActor
private struct CaptionTarget: UIViewRepresentable {
    struct Motion {
        let startLocation: CGPoint
        let translation: CGSize
    }

    let token: UUID
    let page: Int
    let identifier: String
    let words: String
    let value: String
    let activate: () -> Void
    let back: () -> Void
    let forward: () -> Void
    let preview: (Motion?) -> Void
    let finish: (Motion) -> Void

    final class HitButton: UIButton, UIGestureRecognizerDelegate {
        var binding: CaptionTarget?
        private var start: CGPoint?
        private var offset: CGSize = .zero
        private var token: UUID?
        private var page: Int?

        @objc func openHistory() { binding?.activate() }
        @objc func goBack(_ action:UIAccessibilityCustomAction) -> Bool {
            guard let binding else { return false }
            binding.back()
            return true
        }
        @objc func goForward(_ action:UIAccessibilityCustomAction) -> Bool {
            guard let binding else { return false }
            binding.forward()
            return true
        }

        // UIKit can begin a pan only after the finger has travelled several
        // points. On an outer text lane those points can be most of a flick.
        // Capture the contact before recognition, including its page identity.
        func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer, shouldReceive touch:UITouch) -> Bool {
            guard let binding else { return false }
            if gestureRecognizer.state == .possible {
                start=touch.location(in:self)
                token=binding.token
                page=binding.page
            }
            return true
        }

        @objc func movePlate(_ pan: UIPanGestureRecognizer) {
            guard let binding else { return }
            let delta=pan.translation(in:self)
            if pan.state == .began {
                let point=pan.location(in:self)
                let origin=CGPoint(x:point.x-delta.x,y:point.y-delta.y)
                if let start {
                    offset=CGSize(width:origin.x-start.x,height:origin.y-start.y)
                } else {
                    start=origin
                    token=binding.token
                    page=binding.page
                    offset = .zero
                }
            }
            let ended=pan.state == .ended
            let reset=ended || pan.state == .cancelled || pan.state == .failed
            defer {
                if reset {
                    start=nil
                    token=nil
                    page=nil
                }
            }
            let travel=CGSize(width:delta.x+offset.width,height:delta.y+offset.height)
            #if DEBUG && targetEnvironment(simulator)
            if reset && ProcessInfo.processInfo.arguments.contains("-SessionCheck") {
                let same = token == binding.token && page == binding.page
                let point = start ?? .zero
                accessibilityValue = "gesture-\(pan.state.rawValue)-\(same ? 1:0)-x\(Int(point.x))-y\(Int(point.y))-dx\(Int(travel.width))-dy\(Int(travel.height))"
            }
            #endif
            guard let start, token == binding.token, page == binding.page else { return }
            let motion=Motion(startLocation:start,translation:travel)
            binding.preview(reset ? nil:motion)
            if ended { binding.finish(motion) }
        }
    }

    func makeUIView(context:Context) -> HitButton {
        let button=HitButton(frame:.zero)
        button.backgroundColor = .clear
        button.isAccessibilityElement=true
        button.accessibilityTraits = .button
        button.accessibilityHint="轻点查看全屏台词"
        button.addTarget(button,action:#selector(HitButton.openHistory),for:.primaryActionTriggered)
        button.accessibilityCustomActions=[
            UIAccessibilityCustomAction(name:"上页",target:button,selector:#selector(HitButton.goBack(_:))),
            UIAccessibilityCustomAction(name:"下页",target:button,selector:#selector(HitButton.goForward(_:)))
        ]
        let pan=UIPanGestureRecognizer(target:button,action:#selector(HitButton.movePlate(_:)))
        pan.delegate=button
        pan.maximumNumberOfTouches=1
        pan.cancelsTouchesInView=true
        button.addGestureRecognizer(pan)
        return button
    }

    func updateUIView(_ button:HitButton,context:Context) {
        let last=button.binding
        button.binding=self
        if last?.identifier != identifier { button.accessibilityIdentifier=identifier }
        if last?.words != words { button.accessibilityLabel=words }
        if last?.value != value { button.accessibilityValue=value }
    }

    static func dismantleUIView(_ button:HitButton,coordinator:()) {
        button.binding=nil
        button.accessibilityCustomActions=nil
    }
}

@MainActor
struct TextPlate: View {
    @EnvironmentObject private var shelf: Shelf
    let size: CGSize
    let vertical: Bool
    let compact: Bool
    let identifier: String
    var alignTop = false
    var swipeRegion: SwipeRegion? = nil
    private struct PageAssignment: Equatable {
        let token: UUID
        let timings: [CaptionTiming]
        var lengths: [Int] { timings.map(\.count) }
    }

    @State private var displacement: CGFloat = 0
    @State private var progress: (id:Reveal,shown:Int)?
    @State private var rubyPages=RubyPageCache()
    private struct Reveal: Equatable {
        let token:UUID
        let revision:Int
        let page:Int
        let timing:CaptionTiming
        let skip:Bool
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let line = shelf.line {
            let token = shelf.page
            let layout = rubyPages.layout(line,style:shelf.prefs,size:size,vertical:vertical,compact:compact)
            let timings = rubyPages.timings(layout,preferences:shelf.prefs,features:shelf.readerFeatures)
            let metrics = PageAssignment(token:token,timings:timings)
            let page = shelf.subpage.clamped(to: 0...(layout.pages.count-1))
            let reveal=Reveal(token:token,revision:shelf.captionRevision,page:page,timing:timings[page],
                              skip:shelf.revealNow || shelf.pace == .skip || reduceMotion || shelf.prefs.reducedMotion)
            let initial = reveal.skip ? Int.max : reveal.timing.visible(at:0)
            let shown = progress?.id == reveal ? (progress?.shown ?? initial) : initial
            content(layout, page:page, shown:shown)
                .task(id:reveal) { await revealCharacters(reveal) }
                .onAppear { register(metrics) }
                .onChange(of:metrics) { register($0) }
        }
    }

    private func register(_ metrics:PageAssignment) {
        shelf.trackTextPages(metrics.lengths,for:metrics.token,timings:metrics.timings)
    }

    private func revealCharacters(_ data:Reveal) async {
        guard !Task.isCancelled else { return }
        let timing = data.timing
        let duration = data.skip ? 0 : timing.duration
        guard let id=shelf.beginReveal(duration,token:data.token,part:data.page) else { return }
        var completed = false
        defer { shelf.finishReveal(id,completed:completed) }
        if duration == 0 {
            if progress != nil { progress=nil }
            return
        }
        let now=ProcessInfo.processInfo.systemUptime
        let last=timing.nextChange(afterVisible:timing.count-1)
        while !Task.isCancelled {
            let elapsed=max(0,ProcessInfo.processInfo.systemUptime-now)
            let amount=timing.visible(at:elapsed)
            progress=(data,amount)
            if amount == timing.count {
                completed=true
                return
            }
            // Merge sub-frame updates, but always request the last glyph by
            // its own deadline. No redraws during pauses between slow glyphs.
            let next=timing.nextChange(afterVisible:amount)
            let target=min(last,max(next,elapsed+1.0/60))
            let wait=max(0.000_001,target-elapsed)
            do { try await Task.sleep(nanoseconds:UInt64(wait*1_000_000_000)) } catch { return }
        }
    }

    private func content(_ layout: SubtitlePages, page: Int, shown:Int) -> some View {
        let count = layout.pages.count
        let value = count > 1 ? "第\(page+1)页，共\(count)页" : ""
        let words = layout.pages[page].map(\.text).joined()
        return ZStack {
            stack(layout, page:page, shown:shown)
                .frame(width:size.width,height:size.height)
                .background { ReaderLayerPalette.plane(ReaderLayerPalette.messageFrame) }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            CaptionTarget(token:shelf.page,page:page,identifier:identifier,words:words,value:value,
                          activate:{ shelf.show(.history) },
                          back:{ shelf.previousPage() },forward:{ shelf.advance() },
                          preview:{ motion in
                              var amount:CGFloat=0
                              if let motion { preview(motion,page:page,count:count,current:&amount) }
                              if displacement != amount { displacement=amount }
                          },finish:{ finish($0) })
                .frame(width:size.width,height:size.height)
                .contentShape(Rectangle())
        }
        .frame(width:size.width,height:size.height)
        .onChange(of:shelf.page) { _ in displacement=0 }
        .onChange(of:page) { _ in displacement=0 }
        .onDisappear { displacement=0 }
    }

    private func preview(_ event:CaptionTarget.Motion, page:Int, count:Int, current:inout CGFloat) {
        guard shelf.prefs.swipes, swipeRegion?.accepts(event.startLocation) != false else { return }
        let dy=event.translation.height
        guard abs(dy) > abs(event.translation.width) else { return }
        if dy < 0 && page+1 >= count { return }
        if dy > 0 && page == 0 { return }
        current=max(-size.height,min(size.height,dy))
    }

    private func finish(_ event:CaptionTarget.Motion) {
        guard shelf.prefs.swipes else { return }
        let dy=event.translation.height, dx=event.translation.width
        let origin=event.startLocation
        let interior=swipeRegion?.accepts(origin) != false
        let narrow=size.width >= 44 && size.width <= 112
        let turnDistance = min(32,max(18,size.width * 0.27))
        if abs(dx) >= turnDistance && abs(dx) > abs(dy) * 1.35 {
            if !interior, let zone=swipeRegion {
                // A side caption can sit inside the scene's edge exclusion.
                // Only an inward stroke starting on the actual button may
                // enter the reading area. The physical edge and home strip
                // remain reserved, including in a rotated iPad window.
                let point=CGPoint(x:zone.frame.minX+origin.x,y:zone.frame.minY+origin.y)
                let projected=CGPoint(x:origin.x+min(44,max(-44,dx)),y:origin.y)
                guard narrow, CGRect(origin:.zero,size:size).contains(origin),
                      point.x >= 5, point.x <= zone.viewport.width-5,
                      zone.accepts(projected) else { return }
            }
            if dx < 0 { shelf.advance() } else { shelf.previousPage() }
        } else if interior && abs(dy) > abs(dx) && abs(dy) >= min(28,size.height * 0.28) {
            shelf.browseText(dy < 0 ? 1 : -1)
        }
    }

    private func stack(_ layout: SubtitlePages, page: Int, shown:Int) -> some View {
        let count = layout.pages.count
        let visible = Array(max(0,page-1)...min(count-1,page+1))
        let motion = !reduceMotion && !shelf.prefs.reducedMotion
        let shift: CGFloat = motion ? displacement : 0
        let animation: Animation? = motion ? .easeOut(duration:0.14) : nil
        return ZStack(alignment:.bottomTrailing) {
            ZStack {
                ForEach(visible, id: \.self) { i in
                    let y: CGFloat = CGFloat(i - page) * size.height + shift
                    glyphs(layout, lines:layout.pages[i],visibleCount:i==page ? shown : Int.max)
                        .frame(width:size.width,height:size.height)
                        .offset(y: y)
                }
            }
            .frame(width:size.width,height:size.height)
            .clipped()
            .animation(animation, value:page)
            if count > 1 { indicator(page, count:count) }
        }
    }

    private func indicator(_ page: Int, count: Int) -> some View {
        let back = page > 0 ? "↓ " : ""
        let more = page < count-1 ? " ↑" : ""
        return Text("\(back)\(page+1)/\(count)\(more)")
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundColor(Antique.gilt)
            .padding(.horizontal, 2)
            .background(Antique.night.opacity(0.84))
            .allowsHitTesting(false)
    }

    private func glyphs(_ layout: SubtitlePages, lines: [SubtitlePages.Row], visibleCount:Int) -> some View {
        let font=Font(shelf.prefs.dialogueTypeface(layout.point))
        let guide=layout.guidePoint > 0 ? Font(shelf.prefs.dialogueTypeface(layout.guidePoint)) : font
        let readInk = shelf.prefs.captionTint(wasRead:shelf.captionWasRead,features:shelf.readerFeatures).map { rgb in
            Color(.sRGB, red:Double((rgb >> 16) & 255)/255, green:Double((rgb >> 8) & 255)/255,
                  blue:Double(rgb & 255)/255, opacity:1)
        }
        return Canvas { context, _ in
            var remaining=visibleCount
            for (rowIndex, row) in lines.enumerated() {
                if remaining==0 { break }
                let visible=String(row.text.prefix(remaining))
                remaining -= visible.count
                let tint = readInk ?? (row.secondary ? Antique.ivory : Color.white)
                if let annotated=row.annotated {
                    let grid=layout.grid
                    let body = vertical ? grid.center(column:rowIndex,row:0).x :
                        layout.horizontal.center(rowIndex,count:lines.count,alignTop:alignTop)
                    let note = vertical ? grid.noteCenter(column:rowIndex) :
                        layout.horizontal.noteCenter(rowIndex,count:lines.count,alignTop:alignTop)
                    let pitch=vertical ? grid.pitch : layout.horizontal.pitch
                    let lane=vertical ? grid.noteWidth : layout.horizontal.noteHeight
                    RubyInk.paint(annotated,visible:visible.count,into:context,vertical:vertical,
                                  body:body,note:note,pitch:pitch,lane:lane,inset:vertical ? 2:1,
                                  font:font,guide:guide,tint:tint)
                    continue
                }
                if vertical {
                    for (i, char) in visible.enumerated() {
                        let glyph = SubtitlePages.punctuation[char] ?? String(char)
                        let text = Text(glyph).font(font)
                            .foregroundColor(tint)
                        let center = layout.grid.center(column:rowIndex, row:i)
                        context.draw(text, at:center, anchor:.center)
                    }
                } else {
                    let y = layout.horizontal.center(rowIndex, count:lines.count, alignTop:alignTop)
                    let text = Text(visible).font(font).foregroundColor(tint)
                    context.draw(text, at: CGPoint(x: 1, y: y), anchor: .leading)
                }
            }
        }
        .shadow(color: .black, radius: 0.65, x: 0.8, y: 1)
    }
}
