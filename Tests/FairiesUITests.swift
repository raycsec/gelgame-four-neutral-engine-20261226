import XCTest
import UIKit

/// Every run gets an isolated, empty on-device profile. The app creates a tiny synthetic FFPACK01
/// when the importer is tapped, then uses its normal SHA-256 verifier and install transaction.
final class FairiesUITests: XCTestCase {
    @MainActor
    private func requireWide(_ app: XCUIApplication, _ whereAt: String) {
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 8))
        RunLoop.current.run(until: Date().addingTimeInterval(0.85))
        if whereAt.contains("tablet") {
            // Measure the game itself. In a resizable window the system's coordinate axes
            // may be exchanged, but the game must occupy both physical screen axes.
            let bounds = window.frame
            XCTAssertGreaterThan(max(bounds.width,bounds.height),1100)
            XCTAssertGreaterThan(min(bounds.width,bounds.height),760)
        } else {
            XCTAssertGreaterThan(window.frame.width, window.frame.height, "Expected landscape in " + whereAt)
        }
        print("Landscape checked", whereAt, window.frame)
    }

    @MainActor
    func testFilesAndTransfer() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-SessionCheck", "-FilesProof", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }
        tap("start", in: app)
        tap("next-line", in: app)
        expectLine("铜质指针", in: app)
        // Restart on the resume sheet enters the reader immediately. Archive
        // the session via the in-game menu so the title controls are visible.
        tap("reader-menu", in: app)
        tap("return-home", in: app)
        tap("confirm", in: app)
        tap("chapters", in: app)
        tap("manage-works", in: app)
        for key in ["export-saves", "import-saves", "read-settings"] {
            let button = control(key, in: app)
            XCTAssertTrue(button.waitForExistence(timeout: 10))
            XCTAssertGreaterThanOrEqual(button.frame.height, 43.9)
        }
        tap("read-settings", in: app)
        tap("export-saves", in: app)
        func report(_ phrase: String) {
            let predicate = NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "files-report", phrase)
            let label = app.descendants(matching: .any).matching(predicate).firstMatch
            XCTAssertTrue(label.waitForExistence(timeout: 12), "Save exchange missing \(phrase)")
        }
        report(".vnsave")
        capture("Editable Files and save export")
        tap("import-saves", in: app)
        report("已新增")
        tap("panel-done", in: app)
        XCTAssertTrue(control("manage-works",in:app).waitForExistence(timeout:6))
        tap("panel-done",in:app)
        tap("load", in: app)
        XCTAssertTrue(control("load-19", in: app).waitForExistence(timeout: 9))
        XCTAssertTrue(control("load-19", in: app).isEnabled)
    }

    @MainActor
    func testSessionArchiveAndResume() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-SessionCheck", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }
        tap("start", in: app)
        tap("next-line", in: app)
        expectLine("铜质指针", in: app)
        tap("history", in: app)
        XCTAssertTrue(control("current-transcript", in: app).waitForExistence(timeout: 6))
        tap("panel-done", in: app)
        app.terminate()
        app.launch()
        XCTAssertTrue(control("resume-auto",in:app).waitForExistence(timeout:14))
        capture("Return to prior session")
        tap("resume-auto", in: app)
        expectLine("铜质指针", in: app)
        tap("next-line", in: app)
        expectLine("天快亮了", in: app)
        RunLoop.current.run(until:Date().addingTimeInterval(0.25))
        app.terminate()
        app.launch()
        tap("restart-new", in: app)
        expectLine("那只停了三年的钟",in:app)
        tap("classic-load", in: app)
        XCTAssertTrue(control("load-1",in:app).waitForExistence(timeout:6))
        XCTAssertTrue(control("load-2",in:app).isEnabled)
        capture("Preserved prior sessions")
        tap("load-1", in:app)
        tap("confirm",in:app)
        expectLine("铜质指针",in:app)
    }

    @MainActor
    func testAuditionAndUnavailableHistoryCue() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        app.launchArguments = ["-VoiceProof","-BadVoice","-LaunchVoiceProof"]
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(control("skip-intro",in:app).waitForExistence(timeout:42))
        XCTAssertTrue(control("chapters",in:app).waitForExistence(timeout:18))
        XCTAssertFalse(control("skip-intro",in:app).exists)
        tap("settings", in: app)
        // This value is produced by the player meter. A missing logo call,
        // a second call or the library's first take all yield another event.
        let master = control("voice-preview", in:app)
        expectSound("#1 ja-launch-check@100:solo:file", at:"voice-preview", in:app)
        XCTAssertTrue(master.isHittable)
        XCTAssertGreaterThanOrEqual(master.frame.height,43.9)
        tap("voice-preview", in:app)
        expectSound("#2 ja-master-check@100:solo:file", at:"voice-preview", in:app)
        let beforeDrag = master.value as? String ?? ""
        let slider = control("settings-voice", in:app)
        XCTAssertTrue(slider.isHittable)
        XCTAssertEqual(slider.elementType,.slider)
        XCTAssertGreaterThanOrEqual(slider.frame.height,43.95)
        slider.adjust(toNormalizedSliderPosition:0.57)
        expectSound("ja-master-check@100:solo:file", at:"voice-preview", in:app, after:beforeDrag)
        let afterDrag = master.value as? String ?? ""
        tap("settings-voice-min", in:app)
        // The label is part of the preview button, so inspect the slider
        // directly instead of depending on a nested accessibility element.
        let mutedValue = String(describing:slider.value)
        XCTAssertFalse(control("reference-stop",in:app).isEnabled)
        tap("settings-voice-max", in:app)
        XCTAssertNotEqual(mutedValue,String(describing:slider.value))
        expectSound("ja-master-check@100:solo:file", at:"voice-preview", in:app, after:afterDrag)
        capture("Logo call and distinct master voice preview")
        let sampleButton = control("reference-play-1", in: app)
        XCTAssertTrue(sampleButton.waitForExistence(timeout: 8))
        XCTAssertGreaterThanOrEqual(sampleButton.frame.height, 44)
        tap("reference-play-1", in: app)
        expectSound("ja-sample-check@100:solo:file", at:"reference-play-1", in:app)
        let firstPlayback = sampleButton.value as? String ?? ""
        tap("reference-stop", in: app)
        XCTAssertFalse(control("reference-stop", in: app).isEnabled)
        let gain = control("reference-gain-1", in: app)
        XCTAssertTrue(gain.isHittable)
        gain.adjust(toNormalizedSliderPosition: 0.65)
        expectSound("ja-sample-check@100:solo:file", at:"reference-play-1", in:app, after:firstPlayback)
        tap("settings-revert", in: app)
        tap("confirm", in: app)
        XCTAssertFalse(control("settings-revert", in: app).isEnabled)
        tap("panel-done", in: app)
        XCTAssertTrue(control("start",in:app).waitForExistence(timeout:6))
        XCTAssertFalse(control("game-settings",in:app).exists)
        tap("chapters",in:app)
        tap("music",in:app)
        let level = control("music-volume",in:app)
        XCTAssertTrue(level.waitForExistence(timeout:8))
        XCTAssertEqual(level.elementType,.slider)
        XCTAssertGreaterThanOrEqual(level.frame.height,43.95)
        level.adjust(toNormalizedSliderPosition:0.37)
        let renderedPercent = control("music-volume-value",in:app).label
        let percent = Int(renderedPercent.replacingOccurrences(of:"%",with:"")) ?? -1
        XCTAssertTrue((20...55).contains(percent),renderedPercent)
        tap("music-volume-min", in: app)
        XCTAssertEqual(control("music-volume-value", in: app).label, "0%")
        tap("music-volume-max", in: app)
        XCTAssertEqual(control("music-volume-value", in: app).label, "100%")
        XCTAssertTrue(control("track0",in:app).isSelected)
        XCTAssertFalse(control("trackPause",in:app).isEnabled)
        tap("trackNext",in:app)
        let chosen = control("track1",in:app)
        XCTAssertTrue(chosen.isSelected)
        tap("trackStop",in:app)
        XCTAssertTrue(chosen.isSelected)
        XCTAssertFalse(control("trackPause",in:app).isEnabled)
        tap("trackPlay",in:app)
        XCTAssertEqual(chosen.value as? String,"正在播放")
        tap("trackPause",in:app)
        XCTAssertEqual(chosen.value as? String,"已暂停")
        tap("trackPlay",in:app)
        XCTAssertEqual(chosen.value as? String,"正在播放")
        tap("trackStop",in:app)
        tap("trackNext",in:app)
        XCTAssertTrue(control("track0",in:app).isSelected)
        tap("trackPrev",in:app)
        XCTAssertTrue(chosen.isSelected)
        tap("sound-library",in:app)
        tap("sound-item-0",in:app)
        expectSound("ja-library-check@100:solo:file",at:"sound-count",in:app)
        tap("sound-stop",in:app)
        XCTAssertFalse(control("sound-stop",in:app).isEnabled)
        tap("sound-section-effect",in:app)
        tap("sound-item-0",in:app)
        expectSound("ja-effect-check@100:solo:file",at:"sound-count",in:app)
        tap("sound-back",in:app)
        tap("panel-done",in:app)
        tap("music",in:app)
        XCTAssertTrue(chosen.isSelected)
        XCTAssertFalse(control("trackPause",in:app).isEnabled)
        tap("trackPlay",in:app)
        XCTAssertEqual(chosen.value as? String,"正在播放")
        tap("panel-done",in:app)
        tap("panel-done",in:app)
        tap("start",in:app)
        expectSound("ja-t0@100:music:file",at:"playback-rate",in:app)
        tap("next-line",in:app)
        tap("history",in:app)
        tap("history-replay-current",in:app)
        let p = NSPredicate(format:"identifier == %@ AND label CONTAINS %@","history-feedback","没有可播放")
        XCTAssertTrue(app.descendants(matching:.any).matching(p).firstMatch.waitForExistence(timeout:6))
        let stale = control("history-feedback",in:app).value as? String ?? ""
        tap("history-replay-0",in:app)
        expectSound("ja-t0@100:music:file",at:"history-feedback",in:app,after:stale)
        tap("panel-done",in:app)
        expectLine("铜质指针",in:app)
        tap("reader-menu",in:app)
        tap("menu-speakers",in:app)
        tap("settings-tab-0",in:app)
        let previousSample = master.value as? String ?? ""
        tap("voice-preview",in:app)
        expectSound("ja-master-check@100:music:file",at:"voice-preview",in:app,after:previousSample)
        tap("panel-done",in:app)
        XCTAssertTrue(control("menu-speakers",in:app).waitForExistence(timeout:5))
        tap("panel-done",in:app)
        expectLine("铜质指针",in:app)
        tap("next-line",in:app)
        tap("next-line",in:app)
        tap("choice-0",in:app)
        expectLine("第一缕阳光",in:app)
        tap("history",in:app)
        XCTAssertTrue(control("current-transcript",in:app).waitForExistence(timeout:5))
        XCTAssertFalse(control("history-replay-current",in:app).exists)
    }

    @MainActor
    func testPhotoWithoutReaderOrHUD() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        app.launchArguments = ["-ClassicDemo","-UITestDemo","-RenderProof","-PhotoProof",
                               "-RendererCadence","high","-RendererFrameCounter","YES",
                               "-RendererResolution","p1080","-RendererMetalFX","YES"]
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        func observed(_ text:String) {
            let event = NSPredicate(format:"identifier == %@ AND value CONTAINS %@","scene-surface",text)
            let match = app.descendants(matching:.any).matching(event).firstMatch
            XCTAssertTrue(match.waitForExistence(timeout:30),"Export missing \(text), actual \(String(describing:control("scene-surface",in:app).value))")
        }
        observed("HUD-on")
        expectLine("那只停了三年的钟",in:app)
        capture("Performance overlay separate from scene")
        tap("export-png",in:app)
        observed("HUD-on clean-visible")
        tap("hide",in:app)
        observed("HUD-off clean-visible")
        XCTAssertFalse(control("reader-menu",in:app).exists)
        let center = app.windows.firstMatch.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.42))
        center.press(forDuration:0.88)
        observed("HUD-off clean-hidden")
        center.tap()
        observed("HUD-on clean-hidden")
        expectLine("那只停了三年的钟",in:app)
    }

    @MainActor
    func testMenuReturnsToItsParent() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ClassicDemo"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        tap("start",in:app)
        tap("next-line",in:app)
        expectLine("铜质指针",in:app)
        tap("reader-menu",in:app)
        func menuVisible() {
            XCTAssertTrue(control("game-settings",in:app).waitForExistence(timeout:8))
            XCTAssertTrue(control("menu-saves",in:app).isHittable)
            XCTAssertFalse(control("next-line",in:app).exists)
        }
        menuVisible()
        tap("menu-help",in:app)
        XCTAssertTrue(control("help-done",in:app).waitForExistence(timeout:6))
        XCTAssertFalse(control("menu-saves",in:app).exists)
        tap("help-done",in:app)
        menuVisible()
        for (open,verify) in [("game-settings","settings-tab-0"),("menu-speakers","settings-tab-3"),
                              ("menu-saves","switch-slots"),("menu-load","load-1"),
                              ("menu-history","current-transcript"),("menu-library","chapter-search")] {
            tap(open,in:app)
            XCTAssertTrue(control(verify,in:app).waitForExistence(timeout:6),open)
            XCTAssertFalse(control("menu-saves",in:app).exists)
            if open == "game-settings" {
                tap("settings-tab-1",in:app)
                XCTAssertTrue(control("settings-tab-1",in:app).isSelected)
                XCTAssertFalse(control("next-line",in:app).exists)
            }
            if open == "menu-library" {
                XCTAssertFalse(control("chapter-originals", in: app).exists)
                XCTAssertFalse(control("chapter-scenes-demo-a", in: app).exists)
            }
            tap("panel-done",in:app)
            menuVisible()
        }
        tap("menu-chronicle",in:app)
        tap("manage-works",in:app)
        XCTAssertTrue(control("read-settings",in:app).waitForExistence(timeout:6))
        tap("panel-done",in:app)
        XCTAssertTrue(control("chapters-index",in:app).waitForExistence(timeout:6))
        tap("chapters-index",in:app)
        XCTAssertTrue(control("chapter-search",in:app).waitForExistence(timeout:6))
        tap("recall-item-morning",in:app)
        // The phone margin may fit fewer glyphs than the tablet's bottom bar.
        // Verify every announced page before requiring a change of story line.
        func readRecallLine(_ phrase:String) {
            expectLine(phrase,in:app)
            let plateID = control("subtitle-text",in:app).exists ? "subtitle-text" : "history"
            let plate = control(plateID,in:app)
            XCTAssertTrue(plate.waitForExistence(timeout:6))
            if let text = plate.value as? String, !text.isEmpty {
                guard text.hasPrefix("第1页，共"), text.hasSuffix("页"),
                      let count = Int(text.dropFirst("第1页，共".count).dropLast()), (2...8).contains(count)
                else { XCTFail("Unexpected page marker \(text)"); return }
                for number in 2...count {
                    let prior = plate.label
                    tap("next-line",in:app)
                    let predicate = NSPredicate(format:"identifier == %@ AND value == %@",
                        plateID,"第\(number)页，共\(count)页")
                    let updated = app.descendants(matching:.any).matching(predicate).firstMatch
                    XCTAssertTrue(updated.waitForExistence(timeout:6))
                    XCTAssertNotEqual(updated.label,prior)
                    expectLine(phrase,in:app)
                }
            }
            tap("next-line",in:app)
        }
        readRecallLine("第一缕阳光")
        readRecallLine("摆渡人")
        XCTAssertTrue(control("recall-item-morning",in:app).waitForExistence(timeout:8))
        tap("panel-done",in:app)
        XCTAssertTrue(control("chapters-index",in:app).waitForExistence(timeout:6))
        tap("panel-done",in:app)
        menuVisible()
        capture("Returned to game menu")
        tap("panel-done",in:app)
        expectLine("铜质指针",in:app)
        // A direct dock shortcut has no intervening menu.
        tap("classic-save",in:app)
        tap("panel-done",in:app)
        expectLine("铜质指针",in:app)
        tap("reader-menu",in:app)
        tap("game-settings",in:app)
        tap("panel-done",in:app)
        menuVisible()
        app.windows.firstMatch.coordinate(withNormalizedOffset:CGVector(dx:0.043,dy:0.16)).tap()
        expectLine("铜质指针",in:app)
        XCTAssertFalse(control("game-settings",in:app).exists)

        // Confirmations own the blank screen margin, even outside the 16:9 panel.
        let window = app.windows.firstMatch
        let viewWidth = window.frame.width
        let viewHeight = window.frame.height
        let horizontal = (viewWidth - viewHeight * 16 / 9) / 2
        let vertical = (viewHeight - viewWidth * 9 / 16) / 2
        if horizontal >= 50 || vertical >= 58 {
            let gutter = horizontal >= 50
                ? CGVector(dx: 1 - 0.64 * horizontal / viewWidth, dy: 0.19)
                : CGVector(dx: 0.43, dy: 0.71 * vertical / viewHeight)
            let marker = control("next-line", in: app).label
            for placement in ["layout-overlay", "layout-margin"] {
                tap("reader-menu", in: app)
                tap("game-settings", in: app)
                tap("settings-tab-1", in: app)
                tap(placement, in: app)
                XCTAssertTrue(control(placement, in: app).isSelected)
                tap("panel-done", in: app)
                menuVisible()
                reveal("return-home", in: "menu-actions", app: app).tap()
                XCTAssertTrue(control("cancel", in: app).waitForExistence(timeout: 6))
                window.coordinate(withNormalizedOffset: gutter).tap()
                XCTAssertTrue(control("return-home", in: app).waitForExistence(timeout: 6))
                XCTAssertTrue(control("return-home", in: app).isHittable)
                XCTAssertFalse(control("cancel", in: app).exists)
                XCTAssertFalse(control("next-line", in: app).exists)
                window.coordinate(withNormalizedOffset: gutter).tap()
                XCTAssertTrue(control("next-line", in: app).waitForExistence(timeout: 6))
                XCTAssertEqual(control("next-line", in: app).label, marker)
                XCTAssertFalse(control("return-home", in: app).exists)
            }
        }

        // This fixture has two routes with the same opening and different second
        // lines. Start away from the first line to prove that neither replay nor
        // reading the retained note moves the original session.
        app.terminate()
        app.launchArguments = ["-ClassicDemo", "-UITestDemo", "-RouteProof"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(control("next-line", in: app).waitForExistence(timeout: 30))
        readRecallLine("听见了吗？风从海上来")
        tap("choice-0", in: app)
        expectLine("铜质指针微微一颤", in: app)
        tap("reader-menu", in: app)
        tap("menu-library", in: app)
        let chapter = control("chapter-start-demo-b", in: app)
        let scenes = control("chapter-scenes-demo-a", in: app)
        XCTAssertTrue(chapter.waitForExistence(timeout: 8))
        XCTAssertFalse(control("chapter-scenes-demo-b", in: app).exists)
        XCTAssertGreaterThanOrEqual(scenes.frame.height, 44)
        tap("chapter-branches", in: app)
        XCTAssertFalse(chapter.exists)
        let search = control("chapter-search", in: app)
        search.tap()
        search.typeText("north\n")
        XCTAssertTrue(scenes.waitForExistence(timeout: 6))
        let y = scenes.frame.midY
        tap("chapter-scenes-demo-a", in: app)
        let tower = control("chapter-route-catalog-tower", in: app)
        let ferry = control("chapter-route-catalog-ferry", in: app)
        XCTAssertTrue(tower.waitForExistence(timeout: 6))
        XCTAssertTrue(tower.label.contains("NORTH"))
        XCTAssertTrue(ferry.label.contains("SOUTH"))
        XCTAssertGreaterThanOrEqual(tower.frame.height, 44)
        XCTAssertFalse(search.exists)
        tap("chapter-scenes-back", in: app)
        XCTAssertEqual(search.value as? String, "north")
        XCTAssertEqual(scenes.frame.midY, y, accuracy: 3)
        XCTAssertEqual(control("chapter-branches", in: app).value as? String, "已选")
        tap("chapter-search-clear", in: app)
        tap("chapter-originals", in: app)
        tap("chapter-scenes-demo-a", in: app)
        let note = control("chapter-original-saved-note", in: app)
        XCTAssertTrue(note.waitForExistence(timeout: 6))
        XCTAssertEqual(note.label, "钟楼的旧时刻表。")
        XCTAssertEqual(control("chapter-originals-title", in: app).label, "原作保留 · 正常流程跳过")
        tap("chapter-jump-route-start", in: app)
        for (id, next) in [("catalog-tower", "铜质指针微微一颤"), ("catalog-ferry", "天快亮了")] {
            tap("chapter-route-" + id, in: app)
            readRecallLine("听见了吗？风从海上来")
            XCTAssertFalse(control("choice-0", in: app).exists)
            readRecallLine(next)
            XCTAssertTrue(control("chapter-scenes-back", in: app).waitForExistence(timeout: 8))
            XCTAssertTrue(control("chapter-route-" + id, in: app).isHittable)
        }
        tap("chapter-scenes-back", in: app)
        XCTAssertEqual(control("chapter-originals", in: app).value as? String, "已选")
        tap("chapter-originals", in: app)
        XCTAssertTrue(chapter.waitForExistence(timeout: 5))
        // Open the last of 76 authored entries through the global trigger
        // search. A return must reveal it in the unfiltered list, not row one.
        search.tap()
        search.typeText("signal76\n")
        XCTAssertFalse(scenes.exists)
        tap("chapter-scenes-demo-c", in: app)
        let last = control("chapter-route-catalog-harbor-76", in: app)
        let first = control("chapter-route-catalog-harbor-1", in: app)
        XCTAssertTrue(last.waitForExistence(timeout: 8))
        XCTAssertTrue(last.isHittable)
        XCTAssertFalse(control("chapter-originals-title", in: app).exists)
        tap("chapter-route-catalog-harbor-76", in: app)
        readRecallLine("摆渡人")
        XCTAssertTrue(last.waitForExistence(timeout: 8))
        XCTAssertTrue(last.isHittable)
        tap("chapter-jump-route-start", in: app)
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        XCTAssertTrue(first.isHittable)
        control("chapter-scene-list", in: app).swipeUp()
        XCTAssertFalse(first.isHittable)
        let local = control("route-search", in: app)
        local.tap()
        local.typeText("signal52\n")
        let found = control("chapter-route-catalog-harbor-52", in: app)
        XCTAssertTrue(found.waitForExistence(timeout: 6))
        XCTAssertTrue(found.isHittable)
        XCTAssertFalse(last.exists)
        tap("chapter-route-catalog-harbor-52", in: app)
        readRecallLine("摆渡人")
        XCTAssertTrue(found.waitForExistence(timeout: 8))
        XCTAssertEqual(local.value as? String, "signal52")
        tap("chapter-scenes-back", in: app)
        XCTAssertEqual(search.value as? String, "signal76")
        tap("chapter-search-clear", in: app)
        XCTAssertTrue(chapter.waitForExistence(timeout: 5))
        tap("panel-done", in: app)
        menuVisible()
        tap("panel-done", in: app)
        expectLine("铜质指针微微一颤", in: app)
    }

    @MainActor
    func testHistoryAudioReplay() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-VoiceProof"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(control("start",in:app).waitForExistence(timeout:36))
        tap("start",in:app)
        // The sequence is incremented by the live player only after its clock
        // advances with non-silent samples. A stale label cannot pass a repeat.
        func heard(_ ordinal:Int, _ key:String, history:Bool = false, cached:Bool = false) {
            let element = history ? "history-feedback" : "playback-rate"
            let event = "#\(ordinal) \(key)@100:music" + (cached ? ":cached" : "")
            let predicate = NSPredicate(format:"identifier == %@ AND value CONTAINS %@",element,event)
            let check = app.descendants(matching:.any).matching(predicate).firstMatch
            XCTAssertTrue(check.waitForExistence(timeout:14),
                          "Missing \(event), value: \(String(describing:control(element,in:app).value))")
            print("VERIFIED REPLAY \(event)")
        }
        heard(1,"ja-t0")
        tap("next-line",in:app)
        // Only normal-speed AVAudioPlayer takes consume the compressed cache.
        heard(2,"zh-t1",cached:true)
        let plate = control("subtitle-text",in:app).exists ? "subtitle-text" : "history"
        tap(plate,in:app)
        XCTAssertTrue(control("current-transcript",in:app).waitForExistence(timeout:5))
        for id in ["history-line-0","history-line-current","history-replay-current","history-replay-0"] {
            let button = control(id,in:app)
            XCTAssertTrue(button.isHittable, id)
            XCTAssertGreaterThanOrEqual(button.frame.width,44)
            XCTAssertGreaterThanOrEqual(button.frame.height,44)
        }
        tap("history-line-0",in:app)
        heard(3,"ja-t0",history:true)
        tap("history-replay-current",in:app)
        heard(4,"zh-t1",history:true)
        capture("Transcript with measured speech")
        tap("history-replay-current",in:app)
        heard(5,"zh-t1",history:true)
        tap("history-line-current",in:app)
        heard(6,"zh-t1",history:true)
        tap("history-replay-0",in:app)
        heard(7,"ja-t0",history:true)
        tap("panel-done",in:app)
        expectLine("铜质指针",in:app)
        tap("replay",in:app)
        heard(8,"zh-t1")
        tap("reader-menu",in:app)
        tap("menu-replay",in:app)
        heard(9,"zh-t1")
        tap("reader-menu",in:app)
        tap("text-placement",in:app)
        tap("replay",in:app)
        heard(10,"zh-t1")
        tap("history",in:app)
        tap("history-replay-0",in:app)
        heard(11,"ja-t0",history:true)
        tap("panel-done",in:app)
        expectLine("铜质指针",in:app)
        tap("next-line",in:app)
        heard(12,"ja-t2",cached:true)
        expectLine("天快亮了",in:app)
        // A fresh 4.5-second take leaves time to switch while it is audible.
        // This marker requires a non-zero source offset, PCM and a live clock.
        tap("previous-line",in:app)
        heard(13,"zh-t1")
        tap("playback-rate",in:app)
        let resumed = NSPredicate(format:"identifier == %@ AND value CONTAINS %@",
                                  "playback-rate","#14 zh-t1@125:music:pitch:resumed")
        XCTAssertTrue(app.descendants(matching:.any).matching(resumed).firstMatch.waitForExistence(timeout:8),
                      "Voice did not resume at its existing offset after changing speed")
        expectLine("铜质指针",in:app)
        tap("reader-menu",in:app)
        tap("game-settings",in:app)
        tap("voice-preview",in:app)
        // The story runs at 1.25x while the reference remains at 1x.
        expectSound("#15 ja-master-check@100:music:file",at:"voice-preview",in:app)
        tap("panel-done",in:app)
        XCTAssertTrue(control("game-settings",in:app).waitForExistence(timeout:6))
        XCTAssertTrue(control("menu-replay",in:app).isEnabled)
        XCTAssertFalse(control("voice-preview",in:app).exists)
        XCTAssertFalse(control("next-line",in:app).exists)
        tap("menu-replay",in:app)
        expectSound("#16 zh-t1@125:music:pitch",at:"playback-rate",in:app)
        expectLine("铜质指针",in:app)
        tap("history",in:app)
        tap("history-replay-0",in:app)
        expectSound("#17 ja-t0@125:music:pitch",at:"history-feedback",in:app)
        tap("history-replay-current",in:app)
        expectSound("#18 zh-t1@125:music:pitch",at:"history-feedback",in:app)
        tap("panel-done",in:app)
        tap("playback-rate",in:app)
        tap("replay",in:app)
        expectSound("#19 zh-t1@150:music:pitch",at:"playback-rate",in:app)
        tap("replay",in:app)
        expectSound("#20 zh-t1@150:music:pitch",at:"playback-rate",in:app)
        expectLine("铜质指针",in:app)
    }

    @MainActor
    func testFirstBottomSwipeKeepsGameInForeground() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ClassicDemo","-UITestDemo"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        expectLine("那只停了三年的钟",in:app)
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:1))
            .withOffset(CGVector(dx:0,dy:-1))
        let end = window.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.48))
        start.press(forDuration:0.04,thenDragTo:end,withVelocity:.fast,thenHoldForDuration:0)
        RunLoop.current.run(until:Date().addingTimeInterval(0.9))
        capture("First bottom swipe in the reader")
        XCTAssertEqual(app.state,.runningForeground)
        XCTAssertFalse(control("current-transcript",in:app).exists, "A system gesture opened the transcript")
        XCTAssertTrue(control("reader-menu",in:app).isHittable,"Menu must remain usable after a bottom-edge gesture")
        expectLine("那只停了三年的钟",in:app)
        tap("reader-menu",in:app)
        XCTAssertTrue(control("game-settings",in:app).waitForExistence(timeout:6))
        tap("panel-done",in:app)
        expectLine("那只停了三年的钟",in:app)
    }

    @MainActor
    func testVoicedAutomaticPlayback() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-VoiceProof"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(control("start",in:app).waitForExistence(timeout:32))
        tap("start",in:app)
        var ordinal = 0
        func played(_ event:String) {
            let measured = event.contains("@")
            if measured { ordinal += 1 }
            let expected = measured ? "#\(ordinal) " + event : event
            expectSound(expected,at:"playback-rate",in:app,timeout:22)
            print("Verified native audio \(event)")
        }
        played("pitch-ok")
        played("ja-t0@100:music")
        tap("history",in:app)
        tap("panel-done",in:app)
        tap("playback-rate",in:app)
        tap("automatic",in:app)
        // Require a running pitch unit with audible PCM on the speech bus.
        played("ja-t0@125:music:pitch")
        played("zh-t1@125:music:pitch")
        played("ja-t2@125:music:pitch")
        XCTAssertTrue(control("choice-0",in:app).waitForExistence(timeout:12))
    }

    @MainActor
    func testPictureGesturesAndContinuousPlayback() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ClassicDemo", "-UITestDemo"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }
        expectLine("那只停了三年的钟",in:app)
        let window = app.windows.firstMatch
        let middle = window.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.42))
        middle.tap()
        expectLine("铜质指针",in:app)
        window.swipeRight()
        expectLine("那只停了三年的钟",in:app)
        window.swipeLeft()
        expectLine("铜质指针",in:app)
        tap("automatic",in:app)
        expectLine("天快亮了",in:app)
        XCTAssertTrue(control("choice-0",in:app).waitForExistence(timeout:12))
        tap("choice-0",in:app)
        expectLine("第一缕阳光",in:app)
        XCTAssertEqual(control("automatic",in:app).label,"自动")
        app.terminate()
        app.launchArguments = ["-ClassicDemo", "-UITestDemo", "-CompactDockProof"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        app.launch()
        let rail = control("reader-dock-scroll",in:app)
        XCTAssertTrue(rail.waitForExistence(timeout:15))
        func reachable(_ id:String) -> XCUIElement {
            let button = control(id,in:app)
            XCTAssertTrue(button.waitForExistence(timeout:6),id)
            XCTAssertTrue(button.isEnabled && button.isHittable,id)
            XCTAssertGreaterThanOrEqual(button.frame.width,44,id)
            XCTAssertGreaterThanOrEqual(button.frame.height,44,id)
            XCTAssertFalse(button.label.isEmpty,id)
            return button
        }
        let first = reachable("classic-save")
        let text = control("history",in:app)
        XCTAssertTrue(text.waitForExistence(timeout:5))
        XCTAssertLessThanOrEqual(text.frame.maxX, first.frame.minX)
        let originalTextFrame = text.frame
        for _ in 0..<5 {
            let menu = control("reader-menu",in:app)
            if menu.exists && menu.isHittable { break }
            rail.swipeUp()
        }
        XCTAssertEqual(text.frame, originalTextFrame)
        reachable("reader-menu").tap()
        tap("panel-done",in:app)
        XCTAssertTrue(rail.waitForExistence(timeout:5))
        for _ in 0..<5 {
            let save = control("classic-save",in:app)
            if save.exists && save.isHittable { break }
            rail.swipeDown()
        }
        reachable("classic-save").tap()
        XCTAssertTrue(control("save-1",in:app).waitForExistence(timeout:6))
        tap("panel-done",in:app)
    }

    @MainActor
    func testDialogueScrollBackAndSettings() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ClassicDemo", "-LongTextCheck"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        tap("start", in:app)
        let text = control("history",in:app)
        XCTAssertTrue(text.waitForExistence(timeout:10))
        let bounds = text.frame
        let first = text.value as? String
        XCTAssertTrue(first?.contains("第1页") == true)
        capture("Sidebar columns start at the left")
        XCTAssertGreaterThanOrEqual(control("replay",in:app).frame.height,52)
        XCTAssertTrue(control("replay",in:app).isHittable)
        text.swipeUp()
        RunLoop.current.run(until:Date().addingTimeInterval(0.35))
        XCTAssertNotEqual(first,text.value as? String)
        XCTAssertEqual(bounds,text.frame,"Only glyphs should scroll")
        tap("previous-line",in:app)
        XCTAssertEqual(first,text.value as? String)
        for _ in 0..<6 {
            tap("next-line",in:app)
            // The first long paragraph also contains 铜质指针. Match the next
            // line by its unique text, never a shared phrase on an earlier page.
            if control("next-line",in:app).label.contains("塔下，一盏") { break }
        }
        expectLine("塔下，一盏",in:app)
        tap("previous-line",in:app)
        let end = app.descendants(matching:.any)
            .matching(NSPredicate(format:"identifier == %@ AND label CONTAINS %@", "history", "最后一行")).firstMatch
        capture("Back to final subtitle page")
        XCTAssertTrue(end.waitForExistence(timeout:5), "Last page required. Current: \(text.label), value: \(String(describing:text.value))")
        tap("reader-menu",in:app)
        tap("game-settings",in:app)
        tap("settings-tab-1",in:app)
        tap("layout-overlay",in:app)
        tap("panel-done",in:app)
        XCTAssertTrue(control("game-settings",in:app).waitForExistence(timeout:6))
        tap("panel-done",in:app)
        let replay = control("replay",in:app)
        XCTAssertTrue(replay.waitForExistence(timeout:6))
        XCTAssertGreaterThanOrEqual(replay.frame.width,90)
        XCTAssertGreaterThanOrEqual(replay.frame.height,44)
        XCTAssertTrue(replay.isHittable, "Replay must accept taps in overlay mode")
        tap("toggle-dialogue",in:app)
        XCTAssertFalse(text.exists)
        XCTAssertTrue(control("next-line",in:app).isHittable)
        tap("toggle-dialogue",in:app)
        XCTAssertTrue(text.waitForExistence(timeout:6))
        capture("Overlay with accessible replay")
        app.terminate()
        app.launch()
        tap("start",in:app)
        XCTAssertTrue(control("toggle-dialogue",in:app).waitForExistence(timeout:6))
        tap("reader-menu",in:app)
        tap("text-placement",in:app)
        // The side-text layout now has its own hide key, beside rate.
        // Check both the narrow text column and the full toggle cycle.
        let side=control("history",in:app)
        XCTAssertTrue(side.waitForExistence(timeout:8))
        XCTAssertLessThan(side.frame.width,120)
        XCTAssertGreaterThan(side.frame.height,100)
        XCTAssertTrue(control("playback-rate",in:app).isHittable)
        tap("toggle-dialogue",in:app)
        XCTAssertFalse(side.exists)
        tap("restore-dialogue",in:app)
        XCTAssertTrue(side.waitForExistence(timeout:6))
    }

    @MainActor
    func testPhoneLandscapeLock() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ClassicDemo"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(control("start", in: app).waitForExistence(timeout: 15))
        requireWide(app, "title with portrait device")
        capture("Phone landscape title")
        tap("start", in: app)
        XCTAssertTrue(control("next-line", in: app).waitForExistence(timeout: 12))
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait, .landscapeRight, .portrait] {
            XCUIDevice.shared.orientation = orientation
            requireWide(app, "reader after rotation")
            XCTAssertTrue(control("reader-menu", in: app).isHittable)
            XCTAssertTrue(control("classic-save", in: app).isHittable)
            for key in ["classic-save","classic-load","automatic","history","hide","reader-menu","previous-line","next-line"] {
                let bounds = control(key,in:app).frame
                XCTAssertGreaterThanOrEqual(bounds.width, 43.95, "Width \(key) \(bounds)")
                XCTAssertGreaterThanOrEqual(bounds.height, 43.95, "Height \(key) \(bounds)")
            }
        }
        capture("Phone landscape reader")
        let old = control("next-line",in:app).label
        tap("hide", in:app)
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        XCTAssertFalse(control("reader-menu",in:app).exists)
        let origin = app.windows.firstMatch.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5))
        origin.tap()
        XCTAssertTrue(control("reader-menu",in:app).waitForExistence(timeout:6))
        XCTAssertEqual(control("next-line",in:app).label,old)
        tap("reader-menu",in:app)
        tap("text-placement",in:app)
        capture("Horizontal dialogue")
        tap("reader-menu",in:app)
        tap("text-placement",in:app)
        XCTAssertTrue(control("export-png",in:app).isHittable)
        tap("classic-save", in: app)
        XCTAssertTrue(control("save-1", in: app).waitForExistence(timeout: 8))
        requireWide(app, "save slots")
    }
    @MainActor
    private func control(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor
    private func expectSound(_ event:String, at id:String, in app:XCUIApplication, after previous:String = "",
                             timeout:TimeInterval = 12, file:StaticString = #filePath, line:UInt = #line) {
        let predicate = NSPredicate(format:"identifier == %@ AND value CONTAINS %@ AND value != %@",
                                    id, event, previous)
        let value = app.descendants(matching:.any).matching(predicate).firstMatch
        XCTAssertTrue(value.waitForExistence(timeout:timeout),
                      "Missing \(event) on \(id), got \(String(describing:control(id,in:app).value))",
                      file:file,line:line)
        print("AUDIO-METER \(event) via \(id)")
    }

    @MainActor
    private func tap(_ id: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let target = control(id, in: app)
        XCTAssertTrue(target.waitForExistence(timeout: 12), "Could not find \(id)", file: file, line: line)
        if !target.isHittable { app.swipeUp() }
        target.tap()
    }

    @MainActor
    private func expectLine(_ phrase: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let predicate = NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "next-line", phrase)
        let match = app.descendants(matching: .any).matching(predicate).firstMatch
        XCTAssertTrue(match.waitForExistence(timeout: 12), "Expected a line containing \(phrase)",
                      file: file, line: line)
    }

    @MainActor
    private func freshLibrary() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        tap("choose-pack", in: app)
        XCTAssertTrue(control("start", in: app).waitForExistence(timeout: 16))
        return app
    }

    @MainActor
    func testImportUpdateChoicesAndSaves() {
        let app = freshLibrary()
        tap("update-pack", in: app)
        tap("start", in: app)
        expectLine("钟声响了", in: app)
        tap("next-line", in: app)
        expectLine("铜质指针", in: app)
        tap("reader-menu", in: app)
        tap("menu-saves", in: app)
        tap("next-page", in: app)
        XCTAssertTrue(control("save-19", in: app).waitForExistence(timeout: 6))
        tap("previous-page", in: app)
        tap("save-1", in: app)
        let save = app.alerts.buttons["写入"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 6))
        save.tap()
        expectLine("铜质指针", in: app)
        tap("next-line", in: app)
        expectLine("天快亮了", in: app)
        tap("next-line", in: app)
        tap("choice-1", in: app)
        expectLine("摆渡人", in: app)
        app.terminate()
        app.launch()
        tap("title-saves", in: app)
        tap("load-1", in: app)
        let load = app.alerts.buttons["读取"].firstMatch
        XCTAssertTrue(load.waitForExistence(timeout: 6))
        load.tap()
        expectLine("铜质指针", in: app)
        tap("next-line", in: app)
        tap("next-line", in: app)
        tap("choice-0", in: app)
        expectLine("第一缕阳光", in: app)
        app.terminate()
    }

    @MainActor
    func testLanguageAndRotation() {
        let app = freshLibrary()
        tap("title-settings", in: app)
        let japanese = app.buttons.matching(NSPredicate(format: "label == %@", "日文")).firstMatch
        XCTAssertTrue(japanese.waitForExistence(timeout: 10))
        japanese.tap()
        tap("panel-done", in: app)
        tap("start", in: app)
        expectLine("聞こえた", in: app)
        XCUIDevice.shared.orientation = .landscapeLeft
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        let limit = Date().addingTimeInterval(8)
        while Date() < limit && window.frame.width <= window.frame.height {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertGreaterThan(window.frame.width, window.frame.height)
        RunLoop.current.run(until: Date().addingTimeInterval(0.65))
        XCTAssertTrue(control("reader-menu", in: app).isHittable)
        XCTAssertTrue(control("next-line", in: app).isHittable)
        tap("next-line", in: app)
        expectLine("真鍮の針", in: app)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "Landscape reading"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCUIDevice.shared.orientation = .portrait
        app.terminate()
    }

    @MainActor
    func testTouchPanelsAndPagination() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        app.launchArguments = ["-ClassicDemo"]
        app.launch()
        defer { app.terminate() }
        tap("settings", in: app)
        let revert = control("settings-revert", in: app)
        XCTAssertTrue(revert.waitForExistence(timeout: 8))
        XCTAssertFalse(revert.isEnabled)
        let music = control("settings-music-value", in: app)
        XCTAssertTrue(music.waitForExistence(timeout: 5))
        let initialVolume = music.label
        XCTAssertGreaterThanOrEqual(control("settings-music-max", in: app).frame.height, 44)
        tap("settings-music-max", in: app)
        XCTAssertEqual(music.label, "100%")
        XCTAssertTrue(revert.isEnabled)
        tap("panel-done", in: app)
        tap("settings", in: app)
        XCTAssertFalse(revert.isEnabled)
        tap("settings-reset", in: app)
        tap("confirm", in: app)
        XCTAssertEqual(music.label, initialVolume)
        XCTAssertTrue(revert.isEnabled)
        tap("settings-tab-1", in: app)
        let plate = control("plate-opacity", in: app)
        let border = control("border-opacity", in: app)
        XCTAssertTrue(plate.waitForExistence(timeout: 5))
        XCTAssertTrue(border.waitForExistence(timeout: 5))
        let before = control("plate-opacity-value", in: app).label
        let outline = control("border-opacity-value", in: app).label
        XCTAssertEqual(before, "50%")
        XCTAssertEqual(outline, "78%")
        if !border.isHittable { plate.swipeUp() }
        border.adjust(toNormalizedSliderPosition: 0.35)
        XCTAssertNotEqual(control("border-opacity-value", in: app).label, outline)
        XCTAssertEqual(control("plate-opacity-value", in: app).label, before)
        tap("settings-revert", in: app)
        tap("confirm", in: app)
        XCTAssertEqual(control("border-opacity-value", in: app).label, outline)
        XCTAssertFalse(revert.isEnabled)
        tap("settings-tab-0", in: app)
        XCTAssertEqual(music.label, "100%")
        tap("settings-tab-1", in: app)
        capture("Audio and subtitle tabs")
        tap("settings-tab-2", in: app)
        tap("panel-done", in: app)
        tap("chapters", in: app)
        tap("chapters-index", in: app)
        tap("panel-done", in: app)
        XCTAssertTrue(control("chapters-index",in:app).waitForExistence(timeout:6))
        tap("panel-done", in: app)
        tap("start", in: app)
        tap("next-line", in: app)
        tap("reader-menu", in: app)
        tap("menu-saves", in: app)
        tap("next-page", in: app)
        tap("page-note",in:app)
        let field=app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout:5))
        field.tap()
        field.typeText("917")
        app.alerts.buttons["保存"].firstMatch.tap()
        tap("previous-page",in:app)
        tap("next-page",in:app)
        XCTAssertEqual(control("page-note",in:app).value as? String,"917")
        tap("save-19", in: app)
        tap("confirm",in:app)
        tap("classic-load", in: app)
        tap("load-19", in: app)
        tap("confirm",in:app)
        expectLine("铜质指针", in: app)
        tap("history", in: app)
        tap("rewind-0", in: app)
        expectLine("那只停了三年的钟", in: app)
        tap("reader-menu", in: app)
        tap("quick-save", in: app)
        tap("next-line", in: app)
        tap("reader-menu", in: app)
        tap("quick-load", in: app)
        expectLine("那只停了三年的钟", in: app)
        tap("classic-load", in: app)
        tap("delete-mode", in: app)
        tap("delete-quick", in: app)
        tap("cancel", in: app)
        tap("delete-quick", in: app)
        tap("confirm", in: app)
        XCTAssertTrue(control("page-note", in: app).waitForExistence(timeout: 6))
        XCTAssertFalse(control("delete-quick", in: app).exists)
        XCTAssertTrue(control("load-0", in: app).isEnabled)
        XCTAssertTrue(control("load-19", in: app).isEnabled)
        tap("panel-done", in: app)
        tap("reader-menu", in: app)
        XCTAssertFalse(control("quick-load", in: app).isEnabled)
        tap("game-settings", in: app)
        tap("settings-tab-6", in: app)
        tap("confirm-all", in: app)
        tap("panel-done", in: app)
        tap("quick-save", in: app)
        tap("cancel", in: app)
        XCTAssertFalse(control("quick-load", in: app).isEnabled)
        tap("panel-done", in: app)
        tap("next-line", in: app)
        tap("next-line", in: app)
        tap("next-line", in: app)
        tap("choice-1", in: app)
        expectLine("摆渡人", in: app)
        tap("previous-line",in:app)
        tap("choice-0", in: app)
        expectLine("第一缕阳光", in: app)
    }

    @MainActor
    func testClassicReaderAndSlotSheet() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ClassicDemo"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        tap("start", in: app)
        tap("next-line", in: app)
        tap("classic-save", in: app)
        tap("save-1", in: app)
        tap("confirm",in:app)
        XCTAssertTrue(control("reader-menu", in: app).waitForExistence(timeout: 10))
        tap("classic-load", in: app)
        XCTAssertTrue(control("load-1", in: app).waitForExistence(timeout: 10))
        capture("Classic save slots")
        tap("load-1", in: app)
        tap("confirm",in:app)
        XCTAssertTrue(control("reader-menu", in: app).waitForExistence(timeout: 10))
        app.terminate()
    }

    @MainActor
    private func capture(_ name: String) {
        RunLoop.current.run(until: Date().addingTimeInterval(0.55))
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }


    @MainActor
    private func reveal(_ id:String, in container:String, app:XCUIApplication) -> XCUIElement {
        let region = control(container,in:app)
        XCTAssertTrue(region.waitForExistence(timeout:6),container)
        let item = control(id,in:app)
        for _ in 0..<6 {
            if item.exists && item.isHittable && region.frame.insetBy(dx:-1,dy:-1).contains(item.frame) {
                return item
            }
            if item.exists && item.frame.minY < region.frame.minY { region.swipeDown() }
            else { region.swipeUp() }
        }
        XCTAssertTrue(item.isHittable,"Out of reach \(id)")
        return item
    }

    @MainActor
    func testReaderGaugesAndPlacementIsolation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ClassicDemo","-MediaDemo"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(control("start",in:app).waitForExistence(timeout:30))
        tap("settings",in:app)
        tap("settings-tab-1",in:app)
        tap("layout-margin",in:app)
        reveal("font-installed",in:"subtitle-controls",app:app).tap()
        XCTAssertTrue(control("font-back",in:app).waitForExistence(timeout:6))
        tap("font-back",in:app)
        XCTAssertTrue(control("settings-tab-1",in:app).isSelected)
        let settings = [("text-interval","100 ms","立即"),
                        ("auto-interval","8500 ms","500 ms"),
                        ("insert-interval","2000 ms","500 ms")]
        for (id,slow,fast) in settings {
            let insert = id == "insert-interval"
            if insert { tap("settings-tab-4",in:app) }
            let slider = reveal(id,in:insert ? "visual-controls" : "subtitle-controls",app:app)
            XCTAssertEqual(slider.elementType,.slider)
            XCTAssertGreaterThanOrEqual(slider.frame.height,43.95)
            let label = control(id+"-value",in:app)
            let left = control(id+"-max",in:app), right = control(id+"-min",in:app)
            XCTAssertLessThan(left.frame.midX,right.frame.midX)
            left.tap()
            XCTAssertEqual(label.label,slow)
            right.tap()
            XCTAssertEqual(label.label,fast)
            slider.adjust(toNormalizedSliderPosition:0.42)
            XCTAssertFalse([slow,fast].contains(label.label))
        }
        tap("panel-done",in:app)
        tap("start",in:app)
        expectLine("那只停了三年的钟",in:app)
        tap("reader-menu",in:app)
        tap("menu-tab-1",in:app)
        XCTAssertTrue(control("menu-saves",in:app).isHittable)
        XCTAssertFalse(control("menu-history",in:app).exists)
        tap("menu-tab-2",in:app)
        XCTAssertTrue(control("menu-history",in:app).isHittable)
        XCTAssertFalse(control("menu-saves",in:app).exists)
        tap("menu-tab-3",in:app)
        reveal("menu-help",in:"menu-actions",app:app).tap()
        tap("help-about",in:app)
        XCTAssertTrue(control("about-name",in:app).waitForExistence(timeout:6))
        tap("about-back",in:app)
        tap("help-original",in:app)
        XCTAssertTrue(control("desktop-sheet",in:app).waitForExistence(timeout:8))
        tap("original-help-opacity",in:app)
        tap("live-opacity-back",in:app)
        XCTAssertTrue(control("desktop-sheet",in:app).waitForExistence(timeout:8))
        tap("original-help-back",in:app)
        tap("help-opacity",in:app)
        tap("live-opacity-back",in:app)
        tap("help-done",in:app)
        XCTAssertTrue(control("menu-tab-3",in:app).isSelected)
        tap("menu-tab-0",in:app)
        XCTAssertTrue(control("menu-saves",in:app).waitForExistence(timeout:6))
        reveal("panel-done",in:"menu-actions",app:app).tap()
        expectLine("那只停了三年的钟",in:app)
        func openAdjustment() {
            tap("reader-menu",in:app)
            reveal("live-opacity",in:"menu-actions",app:app).tap()
            XCTAssertTrue(control("live-opacity-border",in:app).waitForExistence(timeout:6))
        }
        func closeAdjustment() {
            tap("live-opacity-back",in:app)
            reveal("panel-done",in:"menu-actions",app:app).tap()
        }
        openAdjustment()
        tap("live-opacity-reset",in:app)
        let border = control("live-opacity-border",in:app)
        let borderValue = control("live-opacity-border-value",in:app)
        let plate = control("live-opacity-plate-value",in:app)
        XCTAssertEqual(plate.label,"128/255")
        XCTAssertEqual(borderValue.label,"200/255")
        XCTAssertEqual(border.elementType,.slider)
        let top = border.frame.midY
        tap("live-opacity-move",in:app)
        XCTAssertGreaterThan(border.frame.midY,top)
        border.adjust(toNormalizedSliderPosition:0.29)
        let adjusted = borderValue.label
        XCTAssertNotEqual(adjusted,"200/255")
        XCTAssertEqual(plate.label,"128/255")
        closeAdjustment()
        tap("reader-menu",in:app)
        reveal("text-placement",in:"menu-actions",app:app).tap()
        openAdjustment()
        tap("live-opacity-reset",in:app)
        XCTAssertEqual(borderValue.label,"200/255")
        closeAdjustment()
        tap("reader-menu",in:app)
        reveal("text-placement",in:"menu-actions",app:app).tap()
        openAdjustment()
        XCTAssertEqual(borderValue.label,adjusted)
        closeAdjustment()
        expectLine("那只停了三年的钟",in:app)
    }

    @MainActor
    func testSavePanelCommentRoundTrip() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ClassicDemo"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }

        func item(_ id: String) -> XCUIElement {
            let result = app.descendants(matching: .any).matching(identifier: id).firstMatch
            XCTAssertTrue(result.waitForExistence(timeout: 10), id)
            return result
        }
        func tap(_ id: String) {
            let button = item(id)
            XCTAssertTrue(button.isEnabled, id)
            button.tap()
        }
        func note(_ id: String) -> String {
            item(id).value as? String ?? ""
        }

        tap("start")
        tap("classic-save")
        let first = item("save-1").frame
        let second = item("save-2").frame
        let seventh = item("save-7").frame
        XCTAssertEqual(first.midX,second.midX,accuracy:2)
        XCTAssertGreaterThan(second.midY,first.midY)
        XCTAssertEqual(first.midY,seventh.midY,accuracy:2)
        XCTAssertGreaterThan(seventh.midX,first.midX)
        XCTAssertGreaterThanOrEqual(first.height,44)

        tap("save-1")
        let input = item("slot-comment-field")
        input.tap()
        input.typeText("91827461")
        tap("save-and-stay")
        XCTAssertTrue(note("save-1").contains("91827461"))
        XCTAssertFalse(note("save-2").contains("91827461"))
        tap("save-1")
        XCTAssertEqual(note("slot-comment-field"),"91827461")
        tap("cancel")
        tap("next-page")
        XCTAssertFalse(note("save-19").contains("91827461"))
        tap("previous-page")
        tap("switch-slots")
        XCTAssertTrue(note("load-1").contains("91827461"))
        tap("load-1")
        tap("confirm")
        tap("classic-save")
        tap("save-1")
        XCTAssertEqual(note("slot-comment-field"),"91827461")
        tap("confirm")
        tap("classic-load")
        tap("delete-mode")
        tap("load-1")
        tap("cancel")
        tap("load-1")
        tap("confirm")
        XCTAssertFalse(item("load-1").isEnabled)
        XCTAssertEqual(item("delete-mode").label,"删除")
        tap("panel-done")
    }

    @MainActor
    func testCollectionCountsAndLockedPage() {
        continueAfterFailure = false
        let app=XCUIApplication()
        app.launchArguments=["-ClassicDemo","-CollectionProof","-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"]=UUID().uuidString
        app.launch()
        defer { app.terminate() }
        tap("start",in:app)
        expectLine("钟声响了",in:app)
        tap("reader-menu",in:app)
        tap("return-home",in:app)
        tap("confirm",in:app)
        tap("chapters",in:app)
        tap("album",in:app)
        let open=control("gallery-item-0",in:app)
        let other=control("gallery-locked-2",in:app)
        XCTAssertTrue(open.waitForExistence(timeout:8))
        XCTAssertTrue(other.waitForExistence(timeout:8))
        XCTAssertFalse(other.isEnabled)
        XCTAssertFalse(control("gallery-locked-1",in:app).exists)
        XCTAssertEqual(open.value as? String,"1 / 2")
        XCTAssertEqual(other.value as? String,"0 / 1")
        XCTAssertGreaterThanOrEqual(open.frame.height,43.95)
        XCTAssertGreaterThan(other.frame.minX,open.frame.maxX+open.frame.width*0.8)
        open.tap()
        let tally=control("gallery-index",in:app)
        XCTAssertTrue(tally.waitForExistence(timeout:5))
        XCTAssertEqual(tally.label,"1 / 2")
        XCTAssertFalse(control("gallery-next",in:app).isEnabled)
        tally.tap()
        let page=app.alerts.textFields.firstMatch
        XCTAssertTrue(page.waitForExistence(timeout:5))
        page.tap()
        page.typeText("2")
        app.alerts.buttons["前往"].firstMatch.tap()
        XCTAssertEqual(tally.label,"2 / 2")
        XCTAssertFalse(control("gallery-export",in:app).isEnabled)
        tap("gallery-prev",in:app)
        XCTAssertTrue(control("gallery-export",in:app).isEnabled)
        tap("gallery-close",in:app)
        XCTAssertEqual(open.value as? String,"1 / 2")
        tap("gallery-groups",in:app)
        XCTAssertTrue(control("gallery-item-1",in:app).waitForExistence(timeout:5))
        tap("gallery-groups",in:app)
        XCTAssertTrue(other.waitForExistence(timeout:5))
        XCTAssertEqual(open.value as? String,"1 / 2")
    }

    @MainActor
    func testOptionalMediaAndAdaptiveTitle() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ClassicDemo","-MediaDemo"]
        app.launchEnvironment["FAIRIES_SIMULATOR_PROFILE"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(control("show-guide",in:app).waitForExistence(timeout:30))
        XCTAssertGreaterThanOrEqual(control("show-guide",in:app).frame.height,43.95)
        let start = control("start",in:app)
        XCTAssertGreaterThanOrEqual(start.frame.height,43.95)
        capture("Adaptive title grid")
        tap("show-guide",in:app)
        XCTAssertTrue(control("guide-close",in:app).isHittable)
        tap("guide-switch",in:app)
        let sheet = control("guide-sheet",in:app)
        XCTAssertTrue(sheet.waitForExistence(timeout:8))
        let zoomed = NSPredicate(format:"value == %@", "300%")
        let fitted = NSPredicate(format:"value == %@", "100%")
        sheet.doubleTap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:zoomed,object:sheet)],timeout:5),.completed)
        control("guide-original",in:app).swipeLeft()
        control("guide-original",in:app).doubleTap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:fitted,object:sheet)],timeout:5),.completed)
        tap("guide-switch",in:app)
        XCTAssertFalse(sheet.exists)
        tap("guide-close",in:app)
        tap("settings",in:app)
        tap("settings-help",in:app)
        let musicHelp = control("help-row-settings-music",in:app)
        XCTAssertTrue(musicHelp.waitForExistence(timeout:5))
        let initialHelpHeight = musicHelp.frame.height
        tap("settings-help-original",in:app)
        let compare = control("settings-help-original",in:app)
        let expandedHelp = NSPredicate(format:"value == %@", "已展开")
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:expandedHelp,object:compare)],timeout:5),.completed)
        XCTAssertGreaterThan(musicHelp.frame.height,initialHelpHeight+28)
        tap("settings-help-original",in:app)
        XCTAssertEqual(compare.value as? String,"已收起")
        XCTAssertEqual(musicHelp.frame.height,initialHelpHeight,accuracy:1.0)
        tap("settings-help-close",in:app)
        tap("settings-tab-4",in:app)
        tap("settings-help",in:app)
        XCTAssertTrue(control("help-row-graphicEffect",in:app).waitForExistence(timeout:5))
        XCTAssertFalse(control("help-row-settings-music",in:app).exists)
        XCTAssertFalse(control("settings-help-original",in:app).exists)
        tap("settings-help-close",in:app)
        let preview = control("settings-speed-frame",in:app)
        XCTAssertTrue(preview.waitForExistence(timeout:8))
        func labelled(_ id: String, _ value: String, _ timeout: TimeInterval) {
            let p = NSPredicate(format:"identifier == %@ AND label == %@",id,value)
            let element = app.descendants(matching:.any).matching(p).firstMatch
            XCTAssertTrue(element.waitForExistence(timeout:timeout),"Expected \(id) to show \(value)")
        }
        labelled("settings-speed-frame","预览帧 5",14)
        tap("settings-speed-replay",in:app)
        let advancing = NSPredicate(format:"identifier == %@ AND label BEGINSWITH %@ AND label != %@",
                                     "settings-speed-frame","预览帧 ","预览帧 5")
        XCTAssertTrue(app.descendants(matching:.any).matching(advancing).firstMatch.waitForExistence(timeout:4),
                      "Replay must leave the final frame")
        labelled("settings-speed-frame","预览帧 5",12)
        tap("panel-done",in:app)
        tap("chapters",in:app)
        tap("show-cast",in:app)
        let variant = control("portrait-variant-accessory", in: app)
        XCTAssertTrue(variant.waitForExistence(timeout: 8))
        XCTAssertGreaterThanOrEqual(variant.frame.height, 44)
        let pose = control("pose-list", in: app)
        let expression = control("face-list", in: app).label
        XCTAssertEqual(pose.label, "潮汐")
        tap("portrait-variant-accessory", in: app)
        XCTAssertEqual(pose.label, "潮汐·饰物")
        XCTAssertEqual(control("face-list", in: app).label, expression)
        tap("portrait-variant-accessory", in: app)
        XCTAssertEqual(pose.label, "潮汐")
        tap("pose-next",in:app)
        XCTAssertFalse(variant.exists)
        tap("actor-next",in:app)
        tap("face-next",in:app)
        tap("portrait-position-0",in:app)
        tap("actor-next",in:app)
        tap("portrait-position-2",in:app)
        tap("actor-list",in:app)
        tap("actor-item-1",in:app)
        tap("face-list",in:app)
        XCTAssertGreaterThanOrEqual(control("face-item-1",in:app).frame.height,44)
        capture("Actor expression thumbnails")
        tap("face-item-1",in:app)
        tap("portrait-position-1",in:app)
        capture("Portrait options")
        tap("portrait-hide",in:app)
        app.windows.firstMatch.coordinate(withNormalizedOffset:CGVector(dx:0.55,dy:0.5)).tap()
        tap("portrait-close",in:app)
        tap("album",in:app)
        tap("catalogue-tab",in:app)
        XCTAssertTrue(control("gallery-item-1",in:app).waitForExistence(timeout:10))
        tap("gallery-groups",in:app)
        XCTAssertFalse(control("gallery-item-1",in:app).exists)
        capture("Authored image directory")
        tap("gallery-item-0",in:app)
        let page = control("gallery-index",in:app)
        tap("gallery-next",in:app)
        XCTAssertEqual(page.label,"特写 1/2")
        tap("gallery-next",in:app)
        XCTAssertEqual(page.label,"特写 2/2")
        tap("gallery-prev",in:app)
        XCTAssertEqual(page.label,"特写 1/2")
        tap("gallery-next-set",in:app)
        XCTAssertEqual(page.label,"2 / 2")
        tap("gallery-prev-set",in:app)
        XCTAssertEqual(page.label,"1 / 2")
        tap("gallery-next",in:app)
        tap("gallery-next",in:app)
        tap("gallery-next",in:app)
        XCTAssertEqual(page.label,"2 / 2")
        tap("gallery-prev-set",in:app)
        tap("gallery-next-set",in:app)
        tap("gallery-prev",in:app)
        capture("Gallery navigation")
        tap("gallery-close",in:app)
        tap("panel-done",in:app)
        tap("staff-messages",in:app)
        for slot in 0...1 {
            let tile = control("staff-item-\(slot)",in:app)
            XCTAssertTrue(tile.waitForExistence(timeout:10))
            XCTAssertGreaterThanOrEqual(tile.frame.height,43.95)
            XCTAssertGreaterThanOrEqual(tile.frame.width,43.95)
            XCTAssertTrue(tile.isHittable)
            let result = control("staff-list-back",in:app)
            XCTAssertTrue(result.isHittable)
            XCTAssertGreaterThanOrEqual(result.frame.height,43.95)
            XCTAssertFalse(result.frame.intersects(tile.frame))
            tile.tap()
            let page = control("staff-sheet",in:app)
            XCTAssertTrue(page.waitForExistence(timeout:8))
            XCTAssertEqual(page.label,slot == 0 ? "制作组留言 1" : "操作提示")
            XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:fitted,object:page)],timeout:5),.completed)
            XCTAssertFalse(result.exists)
            if slot == 0 {
                page.doubleTap()
                XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:zoomed,object:page)],timeout:5),.completed)
            }
            tap("staff-page-back",in:app)
            XCTAssertTrue(tile.waitForExistence(timeout:6))
            XCTAssertFalse(page.exists)
            XCTAssertFalse(control("staff-messages",in:app).exists)
        }
        tap("staff-list-back",in:app)
        XCTAssertTrue(control("staff-messages",in:app).waitForExistence(timeout:6))
        XCTAssertTrue(control("manage-works",in:app).isHittable)
        tap("staff",in:app)
        labelled("credit-page","2 / 2",12)
        tap("credit-play",in:app)
        labelled("credit-page","1 / 2",6)
        tap("credit-play",in:app)
        tap("credit-next",in:app)
        labelled("credit-page","2 / 2",6)
        tap("credit-prev",in:app)
        labelled("credit-page","1 / 2",6)
        tap("panel-done",in:app)
        tap("replay-intro",in:app)
        labelled("film-caption","潮声渐近",16)
        tap("film-pause",in:app)
        capture("Local film and timed subtitles")
        tap("film-captions",in:app)
        XCTAssertFalse(app.staticTexts["film-caption"].firstMatch.exists)
        tap("film-captions",in:app)
        tap("film-pause",in:app)
        tap("film-skip",in:app)
        tap("panel-done",in:app)
        tap("start",in:app)
        expectLine("那只停了三年的钟",in:app)
    }

    /// Use the real Settings app on an isolated simulator. Navigate the list
    /// explicitly because first launch may stop on the general settings page.
    @MainActor
    func testSystemSettingsBundle() {
        continueAfterFailure = false
        let reader = XCUIApplication()
        reader.launchArguments = ["-ClassicDemo"]
        reader.launch()
        XCTAssertTrue(control("start", in:reader).waitForExistence(timeout:16))
        let prefs = XCUIApplication(bundleIdentifier:"com.apple.Preferences")
        prefs.activate()
        XCTAssertTrue(prefs.wait(for:.runningForeground,timeout:28))
        defer { prefs.terminate(); reader.terminate() }
        func title(_ value:String) -> XCUIElement {
            prefs.descendants(matching:.any)
                .matching(NSPredicate(format:"label == %@ OR identifier == %@",value,value)).firstMatch
        }
        func visible(_ element:XCUIElement, maxSwipes:Int) -> Bool {
            for i in 0...maxSwipes {
                if element.exists, element.isHittable { return true }
                if i<maxSwipes { prefs.swipeUp(velocity:.fast) }
            }
            return false
        }
        XCUIDevice.shared.orientation = .portrait
        let hdr = title("HDR 显示")
        RunLoop.current.run(until:Date().addingTimeInterval(2))
        let resolution = title("渲染分辨率")
        let color = title("MetalFX 色彩处理")
        func arrived() -> Bool { resolution.exists || color.exists || hdr.exists }
        // Status bar also contains a return-to-app link with the exact app
        // name. Only tap a list row in the body of Settings, never that link.
        func tapRow(_ name:String) -> Bool {
            let hits = prefs.descendants(matching:.any).matching(
                NSPredicate(format:"label == %@ OR identifier == %@",name,name))
            for hit in hits.allElementsBoundByIndex {
                let box = hit.frame
                guard box.midY > 92, box.height > 10, hit.isHittable else { continue }
                hit.tap()
                return true
            }
            return false
        }
        var openedList = false
        for _ in 0..<12 {
            if arrived() { break }
            if tapRow("Fairies") {
                if resolution.waitForExistence(timeout:6) { break }
            } else if !openedList && tapRow("Apps") {
                openedList = true
                RunLoop.current.run(until:Date().addingTimeInterval(1.3))
            } else if prefs.navigationBars["Apps"].exists {
                if !openedList {
                    openedList = true
                    prefs.swipeDown(velocity:.fast)
                } else {
                    RunLoop.current.run(until:Date().addingTimeInterval(1.5))
                    if !tapRow("Fairies") { prefs.swipeDown(velocity:.fast) }
                }
            } else {
                prefs.swipeUp(velocity:.fast)
            }
            RunLoop.current.run(until:Date().addingTimeInterval(0.72))
        }
        RunLoop.current.run(until:Date().addingTimeInterval(1.3))
        capture("iOS app preferences")
        if !hdr.exists && !color.exists {
            print("System settings labels: \(prefs.debugDescription.prefix(4800))")
        }
        XCTAssertTrue(arrived(), "Missing system app preferences")
        XCTAssertTrue(visible(color,maxSwipes:2))
        if color.isHittable {
            color.tap()
            RunLoop.current.run(until:Date().addingTimeInterval(1.1))
            capture("Native color processing modes")
            XCTAssertTrue(title("高动态范围（HDR）").exists)
            prefs.navigationBars.buttons.firstMatch.tap()
        }
        XCTAssertTrue(visible(hdr,maxSwipes:3))
        capture("HDR display option")
        let hud = title("Metal HUD")
        XCTAssertTrue(visible(hud,maxSwipes:4))
        capture("System performance and monitoring")
        let fps=title("帧率")
        if fps.exists && fps.isHittable {
            fps.tap()
            let choice=title("均衡 · 目标 90 帧")
            XCTAssertTrue(choice.waitForExistence(timeout:8))
            capture("Available framerate choices")
            prefs.navigationBars.buttons.firstMatch.tap()
        }
        let onDevice = title("本地中文试配")
        XCTAssertTrue(visible(onDevice,maxSwipes:4))
        let depth = title("语音预生成")
        XCTAssertTrue(visible(depth,maxSwipes:2))
        capture("Local speech preferences")
        depth.tap()
        XCTAssertTrue(title("提前 3 句").waitForExistence(timeout:7))
        prefs.navigationBars.buttons.firstMatch.tap()
        reader.activate()
        XCTAssertTrue(control("start",in:reader).waitForExistence(timeout:12))
    }

    @MainActor
    func testTabletRotationAndClassicSlots() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ClassicDemo", "-UITestDemo"]
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        XCTAssertTrue(control("next-line", in: app).waitForExistence(timeout: 12))
        func gameExtent() -> CGFloat {
            let start = control("classic-save",in:app).frame
            let end = control("reader-menu",in:app).frame
            let turn = control("next-line",in:app).frame
            let left = control("previous-line",in:app).frame
            let dx = abs(start.midX - end.midX)
            let dy = abs(start.midY - end.midY)
            let height = max(abs(start.midY-left.midY), abs(start.midX-left.midX))
            let length = max(dx,dy)
            let distance = max(abs(turn.midX-left.midX),abs(turn.midY-left.midY))
            XCTAssertGreaterThan(length,1000,"Landscape controls must span the long edge")
            XCTAssertGreaterThan(height,705,"The short edge must not be letterboxed")
            XCTAssertEqual(length,distance,accuracy:30)
            XCTAssertLessThan(min(dx,dy),2)
            XCTAssertGreaterThan(length/height,1.3)
            return length
        }
        requireWide(app, "tablet with portrait device")
        capture("Landscape on portrait launch")
        let wideWidth = gameExtent()
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait, .landscapeRight, .portraitUpsideDown, .portrait] {
            XCUIDevice.shared.orientation = orientation
            requireWide(app, "tablet after rotation")
            let windowWidth = gameExtent()
            if orientation.isPortrait { capture("Tablet retained size") }
            XCTAssertEqual(windowWidth,wideWidth,accuracy:1,"Landscape must keep its width on rotation")
            XCTAssertTrue(control("reader-menu", in: app).isHittable)
            XCTAssertTrue(control("classic-save", in: app).isHittable)
            for key in ["classic-save","classic-load","automatic","history","hide","reader-menu","previous-line","next-line"] {
                let bounds = control(key,in:app).frame
                XCTAssertGreaterThanOrEqual(bounds.width, 43.95, "Width \(key) \(bounds)")
                XCTAssertGreaterThanOrEqual(bounds.height, 43.95, "Height \(key) \(bounds)")
            }
        }
        tap("next-line", in: app)
        capture("Classic after rotation")
        tap("previous-line",in:app)
        expectLine("那只停了三年的钟",in:app)
        tap("reader-menu",in:app)
        tap("text-placement",in:app)
        tap("toggle-dialogue",in:app)
        XCTAssertTrue(control("next-line",in:app).isHittable)
        tap("toggle-dialogue",in:app)
        capture("Tablet overlay")
        tap("reader-menu",in:app)
        tap("text-placement",in:app)
        tap("next-line",in:app)
        tap("classic-save", in: app)
        tap("save-1", in: app)
        tap("confirm",in:app)
        tap("classic-load", in: app)
        let saved = control("load-1", in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        XCTAssertTrue(saved.isHittable)
        requireWide(app, "tablet load grid")
        capture("Classic grid after rotation")
        tap("load-1", in: app)
        tap("confirm",in:app)
        XCTAssertTrue(control("reader-menu", in: app).waitForExistence(timeout: 10))
    }
}
