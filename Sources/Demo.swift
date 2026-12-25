import Foundation

/// Deterministic, original interface sample. Only used with the explicit -UITestDemo launch argument.
enum InterfaceDemo {
    static var data: Data {
        let json = #"""
        {
          "id": "local.fairies.sample",
          "title": "港湾的钟声",
          "subtitle": "FAIRIES",
          "start": "demo-a",
          "theme":{"style":"default","recalls":[
            {"id":"morning","number":1,"group":"海港","chapters":["demo-b","demo-c"],"flags":{"7":1}},
            {"id":"clock","number":2,"group":"海港","chapters":["demo-a"],"flags":{"7":0}}
          ]},
          "scenes": [
            {
              "id": "demo-a", "title": "停在清晨的钟",
              "lines": [
                { "id": "a.1", "name": "守钟人", "nameJa": "時計守", "place": "北塔 · 回廊",
                  "zh": "听见了吗？风从海上来，吹动了那只停了三年的钟。",
                  "ja": "聞こえた？　海からの風が、三年も止まっていたあの時計を動かしたんだ。" },
                { "id": "a.2", "place": "北塔 · 回廊",
                  "zh": "铜质指针微微一颤。塔下，一盏接一盏的街灯熄灭了。",
                  "ja": "真鍮の針がかすかに震えた。塔の下では、街灯が一つ、また一つと消えていった。" },
                { "id": "a.3", "name": "守钟人", "nameJa": "時計守", "place": "北塔 · 回廊",
                  "zh": "天快亮了。你想去哪里看日出？", "ja": "もうすぐ夜が明ける。どこで朝日を見たい？" }
              ],
              "choices": [
                { "label": "沿着石阶登上塔顶", "target": "demo-b" },
                { "label": "去海边等第一艘渡船", "target": "demo-c" }
              ]
            },
            {
              "id": "demo-b", "title": "塔尖上的风",
              "lines": [
                { "id": "b.1", "place": "北塔 · 塔顶", "zh": "第一缕阳光照在风向标上。我们站得那么高，影子落在遥远的屋顶。", "ja": "朝一番の光が風見鶏を照らす。こんなに高くまで登ったから、影は遠い屋根まで伸びていた。" }
              ]
            },
            {
              "id": "demo-c", "title": "晨渡",
              "lines": [
                { "id": "c.1", "place": "海边 · 码头", "zh": "摆渡人收起缆绳。远处的塔顶传来新的一声钟响。", "ja": "渡し守が綱を解く。遠くの塔から、また鐘の音がした。" }
              ]
            }
          ]
        }
        """#
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-CollectionProof") {
            let keys = ["galleryPending","testHarbor"] + (0..<20).flatMap { ["galleryClosed_\($0)","galleryCounter_\($0)"] }
            let names = keys.map { "\"\($0)\":\"Art/\($0).png\"" }.joined(separator:",")
            let fields = #"""
            "style":"original","sprites":{\#(names)},
            "pictures":[{"bg":"Art/settings1.png"},{"bg":"Art/settings2.png"},{"bg":"Art/river.png"}],
            "pictureIndex":{"Art/settings1.png":"Art/river.png"},
            "controls":{"cells":{"testHarbor":1},"pictures":[
              {"title":"港湾","slot":"testHarbor","cards":[[0,1],[2]],"progress":[
                {"position":0,"groups":[{"key":"0000000000000000","indices":[0]},{"key":"1111111111111111","indices":[1]}]},
                {"position":2,"groups":[{"key":"2222222222222222","indices":[2]}]}]}],
              "pictureMarks":{"a.1":{"regular":"0000000000000000"},"a.2":{"regular":"1111111111111111"},
                              "b.1":{"regular":"2222222222222222"}}}
            """#
            let fixture=json.replacingOccurrences(of:#""style":"default""#,with:fields)
            return Data(fixture.utf8)
        }
        if ProcessInfo.processInfo.arguments.contains("-RouteProof") {
            let fixture = json.replacingOccurrences(of:#""start": "demo-a""#, with:#"""
            "start": "demo-a",
            "flow":{"start":0,"entries":{"demo-a":0},"code":[{"line":"a.1"},
              {"stopKey":901,"choices":[{"label":"登上塔顶","target":2},{"label":"到码头","target":4}]},
              {"line":"a.2"},{"end":true},{"line":"a.3"},{"end":true}]}
            """#).replacingOccurrences(of:#""id": "demo-a""#, with:#"""
            "id": "demo-a",
            "routes":[
              {"id":"catalog-tower","title":"登上塔顶","detail":"NORTH","count":2,"flags":{},"choices":{"901":0}},
              {"id":"catalog-ferry","title":"到码头","detail":"SOUTH","count":2,"flags":{},"choices":{"901":1}}
            ],
            "originalPages":[{"id":"saved-note","position":2,"zh":"钟楼的旧时刻表。"}]
            """#)
            // Keep this long catalogue in the simulator fixture only. The
            // original recall groups and the ordinary chapter stay unchanged.
            let signals = (1...76).map { n in
                #"{"id":"catalog-harbor-\#(n)","title":"港口信号 \#(n)","detail":"SIGNAL\#(n)","count":1,"flags":{"40":\#(n)},"choices":{}}"#
            }.joined(separator: ",")
            let longCatalogue = fixture.replacingOccurrences(of: #""id": "demo-c""#,
                with: #""id": "demo-c","routes":[\#(signals)]"#)
            return Data(longCatalogue.utf8)
        }
        if ProcessInfo.processInfo.arguments.contains("-MediaDemo") {
            let fixture = json.replacingOccurrences(of:#""start": "demo-a""#,
                with:#""start": "demo-a", "toggles":[{"flag":9993,"label":"动态特写","enabled":true}]"#)
            return Data(fixture.utf8)
        }
        if ProcessInfo.processInfo.arguments.contains("-RenderProof") {
            return Data(json.replacingOccurrences(of:#""id": "a.1""#,
                with:#""id": "a.1", "bg": "Art/base.png", "layers": [{"path":"Art/overlay.png","x":-200,"y":0}]"#).utf8)
        }
        if ProcessInfo.processInfo.arguments.contains("-LongTextCheck") {
            let paragraph = String(repeating:"海风从塔楼的一侧穿过，吹动了铜质指针。", count:3) + "这是最后一行。"
            let fixture = json.replacingOccurrences(of:"听见了吗？风从海上来，吹动了那只停了三年的钟。",with:paragraph)
                .replacingOccurrences(of:#""id": "a.1""#, with:#""id": "a.1", "voice": "fixture.a""#)
            return Data(fixture.utf8)
        }
        #endif
        return Data(json.utf8)
    }

    static func sample() throws -> StoryIndex {
        try StoryIndex(story: JSONDecoder().decode(Story.self, from: data))
    }
}
