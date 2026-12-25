import XCTest
@testable import AneesVoiceKit

@MainActor
final class VoiceSessionTests: XCTestCase {
    func testStopInvalidatesPreviewAndEndClearsState() async throws {
        let session = VoiceSession()
        session.send("Test")
        XCTAssertTrue(session.busy)
        session.stop()
        XCTAssertFalse(session.busy)
        XCTAssertEqual(session.messages.count, 2)
        XCTAssertTrue(session.messages[1].interrupted)
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(session.messages[1].text, "")
        session.end()
        XCTAssertTrue(session.isEnded)
        XCTAssertTrue(session.messages.isEmpty)
    }

    func testModelFamilyChange() async throws {
        let session = VoiceSession()
        session.send("Test")
        try await Task.sleep(nanoseconds: 2_100_000_000)
        XCTAssertFalse(session.busy)
        session.select("qwen.iq2")
        XCTAssertEqual(session.messages.count, 2)
        session.select("muse.iq2")
        XCTAssertTrue(session.messages.isEmpty)
        XCTAssertEqual(session.selection, "muse.iq2")
        session.end()
    }
}

extension VoiceSessionTests {
    func testActionSchema() {
        XCTAssertEqual(VoiceAction.parse(#"{"operation":"set_mute","value":true}"#), .setMute(true))
        XCTAssertEqual(VoiceAction.parse(#"{"application":"textedit","operation":"open_app"}"#), .openApp("textedit"))
        XCTAssertNil(VoiceAction.parse(#"{"operation":"open_app","application":"terminal"}"#))
        XCTAssertNil(VoiceAction.parse(#"{"operation":"set_mute","value":1}"#))
        XCTAssertNil(VoiceAction.parse(#"{"operation":"set_mute","value":true,"approval":true}"#))
        XCTAssertNil(VoiceAction.parse(#"{"operation":"set_mute","value":true,"value":false}"#))
        XCTAssertNil(VoiceAction.parse(#"{"operation":"open_app","application":"textedit""#))
    }
}

#if os(macOS)
import AppKit

private final class MockActionProvider: NSObject, AneesVoiceProvider {
    func unavailableReason(_ model: String, mode: String) -> String? { nil }
    func generate(_ text: String, model: String, mode: String, prior: Data,
                  update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
        update(#"{"operation":"set_mute","value":true}"#)
        done(Data([1]), nil)
    }
    func cancelGeneration() {}
}

extension VoiceSessionTests {
    func testApproveOnceAndCorrection() {
        let session = VoiceSession(provider: MockActionProvider(), model: "qwen.q4", mode: "Hybrid", close: {})
        session.draft = "Mute Voice"
        session.proposeAction()
        XCTAssertFalse(session.muted)
        guard let pending = session.approval else { return XCTFail("Missing proposal") }
        session.draft = "Changed request"
        session.approveAction(pending.id)
        XCTAssertFalse(session.muted)
        session.draft = "Mute Voice"
        session.proposeAction()
        guard let approved = session.approval else { return XCTFail("Missing proposal") }
        session.approveAction(approved.id)
        XCTAssertTrue(session.muted)
        XCTAssertNil(session.approval)
        session.muted = false
        session.approveAction(approved.id)
        XCTAssertFalse(session.muted)
        session.end()
    }

    func testScreenOCR() throws {
        let image = NSImage(size: NSSize(width: 900, height: 220), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            ("Captions enabled" as NSString).draw(at: NSPoint(x: 35, y: 70),
                withAttributes: [.font: NSFont.systemFont(ofSize: 64), .foregroundColor: NSColor.black])
            return true
        }
        var rect = NSRect(origin: .zero, size: image.size)
        let cgImage = try XCTUnwrap(image.cgImage(forProposedRect: &rect, context: nil, hints: nil))
        XCTAssertTrue(try VoiceScreen.read(cgImage).lowercased().contains("captions"))
    }
}
#endif

extension VoiceSessionTests {
    func testEnergyEndpoint() {
        var detector = EnergyEndpoint(sampleRate: 16000)
        let silence = [Float](repeating: 0, count: 1600)
        let voice = [Float](repeating: 0.04, count: 1600)
        for _ in 0..<10 {
            silence.withUnsafeBufferPointer { detector.observe($0.baseAddress!, count: $0.count) }
        }
        XCTAssertFalse(detector.reached)
        for _ in 0..<3 {
            voice.withUnsafeBufferPointer { detector.observe($0.baseAddress!, count: $0.count) }
        }
        for _ in 0..<7 {
            silence.withUnsafeBufferPointer { detector.observe($0.baseAddress!, count: $0.count) }
        }
        XCTAssertTrue(detector.reached)
    }
}

extension VoiceSessionTests {
    func testSpokenCommands() {
        for text in ["Open Outlook.", " Hey Anees, please open Microsoft Outlook! ",
                     "Launch  Outlook, please.", "يا أنيس، افتح أوتلوك", "افتح لي أوت لوك"] {
            XCTAssertEqual(SpokenCommand.parse(text), .openOutlook, text)
        }
        for text in ["Filter by unread messages.", "Show me only unread emails", "show unread",
                     "Anees, can you filter my inbox by unread mail?", "Show unread only in Outlook.",
                     "اعرض لي الرسائل غير المقروءة فقط", "فلتر حسب الرسائل غير المقروءة"] {
            XCTAssertEqual(SpokenCommand.parse(text), .showUnread, text)
        }
        XCTAssertEqual(SpokenCommand.parse("Stop listening."), .stopListening)
        XCTAssertEqual(SpokenCommand.parse("توقف عن الاستماع"), .stopListening)
    }

    func testSpokenCommandsRejectEmbeddedOrDifferentRequests() {
        for text in ["", "Don't open Outlook", "How do I open Outlook?", "Open Outlook and send mail",
                     "“Open Outlook.”", "'Open Outlook'", "Say: open Outlook", "Open\nOutlook", "Open Outlook.exe",
                     "Open Out look", "Open Outlook. Filter by unread messages.", "Show read messages",
                     "Mark messages unread", "Do not show unread", "Show unread and delete them",
                     "Show unread in Mail", "لا تفتح أوتلوك", "لا تعرض الرسائل غير المقروءة", "Stop listening now and send",
                     String(repeating: " ", count: 513) + "Open Outlook"] {
            XCTAssertNil(SpokenCommand.parse(text), text)
        }
    }
}

#if os(macOS)
@MainActor private final class FixtureRecorder: VoiceRecorder {
    var finishTurn: ((Result<String, Error>) -> Void)?
    var endpoint: (() -> Void)?
    var starts = 0
    func start(automatic: Bool, onEndpoint: @escaping () -> Void,
               completion: @escaping (Result<String, Error>) -> Void) {
        XCTAssertTrue(automatic)
        starts += 1
        endpoint = onEndpoint
        finishTurn = completion
    }
    func finish() {}
    func cancel() { finishTurn = nil; endpoint = nil }
    func say(_ text: String) {
        let reply = finishTurn
        finishTurn = nil
        endpoint?()
        reply?(.success(text))
    }
}

extension VoiceSessionTests {
    func testConversationDispatchAndRevoke() async throws {
        let session = VoiceSession(provider: MockActionProvider(), model: "qwen.q4", mode: "Hybrid", close: {})
        let microphone = FixtureRecorder()
        session.installRecorder(microphone)
        session.muted = true
        var actions = [VoiceAction]()
        session.performMacAction = { action in
            actions.append(action)
            return action.title
        }
        session.toggleHandsFree(allowOutlook: true)
        XCTAssertTrue(session.handsFree)
        XCTAssertTrue(session.outlookAllowed)
        XCTAssertEqual(session.phase, .listening)
        microphone.say("")
        XCTAssertEqual(microphone.starts, 2)
        let old = microphone.finishTurn
        microphone.say("Open Outlook.")
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(actions, [.openOutlook])
        XCTAssertEqual(session.phase, .listening)
        old?(.success("Open Outlook"))
        microphone.say("Filter by unread messages.")
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(actions, [.openOutlook, .unreadOutlook])
        XCTAssertEqual(microphone.starts, 4)
        XCTAssertEqual(session.phase, .listening)
        XCTAssertEqual(session.messages.count, 4)
        let stale = microphone.finishTurn
        microphone.say("Stop listening.")
        XCTAssertFalse(session.handsFree)
        XCTAssertFalse(session.outlookAllowed)
        XCTAssertFalse(session.busy)
        stale?(.success("Open Outlook"))
        session.toggleHandsFree()
        microphone.say("Open Outlook")
        XCTAssertEqual(session.approval?.action, .openOutlook)
        XCTAssertFalse(session.handsFree)
        session.rejectAction()
        XCTAssertEqual(actions.count, 2)
        session.end()
    }

    func testTypedAndScreenCommandsCannotAutoExecute() async throws {
        let session = VoiceSession(provider: MockActionProvider(), model: "qwen.q4", mode: "Hybrid", close: {})
        session.muted = true
        var actions = [VoiceAction]()
        session.performMacAction = { actions.append($0); return "Done" }
        session.screenText = "Open Outlook"
        session.send("Open Outlook")
        XCTAssertNil(session.approval)
        XCTAssertTrue(actions.isEmpty)
        session.send("Show unread")
        let proposal = try XCTUnwrap(session.approval)
        XCTAssertEqual(proposal.action, .unreadOutlook)
        XCTAssertTrue(actions.isEmpty)
        session.approveAction(proposal.id)
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(actions, [.unreadOutlook])
        XCTAssertNil(session.approval)
        XCTAssertNil(VoiceAction.parse(#"{"operation":"open_app","application":"outlook"}"#))
        session.end()
    }

    func testStopCancelsQueuedOutlookAction() async throws {
        let session = VoiceSession(provider: MockActionProvider(), model: "qwen.q4", mode: "Hybrid", close: {})
        let microphone = FixtureRecorder()
        session.installRecorder(microphone)
        session.performMacAction = { _ in XCTFail("Cancelled action dispatched"); return "Invalid" }
        session.toggleHandsFree(allowOutlook: true)
        microphone.say("Open Outlook")
        session.stop()
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertFalse(session.busy)
        XCTAssertFalse(session.outlookAllowed)
        XCTAssertEqual(microphone.starts, 1)
        session.end()
    }

    func testOutlookDoesNotToggleOffOrRetryAnUnverifiedPress() async throws {
        var calls = [Bool]()
        _ = try await OutlookFilter.apply { calls.append($0); return true }
        XCTAssertEqual(calls, [true])
        calls = []
        _ = try await OutlookFilter.apply { shouldPress in
            calls.append(shouldPress)
            return calls.count == 2
        }
        XCTAssertEqual(calls, [true, false])
        calls = []
        do {
            _ = try await OutlookFilter.apply { calls.append($0); return false }
            XCTFail("Unverified menu state reported success")
        } catch OutlookIssue.unverified {}
        XCTAssertEqual(calls, [true, false, false, false])
        XCTAssertThrowsError(try outlookMarkChecked(.attributeUnsupported, nil))
        XCTAssertThrowsError(try outlookMarkChecked(.success, "-"))
        XCTAssertTrue(try outlookMarkChecked(.success, "✓"))
        XCTAssertFalse(try outlookMarkChecked(.noValue, nil))
    }
}
#endif

extension VoiceSessionTests {
    func testSpeakingCompleteSentencesDuringGeneration() {
        var reply = SpokenReply()
        XCTAssertNil(reply.append("The value is 2."))
        XCTAssertNil(reply.append("5."))
        XCTAssertEqual(reply.append(" Next"), "The value is 2.5. ")
        XCTAssertEqual(reply.pending, "Next")
        XCTAssertNil(reply.append(" \u{60}\u{60}\u{60}swift\nNever speak this. "))
        XCTAssertTrue(reply.pending.hasPrefix("Next"))
    }
}

#if os(macOS)
import Security

extension VoiceSessionTests {
    func testDirectDesktopCommands() {
        XCTAssertEqual(DesktopInput.parse("Click at 400 300."), .click(400, 300))
        XCTAssertEqual(DesktopInput.parse("move mouse to 250, 1000"), .move(250, 1000))
        XCTAssertEqual(DesktopInput.parse("move to 0 17"), .move(0, 17))
        XCTAssertEqual(DesktopInput.parse("Scroll down"), .scroll(-3))
        XCTAssertEqual(DesktopInput.parse("Scroll up."), .scroll(3))
        XCTAssertEqual(DesktopInput.parse("press tab"), .key("tab"))
        XCTAssertEqual(DesktopInput.parse("Press down arrow"), .key("down"))
        XCTAssertEqual(DesktopInput.parse("press page up"), .key("page up"))
        XCTAssertEqual(DesktopInput.parse("Press escape."), .key("escape"))
        XCTAssertEqual(DesktopInput.parse("Type Hello, مرحبا!"), .type("Hello, مرحبا!"))
        XCTAssertEqual(DesktopInput.parse("type " + String(repeating: "a", count: 80)), .type(String(repeating: "a", count: 80)))
        for text in ["click at -1 20", "click at 1001 200", "click 12.3 40", "click at 30 20 and send",
                     "click at 30,,20", "Don't scroll down", "say press tab", "Press enter", "press command q",
                     "scroll down 200", "type ", "type hello\n", "type hi\tthere", "type A\u{202e}B",
                     "type \u{F700}", "type hello and press Enter", "type my password", "type sudo reboot",
                     "type echo ok; ls", "type " + String(repeating: "x", count: 81)] {
            XCTAssertNil(DesktopInput.parse(text), text)
        }
    }

    func testDesktopCoordinateBounds() throws {
        // AppKit's bottom Dock and top menu bar become bottom and top exclusions in Quartz.
        let frame = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let area = try DesktopArea(bounds: frame, frame: frame, visible: CGRect(x: 0, y: 60, width: 1600, height: 910))
        XCTAssertEqual(try area.point(x: 400, y: 300), CGPoint(x: 640, y: 300))
        XCTAssertThrowsError(try area.point(x: 500, y: 24))
        XCTAssertThrowsError(try area.point(x: 500, y: 950))
        XCTAssertThrowsError(try area.point(x: 1001, y: 500))
        XCTAssertThrowsError(try area.point(x: -1, y: 500))
        let sideDock = try DesktopArea(bounds: frame, frame: frame, visible: CGRect(x: 60, y: 0, width: 1540, height: 970))
        XCTAssertThrowsError(try sideDock.point(x: 10, y: 500))
        XCTAssertThrowsError(try DesktopArea(bounds: frame, frame: frame, visible: .zero))
    }

    func testDesktopRequirements() {
        for id in ["com.apple.Terminal", "com.googlecode.iterm2", "com.apple.systempreferences",
                   "com.apple.Passwords", "local.qwen4.m4.chat.q4km", "com.microsoft.VSCode", "org.unknown"] {
            XCTAssertNil(DesktopTarget.signingRequirement(for: id), id)
        }
        for id in ["com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox", "com.microsoft.edgemac",
                   "com.brave.Browser", "company.thebrowser.Browser", "com.vivaldi.Vivaldi",
                   "com.apple.TextEdit", "com.apple.iWork.Pages", "com.microsoft.Outlook"] {
            guard let expression = DesktopTarget.signingRequirement(for: id) else { return XCTFail(id) }
            var requirement: SecRequirement?
            XCTAssertEqual(SecRequirementCreateWithString(expression as CFString, [], &requirement), errSecSuccess, id)
        }
    }
}
#endif

#if os(macOS)
import ScreenCaptureKit
extension VoiceSessionTests {
    func testLiveScreenSettingsAndAudioScope() throws {
        let size = CGSize(width: 1728, height: 1117)
        let view = try DesktopStream.configuration(size: size, scale: 2, systemAudio: false)
        XCTAssertFalse(view.capturesAudio)
        XCTAssertFalse(view.captureMicrophone)
        XCTAssertTrue(view.showsCursor)
        XCTAssertEqual(view.width, 1600)
        XCTAssertEqual(view.queueDepth, 3)
        let sound = try DesktopStream.configuration(size: size, scale: 2, systemAudio: true)
        XCTAssertTrue(sound.capturesAudio)
        XCTAssertTrue(sound.excludesCurrentProcessAudio)
        XCTAssertEqual(sound.sampleRate, 16000)
        XCTAssertEqual(sound.channelCount, 1)
        XCTAssertThrowsError(try DesktopStream.configuration(size: .zero, scale: 1, systemAudio: true))
    }

    func testVisualCommandScope() throws {
        let intent = try XCTUnwrap(DesktopIntent.parse("Click the Search button."))
        XCTAssertEqual(intent.coordinates(#"{"x":150,"y":640}"#), .click(150, 640))
        XCTAssertEqual(intent.coordinates(#"{"y":640,"x":150}"#), .click(150, 640))
        for invalid in [#"{"x":-1,"y":1}"#, #"{"x":1,"y":1001}"#, #"{"x":1,"y":1,"type":"x"}"#,
                        #"{"x":0,"x":1,"y":1}"#, #"{"x":true,"y":1}"#, "Click 10,20", "{}"] {
            XCTAssertNil(intent.coordinates(invalid))
        }
        let match = DesktopLabel(text: "Search", x: 321, y: 170)
        XCTAssertEqual(try intent.resolve([match]), .click(321, 170))
        XCTAssertThrowsError(try intent.resolve([match, match]))
        XCTAssertNil(DesktopIntent.parse("Click the Search button and send the message"))
        XCTAssertNil(DesktopIntent.parse("Please explain how to click here"))
        XCTAssertNil(DesktopIntent.parse("Don't click Search"))
        XCTAssertNil(DesktopIntent.parse("Click at 1200 400"))
        XCTAssertNil(DesktopIntent.parse("Click At 1200 400"))
        XCTAssertNil(DesktopIntent.parse("Move to -1 400"))
        XCTAssertEqual(DesktopIntent.parse("Point to Maps")?.coordinates(#"{"x":20,"y":10}"#), .move(20,10))
    }

    func testDesktopChangeInvalidatesTarget() throws {
        func solid(_ color: NSColor, on display: CGDirectDisplayID = 1) throws -> DesktopFrame {
            let image = NSImage(size: CGSize(width: 128, height: 128), flipped: false) { rect in
                color.setFill()
                rect.fill()
                return true
            }
            let cg = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
            return DesktopFrame(display: display, image: cg)
        }
        let first = try solid(.black)
        XCTAssertTrue(DesktopChange.stable(first, try solid(.black), .click(500,500)))
        XCTAssertFalse(DesktopChange.stable(first, try solid(.white), .click(500,500)))
        XCTAssertFalse(DesktopChange.stable(first, try solid(.black, on: 2), .key("tab")))
    }
}
#endif

#if os(macOS)
extension VoiceSessionTests {
    func testDesktopOverlayGeometry() {
        let visible = CGRect(x: -100, y: 50, width: 1440, height: 900)
        let origin = DesktopOverlayLayout.anchor(.zero, in: visible)
        XCTAssertEqual(origin, CGPoint(x: -100, y: 950))
        XCTAssertEqual(DesktopOverlayLayout.anchor(CGPoint(x: 1, y: 1), in: visible), CGPoint(x: 1340, y: 50))
        XCTAssertEqual(DesktopOverlayLayout.anchor(CGPoint(x: 0.25, y: 0.1), in: visible), CGPoint(x: 260, y: 860))
        XCTAssertNil(DesktopOverlayLayout.anchor(CGPoint(x: -0.01, y: 1), in: visible))
        XCTAssertNil(DesktopOverlayLayout.anchor(CGPoint(x: 0.8, y: 1.01), in: visible))
        XCTAssertNil(DesktopOverlayLayout.anchor(CGPoint(x: CGFloat.nan, y: 0.5), in: visible))
        XCTAssertNil(DesktopOverlayLayout.anchor(.zero, in: .zero))
        let bar = CGRect(x: 390, y: 66, width: 490, height: 86)
        let point = CGPoint(x: 540, y: 90)
        let moved = DesktopOverlayLayout.avoiding(point, bar: bar, visible: visible)
        XCTAssertTrue(visible.contains(moved))
        XCTAssertFalse(moved.contains(point))
        XCTAssertEqual(DesktopOverlayLayout.avoiding(point, bar: moved, visible: visible), moved)
        XCTAssertEqual(DesktopOverlayLayout.avoiding(CGPoint(x: 540, y: 900), bar: moved, visible: visible), bar)
    }

    func testDesktopBarControls() {
        let ready = DesktopBarControls(ready: true, pending: false, micEnabled: false)
        XCTAssertTrue(ready.canSend("Find Copy"))
        XCTAssertFalse(ready.canSend("  \n  "))
        XCTAssertTrue(ready.canToggleMic)
        let pending = DesktopBarControls(ready: true, pending: true, micEnabled: false)
        XCTAssertFalse(pending.canSend("Find Copy"))
        XCTAssertFalse(pending.canToggleMic)
        let busy = DesktopBarControls(ready: false, pending: false, micEnabled: false)
        XCTAssertFalse(busy.canEdit)
        XCTAssertFalse(busy.canToggleMic)
        let listening = DesktopBarControls(ready: false, pending: false, micEnabled: true)
        XCTAssertFalse(listening.canSend("Find Copy"))
        XCTAssertTrue(listening.canToggleMic)
    }
}
#endif

#if os(macOS)
extension VoiceSessionTests {
    func testLiveWorkflowGrammar() throws {
        XCTAssertEqual(MacWorkflow.parse("Open Outlook, then filter by unread messages."),
                       .action(.openOutlook, followUp: "filter by unread messages."))
        XCTAssertEqual(MacWorkflow.parse("Open Safari and then highlight Search"),
                       .action(.openApp("safari"), followUp: "highlight Search"))
        XCTAssertEqual(MacWorkflow.parse("Open Notes then type Hello"), .action(.openApp("notes"), followUp: "type Hello"))
        XCTAssertEqual(MacWorkflow.parse("Open Mail then open Calendar"), .action(.openApp("mail"), followUp: "open Calendar"))
        XCTAssertEqual(MacWorkflow.parse("Type Hello then open Outlook"), .desktop)
        XCTAssertEqual(MacWorkflow.parse("Copy selection to Notes"), .transfer(.openApp("notes")))
        XCTAssertEqual(MacWorkflow.parse("Copy selected text to Text Edit."), .transfer(.openApp("textedit")))
        XCTAssertEqual(MacWorkflow.parse("Copy selection to Outlook"), .unsupported)
        XCTAssertEqual(MacWorkflow.parse("Copy selection to Notes then click Send"), .unsupported)
        XCTAssertEqual(DesktopInput.selection("Open Outlook then scroll up"), .type("Open Outlook then scroll up"))
        XCTAssertNil(DesktopInput.selection("first\nsecond"))
        XCTAssertNil(DesktopInput.selection("password"))
        XCTAssertNil(DesktopInput.selection(String(repeating: "a", count: 81)))
        XCTAssertEqual(MacWorkflow.parse("Clear highlight."), .clear)
        XCTAssertEqual(MacWorkflow.parse("Stop listening"), .stop)
        for invalid in ["Open Terminal", "Open Outlook then send mail", "Open Notes then press Return",
                        "Open Safari then click Search then scroll up", "Open Notes then show unread",
                        "Open Safari\nthen open Mail", "Open Mail then type password"] {
            XCTAssertEqual(MacWorkflow.parse(invalid), .unsupported, invalid)
        }
        XCTAssertEqual(MacWorkflow.parse("Which app is open?"), .desktop)
        XCTAssertNil(VoiceAction.openApp("terminal").bundleID)
        XCTAssertNil(VoiceAction.parse(#"{"operation":"open_app","application":"safari"}"#))
        for (_, app) in VoiceAction.applications { XCTAssertNotNil(DesktopTarget.signingRequirement(for: app.id)) }
    }

    func testHighlightIsDisplayOnly() throws {
        let box = CGRect(x: 0.2, y: 0.72, width: 0.1, height: 0.06)
        let hit = DesktopLabel(text: "Search", x: 250, y: 750, rect: box)
        let expected: [(String, AnnotationStyle)] = [
            ("Highlight the Search button.", .highlight),
            ("Mark Search", .highlight),
            ("Circle Search", .circle),
            ("Show me where Search is", .arrow),
            ("Point out Search", .arrow),
            ("Arrow to Search", .arrow)
        ]
        for (phrase, style) in expected {
            let intent = try XCTUnwrap(DesktopIntent.parse(phrase), phrase)
            XCTAssertTrue(intent.annotate, phrase)
            XCTAssertEqual(intent.annotationStyle, style, phrase)
            XCTAssertFalse(intent.click, phrase)
            let resolved = try XCTUnwrap(intent.resolveMatch([hit]))
            XCTAssertEqual(resolved.input.point, CGPoint(x: 0.25, y: 0.75))
            XCTAssertEqual(resolved.bounds, box)
            XCTAssertThrowsError(try intent.resolve([hit, hit]))
        }
        XCTAssertEqual(DesktopIntent.parse("حدد بحث")?.annotationStyle, .highlight)
        XCTAssertEqual(DesktopIntent.parse("حوط حفظ")?.annotationStyle, .circle)
        XCTAssertEqual(DesktopIntent.parse("أشر إلى بحث")?.annotationStyle, .arrow)
        XCTAssertFalse(try XCTUnwrap(DesktopIntent.parse("Move to Search")).annotate)
        XCTAssertFalse(try XCTUnwrap(DesktopIntent.parse("Point to Search")).annotate)
        XCTAssertFalse(try XCTUnwrap(DesktopIntent.parse("Click Search")).annotate)
        XCTAssertNil(DesktopIntent.parse("Highlight Search and click OK"))

        let screen = CGRect(x: 0, y: 0, width: 1000, height: 500)
        XCTAssertEqual(DesktopOverlayLayout.rect(CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.1), in: screen),
                       CGRect(x: 100, y: 350, width: 300, height: 50))
        XCTAssertNil(DesktopOverlayLayout.rect(CGRect(x: -0.1, y: 0.2, width: 0.3, height: 0.1), in: screen))
        XCTAssertNil(DesktopOverlayLayout.rect(CGRect(x: 0.8, y: 0.2, width: 0.3, height: 0.1), in: screen))
        XCTAssertNil(DesktopOverlayLayout.rect(.zero, in: screen))
    }

    func testActionVerificationOutcomes() {
        let beforeType = DesktopVerifier.TypingSnapshot(value: "Draft: ", selectionLocation: 7, selectionLength: 0)
        let afterType = DesktopVerifier.TypingSnapshot(value: "Draft: Hello", selectionLocation: 12, selectionLength: 0)
        let verifiedType = DesktopVerifier.verifyTyping(literal: "Hello", before: beforeType, after: afterType, app: "Notes")
        XCTAssertEqual(verifiedType, .verified("Typed into Notes."))
        XCTAssertEqual(verifiedType.tag, "Verified")

        let caretOnlyBefore = DesktopVerifier.TypingSnapshot(value: nil, selectionLocation: 10, selectionLength: 0)
        let caretOnlyAfter = DesktopVerifier.TypingSnapshot(value: nil, selectionLocation: 15, selectionLength: 0)
        XCTAssertEqual(DesktopVerifier.verifyTyping(literal: "Hello", before: caretOnlyBefore, after: caretOnlyAfter, app: "TextEdit"),
                       .verified("Typed into TextEdit."))

        let unchangedType = DesktopVerifier.verifyTyping(literal: "Hello", before: beforeType, after: beforeType, app: "Notes")
        XCTAssertEqual(unchangedType.tag, "Sent (unverified)")
        XCTAssertEqual(DesktopVerifier.verifyTyping(literal: "Hello", before: beforeType, after: nil, app: "Notes").tag, "Sent (unverified)")

        XCTAssertEqual(DesktopVerifier.verifyMove(expected: CGPoint(x: 100, y: 200), actual: CGPoint(x: 102, y: 199), app: "Safari").tag, "Verified")
        XCTAssertEqual(DesktopVerifier.verifyMove(expected: CGPoint(x: 100, y: 200), actual: CGPoint(x: 120, y: 200), app: "Safari").tag, "Sent (unverified)")
        XCTAssertEqual(DesktopVerifier.verifyMove(expected: CGPoint(x: 100, y: 200), actual: nil, app: "Safari").tag, "Sent (unverified)")

        let beforeControl = DesktopVerifier.ControlSnapshot(valueDescription: "n:0", focusChanged: false, windowFrame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let toggledControl = DesktopVerifier.ControlSnapshot(valueDescription: "n:1", focusChanged: false, windowFrame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let focusedControl = DesktopVerifier.ControlSnapshot(valueDescription: "n:0", focusChanged: true, windowFrame: CGRect(x: 0, y: 0, width: 800, height: 600))
        XCTAssertEqual(DesktopVerifier.verifyInteraction(kind: "Click", before: beforeControl, after: toggledControl, frameChanged: false, app: "Safari").tag, "Verified")
        XCTAssertEqual(DesktopVerifier.verifyInteraction(kind: "Tab key", before: beforeControl, after: focusedControl, frameChanged: false, app: "Safari").tag, "Verified")
        XCTAssertEqual(DesktopVerifier.verifyInteraction(kind: "Scroll", before: beforeControl, after: beforeControl, frameChanged: true, app: "Safari").tag, "Verified")
        XCTAssertEqual(DesktopVerifier.verifyInteraction(kind: "Click", before: beforeControl, after: beforeControl, frameChanged: false, app: "Safari").tag, "Sent (unverified)")

        XCTAssertEqual(DesktopActionOutcome.cancelled("Stopped").summary, "Cancelled · Stopped")
        XCTAssertEqual(DesktopActionOutcome.failed("Blocked").summary, "Failed · Blocked")
    }

    func testLiveAppReviewAndRevocation() async throws {
        let session = VoiceSession(provider: MockActionProvider(), model: "muse.iq2", mode: "Hybrid", close: {})
        let mic = FixtureRecorder()
        session.installRecorder(mic)
        session.startLiveStream = { _ in }
        session.muted = true
        var performed: [VoiceAction] = []
        var pending: ((Bool) -> Void)?
        session.reviewDecision = { _, decision in pending = decision }
        session.performMacAction = { action in performed.append(action); return "Done" }
        session.toggleHandsFree(allowOutlook: true, shareDesktop: true)
        try await Task.sleep(for: .milliseconds(50))
        session.submitDesktopText("Open Outlook")
        XCTAssertEqual(session.phase, .reviewing)
        XCTAssertTrue(performed.isEmpty)
        let approval = try XCTUnwrap(pending)
        approval(true)
        approval(true)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(performed, [.openOutlook])
        XCTAssertEqual(session.lastActionOutcome, .verified("Done"))
        XCTAssertEqual(session.phase, .listening)
        mic.say("Open Outlook then filter by unread messages")
        XCTAssertEqual(session.phase, .reviewing)
        pending?(false)
        XCTAssertEqual(session.lastActionOutcome?.tag, "Cancelled")
        XCTAssertEqual(session.phase, .listening)
        mic.say("Open Outlook")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(performed, [.openOutlook, .openOutlook])
        mic.say("Open Safari")
        XCTAssertEqual(session.phase, .reviewing)
        session.stop()
        pending?(true)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(performed, [.openOutlook, .openOutlook])
        XCTAssertFalse(session.handsFree)
        XCTAssertNil(session.lastActionOutcome)
        session.end()
    }

    func testLiveKeyboardMicAndStop() async throws {
        let session = VoiceSession(provider: MockActionProvider(), model: "qwen.q4", mode: "Hybrid", close: {})
        let mic = FixtureRecorder()
        session.installRecorder(mic)
        session.startLiveStream = { _ in }
        session.muted = true
        session.performMacAction = { _ in XCTFail("Unexpected action"); return "" }
        session.toggleHandsFree(allowOutlook: true, shareDesktop: true, typedOnly: true)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(session.phase, .idle)
        XCTAssertTrue(session.handsFree)
        XCTAssertFalse(session.outlookAllowed)
        XCTAssertFalse(session.microphoneEnabled)
        XCTAssertEqual(mic.starts, 0)
        session.select("muse.iq2")
        XCTAssertEqual(session.selection, "qwen.q4")
        XCTAssertThrowsError(try session.configureCloud(address: "https://example.com", token: "sample"))
        session.submitDesktopText("Clear highlight")
        XCTAssertEqual(session.messages.last?.text, "Cleared the highlight.")
        session.submitDesktopText("Open Notes then type Hello")
        XCTAssertTrue(session.messages.last?.text.contains("Cursor and keyboard") == true)
        session.toggleDesktopMic()
        let stale = try XCTUnwrap(mic.finishTurn)
        XCTAssertEqual(mic.starts, 1)
        session.submitDesktopText("Clear highlight")
        XCTAssertEqual(mic.starts, 2)
        stale(.success("Open Outlook"))
        XCTAssertEqual(session.phase, .listening)
        mic.say("Clear highlight")
        XCTAssertEqual(mic.starts, 3)
        session.toggleDesktopMic()
        XCTAssertFalse(session.microphoneEnabled)
        XCTAssertEqual(session.phase, .idle)
        session.submitDesktopText("Stop listening")
        XCTAssertFalse(session.handsFree)
        XCTAssertNil(session.desktop)
        session.end()
    }

    func testAgentActionParserAndGuardrails() throws {
        let openURL = try XCTUnwrap(AgentStep.parse(#"{"action":"open_url","url":"https://app.diagrams.net/?splash=0","app":"chrome","thought":"Open draw.io"}"#))
        XCTAssertEqual(openURL.action, .openURL(url: URL(string: "https://app.diagrams.net/?splash=0")!, browser: "chrome"))
        XCTAssertEqual(openURL.thought, "Open draw.io")

        let fenced = try XCTUnwrap(AgentStep.parse("```json\n{\"action\":\"drag\",\"from_x\":90,\"from_y\":210,\"to_x\":420,\"to_y\":260,\"thought\":\"Drag box\"}\n```"))
        XCTAssertEqual(fenced.action, .drag(fromX: 90, fromY: 210, toX: 420, toY: 260))

        let dbl = try XCTUnwrap(AgentStep.parse(#"{"action":"double_click","x":420,"y":260}"#))
        XCTAssertEqual(dbl.action, .click(x: 420, y: 260, button: .left, clicks: 2))

        let right = try XCTUnwrap(AgentStep.parse(#"{"action":"right_click","x":300,"y":300}"#))
        XCTAssertEqual(right.action, .click(x: 300, y: 300, button: .right, clicks: 1))

        let typed = try XCTUnwrap(AgentStep.parse(#"{"action":"type","text":"API Gateway","submit":true}"#))
        XCTAssertEqual(typed.action, .type(text: "API Gateway", submit: true))

        let hotkey = try XCTUnwrap(AgentStep.parse(#"{"action":"hotkey","keys":["cmd","l"]}"#))
        XCTAssertEqual(hotkey.action, .hotkey(modifiers: ["command"], key: "l"))

        let done = try XCTUnwrap(AgentStep.parse(#"{"action":"done","summary":"Created architecture diagram."}"#))
        XCTAssertEqual(done.action, .done(summary: "Created architecture diagram."))
        XCTAssertTrue(done.action.isTerminal)

        let ask = try XCTUnwrap(AgentStep.parse(#"{"action":"ask_user","question":"Save to device?"}"#))
        XCTAssertEqual(ask.action, .askUser(question: "Save to device?"))

        // Security guardrails
        XCTAssertNil(AgentStep.parse(#"{"action":"open_app","app":"Terminal"}"#))
        XCTAssertNil(AgentStep.parse(#"{"action":"open_app","app":"Passwords"}"#))
        XCTAssertNil(AgentStep.parse(#"{"action":"open_url","url":"javascript:alert(1)"}"#))
        XCTAssertNil(AgentStep.parse(#"{"action":"open_url","url":"file:///etc/passwd"}"#))
        XCTAssertNil(AgentStep.parse(#"{"action":"open_url","url":"http://example.com"}"#))
        XCTAssertNotNil(AgentStep.parse(#"{"action":"open_url","url":"http://localhost:3000"}"#))
        XCTAssertNil(AgentStep.parse(#"{"action":"hotkey","keys":["command","q"]}"#))
        XCTAssertNil(AgentStep.parse(#"{"action":"click","x":1200,"y":100}"#))
        XCTAssertNil(AgentStep.parse(#"{"action":"drag","from_x":-1,"from_y":0,"to_x":100,"to_y":100}"#))

        let diagram = try XCTUnwrap(AgentStep.parse(#"{"action":"draw_diagram","app":"chrome","title":"Shop Arch","nodes":[{"id":"c","label":"Web Client","tier":0,"kind":"client"},{"id":"db","label":"Postgres","tier":2,"kind":"database"}],"edges":[{"from":"c","to":"db","label":"SQL"}]}"#))
        guard case .drawDiagram(let title, let nodes, let edges, let browser) = diagram.action else {
            return XCTFail("Expected drawDiagram")
        }
        XCTAssertEqual(title, "Shop Arch")
        XCTAssertEqual(nodes.count, 2)
        XCTAssertEqual(edges.count, 1)
        XCTAssertEqual(browser, "chrome")
        let url = try XCTUnwrap(DrawIOBuilder.url(title: title, nodes: nodes, edges: edges))
        XCTAssertTrue(url.absoluteString.hasPrefix("https://app.diagrams.net/?splash=0#R"))
        let xml = DrawIOBuilder.xml(title: "A & B", nodes: nodes, edges: edges)
        XCTAssertTrue(xml.contains("A &amp; B"))
        XCTAssertTrue(xml.contains("Web Client"))
        XCTAssertTrue(xml.contains("shape=cylinder3"))

        let yt = try XCTUnwrap(AgentFastPath.parse("Open YouTube and search for Qwen4."))
        XCTAssertEqual(yt.action, .openURL(url: URL(string: "https://www.youtube.com/results?search_query=Qwen4")!, browser: "chrome"))
        let ytSafari = try XCTUnwrap(AgentFastPath.parse("Search Qwen4 on YouTube in Safari"))
        XCTAssertEqual(ytSafari.action, .openURL(url: URL(string: "https://www.youtube.com/results?search_query=Qwen4")!, browser: "safari"))
        let gg = try XCTUnwrap(AgentFastPath.parse("Search Google for Apple Silicon"))
        XCTAssertEqual(gg.action, .openURL(url: URL(string: "https://www.google.com/search?q=Apple%20Silicon")!, browser: "chrome"))
        let site = try XCTUnwrap(AgentFastPath.parse("Open draw.io", hasInstalledApp: { _ in false }))
        XCTAssertEqual(site.action, .openURL(url: URL(string: "https://app.diagrams.net/?splash=0")!, browser: "chrome"))
        let siteWeb = try XCTUnwrap(AgentFastPath.parse("Open draw.io in Chrome", hasInstalledApp: { _ in true }))
        XCTAssertEqual(siteWeb.action, .openURL(url: URL(string: "https://app.diagrams.net/?splash=0")!, browser: "chrome"))
        let offlineApp = try XCTUnwrap(AgentFastPath.parse("I need you to open the installed draw.io application.", hasInstalledApp: { $0.lowercased() == "draw.io" }))
        XCTAssertEqual(offlineApp.action, .openApp(name: "draw.io"))
        let offlineApp2 = try XCTUnwrap(AgentFastPath.parse("Open the offline application of draw.io", hasInstalledApp: { $0.lowercased() == "draw.io" }))
        XCTAssertEqual(offlineApp2.action, .openApp(name: "draw.io"))
        XCTAssertNil(AgentFastPath.parse("Open draw.io in Chrome and draw an architecture diagram for an e-commerce app"))
        XCTAssertNil(AgentFastPath.parse("Open draw.io and draw the pyramids."))
        XCTAssertNil(AgentFastPath.parse("Open the offline application of draw.io and draw the pyramids."))
        XCTAssertNil(AgentFastPath.parse("Open Terminal"))

        // IQ2 parser resilience: trailing commas, numeric strings, action aliases, offline draw.io shapes
        let trailing = try XCTUnwrap(AgentStep.parse(#"{"action":"left_click","x":"420","y":"300","thought":"Click canvas",}"#))
        XCTAssertEqual(trailing.action, .click(x: 420, y: 300, button: .left, clicks: 1))
        let aliasFinish = try XCTUnwrap(AgentStep.parse(#"{"action":"finish","summary":"All done."}"#))
        XCTAssertEqual(aliasFinish.action, .done(summary: "All done."))
        let stringHotkey = try XCTUnwrap(AgentStep.parse(#"{"action":"shortcut","keys":"cmd+l"}"#))
        XCTAssertEqual(stringHotkey.action, .hotkey(modifiers: ["command"], key: "l"))
        let shapesStep = try XCTUnwrap(AgentStep.parse(##"{"action":"draw_diagram","app":"draw.io","title":"Pyramids","shapes":[{"id":"p1","kind":"pyramid","label":"Great Pyramid","x":140,"y":220,"width":260,"height":240,"fill":"#ffe6cc","stroke":"#d79b00"},{"id":"p2","kind":"triangle","label":"Khafre","x":360,"y":260,"width":200,"height":200}]}"##))
        guard case .drawShapes(let sTitle, let shapes, _, let sTarget) = shapesStep.action else {
            return XCTFail("Expected drawShapes")
        }
        XCTAssertEqual(sTitle, "Pyramids")
        XCTAssertEqual(shapes.count, 2)
        XCTAssertEqual(sTarget, "draw.io")
        let shapeXML = DrawIOBuilder.xml(title: sTitle, nodes: [], edges: [], shapes: shapes)
        XCTAssertTrue(shapeXML.contains("triangle;whiteSpace=wrap;html=1;direction=north;"))
        XCTAssertTrue(shapeXML.contains("Great Pyramid"))

        XCTAssertTrue(AgentPromptBuilder.isDiagramGoal("Open draw.io and draw the pyramids."))
        XCTAssertTrue(AgentPromptBuilder.isDiagramGoal("Please draw the pyramids in the opened application of draw.io."))
        XCTAssertFalse(AgentPromptBuilder.isDiagramGoal("I need you to open the installed draw.io application."))
        XCTAssertFalse(AgentPromptBuilder.isQuestionGoal("Now the target ab is in the front, so police start drawing the pyramids."))
        XCTAssertTrue(AgentPromptBuilder.isQuestionGoal("What is on my screen?"))
    }

    func testAutonomousAgentMultiStepLoopAndStop() async throws {
        final class MockAgentProvider: NSObject, AneesVoiceProvider {
            var responses: [String]
            var index = 0
            init(_ responses: [String]) { self.responses = responses }
            func unavailableReason(_ model: String, mode: String) -> String? { nil }
            func generate(_ text: String, model: String, mode: String, prior: Data,
                          update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                let next = index < responses.count ? responses[index] : #"{"action":"done","summary":"Done"}"#
                index += 1
                update(next)
                done(Data([1]), nil)
            }
            func generateLiveAgent(_ text: String, model: String, mode: String, stamp: String, ocr: String,
                                   update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                generate(text, model: model, mode: mode, prior: Data(), update: update, done: done)
            }
            func cancelGeneration() {}
        }

        let image = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill(); return true
        }
        let cg = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let provider = MockAgentProvider([
            #"{"action":"open_url","url":"https://app.diagrams.net/?splash=0","app":"chrome","thought":"Open draw.io"}"#,
            #"{"action":"drag","from_x":100,"from_y":220,"to_x":420,"to_y":260,"thought":"Place API Gateway box"}"#,
            #"{"action":"type","text":"API Gateway","submit":false,"thought":"Label the box"}"#,
            #"{"action":"done","summary":"Opened draw.io and drew the API Gateway."}"#
        ])
        let session = VoiceSession(provider: provider, model: "qwen.q4", mode: "Hybrid", close: {})
        session.muted = true
        session.startLiveStream = { desk in
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: cg))
        }
        var executed: [AgentAction] = []
        session.executeAgentAction = { action, _, _ in
            executed.append(action)
            session.desktop?.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: cg))
            return action.title
        }
        session.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        try await Task.sleep(for: .milliseconds(60))
        session.submitDesktopText("Open draw.io in Chrome and draw an architecture diagram")
        for _ in 0..<40 where session.phase != .idle {
            try await Task.sleep(for: .milliseconds(80))
        }
        XCTAssertEqual(executed.count, 3)
        XCTAssertEqual(executed[0], .openURL(url: URL(string: "https://app.diagrams.net/?splash=0")!, browser: "chrome"))
        XCTAssertEqual(executed[1], .drag(fromX: 100, fromY: 220, toX: 420, toY: 260))
        XCTAssertEqual(executed[2], .type(text: "API Gateway", submit: false))
        XCTAssertEqual(session.lastActionOutcome, .verified("Opened draw.io and drew the API Gateway."))
        session.end()
    }

    func testAccessibilityDiagnosticsAndBannerPersistence() async throws {
        XCTAssertNil(DesktopAccess.issueMessage(axTrusted: true, postEventAccess: true))

        let restartMsg = try XCTUnwrap(DesktopAccess.issueMessage(axTrusted: true, postEventAccess: false))
        XCTAssertTrue(restartMsg.contains("Quit Anees"))
        XCTAssertTrue(DesktopAccess.needsPrivacySettings(restartMsg))
        XCTAssertEqual(DesktopAccess.privacySettingsURL(for: restartMsg)?.absoluteString,
                       "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")

        let staleMsg = try XCTUnwrap(DesktopAccess.issueMessage(axTrusted: false, postEventAccess: false))
        XCTAssertTrue(staleMsg.contains("remove it"))
        XCTAssertTrue(DesktopAccess.needsPrivacySettings(staleMsg))
        XCTAssertEqual(DesktopAccess.issueMessage(axTrusted: false, postEventAccess: true), staleMsg)

        XCTAssertFalse(DesktopAccess.needsPrivacySettings("Opened Excel."))
        XCTAssertFalse(DesktopAccess.needsPrivacySettings(nil))

        final class SingleClickProvider: NSObject, AneesVoiceProvider {
            func unavailableReason(_ model: String, mode: String) -> String? { nil }
            func generate(_ text: String, model: String, mode: String, prior: Data,
                          update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                update(#"{"action":"click","x":300,"y":300,"thought":"Click cell"}"#)
                done(Data([1]), nil)
            }
            func generateLiveAgent(_ text: String, model: String, mode: String, stamp: String, ocr: String,
                                   update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                generate(text, model: model, mode: mode, prior: Data(), update: update, done: done)
            }
            func cancelGeneration() {}
        }

        let image = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill(); return true
        }
        let cg = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let mic = FixtureRecorder()
        let session = VoiceSession(provider: SingleClickProvider(), model: "qwen.q4", mode: "Hybrid", close: {})
        session.installRecorder(mic)
        session.muted = true
        session.startLiveStream = { desk in
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: cg))
        }
        session.executeAgentAction = { _, _, _ in
            throw ScreenFailure(message: staleMsg)
        }
        session.toggleHandsFree(shareDesktop: true, controls: true, agentMode: true, agentAutoRun: true)
        try await Task.sleep(for: .milliseconds(60))
        session.submitDesktopText("Open Excel and draw the payroll format")
        for _ in 0..<40 where session.phase != .listening {
            try await Task.sleep(for: .milliseconds(60))
        }
        XCTAssertEqual(session.lastActionOutcome, .failed(staleMsg))
        // Status must remain set even after hands-free listening resumes so Reveal App / Open Settings stay visible.
        XCTAssertEqual(session.status, staleMsg)
        session.end()
    }

    func testAgentRejectsNonJSONThoughtAndPreservesRecentContext() async throws {
        final class RetryingAgentProvider: NSObject, AneesVoiceProvider {
            var prompts: [String] = []
            var responses: [String]
            init(_ responses: [String]) { self.responses = responses }
            func unavailableReason(_ model: String, mode: String) -> String? { nil }
            func generate(_ text: String, model: String, mode: String, prior: Data,
                          update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                prompts.append(text)
                let next = responses.isEmpty ? #"{"action":"done","summary":"Done"}"# : responses.removeFirst()
                update(next)
                done(Data([1]), nil)
            }
            func generateLiveAgent(_ text: String, model: String, mode: String, stamp: String, ocr: String,
                                   update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                generate(text, model: model, mode: mode, prior: Data(), update: update, done: done)
            }
            func generateAgentText(_ text: String, model: String, mode: String,
                                   update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                generate(text, model: model, mode: mode, prior: Data(), update: update, done: done)
            }
            func cancelGeneration() {}
        }

        let image = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill(); return true
        }
        let cg = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let provider = RetryingAgentProvider([
            "Thought: This is a finish.",
            #"{"action":"draw_diagram","app":"draw.io","title":"Pyramids","shapes":[{"id":"p1","kind":"pyramid","label":"Great Pyramid","x":140,"y":220,"width":260,"height":240}]}"#,
            #"{"action":"done","summary":"Continued drawing in draw.io."}"#
        ])
        let session = VoiceSession(provider: provider, model: "qwen.iq2", mode: "Hybrid", close: {})
        session.muted = true
        session.startLiveStream = { desk in
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: cg))
        }
        var executed: [AgentAction] = []
        session.executeAgentAction = { action, _, _ in
            executed.append(action)
            return "Opened “Pyramids” in draw.io with 1 shapes."
        }
        session.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        try await Task.sleep(for: .milliseconds(60))

        // Turn 1: "Thought: This is a finish." must NOT be treated as Verified; it must retry and execute the drawing.
        session.submitDesktopText("Please draw the pyramids in the opened draw.io application.")
        for _ in 0..<40 where session.phase != .idle {
            try await Task.sleep(for: .milliseconds(60))
        }
        XCTAssertEqual(executed.count, 1)
        if case .drawShapes(let title, let shapes, _, let target) = executed[0] {
            XCTAssertEqual(title, "Pyramids")
            XCTAssertEqual(shapes.count, 1)
            XCTAssertEqual(target, "draw.io")
        } else {
            XCTFail("Expected drawShapes after retry, got \(executed[0])")
        }
        XCTAssertEqual(session.lastActionOutcome, .verified("Opened “Pyramids” in draw.io with 1 shapes."))

        // Turn 2: Follow-up utterance must receive prior goal context.
        session.submitDesktopText("Now it's on the front and I have clicked it.")
        for _ in 0..<40 where session.phase != .idle {
            try await Task.sleep(for: .milliseconds(60))
        }
        XCTAssertTrue(provider.prompts.last?.contains("Please draw the pyramids") == true)
        session.end()
    }

    func testVisibleMouseTrajectoryFastPathsAndInstantOCRClick() async throws {
        // Smooth ease-in-out trajectory for visible mouse motion
        let path = AgentExecutor.mouseTrajectory(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 600, y: 400))
        XCTAssertGreaterThanOrEqual(path.count, 14)
        XCTAssertLessThanOrEqual(path.count, 36)
        XCTAssertEqual(path.last, CGPoint(x: 600, y: 400))
        XCTAssertGreaterThan(path[0].x, 100)
        XCTAssertLessThan(path[0].x, 600)
        // Tiny move snaps directly without redundant steps
        XCTAssertEqual(AgentExecutor.mouseTrajectory(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 10.5, y: 10.5)),
                       [CGPoint(x: 10.5, y: 10.5)])

        // Direct mouse/drag/keyboard fast-path commands execute without waiting on LLM inference
        XCTAssertEqual(AgentFastPath.parse("Move mouse to 500 320")?.action, .move(x: 500, y: 320))
        XCTAssertEqual(AgentFastPath.parse("Click at 400 300")?.action, .click(x: 400, y: 300, button: .left, clicks: 1))
        XCTAssertEqual(AgentFastPath.parse("Double click at 420 260")?.action, .click(x: 420, y: 260, button: .left, clicks: 2))
        XCTAssertEqual(AgentFastPath.parse("Right click at 300 300")?.action, .click(x: 300, y: 300, button: .right, clicks: 1))
        XCTAssertEqual(AgentFastPath.parse("Drag from 120 220 to 520 420")?.action, .drag(fromX: 120, fromY: 220, toX: 520, toY: 420))
        XCTAssertEqual(AgentFastPath.parse("Type hello world and press enter")?.action, .type(text: "hello world", submit: true))
        XCTAssertEqual(AgentFastPath.parse("Press command c")?.action, .hotkey(modifiers: ["command"], key: "c"))
        XCTAssertEqual(AgentFastPath.parse("Press enter")?.action, .key(name: "return"))

        // Explicit mouse/drag instructions stay in interactive mouse loop instead of XML diagram export
        XCTAssertFalse(AgentPromptBuilder.isDiagramGoal("Draw a box in draw.io using the mouse"))
        XCTAssertFalse(AgentPromptBuilder.isDiagramGoal("Drag a triangle onto the draw.io canvas"))

        // Instant OCR click in agent mode resolves a unique visible label without invoking the model
        final class NeverCalledProvider: NSObject, AneesVoiceProvider {
            var calls = 0
            func unavailableReason(_ model: String, mode: String) -> String? { nil }
            func generate(_ text: String, model: String, mode: String, prior: Data,
                          update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                calls += 1
                done(nil, "Should not invoke model for exact OCR click")
            }
            func cancelGeneration() {}
        }

        let image = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill(); return true
        }
        let cg = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let provider = NeverCalledProvider()
        let session = VoiceSession(provider: provider, model: "qwen.q4", mode: "Hybrid", close: {})
        session.muted = true
        session.startLiveStream = { desk in
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: cg),
                                 labels: [DesktopLabel(text: "Search", x: 350, y: 180)])
        }
        var executed: [AgentAction] = []
        session.executeAgentAction = { action, _, _ in
            executed.append(action)
            return action.title
        }
        session.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(session.desktop?.liveFrameCount, 1)

        session.submitDesktopText("Click Search")
        for _ in 0..<30 where session.phase != .idle {
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertEqual(provider.calls, 0)
        XCTAssertEqual(executed, [.click(x: 350, y: 180, button: .left, clicks: 1)])
        XCTAssertEqual(session.lastActionOutcome?.tag, "Verified")
        session.end()
    }

    func testExcelBuilderSpreadsheetGoalWhatsAppDiagramAndBlindClickGuard() async throws {
        // 1. ExcelBuilder creates a valid ZIP/.xlsx containing styled XML and live Excel formulas
        let xlsx = ExcelBuilder.xlsxData(
            title: "Payroll & Budget",
            sheetName: "Q1/Payroll:2026",
            headers: ["Employee", "Hours", "Rate", "Total"],
            rows: [
                ["Alice", "40", "50", "=B3*C3"],
                ["Bob", "35", "60", "=B4*C4"],
                ["Total", "=SUM(B3:B4)", "", "=SUM(D3:D4)"]
            ]
        )
        // ZIP magic header PK\x03\x04 and End-of-Central-Directory PK\x05\x06
        XCTAssertEqual(Array(xlsx.prefix(4)), [0x50, 0x4B, 0x03, 0x04])
        XCTAssertTrue(xlsx.range(of: Data([0x50, 0x4B, 0x05, 0x06])) != nil)
        let xml = ExcelBuilder.sheetXML(
            title: "Payroll & Budget",
            headers: ["Employee", "Hours", "Rate", "Total"],
            rows: [["Alice", "40", "50", "=B3*C3"], ["Total", "=SUM(B3:B3)", "", "=SUM(D3:D3)"]]
        )
        XCTAssertTrue(xml.contains("Payroll &amp; Budget"))
        XCTAssertTrue(xml.contains("<f>B3*C3</f>"))
        XCTAssertTrue(xml.contains("<f>SUM(D3:D3)</f>"))
        XCTAssertTrue(xml.contains("<v>40</v>"))
        XCTAssertTrue(xml.contains("A1:D1"))

        // 2. AgentStep parses create_spreadsheet and aliases plus draw_diagram with source/target edges
        let sheetStep = try XCTUnwrap(AgentStep.parse(#"{"action":"create_spreadsheet","title":"Monthly Budget","sheet":"Budget","headers":["Item","Planned","Actual"],"rows":[["Rent",1500,1500],["Total","=SUM(B3:B3)","=SUM(C3:C3)"]]}"#))
        guard case .createSpreadsheet(let sTitle, let sName, let sHeaders, let sRows) = sheetStep.action else {
            return XCTFail("Expected createSpreadsheet")
        }
        XCTAssertEqual(sTitle, "Monthly Budget")
        XCTAssertEqual(sName, "Budget")
        XCTAssertEqual(sHeaders, ["Item", "Planned", "Actual"])
        XCTAssertEqual(sRows.count, 2)
        XCTAssertEqual(sRows[0], ["Rent", "1500", "1500"])
        XCTAssertEqual(sRows[1][1], "=SUM(B3:B3)")

        let whatsapp = try XCTUnwrap(AgentStep.parse(#"{"action":"draw_diagram","app":"draw.io","title":"WhatsApp Architecture","nodes":[{"id":"c","name":"Mobile Client","tier":0,"kind":"client"},{"id":"gw","name":"Chat Gateway","tier":1,"kind":"gateway"},{"id":"db","name":"Cassandra","tier":2,"kind":"database"}],"edges":[{"source":"c","target":"gw","text":"WS"},{"source":"gw","target":"db","label":"Write"}]}"#))
        guard case .drawDiagram(let dTitle, let dNodes, let dEdges, _) = whatsapp.action else {
            return XCTFail("Expected drawDiagram")
        }
        XCTAssertEqual(dTitle, "WhatsApp Architecture")
        XCTAssertEqual(dNodes.count, 3)
        XCTAssertEqual(dEdges.count, 2)

        // 3. Goal classification: Excel templates, WhatsApp architecture, and manual mouse opt-out
        XCTAssertTrue(AgentPromptBuilder.isSpreadsheetGoal("draw the excel template", frontApp: "Microsoft Excel"))
        XCTAssertTrue(AgentPromptBuilder.isSpreadsheetGoal("create a payroll template in Excel"))
        XCTAssertFalse(AgentPromptBuilder.isSpreadsheetGoal("double click on the workbook", frontApp: "Microsoft Excel"))
        XCTAssertTrue(AgentPromptBuilder.isDiagramGoal("draw architecture diagram for whatsapp application", frontApp: "draw.io"))
        XCTAssertTrue(AgentPromptBuilder.isDiagramGoal("I clicked it, now draw architecture diagram for whatsapp"))
        XCTAssertFalse(AgentPromptBuilder.isDiagramGoal("draw a box in draw.io using the mouse"))
        XCTAssertNil(AgentFastPath.parse("Open Excel and draw the payroll template"))

        // 4. Hardware virtual keycode mapper covers Excel/draw.io ASCII typing
        XCTAssertEqual(AgentExecutor.asciiKeyMapping(for: "A")?.shift, true)
        XCTAssertEqual(AgentExecutor.asciiKeyMapping(for: "a")?.shift, false)
        XCTAssertEqual(AgentExecutor.asciiKeyMapping(for: "=")?.shift, false)
        XCTAssertEqual(AgentExecutor.asciiKeyMapping(for: "(")?.shift, true)
        XCTAssertNil(AgentExecutor.asciiKeyMapping(for: "م"))

        // 5. Blind clicks returned during fastDiagramStep/fastSpreadsheetStep must be rejected and retried
        final class BlindClickThenDiagramProvider: NSObject, AneesVoiceProvider {
            var calls = 0
            func unavailableReason(_ model: String, mode: String) -> String? { nil }
            func generate(_ text: String, model: String, mode: String, prior: Data,
                          update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                calls += 1
                if calls == 1 {
                    update(#"{"action":"click","x":500,"y":300}"#)
                } else {
                    update(#"{"action":"draw_diagram","app":"draw.io","title":"WhatsApp","nodes":[{"id":"c","label":"Client","tier":0,"kind":"client"},{"id":"s","label":"Chat Server","tier":1,"kind":"service"}],"edges":[{"from":"c","to":"s","label":"WS"}]}"#)
                }
                done(Data([1]), nil)
            }
            func generateAgentText(_ text: String, model: String, mode: String,
                                   update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                generate(text, model: model, mode: mode, prior: Data(), update: update, done: done)
            }
            func cancelGeneration() {}
        }

        let image = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill(); return true
        }
        let cg = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let provider = BlindClickThenDiagramProvider()
        let session = VoiceSession(provider: provider, model: "qwen.iq3", mode: "Hybrid", close: {})
        session.muted = true
        session.startLiveStream = { desk in
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: cg))
        }
        var executed: [AgentAction] = []
        session.executeAgentAction = { action, _, _ in
            executed.append(action)
            return action.title
        }
        session.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        try await Task.sleep(for: .milliseconds(60))
        session.submitDesktopText("draw architecture diagram for whatsapp application")
        for _ in 0..<40 where session.phase != .idle {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(provider.calls, 2)
        XCTAssertEqual(executed.count, 1)
        if case .drawDiagram(let title, _, _, _) = executed[0] {
            XCTAssertEqual(title, "WhatsApp")
        } else {
            XCTFail("Expected drawDiagram after rejecting blind click, got \(executed[0])")
        }
        session.end()
    }
}
#endif
