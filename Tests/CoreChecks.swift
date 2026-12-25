import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

private struct CheckError: Error, CustomStringConvertible {
    var description: String
    init(_ message: String) { description = message }
}

private func check(_ test: @autoclosure () throws -> Bool, _ reason: String) throws {
    if try !test() { throw CheckError(reason) }
}

// On non-Apple hosts, exercise the installer's chunking, rollback and path checks
// using a deterministic test digest. The iOS app always uses CryptoKit SHA-256.
#if canImport(CryptoKit)
private typealias TestDigest = SecureDigest
#else
private struct TestDigest: FileDigest {
    var count = 0
    mutating func append(_ chunk: Data) { count += chunk.count }
    mutating func hexDigest() -> String { String(format: "%064lld", Int64(count)) }
}
#endif

@main
enum CheckRunner {
    static func testRecalls(_ index: StoryIndex) throws {
        var reader=try ReaderCore(index:index)
        try reader.start(recall:"morning",settings:[7:2])
        try check(reader.cursor.flags[7]==1 && reader.current?.id=="b.1","recall initial state")
        try reader.advance()
        try check(reader.current?.id=="c.1" && reader.cursor.recall?.segment==1,"serial recall")
        let snapshot=try JSONEncoder().encode(reader.snapshot())
        var resumed=try ReaderCore(index:index)
        try resumed.restore(JSONDecoder().decode(Bookmark.self,from:snapshot))
        try check(resumed.cursor==reader.cursor,"recall checkpoint")
        try resumed.rewind(to:0)
        try check(resumed.current?.id=="b.1" && resumed.cursor.recall?.segment==0,"reversible segment")
        try reader.advance()
        try check(reader.finished && reader.choices.isEmpty,"cannot run past last recall segment")
        var draft=index.story
        guard let b=draft.scenes.firstIndex(where:{ $0.lines.contains { $0.id=="b.1" } }),
              let c=draft.scenes.firstIndex(where:{ $0.lines.contains { $0.id=="c.1" } }) else {
            throw CheckError("serial recall fixture")
        }
        draft.scenes[b].recallClosing=["b.1":StageCommand(kind:.blackout,holdMS:300)]
        draft.scenes[c].recallClosing=["c.1":StageCommand(kind:.hold,holdMS:200)]
        var dual=try ReaderCore(index:StoryIndex(story:draft))
        try dual.start(recall:"morning",settings:[:])
        try check(dual.closingCommand==nil,"no end action before advancing last page")
        try dual.advance()
        try check(dual.closingCommand==nil && dual.cursor.recall?.segment==1,"no replay fade between segments")
        try dual.advance()
        try check(dual.finished && dual.closingCommand?.kind == .hold &&
                  dual.closingCommand?.duration==200,"honor final replay-only hold")
        draft.scenes[b].recallClosing=["b.1":StageCommand(kind:.fade,holdMS:100)]
        do {
            _ = try StoryIndex(story:draft)
            throw CheckError("bad recall transition accepted")
        } catch ReaderError.line {}
        try reader.start(recall:"clock",settings:[:])
        for _ in 0..<3 { try reader.advance() }
        try check(reader.finished && reader.choices.isEmpty,"do not enter following route choice")
        try reader.start(chapter:"demo-a")
        for _ in 0..<3 { try reader.advance() }
        try check(reader.awaitingChoice && reader.cursor.recall==nil,"ordinary play is unchanged")
        var bad=reader.snapshot()
        var cursor=bad.cursor
        cursor.recall=RecallPosition(id:"morning",segment:8)
        bad=Bookmark(cursor:cursor,trail:[],timestamp:bad.timestamp,title:bad.title,preview:bad.preview)
        do { try resumed.restore(bad); throw CheckError("unbounded recall") }
        catch ReaderError.outdated {}
        print("PASS: catalogue recall flags, sequential chapter limits, save restore and menu boundaries")
    }

    static func testChapterDirectory() throws {
        let fixture = #"""
        {"id":"example.lantern","start":"bay","toggles":[
          {"flag":9999,"label":"Time","enabled":false},{"flag":9991,"label":"Color","enabled":false}],
          "scenes":[{"id":"bay","title":"Harbor",
            "routes":[{"id":"catalog-night","title":"Night","detail":"Lights","count":2,
              "flags":{"9999":1,"-8":2},"choices":{"913":1},"nextScene":"pier"},
              {"id":"catalog-day","title":"Day","detail":"","count":2,
              "flags":{"9999":0},"choices":{"913":0}}],
            "originalPages":[{"id":"note","position":2,"zh":"The harbor clock."}],
            "lines":[{"id":"a","zh":"A"},{"id":"b","zh":"B"},{"id":"c","zh":"C"}]},
            {"id":"pier","title":"Pier","lines":[{"id":"d","zh":"D"}]}],
          "flow":{"start":0,"entries":{"bay":0,"pier":6},"code":[{"line":"a"},
            {"stopKey":913,"choices":[{"label":"Hidden","target":6,"tests":[{"flag":7,"op":"==","value":1}]},
                                      {"label":"Morning","target":2},{"label":"Evening","target":4}]},
            {"line":"b"},{"target":6},{"line":"c"},{"target":6},{"line":"d"},{"end":true}]}}
        """#
        func parse(_ raw: String) throws -> StoryIndex {
            try StoryIndex(story: JSONDecoder().decode(Story.self, from: Data(raw.utf8)))
        }
        let index = try parse(fixture)
        try check(index.recallGroups.isEmpty && index.recalls.count == 2, "directory does not create original gallery groups")
        try check(index.line("note") == nil && index.story.scenes[0].originalPages?.first?.position == 2,
                  "source page cannot move the story cursor")
        for (route, line, setting) in [("catalog-night","c",1), ("catalog-day","b",0)] {
            var reader = try ReaderCore(index:index)
            try reader.start(recall:route,settings:[9999:1-setting])
            reader.applySettings([9999:1-setting,9991:1])
            try check(reader.cursor.flags[9999] == setting && reader.cursor.flags[9991] == 1, "route flags remain stable")
            try check(try reader.next(choice:nil,preferences:Preferences()).isEmpty, "route cannot mark choices as played")
            try check(reader.current?.id == line && reader.choices.isEmpty, "visible offset selected")
            var restored = try ReaderCore(index:index)
            try restored.restore(JSONDecoder().decode(Bookmark.self,from:JSONEncoder().encode(reader.snapshot())))
            try restored.rewind(to:0)
            try check(restored.current?.id == "a", "replay rewinds exactly one frame")
            try restored.advance()
            try check(restored.current?.id == line, "restored choice is deterministic")
            try restored.advance()
            try check(restored.finished && restored.current?.id != "d", "stop at chapter boundary")
        }
        var normal = try ReaderCore(index:index)
        try normal.advance()
        try check(normal.choices.map(\.label) == ["Morning","Evening"], "normal flow retains the menu")
        try normal.advance(choice:1)
        try normal.advance()
        try check(normal.current?.id == "d", "normal flow follows next chapter")
        for (before,after) in [("catalog-day","catalog-night"), (#""position":2"#,#""position":0"#),
                               (#""913":1"#,#""914":1"#), (#""913":1"#,#""913":9"#),
                               (#""-8":2"#,#""9991":2"#), (#""count":2"#,#""count":0"#),
                               (#""id":"note""#,#""id":"a""#), (#""nextScene":"pier""#,#""nextScene":"lost""#)] {
            do { _ = try parse(fixture.replacingOccurrences(of:before,with:after))
                 throw CheckError("invalid directory accepted " + after) }
            catch is ReaderError {}
        }
        let invalid = try parse(fixture.replacingOccurrences(of:#""913":1"#,with:#""913":2"#))
        var hidden = try ReaderCore(index:invalid)
        try hidden.start(recall:"catalog-night",settings:[:])
        do { try hidden.advance(); throw CheckError("hidden option shifted the path") }
        catch ReaderError.operation(_) {}
        try check(hidden.current?.id == "a", "invalid route keeps the previous frame")
        print("PASS: chapter routes, conditional offsets, bookmarks, source notes and main path isolation")
    }

    static func testGalleryDetails() throws {
        let manifest = #"[{"bg":"Art/clock.png","layers":[{"path":"Art/face.png"}],"details":[{"layers":[{"path":"Art/day.png","tests":[{"flag":18,"op":"==","value":0}]}],"dim":true},{"layers":[{"path":"Art/hand.png"}]}]},{"bg":"Art/clock.png","layers":[{"path":"Art/high.png"}]},{"bg":"Art/pier.png"}]"#
        let plates = try JSONDecoder().decode([PicturePlate].self,from:Data(manifest.utf8))
        try check(plates.allSatisfy(\.valid), "catalogue details validate")
        let pages = plates.map { $0.frame(flags:[:]) }
        let motions = PlateNavigation.sequences(plates,flags:[18:0])
        let details = motions[pages[0]] ?? []
        try check(details.count == 2 && motions[pages[1]] == nil, "detail selection is composition-specific")
        try check(RenderPlan(details[0], canvas:.standard).shadeBefore == 2, "shade follows base expression")
        try check(details[0].layers.map(\.path) == ["Art/face.png","Art/day.png"] && details[1].shadeBefore == nil,
                  "use only layers owned by this step")
        try check(PlateNavigation.sequences(plates,flags:[18:1])[pages[0]]?.count == 1,"hidden layers have no empty step")
        typealias Cursor = PlateNavigation.Cursor
        func turn(_ page:Int,_ detail:Int,_ step:Int,skip:Bool=false) -> Cursor? {
            PlateNavigation.advance(in:pages,details:motions,from:Cursor(page:page,detail:detail),step:step,skip:skip)
        }
        try check(turn(0,0,1) == Cursor(page:0,detail:1) && turn(0,1,1) == Cursor(page:0,detail:2),"detail forward")
        try check(turn(0,2,1) == Cursor(page:1,detail:0) && turn(1,0,-1) == Cursor(page:0,detail:2),"detail reversible")
        try check(turn(0,1,1,skip:true) == Cursor(page:2,detail:0),"group skip bypasses remaining frames")
        try check(turn(0,1,-1) == Cursor(page:0,detail:0) && turn(0,0,-1) == nil,"detail return to start")
        try check(turn(0,4,1) == nil && turn(2,0,1) == nil && turn(0,0,0) == nil,"out-of-range input")
        for bad in [#"{"bg":"Art/a.png","details":[]}"#,
                    #"{"bg":"Art/a.png","details":[{"layers":[{"path":"Art/../x.png"}]}]}"#] {
            try check(!(try JSONDecoder().decode(PicturePlate.self,from:Data(bad.utf8))).valid,"reject invalid detail")
        }
    }

    static func testArchivedChoicesAndSamples() throws {
        let fixture = #"""
        {"id":"dock","title":"灯塔","theme":{"style":"default","listening":[
          {"key":"bell","kind":"sample","sampleChannel":1,"title":"值班员","ms":500},
          {"key":"harbor","kind":"sample","sampleChannel":0,"title":"其他角色","ms":500}]},
         "scenes":[{"id":"s","title":"港湾","lines":[
          {"id":"x","zh":"A","name":"领航员","voiceRole":"值班员","voiceChannel":1,"voice":"x"},
          {"id":"y","zh":"B","name":"旅人","voiceChannel":0,"voice":"y"},
          {"id":"z","zh":"C"}]}],
         "flow":{"start":0,"entries":{"s":0},"code":[{"line":"x"},REPLACE,{"line":"y"},
           {"end":true,"stopKey":40},{"line":"z"},{"end":true,"stopKey":41}]ARCHIVE}}
        """#
        let menu = #"{"stopKey":30,"choices":[{"label":"A","target":2},{"label":"B","target":4}]}"#
        func parse(_ input:String) throws -> StoryIndex {
            try StoryIndex(story: JSONDecoder().decode(Story.self,from:Data(input.utf8)))
        }
        let old = fixture.replacingOccurrences(of:"REPLACE",with:menu).replacingOccurrences(of:"ARCHIVE",with:"")
        let current = fixture.replacingOccurrences(of:"REPLACE",with:#"{"target":4}"#)
            .replacingOccurrences(of:"ARCHIVE",with:",\"legacyMenus\":[\(menu)]")
        let index = try parse(current)
        try check(index.channelSamples.map(\.key) == ["harbor","bell"],"sound table order")
        try check(index.referenceClips.count == 1 && index.referenceClips["值班员"]?.key == "bell",
                  "match the channel to the actor rather than the printed speaker name")
        var previous = try ReaderCore(index:parse(old))
        try previous.advance()
        try check(previous.awaitingChoice,"archive source menu")
        let data = try JSONEncoder().encode(previous.snapshot())
        for choice in 0...1 {
            var updated = try ReaderCore(index:index)
            try updated.advance()
            try check(updated.current?.id == "z" && !updated.awaitingChoice,"fresh play follows score")
            try updated.restore(JSONDecoder().decode(Bookmark.self,from:data))
            try check(updated.awaitingChoice && updated.cursor.stopKey == 30,"restore retired menu")
            try updated.advance(choice:choice)
            try check(updated.current?.id == (choice == 0 ? "y" : "z"),"old menu retains destination")
        }
        for (from,to) in [(#""sampleChannel":1"#,#""sampleChannel":0"#),
                          (#""sampleChannel":1"#,#""sampleChannel":255"#),
                          (#""kind":"sample""#,#""kind":"take""#),
                          (#""stopKey":30"#,#""stopKey":41"#),
                          (#""target":2"#,#""target":6"#),
                          (#"{"end":true,"stopKey":41}"#,#"{"line":"z"}"#)] {
            let broken=current.replacingOccurrences(of:from,with:to)
            do { _ = try parse(broken); throw CheckError("accepted invalid sample or legacy cursor") }
            catch is ReaderError { }
        }
        var prefs=Preferences()
        prefs.useMarginText=true
        try check(prefs.frameOpacity==128.0/255 && prefs.buttonsOpacity==200.0/255 &&
                  prefs.borderOpacity==200.0/255 && prefs.graphicEffect,"authored opacity defaults")
        prefs.buttonsOpacity=0
        prefs.graphicEffect=false
        prefs.frameOpacity=0.2
        prefs.borderOpacity=0.7
        prefs.useMarginText=false
        try check(prefs.borderOpacity==200.0/255 && prefs.buttonsOpacity==200.0/255,"independent defaults")
        prefs.borderOpacity=0.4
        prefs.frameOpacity=0.6
        var saved=try JSONDecoder().decode(Preferences.self,from:JSONEncoder().encode(prefs))
        try saved.checkDocument(flags:[:])
        try check(saved.frameOpacity==0.6 && saved.borderOpacity==0.4,"overlay border survives reload")
        saved.useMarginText=true
        try check(saved.frameOpacity==0.2 && saved.borderOpacity==0.7 && saved.buttonsOpacity==0 &&
                  !saved.graphicEffect && !saved.reducedMotion,"independent plate, controls and effects")
        try saved.expanded(flags:[:]).checkDocument(flags:[:])
        try check(saved.controlsConcealed,"zero opacity removes invisible hit targets")
        saved.buttonsOpacity=15.0/255
        try check(saved.controlsConcealed,"source hidden threshold")
        saved.buttonsOpacity=16.0/255
        try check(!saved.controlsConcealed,"lowest visible button setting")
        saved.restorePlate()
        try check(saved.buttonsOpacity==200.0/255 && saved.borderOpacity==200.0/255 &&
                  saved.frameOpacity==128.0/255,"restore visible controls")
        saved.useMarginText=false
        try check(saved.borderOpacity==0.4 && saved.frameOpacity==0.6,"second layout retained")
        for steps in [100,255,1500,8000] {
            let range = steps > 255 ? 500.0...(500.0+Double(steps)) : 0.0...1
            let scale = GaugeScale(bounds:range,step:(range.upperBound-range.lowerBound)/Double(steps))
            for n in 0...steps {
                let value = range.lowerBound + Double(n)*scale.step
                try check(abs(scale.value(scale.fraction(value))-value)<1e-9,"drag and restore an exact slider step")
                if n<steps {
                    let partial = Float((Double(n)+0.8)/Double(steps))
                    try check(abs(scale.value(partial)-value)<1e-9,"truncate partial source ticks")
                }
            }
            try check(scale.tapped(at:40,start:10,end:70)==0.5 && scale.tapped(at:5,start:10,end:70)==0 &&
                      scale.tapped(at:73,start:10,end:70)==1 && scale.tapped(at:3,start:3,end:3)==nil,
                      "tapping the track uses the thumb center range")
            try check(scale.value(-0.01)==range.lowerBound && scale.value(1.01)==range.upperBound &&
                      scale.value(.nan)==range.lowerBound,"slider bounds")
        }
        for n in 0..<10 {
            try check(GaugeArt("reference-gain-\(n)")?.track=="gaugeChannel\(n)","channel track")
        }
        try check(GaugeArt("reference-gain--1")==nil && GaugeArt("form-reference-gain-8")==nil &&
                  GaugeArt("music-volume")?.thumb=="trackKnob" &&
                  GaugeArt("music-volume")?.endpoint(high:false)=="trackBarLeft" &&
                  GaugeArt("settings-music")?.endpoint(high:true)=="gaugeMusicRight" &&
                  GaugeArt("live-opacity-buttons")?.thumb=="liveThumb" &&
                  GaugeArt("text-interval")?.thumb=="gaugeThumb","source artwork selection")
        for bounds in [0.0...100,500.0...2000,500.0...8500] {
            let axis=IntervalControl(bounds:bounds)
            try check(axis.milliseconds(at:bounds.lowerBound)==bounds.upperBound &&
                      axis.milliseconds(at:bounds.upperBound)==bounds.lowerBound,"fast endpoint on right")
            for value in Int(bounds.lowerBound)...Int(bounds.upperBound) {
                let x=axis.position(for:Double(value))
                try check(axis.milliseconds(at:x+0.75)==Double(value),"source interval quantization")
            }
        }
        print("PASS: archived menu restores both destinations, bound samples and independent text borders")
    }

    static func testReaderButtons() throws {
        let commandNames=["save","load","qload","qsave","title","config","exit","picture","music",
                          "auto","skip","voice","back","jump","warp","rewind","cut"]
        for sidebar in [true,false] {
            let names=commandNames.map { ControlFrame.command($0,sidebar:sidebar) }
            try check(Set(names).count == 17 && names.allSatisfy { $0.hasPrefix("sidebar_")==sidebar },
                      "independent original command slots")
        }
        for columns in [1,3,4] {
            for mask in 0..<16 {
                let enabled=mask&1 != 0, selected=mask&2 != 0, down=mask&4 != 0, hover=mask&8 != 0
                let cell=ControlFrame.column(columns:columns,enabled:enabled,selected:selected,pressed:down,hover:hover)
                try check((0..<columns).contains(cell),"sheet column bounds")
                if columns==4 && (!enabled || selected) { try check(cell==3,"selected or disabled") }
                if columns>1 && enabled && !selected && down { try check(cell==1,"pressed frame") }
                if columns>1 && enabled && !selected && !down && hover { try check(cell==2,"hover frame") }
            }
        }
        for height:CGFloat in [80,180,220,264,300,700,.nan,.infinity] {
            for count in [0,1,5,6,7,8,56,113] {
                let scroll=FaceListMetrics(count:count,availableHeight:height)
                try check(scroll.capacity>=2 && scroll.capacity<=6,"bounded font viewport")
                try check(scroll.first(at:-3)==0 && scroll.first(at:scroll.viewport+1)==scroll.firstLimit,
                          "installed font endpoints")
                for row in 0...scroll.firstLimit {
                    let y=scroll.offset(row)
                    try check(y.isFinite && scroll.first(at:y+22)==row,"font position round trip")
                    try check(scroll.stepped(row,tap:y-1)==max(0,row-1) &&
                              scroll.stepped(row,tap:y+45)==min(scroll.firstLimit,row+1),
                              "step font list by one row")
                }
            }
        }
        let groups=ReaderCommandGroup.allCases
        for entry in groups.dropFirst() {
            try check(groups.filter { $0.includes(entry) } == [.all,entry],"menu categorisation")
            try check(entry.tab != nil && entry.frame != nil && (0..<9).contains(entry.blankRow),
                      "blank row of original command frame")
        }
        let edges=ReaderEdge.allCases.flatMap { [$0.key(pinned:false),$0.key(pinned:true)] }
        try check(Set(edges).count==9 && ReaderEdge.collapse.key(pinned:true)=="edgeCollapse",
                  "normal and fixed menu art")
        let a=SettingsHint(section:0,key:"sound",title:"声音",body:"音量")
        let b=SettingsHint(section:-1,key:"reset",title:"重置",body:"恢复默认设置")
        let bad=SettingsHint(section:7,key:"invalid",title:"界外",body:"")
        try check(SettingsHint.valid([a,b]) && SettingsHint.valid(nil) &&
                  !SettingsHint.valid([a,a]) && !SettingsHint.valid([bad]),"settings help bounds")
        try check(a.sourceLabel=="hintText_sound" && a.sourceControl=="hintControl_sound" &&
                  Set([a.sourceLabel,a.sourceControl,b.sourceLabel,b.sourceControl]).count == 4,
                  "help artwork lookup is independent of tab order and localization")
        try check(ControlFrame.preset("choice2",offset:0)=="preset_choice2_first" &&
                  ControlFrame.preset("choice1",offset:1)=="preset_choice1_second" &&
                  ControlFrame.preset("choice3",offset:-1)=="preset_choice3_ask" &&
                  ControlFrame.preset("choice5",offset:0)==nil, "original preset plates map visible offsets")
        let compact=CGRect(x:0,y:0,width:320,height:180)
        try check(!PanelViewport(compact,title:true).scrolls && PanelViewport(compact).scrolls &&
                  !PanelViewport(compact,interactive:false).scrolls,"title fits even with separate panel scroll sizing")
        try check(ConfirmationKind.overwrite.sourceDialog=="dlgOverwrite" &&
                  ConfirmationKind.delete.sourceDialog=="dlgDelete" &&
                  ConfirmationKind.title.sourceDialog=="dlgTitle" &&
                  ConfirmationKind.save.sourceDialog=="dialog_save" &&
                  ConfirmationKind.general.sourceDialog==nil &&
                  ConfirmationKind.warp.sourceDialog=="dialog_warp","original dialog selection")
    }

    static func testSilentPageWaits() throws {
        let input = #"""
        {"id":"example.lantern","start":"bay","scenes":[{"id":"bay","title":"Harbor",
          "routes":[{"id":"catalog-day","title":"Day","detail":"","count":3,"flags":{},"choices":{}}],
          "lines":[{"id":"a","zh":"A","voice":"day"},
                   {"id":"b","zh":"B","voice":"next","name":"Guide","bg":"Art/cloud.png",
                    "bgm":"theme","effect":"flash","se":"bell","waitBefore":{"canSkip":true,"stopEffect":true}},
                   {"id":"c","zh":"C","waitBefore":{"canSkip":false,"stopEffect":false}}]}],
          "flow":{"start":0,"entries":{"bay":0},
                  "code":[{"line":"a"},{"line":"b"},{"line":"c"},{"end":true}]}}
        """#
        let index = try StoryIndex(story:JSONDecoder().decode(Story.self,from:Data(input.utf8)))
        for recall in [false, true] {
            var reader = try ReaderCore(index:index)
            if recall { try reader.start(recall:"catalog-day",settings:[:]) }
            let prefs = Preferences()
            var skip = reader
            _ = try skip.next(choice:nil,preferences:prefs,skipping:true)
            try check(!skip.atWait && skip.current?.voice == "next", "skip permitted wait")
            _ = try skip.next(choice:nil,preferences:prefs,skipping:true)
            try check(skip.atWait && skip.current?.se == nil, "respect non-skippable wait")
            try check(reader.upcomingSpeech(prefs,limit:2).map(\.take) == ["next"],"preload next voice once")
            try reader.advance()
            guard reader.atWait, let wait = reader.current else { throw CheckError("silent stop") }
            try check(wait.zh.isEmpty && wait.voice == nil && wait.speaker.isEmpty &&
                      wait.effect == nil && wait.se == "" && wait.bgm == "theme", "only play authored wait controls")
            try check(reader.replayCue?.voice == "day" && reader.transcriptLine == nil,
                      "no early cue or blank transcript entry")
            let archive = try JSONEncoder().encode(reader.snapshot())
            let saved = try JSONDecoder().decode(Bookmark.self,from:archive)
            var restored = try ReaderCore(index:index)
            try restored.restore(saved)
            try check(restored.cursor == reader.cursor && restored.current?.voice == nil,"silent stop restored")
            try restored.advance()
            try check(restored.current?.voice == "next" && restored.current?.se == "bell" &&
                      restored.current?.effect == "flash" && !restored.atWait, "caption starts once after click")
            try check(FrameSpec(wait,flags:[:]) == FrameSpec(restored.current,flags:[:]),"same stage")
            var old = restored.snapshot()
            // Simulate a pre-wait save whose PC changed during an edit.
            var legacy = old.cursor
            legacy.pc = 0
            old = Bookmark(cursor:legacy,trail:[],timestamp:old.timestamp,title:"Bay",preview:"B")
            try reader.restore(old)
            try check(reader.cursor == restored.cursor && !reader.atWait, "old caption does not gain a wait")
            try restored.rewind(to:restored.trail.count-1)
            try check(restored.atWait && restored.replayCue?.voice == "day","rewind stops before voice")
            try restored.rewind(to:0)
            try check(restored.current?.id == "a" && !restored.atWait,"second rewind")
            var bad = restored.cursor
            bad.atWait = true
            do {
                try restored.restore(Bookmark(cursor:bad,trail:[],timestamp:Date(),title:"",preview:""))
                throw CheckError("invalid wait accepted")
            } catch ReaderError.outdated {}
            try check(!restored.atWait && restored.current?.id == "a","invalid wait preserves state")
        }
        print("PASS: silent waits, voice isolation, rewind, legacy saves, skip and replay")
    }

    static func testStageCommands() throws {
        let tone = StageCommand(kind:.color,color:0x2050a0,stepMS:20,holdMS:1000)
        var slow = tone
        slow.stepMS = 120
        guard let fast = StageSequence([tone],motion:true,allowPulse:true),
              let long = StageSequence([slow],motion:true,allowPulse:true) else {
            throw CheckError("color sequence")
        }
        try check(fast.duration == 1640 && long.duration == 4840,"per-title timing")
        for plan in [fast,long] {
            let ramp = plan.changeAt
            try check(plan.sample(milliseconds:0).opacity == 0,"clear first frame")
            try check(plan.sample(milliseconds:ramp-1).opacity < 1,"not opaque too early")
            try check(plan.sample(milliseconds:ramp).opacity == 1 &&
                      plan.sample(milliseconds:ramp+999).rgb == 0x2050a0, "full color hold")
            try check(plan.sample(milliseconds:plan.duration).opacity == 0,"uncovered last frame")
            for n in 0...16 {
                let begin = n * ramp / 16
                let end = ramp + 1000 + begin
                let up = plan.sample(milliseconds:begin).opacity
                let down = plan.sample(milliseconds:end).opacity
                try check(abs(up+down-1) < 0.00001 && (0...1).contains(up),"complementary ramps")
            }
        }
        let chain = [StageCommand(kind:.blackout,color:0,holdMS:450),
                     StageCommand(kind:.fadeIn,color:0,holdMS:350)]
        let joined = StageSequence(chain,motion:true,allowPulse:true)!
        try check(joined.duration==1440 && joined.changeAt==320,"blackout with hidden redraw")
        try check((320...1120).allSatisfy { joined.sample(milliseconds:$0).opacity == 1 },"no gap in cover")
        try check(StageSequence(chain,motion:false,allowPulse:true)==nil,"reduce motion")
        let flashes = [StageCommand(kind:.flash,count:4),StageCommand(kind:.quake,holdMS:500)]
        let muted = StageSequence(flashes,motion:true,allowPulse:false)!
        try check(muted.duration==905 && muted.sample(milliseconds:75).opacity==0,"flash cooldown preserves time")
        let still = muted.sample(milliseconds:454)
        let early = muted.sample(milliseconds:455), late = muted.sample(milliseconds:499)
        try check(still.dx == 0 && still.dy == 0 && early.dx == late.dx && early.dy == late.dy
                  && (-30...0).contains(early.dx) && (-30...0).contains(early.dy),
                  "quake starts on original timer tick and holds between samples")
        try check(StageSequence(flashes,motion:true,allowPulse:true,graphicEffect:false)==nil,
                  "disabled flash and shake do not delay dialogue")
        let mixed=StageSequence(chain+flashes+[StageCommand(kind:.hold,holdMS:321)],
                                motion:true,allowPulse:true,graphicEffect:false)!
        try check(mixed.duration==1761 && mixed.commands.count==3 &&
                  mixed.changeAt==320 && mixed.sample(milliseconds:900).opacity==1,
                  "preserve blackout, fade and explicit wait with flash off")
        let poses = try JSONDecoder().decode([StageCommand].self,from:Data(#"""
        [{"kind":"hold","holdMS":16},{"kind":"fade","holdMS":100,"frame":{"bg":"Art/set.png",
          "layers":[{"path":"Art/a.png","tests":[{"flag":1,"op":"==","value":2}]},{"path":"Art/b.png","x":100}]}},
         {"kind":"hold","holdMS":100},{"kind":"fade","holdMS":100,"frame":{"bg":"Art/set.png"}},
         {"kind":"fade","holdMS":100},{"kind":"hold","holdMS":60}]
        """#.utf8))
        let posesA = StageSequence(poses,motion:true,allowPulse:true,flags:[1:2])!
        let posesB = StageSequence(poses,motion:true,allowPulse:true,flags:[:])!
        try check(!posesA.hasOverlay && posesA.changes.map(\.at)==[16,216,316] &&
                  posesA.duration==476,"empty-slot waits are preserved without a live overlay")
        try check(posesA.changes.first?.picture?.layers.map(\.path)==["Art/a.png","Art/b.png"] &&
                  posesA.changes.first?.picture?.layers.first?.tests==nil &&
                  posesB.changes.first?.picture?.layers.map(\.path)==["Art/b.png"],"flagged pose resolution")
        try check(posesA.changes[1].picture?.layers.isEmpty==true &&
                  posesA.changes[2].picture==nil,"intermediate background and final pose")
        try check(posesA.changes[0].remainingFade(at:66)==50 &&
                  posesA.changes[0].remainingFade(at:116)==0,"late textures cannot extend authored fade")
        var reveal = chain[1]
        reveal.frame = poses[1].frame
        let covered = StageSequence([chain[0],StageCommand(kind:.hold,holdMS:150),reveal,poses[4]],
                                    motion:true,allowPulse:true)!
        try check(covered.changes.map(\.at)==[320,1590] &&
                  covered.changes.first?.picture?.bg=="Art/set.png" &&
                  covered.sample(milliseconds:840).opacity==1,"hidden intermediate draw is never uncovered early")
        let instant = StageSequence([StageCommand(kind:.blackout,holdMS:416),StageCommand(kind:.fade,holdMS:100)],
                                    motion:true,allowPulse:true)!
        try check(instant.changes.map(\.at)==[320,736] && instant.duration==836 &&
                  instant.changes.first?.picture?.screenColor==0 &&
                  instant.changes.last?.fade==100 && instant.changes.last?.picture==nil &&
                  instant.sample(milliseconds:735).opacity==1 && instant.sample(milliseconds:736).opacity==0,
                  "instant release retains the following fade from black")
        let attachedToWait = StageCommand(kind:.hold,holdMS:100,frame:poses[1].frame)
        try check(!attachedToWait.valid,"frames cannot be bound to a wait")
        let invalidCue = StageCommand(kind:.fade,frame:StageFrame(bg:"Art/../x.png",layers:nil))
        try check(!invalidCue.valid,"reject invalid intermediate image path")
        let json = #"""
        {"id":"example.lantern","start":"bay","scenes":[{"id":"bay","title":"Harbor",
          "lines":[{"id":"a","zh":"A"},{"id":"b","zh":"B"},{"id":"c","zh":"C","effect":"fade",
          "transitions":[{"kind":"fadeIn","from":["a"],"flag":7,"value":1},
                         {"kind":"color","from":["b"],"color":255}]}]}],
          "flow":{"start":0,"entries":{"bay":0},"code":[{"line":"a"},{"choices":[
          {"label":"yes","target":2},{"label":"no","target":3}],"stopKey":55},
          {"line":"b"},{"line":"c"},{"end":true}]}}
        """#
        let index=try StoryIndex(story:JSONDecoder().decode(Story.self,from:Data(json.utf8)))
        var reader=try ReaderCore(index:index)
        for value in [0,1] {
            try reader.start(at:0,flags:[7:value])
            try reader.advance()
            try reader.advance(choice:1)
            try check(reader.transitionCommands.map(\.kind)==(value == 1 ? [.fadeIn] : []),"route and flag")
            try reader.rewind(to:1)
            try reader.advance(choice:0)
            try reader.advance()
            try check(reader.transitionCommands.map(\.kind)==[.color],"intermediate predecessor")
            let save = reader.snapshot()
            try reader.start(at:3,flags:[7:value])
            try check(reader.transitionCommands.isEmpty,"direct entry ignores predecessor-only motion")
            try reader.restore(save)
            try check(reader.transitionCommands.map(\.kind)==[.color],"resume origin")
        }
        let invalid=json.replacingOccurrences(of:#""from":["a"]"#,with:#""from":["lost"]"#)
        do {
            _ = try StoryIndex(story:JSONDecoder().decode(Story.self,from:Data(invalid.utf8)))
            throw CheckError("unknown predecessor")
        } catch ReaderError.line { }
        let direct = #"""
        {"id":"sample.visits","start":"a","scenes":[
          {"id":"a","title":"A","lines":[{"id":"a.1","zh":"One","transitions":[
            {"kind":"fade","direct":true,"catalog":true},{"kind":"quake","catalog":false}]}]},
          {"id":"b","title":"B","lines":[{"id":"b.1","zh":"Two","transitions":[
            {"kind":"fadeIn","from":["a.1"]},{"kind":"blackout","bridge":true,"from":["a.1"]},
            {"kind":"hold","holdMS":16,"direct":true}]}],"closing":{"b.1":{"kind":"blackout","holdMS":0}}}],
          "flow":{"start":0,"entries":{"a":0,"b":1},"code":[{"line":"a.1"},{"line":"b.1"},{"end":true}]}}
        """#
        let alternate=try StoryIndex(story:JSONDecoder().decode(Story.self,from:Data(direct.utf8)))
        var book=try ReaderCore(index:alternate)
        try book.start(at:0)
        try check(book.transitionCommands.map(\.kind)==[.quake],"normal entrance")
        try book.advance()
        try check(book.transitionCommands.map(\.kind)==[.fadeIn],"ordinary chapter boundary")
        try book.start(chapter:"a")
        try check(book.transitionCommands.map(\.kind)==[.fade],"directory starts independently")
        try book.advance()
        try check(book.transitionCommands.map(\.kind)==[.blackout],"first adjacent crossing uses bridge")
        let crossed = book.snapshot()
        try book.start(chapter:"b")
        try check(book.transitionCommands.map(\.kind)==[.hold],"direct entry skips prior-only cues")
        try book.restore(crossed)
        try check(book.transitionCommands.map(\.kind)==[.blackout] && book.closingCommand==nil,
                  "bridge state round-trips without closing over the last caption")
        try book.advance()
        try check(book.finished && book.closingCommand?.duration==320,"terminal fade only on exit")
        print("PASS: color ramps, persistent covers, route-specific motion, skip and flash protection")
    }

    static func testStageAudio() throws {
        typealias Route=StageSoundRoute
        let timed = #"""
        {"id":"sample.clock","start":"a","scenes":[
          {"id":"a","title":"A","lines":[{"id":"a.1","zh":"A","bgm":"room",
           "stageSounds":[{"mode":"story","from":[],"durationMS":0,"cues":[{"atMS":0,"op":"playbgm"}]}]}]},
          {"id":"b","title":"B","lines":[{"id":"b.1","zh":"B","bgm":"next","se":"bell","stageSounds":[
            {"mode":"story","from":["a.1"],"durationMS":550,"reducedDurationMS":400,"cues":[
              {"atMS":0,"op":"playse"},{"atMS":366,"op":"stopse"},
              {"atMS":450,"reducedMS":400,"op":"stopbgm"},{"atMS":450,"reducedMS":400,"op":"playbgm"}]},
            {"mode":"bridge","from":["a.1"],"durationMS":300,"cues":[{"atMS":300,"op":"stopse"}]},
            {"mode":"catalog","from":[],"durationMS":620,"cues":[{"atMS":620,"op":"stopse"}]}]}]}],
          "flow":{"start":0,"entries":{"a":0,"b":1},"code":[{"line":"a.1"},{"line":"b.1"},{"end":true}]}}
        """#
        func prepare(_ raw:String) throws -> ReaderCore {
            let story=try JSONDecoder().decode(Story.self,from:Data(raw.utf8))
            return try ReaderCore(index:StoryIndex(story:story))
        }
        var book=try prepare(timed)
        try book.start(at:0)
        guard var direct=book.transitionSounds(effects:true,delay:0) else { throw CheckError("cold opening") }
        try check(direct.finish() == [.playbgm] && direct.finish().isEmpty,"opening without animation")
        try book.advance()
        guard var music=book.transitionSounds(effects:true,delay:0),
              var shorter=book.transitionSounds(effects:false,delay:32) else { throw CheckError("routing") }
        try check(music.score=="room" && music.duration==550 && music.controlsMusic && music.controlsEffect,"previous score")
        try check(music.deadlines(merging:[100,366,100])==[100,366,450],"merged visual and sound clock")
        var skipped=music
        try check(music.take(through:0)==[.playse] && music.take(through:365).isEmpty,"once before the caption")
        try check(music.take(through:366)==[.stopse] && music.take(through:366).isEmpty,"stop exactly once")
        try check(music.take(through:450)==[.stopbgm,.playbgm] && music.score=="next","same instant ordering")
        try check(music.finish().isEmpty && book.current?.captionEffect=="","no repeat from a bookmark")
        try check(skipped.finish()==[.stopse,.stopbgm,.playbgm] && skipped.finish().isEmpty,"no skipped burst of effect")
        try check(shorter.duration==432 && shorter.deadlines(merging:[])==[32,398],"reduced with recall delay")
        try check(shorter.take(through:31).isEmpty && shorter.take(through:32)==[.playse],"delayed first effect")
        try check(shorter.finish()==[.stopse,.stopbgm,.playbgm],"tapping during playback still stops it")
        try book.start(chapter:"a")
        try check(book.transitionSounds(effects:true,delay:0)==nil,"no fallback to a different route")
        try book.advance()
        let crossed=book.snapshot()
        try check(book.transitionSounds(effects:true,delay:0)?.duration==300,"independent chapter bridge")
        try book.start(chapter:"b")
        try check(book.transitionSounds(effects:true,delay:0)?.duration==620,"cold directory opening")
        try book.restore(crossed)
        try check(book.transitionSounds(effects:true,delay:0)?.duration==300,"resumed chapter bridge")
        try book.advance()
        try check(book.transitionSounds(effects:true,delay:0)==nil,"no audio on a final stop")
        for (find,replace) in [
            (#""from":["a.1"]"#,#""from":["gone"]"#),
            (#""from":["a.1"]"#,#""from":["a.1","a.1"]"#),
            (#""se":"bell","#,""),
            (#""atMS":366"#,#""atMS":-1"#),
            (#""atMS":366"#,#""atMS":451"#),
            (#""reducedMS":400"#,#""reducedMS":401"#),
            (#""mode":"bridge""#,#""mode":"story""#),
            (#""mode":"bridge","from":["a.1"]"#,#""mode":"bridge","from":[]"#)
        ] {
            let changed=timed.replacingOccurrences(of:find,with:replace)
            try check(changed != timed,"invalid fixture actually changed")
            do {
                _ = try prepare(changed)
                throw CheckError("accepted invalid audio route")
            } catch ReaderError.line { }
        }
        print("PASS: timed stage music, short effects, skip, restore, catalog and bridge")
    }

    static func main() throws {
        try testStageCommands()
        try testStageAudio()
        try testReaderButtons()
        try testSilentPageWaits()
        try testChapterDirectory()
        try testArchivedChoicesAndSamples()
        try testGalleryDetails()
        try testLandscapeTargets()
        try testRendererOptions()
        try testMediaExtensions()
        try testInsertPlayback()
        let sample = try InterfaceDemo.sample()
        try testRecalls(sample)
        var reader = try ReaderCore(index: sample)
        try check(reader.current?.id == "a.1", "start")
        try check(reader.current?.secondary(in: .both) != nil, "bilingual")
        try reader.advance()
        try reader.advance()
        try reader.advance()
        try check(reader.choices.count == 2, "branch")
        let before = reader.snapshot()
        try reader.advance(choice: 1)
        try check(reader.current?.id == "c.1", "second branch")
        let after = reader.snapshot()
        try reader.restore(after)
        try reader.rewind(to: reader.trail.count-1)
        try check(reader.awaitingChoice && reader.cursor == before.cursor, "back lands on a live choice")
        try reader.advance(choice:0)
        try check(reader.current?.id == "b.1", "different branch after moving back")
        try reader.restore(after)
        try reader.advance()
        try check(reader.finished, "ending")
        try reader.restore(before)
        try reader.advance(choice: 0)
        try check(reader.current?.id == "b.1", "first branch after loading")
        try reader.rewind(to: 1)
        try check(reader.current?.id == "a.2", "rewind")
        try check(reader.trail.count == 1, "pruned timeline")
        try runProgram()
        try testNavigationAndPatch()
        try testInstaller(save: before)
        let f=FrameSpec(background:"A"), g=FrameSpec(background:"B")
        let album=[f,f,f,g,g]
        try check(PlateNavigation.next(in:album,from:0,step:1,skipExpressions:true)==3,"skip expression variants")
        try check(PlateNavigation.next(in:album,from:4,step:-1,skipExpressions:true)==2,"back across expression variants")
        try check(PlateNavigation.next(in:album,from:0,step:-1,skipExpressions:false)==nil,"no negative gallery index")
        try testSaveBank(before)
        try testDocuments(sample, sample: before)
        try testMissingChapter()
        try testPitch()
        try testVoiceWindow()
        print("PASS: paths, imports, rollback, voice fallback, saves, subtitles and branching")
        if CommandLine.arguments.count == 4, CommandLine.arguments[1]=="--compat" {
            func index(_ arg: String) throws -> StoryIndex {
                let raw = try Data(contentsOf:URL(fileURLWithPath:arg),options:.mappedIfSafe)
                return try StoryIndex(story:JSONDecoder().decode(Story.self, from:raw))
            }
            try testMigration(index(CommandLine.arguments[2]), index(CommandLine.arguments[3]))
            return
        }
        let detailed = CommandLine.arguments.dropFirst().first == "--routes"
        for arg in CommandLine.arguments.dropFirst(detailed ? 2 : 1) {
            let data = try Data(contentsOf: URL(fileURLWithPath: arg), options: .mappedIfSafe)
            let index = try StoryIndex(story: JSONDecoder().decode(Story.self, from: data))
            try exercise(index)
            if detailed { try verifyRoutes(index, source:URL(fileURLWithPath:arg)) }
        }
    }

    static func testInsertPlayback() throws {
        let json = #"""
        {"id":"org.example.stars","start":"dusk","scenes":[{"id":"dusk","title":"Dusk","lines":[
          {"id":"d.1","zh":"风","bg":"Art/cloud.png"},
          {"id":"d.2","zh":"晴","bg":"Art/sky.png",
           "insert":{"flag":42,"steps":[
              {"milliseconds":1000,"layers":[{"path":"Art/cloud.png"},{"path":"Art/spark.png"}]},
              {"milliseconds":2000,"layers":[{"path":"Art/cloud.png"},{"path":"Art/moon.png"}]}]}}
        ]}],"theme":{"insertPlans":{"d.2":{"numbered":1,"tp":true,"prefix":1,"previousID":"d.1"}}}}
        """#
        func index(_ text:String) throws -> StoryIndex {
            try StoryIndex(story:JSONDecoder().decode(Story.self,from:Data(text.utf8)))
        }
        let book=try index(json)
        guard let line=book.line("d.2"), let sequence=line.insert,
              let plan=book.story.theme?.insertPlans?[line.id] else { throw CheckError("overlay controls") }
        let base=FrameSpec(book.line(plan.previousID),flags:[:])
        let source=Cursor(pc:0,lineID:"d.1")
        func begin(_ resume:Int?, enabled:Bool=true) -> InsertPlayback? {
            InsertPlayback(plan:plan,sequence:sequence,origin:source,base:base,
                           flags:[42:enabled ? 1:0],motion:true,resuming:resume)
        }
        guard var show=begin(nil) else { throw CheckError("overlay timeline") }
        try check(begin(2)==nil && begin(-1)==nil && begin(0,enabled:false)==nil,"honor the feature flag and save bounds")
        let phases=show.timeline.phases
        try check(phases.count==20 && phases.prefix(8).map(\.shade)==[16,32,48,64,80,96,112,128] &&
                  phases[10..<18].map(\.shade)==[112,96,80,64,48,32,16,0],"eight-step exposure in both directions")
        let numeric=phases[8]
        try check(phases[9].step==nil && phases[9].shade==128 &&
                  phases[9].duration(interval:500,automatic:false,skipping:false)==850,
                  "retain the clear step and its original delay")
        try check(!numeric.acceptsTap(elapsed:349) && numeric.acceptsTap(elapsed:350) &&
                  !phases[0].acceptsTap(elapsed:20),"do not consume taps in a non-skippable ramp")
        try check(phases[18].duration(interval:1000,automatic:false,skipping:false)==nil &&
                  phases[18].duration(interval:1000,automatic:true,skipping:false)==1350 &&
                  phases[18].duration(interval:2000,automatic:false,skipping:true)==550 &&
                  phases[19].duration(interval:1000,automatic:false,skipping:false)==350,"hold until tap or timer")
        let total=phases.compactMap { $0.duration(interval:1000,automatic:true,skipping:false) }.reduce(0,+)
        try check(total==4720,"two ramps, full image hold, clear hold, final image and fade-out")
        let clear=RenderPlan(show.frame,canvas:.standard)
        try check(clear.shadeOpacity==16 && clear.shadeBefore==clear.items.count,"render mask when no overlay is present")
        for i in 1...8 { show.increment(at:Double(i)) }
        let first=RenderPlan(show.frame,canvas:.standard)
        try check(first.shadeBefore==1 && first.shadeOpacity==128 &&
                  first.items.map(\.path)==["Art/cloud.png","Art/spark.png"],"original background appears exactly once")
        show.pause(at:8.125)
        show.resume(at:150)
        try check(show.remainingFade(at:150)==225,"background suspension does not consume the fade")
        show.increment(at:151)
        try check(show.frame.shadeBefore==1 && show.frame.layers.isEmpty,"clear to the dimmed prior composition")
        guard let restored=begin(1) else { throw CheckError("saved overlay") }
        try check(restored.phase?.hold == .tap && restored.frame.bg=="Art/cloud.png" &&
                  restored.frame.shadeBefore==nil && restored.frame.layers.map(\.path)==["Art/moon.png"],
                  "resume the transparent overlay without another background")
        let only=InsertTimeline(plan:InsertPlan(numbered:0,tp:true,prefix:0),motion:true)
        let reduced=InsertTimeline(plan:plan,motion:false)
        try check(only.phases.count==2 && only.phases.first?.hold == .tap && reduced.phases.count==4 &&
                  reduced.phases.allSatisfy({$0.fade==0}),"avoid extra clear stages while preserving the authored steps")
        let saved=Bookmark(cursor:Cursor(pc:1,lineID:line.id),trail:[source],timestamp:Date(),
                           title:"Dusk",preview:"Wind",insertPosition:1)
        let read=try JSONDecoder().decode(Bookmark.self,from:JSONEncoder().encode(saved))
        try check(read.shortRecord.insertPosition==1,"save record and compact index both retain the overlay marker")
        for (key,bad) in [(#""numbered":1"#,#""numbered":2"#),(#""prefix":1"#,#""prefix":2"#),
                          (#""previousID":"d.1""#,#""previousID":"lost""#)] {
            try check((try? index(json.replacingOccurrences(of:key,with:bad)))==nil,"reject inconsistent overlay metadata")
        }
        print("PASS: original overlay timing, exposure, speech boundaries and resumable positions")
    }

    static func testGalleryCollection(using sample: String) throws {
        let sprites = ["galleryPending"] + (0..<20).flatMap { ["galleryClosed_\($0)", "galleryCounter_\($0)"] }
        let names = sprites.map { "\"\($0)\":\"Art/\($0).png\"," }.joined()
        let counters = #"""
        "progress":[
          {"position":0,"groups":[{"key":"0000000000000000","indices":[0]},
                                    {"key":"1111111111111111","indices":[1,1]}]},
          {"position":19,"groups":[{"key":"2222222222222222","indices":[2]}]}],
        """#
        let rules = #"""
        "pictureMarks":{
           "q.1":{"regular":"0000000000000000"},
           "q.2":{"regular":"1111111111111111","flag":21,"value":1,"matching":"2222222222222222"}},
        """#
        let data = sample.replacingOccurrences(of:#""sprites":{"#,with:#""sprites":{"#+names)
            .replacingOccurrences(of:#""cells":"#,with:rules + #""cells":"#)
            .replacingOccurrences(of:#""cards":"#,with:counters + #""cards":"#)
        func decode(_ input: String) throws -> StoryIndex {
            try StoryIndex(story:JSONDecoder().decode(Story.self,from:Data(input.utf8)))
        }
        let index=try decode(data)
        guard let atlas=index.story.theme?.controls, let card=atlas.pictures?.first,
              let plates=index.story.theme?.pictures else { throw CheckError("collection missing") }
        let first="@picture.0000000000000000", last="@picture.2222222222222222"
        let middle="@picture.1111111111111111"
        let saved=GalleryLedger.recover(index,read:["q.1","q.2"],history:["alt:q.2"],saved:[])
        try check(saved==[GalleryLedger.migrated,first,last],"legacy gallery flags preserve one visited variant")
        try check(GalleryLedger.recover(index,read:["q.2"],history:[],saved:[])==[GalleryLedger.migrated],
                  "missing branch history never grants an unverified picture")
        try check(GalleryLedger.recover(index,read:["q.2"],history:["base:q.2"],saved:saved).isEmpty,
                  "later replays do not migrate twice")
        var engine=try ReaderCore(index:index)
        try check(engine.pictureMarker==first,"first visible page grant")
        try engine.advance(choice:nil)
        try check(engine.pictureMarker==middle,"next visible page grant")
        guard let grid=GalleryPage(card,catalogue:plates,flags:[:],collected:[middle,last],unavailable:"Art/locked.png"),
              let closed=GalleryPage(card,catalogue:plates,flags:[:],collected:[],unavailable:"Art/locked.png")
        else { throw CheckError("collection grid missing") }
        try check(closed.frames.allSatisfy { $0.bg=="Art/locked.png" && $0.layers.isEmpty } && closed.starts.isEmpty,
                  "new profile displays original locked artwork only")
        try check(grid.cells.map(\.position)==[0,19] && grid.starts==[1,3] &&
                  grid.cells[0].collected==2 && grid.cells[0].pages.count==3 &&
                  grid.frames[1]==grid.frames[2],"stable source gaps, group grants and duplicate ordinals")
        try check(grid.jump("１",from:1)==0 && grid.jump("０",from:1)==0 && grid.jump("999",from:1)==2 &&
                  grid.jump("1",from:3)==3 && grid.jump("-1",from:1)==nil,"manual jump is local to the selected card")
        let cursor=PlateNavigation.Cursor(page:1,detail:0)
        try check(grid.next(cursor,step:-1,skip:false)==nil &&
                  grid.next(cursor,step:1,skip:false)?.page==2 &&
                  grid.next(cursor,step:1,skip:true)==nil,
                  "normal stepping skips locked pages and group jumps preserve card boundaries")
        guard let opened=GalleryPage(card,catalogue:plates,flags:[:],collected:[first,middle,last],
                                     unavailable:"Art/locked.png"),
              let tailLocked=GalleryPage(card,catalogue:plates,flags:[:],collected:[first],
                                         unavailable:"Art/locked.png") else { throw CheckError("group membership") }
        try check(tailLocked.next(.init(page:2,detail:0),step:1,skip:false)?.page==0 &&
                  grid.next(.init(page:0,detail:0),step:-1,skip:false)?.page==1 &&
                  closed.next(.init(page:0,detail:0),step:1,skip:false)==nil &&
                  tailLocked.next(.init(page:2,detail:Int.max),step:1,skip:false)==nil,
                  "locked edge searches return to the nearest unlocked page on the same card")
        try check(tailLocked.jump("88",from:0)==2 && !tailLocked.available.contains(2) &&
                  opened.next(.init(page:0,detail:0),step:1,skip:true)?.page==1 &&
                  opened.next(.init(page:2,detail:0),step:-1,skip:true)?.page==0 &&
                  opened.next(.init(page:3,detail:0),step:-1,skip:true)==nil,
                  "out-of-range numbers clamp before display and group jumps stay on one card")
        for (key,replacement) in [(#""position":19"#,#""position":0"#),
                                  (#""position":19"#,#""position":20"#),
                                  (#""indices":[1,1]"#,#""indices":[0,1]"#),
                                  (#""q.2":{"regular""#,#""unknown":{"regular""#),
                                  (#""galleryCounter_12":"#,#""invalid":"#),
                                  (#""matching":"2222222222222222""#,#""matching":"1111111111111111""#)] {
            let changed=data.replacingOccurrences(of:key,with:replacement)
            try check(changed != data && (try? decode(changed)) == nil,"rejected invalid original gallery bindings")
        }
        print("PASS: collection migration, original cells and counters, direction and direct jumps")
    }

    static func testMediaExtensions() throws {
        let data = #"""
        {
          "id":"org.example.river","start":"quay",
          "theme":{"style":"original","sprites":{"staff":"Art/main.png","splash1":"Art/welcome.png",
                   "galleryGroup_0":"Art/group.png","galleryDone":"Art/complete.png","standingGroup_0":"Art/cast.png"},
                   "controls":{"cells":{"galleryGroup_0":3,"galleryDone":3,"standingGroup_0":1},
                     "alternatives":{"galleryGroup_0":{"slot":"galleryDone","flag":7}},
                     "unlocks":[{"flag":7,"from":"q.1","to":"q.2"}],
                     "standing":[{"normal":[{"actorIndex":0,"poseIndex":0}],"large":[]}],
                     "standingExpressions":[[0]],"standingBackgrounds":[[1],[0]],
                     "pictures":[{"title":"Water","slot":"galleryGroup_0","cards":[[0,1],[2]]}]},
                   "backdrops":["Art/sky.png","Art/cloud.png"],
                   "presentation":{"fadeMS":320,"openingMS":[4000],"creditsMS":[6000],
                     "creditEdges":{"q.1":["q.2"]},"creditEndKeys":{}},
                   "creditPages":["staff"],"standingShift":0.1875,"centreFront":false,
                   "sourceLayers":["Art/glint.png"],"sharedGalleryFlags":[99],
                   "sourceLayerIndex":{"Art/glint.png":"Art/glint-small.png"},
                   "sourceLayerOriginals":{"Art/glint.png":"Art/glint-icc.png"},
                   "archiveCards":[{"title":"Day","group":"Pier","path":"Art/past.png","width":201,"height":113}],
                   "pictureIndex":{"Art/old.png":"Art/old-index.png","Art/current.png":"Art/new-index.png"},
                   "galleryToggles":[{"flag":25,"label":"光影","enabled":false}],
                   "pictures":[{"bg":"Art/old.png","layers":[{"path":"Art/sun.png","tests":[{"flag":99,"op":"==","value":0}]}]},
                               {"bg":"Art/old.png"},{"bg":"Art/current.png"}],
                   "intro":{"path":"Movie/demo.mp4","cues":[
                      {"start":0.5,"end":1.6,"text":"Sea"},
                      {"start":1.6,"end":8,"text":"River"}]},
                   "cover":{"top":0.566,"width":0.542,"caption":0.526,"left":0.034375},
                   "cast":[{"name":"Coast","poses":[{"name":"Day","path":"Art/day.png"}],
                            "faces":[{"name":"Rain","path":"Art/rain.png","preview":"Art/preview.png",
                                     "posePreviews":{"0":"Art/rain-small.png"}}]}]},
          "toggles":[{"flag":99,"label":"Rain","enabled":true}],
          "scenes":[{"id":"quay","title":"Pier","lines":[
             {"id":"q.1","zh":"渡口","name":"陌生人","voice":"one","voiceRole":"记录员","bg":"Art/base.png",
              "layers":[{"path":"Art/rain.png","tests":[{"flag":99,"op":"==","value":1},{"flag":25,"op":"!=","value":1}]},
                        {"path":"Art/sun.png","tests":[{"flag":99,"op":"==","value":0}]}],
              "insert":{"flag":99,"steps":[{"milliseconds":100,"layers":[{"path":"Art/waves.png"}]}]}},
             {"id":"q.2","zh":"天色","bg":"Art/shore.png","variant":{"flag":21,"value":1,"bg":"Art/storm.png"}}]}]
        }
        """#
        let story = try JSONDecoder().decode(Story.self,from:Data(data.utf8))
        let index = try StoryIndex(story:story)
        try testGalleryCollection(using:data)
        guard let theme = story.theme, let film = theme.intro,
              let scene = index.line("q.1"), let set = theme.cast?.first else { throw CheckError("new media") }
        try check(scene.speaker=="陌生人" && index.speakers==["记录员"],"preserve an alias without changing actor settings")
        try check(film.valid && film.caption(at:0) == nil && film.caption(at:0.5) == "Sea", "caption start")
        try check(film.caption(at:1.6) == "River" && film.caption(at:8) == nil, "caption exclusive end")
        try check(!MediaPaths.validFilm("Movie/../clip.mp4") && !MediaPaths.validFilm("Movie/a.mov"),"movie safety")
        try check(set.frame(background:nil,pose:0,face:0).layers.map(\.path) == ["Art/day.png","Art/rain.png"],"portrait order")
        for h in [320,360,375,402,430,503,540,680,834,1024] {
            let layout = StageLayout(CGSize(width:CGFloat(h)*16/9,height:CGFloat(h)))
            for count in 5...6 {
                for inset in [0.0,8,21,34] {
                    for profile in [theme.cover,nil] {
                        let safe = CoverGrid(layout,profile:profile,entries:count,bottomInset:CGFloat(inset))
                        let rows = CGFloat((count+safe.columns-1)/safe.columns)
                        try check(safe.guideHeight>=44 && safe.guideY+safe.guideHeight/2<=layout.height-CGFloat(inset) &&
                                  safe.y+rows*safe.row<=layout.height-CGFloat(inset),"home gesture clearance at title")
                    }
                }
                let grid = CoverGrid(layout,profile:theme.cover,entries:count)
                let rows = CGFloat((count+grid.columns-1)/grid.columns)
                try check(grid.row >= 44 && grid.y+rows*grid.row <= layout.height,"menu touch and fit")
                try check(grid.buttonWidth >= 90 && grid.x + grid.width <= layout.width,"menu width")
                try check(grid.y>grid.captionY && grid.captionY>=layout.height*0.49,"title clearance")
            }
        }
        var board=PortraitBoard()
        board.active=0
        board.move(.actor,count:1,by:1)
        board.active=2
        board.choose(.actor,0)
        let composed=board.frame(cast:[set],backdrops:["Art/sky.png"],canvas:.standard)
        try check(composed.layers.map(\.x)==[-320,-320,320,320,0,0],"three positions")
        let shifted = board.frame(cast:[set],backdrops:[],canvas:.standard,shift:theme.standingShift ?? 0)
        try check(shifted.layers.map(\.x)==[-240,-240,240,240,0,0] && theme.centreFront == false,"book-specific positions")
        var preferences = Preferences()
        preferences.toggles[25] = true
        try check(preferences.initialFlags(story.toggles)[25] == nil, "gallery overrides cannot enter the story")
        try check(preferences.initialFlags(story.catalogueSwitches)[25] == 1, "gallery-only preview")
        try check(story.documentSwitches.count == 2 && story.catalogueSwitches.map(\.flag) == [99,25], "gallery switch export")
        try check(index.album(3,read:[],history:[],settings:[:]).first?.bg == "Art/glint.png", "isolated original layers")
        let originals=index.album(3,read:[],history:[],settings:[:],sourceGroup:"Pier")
        try check(originals.count==1 && originals.first?.bg=="Art/past.png","keep original version separate")
        try check(index.album(3,read:[],history:[],settings:[:],sourceGroup:"lost").isEmpty,"unknown original section")
        try check(theme.archiveCards?.first?.canvas==CanvasSpec(width:201,height:113),"native standalone dimensions")
        try check(set.facePreview(0,pose:0)=="Art/rain-small.png" && set.facePreview(0,pose:1)=="Art/preview.png" &&
                  set.facePreview(1,pose:0)==nil,"pose-specific preview and default sample")
        guard let atlas=theme.controls, let card=atlas.pictures?.first, let credits=theme.presentation,
              let unlock=atlas.unlocks?.first, let pose=atlas.standing?.first?.normal.first,
              let catalogue=theme.pictures else { throw CheckError("missing control examples") }
        let a = Cursor(pc:0,lineID:"q.1")
        let b = Cursor(pc:1,lineID:"q.2")
        var paused=a
        paused.atWait=true
        var standalone=a
        standalone.separateEntry=true
        try check(credits.duration(opening:true)==4320 && credits.duration(opening:false)==6640,
                  "opening leaves the last card visible and credits fade out completely")
        try check(credits.crosses(a,b) && !credits.crosses(b,a) && !credits.crosses(paused,b),
                  "credits only at the directed edge")
        try check(unlock.marker=="@control.7" && unlock.matches(a,b) && !unlock.matches(standalone,b) &&
                  !unlock.matches(paused,b) && !unlock.matches(a,a),"only direct story progress unlocks an alternate")
        try check(atlas.key(card.slot,with:[])==card.slot && atlas.key(card.slot,with:[7])=="galleryDone",
                  "independent alternate sprite")
        let day = PlateNavigation.sourceAlbum(card,in:catalogue,flags:[99:0])
        let rain = PlateNavigation.sourceAlbum(card,in:catalogue,flags:[99:1])
        try check(day.starts==[0,2] && rain.starts==[0,1] && day.frames.count==3 && rain.frames.count==2 &&
                  rain.frames[1].bg=="Art/current.png","rebuild starts after variants merge inside a card")
        var setup=PortraitSetup(centreFront:false)
        setup.next()
        setup.next()
        try check(setup.step == .background && !setup.ready,"background required even without actors")
        setup.back()
        setup.edit(0)
        setup.setPose(pose)
        setup.edit(2)
        setup.setPose(pose)
        setup.next()
        setup.edit(1)
        setup.setFace(0)
        setup.next()
        try check(setup.step == .expression && setup.stage.active==0 && !setup.ready,"must select each occupied face")
        setup.edit(2)
        setup.setFace(0)
        setup.next()
        setup.setBackground(1)
        setup.next()
        let staged=setup.stage.frame(cast:[set],backdrops:theme.backdrops ?? [],canvas:.standard)
        try check(setup.step == .confirm && staged.bg=="Art/cloud.png" && staged.layers.map(\.x)==[-320,-320,320,320],
                  "the staged background and both poses survive until confirmation")
        setup.back()
        setup.back()
        setup.back()
        setup.edit(0)
        setup.setPose(nil)
        setup.next()
        try check(setup.occupied==[2] && setup.ready && setup.faceSelected(2) && !setup.faceSelected(0),
                  "editing a slot leaves other faces alone")
        setup.next()
        setup.next()
        try check(setup.step == .confirm && setup.stage.setting==1,"retained backdrop when editing only the cast")
        for (key,bad) in [(#""galleryDone":3"#,#""galleryDone":4"#),
                          (#""poseIndex":0"#,#""poseIndex":1"#),
                          (#""standingExpressions":[[0]]"#,#""standingExpressions":[[1]]"#),
                          (#""standingBackgrounds":[[1],[0]]"#,#""standingBackgrounds":[[1],[1]]"#),
                          (#""cards":[[0,1],[2]]"#,#""cards":[[0,1],[0]]"#),
                          (#""to":"q.2""#,#""to":"q.x""#),
                          (#""creditEdges":{"q.1":["q.2"]}"#,#""creditEdges":{"q.1":["q.x"]}"#),
                          (#""creditsMS":[6000]"#,#""creditsMS":[0]"#),
                          (#""openingMS":[4000]"#,#""openingMS":[4000,4000]"#)] {
            let altered = data.replacingOccurrences(of:key,with:bad)
            let invalid = try JSONDecoder().decode(Story.self,from:Data(altered.utf8))
            try check(altered != data && (try? StoryIndex(story:invalid)) == nil,"reject inconsistent controls or credit pages")
        }
        for (key,bad) in [("201","-1"),("glint-icc","glint"),("glint-small","../bad"),("\"0\":\"Art/rain-small","\"1\":\"Art/rain-small")] {
            let invalid=try JSONDecoder().decode(Story.self,from:Data(data.replacingOccurrences(of:key,with:bad).utf8))
            try check((try? StoryIndex(story:invalid))==nil,"reject invalid picker or original")
        }
        try check(MediaPaths.validGraphic("Art/立绘/姿势.png") && !MediaPaths.validGraphic("Art/../音频.png"),"layer roots")
        let sunny = index.album(2,read:[],history:[],settings:[99:0])
        let cloudy = index.album(2,read:[],history:[],settings:[99:1])
        try check(sunny.count==3 && sunny.first?.layers.first?.path=="Art/sun.png" && cloudy.count==2,"catalogue conditional uniqueness")
        try check(set.faces.first?.preview == "Art/preview.png", "portrait picker has separate artwork")
        let shortcuts = theme.pictureIndex ?? [:]
        try check(PlateNavigation.shortcuts(sunny, thumbnails:shortcuts) == [0,2], "group jump includes alternatives")
        try check(PlateNavigation.shortcuts(cloudy, thumbnails:shortcuts) == [0,1], "flag changes recalculate groups")
        try check(sunny[0].bg == "Art/old.png" && sunny[0].layers.first?.path == "Art/sun.png",
                  "thumbnail cannot substitute for the scene")
        let oldPage = index.album(1,read:["q.1"],history:[scene.frameRecord(flags:[25:0,99:1])!],settings:[99:0])
        try check(oldPage.count==2 && oldPage[1].layers.last?.path=="Art/waves.png","history preserves insert flags")
        let skipped = index.album(1,read:["q.1"],history:[scene.frameRecord(flags:[25:0,99:0])!],settings:[99:1])
        try check(skipped.count==1 && skipped[0].layers.last?.path=="Art/sun.png","no unvisited inserts")
        board.centreFront=false
        board.active=0
        board.choose(.actor,-1)
        let two=board.frame(cast:[set],backdrops:[],canvas:.standard)
        try check(two.layers.map(\.x)==[0,0,320,320] && two.bg == nil,"independent cast slots")
        let mix=Preferences.defaults(for:InitialMix(speech:0.8,effects:0.7,music:0.6))
        try check(mix.volume==0.8 && mix.effectVolume==0.7 && mix.musicVolume==0.6,"per-book mix")
        var reader = try ReaderCore(index:index)
        try reader.start(at:0,flags:[25:0,99:1])
        var faded = scene
        faded.screenColor = 0x141F2F
        let obscured = FrameSpec(faded, flags:reader.cursor.flags, step:0)
        try check(obscured.screenColor == 0x141F2F && obscured.bg == nil && obscured.layers.isEmpty && faded.layers != nil,
                  "an authored opaque fade cannot expose the previous image to history or export")
        let encodedGate = #"{"id":"gate","zh":"x","bg":"Art/sky.png","layers":[{"path":"Art/rain.png"}],"variant":{"flag":12,"value":1,"screenColor":0}}"#
        var gated = try JSONDecoder().decode(Dialogue.self, from: Data(encodedGate.utf8))
        let hidden = FrameSpec(gated, flags:[12:1])
        let shown = FrameSpec(gated, flags:[:])
        try check(hidden.screenColor == 0 && hidden.bg == nil && hidden.layers.isEmpty &&
                  shown.screenColor == nil && shown.bg == "Art/sky.png" && shown.layers.count == 1 &&
                  hidden != shown && hidden != obscured && gated.artFlags == [12],
                  "an opaque transition belongs to the branch that activated it")
        gated.screenColor = 0xFFFFFF
        try check(FrameSpec(gated, flags:[12:1]).screenColor == 0xFFFFFF,
                  "unconditional foreground takes precedence over a conditional underlay")
        let picture = FrameSpec(scene,flags:reader.cursor.flags,step:0)
        try check(picture.layers.map(\.path)==["Art/rain.png","Art/waves.png"],"route layers")
        try check(FrameSpec(scene,flags:[25:1,99:1]).layers.isEmpty, "independent predicates")
        let key=scene.frameRecord(flags:reader.cursor.flags)!
        let history=FrameHistory([key,"alt:q.2"],index:index)
        try check(history.states(for:scene.id)==[[25:0,99:1]],"gallery state")
        try check(history.states(for:"q.2")==[[21:1]],"legacy state")
        try reader.advance()
        reader.applySettings([25:1,99:0])
        try reader.rewind(to:0)
        try check(reader.cursor.flags[25]==0 && reader.cursor.flags[99]==0,"preferences through rewind")
        try check(FrameSpec(scene,flags:reader.cursor.flags,step:0).layers.map(\.path)==["Art/sun.png"],"disable insert")
        print("PASS: native movie cues, portrait composition, adaptable title, route-dependent layers and gallery state")
    }

    static func testRendererOptions() throws {
        let suite = "test.render.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw CheckError("defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = RendererOptions(defaults: defaults)
        try check(first.pace == .high && first.resolution == .screen && first.prefetch, "normal display")
        try check(first.metalFX && !first.counter && !first.appleHUD, "default spatial scaling, opt-in diagnostics")
        try check(!first.freshCapture && !first.nativeThumbnails && !first.software,
                  "compatibility modes default off")
        try check(first.displayFilter(fullscreen: false) == .auto && first.displayFilter(fullscreen: true) == .auto,
                  "default filters honor spatial scaling")
        for reduced in DisplayFilter.allCases {
            defaults.set(reduced.rawValue, forKey: "RendererReducedFilter")
            for full in DisplayFilter.allCases {
                defaults.set(full.rawValue, forKey: "RendererFullFilter")
                let filters = RendererOptions(defaults: defaults)
                try check(filters.displayFilter(fullscreen: false) == reduced &&
                          filters.displayFilter(fullscreen: true) == full, "independent display filters")
            }
        }
        defaults.set("unknown", forKey: "RendererFullFilter")
        defaults.set("unknown", forKey: "RendererReducedFilter")
        for name in ["RendererFreshCapture", "RendererNativeThumbnails", "RendererSoftware"] {
            defaults.set(true, forKey: name)
        }
        let compatible = RendererOptions(defaults: defaults)
        try check(compatible.freshCapture && compatible.nativeThumbnails && compatible.software,
                  "read compatibility switches")
        try check(compatible.fullFilter == .auto && compatible.reducedFilter == .auto && compatible.metalFX,
                  "invalid filters recover without changing the MetalFX preference")
        let standardSpeech = SpeechOptions(defaults:defaults)
        try check(!standardSpeech.enabled && standardSpeech.lookahead == 2, "local speech must be opt-in")
        defaults.set(true, forKey:"SpeechLocalMandarin")
        defaults.set("3", forKey:"SpeechPreloadDepth")
        let customSpeech = SpeechOptions(defaults:defaults)
        try check(customSpeech.enabled && customSpeech.lookahead == 3, "read system speech settings")
        defaults.set("999", forKey:"SpeechPreloadDepth")
        try check(SpeechOptions(defaults:defaults).lookahead == 2, "bound speculative voice work")
        defaults.set(false, forKey: "RendererMetalFX")
        try check(!RendererOptions(defaults: defaults).metalFX, "preserve manual disable")
        defaults.removeObject(forKey: "RendererMetalFX")
        try check(RendererOptions(defaults: defaults).metalFX, "restore default spatial scaling")
        defaults.set("adaptive", forKey: "RendererCadence")
        defaults.set("p1080", forKey: "RendererResolution")
        defaults.set(false, forKey: "RendererPreload")
        for name in ["RendererMetalFX", "MetalHUDForceEnabled", "RendererFrameCounter"] {
            defaults.set(true, forKey: name)
        }
        try check(first.spatialColor == .perceptual && !first.hdrDisplay, "SDR default")
        defaults.set(true, forKey:"RendererHDRDisplay")
        try check(RendererOptions(defaults: defaults).hdrDisplay, "independent EDR switch")
        for mode in SpatialColor.allCases {
            defaults.set(mode.rawValue, forKey:"RendererColorMode")
            try check(RendererOptions(defaults:defaults).spatialColor == mode, "MetalFX native mode")
        }
        defaults.set("unsupported", forKey:"RendererColorMode")
        let updated = RendererOptions(defaults: defaults)
        try check(updated.spatialColor == .perceptual, "fallback mode")
        try check(updated.pace == .adaptive && updated.resolution == .p1080, "read Settings")
        try check(!updated.prefetch && updated.metalFX && updated.counter && updated.appleHUD, "switches")
        defaults.set("invalid", forKey: "RendererCadence")
        try check(RendererOptions(defaults: defaults).pace == .high, "recover from unknown option")
        try check(DisplayPace.high.target(limit: 120) == 120, "120 Hz")
        defaults.set("hz90",forKey:"RendererCadence")
        try check(RendererOptions(defaults:defaults).pace.target(limit:120)==90,"90 Hz option")
        try check(DisplayPace.hz90.target(limit:60)==60 && DisplayPace.hz90.target(limit:120,constrained:true)==60,"90 Hz budget")
        var player = Preferences()
        let normal=player.seconds(for:"潮汐和钟声")
        player.cycleSpeed()
        try check(player.rateLabel=="1.25×" && player.seconds(for:"潮汐和钟声")<normal,"speed presets")
        player.setPitch(-2,speaker:"A",language:.ja)
        player.speed=2
        try check(abs(player.seconds(for:"潮汐和钟声")*2-normal)<0.001 && player.pitch(for:"A",language:.ja)==(-2),"pitch and rate are independent")
        player.stopOnTurn=false
        player.autoWait=9999
        player.setConfirm(.load,false)
        player.femaleVolume=0.5
        player.otherVolume=0.5
        player.choose("sample",1)
        let restored=try JSONDecoder().decode(Preferences.self,from:JSONEncoder().encode(player))
        try check(restored.autoWait==8500 && !restored.stopOnTurn && !restored.confirm(.load) && restored.choice("sample")==1,"persist game options")
        try check(restored.groupGain(0)==0.25 && restored.groupGain(1)==0.5 && restored.groupGain(12)==1,"group levels")
        do {
            var mix = Preferences()
            mix.volume=0.8
            mix.femaleVolume=0.75
            mix.maleVolume=0.25
            mix.otherVolume=0.4
            mix.setGain(0.5,speaker:"A")
            let legacy = try JSONDecoder().decode(Preferences.self,from:JSONEncoder().encode(mix))
            try check(legacy[voiceChannel:1]==1 && legacy[voiceChannel:0]==0.4,"legacy voice levels")
            let bus = 1
            let slider:WritableKeyPath<Preferences,Double> = \.[voiceChannel:bus]
            mix[keyPath:slider]=0.6
            try check(abs(mix.effectiveVolume("A",channel:1)-0.18)<0.00001 &&
                      abs(mix.effectiveVolume("B",channel:1)-0.36)<0.00001 &&
                      abs(mix.effectiveVolume("A",channel:2)-0.30)<0.00001,"channel and actor gains")
            try check(abs(mix.effectiveVolume("A",channel:0)-0.12)<0.00001,"mix channel zero once")
            try check(mix.groupGain(8,reference:true)==0.75 && mix.groupGain(9,reference:true)==0.25 &&
                      mix.groupGain(9)==0.75 && mix.groupGain(12)==0.25,"reference and dialogue groups")
            mix[voiceChannel:255] = -1
            try check(mix.groupGain(255)==0,"minimum channel level")
            mix[voiceChannel:255] = 2
            mix[voiceChannel:1] = .nan
            try check(mix[voiceChannel:255]==1 && mix[voiceChannel:1]==0.6,"bounded channel levels")
            let published=mix.expanded(flags:[:])
            let imported=try JSONDecoder().decode(Preferences.self,from:JSONEncoder().encode(published))
            try imported.checkDocument(flags:[:])
            try check(imported==published && imported[keyPath:slider]==0.6,"channel document round trip")
            try check(abs(mix.seconds(for:"1234")-1.02)<0.00001,"automatic caption clock")
            mix.typeDelay=0
            mix.speed=2
            mix.autoWait=500
            try check(mix.seconds(for:"1234")==0.25,"no artificial minimum at double speed")
        }
        try check(restored.rateLabel=="2×","rate label")
        try check(DisplayPace.high.target(limit: 60) == 60, "60 Hz device")
        try check(DisplayPace.high.target(limit: 120, moving:false) == 120, "sustained 120 target")
        try check(DisplayPace.adaptive.target(limit: 120, moving:false) == 0, "idle")
        try check(DisplayPace.adaptive.target(limit: 120, constrained:true) == 60, "low power")
        try check(DisplayPace.high.target(limit: 120, moving:false, constrained:true) == 0, "cool down")
        for p in DisplayPace.allCases {
            try check(p.target(limit: 120, active:false) == 0, "suspend")
        }
        let canvas = CanvasSpec.standard
        let screen = CGSize(width:874, height:402)
        let targets: [(DisplayResolution,Int,Int)] = [
            (.screen,2144,1206),(.source,1280,720),(.p720,1280,720),(.p1080,1920,1080),(.p1440,2144,1206)]
        for (limit,w,h) in targets {
            let output = PresentationSize.resolve(canvas, inside:screen, scale:3, limit:limit)
            try check(output == CanvasSpec(width:w,height:h), "phone resolution \(limit)")
            try check(PresentationSize.canScale(from:canvas,to:output) == (w > 1280), "FX \(limit)")
        }
        let square = CanvasSpec(width:1800,height:1800)
        let bounded = PresentationSize.resolve(square,inside:CGSize(width:900,height:700),scale:2,limit:.p1080)
        try check(bounded == CanvasSpec(width:1080,height:1080), "different source aspect")
        try check(!PresentationSize.canScale(from:square,to:bounded), "bypass when shrinking")
        try check(PresentationSize.resolve(canvas, inside:.zero,scale:2,limit:.screen) == nil, "layout pending")
        for expected in [60,90,120] {
            var meter = FrameMeter()
            var last: (Int,Double)?
            for index in 0...expected {
                if let report = meter.present(1 + Double(index)/Double(expected)) { last = report }
            }
            try check(last?.0 == expected && abs((last?.1 ?? 0)-1000/Double(expected)) < 0.01, "cadence")
            try check(meter.present(20) == nil && meter.present(19) == nil, "idle and out of order")
        }
        print("PASS: system preferences, display pacing, power limits, presentation sampling and source resolution")
    }

    static func testLandscapeTargets() throws {
        var path = ReaderPanels()
        func action(_ key:ReaderKey,_ panel:ReaderPanel?=nil,_ hidden:Bool=false,
                    _ stopped:Bool=false,_ skipping:Bool=false) -> ReaderKey.Action? {
            key.action(panel:panel,hidden:hidden,stopped:stopped,skipping:skipping)
        }
        try check(action(.enter) == .advance && action(.auto) == .auto && action(.fast) == .oneStop &&
                  action(.control) == .heldSkip && action(.space) == .hide && action(.history) == .history &&
                  action(.previous) == .history,"physical reading keys")
        try check(action(.enter,.history) == .close && action(.space,.history) == .close &&
                  action(.escape,.history) == .close && action(.previous,.history) == .scroll(-1) &&
                  action(.left,.history) == .scroll(-1) && action(.next,.history) == .scroll(1) &&
                  action(.right,.history) == .scroll(1),"physical history keys")
        for panel in [ReaderPanel.settings,.bookmarks,.menu,.appearance,.speakers,.library,.credits,.readerHelp,.deskHelp,.about] {
            for key in [ReaderKey.space,.enter,.history,.auto,.control,.fast,.hide] {
                try check(action(key,panel)==nil,"editing and modal scopes reject reader keys")
            }
        }
        try check(action(.escape,nil,false,false,true) == .endSkip &&
                  action(.space,nil,true) == .advance && action(.fast,nil,false,true)==nil &&
                  action(.auto,nil,true)==nil,"hidden, fast-forward and option priority")
        var skip=KeyboardSkip()
        skip.begin(continuous:false)
        try check(skip.shouldStop,"F ends at the next pause")
        skip.begin(continuous:true)
        try check(!skip.shouldStop,"Control continues while held")
        skip.release()
        try check(skip.shouldStop,"released control stops at wait")
        skip.reset()
        skip.release()
        try check(!skip.shouldStop,"key release cannot cancel a separate touch skip")
        let history=HistoryViewport()
        let targets=[1,2,4,6,8,10,13,15]
        for n in [4,6,8] { history.arrived(n) }
        try check(history.target(-1,rows:targets)==1 && history.target(1,rows:targets)==15,"page over invisible waits")
        try check(history.target(-1,rows:targets,single:true)==2 && history.target(1,rows:targets,single:true)==10 &&
                  action(.up,.history) == .line(-1) && action(.down,.history) == .line(1) &&
                  action(.up)==nil && action(.down)==nil,"read one earlier or later transcript entry")
        history.departed(4)
        try check(history.target(-1,rows:targets)==2 && history.target(1,rows:targets)==13 &&
                  history.target(1,rows:[])==nil,"page after touch scrolling")
        for item in [ReaderPanel.settings,.history,.bookmarks,.speakers,.library,.chronicle] {
            path.open(.menu)
            path.open(item)
            path.open(item)
            try check(path.current == item && path.containsMenu,"menu child opened once")
            path.back()
            try check(path.current == .menu, "one level back")
            path.dismiss()
            path.open(item)
            path.back()
            try check(path.current == nil && !path.containsMenu,"no stale menu for dock entry")
        }
        path.open(.menu)
        path.open(.chronicle)
        path.open(.gallery)
        path.open(.chronicle)
        path.open(.manage)
        let managePath = path
        path.dismiss()
        path.open(.menu)
        path.open(.readerHelp)
        path.open(.deskHelp)
        path.open(.appearance)
        for item in [ReaderPanel.appearance,.deskHelp,.readerHelp,.menu] {
            try check(path.current==item && path.containsMenu,"reader help preserves its parent")
            path.back()
        }
        path.open(.menu)
        path.open(.readerHelp)
        path.open(.about)
        path.back()
        try check(path.current == .readerHelp,"about returns to help")
        path = managePath
        path.open(.works)
        for item in [ReaderPanel.manage,.chronicle,.menu] {
            path.back()
            try check(path.current == item, "preserve navigation chain")
        }
        path.back()
        path.back()
        try check(path.current == nil,"no parent under menu")
        print("PASS: menu, nested panels, direct dock and explicit dismissal")
        for size in [CGSize(width:49,height:212), CGSize(width:88,height:315), CGSize(width:137,height:382)] {
            for point in [CGFloat(15), 18, 22, 28] {
                let grid = SubtitleColumnGrid(size:size, point:point)
                let first = grid.center(column:0, row:0)
                let next = grid.center(column:0, row:1)
                let last = grid.center(column:grid.columns-1, row:grid.cells-1)
                try check(first.x - point / 2 <= 2.5, "short text starts against the left inset")
                try check(first.x == next.x && next.y > first.y, "read down the column")
                try check(first.x <= last.x && last.x + point/2 <= size.width, "no clipped columns")
                try check(last.y + point/2 <= size.height - 16, "reserve the page counter")
                if grid.columns > 1 {
                    let second = grid.center(column:1, row:0)
                    try check(second.x > first.x && second.y == first.y, "next column to the right")
                }
                let phrase = Array("「天亮了……」她顿了一下，接着说——「快看！」")
                var restored = [Character]()
                while restored.count < phrase.count {
                    let start = restored.count
                    let end = SubtitleColumnGrid.breakBefore(min(phrase.count,start+grid.cells),
                                                                 start:start,in:phrase)
                    try check(end > start && end <= start+grid.cells, "column must make progress")
                    restored += phrase[start..<end]
                }
                try check(restored == phrase, "no dropped or duplicated glyphs")
            }
        }
        for h in [CGFloat(44),54,72,95,112] {
            for line in [CGFloat(17),23,29,36] {
                let grid = SubtitleRowGrid(height:h,lineHeight:line)
                let first = grid.center(0,count:1,alignTop:true)
                let same = grid.center(0,count:grid.rows,alignTop:true)
                let last = grid.center(grid.rows-1,count:grid.rows,alignTop:true)
                try check(first == same && first-line/2 <= 5 && first >= line/2, "aligned to top of tablet bar")
                try check(last + line/2 <= h, "last visible baseline fits")
                try check(abs(grid.center(0,count:1,alignTop:false)-h/2) < 0.01, "center overlay")
            }
        }
        print("PASS: sidebar left, tablet top, overlay centered, punctuation and page counter")
        for (w,h,edge,base) in [(874,402,62,21),(874,402,0,0),(956,440,62,21),(852,393,59,21),(882,404,66,22),(898,412,68,24),(984,456,72,25),(928,428,58,23),(876,398,56,20),(932,430,59,21),(896,414,44,21),(812,375,44,21),(1210,834,0,20),(1133,744,0,20),(1366,1024,0,20)] {
            let field = Playfield(CGSize(width:w,height:h), edge:CGFloat(edge), bottom:CGFloat(base))
            try check(field.outside && field.keys.count == 8,"separate controls")
            let bounds = CGRect(origin:.zero, size:field.screen)
            for remaining in [true,false] {
                for right in [true,false] {
                    let model = ReaderMargins(field,marginText:remaining,cameraRight:right)
                    try check(!model.interactiveGutter.isEmpty && model.interactiveGutter.allSatisfy {
                        $0.maxY<=CGFloat(h-base)+0.01 && $0.width>=44 && $0.height>=44
                    },"hidden controls respect the Home area \(w)")
                    let region = SwipeRegion(model.scene,in:field.screen)
                    try check(region.accepts(CGPoint(x:model.scene.width/2,y:model.scene.height/2)),"centre slide")
                    try check(!region.accepts(CGPoint(x:model.scene.width/2,y:field.screen.height-1-model.scene.minY)),"gesture at Home edge")
                    if let bank = model.text {
                        let reading = SwipeRegion(bank,in:field.screen)
                        try check(reading.accepts(CGPoint(x:bank.width/2,y:bank.height/2)),"text gestures still work")
                        try check(!reading.accepts(CGPoint(x:bank.width/2,y:field.screen.height-1-bank.minY)),"no accidental history from system swipe")
                    }
                    let rectangles = Array(model.commands.values) + [model.speaker,model.text].compactMap { $0 }
                    let full = CGRect(origin:.zero,size:field.screen)
                    let cutout = CGRect(x:right ? CGFloat(w-edge) : 0,y:CGFloat(h-144)/2,
                                        width:CGFloat(edge),height:144)
                    if let tag=model.location {
                        try check(full.contains(tag) && !tag.intersects(model.scene.insetBy(dx:0.1,dy:0.1)),
                                  "place label outside scene \(w)")
                        try check(!rectangles.contains { $0.intersects(tag) }, "place label overlaps a control \(w) \(edge) \(tag)")
                        try check(edge == 0 || !cutout.intersects(tag), "sensor obscures place/time \(w)")
                    }
                    try check(model.commands[.previous] != nil && model.commands[.turn] != nil, "bidirectional navigation")
                    try check(model.textOutside == remaining, "both placement modes \(w)")
                    try check(model.commands[.rate] != nil, "visible rate control")
                    try check(model.commands[.dialogue] != nil || remaining, "overlay toggle")
                    if let name = model.speaker {
                        try check(name.height >= (w == 1133 ? 44 : 52),"enlarged replay button")
                    }
                    let minSize: CGFloat = (w == 1210) ? 44.0 * CGFloat(w) / CGFloat(h) : 43.99
                    for (i,button) in rectangles.enumerated() {
                        try check(button.width >= minSize && button.height >= minSize, "key too small \(w) \(i) \(button)")
                        try check(full.insetBy(dx:-0.1,dy:-0.1).contains(button), "offscreen \(w) \(button)")
                        try check(!button.intersects(model.scene.insetBy(dx:0.1,dy:0.1)), "art covered \(button)")
                        try check(!model.trimRects.contains { $0.intersects(button) }, "decoration under button")
                        try check(rectangles.enumerated().allSatisfy { j,v in i == j || !v.intersects(button) }, "two controls collide \(w) \(i)")
                        try check(edge == 0 || !button.intersects(cutout), "sensor covers control \(w) \(button)")
                        try check(button.maxY <= CGFloat(h-base)+0.01,"bottom safe area \(w) \(button)")
                    }
                }
            }
            for (i,key) in field.keys.enumerated() {
                try check(!key.intersects(field.scene) && bounds.contains(key),"key clear of source art \(w) \(key) \(field.scene)")
                try check(key.width >= 44 && key.height >= 44,"outer key size")
                try check(field.keys.enumerated().allSatisfy { (j,b) in i == j || !key.intersects(b) },"no key collisions")
                if w == 874 {
                    try check(!key.intersects(CGRect(x:0,y:129,width:874,height:144)),"camera zone clear")
                    try check(abs(field.scene.width*3-2144)<0.0001 && field.scene.height==402,"full-height 17 Pro stage")
                }
            }
        }
        for (w,h,edge) in [(1133,744,0),(1210,834,24),(1366,1024,24)] {
            let field=Playfield(CGSize(width:w,height:h),edge:CGFloat(edge),bottom:20,top:24)
            let safe=CGRect(x:edge,y:24,width:w-edge*2,height:h-44).insetBy(dx:-0.01,dy:-0.01)
            for outside in [true,false] {
                let m=ReaderMargins(field,marginText:outside,cameraRight:false)
                let cells=Array(m.commands.values)+[m.speaker,m.text,m.location].compactMap { $0 }
                try check(!cells.isEmpty && cells.allSatisfy(safe.contains),"window insets \(w)")
                try check(m.textOutside==outside && abs(m.scene.width/m.scene.height-16.0/9.0)<0.0001,"iPad aspect \(w)")
            }
        }
        for width in [320.0,475.0,532.0,568.0,730.0,1200.0] {
            let rect=CGRect(x:0,y:0,width:width,height:width*9/16)
            let controls=PanelViewport(rect)
            let media=PanelViewport(rect,interactive:false)
            try check(controls.layout.width>=568 && controls.scrolls == (width<568),"panel minimum tap size")
            try check(!media.scrolls && media.layout.width<=width+0.01,"uncropped film")
        }
        for (w,h) in [(640,480),(960,540),(1920,1080),(2560,1080),(3840,2160),(900,1600)] {
            let canvas = CanvasSpec(width:w,height:h)
            try check(canvas.valid,"canvas")
            let box = canvas.fit(in:CGSize(width:874,height:402))
            try check(abs(box.width/box.height-canvas.aspect)<0.001 && box.width<=874.01 && box.height<=402.01,"aspect fit")
        }
        try check(!CanvasSpec(width:8192,height:8192).valid && !CanvasSpec(width:0,height:720).valid,"limit bitmap costs")
        let screens: [(CGFloat,CGFloat)] = [
            (568,320),(667,375),(724,354),(734,372),(762,381),(814,409),
            (960,540),(1024,748),(1133,724),(1194,814),(1366,1004)
        ]
        for (width,height) in screens {
            let view = StageLayout(CGSize(width:width,height:height))
            try check(view.width <= width+0.01 && view.height <= height+0.01, "scene cannot be cropped")
            try check(abs(view.width / view.height - 16.0 / 9.0) < 0.001, "square pixels")
            try check(view.titleButtonWidth >= 44 && view.titleRow >= 44, "title taps")
            let rows = CGFloat(6 / view.titleColumns)
            try check(view.titleY + rows * view.titleRow <= view.height+0.001, "visible last menu item")
            try check(view.dockRow >= 44 && (view.dockWidth-4)/CGFloat(view.dockColumns) >= 44, "dock taps")
            try check(view.dialogueWidth >= view.width * 0.62, "readable type measure")
            try check(view.slotWidth >= 180 && max(55,view.slotHeight) >= 44, "save slots")
        }
        var slots = Set<Int>()
        for page in 0 ..< 512 {
            for cell in 0 ..< StageLayout.perPage {
                if let n = StageLayout.slot(page,cell) {
                    try check(slots.insert(n).inserted, "duplicate file slot")
                }
            }
        }
        try check(slots == Set(1 ... (512 * StageLayout.perPage)), "save page overflow")
        try check(StageLayout.slot(0,-1) == nil && StageLayout.slot(55,10) == 1001 && StageLayout.slot(Int.max,2) == nil, "unbounded save count with checked arithmetic")
    }

    static func testDocuments(_ index: StoryIndex, sample: Bookmark) throws {
        let fs = FileManager.default
        let area = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fs.removeItem(at: area) }
        func paths(_ name: String) -> MediaPaths {
            let place = area.appendingPathComponent(name)
            return MediaPaths(documents: place.appendingPathComponent("Documents"),
                              packaged: place.appendingPathComponent("Content"),
                              storage: place.appendingPathComponent("Private"))
        }
        let old = try SaveTransfer(paths: paths("one"), index: index)
        let new = try SaveTransfer(paths: paths("two"), index: index)
        let docs = old.docs
        let key: [Int:Bool] = [1234:true]
        let prefs = Preferences()
        let created = try docs.load(defaults: prefs, flags: key, japanese: true)
        try check(fs.fileExists(atPath: docs.settingsURL.path), "editable preferences were not created")
        var copy = created.value
        copy.speed = 1.65
        copy.bold = true
        copy.insertWait = 1450
        copy.setConfirm(.load, false)
        copy.setPitch(-1.7, speaker: "Captain", language: .ja)
        copy.toggles[1234] = false
        let edited = try docs.publish(copy, flags: key, replacing: created.bytes)
        let read = try docs.load(defaults: prefs, flags: key, japanese: true).value
        try check(read.speed == 1.65 && read.bold && read.toggles[1234] == false && read.insertWait == 1450
                  && !read.confirm(.load) && read.pitch(for:"Captain",language:.ja) == -1.7, "lost edited values")
        do {
            _ = try docs.publish(prefs, flags: key, replacing: created.bytes)
            throw CheckError("external edit overwritten")
        } catch ProfileDocuments.Issue.changed {}
        var invalid = copy
        invalid.speed = 999
        let malformed = try docs.encode(invalid, flags: key)
        try malformed.write(to: docs.settingsURL, options: .atomic)
        do {
            _ = try docs.load(defaults: prefs, flags: key, japanese: true)
            throw CheckError("invalid speed accepted")
        } catch ProfileDocuments.Issue.invalid {}
        try check(try Data(contentsOf: docs.settingsURL) == malformed, "damaged editor document")
        try Data("{".utf8).write(to: docs.settingsURL, options: .atomic)
        do {
            _ = try docs.load(defaults: prefs, flags: key, japanese: true)
            throw CheckError("broken JSON accepted")
        } catch ProfileDocuments.Issue.invalid {}
        try edited.write(to: docs.settingsURL, options: .atomic)
        var mark = sample
        mark.label = "关隘"
        mark.place = "港口 · 夜"
        mark.checkpoint = UUID()
        mark.textPage = 3
        try old.bank.store(mark, at: 0)
        try old.bank.store(mark, at: SaveBank.quick)
        try old.bank.store(mark, at: 1001)
        try old.bank.writeMemos([55: "远航"])
        try old.bank.profile.write(["a.1"], to: "visited")
        let archive = try old.export()
        try new.bank.store(sample, at: 0)
        try new.bank.store(sample, at: 1)
        try new.bank.store(sample, at: SaveBank.quick)
        try new.bank.writeMemos([0:"岛上"])
        let total = try new.restore(from: archive)
        let output = new.bank.library()
        let imported = new.bank.read(1001 + StageLayout.perPage)
        try check(total == 3 && output.slots.count == 6 && output.visited.contains("a.1"), "save transfer count")
        try check(output.memos[0] == "岛上" && output.memos[56] == "远航", "page annotation offsets")
        try check(imported?.cursor == mark.cursor && imported?.trail == mark.trail &&
                  imported?.place == mark.place && imported?.label == mark.label &&
                  imported?.timestamp == mark.timestamp && imported?.textPage == mark.textPage, "transfer lost checkpoint")
        try check(new.bank.read(0)?.checkpoint == sample.checkpoint &&
                  new.bank.read(1)?.checkpoint == sample.checkpoint &&
                  new.bank.read(SaveBank.quick)?.checkpoint == sample.checkpoint, "transfer clobbered existing saves")
        let source = try Data(contentsOf: archive)
        let fake = area.appendingPathComponent("broken.vnsave")
        for content in [source.dropLast(3), source + Data("no\n".utf8),
                        Data(String(decoding:source,as:UTF8.self).replacingOccurrences(of:docs.project,with:"different.story").utf8)] {
            try Data(content).write(to:fake)
            var failed = false
            do { _ = try new.restore(from:fake) } catch { failed = true }
            try check(failed && new.bank.library().slots.count == 6, "foreign or incomplete backup partially imported")
        }
        print("PASS: Files settings, external edits, validation, versioned saves, annotations, append-only transfer")
    }

    static func testSaveBank(_ original: Bookmark) throws {
        let location = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = MediaPaths(documents: location, packaged: location, storage: location)
        let bank = SaveBank(profile: storage)
        defer { try? FileManager.default.removeItem(at: location) }
        var last = original
        last.checkpoint = UUID()
        last.textPage = 2
        last.place = "旧港 · 黄昏"
        try bank.writeMemos([0:"开场",91:"大厅",Int.max:"越界",2:" "])
        try check(bank.library().memos == [0:"开场",91:"大厅"], "sparse page notes")
        try bank.writeMemos([91:"夜战"])
        try check(bank.library().memos == [91:"夜战"], "empty note removes only that page")
        try check(StageLayout.displayIndex(" ０９２ ",last:100) == 91, "direct page entry")
        for wrong in ["0","-3","x","1.5","18446744073709551616","102"] {
            try check(StageLayout.displayIndex(wrong,last:100) == nil, "invalid page accepted")
        }
        try bank.store(last,at:0)
        try bank.store(original,at:SaveBank.quick)
        try bank.store(original,at:1001)
        var slots = bank.summaries()
        try check(slots.count == 3,"quick and numbered slots must not collide")
        try check(try bank.archiveLatest(&slots) == 1002,"retain previous progress")
        try check(try bank.archiveLatest(&slots) == 1002,"relaunch archive is idempotent")
        let renamed = try bank.rename(1002,label:"塔楼前")
        try check(renamed.timestamp == last.timestamp && renamed.place == "旧港 · 黄昏","rename preserves metadata")
        try check(bank.read(1002)?.trail == last.trail && bank.read(1002)?.textPage == 2,"full state and page persist")
        last.checkpoint = UUID()
        try bank.store(last,at:0)
        slots = bank.summaries()
        try check(try bank.archiveLatest(&slots) == 1003,"new progress in new slot")
        try check(slots[1002]?.displayName == "塔楼前","prior session kept")
        try bank.erase(1003)
        try check(bank.read(1003) == nil && bank.read(1002) != nil && bank.read(0) != nil,"scoped delete")
        print("PASS: automatic session archive, relaunch, custom names, place, time and removal")
    }

    static func testVoiceWindow() throws {
        let sample = String(decoding:InterfaceDemo.data,as:UTF8.self)
            .replacingOccurrences(of:#""id": "a.2""#,with:#""id": "a.2","voice":"v2""#)
            .replacingOccurrences(of:#""id": "a.3""#,with:#""id": "a.3","voice":"v3""#)
            .replacingOccurrences(of:#""id": "b.1""#,with:#""id": "b.1","voice":"other""#)
        let index = try StoryIndex(story:JSONDecoder().decode(Story.self,from:Data(sample.utf8)))
        var reader = try ReaderCore(index:index)
        var options = Preferences()
        options.voice = .zh
        let prior = reader.cursor
        let cues = reader.upcomingSpeech(options,limit:3)
        try check(cues.map(\.take) == ["v2","v3"] && cues.allSatisfy { $0.language == .zh },
                  "two takes only, no speculation past the choice")
        try check(reader.cursor == prior && reader.trail.isEmpty,"preload cannot advance or save the story")
        try check(reader.upcomingSpeech(options,limit:1).count == 1,"honor lookahead limit")
        options.volume = 0
        try check(reader.upcomingSpeech(options,limit:3).isEmpty,"do not queue muted voices")
        options.volume = 1
        for _ in 0..<3 { try reader.advance() }
        try check(reader.awaitingChoice && reader.upcomingSpeech(options,limit:3).isEmpty,"menu boundary")
        try reader.advance(choice:1)
        try check(reader.upcomingSpeech(options,limit:3).isEmpty && reader.current?.id == "c.1","correct branch")
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pack = base.appendingPathComponent("Assets")
        let paths = MediaPaths(documents:base,packaged:pack,storage:base.appendingPathComponent("State"))
        defer { try? fm.removeItem(at:base) }
        for lang in ["ja","zh"] {
            try fm.createDirectory(at:pack.appendingPathComponent("Voice/"+lang),withIntermediateDirectories:true)
        }
        let zh = pack.appendingPathComponent("Voice/zh/v2.m4a")
        let backup = pack.appendingPathComponent("Voice/ja/v2.m4a")
        let ja = pack.appendingPathComponent("Voice/ja/v3.m4a")
        try Data([2,1,1]).write(to:zh)
        try Data([2,1]).write(to:backup)
        try Data([3,1,1]).write(to:ja)
        let cache = VoiceWindow(bytes:8,clips:2)
        try check(cache.hitPercent == nil && cache.diagnosticText.isEmpty, "no invented metrics on cold start")
        for value in [Double.nan, Double.infinity, 0, -0.01] { cache.recordInference(milliseconds:value) }
        try check(cache.diagnosticText.isEmpty, "suppress unavailable timing")
        cache.recordInference(milliseconds:45.8)
        try check(cache.inferenceMilliseconds == 45.8 && cache.diagnosticText.count == 1 &&
                  cache.diagnosticText[0].contains("ms"), "actual model duration")
        cache.recordInference(milliseconds:1359)
        try check(cache.diagnosticText[0].hasSuffix(" s"), "duration switches units")
        cache.clearSessionMetrics()
        try check(cache.diagnosticText.isEmpty, "no stale metrics after project switch")
        var sampleLine = reader.current!
        sampleLine.zh = "「清晨出发。」"
        sampleLine.ja = "朝に出発。"
        sampleLine.voiceRole = "Captain"
        if let sample = index.line("a.2"), let key = sample.voice {
            let record = SpeechPermit(project:index.story.projectID, id:sample.id, take:key, actor:"Captain",
                                      caption:sampleLine.zh, input:"清晨出发。", sourceSHA256:String(repeating:"a", count:64))
            var request = sample
            request.zh = sampleLine.zh; request.ja = sampleLine.ja
            request.voiceRole = "Captain"; request.localSpeech = record
            func permitted(_ q: Dialogue, _ lang: VoiceLanguage, _ project: String? = nil) -> Bool {
                SpeechCue(line:q, project:project ?? index.story.projectID, language:lang)?.permit != nil
            }
            try check(permitted(request,.zh) && !permitted(request,.ja) && !permitted(request,.zh,"other"), "exact cue and language")
            var edited = request; edited.zh += "！"
            var recast = request; recast.voiceRole = "Other"
            var dropped = request; dropped.localSpeech = nil
            var missing = request; missing.ja = nil
            try check([edited,recast,dropped,missing].allSatisfy { !permitted($0,.zh) }, "never synthesize edited, missing or unmarked cues")
        } else { throw ReaderError.invalidID }
        cache.schedule(cues,paths:paths)
        cache.waitForScheduledReads()
        try check(cache.stats.bytes == 6 && cache.stats.clips == 2,"read only the chosen takes")
        try check(cache.take(zh) == Data([2,1,1]) && cache.take(ja) == Data([3,1,1]),"recording priority and fallback")
        cache.schedule(cues,paths:paths)
        cache.waitForScheduledReads()
        try check(cache.hitPercent == 100 && cache.stats.reads == 2 && cache.stats.hits == 2,"avoid duplicate reads")
        try Data([4,5,6,7]).write(to:zh,options:.atomic)
        try check(cache.take(zh) == nil,"an externally replaced recording cannot be replayed stale")
        try check(cache.hitPercent == 67 && cache.diagnosticText == ["语音缓存 67%"],"cache invalidation counted as a miss")
        try fm.removeItem(at:zh)
        cache.schedule(cues,paths:paths)
        cache.waitForScheduledReads()
        try check(cache.take(backup) == Data([2,1]) && cache.take(zh) == nil,"missing imported take")
        let tiny = VoiceWindow(bytes:4,clips:1)
        tiny.schedule(cues,paths:paths)
        tiny.waitForScheduledReads()
        try check(tiny.stats.bytes <= 4 && tiny.stats.clips == 1,"bounded cache")
        for _ in 0..<100 { cache.schedule(cues,paths:paths) }
        cache.cancel(purge:true)
        cache.waitForScheduledReads()
        try check(cache.stats.bytes == 0 && cache.stats.clips == 0,"cancel stale work on memory pressure")
        print("PASS: speech lookahead, cue isolation, language fallback, cache reuse, replacement, eviction and cancellation")
    }

    static func testPitch() throws {
        var preferences = Preferences()
        preferences.volume = 0.8
        preferences.setGain(0.5,speaker:"demo")
        preferences.setPitch(-1.31, speaker: "demo", language: .zh)
        preferences.setPitch(9, speaker: "demo", language: .ja)
        let bytes = try JSONEncoder().encode(preferences)
        let copy = try JSONDecoder().decode(Preferences.self, from: bytes)
        try check(copy.effectiveVolume("demo") == 0.4 && copy.effectiveVolume("other") == 0.8, "role gain")
        try check(copy.pitch(for: "demo", language: .ja) == 4, "pitch clamp")
        try check(copy.pitch(for: "demo", language: .zh) == -1.3, "pitch precision")
        try check(copy.pitch(for: "other", language: .zh) == 0, "speaker isolation")
    }

    static func testMissingChapter() throws {
        let source = #"""
        {"id":"test.unavailable", "scenes":[
          {"id":"a","title":"Read","lines":[{"id":"a.1","zh":"A"}]},
          {"id":"b","title":"Unavailable","lines":[],"available":false}],
         "flow":{"entries":{"a":0},"start":0,"code":[{"line":"a.1"},{"unavailable":true}]}}
        """#
        let index = try StoryIndex(story: JSONDecoder().decode(Story.self, from: Data(source.utf8)))
        try check(index.entries["b"] == nil, "missing chapter was selectable")
        var reader = try ReaderCore(index: index)
        try reader.advance()
        try check(reader.finished && !reader.cursor.ended && reader.cursor.unavailable == true, "missing vs ending")
        let snapshot = reader.snapshot()
        try reader.restore(snapshot)
        try check(reader.cursor.unavailable == true, "missing stop roundtrip")
    }

    static func testNavigationAndPatch() throws {
        let source = #"""
        {"scenes":[
           {"id":"s","title":"S","lines":[{"id":"a","zh":"A"},{"id":"b","zh":"B"}]},
           {"id":"t","title":"T","lines":[{"id":"c","zh":"C"}]},
           {"id":"v","title":"V","interlude":true,"lines":[{"id":"d","zh":"D"},{"id":"e","zh":"E"},{"id":"f","zh":"F"}]}],
         "flow":{"entries":{"s":0,"t":3,"v":5},"start":0,"code":[
           {"line":"a"},{"add":1,"value":1},{"line":"b"},{"line":"c"},{"add":1,"value":2},{"line":"d"},
           {"stopKey":2,"preset":"p1","choices":[{"label":"one","target":7},{"label":"two","target":8}]},
           {"line":"e"},{"line":"f"},{"stopKey":5,"end":true}]}}
        """#
        let index = try StoryIndex(story: JSONDecoder().decode(Story.self, from: Data(source.utf8)))
        var r = try ReaderCore(index:index)
        try r.navigate(.jump)
        try check(r.current?.id == "c" && r.cursor.flags[1] == 1 && r.trail.count == 1, "next chapter with flags")
        try r.rewind(to:0)
        try check(r.current?.id == "a" && r.cursor.flags.isEmpty, "single undo after a jump")
        try r.advance()
        try r.navigate(.rewind)
        try check(r.current?.id == "a" && r.cursor.flags.isEmpty, "rewind clears in-scene changes")
        try r.navigate(.cut)
        try check(r.current?.id == "d" && r.cursor.flags[1] == 3, "next interlude")
        var p = Preferences()
        let unanswered = try r.next(choice:nil, preferences:p)
        try check(r.preset == "p1" && r.awaitingChoice && unanswered.isEmpty, "ask by default")
        var old = r.cursor
        old.pc = 2
        old.stopKey = nil
        old.choiceLabels = ["old A","old B"]
        try r.restore(Bookmark(cursor:old,trail:[],timestamp:Date(),title:"",preview:""))
        try check(r.cursor.pc == 6 && r.choices.map(\.label) == ["one","two"], "older open menu migrates")
        try r.start(at:5,flags:r.cursor.flags)
        try r.navigate(.rewind)
        try check(r.current?.id == "d" && !r.awaitingChoice, "restore chapter start")
        p.choose("p1",1)
        let chosen = try r.next(choice:nil,preferences:p)
        try check(chosen == ["2.1"] && r.current?.id == "f" && !r.awaitingChoice, "stable key for preset")
        try r.start(at:0)
        try r.navigate(.warp)
        try check(r.awaitingChoice && r.cursor.pc == 6 && r.cursor.flags[1] == 3, "warp stops at menu")
        try r.advance(choice:0)
        try r.navigate(.warp)
        try check(r.finished, "end before another menu")
        old=r.cursor
        old.pc=5
        old.stopKey=nil
        try r.restore(Bookmark(cursor:old,trail:[],timestamp:Date(),title:"",preview:""))
        try check(r.finished && r.cursor.pc == 9, "old ending migrates")
        let rules = #"""
        "theme":{"navigation":{"paragraph":[0,3,5],"important":[4],"cancelSkip":[8],
              "rewind":{"0":"s","5":"v"},"exceptFrom":{}}},
        """#
        let marked = source.replacingOccurrences(of:#""scenes":["#,with:rules + #""scenes":["#)
        func scripted(_ text:String) throws -> ReaderCore {
            try ReaderCore(index:StoryIndex(story:JSONDecoder().decode(Story.self,from:Data(text.utf8))))
        }
        let restricted=marked.replacingOccurrences(of:#""exceptFrom":{}"#,with:#""exceptFrom":{},"endingLocks":["t"]"#)
        var ending=try scripted(restricted)
        try check(!ending.manualSlotsLocked && ending.permitsNavigation(.warp),"main controls available before ending")
        try ending.navigate(.cut)
        try check(ending.current?.id=="c" && ending.manualSlotsLocked && ending.permitsNavigation(.cut) &&
                  !ending.permitsNavigation(.jump) && !ending.permitsNavigation(.warp) &&
                  !ending.permitsNavigation(.rewind),"ending retains cut only")
        let held=try JSONDecoder().decode(Bookmark.self,from:JSONEncoder().encode(ending.snapshot()))
        try ending.start(at:3,separateEntry:true)
        try check(!ending.manualSlotsLocked && ending.permitsNavigation(.jump),"chapter entry bypasses ending wrapper")
        try ending.restore(held)
        try check(ending.manualSlotsLocked,"ending automatic save remembers limits")
        try ending.rewind(to:ending.trail.count-1)
        try check(!ending.manualSlotsLocked && ending.permitsNavigation(.rewind),"earlier chapter restores controls")
        try check((try? scripted(restricted.replacingOccurrences(of:#""endingLocks":["t"]"#,
                    with:#""endingLocks":["missing"]"#)))==nil,"unknown ending chapter")
        var route = try scripted(marked)
        var standalone = try scripted(marked)
        try standalone.start(at:0,separateEntry:true)
        try standalone.advance()
        try standalone.navigate(.rewind)
        try check(standalone.current?.id=="a" && standalone.cursor.independent,"retain directory entry on group restart")
        try standalone.navigate(.cut)
        try check(standalone.current?.id=="c" && !standalone.cursor.independent,"directory marker ends at the scene boundary")
        try route.navigate(.cut)
        try check(route.current?.id=="c" && route.cursor.flags[1]==1,"source paragraph instead of interlude")
        let save=try JSONDecoder().decode(Bookmark.self,from:JSONEncoder().encode(route.snapshot()))
        var continued=try scripted(marked)
        try continued.restore(save)
        try continued.navigate(.rewind)
        try check(continued.current?.id=="a" && continued.cursor.flags[1]==nil && !continued.cursor.independent,
                  "group entry retained across saves")
        try continued.rewind(to:continued.trail.count-1)
        try check(continued.current?.id=="c" && continued.cursor.flags[1]==1,"undo group restart")
        try route.navigate(.warp)
        try check(route.current?.id=="d" && route.cursor.flags[1]==3,"execute the assignment at an important marker")
        try route.navigate(.jump)
        try check(route.awaitingChoice && route.cursor.pc==6,"stop at a manual branch")
        try route.advance(choice:0)
        try route.navigate(.rewind)
        try check(route.current?.id=="d" && route.cursor.flags[1]==3,"restore flags before the next group")
        let passage=try route.navigate(.jump,preferences:p)
        try check(route.current?.id=="f" && route.cancelsSkip && passage.unlocks.contains("2.1"),
                  "a selected preset continues to the first forced stop")
        let variant=marked.replacingOccurrences(of:#"{"add":1,"value":2}"#,
                                               with:#"{"target":5,"tests":[{"flag":7,"op":"==","value":1}]}"#)
                          .replacingOccurrences(of:#""exceptFrom":{}"#,with:#""exceptFrom":{"5":4}"#)
        var bypass=try scripted(variant)
        try bypass.start(at:0,flags:[7:1])
        try bypass.navigate(.warp)
        try bypass.navigate(.rewind)
        try check(bypass.current?.id=="a","a bypassed rewind point must not replace the previous group")
        for edit in [(#""important":[4]"#,#""important":[40]"#),
                     (#""exceptFrom":{}"#,#""exceptFrom":{"5":4}"#),
                     (#""paragraph":[0,3,5]"#,#""paragraph":[0,3]"#)] {
            try check((try? scripted(marked.replacingOccurrences(of:edit.0,with:edit.1)))==nil,
                      "reject detached navigation markers")
        }
    }

    static func runProgram() throws {
        let source = #"""
        {"scenes":[{"id":"s","title":"Current","lines":[{"id":"a","zh":"甲"},{"id":"b","zh":"乙"},{"id":"c","zh":"丙"}]}],
         "flow":{"entries":{"s":0},"start":0,"additional":7,"code":[
           {"set":4,"value":11},{"line":"a"},{"add":4,"value":1},
           {"target":5,"tests":[{"flag":4,"op":"==","value":12}]},{"target":4},
           {"choices":[{"label":"one","target":6},{"label":"two","target":7,"tests":[{"flag":3,"op":"<","value":0}]}]},
           {"line":"b"},{"line":"c"},{"end":true}
         ]}}
        """#
        let index = try StoryIndex(story: JSONDecoder().decode(Story.self, from: Data(source.utf8)))
        var core = try ReaderCore(index: index)
        try check(core.cursor.flags[4] == 11, "set")
        try core.advance()
        try check(core.cursor.flags[4] == 12 && core.choices.count == 1, "conditional")
        try core.advance(choice: 0)
        try check(core.current?.id == "b", "jump")
        try core.rewind(to: 0)
        try check(core.cursor.flags[4] == 11, "flag rewind")
        try core.start(at: 7)
        try check(core.current?.id == "c", "additional")
        do {
            try core.start(at: 4)
            throw CheckError("unbounded loop accepted")
        } catch ReaderError.loop { }
        try check(core.current?.id == "c", "failed transition mutated prior position")
    }

    static func testInstaller(save: Bookmark) throws {
        let fs = FileManager.default
        let folder = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fs.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fs.removeItem(at: folder) }
        let docs = folder.appendingPathComponent("Docs")
        let bundle = folder.appendingPathComponent("Content")
        let storage = folder.appendingPathComponent("State")
        let paths = MediaPaths(documents: docs, packaged: bundle, storage: storage)
        let package = folder.appendingPathComponent("test.ffpack")
        func writePack(_ pairs: [(String, Data)], mode: String = "patch", broken: Bool = false,
                       project: String? = nil) throws {
            var files: [[String: Any]] = []
            for (name, bytes) in pairs {
                var digest = TestDigest()
                digest.append(bytes)
                let hash = broken ? String(repeating: "0", count: 64) : digest.hexDigest()
                files.append(["path": name, "size": bytes.count, "sha256": hash])
            }
            var manifest: [String: Any] = ["files": files, "mode": mode]
            manifest["project"] = project
            let json = try JSONSerialization.data(withJSONObject: manifest)
            var data = Data("FFPACK01".utf8)
            var length = UInt64(json.count).littleEndian
            withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
            data.append(json)
            for pair in pairs { data.append(pair.1) }
            try data.write(to: package)
        }
        let title = #"{"id":"test.one","scenes":[{"id":"test","title":"A","lines":[{"id":"t","zh":"ok"}]}]}"#
        let source = Data(title.utf8)
        let payload = Data(repeating: 91, count: 1_400_000)
        try writePack([("story.json", source), ("Voice/ja/test.m4a", payload)], mode: "full")
        let (installed, index) = try PackInstaller<TestDigest>(paths: paths).install(package)
        try check(index.story.scenes.count == 1, "decoded story")
        try check(installed.clips("test", preferred: .zh).first?.language == .ja, "Japanese fallback")
        try check(installed.asset("../story.json") == nil, "directory traversal")
        try check(installed.clips("..\\story", preferred: .ja).isEmpty, "bad stem")
        try writePack([("Voice/zh/test.m4a", payload)])
        let (patched, _) = try PackInstaller<TestDigest>(paths: installed).install(package)
        try check(patched.clips("test", preferred: .zh).map(\.language) == [.zh, .ja], "bilingual track")
        try writePack([("story.json", source)], broken: true)
        do {
            _ = try PackInstaller<TestDigest>(paths: patched).install(package)
            throw CheckError("checksum mismatch accepted")
        } catch ImportFailure.damaged { }
        try writePack([("Art/../../escape.png", Data([0]))])
        do {
            _ = try PackInstaller<TestDigest>(paths: patched).install(package)
            throw CheckError("malicious path accepted")
        } catch ImportFailure.badFile { }
        try writePack([("story.json", source)])
        do {
            _ = try PackInstaller<TestDigest>(paths: patched).install(package, cancelled: { true })
            throw CheckError("cancel ignored")
        } catch ImportFailure.cancelled { }
        let reopened = MediaPaths(documents: docs, packaged: bundle, storage: storage)
        try check(reopened.installed.count == 2, "atomic pointer was damaged")
        try check(try reopened.readStory().positions.count == 1, "reopen")
        try reopened.write(save, to: "slot01")
        try check(reopened.read(Bookmark.self, from: "slot01")?.cursor == save.cursor, "save slot round trip")
        try writePack([("story.json", source)], mode: "full")
        let (fresh, _) = try PackInstaller<TestDigest>(paths: reopened).install(package)
        try check(fresh.installed.count == 1, "replace")
        try check(fresh.clips("test", preferred: .ja).isEmpty, "stale audio")
        let replacement = Data(title.replacingOccurrences(of: "test.one", with: "test.two").utf8)
        try writePack([("story.json", replacement)], mode: "full", project: "test.two")
        let (both, two) = try PackInstaller<TestDigest>(paths: fresh).install(package)
        try check(two.story.projectID == "test.two" && both.catalog.works.count == 2, "project shelf")
        let profileA = both.saveArea(for: "test.one")
        let profileB = both.saveArea(for: "test.two")
        try profileA.write(save, to: "slot-0")
        try check(profileB.read(Bookmark.self, from: "slot-0") == nil, "save isolation")
        let words = Data(#"{"lines":{"t":{"text":"新译"}},"titles":{"test":"序幕"}}"#.utf8)
        let name = Data(#"{"lines":{"t":{"name":"甲"}}}"#.utf8)
        let original = Data(#"{"lines":{"t":{"name":"乙","text":"物語"}},"titles":{"test":"序章"}}"#.utf8)
        try writePack([("Locales/zh.json", words)], project: "test.one")
        let (onePatch, updated) = try PackInstaller<TestDigest>(paths: both).install(package)
        try check(updated.story.projectID == "test.one", "targeted another work")
        try writePack([("Locales/zh.json", name), ("Locales/ja.json", original)], project: "test.one")
        let (twoPatches, merged) = try PackInstaller<TestDigest>(paths: onePatch).install(package)
        try check(merged.line("t")?.zh == "新译" && merged.line("t")?.name == "甲", "text/name merge")
        try check(merged.line("t")?.ja == "物語" && merged.line("t")?.nameJa == "乙", "source update")
        try check(merged.story.scenes.first?.title == "序幕", "scene name update")
        try check(merged.story.scenes.first?.title(in: .ja) == "序章", "alternate title update")
        let (alternate, untouched) = try twoPatches.activate("test.two")
        try check(untouched.line("t")?.zh == "ok", "project localization isolation")
        let invalid = Data(#"{"lines":{"no-such-id":{"text":"bad"}}}"#.utf8)
        try writePack([("Locales/zh.json", invalid)], project: "test.one")
        do {
            _ = try PackInstaller<TestDigest>(paths: alternate).install(package)
            throw CheckError("invalid locale ID accepted")
        } catch ReaderError.invalidLocale { }
        let current = MediaPaths(documents: docs, packaged: bundle, storage: storage)
        try check(current.catalog.selected == "test.two", "failed install switched work")
        try check(try current.activate("test.one").1.line("t")?.zh == "新译", "reopened translated work")
    }

    static func testMigration(_ old:StoryIndex, _ updated:StoryIndex) throws {
        try check(old.story.projectID == updated.story.projectID, "unrelated books")
        var source = try ReaderCore(index:old)
        var current = try ReaderCore(index:updated)
        var counts = [0,0,0]
        var shifted = 0
        var menus = 0
        // Use the native archive format even for projects whose instructions were rearranged.
        let encoder=JSONEncoder(), decoder=JSONDecoder()
        let flags=[1:1, 2:3, 3:4, 4:5, 6:1, 9:2, 9991:1, 9999:0]
        var previous: Cursor?
        for (pc, op) in old.program.enumerated() {
            if let choices=op.choices, ReaderCore.available(choices,flags:flags).isEmpty {
                throw CheckError("migration test has no active option at \(pc)")
            }
            guard op.line != nil || op.choices != nil || op.end == true || op.unavailable == true else { continue }
            try source.start(at:pc,flags:flags)
            let snap=source.snapshot()
            let archive=Bookmark(cursor:snap.cursor,trail:previous.map { [$0] } ?? [],
                                 timestamp:snap.timestamp,title:snap.title,preview:snap.preview,
                                 label:"round trip",place:snap.place)
            try current.restore(decoder.decode(Bookmark.self, from:encoder.encode(archive)))
            try check(current.cursor.flags==flags, "flags changed during migration")
            if let line=op.line {
                try check(current.current?.id==line && current.scene?.id==source.scene?.id &&
                          current.current?.voice==source.current?.voice, "migrated line differs \(line)")
                counts[0]+=1
            } else if op.choices != nil {
                try check(current.awaitingChoice && current.choices.count == source.choices.count,
                          "migrated menu differs \(pc)")
                for offset in source.choices.indices {
                    try check(current.mark(for:offset)==source.mark(for:offset), "lost menu history")
                    var branch=current
                    try branch.advance(choice:offset)
                    menus+=1
                }
                counts[1]+=1
            } else {
                try check(current.finished && source.cursor.ended==current.cursor.ended,"migrated ending differs")
                counts[2]+=1
            }
            if pc != current.cursor.pc { shifted+=1 }
            if let previous {
                try current.rewind(to:0)
                try check(current.cursor.lineID==previous.lineID && current.cursor.flags==previous.flags,
                          "older trail did not survive")
            }
            previous=snap.cursor
        }
        try check(counts[0]==old.positions.count, "incomplete migration test")
        print("PASS: \(counts[0]) old lines, \(counts[1]) open menus, \(menus) available choices, \(counts[2]) final stops, \(shifted) offsets migrated")
    }

    /// A second interpreter computes witnesses outside of Swift. Every test
    /// starts at a public story entry, without writing to the live cursor.
    struct RouteReport: Decodable {
        struct Plan: Decodable {
            let start: Int
            let bits, steps, flags: [[Int]]
        }
        let summary: [String:Int]
        let playthroughs: [Plan]
    }

    static func verifyRoutes(_ index:StoryIndex, source:URL) throws {
        let planFile = source.deletingPathExtension().appendingPathExtension("routes.json")
        let report = try JSONDecoder().decode(RouteReport.self,from:Data(contentsOf:planFile))
        var seen = Set<String>(), heard = Set<String>(), visits = Set<Int>()
        var options = Set<[Int]>()
        var ends = Set<Int>()
        var reader = try ReaderCore(index:index)
        for run in report.playthroughs {
            try check(run.start == index.firstPC || run.start == index.additionalPC,"public entry")
            let toggles = Dictionary(uniqueKeysWithValues:run.bits.map { ($0[0],$0[1]) })
            try reader.start(at:run.start,flags:toggles)
            for step in run.steps {
                try check(step.count == 3 && step[0] <= step[1],"malformed route")
                for pc in step[0]...step[1] {
                    try check(reader.cursor.pc == pc, "unexpected destination, expected \(pc), got \(reader.cursor.pc)")
                    if step[2] == -2 {
                        try check(reader.finished && reader.cursor.ended, "terminal")
                        ends.insert(pc)
                        let end = reader.snapshot()
                        try reader.restore(end)
                        try check(reader.cursor == end.cursor,"terminal restore")
                    } else if step[2] == -1 {
                        if reader.atWait {
                            try check(reader.current?.voice == nil && reader.current?.zh == "", "silent control")
                            try reader.advance()
                        }
                        guard let item = reader.current, item.id == index.program[pc].line,
                              !reader.awaitingChoice, !reader.finished else { throw CheckError("text \(pc)") }
                        if seen.insert(item.id).inserted {
                            let checkpoint = reader.snapshot()
                            try reader.restore(checkpoint)
                            try check(reader.cursor == checkpoint.cursor,"line restore \(pc)")
                            if let voice = item.voice?.clean { heard.insert(voice) }
                        }
                        try reader.advance()
                    } else {
                        let chosen = step[2]
                        guard reader.choices.indices.contains(chosen),
                              let all = index.program[pc].choices else { throw CheckError("menu \(pc)") }
                        let visible = all.indices.filter { idx in
                            (all[idx].tests ?? []).allSatisfy { $0.passes(reader.cursor.flags) }
                        }
                        try check(visible.count == reader.choices.count,"selection filtering")
                        let branch = reader.snapshot()
                        let actual = visible[chosen]
                        options.insert([pc,actual])
                        visits.insert(pc)
                        try reader.restore(branch)
                        try reader.advance(choice:chosen)
                        let result = reader.cursor
                        try reader.rewind(to:reader.trail.count-1)
                        try check(reader.cursor == branch.cursor,"choice rewind \(pc)")
                        try reader.advance(choice:chosen)
                        try check(reader.cursor == result,"deterministic choice \(pc)")
                    }
                }
            }
            let flags = Dictionary(uniqueKeysWithValues:run.flags.map { ($0[0],$0[1]) })
            try check(reader.finished && reader.cursor.flags == flags,"terminal flags")
        }
        try check(seen == Set(index.positions.keys),"inaccessible lines \(index.positions.count-seen.count)")
        try check(heard == index.speechKeys,"inaccessible speech cues")
        try check(ends.count == report.summary["stops"] && report.summary["unavailable"] == 0,"ending coverage")
        try check(options.count == report.summary["options"],"selection coverage")
        print("PASS ROUTES: \(report.playthroughs.count) playthroughs, \(seen.count) lines restored, \(heard.count) speech keys, \(visits.count) menus, \(options.count) selections rewound, \(ends.count) endings")
    }

    static func exercise(_ index: StoryIndex) throws {
        var reader = try ReaderCore(index: index)
        var chapterCount = 0
        for scene in index.story.scenes where scene.included {
            try reader.start(chapter: scene.id)
            chapterCount += 1
        }
        var visited = Set<String>()
        var runs = 0
        for start in [index.firstPC, index.additionalPC].compactMap({ $0 }) {
            for strategy in 0 ..< 8 {
                try reader.start(at: start)
                var turns = 0
                var stops = 0
                while !reader.finished {
                    guard stops < 120_000 else { throw CheckError("nonterminating route") }
                    if reader.awaitingChoice {
                        let option = (strategy >> (turns % 3)) % reader.choices.count
                        let before = reader.snapshot()
                        try reader.restore(before)
                        try reader.advance(choice: option)
                        turns += 1
                    } else {
                        if let key = reader.current?.id { visited.insert(key) }
                        try reader.advance()
                    }
                    stops += 1
                }
                runs += 1
            }
        }
        print("PASS: \(index.positions.count) addresses, \(chapterCount) chapter starts, \(runs) sample traversals, \(visited.count) unique lines visited")
    }
}
