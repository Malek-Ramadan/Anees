import CoreBluetooth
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
        #if os(macOS)
        // Muse is excluded from Mac Voice so live vision projection is always available.
        XCTAssertTrue(VoiceModel.choices.allSatisfy { $0.readsImages })
        session.select("muse.iq2")
        XCTAssertEqual(session.selection, "qwen.iq2")
        XCTAssertEqual(session.messages.count, 2)
        session.select("gemma.q4")
        XCTAssertEqual(session.selection, "gemma.q4")
        XCTAssertTrue(session.messages.isEmpty)
        #else
        session.select("muse.iq2")
        XCTAssertTrue(session.messages.isEmpty)
        XCTAssertEqual(session.selection, "muse.iq2")
        #endif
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
import AVFoundation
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
        let session = VoiceSession(provider: MockActionProvider(), model: "qwen.iq3", mode: "Hybrid", close: {})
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

    func testDoubleEscapeKillSwitchAndUserInputPriority() async throws {
        // 1. Pure DoubleEscapeDetector triggers within 500ms and ignores slower presses
        var detector = DoubleEscapeDetector(windowSeconds: 0.5)
        XCTAssertFalse(detector.recordEscape(at: 10.0))
        XCTAssertFalse(detector.recordEscape(at: 10.7)) // > 500ms
        XCTAssertTrue(detector.recordEscape(at: 11.1))  // 400ms after 10.7 -> trigger!
        XCTAssertFalse(detector.recordEscape(at: 11.2)) // reset after firing

        // 2. GlobalSafetyMonitor distinguishes synthetic vs manual mouse/keyboard input
        let monitor = GlobalSafetyMonitor.shared
        var killed = false
        var takeoverReason: String?
        monitor.start(onKillSwitch: { killed = true }, onUserTakeover: { takeoverReason = $0 })
        monitor.watchUserInput = true

        let now = ProcessInfo.processInfo.systemUptime
        monitor.markSyntheticMouse(at: CGPoint(x: 300, y: 300), graceSeconds: 0.5)
        // Movement near synthetic point during grace window must NOT trigger takeover
        monitor.handleMouseEvent(type: .mouseMoved, quartzLocation: CGPoint(x: 310, y: 305), timestamp: now + 0.05)
        XCTAssertNil(takeoverReason)

        // Manual mouse move far away from synthetic target immediately triggers takeover
        monitor.handleMouseEvent(type: .mouseMoved, quartzLocation: CGPoint(x: 700, y: 500), timestamp: now + 0.06)
        XCTAssertEqual(takeoverReason, "Manual mouse movement detected")

        // Double Esc triggers kill switch
        monitor.handleKeyDown(keyCode: 53, timestamp: now + 1.0, isLocal: false)
        XCTAssertFalse(killed)
        monitor.handleKeyDown(keyCode: 53, timestamp: now + 1.3, isLocal: false)
        XCTAssertTrue(killed)
        monitor.stop()

        // Escapes Anees posts itself (closing a menu in the way) never trigger the emergency stop,
        // but the person's own Esc×2 still does right after them.
        killed = false
        monitor.start(onKillSwitch: { killed = true }, onUserTakeover: { _ in })
        monitor.watchUserInput = true
        monitor.handleKeyDown(keyCode: 53, timestamp: now + 3.0, isLocal: false, synthetic: true)
        monitor.handleKeyDown(keyCode: 53, timestamp: now + 3.1, isLocal: false, synthetic: true)
        monitor.handleKeyDown(keyCode: 53, timestamp: now + 3.2, isLocal: false, synthetic: true)
        XCTAssertFalse(killed)
        monitor.markSyntheticKeyboard(graceSeconds: 0.25)
        let later = ProcessInfo.processInfo.systemUptime
        monitor.handleKeyDown(keyCode: 53, timestamp: later + 0.05, isLocal: false)
        monitor.handleKeyDown(keyCode: 53, timestamp: later + 0.1, isLocal: false)
        XCTAssertFalse(killed)
        monitor.handleKeyDown(keyCode: 53, timestamp: later + 1.0, isLocal: false)
        monitor.handleKeyDown(keyCode: 53, timestamp: later + 1.2, isLocal: false)
        XCTAssertTrue(killed)
        monitor.stop()
    }

    func testSafetyInterceptorOverridesAutoRunForHighImpactActions() async throws {
        // 1. Unit tests across all four risk categories
        let sendClick = try XCTUnwrap(AgentStep.parse(#"{"action":"click","x":800,"y":120,"thought":"Click Send"}"#))
        let sendVerdict = SafetyInterceptor.evaluate(
            step: sendClick,
            frontApp: "Mail",
            nearbyLabels: [DesktopLabel(text: "Send", x: 805, y: 122)]
        )
        if case .requireConfirmation(let cat, _) = sendVerdict {
            XCTAssertEqual(cat, .sendingCommunication)
        } else {
            XCTFail("Expected sendingCommunication confirmation")
        }

        let deleteHotkey = try XCTUnwrap(AgentStep.parse(#"{"action":"hotkey","keys":["command","backspace"]}"#))
        let deleteVerdict = SafetyInterceptor.evaluate(step: deleteHotkey, frontApp: "Finder", nearbyLabels: [])
        if case .requireConfirmation(let cat, _) = deleteVerdict {
            XCTAssertEqual(cat, .deletingData)
        } else {
            XCTFail("Expected deletingData confirmation")
        }

        let payClick = try XCTUnwrap(AgentStep.parse(#"{"action":"click","x":500,"y":600,"thought":"Proceed"}"#))
        let payVerdict = SafetyInterceptor.evaluate(
            step: payClick,
            frontApp: "Safari",
            nearbyLabels: [DesktopLabel(text: "Pay Now", x: 505, y: 598)]
        )
        if case .requireConfirmation(let cat, _) = payVerdict {
            XCTAssertEqual(cat, .financialPayment)
        } else {
            XCTFail("Expected financialPayment confirmation")
        }

        let sysType = try XCTUnwrap(AgentStep.parse(#"{"action":"type_text","text":"sudo rm -rf /tmp/test","submit":true}"#))
        let sysVerdict = SafetyInterceptor.evaluate(step: sysType, frontApp: "Notes", nearbyLabels: [])
        if case .requireConfirmation(let cat, _) = sysVerdict {
            XCTAssertEqual(cat, .systemModification)
        } else {
            XCTFail("Expected systemModification confirmation")
        }

        // Benign overlay or click is allowed
        let benign = try XCTUnwrap(AgentStep.parse(#"{"action":"draw_circle","x":400,"y":300,"radius":40,"label":"Menu"}"#))
        XCTAssertEqual(SafetyInterceptor.evaluate(step: benign, frontApp: "Safari", nearbyLabels: []), .allow)

        // 2. End-to-end: even with agentAutoRun=true, SafetyInterceptor forces review and blocks if declined
        final class DeleteStepProvider: NSObject, AneesVoiceProvider {
            func unavailableReason(_ model: String, mode: String) -> String? { nil }
            func generate(_ text: String, model: String, mode: String, prior: Data,
                          update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                update(#"{"action":"hotkey","keys":["command","backspace"],"thought":"Delete selected file"}"#)
                done(Data([1]), nil)
            }
            func generateLiveAgent(_ text: String, model: String, mode: String, stamp: String, ocr: String,
                                   update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                generate(text, model: model, mode: mode, prior: Data(), update: update, done: done)
            }
            func cancelGeneration() {}
        }

        let suiteName = "anees.test.safety.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let testSettings = CopilotSettings(defaults: defaults)
        testSettings.safetyInterceptorEnabled = true

        let image = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill(); return true
        }
        let cg = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let session = VoiceSession(provider: DeleteStepProvider(), model: "qwen.q4", mode: "Hybrid",
                                   settings: testSettings, close: {})
        session.muted = true
        session.startLiveStream = { desk in
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: cg))
        }
        var reviewAsked = false
        var executedCount = 0
        session.reviewAgentDecision = { _, reply in
            reviewAsked = true
            reply(false) // user cancels high-impact delete
        }
        session.executeAgentAction = { _, _, _ in
            executedCount += 1
            return "Executed"
        }
        session.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        try await Task.sleep(for: .milliseconds(60))
        session.submitDesktopText("Delete that file")
        for _ in 0..<40 where session.phase != .idle {
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertTrue(reviewAsked)
        XCTAssertEqual(executedCount, 0)
        XCTAssertEqual(session.lastSafetyVerdict?.requiresConfirmation, true)
        XCTAssertEqual(session.lastActionOutcome?.tag, "Cancelled")
        session.end()
    }

    func testCopilotToolSchemaOverlayPrimitivesSpeedProfilesAndCustomInstructions() throws {
        // 1. Canonical JSON tool schema serializes cleanly and exposes all required tools
        let schemaJSON = try XCTUnwrap(CopilotToolSchema.jsonString())
        for name in ["mouse_move", "click", "drag", "scroll", "type_text", "hotkey",
                     "draw_circle", "draw_box", "draw_arrow", "draw_spotlight", "show_text", "clear_overlay"] {
            XCTAssertTrue(schemaJSON.contains("\"name\" : \"\(name)\""), "Missing tool \(name)")
        }

        // 2. AgentStep parses all new computer-use aliases & overlay primitives
        XCTAssertEqual(AgentStep.parse(#"{"action":"mouse_move","x":250,"y":350}"#)?.action, .move(x: 250, y: 350))
        XCTAssertEqual(AgentStep.parse(#"{"action":"type_text","text":"hello","submit":true}"#)?.action, .type(text: "hello", submit: true))
        XCTAssertEqual(AgentStep.parse(#"{"action":"draw_circle","x":400,"y":300,"radius":48,"color":"cyan","label":"Target"}"#)?.action,
                       .drawCircle(x: 400, y: 300, radius: 48, colorHex: "#0891B2", label: "Target"))
        XCTAssertEqual(AgentStep.parse(##"{"action":"draw_box","x":100,"y":120,"width":220,"height":80,"color":"#FF00AA","label":"Panel"}"##)?.action,
                       .drawBox(x: 100, y: 120, width: 220, height: 80, colorHex: "#FF00AA", label: "Panel"))
        XCTAssertEqual(AgentStep.parse(#"{"action":"draw_arrow","from_x":200,"from_y":200,"to_x":450,"to_y":350,"label":"Click"}"#)?.action,
                       .drawArrow(fromX: 200, fromY: 200, toX: 450, toY: 350, colorHex: nil, label: "Click"))
        XCTAssertEqual(AgentStep.parse(#"{"action":"draw_spotlight","x":300,"y":250,"width":260,"height":120,"label":"Menu"}"#)?.action,
                       .drawSpotlight(x: 300, y: 250, width: 260, height: 120, label: "Menu"))
        XCTAssertEqual(AgentStep.parse(#"{"action":"show_text","text":"Use Cmd+K to search","x":500,"y":140,"background_color":"navy","text_color":"white"}"#)?.action,
                       .showText(text: "Use Cmd+K to search", x: 500, y: 140, backgroundHex: "#0F1E3D", textHex: "#FFFFFF"))
        XCTAssertEqual(AgentStep.parse(#"{"action":"clear_overlay"}"#)?.action, .clearOverlay)

        // 3. Voice overlay style commands update card colors cleanly
        let styled = try XCTUnwrap(OverlayStyleSettings.parseVoiceStyleCommand("Change overlay card to dark blue with gold text", current: .default))
        XCTAssertEqual(styled.cardBackgroundHex, "#102A5C")
        XCTAssertEqual(styled.cardTextHex, "#EAB308")
        if case .setOverlayStyle(let bg, let fg, _) = AgentFastPath.parse("Set overlay background to green with white text")?.action {
            XCTAssertEqual(bg, "#15803D")
            XCTAssertEqual(fg, "#FFFFFF")
        } else {
            XCTFail("Expected setOverlayStyle fast path")
        }

        // 4. Action Speed profiles scale trajectory granularity and timing monotonically
        let deliberate = AgentExecutor.mouseTrajectory(from: .zero, to: CGPoint(x: 500, y: 300), speed: .deliberate)
        let balanced = AgentExecutor.mouseTrajectory(from: .zero, to: CGPoint(x: 500, y: 300), speed: .balanced)
        let fast = AgentExecutor.mouseTrajectory(from: .zero, to: CGPoint(x: 500, y: 300), speed: .fast)
        XCTAssertGreaterThan(deliberate.count, balanced.count)
        XCTAssertGreaterThan(balanced.count, fast.count)
        XCTAssertGreaterThan(CopilotActionSpeed.deliberate.keyDelayMs, CopilotActionSpeed.balanced.keyDelayMs)
        XCTAssertGreaterThan(CopilotActionSpeed.balanced.keyDelayMs, CopilotActionSpeed.fast.keyDelayMs)

        // 5. Persistent custom instructions & preferred browser injection
        let suiteName = "anees.test.prefs.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let prefs = CopilotSettings(defaults: defaults)
        prefs.customInstructions = "Use Safari as my default browser. Keep answers brief."
        prefs.actionSpeed = .fast
        XCTAssertEqual(prefs.preferredBrowser, "safari")
        // Verify persistence across reload
        let reloaded = CopilotSettings(defaults: defaults)
        XCTAssertEqual(reloaded.actionSpeed, .fast)
        XCTAssertEqual(reloaded.preferredBrowser, "safari")
        if case .openURL(_, let browser) = AgentFastPath.parse("Open YouTube", preferredBrowser: reloaded.preferredBrowser)?.action {
            XCTAssertEqual(browser, "safari")
        } else {
            XCTFail("Expected preferred browser Safari in fast path")
        }
        let prompt = AgentPromptBuilder.prompt(goal: "Check calendar", frontApp: "Safari",
                                               customInstructions: reloaded.promptContextBlock,
                                               step: 1, maxSteps: 25, history: [])
        XCTAssertTrue(prompt.contains("Use Safari as my default browser"))
    }

    func testArabicEgyptianSearchFastPathAndAntiLoopDuplicateTabGuard() async throws {
        // 1. Egyptian & MSA Arabic search commands resolve deterministically in one step
        let amr = try XCTUnwrap(AgentFastPath.parse("افتح كروم وابحث عن اغاني لعمرو دياب"))
        if case .openURL(let url, let browser) = amr.action {
            XCTAssertEqual(browser, "chrome")
            XCTAssertEqual(url.host, "www.google.com")
            let decoded = url.absoluteString.removingPercentEncoding ?? ""
            XCTAssertTrue(decoded.contains("اغاني لعمرو دياب"), decoded)
        } else {
            XCTFail("Expected Google search openURL in Chrome, got \(amr.action)")
        }

        let ytEgyptian = try XCTUnwrap(AgentFastPath.parse("يا أنيس ممكن تفتح يوتيوب ودور على اغاني عمرو دياب"))
        if case .openURL(let url, _) = ytEgyptian.action {
            XCTAssertEqual(url.host, "www.youtube.com")
            let decoded = url.absoluteString.removingPercentEncoding ?? ""
            XCTAssertTrue(decoded.contains("اغاني عمرو دياب"), decoded)
        } else {
            XCTFail("Expected YouTube search openURL, got \(ytEgyptian.action)")
        }

        let safariSearch = try XCTUnwrap(AgentFastPath.parse("دور على طقس القاهرة في سفاري"))
        if case .openURL(let url, let browser) = safariSearch.action {
            XCTAssertEqual(browser, "safari")
            XCTAssertEqual(url.host, "www.google.com")
        } else {
            XCTFail("Expected Google search in Safari, got \(safariSearch.action)")
        }

        // 2. validateURL safely encodes UTF-8 Arabic queries and spaces instead of failing
        let arabicURL = try XCTUnwrap(AgentStep.validateURL("https://www.google.com/search?q=اغاني عمرو دياب"))
        XCTAssertEqual(arabicURL.host, "www.google.com")

        // 3. Anti-loop guard: even when an LLM keeps returning open_url tabs in a loop,
        // VoiceSession stops after opening the first search tab instead of spawning duplicates.
        final class LoopingSearchProvider: NSObject, AneesVoiceProvider {
            var calls = 0
            func unavailableReason(_ model: String, mode: String) -> String? { nil }
            func generate(_ text: String, model: String, mode: String, prior: Data,
                          update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                calls += 1
                let queries = ["اغاني+عمر+ديب", "عمر_ديب", "Omar+Deeb"]
                let q = queries[min(calls - 1, queries.count - 1)]
                update("{\"action\":\"open_url\",\"url\":\"https://www.google.com/search?q=\(q)\",\"app\":\"chrome\"}")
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
        let provider = LoopingSearchProvider()
        let session = VoiceSession(provider: provider, model: "qwen.q4", mode: "Hybrid", close: {})
        session.muted = true
        session.startLiveStream = { desk in
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: cg))
        }
        var executedURLs: [URL] = []
        session.executeAgentAction = { action, _, _ in
            if case .openURL(let url, _) = action { executedURLs.append(url) }
            return action.title
        }
        session.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        try await Task.sleep(for: .milliseconds(60))
        // Use a phrasing that bypasses fast-path so the LLM loop itself is exercised.
        session.submitDesktopText("Help me find Amr Diab songs on Google right now")
        for _ in 0..<40 where session.phase != .idle {
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertEqual(executedURLs.count, 1, "Should open only 1 search tab and stop immediately")
        XCTAssertEqual(provider.calls, 1)
        XCTAssertEqual(session.lastActionOutcome?.tag, "Verified")
        session.end()
    }

    func testVoiceTelemetryMetricsJSONLPersistenceAndEndToEndTurnCorrelation() async throws {
        // 1. Isolated JSONL file sink + p50/p95 stats + metadata sanitization
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("anees-telemetry-\(UUID().uuidString)", isDirectory: true)
        let logFile = tempDir.appendingPathComponent("voice-pipeline.jsonl")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let telemetry = VoiceTelemetry(logFileURL: logFile, fileLoggingEnabled: true)
        telemetry.activeTurnId = "t1234567"
        telemetry.activeStep = 2
        for ms in [10.0, 20.0, 30.0, 40.0, 100.0] {
            telemetry.record(stage: "evidence.ocr", durationMs: ms, meta: [
                "note": "line1\nline2",
                "labels": "14"
            ])
        }
        telemetry.flushFile()

        let stats = try XCTUnwrap(telemetry.stats(for: "evidence.ocr"))
        XCTAssertEqual(stats.count, 5)
        XCTAssertEqual(stats.p50Ms, 30.0)
        XCTAssertEqual(stats.maxMs, 100.0)
        XCTAssertEqual(stats.lastMs, 100.0)
        XCTAssertEqual(stats.avgMs, 40.0)

        let rawLines = try String(contentsOf: logFile, encoding: .utf8)
            .split(separator: "\n")
            .map(String.init)
        XCTAssertEqual(rawLines.count, 5)
        let decoded = try JSONDecoder().decode(VoiceMetricEvent.self, from: Data(rawLines[0].utf8))
        XCTAssertEqual(decoded.turnId, "t1234567")
        XCTAssertEqual(decoded.step, 2)
        XCTAssertEqual(decoded.stage, "evidence.ocr")
        XCTAssertEqual(decoded.meta["note"], "line1 line2")
        XCTAssertTrue(telemetry.diagnosticReport().contains("evidence.ocr"))

        // 2. End-to-end VoiceSession run emits correlated fast-path & turn.summary events
        XCTAssertNotEqual(VoiceTelemetry.shared.logFileURL, VoiceTelemetry.defaultLogFileURL)
        VoiceTelemetry.shared.clear()
        let image = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill(); return true
        }
        let cg = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let session = VoiceSession(provider: MockActionProvider(), model: "qwen.q4", mode: "Hybrid", close: {})
        session.muted = true
        session.startLiveStream = { desk in
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: cg))
        }
        session.executeAgentAction = { action, _, _ in action.title }
        session.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        try await Task.sleep(for: .milliseconds(50))

        session.submitDesktopText("افتح كروم وابحث عن اغاني لعمرو دياب")
        for _ in 0..<40 where session.phase != .idle {
            try await Task.sleep(for: .milliseconds(40))
        }

        let stages = Set(VoiceTelemetry.shared.recentEvents.map(\.stage))
        XCTAssertTrue(stages.contains("fast_path.parse"))
        XCTAssertTrue(stages.contains("route.dispatch"))
        XCTAssertTrue(stages.contains("safety.check"))
        XCTAssertTrue(stages.contains("turn.summary"))
        let summary = try XCTUnwrap(VoiceTelemetry.shared.recentEvents.last { $0.stage == "turn.summary" })
        XCTAssertEqual(summary.meta["route"], "fast_path")
        XCTAssertEqual(summary.meta["outcome"], "Verified")
        XCTAssertNotNil(summary.durationMs)

        // Command & per-step timeline must log the exact voice command, step action, and step duration
        let cmdLog = try XCTUnwrap(VoiceTelemetry.shared.commandHistory.last)
        XCTAssertEqual(cmdLog.command, "افتح كروم وابحث عن اغاني لعمرو دياب")
        XCTAssertEqual(cmdLog.steps.count, 1)
        XCTAssertGreaterThanOrEqual(cmdLog.steps[0].durationMs, 0)
        XCTAssertTrue(VoiceTelemetry.shared.diagnosticReport().contains("Commands & Step Breakdown:"))
        XCTAssertTrue(VoiceTelemetry.shared.diagnosticReport().contains("افتح كروم وابحث عن اغاني لعمرو دياب"))
        session.end()
    }

    func testOpenExcelFastPathAndSingleStepAppOpenCompletion() async throws {
        // 1. Clipped Whisper lead-ins ("to open excel", "I want to open Excel") & Arabic ("افتح اكسل") hit fast-path
        XCTAssertEqual(AgentFastPath.parse("to open excel", hasInstalledApp: { _ in true })?.action, .openApp(name: "excel"))
        XCTAssertEqual(AgentFastPath.parse("I want to open Microsoft Excel", hasInstalledApp: { _ in true })?.action, .openApp(name: "Microsoft Excel"))
        XCTAssertEqual(AgentFastPath.parse("افتح اكسل")?.action, .openApp(name: "Microsoft Excel"))
        XCTAssertTrue(AgentPromptBuilder.isSimpleOpenAppGoal("to open excel"))
        XCTAssertFalse(AgentPromptBuilder.isSimpleOpenAppGoal("open excel and create a budget template"))

        // 2. Even if a phrasing bypasses fast-path, once open_app succeeds on a simple open-app goal,
        // the agent stops after Step 1 instead of looping 16 steps clicking inside the app.
        final class OpenThenClickLoopProvider: NSObject, AneesVoiceProvider {
            var calls = 0
            func unavailableReason(_ model: String, mode: String) -> String? { nil }
            func generate(_ text: String, model: String, mode: String, prior: Data,
                          update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                calls += 1
                if calls == 1 {
                    update(#"{"action":"open_app","app":"Microsoft Excel","thought":"Opening Excel"}"#)
                } else {
                    update(#"{"action":"click","x":400,"y":300,"thought":"Clicking inside Excel"}"#)
                }
                done(Data([1]), nil)
            }
            func generateLiveAgent(_ text: String, model: String, mode: String, stamp: String, ocr: String,
                                   update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                generate(text, model: model, mode: mode, prior: Data(), update: update, done: done)
            }
            func cancelGeneration() {}
        }

        VoiceTelemetry.shared.clear()
        let image = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill(); return true
        }
        let cg = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let provider = OpenThenClickLoopProvider()
        let session = VoiceSession(provider: provider, model: "qwen.iq3", mode: "Hybrid", close: {})
        session.muted = true
        session.startLiveStream = { desk in
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: cg))
        }
        var executed: [AgentAction] = []
        session.executeAgentAction = { action, _, _ in
            executed.append(action)
            return "Opened Microsoft Excel."
        }
        session.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        try await Task.sleep(for: .milliseconds(50))
        // Phrasing that bypasses fast-path but is still a simple open-app goal
        session.submitDesktopText("My goal right now is open Excel")
        for _ in 0..<40 where session.phase != .idle {
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertEqual(executed, [.openApp(name: "Microsoft Excel")])
        XCTAssertEqual(provider.calls, 1)
        XCTAssertEqual(session.lastActionOutcome, .verified("Opened Microsoft Excel."))
        let logged = try XCTUnwrap(VoiceTelemetry.shared.commandHistory.last)
        XCTAssertEqual(logged.command, "My goal right now is open Excel")
        XCTAssertEqual(logged.steps.count, 1)
        XCTAssertEqual(logged.steps[0].action, "Open Microsoft Excel")
        session.end()
    }

    func testTolerantJSONParsingScrollDirectionFastPathsAndFillerFiltering() throws {
        // 1. Tolerant JSON shapes from Qwen4 IQ3 parse on step 1 instead of failing
        XCTAssertEqual(AgentStep.parse(#"{"name":"click","arguments":{"x":312,"y":185}}"#)?.action,
                       .click(x: 312, y: 185, button: .left, clicks: 1))
        XCTAssertEqual(AgentStep.parse(#"{"click":{"x":300,"y":350}}"#)?.action,
                       .click(x: 300, y: 350, button: .left, clicks: 1))
        XCTAssertEqual(AgentStep.parse(#"{"action":"click","coordinates":[420,280]}"#)?.action,
                       .click(x: 420, y: 280, button: .left, clicks: 1))
        XCTAssertEqual(AgentStep.parse(#"{"action":"click(300, 350)"}"#)?.action,
                       .click(x: 300, y: 350, button: .left, clicks: 1))
        XCTAssertEqual(AgentStep.parse(#"{"action":"scroll","direction":"down","amount":6}"#)?.action,
                       .scroll(x: 500, y: 500, dy: -6))
        XCTAssertEqual(AgentStep.parse(#"{"action":"scroll","direction":"up","amount":4}"#)?.action,
                       .scroll(x: 500, y: 500, dy: 4))
        XCTAssertEqual(AgentStep.parse(#"{"action":"scroll_down"}"#)?.action,
                       .scroll(x: 500, y: 500, dy: -6))

        // 2. Scroll & navigation fast-paths resolve in <1ms without invoking Qwen
        XCTAssertEqual(AgentFastPath.parse("scroll down again")?.action, .scroll(x: 500, y: 500, dy: -6))
        XCTAssertEqual(AgentFastPath.parse("Scroll down until the end of the page.")?.action,
                       .hotkey(modifiers: ["command"], key: "down"))
        XCTAssertEqual(AgentFastPath.parse("scroll to top")?.action,
                       .hotkey(modifiers: ["command"], key: "up"))
        XCTAssertEqual(AgentFastPath.parse("go back")?.action,
                       .hotkey(modifiers: ["command"], key: "["))
        XCTAssertEqual(AgentFastPath.parse("refresh page")?.action,
                       .hotkey(modifiers: ["command"], key: "r"))

        // 3. Pure conversational fillers are ignored instead of entering the vision LLM loop
        XCTAssertTrue(AgentPromptBuilder.isEmptyFiller("Okay, please."))
        XCTAssertTrue(AgentPromptBuilder.isEmptyFiller("thanks"))
        XCTAssertFalse(AgentPromptBuilder.isEmptyFiller("Open YouTube"))
    }

    func testMacVoiceQwenOnlyFallbackAndAccessibilityPipeline() throws {
        // 1. Passing a Muse ID when opening Mac Voice maps to the matching Qwen format.
        let session = VoiceSession(provider: MockActionProvider(), model: "muse.iq3", mode: "Hybrid", close: {})
        XCTAssertEqual(session.selection, "qwen.iq3")
        XCTAssertTrue(VoiceModel.choices.allSatisfy { $0.readsImages })
        session.end()

        // Gemma opens directly and receives larger frames within its 560-token limit.
        let gemma = VoiceSession(provider: MockActionProvider(), model: "gemma.q4", mode: "Core in RAM", close: {})
        XCTAssertEqual(gemma.selection, "gemma.q4")
        let canvas = try XCTUnwrap(CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        let area = gemma.model.imageArea.largest
        let large = try VoiceScreen.pixels(canvas, maxArea: area, limit: area)
        XCTAssertGreaterThan(large.width * large.height, Int(VoiceScreen.imageArea))
        XCTAssertLessThanOrEqual(large.width * large.height, 560 * 48 * 48)
        XCTAssertLessThanOrEqual(gemma.model.imageArea.step, 280 * 48 * 48)
        let standard = try VoiceScreen.pixels(canvas)
        XCTAssertLessThanOrEqual(standard.width * standard.height, Int(VoiceScreen.imageArea))
        gemma.end()

        // 2. Coordinate normalization handles display origin, clipping, and rejects full-screen containers.
        let display = CGRect(x: 100, y: 50, width: 1000, height: 500)
        let norm = try XCTUnwrap(DesktopAccessibility.normalizeRect(CGRect(x: 350, y: 150, width: 100, height: 50), in: display))
        XCTAssertEqual(norm.x, 300) // midX=400 -> (400-100)/1000 = 0.300
        XCTAssertEqual(norm.y, 250) // midY=175 -> (175-50)/500 = 0.250
        XCTAssertNil(DesktopAccessibility.normalizeRect(CGRect(x: 100, y: 50, width: 990, height: 490), in: display))
        XCTAssertNil(DesktopAccessibility.normalizeRect(CGRect(x: 2000, y: 2000, width: 80, height: 30), in: display))

        // 3. Deduplication prefers interactive roles ("link") over plain "text" at the same spot and sorts top-to-bottom.
        let deduped = DesktopAccessibility.deduplicateAndSort([
            DesktopLabel(text: "Second Video", x: 420, y: 440, role: "link"),
            DesktopLabel(text: "First Video", x: 420, y: 260, role: "text"),
            DesktopLabel(text: "First Video", x: 422, y: 262, role: "link"),
            DesktopLabel(text: "Search", x: 480, y: 82, role: "search")
        ])
        XCTAssertEqual(deduped.count, 3)
        XCTAssertEqual(deduped[0].text, "Search")
        XCTAssertEqual(deduped[0].role, "search")
        XCTAssertEqual(deduped[1].text, "First Video")
        XCTAssertEqual(deduped[1].role, "link")
        XCTAssertEqual(deduped[2].text, "Second Video")

        // 4. Compact formatting includes semantic roles without bracket mimicry and falls back when empty.
        let compact = DesktopAccessibility.formatCompact(deduped)
        XCTAssertTrue(compact.contains("search x=480 y=82: Search"))
        XCTAssertTrue(compact.contains("link x=422 y=262: First Video"))
        XCTAssertTrue(compact.contains("link x=420 y=440: Second Video"))
        XCTAssertEqual(DesktopAccessibility.formatCompact([]), "UI: (use vision frame)")

        // 5. Single-element array coordinates from Qwen4 IQ3 parse cleanly and single-click goals finish in 1 step.
        XCTAssertEqual(AgentStep.parse(#"{"action": "click", "x": [293], "y": [300]}"#)?.action,
                       .click(x: 293, y: 300, button: .left, clicks: 1))
        XCTAssertTrue(AgentPromptBuilder.isSingleClickGoal("Click on the second video."))
        XCTAssertTrue(AgentPromptBuilder.isSingleClickGoal("Open the second search result."))
        XCTAssertFalse(AgentPromptBuilder.isSingleClickGoal("Open YouTube and play the second video"))

        // 6. Native window control, Finder folder, and navigation fast-paths handle phrasing from live logs.
        XCTAssertEqual(AgentFastPath.parse("Minimize GitHub Desktop.")?.action,
                       .windowAction(operation: "minimize", app: "GitHub Desktop"))
        XCTAssertEqual(AgentFastPath.parse("You have maximized the window, however I have asked you to minimize it. So please minimize it.")?.action,
                       .windowAction(operation: "minimize", app: nil))
        XCTAssertEqual(AgentFastPath.parse("Maximize Chrome")?.action,
                       .windowAction(operation: "maximize", app: "Chrome"))
        XCTAssertEqual(AgentFastPath.parse("Open the desktop")?.action,
                       .openFolder(name: "Desktop"))
        XCTAssertEqual(AgentFastPath.parse("Now I want you to open finder and then navigate to desktop folder.")?.action,
                       .openFolder(name: "Desktop"))
        XCTAssertEqual(AgentFastPath.parse("Go back again.")?.action,
                       .hotkey(modifiers: ["command"], key: "["))
        XCTAssertEqual(AgentStep.parse(#"{"action":"minimize","app":"Safari"}"#)?.action,
                       .windowAction(operation: "minimize", app: "Safari"))
        XCTAssertEqual(AgentStep.parse(#"{"action":"open_folder","folder":"Downloads"}"#)?.action,
                       .openFolder(name: "Downloads"))
        let minStep = AgentStep(thought: "Minimize GitHub Desktop", action: .windowAction(operation: "minimize", app: "GitHub Desktop"))
        XCTAssertFalse(SafetyInterceptor.evaluate(step: minStep, frontApp: "GitHub Desktop", nearbyLabels: []).requiresConfirmation)

        // 7. Short misheard words like "Open auto" never falsely launch Automator, and copy/paste prompts include hotkey sequence.
        XCTAssertNil(AgentFastPath.parse("Open auto"))
        let copyPrompt = AgentPromptBuilder.prompt(goal: "Copy the email from From field and paste it into To field",
                                                   frontApp: "Microsoft Outlook", step: 1, maxSteps: 10, history: [])
        XCTAssertTrue(copyPrompt.contains(#"["command","c"]"#))
        XCTAssertTrue(copyPrompt.contains(#"["command","v"]"#))
        XCTAssertTrue(copyPrompt.contains(#""copy_paste""#))
    }

    func testCopyPasteIntentAccessibilityResolutionAndLoopRecovery() async throws {
        // 1. Spoken phrasings (including Whisper homophones from live logs) parse cleanly.
        let i1 = try XCTUnwrap(CopyPasteIntent.parse("Okay, now please copy the mail exists in from text box and paste it in two."))
        XCTAssertEqual(i1, CopyPasteIntent(sourceField: "from", targetField: "to", wantsEmail: true))

        let i2 = try XCTUnwrap(CopyPasteIntent.parse("Copy the mail exists in from textbooks and paste it into textbooks."))
        XCTAssertEqual(i2, CopyPasteIntent(sourceField: "from", targetField: "to", wantsEmail: true))

        let i3 = try XCTUnwrap(CopyPasteIntent.parse("Copy the mail existed in from"))
        XCTAssertEqual(i3, CopyPasteIntent(sourceField: "from", targetField: nil, wantsEmail: true))

        let i4 = try XCTUnwrap(CopyPasteIntent.parse("Paste it into To text box"))
        XCTAssertEqual(i4, CopyPasteIntent(sourceField: nil, targetField: "to", wantsEmail: false))

        let i5 = try XCTUnwrap(CopyPasteIntent.parse("Copy the text in Subject field and paste it into Body field"))
        XCTAssertEqual(i5, CopyPasteIntent(sourceField: "subject", targetField: "body", wantsEmail: false))

        let i6 = try XCTUnwrap(CopyPasteIntent.parse("انسخ الايميل من حقل من والصقه في حقل إلى"))
        XCTAssertEqual(i6, CopyPasteIntent(sourceField: "from", targetField: "to", wantsEmail: true))

        // Plain shortcuts and cross-app selection transfer must NOT be hijacked.
        XCTAssertNil(CopyPasteIntent.parse("copy"))
        XCTAssertNil(CopyPasteIntent.parse("paste it"))
        XCTAssertNil(CopyPasteIntent.parse("Copy selection to Notes"))

        // 2. Row-label association pairs Outlook-style "From" popup + empty "To" text box,
        // and goal-aware formatCompact surfaces them even behind 25 toolbar buttons.
        var outlookLabels: [DesktopLabel] = (0..<25).map { idx in
            DesktopLabel(text: "Toolbar \(idx)", x: 40 + (idx % 12) * 70, y: 60 + (idx / 12) * 30, role: "button")
        }
        outlookLabels += [
            DesktopLabel(text: "From", x: 240, y: 191, role: "text"),
            DesktopLabel(text: "Ramadan <ramadan@example.com>", x: 360, y: 191, role: "menu"),
            DesktopLabel(text: "To", x: 240, y: 236, role: "button"),
            DesktopLabel(text: "", x: 410, y: 236, role: "field", isEditable: true),
            DesktopLabel(text: "Subject", x: 410, y: 280, role: "field", isFocused: true, isEditable: true)
        ]
        let associated = DesktopAccessibility.deduplicateAndSort(DesktopAccessibility.associateRowLabels(outlookLabels))
        let compact = DesktopAccessibility.formatCompact(associated, goal: "Okay, now please copy the mail exists in from text box and paste it in two.")
        XCTAssertTrue(compact.contains("From = Ramadan <ramadan@example.com>"), "Goal-aware UI must surface From field")
        XCTAssertTrue(compact.contains("field x=410 y=236: To"), "Goal-aware UI must surface empty To field paired with To label")
        XCTAssertTrue(compact.contains("field* x=410 y=280: Subject"), "Focused element must carry * marker")

        // 3. DesktopCopyPasteResolver produces a direct .copyPaste step targeting the editable To field (not the To button).
        let resolved = try XCTUnwrap(DesktopCopyPasteResolver.resolve(i1, labels: associated))
        XCTAssertEqual(resolved.action, .copyPaste(
            fromX: 360, fromY: 191, toX: 410, toY: 236,
            sourceLabel: "From", targetLabel: "To",
            sourceText: "ramadan@example.com"
        ))

        // 4. Model JSON parser accepts copy_paste directly.
        XCTAssertEqual(
            AgentStep.parse(#"{"action":"copy_paste","from_x":360,"from_y":191,"to_x":410,"to_y":236}"#)?.action,
            .copyPaste(fromX: 360, fromY: 191, toX: 410, toY: 236, sourceLabel: nil, targetLabel: nil, sourceText: nil)
        )

        // 5. End-to-end VoiceSession routes spoken copy/paste directly through ax_copy_paste without calling Qwen.
        VoiceTelemetry.shared.clear()
        let image = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill(); return true
        }
        let cg = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let noLLMProvider = MockActionProvider()
        let session = VoiceSession(provider: noLLMProvider, model: "qwen.iq3", mode: "Hybrid", close: {})
        session.muted = true
        session.startLiveStream = { desk in
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: cg), labels: associated)
        }
        var executedActions: [AgentAction] = []
        session.executeAgentAction = { action, _, _ in
            executedActions.append(action)
            return "Copied from From and pasted into To."
        }
        session.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        try await Task.sleep(for: .milliseconds(50))

        session.submitDesktopText("Okay, now please copy the mail exists in from text box and paste it in two.")
        for _ in 0..<40 where session.phase != .idle {
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertEqual(executedActions, [.copyPaste(
            fromX: 360, fromY: 191, toX: 410, toY: 236,
            sourceLabel: "From", targetLabel: "To",
            sourceText: "ramadan@example.com"
        )])
        XCTAssertEqual(session.lastActionOutcome, .verified("Copied from From and pasted into To."))
        let summary = try XCTUnwrap(VoiceTelemetry.shared.recentEvents.last { $0.stage == "turn.summary" })
        XCTAssertEqual(summary.meta["route"], "ax_copy_paste")
        session.end()

        // 6. Repeated-click loop guard gives one recovery nudge and reports Sent (unverified) if the model still loops.
        final class StuckClickProvider: NSObject, AneesVoiceProvider {
            var calls = 0
            func unavailableReason(_ model: String, mode: String) -> String? { nil }
            func generate(_ text: String, model: String, mode: String, prior: Data,
                          update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                calls += 1
                update(#"{"action":"click","x":300,"y":191}"#)
                done(Data([1]), nil)
            }
            func generateLiveAgent(_ text: String, model: String, mode: String, stamp: String, ocr: String,
                                   update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                generate(text, model: model, mode: mode, prior: Data(), update: update, done: done)
            }
            func cancelGeneration() {}
        }

        let stuckProvider = StuckClickProvider()
        let loopSession = VoiceSession(provider: stuckProvider, model: "qwen.iq3", mode: "Hybrid", close: {})
        loopSession.muted = true
        loopSession.startLiveStream = { desk in
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: cg))
        }
        var loopClicks = 0
        loopSession.executeAgentAction = { action, _, _ in
            if case .click = action { loopClicks += 1 }
            return action.title
        }
        loopSession.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        try await Task.sleep(for: .milliseconds(50))
        loopSession.submitDesktopText("Inspect the compose area and update both fields")
        for _ in 0..<50 where loopSession.phase != .idle {
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertEqual(loopClicks, 1, "Repeated clicks should not execute twice")
        XCTAssertEqual(stuckProvider.calls, 3, "Step 1 executes, Step 2 gets a recovery nudge, Step 3 stops the loop")
        XCTAssertEqual(loopSession.lastActionOutcome?.tag, "Sent (unverified)")
        loopSession.end()
    }

    func testSpeechTranscriptRepetitionSanitizer() throws {
        // Exact Whisper repetition loop observed in live telemetry logs collapses to "Open Outlook" and hits fast-path.
        let repeatedLog = Array(repeating: "Open Outlook", count: 14).joined(separator: ", ") + ", Open"
        let cleaned = VoiceAudio.sanitizeTranscript(repeatedLog)
        XCTAssertEqual(cleaned, "Open Outlook")
        XCTAssertEqual(AgentFastPath.parse(cleaned, hasInstalledApp: { _ in true })?.action, .openApp(name: "Outlook"))

        // Period-separated, space-separated, and Arabic repetition loops collapse cleanly.
        XCTAssertEqual(VoiceAudio.sanitizeTranscript("Click New Mail. Click New Mail. Click New Mail. Click"), "Click New Mail")
        XCTAssertEqual(VoiceAudio.sanitizeTranscript("Open Outlook Open Outlook Open Outlook Open"), "Open Outlook")
        XCTAssertEqual(VoiceAudio.sanitizeTranscript("افتح أوتلوك، افتح أوتلوك، افتح أوتلوك، افتح"), "افتح أوتلوك")

        // Legitimate speech (including two-copy phrases and field-to-field copy/paste) is preserved verbatim.
        let normalCopy = "Okay, now please copy the mail exists in from text box and paste it in two."
        XCTAssertEqual(VoiceAudio.sanitizeTranscript(normalCopy), normalCopy)
        XCTAssertEqual(VoiceAudio.sanitizeTranscript("Copy from From field to To field"), "Copy from From field to To field")
        XCTAssertEqual(VoiceAudio.sanitizeTranscript("Scroll down, scroll down"), "Scroll down, scroll down")
    }

    func testMultiStepBatchPlansParserFixesAXResolversAndHallucinationGuard() async throws {
        // 1. Parser fixes for real Qwen failure cases (x0/y0/x1/y1 drag, key aliases, key+modifier auto-upgrade, targeted hints)
        XCTAssertEqual(
            AgentStep.parse(#"{"action":"drag","x0":28,"y0":116,"x1":322,"y1":238}"#)?.action,
            .drag(fromX: 28, fromY: 116, toX: 322, toY: 238)
        )
        XCTAssertEqual(
            AgentStep.parse(#"{"action":"key","key":"command+a"}"#)?.action,
            .hotkey(modifiers: ["command"], key: "a")
        )
        XCTAssertEqual(
            AgentStep.parse(#"{"action":"key","key":"del"}"#)?.action,
            .key(name: "backspace")
        )
        XCTAssertNil(AgentStep.parse(#"{"action":"key","key":"command"}"#))
        XCTAssertEqual(AgentStep.parse(#"{"action":"hotkey","keys":["escape"]}"#)?.action, .key(name: "escape"))
        XCTAssertEqual(AgentStep.parse(#"{"action":"key","keys":["escape"]}"#)?.action, .key(name: "escape"))
        XCTAssertEqual(AgentStep.parse(#"{"action":"key","keys":["command","a"]}"#)?.action,
                       AgentStep.parse(#"{"action":"hotkey","keys":["command","a"]}"#)?.action)
        XCTAssertNil(AgentStep.parse(#"{"action":"hotkey","keys":["command"]}"#))
        XCTAssertNil(AgentStep.parse(#"{"action":"key","keys":["command","q"]}"#))
        XCTAssertTrue(AgentStep.parseFailureHint(#"{"action":"key","key":"command"}"#).contains("hotkey"))

        // 2. Duplicate Whisper sentence collapse ("Open Excel. Open Excel.") hits fast-path
        XCTAssertEqual(AgentFastPath.deduplicateRepeatedSentence("Open Excel. Open Excel."), "Open Excel")
        XCTAssertEqual(AgentFastPath.parse("Open Excel. Open Excel.", hasInstalledApp: { _ in true })?.action, .openApp(name: "Excel"))
        XCTAssertEqual(AgentFastPath.deduplicateRepeatedSentence("Scroll down. Scroll down."), "Scroll down. Scroll down.")

        // 3. Explicit dimensioned table honors exact column & row counts immediately; domain templates inject exact counts into prompt
        if case .createSpreadsheet(_, _, let headers, let rows) = try XCTUnwrap(AgentFastPath.parse("Draw a table of 7 columns and 4 rows.")).action {
            XCTAssertEqual(headers.count, 7)
            XCTAssertEqual(rows.count, 4)
        } else {
            XCTFail("Expected exact 7x4 createSpreadsheet fast-path")
        }
        let budgetPrompt = AgentPromptBuilder.prompt(goal: "Create a monthly budget template with 5 columns and 4 rows",
                                                     frontApp: "Microsoft Excel", step: 1, maxSteps: 10, history: [])
        XCTAssertTrue(budgetPrompt.contains("EXACTLY 5 headers and EXACTLY 4 rows"))

        // 4. AX double-click ("Double Click and Blank Workbook.") and AX field-write ("Okay, now write on the subject, Hello World.")
        let excelLabels = [
            DesktopLabel(text: "Blank Workbook", x: 138, y: 240, role: "button"),
            DesktopLabel(text: "Welcome to Excel", x: 340, y: 240, role: "button")
        ]
        let dblIntent = try XCTUnwrap(AgentClickIntent.parse("Double Click and Blank Workbook."))
        XCTAssertEqual(dblIntent.resolve(in: excelLabels)?.action, .click(x: 138, y: 240, button: .left, clicks: 2))

        let mailLabels = [
            DesktopLabel(text: "Subject", x: 240, y: 263, role: "text"),
            DesktopLabel(text: "", x: 758, y: 263, role: "field", isEditable: true)
        ]
        let writeIntent = try XCTUnwrap(WriteInFieldIntent.parse("Okay, now write on the subject, Hello World."))
        XCTAssertEqual(writeIntent, WriteInFieldIntent(fieldName: "subject", text: "Hello World", submit: false))
        let writePlan = try XCTUnwrap(writeIntent.resolvePlan(in: mailLabels))
        XCTAssertEqual(writePlan.map(\.action), [
            .click(x: 758, y: 263, button: .left, clicks: 1),
            .type(text: "Hello World", submit: false)
        ])

        // 5. DocumentClearPlan handles "Okay, now remove the table again." in Excel cleanly
        let clearExcel = try XCTUnwrap(DocumentClearPlan.parse("Okay, now remove the table again.", frontApp: "Microsoft Excel"))
        XCTAssertEqual(clearExcel.map(\.action), [.clearSpreadsheet])

        // 6. Speech hallucination guard & context isolation
        XCTAssertTrue(AgentPromptBuilder.isLikelySpeechHallucination(
            "If the woman has refused to give a woman, she attacks and ask her if she is there to make her smile."
        ))
        XCTAssertTrue(AgentPromptBuilder.isLikelySpeechHallucination("Thank you for watching!"))
        XCTAssertFalse(AgentPromptBuilder.isLikelySpeechHallucination(
            "Can you help me write a short email to the team about tomorrow's release?"
        ))
        let isolatedPrompt = AgentPromptBuilder.prompt(goal: "Open Safari", frontApp: "Finder",
                                                       recentContext: ["Write subject -> Hello World"],
                                                       step: 1, maxSteps: 10, history: [])
        XCTAssertFalse(isolatedPrompt.contains("Hello World"))
        let followUpPrompt = AgentPromptBuilder.prompt(goal: "Okay, now remove that again", frontApp: "Microsoft Excel",
                                                       recentContext: ["Create table -> Done"],
                                                       step: 1, maxSteps: 10, history: [])
        XCTAssertTrue(followUpPrompt.contains("Create table -> Done"))

        // 7. Batched multi-step JSON plan (`{"steps":[...]}`) executes all steps in ONE LLM call
        let batchJSON = #"{"steps":[{"action":"click","x":758,"y":263},{"action":"type_text","text":"Hello World","submit":false},{"action":"done","summary":"Wrote Hello World."}]}"#
        let parsedBatch = AgentStep.parsePlan(batchJSON)
        XCTAssertEqual(parsedBatch.count, 3)

        final class BatchedPlanProvider: NSObject, AneesVoiceProvider {
            var calls = 0
            let reply: String
            init(reply: String) { self.reply = reply }
            func unavailableReason(_ model: String, mode: String) -> String? { nil }
            func generate(_ text: String, model: String, mode: String, prior: Data,
                          update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                calls += 1
                update(reply)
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
        let provider = BatchedPlanProvider(reply: batchJSON)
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
        try await Task.sleep(for: .milliseconds(50))

        // Phrasing that bypasses AX field-write so the LLM batched plan loop is exercised directly.
        session.submitDesktopText("Update the greeting area with a friendly test message")
        for _ in 0..<50 where session.phase != .idle {
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertEqual(provider.calls, 1, "Batched 3-step plan must execute in a single model turn")
        XCTAssertEqual(executed, [
            .click(x: 758, y: 263, button: .left, clicks: 1),
            .type(text: "Hello World", submit: false)
        ])
        XCTAssertEqual(session.lastActionOutcome, .verified("Wrote Hello World."))
        session.end()
    }

    func testYouTubeOpenVideoAXOCRFallbackAndPrematureScrollDoneGuard() async throws {
        // 1. AgentClickIntent parses "Open <video title>" / "Play <video title>" and handles YouTube AX cards
        let ytIntent = try XCTUnwrap(AgentClickIntent.parse("Open Apple will never make a Mac like this again."))
        XCTAssertEqual(ytIntent.label, "Apple will never make a Mac like this again")
        XCTAssertEqual(AgentClickIntent.parse("Open the video Apple will never make a Mac like this again")?.label,
                       "Apple will never make a Mac like this again")
        XCTAssertEqual(AgentClickIntent.parse("Play Apple will never make a Mac like this again")?.label,
                       "Apple will never make a Mac like this again")
        XCTAssertEqual(AgentClickIntent.parse("Open Mac and iPad Comparison")?.label, "Mac and iPad Comparison")
        // Generic targets and multi-step commands must NOT be hijacked by open-item click matching
        XCTAssertNil(AgentClickIntent.parse("Open the video"))
        XCTAssertNil(AgentClickIntent.parse("Try to run the video"))
        XCTAssertNil(AgentClickIntent.parse("Open the second video"))
        XCTAssertNil(AgentClickIntent.parse("Click Search and type hello"))
        XCTAssertNil(AgentClickIntent.parse("Open draw.io and draw the pyramids"))

        // YouTube video card often exposes duplicate heading + link + thumbnail link near the same coordinates.
        let ytLabels = [
            DesktopLabel(text: "Home", x: 70, y: 180, role: "link"),
            DesktopLabel(text: "Apple", x: 260, y: 120, role: "button"),
            DesktopLabel(text: "Apple Will Never Make a Mac Like This Again", x: 420, y: 520, role: "heading"),
            DesktopLabel(text: "Apple Will Never Make a Mac Like This Again by Luke Miani 14 minutes, 22 seconds 520,123 views",
                         x: 420, y: 518, role: "link"),
            DesktopLabel(text: "Apple Will Never Make a Mac Like This Again", x: 420, y: 420, role: "link")
        ]
        let resolvedYT = try XCTUnwrap(ytIntent.resolve(in: ytLabels))
        XCTAssertEqual(resolvedYT.action, .click(x: 420, y: 420, button: .left, clicks: 1))

        // Tolerates minor Whisper slip on a long title ("that" vs "this")
        let slipIntent = try XCTUnwrap(AgentClickIntent.parse("Open Apple will never make a Mac like that again."))
        XCTAssertNotNil(slipIntent.resolve(in: ytLabels))

        // Proportional keyword scoring ranks the full video title ahead of a single-word "Apple" chip
        let compact = DesktopAccessibility.formatCompact(ytLabels, goal: "Open Apple will never make a Mac like this again.", maxItems: 2)
        XCTAssertTrue(compact.contains("Apple Will Never Make a Mac Like This Again"))

        // 2. Multi-line OCR merging combines wrapped 2-line YouTube titles into one clickable label
        let wrappedOCR = DesktopOCR.mergeAdjacentLines([
            DesktopLabel(text: "Apple will never make a Mac", x: 430, y: 490,
                         rect: CGRect(x: 0.34, y: 0.48, width: 0.18, height: 0.022), role: "text"),
            DesktopLabel(text: "like this again", x: 395, y: 516,
                         rect: CGRect(x: 0.34, y: 0.506, width: 0.11, height: 0.022), role: "text"),
            DesktopLabel(text: "Unrelated Video", x: 720, y: 490,
                         rect: CGRect(x: 0.64, y: 0.48, width: 0.16, height: 0.022), role: "text")
        ])
        let resolvedOCR = try XCTUnwrap(ytIntent.resolve(in: wrappedOCR))
        if case .click(let x, let y, .left, 1) = resolvedOCR.action {
            XCTAssertTrue((380...480).contains(x))
            XCTAssertTrue((490...520).contains(y))
        } else {
            XCTFail("Expected click on merged wrapped OCR title, got \(resolvedOCR.action)")
        }

        // 3. AgentPlanGuard strips premature `done` bundled after `scroll` on non-scroll goals
        let badScrollDone = AgentStep.parsePlan(#"{"steps":[{"action":"scroll","direction":"down"},{"action":"done","summary":"scroll down"}]}"#)
        XCTAssertEqual(badScrollDone.count, 2)
        let sanitized = AgentPlanGuard.sanitizePlan(badScrollDone, goal: "Open Apple will never make a Mac like this again.")
        XCTAssertEqual(sanitized.count, 1)
        XCTAssertEqual(sanitized[0].action, .scroll(x: 500, y: 500, dy: -6))
        // Still allows scroll+done when the user genuinely only asked to scroll
        XCTAssertEqual(AgentPlanGuard.sanitizePlan(badScrollDone, goal: "Scroll down a bit more").count, 2)
        // Still allows click+type+done batched sequences
        let validBatch = AgentStep.parsePlan(#"{"steps":[{"action":"click","x":400,"y":260},{"action":"type_text","text":"Hi","submit":false},{"action":"done","summary":"Done"}]}"#)
        XCTAssertEqual(AgentPlanGuard.sanitizePlan(validBatch, goal: "Type Hi in the field").count, 3)

        // 4. End-to-end: when AX misses the YouTube title, on-demand OCR fallback clicks it with 0 LLM calls
        final class NeverCalledForOCRProvider: NSObject, AneesVoiceProvider {
            var calls = 0
            func unavailableReason(_ model: String, mode: String) -> String? { nil }
            func generate(_ text: String, model: String, mode: String, prior: Data,
                          update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                calls += 1
                done(nil, "Should not invoke LLM when OCR fallback resolves visible video title")
            }
            func cancelGeneration() {}
        }

        let image = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill(); return true
        }
        let cg = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        VoiceTelemetry.shared.clear()
        let ocrProvider = NeverCalledForOCRProvider()
        let ocrSession = VoiceSession(provider: ocrProvider, model: "qwen.iq3", mode: "Hybrid", close: {})
        ocrSession.muted = true
        ocrSession.startLiveStream = { desk in
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: cg),
                                 labels: [DesktopLabel(text: "Reload", x: 80, y: 50, role: "button")])
            desk.ocrFallbackOverride = { _ in wrappedOCR }
        }
        var ocrExecuted: [AgentAction] = []
        ocrSession.executeAgentAction = { action, _, _ in
            ocrExecuted.append(action)
            return action.title
        }
        ocrSession.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        try await Task.sleep(for: .milliseconds(50))
        ocrSession.submitDesktopText("Open Apple will never make a Mac like this again.")
        for _ in 0..<40 where ocrSession.phase != .idle {
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertEqual(ocrProvider.calls, 0)
        XCTAssertEqual(ocrExecuted.count, 1)
        XCTAssertEqual(ocrSession.lastActionOutcome?.tag, "Verified")
        let ocrSummary = try XCTUnwrap(VoiceTelemetry.shared.recentEvents.last { $0.stage == "turn.summary" })
        XCTAssertEqual(ocrSummary.meta["route"], "ocr_click")
        ocrSession.end()

        // 5. End-to-end replay of the exact log bug:
        // Video is initially off-screen, model returns `{"steps":[{"action":"scroll","direction":"down"},{"action":"done","summary":"scroll down"}]}`,
        // guard strips the fake queued `done`, Step 1 scrolls, video appears on the post-scroll frame,
        // and Step 2 clicks the video directly without calling Qwen a second time!
        final class ScrollDoneBugProvider: NSObject, AneesVoiceProvider {
            var calls = 0
            func unavailableReason(_ model: String, mode: String) -> String? { nil }
            func generate(_ text: String, model: String, mode: String, prior: Data,
                          update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                calls += 1
                update(#"{"steps":[{"action":"scroll","direction":"down"},{"action":"done","summary":"scroll down"}]}"#)
                done(Data([1]), nil)
            }
            func generateLiveAgent(_ text: String, model: String, mode: String, stamp: String, ocr: String,
                                   update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                generate(text, model: model, mode: mode, prior: Data(), update: update, done: done)
            }
            func cancelGeneration() {}
        }

        let scrollProvider = ScrollDoneBugProvider()
        let scrollSession = VoiceSession(provider: scrollProvider, model: "qwen.iq3", mode: "Hybrid", close: {})
        scrollSession.muted = true
        scrollSession.startLiveStream = { desk in
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: cg),
                                 labels: [DesktopLabel(text: "Home", x: 70, y: 180, role: "link")])
            desk.ocrFallbackOverride = { _ in [] }
        }
        var scrollExecuted: [AgentAction] = []
        scrollSession.executeAgentAction = { action, _, _ in
            scrollExecuted.append(action)
            if case .scroll = action {
                // Video scrolls into view after Step 1!
                scrollSession.desktop?.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: cg),
                                                       labels: ytLabels)
            }
            return action.title
        }
        scrollSession.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        try await Task.sleep(for: .milliseconds(50))
        scrollSession.submitDesktopText("Open Apple will never make a Mac like this again.")
        for _ in 0..<60 where scrollSession.phase != .idle {
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertEqual(scrollProvider.calls, 1, "Post-scroll AX resolution should click without a 2nd LLM turn")
        XCTAssertEqual(scrollExecuted, [
            .scroll(x: 500, y: 500, dy: -6),
            .click(x: 420, y: 420, button: .left, clicks: 1)
        ])
        XCTAssertEqual(scrollSession.lastActionOutcome?.tag, "Verified")
        scrollSession.end()

        // 6. End-to-end: if model insists on `done` without ever performing any substantive action,
        // outcome MUST be Sent (unverified), NEVER Verified.
        final class AlwaysDoneProvider: NSObject, AneesVoiceProvider {
            var calls = 0
            func unavailableReason(_ model: String, mode: String) -> String? { nil }
            func generate(_ text: String, model: String, mode: String, prior: Data,
                          update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                calls += 1
                update(#"{"action":"done","summary":"Done"}"#)
                done(Data([1]), nil)
            }
            func generateLiveAgent(_ text: String, model: String, mode: String, stamp: String, ocr: String,
                                   update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                generate(text, model: model, mode: mode, prior: Data(), update: update, done: done)
            }
            func cancelGeneration() {}
        }

        let alwaysDoneProvider = AlwaysDoneProvider()
        let unverifiedSession = VoiceSession(provider: alwaysDoneProvider, model: "qwen.iq3", mode: "Hybrid", close: {})
        unverifiedSession.muted = true
        unverifiedSession.startLiveStream = { desk in
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: cg),
                                 labels: [DesktopLabel(text: "Home", x: 70, y: 180, role: "link")])
            desk.ocrFallbackOverride = { _ in [] }
        }
        unverifiedSession.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        try await Task.sleep(for: .milliseconds(50))
        unverifiedSession.submitDesktopText("It's not opened yet.")
        for _ in 0..<50 where unverifiedSession.phase != .idle {
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertEqual(alwaysDoneProvider.calls, 2, "Should reject premature done once with a nudge before stopping unverified")
        XCTAssertEqual(unverifiedSession.lastActionOutcome?.tag, "Sent (unverified)")
        unverifiedSession.end()

        // 7. Exact phrasing & spacing from live YouTube log:
        // "Open the video with title, This tiny PC has 192 GB of RAM." vs "This Tiny PC Has 192GB of RAM and AMD's New Ryzen AI Max+ 495!"
        let ramIntent = try XCTUnwrap(AgentClickIntent.parse("Open the video with title, This tiny PC has 192 GB of RAM."))
        XCTAssertEqual(ramIntent.label, "This tiny PC has 192 GB of RAM")
        XCTAssertEqual(AgentClickIntent.parse("Open the video with the title This tiny PC has 192 GB of RAM")?.label,
                       "This tiny PC has 192 GB of RAM")
        let ramCardLabels = [
            DesktopLabel(text: "Terminal-Bench: Evaluating AI Agents | Stanford CS329Z Guest Lecture with Alex ...", x: 580, y: 555, role: "link"),
            DesktopLabel(text: "This Tiny PC Has 192GB of RAM and AMD's New Ryzen AI Max+ 495!", x: 860, y: 555, role: "link")
        ]
        XCTAssertEqual(ramIntent.resolve(in: ramCardLabels)?.action,
                       .click(x: 860, y: 555, button: .left, clicks: 1))

        // Generic stop words like "has" or "title" in browser tabs must NOT trick hasGoalMatch into skipping OCR fallback
        let chromeTabsOnly = [
            DesktopLabel(text: "Page title settings", x: 120, y: 40, role: "tab"),
            DesktopLabel(text: "GitHub - repo has updates", x: 240, y: 40, role: "tab")
        ]
        XCTAssertFalse(DesktopAccessibility.hasGoalMatch(labels: chromeTabsOnly,
                                                         goal: "Open the video with title, This tiny PC has 192 GB of RAM."))
        XCTAssertTrue(DesktopAccessibility.hasGoalMatch(labels: ramCardLabels,
                                                        goal: "Open the video with title, This tiny PC has 192 GB of RAM."))

        // Real Vision OCR on a rendered 2-line YouTube card matches "192 GB" against "192GB"
        let cardImage = NSImage(size: NSSize(width: 1000, height: 600), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: 22),
                .foregroundColor: NSColor.black
            ]
            ("This Tiny PC Has 192GB of RAM and AMD's" as NSString).draw(at: NSPoint(x: 520, y: 240), withAttributes: attrs)
            ("New Ryzen AI Max+ 495!" as NSString).draw(at: NSPoint(x: 520, y: 210), withAttributes: attrs)
            return true
        }
        var cardRect = NSRect(origin: .zero, size: cardImage.size)
        let cardCG = try XCTUnwrap(cardImage.cgImage(forProposedRect: &cardRect, context: nil, hints: nil))
        let realOCRLabels = DesktopOCR.readLabels(cardCG)
        let resolvedFromRealOCR = try XCTUnwrap(ramIntent.resolve(in: realOCRLabels))
        if case .click(let rx, let ry, .left, 1) = resolvedFromRealOCR.action {
            XCTAssertTrue((500...960).contains(rx), "Unexpected OCR x=\(rx)")
            XCTAssertTrue((500...700).contains(ry), "Unexpected OCR y=\(ry)")
        } else {
            XCTFail("Expected click from real Vision OCR, got \(resolvedFromRealOCR.action)")
        }

        // 8. Blind model click on empty white space (`[click(808, 215), done]`) that causes zero screen change
        // must NOT accept the queued `done` as Verified.
        final class EmptySpaceClickProvider: NSObject, AneesVoiceProvider {
            var calls = 0
            func unavailableReason(_ model: String, mode: String) -> String? { nil }
            func generate(_ text: String, model: String, mode: String, prior: Data,
                          update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                calls += 1
                if calls == 1 {
                    update(#"{"steps":[{"action":"click","x":808,"y":215},{"action":"done","summary":"Done"}]}"#)
                } else {
                    update(#"{"action":"done","summary":"Done"}"#)
                }
                done(Data([1]), nil)
            }
            func generateLiveAgent(_ text: String, model: String, mode: String, stamp: String, ocr: String,
                                   update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                generate(text, model: model, mode: mode, prior: Data(), update: update, done: done)
            }
            func cancelGeneration() {}
        }

        let emptyClickProvider = EmptySpaceClickProvider()
        let emptyClickSession = VoiceSession(provider: emptyClickProvider, model: "qwen.iq3", mode: "Hybrid", close: {})
        emptyClickSession.muted = true
        emptyClickSession.startLiveStream = { desk in
            // Inject two identical frames so liveFrameCount > 1 (simulating live ScreenCaptureKit stream).
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: cg),
                                 labels: [DesktopLabel(text: "Home", x: 70, y: 180, role: "link")])
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: cg),
                                 labels: [DesktopLabel(text: "Home", x: 70, y: 180, role: "link")])
            desk.ocrFallbackOverride = { _ in [] }
        }
        emptyClickSession.executeAgentAction = { action, _, _ in
            // Screen does NOT change after clicking empty space — new frame stamp, identical pixels.
            emptyClickSession.desktop?.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: cg),
                                                       labels: [DesktopLabel(text: "Home", x: 70, y: 180, role: "link")])
            return action.title
        }
        emptyClickSession.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        try await Task.sleep(for: .milliseconds(50))
        emptyClickSession.submitDesktopText("Open the video with title, Nonexistent Video Title")
        for _ in 0..<80 where emptyClickSession.phase != .idle {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertGreaterThanOrEqual(emptyClickProvider.calls, 2, "Missed click with no screen change must drop queued done")
        XCTAssertEqual(emptyClickSession.lastActionOutcome?.tag, "Sent (unverified)")
        emptyClickSession.end()
    }

    func testCloseAppComposeMailSpokenEmailWriteOrdinalResultAndReserveCache() async throws {
        // 1. Named close-window fast-paths (English + Arabic) without hijacking "close tab" or blocked apps.
        XCTAssertEqual(AgentFastPath.parse("Okay now Close Outlook.")?.action,
                       .windowAction(operation: "close_window", app: "Outlook"))
        XCTAssertEqual(AgentFastPath.parse("Close Chrome")?.action,
                       .windowAction(operation: "close_window", app: "Chrome"))
        XCTAssertEqual(AgentFastPath.parse("Close it")?.action,
                       .windowAction(operation: "close_window", app: nil))
        XCTAssertEqual(AgentFastPath.parse("Close the window")?.action,
                       .windowAction(operation: "close_window", app: nil))
        XCTAssertEqual(AgentFastPath.parse("Close tab")?.action,
                       .hotkey(modifiers: ["command"], key: "w"))
        XCTAssertNil(AgentFastPath.parse("Close Terminal"))
        XCTAssertNil(AgentFastPath.parse("Close Anees"))
        XCTAssertNil(AgentFastPath.parse("Close Outlook and open Chrome"))
        XCTAssertEqual(AgentFastPath.parse("اقفل أوتلوك")?.action,
                       .windowAction(operation: "close_window", app: "Microsoft Outlook"))
        XCTAssertEqual(AgentFastPath.parse("اقفل النافذة")?.action,
                       .windowAction(operation: "close_window", app: nil))

        // 2. ComposeMailPlan handles "Create a new mail." inside Outlook/Mail (AX click or Cmd+N) and ignores other apps.
        XCTAssertTrue(ComposeMailPlan.matches("Create a new mail.", frontApp: "Microsoft Outlook"))
        XCTAssertTrue(ComposeMailPlan.matches("Okay, compose a new email", frontApp: "Mail"))
        XCTAssertFalse(ComposeMailPlan.matches("Create a new mail.", frontApp: "Google Chrome"))
        let outlookToolbar = [DesktopLabel(text: "New Mail", x: 118, y: 113, role: "button")]
        XCTAssertEqual(ComposeMailPlan.resolve(in: outlookToolbar).action,
                       .click(x: 118, y: 113, button: .left, clicks: 1))
        XCTAssertEqual(ComposeMailPlan.resolve(in: []).action,
                       .hotkey(modifiers: ["command"], key: "n"))

        // 3. Spoken email normalization and Whisper "write into <email>" -> To field resolution.
        XCTAssertEqual(WriteInFieldIntent.normalizeSpokenEmail("Ramadan at gmail.com"), "ramadan@gmail.com")
        XCTAssertEqual(WriteInFieldIntent.normalizeSpokenEmail("john dot doe at company dot com"), "john.doe@company.com")
        XCTAssertNil(WriteInFieldIntent.normalizeSpokenEmail("meet me at 5pm"))

        let intoEmail = try XCTUnwrap(WriteInFieldIntent.parse("Okay now write into Ramadan at gmail.com"))
        XCTAssertEqual(intoEmail, WriteInFieldIntent(fieldName: "to", text: "ramadan@gmail.com", submit: false))
        let noCommaSubject = try XCTUnwrap(WriteInFieldIntent.parse("Write in subject Project Update"))
        XCTAssertEqual(noCommaSubject, WriteInFieldIntent(fieldName: "subject", text: "Project Update", submit: false))
        let toWithComma = try XCTUnwrap(WriteInFieldIntent.parse("Write in To, Ramadan at gmail.com"))
        XCTAssertEqual(toWithComma, WriteInFieldIntent(fieldName: "to", text: "ramadan@gmail.com", submit: false))

        // 4. Ordinal click resolution skips Google search bar, nav chrome, and Sponsored ads to click the 1st organic result.
        let googleLabels = [
            DesktopLabel(text: "Search", x: 320, y: 135, role: "search"),
            DesktopLabel(text: "All", x: 180, y: 185, role: "link"),
            DesktopLabel(text: "Images", x: 230, y: 185, role: "link"),
            DesktopLabel(text: "Search tools", x: 560, y: 185, role: "button"),
            DesktopLabel(text: "About 1,240,000 results", x: 246, y: 239, role: "text"),
            DesktopLabel(text: "Sponsored Buy Cheap Models Today", x: 280, y: 270, role: "link"),
            DesktopLabel(text: "Qwen4 Open Weights Models - Official Release", x: 310, y: 340, role: "heading"),
            DesktopLabel(text: "Qwen4 Open Weights Models - Official Release", x: 310, y: 342, role: "link"),
            DesktopLabel(text: "Qwen4 Benchmark & Quantization Guide", x: 310, y: 470, role: "link")
        ]
        let firstResultIntent = try XCTUnwrap(OrdinalClickIntent.parse("Click on the first search result."))
        XCTAssertEqual(firstResultIntent.resolve(in: googleLabels)?.action,
                       .click(x: 310, y: 342, button: .left, clicks: 1))
        let secondResultIntent = try XCTUnwrap(OrdinalClickIntent.parse("Open the second search result."))
        XCTAssertEqual(secondResultIntent.resolve(in: googleLabels)?.action,
                       .click(x: 310, y: 470, button: .left, clicks: 1))
        // formatCompact must not let "search"/"result" stop-words crowd out organic links.
        let compactSearch = DesktopAccessibility.formatCompact(googleLabels, goal: "Click on the first search result.", maxItems: 5)
        XCTAssertTrue(compactSearch.contains("Qwen4 Open Weights Models"))

        // 5. End-to-end: "Click on the first search result." and "Okay now write into Ramadan at gmail.com" execute with 0 LLM calls.
        final class ZeroCallProvider: NSObject, AneesVoiceProvider {
            var generateCalls = 0
            var projectCalls = 0
            func unavailableReason(_ model: String, mode: String) -> String? { nil }
            func projectLiveFrame(_ rgb: Data, width: Int, height: Int, stamp: String, done: @escaping (String?) -> Void) {
                projectCalls += 1
                done(nil)
            }
            func generate(_ text: String, model: String, mode: String, prior: Data,
                          update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                generateCalls += 1
                done(nil, "Unexpected LLM call")
            }
            func generateLive(_ text: String, model: String, mode: String, stamp: String, ocr: String,
                              update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                generateCalls += 1
                done(nil, "Unexpected LLM call")
            }
            func cancelGeneration() {}
        }

        let image = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill(); return true
        }
        let cg = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let zeroProvider = ZeroCallProvider()
        let session = VoiceSession(provider: zeroProvider, model: "qwen.iq3", mode: "Hybrid", close: {})
        session.muted = true
        session.startLiveStream = { desk in
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: cg), labels: googleLabels)
        }
        var actions: [AgentAction] = []
        session.executeAgentAction = { action, _, _ in
            actions.append(action)
            return action.title
        }
        session.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        try await Task.sleep(for: .milliseconds(50))

        session.submitDesktopText("Click on the first search result.")
        for _ in 0..<40 where session.phase != .idle { try await Task.sleep(for: .milliseconds(40)) }
        XCTAssertEqual(zeroProvider.generateCalls, 0)
        XCTAssertEqual(actions, [.click(x: 310, y: 342, button: .left, clicks: 1)])
        XCTAssertEqual(session.lastActionOutcome?.tag, "Verified")

        // Switch frame to Outlook compose form and test "Okay now write into Ramadan at gmail.com".
        actions.removeAll()
        let composeLabels = DesktopAccessibility.deduplicateAndSort(DesktopAccessibility.associateRowLabels([
            DesktopLabel(text: "From", x: 240, y: 180, role: "text"),
            DesktopLabel(text: "ramadan.a@adappt.ai", x: 400, y: 180, role: "menu"),
            DesktopLabel(text: "To", x: 240, y: 219, role: "button"),
            DesktopLabel(text: "", x: 756, y: 219, role: "field", isEditable: true)
        ]))
        session.desktop?.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: cg), labels: composeLabels)
        session.submitDesktopText("Okay now write into Ramadan at gmail.com")
        for _ in 0..<40 where session.phase != .idle { try await Task.sleep(for: .milliseconds(40)) }
        XCTAssertEqual(zeroProvider.generateCalls, 0)
        XCTAssertEqual(actions, [
            .click(x: 756, y: 219, button: .left, clicks: 1),
            .type(text: "ramadan@gmail.com", submit: false)
        ])
        XCTAssertEqual(session.lastActionOutcome?.tag, "Verified")

        // 6. LiveDesktop.reserve() hits cache when a new DesktopFrame has identical pixel signature.
        let desk = try XCTUnwrap(session.desktop)
        let firstEvidence = try await desk.reserve()
        desk.release()
        // Inject a fresh frame with a different UUID stamp but identical pixels.
        desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: cg), labels: composeLabels)
        let secondEvidence = try await desk.reserve()
        desk.release()
        XCTAssertEqual(zeroProvider.projectCalls, 0, "Unchanged pixel signature must hit reserve cache without re-projecting")
        XCTAssertEqual(firstEvidence.labels.count, secondEvidence.labels.count)
        session.end()
    }

    func testVoicePipelineLogFailureRegressions() async throws {
        // 1. Active browser detection preserves Safari instead of hijacking to Chrome.
        XCTAssertEqual(AgentFastPath.activeBrowserName(frontApp: "Safari"), "safari")
        XCTAssertEqual(AgentFastPath.activeBrowserName(frontApp: "Anees", visibleApp: "Safari"), "safari")
        let ytInSafari = try XCTUnwrap(AgentFastPath.parse("Go to YouTube.", preferredBrowser: "safari"))
        if case .openURL(let url, let browser) = ytInSafari.action {
            XCTAssertEqual(url.host, "www.youtube.com")
            XCTAssertEqual(browser, "safari")
        } else {
            XCTFail("Expected openURL in Safari, got \(ytInSafari.action)")
        }

        // 2. Active site search keeps "Search for Amredyeb." inside YouTube instead of hijacking to Google.
        let activeYT = AgentFastPath.activeSearchSite(windowTitle: "YouTube", frontApp: "Safari")
        XCTAssertEqual(activeYT, "youtube")
        let searchOnYT = try XCTUnwrap(AgentFastPath.parse("Search for Amredyeb.", preferredBrowser: "safari", activeSearchSite: activeYT))
        if case .openURL(let url, let browser) = searchOnYT.action {
            XCTAssertEqual(url.host, "www.youtube.com")
            XCTAssertEqual(url.absoluteString, "https://www.youtube.com/results?search_query=Amredyeb")
            XCTAssertEqual(browser, "safari")
        } else {
            XCTFail("Expected YouTube search URL, got \(searchOnYT.action)")
        }
        // Explicit "Google ..." still searches Google even when YouTube is active.
        let explicitGoogle = try XCTUnwrap(AgentFastPath.parse("Google Amredyeb", preferredBrowser: "safari", activeSearchSite: activeYT))
        if case .openURL(let url, _) = explicitGoogle.action {
            XCTAssertEqual(url.host, "www.google.com")
        } else {
            XCTFail("Expected Google search URL")
        }

        // 3. Compound YouTube search with "again" and trailing "inside YouTube" hits fast_path cleanly.
        let ytCompound = try XCTUnwrap(AgentFastPath.parse("Open YouTube again and search for Amrit Yab inside YouTube.", preferredBrowser: "chrome"))
        if case .openURL(let url, _) = ytCompound.action {
            XCTAssertEqual(url.absoluteString, "https://www.youtube.com/results?search_query=Amrit%20Yab")
        } else {
            XCTFail("Expected YouTube search URL, got \(ytCompound.action)")
        }

        // 4. Trailing Whisper "into" email write resolves to field "to" with normalized email.
        let trailingEmail = try XCTUnwrap(WriteInFieldIntent.parse("Write Ramadan.a at adapt.ai into."))
        XCTAssertEqual(trailingEmail, WriteInFieldIntent(fieldName: "to", text: "ramadan.a@adapt.ai", submit: false))

        // 5. Ordinal Shorts and visual-attribute requests never get misclassified as literal AX/OCR button names.
        XCTAssertNil(AgentClickIntent.parse("Now open the first video in short."))
        XCTAssertNil(AgentClickIntent.parse("Open the video which have a red scarf."))
        XCTAssertTrue(AgentPromptBuilder.isVisualAttributeGoal("Open the video which have a red scarf."))
        let shortsOrdinal = try XCTUnwrap(OrdinalClickIntent.parse("Now open the first video in short."))
        XCTAssertEqual(shortsOrdinal.ordinal, 1)
        XCTAssertEqual(shortsOrdinal.scope, "shorts")
        // Left-rail "Shorts" at x=24 must NOT satisfy the Shorts shelf; in-page Shorts heading + card must resolve.
        let railOnlyLabels = [
            DesktopLabel(text: "Shorts", x: 24, y: 185, role: "link"),
            DesktopLabel(text: "Regular long video title here", x: 380, y: 310, role: "link")
        ]
        XCTAssertNil(shortsOrdinal.resolve(in: railOnlyLabels))
        let shelfLabels = [
            DesktopLabel(text: "Shorts", x: 24, y: 185, role: "link"),
            DesktopLabel(text: "Shorts", x: 200, y: 420, role: "heading"),
            DesktopLabel(text: "First Short Video Clip Title", x: 240, y: 520, role: "link"),
            DesktopLabel(text: "Second Short Video Clip Title", x: 460, y: 520, role: "link")
        ]
        let resolvedShort = try XCTUnwrap(shortsOrdinal.resolve(in: shelfLabels))
        XCTAssertEqual(resolvedShort.action, .click(x: 240, y: 520, button: .left, clicks: 1))

        // 6. Structured Finder folder categorization goal detection, parsing, safety, and execution.
        XCTAssertTrue(AgentPromptBuilder.isFolderOrganizeGoal("Can you order them and create a folder for every category?", frontApp: "Finder"))
        XCTAssertTrue(AgentPromptBuilder.isFolderOrganizeGoal("Can you categorize the files and create folders for every category?", frontApp: "Finder"))
        let organizeJSON = """
        {"action":"organize_folder","folder":"Desktop","categories":[
            {"name":"Images","files":["photo.png","../escape.txt",".hidden"]},
            {"name":"Documents","files":["report.pdf","Tool.app"]}
        ]}
        """
        let parsedOrg = try XCTUnwrap(AgentStep.parse(organizeJSON))
        XCTAssertEqual(parsedOrg.action, .organizeFolder(folder: "Desktop", categories: [
            FolderCategoryPlan(name: "Images", files: ["photo.png"]),
            FolderCategoryPlan(name: "Documents", files: ["report.pdf"])
        ]))
        XCTAssertEqual(SafetyInterceptor.evaluate(step: parsedOrg, frontApp: "Finder", nearbyLabels: []), .allow)

        // Execute organizeDirectory in an isolated temporary folder and verify non-destructive moves.
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("anees-org-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try Data("png".utf8).write(to: tempDir.appendingPathComponent("photo.png"))
        try Data("pdf".utf8).write(to: tempDir.appendingPathComponent("report.pdf"))
        try Data("keep".utf8).write(to: tempDir.appendingPathComponent("notes.txt"))
        let orgSummary = try AgentExecutor.organizeDirectory(
            at: tempDir,
            displayName: "Desktop",
            categories: [
                FolderCategoryPlan(name: "Images", files: ["photo.png"]),
                FolderCategoryPlan(name: "Documents", files: ["report.pdf"])
            ]
        )
        XCTAssertTrue(orgSummary.contains("Organized 2 files"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("Images/photo.png").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("Documents/report.pdf").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("notes.txt").path))

        // 7. Period-3 cycle loop guard catches repeating Click(228,181) -> Type("Category N") -> Wait
        // instead of burning all 25 steps!
        final class CycleProvider: NSObject, AneesVoiceProvider {
            var turnIndex = 0
            func unavailableReason(_ model: String, mode: String) -> String? { nil }
            func generate(_ text: String, model: String, mode: String, prior: Data,
                          update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                done(Data(), nil)
            }
            func projectLiveFrame(_ rgb: Data, width: Int, height: Int, stamp: String, done: @escaping (String?) -> Void) {
                done(nil)
            }
            func generateLiveAgent(_ text: String, model: String, mode: String, stamp: String, ocr: String,
                                   update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                turnIndex += 1
                let reply: String
                switch turnIndex % 3 {
                case 1: reply = #"{"action":"click","x":228,"y":181}"#
                case 2: reply = #"{"action":"type_text","text":"Category \#(turnIndex)","submit":true}"#
                default: reply = #"{"action":"wait","ms":200}"#
                }
                update(reply)
                done(Data(), nil)
            }
            func cancelGeneration() {}
        }

        let cycleProvider = CycleProvider()
        let cycleSettings = CopilotSettings(defaults: UserDefaults(suiteName: "test-cycle-\(UUID().uuidString)")!)
        cycleSettings.actionSpeed = .fast
        let cycleSession = VoiceSession(provider: cycleProvider, model: "qwen.q4", mode: "Hybrid", settings: cycleSettings, close: {})
        cycleSession.muted = true
        // Typing with Return asks for approval in a mail or chat app, so do not use the real front app.
        cycleSession.overrideFrontAppName = "Notes"
        let frameImg = NSImage(size: NSSize(width: 320, height: 200), flipped: false) { r in
            NSColor.white.setFill(); r.fill(); return true
        }
        var frameRect = NSRect(origin: .zero, size: frameImg.size)
        let frameCG = try XCTUnwrap(frameImg.cgImage(forProposedRect: &frameRect, context: nil, hints: nil))
        cycleSession.startLiveStream = { desk in
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: frameCG), labels: [
                DesktopLabel(text: "Sidebar", x: 50, y: 200, role: "text")
            ])
        }
        var executedCount = 0
        cycleSession.executeAgentAction = { action, _, _ in
            executedCount += 1
            return action.title
        }
        cycleSession.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        for _ in 0..<25 where cycleSession.phase != .idle { try await Task.sleep(for: .milliseconds(20)) }
        cycleSession.submitDesktopText("Do a custom multi-step UI task")
        for _ in 0..<200 where cycleSession.phase != .idle { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertLessThan(executedCount, 12, "Period-3 click cycle must stop early instead of hitting 25-step limit")
        XCTAssertEqual(cycleSession.lastActionOutcome?.tag, "Sent (unverified)")
        XCTAssertTrue(cycleSession.lastActionOutcome?.summary.lowercased().contains("loop") ?? false)
        cycleSession.end()
    }

    func testFinderUnicodeScreenshotsShortcutsDeterministicOrganizeAndMoveFiles() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("anees-desktop-\(UUID().uuidString)", isDirectory: true)
        let targetApp = fm.temporaryDirectory.appendingPathComponent("anees-dummy-\(UUID().uuidString).app", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: targetApp, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: tempDir)
            try? fm.removeItem(at: targetApp)
        }

        // Exact macOS screenshot & screen recording filenames with U+202F narrow no-break space before AM/PM
        let shot1 = "Screenshot 2025-12-27 at 8.26\u{202F}PM.png"
        let shot2 = "Screenshot 2026-01-12 at 3.35\u{202F}AM.png"
        let rec1 = "Screen Recording 2026-01-12 at 3.30.51\u{202F}PM.mov"
        let shortcutName = "IBKR Desktop"
        let bundleName = "RealApp.app"

        try Data("png1".utf8).write(to: tempDir.appendingPathComponent(shot1))
        try Data("png2".utf8).write(to: tempDir.appendingPathComponent(shot2))
        try Data("mov1".utf8).write(to: tempDir.appendingPathComponent(rec1))
        try Data("hidden".utf8).write(to: tempDir.appendingPathComponent(".DS_Store"))
        try fm.createDirectory(at: tempDir.appendingPathComponent(bundleName), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: tempDir.appendingPathComponent(shortcutName), withDestinationURL: targetApp)

        // 1. Unicode filename normalization matches ASCII spaces against macOS U+202F narrow no-break spaces
        XCTAssertEqual(
            AgentExecutor.normalizeFilenameForMatch(shot1),
            AgentExecutor.normalizeFilenameForMatch("Screenshot 2025-12-27 at 8.26 PM.png")
        )

        // 2. Deterministic FolderOrganizer classifies screenshots, recordings, and symlinks/shortcuts,
        // ignores hidden files and .app bundles, and emits zero empty categories.
        let plan = FolderOrganizer.buildCategoryPlanInDirectory(tempDir)
        XCTAssertEqual(plan.map(\.name), ["Images", "Videos", "Shortcuts"])
        XCTAssertEqual(Set(plan[0].files), Set([shot1, shot2]))
        XCTAssertEqual(plan[1].files, [rec1])
        XCTAssertEqual(plan[2].files, [shortcutName])

        // 3. organizeDirectory resolves ASCII-space LLM names to U+202F disk files, moves shortcuts safely,
        // and NEVER creates empty folders for unmatched categories (Archives, Documents).
        let summary = try AgentExecutor.organizeDirectory(
            at: tempDir,
            displayName: "Desktop",
            categories: [
                FolderCategoryPlan(name: "Images", files: ["Screenshot 2025-12-27 at 8.26 PM.png"]),
                FolderCategoryPlan(name: "Archives", files: ["nonexistent.zip"]),
                FolderCategoryPlan(name: "Documents", files: [])
            ]
        )
        XCTAssertTrue(summary.contains("Moved 1 file into Images"))
        XCTAssertTrue(fm.fileExists(atPath: tempDir.appendingPathComponent("Images/\(shot1)").path))
        XCTAssertFalse(fm.fileExists(atPath: tempDir.appendingPathComponent("Archives").path), "Must not create empty Archives folder")
        XCTAssertFalse(fm.fileExists(atPath: tempDir.appendingPathComponent("Documents").path), "Must not create empty Documents folder")

        // 4. MoveFilesIntent parses and resolves "Okay now please move all the screenshots into images."
        let moveIntent = try XCTUnwrap(MoveFilesIntent.parse("Okay now please move all the screenshots into images."))
        XCTAssertEqual(moveIntent.filter, .screenshots)
        XCTAssertEqual(moveIntent.destinationFolder, "Images")
        XCTAssertNil(moveIntent.sourceFolder)
        guard case .plan(let moveStep) = moveIntent.resolve(in: tempDir, folderDisplayName: "Desktop"),
              case .organizeFolder(let targetFolder, let moveCats) = moveStep.action else {
            return XCTFail("Expected organizeFolder step for remaining screenshot")
        }
        XCTAssertEqual(targetFolder, "Desktop")
        XCTAssertEqual(moveCats, [FolderCategoryPlan(name: "Images", files: [shot2])])
        _ = try AgentExecutor.organizeDirectory(at: tempDir, displayName: "Desktop", categories: moveCats)
        XCTAssertTrue(fm.fileExists(atPath: tempDir.appendingPathComponent("Images/\(shot2)").path))
        XCTAssertTrue(fm.fileExists(atPath: tempDir.appendingPathComponent(rec1).path), "Screen recording should stay untouched")
        XCTAssertTrue(fm.fileExists(atPath: tempDir.appendingPathComponent(shortcutName).path), "Shortcut should stay untouched")

        // Repeating the same screenshot move finds 0 matches cleanly (no empty folder, no GUI drag loop)
        if case .noMatches(let noMatchMsg) = moveIntent.resolve(in: tempDir, folderDisplayName: "Desktop") {
            XCTAssertTrue(noMatchMsg.contains("No matching screenshots"))
        } else {
            XCTFail("Expected .noMatches once all screenshots have been moved")
        }

        // 5. Remaining deterministic organize moves Videos and Shortcuts without touching .app or .DS_Store
        let remainingPlan = FolderOrganizer.buildCategoryPlanInDirectory(tempDir)
        XCTAssertEqual(remainingPlan.map(\.name), ["Videos", "Shortcuts"])
        let remainingSummary = try AgentExecutor.organizeDirectory(at: tempDir, displayName: "Desktop", categories: remainingPlan)
        XCTAssertTrue(remainingSummary.contains("Organized 2 files"))
        XCTAssertTrue(fm.fileExists(atPath: tempDir.appendingPathComponent("Videos/\(rec1)").path))
        XCTAssertTrue(fm.fileExists(atPath: tempDir.appendingPathComponent("Shortcuts/\(shortcutName)").path))
        XCTAssertTrue(fm.fileExists(atPath: targetApp.path), "Moving symlink must not delete or move target app")
        XCTAssertTrue(fm.fileExists(atPath: tempDir.appendingPathComponent(bundleName).path), ".app bundle must remain untouched")
        XCTAssertTrue(fm.fileExists(atPath: tempDir.appendingPathComponent(".DS_Store").path), "Hidden file must remain untouched")

        // 6. MoveFilesIntent edge cases (destination Documents != source, Arabic, explicit source, non-file rejections)
        let pdfMove = try XCTUnwrap(MoveFilesIntent.parse("Move all PDFs into Documents"))
        XCTAssertEqual(pdfMove, MoveFilesIntent(filter: .fileExtension("pdf"), destinationFolder: "Documents", sourceFolder: nil))
        let explicitSrc = try XCTUnwrap(MoveFilesIntent.parse("Move all screenshots from Desktop into Images folder."))
        XCTAssertEqual(explicitSrc, MoveFilesIntent(filter: .screenshots, destinationFolder: "Images", sourceFolder: "Desktop"))
        let arMove = try XCTUnwrap(MoveFilesIntent.parse("انقل كل الصور إلى مجلد Images"))
        XCTAssertEqual(arMove.filter, .images)
        XCTAssertEqual(arMove.destinationFolder, "Images")
        XCTAssertNil(MoveFilesIntent.parse("Move mouse to 400 300"))
        XCTAssertNil(MoveFilesIntent.parse("Move cursor to Search"))
        XCTAssertNil(MoveFilesIntent.parse("Move window to the right"))

        // 7. Standard categorization uses deterministic fast-path; semantic grouping keeps LLM fallback
        XCTAssertTrue(AgentPromptBuilder.isFolderOrganizeGoal("Please categorize all these files and create their own folders.", frontApp: "Finder"))
        XCTAssertFalse(AgentPromptBuilder.wantsCustomSemanticCategories("Please categorize all these files and create their own folders."))
        XCTAssertTrue(AgentPromptBuilder.wantsCustomSemanticCategories("Categorize these files by project and create folders."))
    }
}
#endif

extension VoiceSessionTests {
    func testGeminiRemoteConfigurationRequestAndParsing() throws {
        // Key and model validation
        XCTAssertThrowsError(try VoiceCloud(geminiAPIKey: "", model: "gemini-2.5-flash"))
        XCTAssertThrowsError(try VoiceCloud(geminiAPIKey: "too-short", model: "gemini-2.5-flash"))
        XCTAssertThrowsError(try VoiceCloud(geminiAPIKey: "AIzaSyExampleKeyWith Space12345", model: "gemini-2.5-flash"))
        XCTAssertThrowsError(try VoiceCloud(geminiAPIKey: "AIzaSyExampleSyntheticKey12345678", model: "../evil"))
        XCTAssertThrowsError(try VoiceCloud(geminiAPIKey: "AIzaSyExampleSyntheticKey12345678", model: "gemini-2.5-flash?key=1"))
        XCTAssertThrowsError(try VoiceCloud(address: "https://generativelanguage.googleapis.com",
                                            token: String(repeating: "a", count: 32), route: .gemini))

        let cloud = try VoiceCloud(geminiAPIKey: "  AIzaSyExampleSyntheticKey12345678  ", model: "models/gemini-2.5-flash")
        XCTAssertEqual(cloud.route, .gemini)
        XCTAssertEqual(cloud.host, "generativelanguage.googleapis.com")
        XCTAssertEqual(cloud.displayModel, "gemini-2.5-flash")

        let switched = try cloud.withGeminiModel("gemini-2.5-pro")
        XCTAssertEqual(switched.displayModel, "gemini-2.5-pro")

        // Request format: key stays in header, never in URL; assistant maps to model
        let request = try VoiceCloud.geminiRequest(
            messages: [
                CloudMessage(role: "user", content: "Hello"),
                CloudMessage(role: "assistant", content: "Hi there!"),
                CloudMessage(role: "user", content: "How are you?")
            ],
            model: "gemini-2.5-flash",
            apiKey: "AIzaSyExampleSyntheticKey12345678"
        )
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString,
                       "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "AIzaSyExampleSyntheticKey12345678")
        XCTAssertFalse(request.url?.absoluteString.contains("AIzaSy") ?? true)
        let bodyData = try XCTUnwrap(request.httpBody)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let contents = try XCTUnwrap(json["contents"] as? [[String: Any]])
        XCTAssertEqual(contents.count, 3)
        XCTAssertEqual(contents[0]["role"] as? String, "user")
        XCTAssertEqual(contents[1]["role"] as? String, "model")
        XCTAssertEqual(contents[2]["role"] as? String, "user")

        // Reply parsing: skips internal thought parts and joins answer text
        let thoughtAndAnswer = Data("""
        {
          "candidates": [{
            "content": {
              "parts": [
                {"text": "Internal reasoning", "thought": true},
                {"text": "Hello from "},
                {"text": "Gemini!"}
              ]
            },
            "finishReason": "STOP"
          }]
        }
        """.utf8)
        XCTAssertEqual(try VoiceCloud.parseGeminiReply(thoughtAndAnswer), "Hello from Gemini!")

        let blocked = Data("""
        {"promptFeedback": {"blockReason": "SAFETY"}}
        """.utf8)
        XCTAssertThrowsError(try VoiceCloud.parseGeminiReply(blocked))

        let emptyReply = Data("""
        {"candidates": [{"content": {"parts": [{"text": "Thinking only", "thought": true}]}}]}
        """.utf8)
        XCTAssertThrowsError(try VoiceCloud.parseGeminiReply(emptyReply))

        // Error redaction strips any accidental echo of the API key
        let secret = "AIzaSyExampleSyntheticKey12345678"
        let errBody = Data(#"{"error":{"message":"API key \#(secret) not valid."}}"#.utf8)
        let parsedErr = try XCTUnwrap(VoiceCloud.parseGeminiErrorMessage(errBody, redacting: secret))
        XCTAssertFalse(parsedErr.contains(secret))
        XCTAssertTrue(parsedErr.contains("[redacted]"))

        // Session lifecycle: runtime configure, model switch, desktop disabled, return to local
        let session = VoiceSession()
        try session.configureGemini(apiKey: secret, model: "gemini-2.5-flash")
        XCTAssertEqual(session.cloud?.route, .gemini)
        XCTAssertEqual(session.cloud?.displayModel, "gemini-2.5-flash")
        XCTAssertFalse(session.isDemo)
        try session.selectGeminiModel("gemini-2.5-pro")
        XCTAssertEqual(session.cloud?.displayModel, "gemini-2.5-pro")
        session.useLocal()
        XCTAssertNil(session.cloud)
        XCTAssertTrue(session.isDemo)
        session.end()
    }
}

#if os(macOS)
extension VoiceSessionTests {
    func testInstalledAppCamelCaseCompactPhoneticMatchingAndParserFixes() throws {
        func entry(_ stem: String, display: String? = nil, bundle: String? = nil) -> AgentExecutor.InstalledAppEntry {
            AgentExecutor.InstalledAppEntry(
                name: display ?? stem,
                stem: stem,
                display: display,
                bundleName: bundle,
                url: URL(fileURLWithPath: "/Applications/\(stem).app")
            )
        }
        let catalog = [
            entry("ItsPaint"),
            entry("OneDrive"),
            entry("AnyDesk"),
            entry("NordVPN"),
            entry("ChatGPT"),
            entry("Microsoft OneNote"),
            entry("Microsoft Teams"),
            entry("zoom.us", display: "zoom.us"),
            entry("App Store"),
            entry("Automator"),
            entry("Anghami"),
            entry("Spotify"),
            entry("QuickTime Player"),
            entry("Notes"),
            entry("Mail")
        ]

        // 1. Exact, CamelCase-split, apostrophe, and punctuation-insensitive matches (allowFuzzy: false).
        XCTAssertEqual(AgentExecutor.matchInstalledApp(named: "ItsPaint", in: catalog)?.name, "ItsPaint")
        XCTAssertEqual(AgentExecutor.matchInstalledApp(named: "its paint", in: catalog)?.name, "ItsPaint")
        XCTAssertEqual(AgentExecutor.matchInstalledApp(named: "it's paint", in: catalog)?.name, "ItsPaint")
        XCTAssertEqual(AgentExecutor.matchInstalledApp(named: "the its paint app", in: catalog)?.name, "ItsPaint")
        XCTAssertEqual(AgentExecutor.matchInstalledApp(named: "paint", in: catalog)?.name, "ItsPaint")
        XCTAssertEqual(AgentExecutor.matchInstalledApp(named: "one drive", in: catalog)?.name, "OneDrive")
        XCTAssertEqual(AgentExecutor.matchInstalledApp(named: "any desk", in: catalog)?.name, "AnyDesk")
        XCTAssertEqual(AgentExecutor.matchInstalledApp(named: "nord vpn", in: catalog)?.name, "NordVPN")
        XCTAssertEqual(AgentExecutor.matchInstalledApp(named: "chat gpt", in: catalog)?.name, "ChatGPT")
        XCTAssertEqual(AgentExecutor.matchInstalledApp(named: "one note", in: catalog)?.name, "Microsoft OneNote")
        XCTAssertEqual(AgentExecutor.matchInstalledApp(named: "teams", in: catalog)?.name, "Microsoft Teams")
        XCTAssertEqual(AgentExecutor.matchInstalledApp(named: "zoom", in: catalog)?.name, "zoom.us")
        XCTAssertEqual(AgentExecutor.matchInstalledApp(named: "appstore", in: catalog)?.name, "App Store")
        XCTAssertEqual(AgentExecutor.matchInstalledApp(named: "app store", in: catalog)?.name, "App Store")
        XCTAssertEqual(AgentExecutor.matchInstalledApp(named: "quick time", in: catalog)?.name, "QuickTime Player")
        XCTAssertEqual(AgentExecutor.matchInstalledApp(named: "notes", in: catalog)?.name, "Notes")

        // Strict mode does not guess phonetic mishearings so on-screen AX labels can match first.
        XCTAssertNil(AgentExecutor.matchInstalledApp(named: "its bend", in: catalog, allowFuzzy: false))
        XCTAssertNil(AgentExecutor.matchInstalledApp(named: "its bent", in: catalog, allowFuzzy: false))

        // 2. Phonetic & typo-tolerant fuzzy matches for ASR mishearings (allowFuzzy: true).
        XCTAssertEqual(AgentExecutor.phoneticKey("ItsPaint"), AgentExecutor.phoneticKey("its bend"))
        XCTAssertEqual(AgentExecutor.phoneticKey("ItsPaint"), AgentExecutor.phoneticKey("its bent"))
        XCTAssertEqual(AgentExecutor.matchInstalledApp(named: "its bend", in: catalog, allowFuzzy: true)?.name, "ItsPaint")
        XCTAssertEqual(AgentExecutor.matchInstalledApp(named: "its bent", in: catalog, allowFuzzy: true)?.name, "ItsPaint")
        XCTAssertEqual(AgentExecutor.matchInstalledApp(named: "it's pant", in: catalog, allowFuzzy: true)?.name, "ItsPaint")
        XCTAssertEqual(AgentExecutor.matchInstalledApp(named: "north vpn", in: catalog, allowFuzzy: true)?.name, "NordVPN")
        XCTAssertEqual(AgentExecutor.matchInstalledApp(named: "one thrive", in: catalog, allowFuzzy: true)?.name, "OneDrive")
        XCTAssertEqual(AgentExecutor.matchInstalledApp(named: "anghamie", in: catalog, allowFuzzy: true)?.name, "Anghami")
        XCTAssertEqual(AgentExecutor.matchInstalledApp(named: "spotfy", in: catalog, allowFuzzy: true)?.name, "Spotify")

        // 3. Strict negative, ambiguity, and security blocklist checks.
        for rejected in [
            "auto", "bend", "bent", "new mail", "first video", "this tab", "its best",
            "player", "client", "Terminal", "termenal", "System Settings", "system setting",
            "key chain", "pass words", "Anees", "activity moniter"
        ] {
            XCTAssertNil(AgentExecutor.matchInstalledApp(named: rejected, in: catalog, allowFuzzy: true), rejected)
        }
        let ambiguous = [entry("NotePad"), entry("NotePod")]
        XCTAssertNil(AgentExecutor.matchInstalledApp(named: "note pud", in: ambiguous, allowFuzzy: true))

        // 4. Fast-path routing & window action grammar polish.
        let exactItsPaint = try XCTUnwrap(AgentFastPath.parse(
            "Open its paint.",
            resolveInstalledApp: { AgentExecutor.matchInstalledApp(named: $0, in: catalog, allowFuzzy: false)?.name }
        ))
        XCTAssertEqual(exactItsPaint.action, .openApp(name: "ItsPaint"))
        XCTAssertEqual(exactItsPaint.thought, "Opening ItsPaint")

        let fuzzyItsBend = try XCTUnwrap(AgentFastPath.parseFuzzyAppOpen(
            "Open its bend.",
            resolveInstalledApp: { AgentExecutor.matchInstalledApp(named: $0, in: catalog, allowFuzzy: true)?.name }
        ))
        XCTAssertEqual(fuzzyItsBend.action, .openApp(name: "ItsPaint"))

        let fuzzyItsBent = try XCTUnwrap(AgentFastPath.parseFuzzyAppOpen(
            "Open its bent.",
            resolveInstalledApp: { AgentExecutor.matchInstalledApp(named: $0, in: catalog, allowFuzzy: true)?.name }
        ))
        XCTAssertEqual(fuzzyItsBent.action, .openApp(name: "ItsPaint"))

        let fuzzyArabic = try XCTUnwrap(AgentFastPath.parseFuzzyAppOpen(
            "افتح its bent",
            resolveInstalledApp: { AgentExecutor.matchInstalledApp(named: $0, in: catalog, allowFuzzy: true)?.name }
        ))
        XCTAssertEqual(fuzzyArabic.action, .openApp(name: "ItsPaint"))

        XCTAssertNil(AgentFastPath.parseFuzzyAppOpen(
            "Open its bend and draw a triangle",
            resolveInstalledApp: { AgentExecutor.matchInstalledApp(named: $0, in: catalog, allowFuzzy: true)?.name }
        ))
        XCTAssertNil(AgentFastPath.parseFuzzyAppOpen(
            "Open termenal",
            resolveInstalledApp: { AgentExecutor.matchInstalledApp(named: $0, in: catalog, allowFuzzy: true)?.name }
        ))

        let minTeams = try XCTUnwrap(AgentFastPath.parse("Minimize Teams."))
        XCTAssertEqual(minTeams.thought, "Minimizing Teams")

        // 5. Parser resilience for real failure patterns captured in voice telemetry logs.
        let askWithText = try XCTUnwrap(AgentStep.parse(#"{"action":"ask_user","text":"I'm not sure what 'its bent' refers to. Could you clarify?"}"#))
        XCTAssertEqual(askWithText.action, .askUser(question: "I'm not sure what 'its bent' refers to. Could you clarify?"))

        let diagramAsDrag = try XCTUnwrap(AgentStep.parse(#"{"action":"draw_diagram","from_x":400,"from_y":300,"to_x":600,"to_y":500}"#))
        XCTAssertEqual(diagramAsDrag.action, .drag(fromX: 400, fromY: 300, toX: 600, toY: 500))

        let planDiagramAsDrag = AgentStep.parsePlan(#"{"steps":[{"action":"draw_diagram","element_id":null,"from_x":300,"from_y":400,"to_x":450,"to_y":250}]}"#)
        XCTAssertEqual(planDiagramAsDrag.map(\.action), [.drag(fromX: 300, fromY: 400, toX: 450, toY: 250)])

        let arrayPairClick = try XCTUnwrap(AgentStep.parse(#"{"action":"click","x":[82,152],"y":[152]}"#))
        XCTAssertEqual(arrayPairClick.action, .click(x: 82, y: 152, button: .left, clicks: 1))

        XCTAssertTrue(AgentStep.parseFailureHint(#"{"action":"left_click","coordinates":[null,null]}"#).contains("never null"))
        XCTAssertTrue(AgentStep.parseFailureHint(#"{"action":"draw_diagram","from_x":400}"#).contains("drag"))

        // 6. Window visibility check, File->New menu filter, and post-open visibility recovery fast-path.
        let pid: pid_t = 4242
        let visibleWin: [String: Any] = [
            kCGWindowOwnerPID as String: pid,
            kCGWindowLayer as String: 0,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: ["X": 100, "Y": 100, "Width": 900, "Height": 700] as NSDictionary
        ]
        let tinyStatusBarItem: [String: Any] = [
            kCGWindowOwnerPID as String: pid,
            kCGWindowLayer as String: 25,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: ["X": 1200, "Y": 0, "Width": 28, "Height": 24] as NSDictionary
        ]
        let transparentWindow: [String: Any] = [
            kCGWindowOwnerPID as String: pid,
            kCGWindowLayer as String: 0,
            kCGWindowAlpha as String: 0.0,
            kCGWindowBounds as String: ["X": 100, "Y": 100, "Width": 900, "Height": 700] as NSDictionary
        ]
        XCTAssertTrue(AgentExecutor.hasVisibleOnScreenWindow(inWindowList: [tinyStatusBarItem, visibleWin], pid: pid))
        XCTAssertFalse(AgentExecutor.hasVisibleOnScreenWindow(inWindowList: [tinyStatusBarItem, transparentWindow], pid: pid))
        XCTAssertFalse(AgentExecutor.hasVisibleOnScreenWindow(inWindowList: [visibleWin], pid: 9999))

        XCTAssertTrue(AgentExecutor.isNewWindowMenuTitle("New"))
        XCTAssertTrue(AgentExecutor.isNewWindowMenuTitle("New Document…"))
        XCTAssertTrue(AgentExecutor.isNewWindowMenuTitle("New Drawing"))
        XCTAssertTrue(AgentExecutor.isNewWindowMenuTitle("New Window"))
        XCTAssertFalse(AgentExecutor.isNewWindowMenuTitle("New Tab"))
        XCTAssertFalse(AgentExecutor.isNewWindowMenuTitle("New Folder"))
        XCTAssertFalse(AgentExecutor.isNewWindowMenuTitle("New Private Window"))

        let resolveCatalog: (String) -> String? = {
            AgentExecutor.matchInstalledApp(named: $0, in: catalog, allowFuzzy: false)?.name
        }
        let bringBack = try XCTUnwrap(AgentFastPath.parseBringBackLastApp(
            "I can't see it on the screen.",
            recentContext: ["Open its paint. => Opened ItsPaint."],
            resolveInstalledApp: resolveCatalog
        ))
        XCTAssertEqual(bringBack.action, .openApp(name: "ItsPaint"))
        XCTAssertEqual(AgentFastPath.parseBringBackLastApp(
            "It's not visible",
            recentContext: ["Open its paint. => Opened ItsPaint."],
            resolveInstalledApp: resolveCatalog
        )?.action, .openApp(name: "ItsPaint"))
        XCTAssertNil(AgentFastPath.parseBringBackLastApp(
            "I can't see it on the screen.",
            recentContext: ["Open YouTube => Opened www.youtube.com."],
            resolveInstalledApp: resolveCatalog
        ))
        XCTAssertNil(AgentFastPath.parseBringBackLastApp(
            "I can't see it on the screen.",
            recentContext: ["Open Apple video => Clicking “Apple video”"],
            resolveInstalledApp: resolveCatalog
        ))

        // 7. DesktopStream drops oldest system-audio chunks under backpressure and ignores transient blank/suspended frames.
        let fmt = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        var buffers: [AVAudioPCMBuffer] = []
        var totalFrames = 0
        for idx in 0..<5 {
            let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 8_000))
            buf.frameLength = 8_000
            buf.floatChannelData?[0][0] = Float(idx)
            buffers.append(buf)
            totalFrames += Int(buf.frameLength)
            DesktopStream.trimAudioQueue(&buffers, totalFrames: &totalFrames, maxFrames: 24_000, maxBuffers: 4)
        }
        XCTAssertEqual(buffers.count, 3)
        XCTAssertEqual(totalFrames, 24_000)
        XCTAssertEqual(buffers.first?.floatChannelData?[0][0], 2)
        XCTAssertEqual(buffers.last?.floatChannelData?[0][0], 4)

        XCTAssertTrue(DesktopStream.shouldIgnoreFrameStatus(.idle, hasImageBuffer: false))
        XCTAssertTrue(DesktopStream.shouldIgnoreFrameStatus(.blank, hasImageBuffer: false))
        XCTAssertTrue(DesktopStream.shouldIgnoreFrameStatus(.suspended, hasImageBuffer: false))
        XCTAssertTrue(DesktopStream.shouldIgnoreFrameStatus(.started, hasImageBuffer: false))
        XCTAssertFalse(DesktopStream.shouldIgnoreFrameStatus(.complete, hasImageBuffer: true))
        XCTAssertFalse(DesktopStream.shouldIgnoreFrameStatus(.stopped, hasImageBuffer: false))
    }

    func testPaintCanvasVerificationDragGuardsParserAndTrailingStopListening() async throws {
        // 1. Parser accepts `app_name`/`application` for open_app, `x1/y1/x2/y2` for drag,
        // `draw_line`/`draw_stroke` aliases, and gives targeted draw_box overlay vs canvas drag hints.
        let openAppName = try XCTUnwrap(AgentStep.parse(#"{"action":"open_app","app_name":"ItsPaint"}"#))
        XCTAssertEqual(openAppName.action, .openApp(name: "ItsPaint"))
        let openApplication = try XCTUnwrap(AgentStep.parse(#"{"action":"open_app","application":"ItsPaint"}"#))
        XCTAssertEqual(openApplication.action, .openApp(name: "ItsPaint"))
        let dragX1X2 = try XCTUnwrap(AgentStep.parse(#"{"action":"drag","x1":350,"y1":400,"x2":400,"y2":300}"#))
        XCTAssertEqual(dragX1X2.action, .drag(fromX: 350, fromY: 400, toX: 400, toY: 300))
        let drawLine = try XCTUnwrap(AgentStep.parse(#"{"action":"draw_line","from_x":350,"from_y":400,"to_x":400,"to_y":300}"#))
        XCTAssertEqual(drawLine.action, .drag(fromX: 350, fromY: 400, toX: 400, toY: 300))
        let boxHint = AgentStep.parseFailureHint(#"{"action":"draw_box","from_x":300,"from_y":300,"to_x":500,"to_y":500,"fill":null}"#)
        XCTAssertTrue(boxHint.contains("overlay"))
        XCTAssertTrue(boxHint.contains("drag"))

        // 2. AgentPlanGuard strips pre-bundled `done` after `drag` while keeping multi-drag batches intact.
        let pyramidPlan = AgentStep.parsePlan(#"{"steps":[{"action":"drag","from_x":400,"from_y":300,"to_x":450,"to_y":400},{"action":"drag","from_x":450,"from_y":400,"to_x":350,"to_y":400},{"action":"done","summary":"draw the pyramids"}]}"#)
        XCTAssertEqual(pyramidPlan.count, 3)
        let sanitizedPyramid = AgentPlanGuard.sanitizePlan(pyramidPlan, goal: "Draw the pyramids.")
        XCTAssertEqual(sanitizedPyramid.count, 2)
        XCTAssertEqual(sanitizedPyramid[0].action, .drag(fromX: 400, fromY: 300, toX: 450, toY: 400))
        XCTAssertEqual(sanitizedPyramid[1].action, .drag(fromX: 450, fromY: 400, toX: 350, toY: 400))

        // 3. Paint/canvas app detection, high-detail vision escalation, and paint-specific prompt guidance.
        XCTAssertTrue(AgentPromptBuilder.isPaintOrCanvasApp("ItsPaint"))
        XCTAssertFalse(AgentPromptBuilder.isPaintOrCanvasApp("draw.io"))
        XCTAssertTrue(AgentPromptBuilder.needsHighDetailVision(goal: "Draw the pyramids.", frontApp: "ItsPaint"))
        XCTAssertTrue(AgentPromptBuilder.needsHighDetailVision(goal: "Erase it again.", frontApp: "ItsPaint"))
        XCTAssertFalse(AgentPromptBuilder.needsHighDetailVision(goal: "Open settings", frontApp: "Safari"))
        let drawPrompt = AgentPromptBuilder.prompt(goal: "Draw the pyramids.", frontApp: "ItsPaint", step: 1, maxSteps: 25, history: [])
        XCTAssertTrue(drawPrompt.contains("Paint canvas:"))
        XCTAssertTrue(drawPrompt.contains("never draw_box"))
        let erasePrompt = AgentPromptBuilder.prompt(goal: "Erase the pyramid.", frontApp: "ItsPaint", step: 1, maxSteps: 25, history: [])
        XCTAssertTrue(erasePrompt.contains("Paint canvas erase:"))
        XCTAssertTrue(erasePrompt.contains("command"))

        // 4. Trailing "stop listening" clause stops hands-free reliably without breaking embedded rejections.
        XCTAssertEqual(SpokenCommand.parse("It's not done. Thank you. Please stop listening."), .stopListening)
        XCTAssertEqual(SpokenCommand.parse("Okay, thank you, stop listening."), .stopListening)
        XCTAssertEqual(SpokenCommand.parse("خلاص شكراً، توقف عن الاستماع"), .stopListening)
        XCTAssertNil(SpokenCommand.parse("Stop listening now and send"))
        XCTAssertNil(SpokenCommand.parse("Don't stop listening."))
        XCTAssertNil(SpokenCommand.parse("No, don't stop listening."))
        XCTAssertNil(SpokenCommand.parse("Say: stop listening"))
        XCTAssertNil(SpokenCommand.parse("“Stop listening.”"))

        // 5. DesktopChange.dragRegionUnchanged distinguishes a real stroke/erase from a missed drag.
        func makeCanvasImage(drawTriangle: Bool) throws -> CGImage {
            let img = NSImage(size: NSSize(width: 400, height: 300), flipped: true) { rect in
                NSColor.white.setFill()
                rect.fill()
                if drawTriangle {
                    NSColor.black.setStroke()
                    let path = NSBezierPath()
                    path.lineWidth = 2
                    path.move(to: NSPoint(x: 160, y: 90))   // (400, 300)
                    path.line(to: NSPoint(x: 180, y: 120))  // (450, 400)
                    path.line(to: NSPoint(x: 140, y: 120))  // (350, 400)
                    path.stroke()
                }
                return true
            }
            var r = NSRect(origin: .zero, size: img.size)
            return try XCTUnwrap(img.cgImage(forProposedRect: &r, context: nil, hints: nil))
        }
        let blankImg = try makeCanvasImage(drawTriangle: false)
        let triImg = try makeCanvasImage(drawTriangle: true)
        let fBlank1 = DesktopFrame(display: CGMainDisplayID(), image: blankImg)
        let fBlank2 = DesktopFrame(display: CGMainDisplayID(), image: blankImg)
        let fTri = DesktopFrame(display: CGMainDisplayID(), image: triImg)
        XCTAssertTrue(DesktopChange.dragRegionUnchanged(fBlank1, fBlank2, fromX: 350, fromY: 300, toX: 450, toY: 300))
        XCTAssertFalse(DesktopChange.dragRegionUnchanged(fBlank1, fTri, fromX: 400, fromY: 300, toX: 450, toY: 400))

        // 6. End-to-end: `done` emitted immediately after `click_oscillation` is downgraded to Sent (unverified),
        // never falsely stamped Verified.
        final class OscillationThenDoneProvider: NSObject, AneesVoiceProvider {
            var step = 0
            func unavailableReason(_ model: String, mode: String) -> String? { nil }
            func generate(_ text: String, model: String, mode: String, prior: Data,
                          update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                done(Data(), nil)
            }
            func projectLiveFrame(_ rgb: Data, width: Int, height: Int, stamp: String, done: @escaping (String?) -> Void) {
                done(nil)
            }
            func generateLiveAgent(_ text: String, model: String, mode: String, stamp: String, ocr: String,
                                   update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                step += 1
                let reply: String
                switch step {
                case 1: reply = #"{"action":"click","x":82,"y":188}"#
                case 2: reply = #"{"action":"click","x":400,"y":300}"#
                case 3: reply = #"{"action":"click","x":82,"y":188}"#
                default: reply = #"{"action":"done","summary":"Done"}"#
                }
                update(reply)
                done(Data(), nil)
            }
            func cancelGeneration() {}
        }

        let oscSettings = CopilotSettings(defaults: UserDefaults(suiteName: "test-osc-\(UUID().uuidString)")!)
        oscSettings.actionSpeed = .fast
        let oscSession = VoiceSession(provider: OscillationThenDoneProvider(), model: "qwen.q4", mode: "Hybrid", settings: oscSettings, close: {})
        oscSession.muted = true
        oscSession.startLiveStream = { desk in
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: triImg), labels: [
                DesktopLabel(text: "Pencil", x: 82, y: 188, role: "button")
            ])
        }
        oscSession.executeAgentAction = { action, _, _ in action.title }
        oscSession.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        for _ in 0..<25 where oscSession.phase != .idle { try await Task.sleep(for: .milliseconds(20)) }
        oscSession.submitDesktopText("But I still can see the drawn pyramid.")
        for _ in 0..<200 where oscSession.phase != .idle { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(oscSession.lastActionOutcome?.tag, "Sent (unverified)")
        oscSession.end()

        // 7. End-to-end: missed drag with no canvas change (`drag_no_screen_change`) followed by `done`
        // is downgraded to Sent (unverified), and repeating Drag -> Click -> Drag stops as a loop.
        final class MissedDragCycleProvider: NSObject, AneesVoiceProvider {
            var step = 0
            func unavailableReason(_ model: String, mode: String) -> String? { nil }
            func generate(_ text: String, model: String, mode: String, prior: Data,
                          update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                done(Data(), nil)
            }
            func projectLiveFrame(_ rgb: Data, width: Int, height: Int, stamp: String, done: @escaping (String?) -> Void) {
                done(nil)
            }
            func generateLiveAgent(_ text: String, model: String, mode: String, stamp: String, ocr: String,
                                   update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                step += 1
                let reply: String
                switch step {
                case 1: reply = #"{"action":"click","x":82,"y":224}"#
                case 2: reply = #"{"action":"drag","from_x":350,"from_y":300,"to_x":450,"to_y":300}"#
                case 3: reply = #"{"steps":[{"action":"click","x":82,"y":224},{"action":"drag","from_x":350,"from_y":300,"to_x":450,"to_y":300},{"action":"done","summary":"Erased the pyramid"}]}"#
                default: reply = #"{"action":"drag","from_x":350,"from_y":300,"to_x":450,"to_y":300}"#
                }
                update(reply)
                done(Data(), nil)
            }
            func cancelGeneration() {}
        }

        let dragSettings = CopilotSettings(defaults: UserDefaults(suiteName: "test-drag-\(UUID().uuidString)")!)
        dragSettings.actionSpeed = .fast
        let dragSession = VoiceSession(provider: MissedDragCycleProvider(), model: "qwen.q4", mode: "Hybrid", settings: dragSettings, close: {})
        dragSession.muted = true
        var activeDesk: LiveDesktop?
        dragSession.startLiveStream = { desk in
            activeDesk = desk
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: triImg), labels: [
                DesktopLabel(text: "Eraser", x: 82, y: 224, role: "button")
            ])
            // Increment liveFrameCount > 1 so post-drag pixel check activates
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: triImg), labels: [
                DesktopLabel(text: "Eraser", x: 82, y: 224, role: "button")
            ])
        }
        dragSession.executeAgentAction = { action, _, _ in
            // Simulate a fresh captured frame where the pyramid is still untouched (unchanged canvas)
            activeDesk?.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: triImg), labels: [
                DesktopLabel(text: "Eraser", x: 82, y: 224, role: "button")
            ])
            return action.title
        }
        dragSession.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        for _ in 0..<25 where dragSession.phase != .idle { try await Task.sleep(for: .milliseconds(20)) }
        dragSession.submitDesktopText("Can you try to erase the pyramid again?")
        for _ in 0..<250 where dragSession.phase != .idle { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(dragSession.lastActionOutcome?.tag, "Sent (unverified)")
        dragSession.end()
    }

    func testPaintSkillOptimizationsCanvasShapesClearFastPathSalvageAndCycleGuard() async throws {
        // 1. CanvasShape segments, canvas_shapes & select_tool parsing, and truncated batch salvage.
        let shapesStep = try XCTUnwrap(AgentStep.parse(#"{"action":"canvas_shapes","clear":true,"tool":"line","shapes":[{"kind":"pyramid","x":80,"y":180,"width":220,"height":320},{"kind":"rectangle","x":400,"y":200,"width":180,"height":140},{"kind":"circle","cx":760,"cy":320,"r":80}]}"#))
        guard case .drawCanvasShapes(let parsedShapes, let clearFirst, let toolName) = shapesStep.action else {
            return XCTFail("Expected drawCanvasShapes")
        }
        XCTAssertTrue(clearFirst)
        XCTAssertEqual(toolName, "line")
        XCTAssertEqual(parsedShapes.count, 3)
        XCTAssertEqual(parsedShapes[0].segments().count, 3)
        XCTAssertEqual(parsedShapes[0].segments().first?.0, parsedShapes[0].segments().last?.1) // closed triangle
        XCTAssertEqual(parsedShapes[1].segments().count, 4)
        XCTAssertEqual(parsedShapes[2].segments().count, 36)

        let toolStep = try XCTUnwrap(AgentStep.parse(#"{"action":"select_tool","tool":"Pencil Tool"}"#))
        XCTAssertEqual(toolStep.action, .selectTool(name: "pencil"))

        // Salvage complete leading steps from truncated model JSON batches (matching real log parse errors).
        let truncatedBatch = #"{"steps":[{"action":"click","x":20,"y":211},{"action":"drag","start_x":100,"start_y":10"#
        let salvagedSteps = AgentStep.parsePlan(truncatedBatch)
        XCTAssertEqual(salvagedSteps.count, 1)
        XCTAssertEqual(salvagedSteps[0].action, .click(x: 20, y: 211, button: .left, clicks: 1))

        let truncatedShapes = #"{"action":"canvas_shapes","clear":true,"shapes":[{"kind":"pyramid","x":80,"y":180,"width":200,"height":280},{"kind":"pyramid","x":360,"y":18"#
        let salvagedShapes = AgentStep.parsePlan(truncatedShapes)
        XCTAssertEqual(salvagedShapes.count, 1)
        if case .drawCanvasShapes(let s, let c, _) = salvagedShapes[0].action {
            XCTAssertTrue(c)
            XCTAssertEqual(s.count, 1)
        } else {
            XCTFail("Expected salvaged canvas_shapes")
        }

        // 2. DesktopArea.clampedPoint clamps boundary coordinates instead of throwing.
        let area = try DesktopArea(
            bounds: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            visible: CGRect(x: 0, y: 0, width: 1600, height: 968)
        )
        XCTAssertThrowsError(try area.point(x: 1000, y: 500))
        XCTAssertThrowsError(try area.point(x: 1, y: 1))
        let clampedRight = area.clampedPoint(x: 1000, y: 500, inset: 4)
        XCTAssertTrue(clampedRight.clamped)
        XCTAssertTrue(area.usable.contains(clampedRight.point))
        let clampedCorner = area.clampedPoint(x: 1, y: 1, inset: 4)
        XCTAssertTrue(clampedCorner.clamped)
        XCTAssertTrue(area.usable.contains(clampedCorner.point))

        // 3. Paint canvas bounds inference, thin 1-px ink detection, and PaintToolResolver.
        let toolbarLabels = [
            DesktopLabel(text: "Line", x: 20, y: 78, rect: CGRect(x: 0.008, y: 0.06, width: 0.028, height: 0.036), role: "button", value: "1"),
            DesktopLabel(text: "Brush", x: 20, y: 120, rect: CGRect(x: 0.008, y: 0.10, width: 0.028, height: 0.036), role: "button"),
            DesktopLabel(text: "Pencil", x: 20, y: 162, rect: CGRect(x: 0.008, y: 0.14, width: 0.028, height: 0.036), role: "button"),
            DesktopLabel(text: "Eraser", x: 20, y: 211, rect: CGRect(x: 0.008, y: 0.19, width: 0.028, height: 0.036), role: "button"),
            DesktopLabel(text: "98%", x: 590, y: 25, rect: CGRect(x: 0.56, y: 0.01, width: 0.05, height: 0.03), role: "button")
        ]
        let inferredBounds = DesktopChange.inferPaintCanvasBounds(labels: toolbarLabels)
        XCTAssertGreaterThanOrEqual(inferredBounds.minX, 45)
        XCTAssertLessThanOrEqual(inferredBounds.minX, 100)
        XCTAssertGreaterThanOrEqual(inferredBounds.minY, 55)
        let resolvedLine = try XCTUnwrap(PaintToolResolver.resolve(tool: "line", in: toolbarLabels))
        XCTAssertEqual(resolvedLine.canonical, "line")
        XCTAssertTrue(resolvedLine.alreadySelected)
        let resolvedEraser = try XCTUnwrap(PaintToolResolver.resolve(tool: "eraser", in: toolbarLabels))
        XCTAssertEqual(resolvedEraser.label.x, 20)
        XCTAssertEqual(resolvedEraser.label.y, 211)
        XCTAssertFalse(resolvedEraser.alreadySelected)

        func makeThinCanvas(withStroke: Bool) throws -> CGImage {
            let img = NSImage(size: NSSize(width: 800, height: 500), flipped: true) { rect in
                NSColor.white.setFill()
                rect.fill()
                if withStroke {
                    NSColor.black.setStroke()
                    let path = NSBezierPath()
                    path.lineWidth = 1.0
                    path.move(to: NSPoint(x: 200, y: 120))
                    path.line(to: NSPoint(x: 280, y: 280))
                    path.line(to: NSPoint(x: 120, y: 280))
                    path.close()
                    path.stroke()
                }
                return true
            }
            var r = NSRect(origin: .zero, size: img.size)
            return try XCTUnwrap(img.cgImage(forProposedRect: &r, context: nil, hints: nil))
        }
        let blankFrame = DesktopFrame(display: CGMainDisplayID(), image: try makeThinCanvas(withStroke: false))
        let drawnFrame = DesktopFrame(display: CGMainDisplayID(), image: try makeThinCanvas(withStroke: true))
        XCTAssertFalse(DesktopChange.canvasHasInk(blankFrame, bounds: inferredBounds))
        XCTAssertTrue(DesktopChange.canvasHasInk(drawnFrame, bounds: inferredBounds))
        XCTAssertTrue(DesktopChange.regionChanged(blankFrame, drawnFrame, minX: 100, minY: 150, maxX: 400, maxY: 600))
        XCTAssertFalse(DesktopChange.regionChanged(blankFrame, DesktopFrame(display: CGMainDisplayID(), image: blankFrame.image),
                                                   minX: 100, minY: 150, maxX: 400, maxY: 600))

        // 4. PaintCanvasPlan clear-only, compound clear-before-draw, and counted shapes layout.
        XCTAssertTrue(PaintCanvasPlan.matchesClearCanvasOnly("Clear the screen.", frontApp: "ItsPaint"))
        XCTAssertTrue(PaintCanvasPlan.matchesClearCanvasOnly("Okay, please erase the canvas again.", frontApp: "ItsPaint"))
        XCTAssertTrue(PaintCanvasPlan.matchesClearCanvasOnly("امسح الشاشة", frontApp: "ItsPaint"))
        XCTAssertFalse(PaintCanvasPlan.matchesClearCanvasOnly("Clear the screen.", frontApp: "Safari"))
        XCTAssertFalse(PaintCanvasPlan.matchesClearCanvasOnly("Can you try to erase the pyramid again?", frontApp: "ItsPaint"))
        XCTAssertFalse(PaintCanvasPlan.matchesClearCanvasOnly("Erase the screen and start drawing the pyramids again.", frontApp: "ItsPaint"))
        XCTAssertTrue(PaintCanvasPlan.wantsClearBeforeDraw("Okay, I need you to start from the left, from the beginning. So to do this, you have to erase the screen and start drawing the pyramids again.", frontApp: "ItsPaint"))

        let countedStep = try XCTUnwrap(PaintCanvasPlan.parseCountedShapes("Draw 3 pyramids from the left.", frontApp: "ItsPaint"))
        if case .drawCanvasShapes(let shapes, let clear, _) = countedStep.action {
            XCTAssertFalse(clear)
            XCTAssertEqual(shapes.count, 3)
            XCTAssertLessThan(shapes[0].x, shapes[1].x)
            XCTAssertLessThan(shapes[1].x, shapes[2].x)
        } else {
            XCTFail("Expected 3 deterministic pyramids")
        }
        XCTAssertNil(PaintCanvasPlan.parseCountedShapes("Draw a house with a sun.", frontApp: "ItsPaint"))

        // 5. Generalized A→B→A→B cycle detector & fast stroke trajectory & paint prompt canvas memory.
        XCTAssertEqual(AgentPlanGuard.repeatingCycleLength(history: ["Press command+a", "Press backspace", "Press command+a"], next: "Press backspace"), 2)
        XCTAssertNil(AgentPlanGuard.repeatingCycleLength(history: ["Press command+a", "Press backspace"], next: "Press command+a"))
        XCTAssertEqual(AgentPlanGuard.repeatingCycleLength(history: ["A", "B", "C", "A", "B"], next: "C"), 3)
        let fastStroke = AgentExecutor.paintStrokeTrajectory(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 600, y: 500), speed: .balanced)
        let normalMove = AgentExecutor.mouseTrajectory(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 600, y: 500), speed: .balanced)
        XCTAssertLessThan(fastStroke.count, normalMove.count)

        var canvasState = PaintCanvasState()
        canvasState.bounds = inferredBounds
        canvasState.activeTool = "line"
        canvasState.recordShapes([CanvasShape(kind: "pyramid", x: 80, y: 180, width: 200, height: 280)])
        let paintPrompt = AgentPromptBuilder.prompt(
            goal: "Continue drawing pyramids",
            frontApp: "ItsPaint",
            step: 5, maxSteps: 25,
            history: ["s1", "s2", "s3", "s4", "s5"],
            canvasSummary: canvasState.promptLine()
        )
        XCTAssertTrue(paintPrompt.contains("Canvas: bounds="))
        XCTAssertTrue(paintPrompt.contains("canvas_shapes"))
        XCTAssertTrue(paintPrompt.contains("s1")) // 6-step history window retained in paint apps

        // 6. End-to-end: "Clear the screen." in ItsPaint runs fast_plan with 0 model calls and verifies blank pixels.
        final class ZeroCallProvider: NSObject, AneesVoiceProvider {
            var calls = 0
            func unavailableReason(_ model: String, mode: String) -> String? { nil }
            func generate(_ text: String, model: String, mode: String, prior: Data,
                          update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                calls += 1; done(Data(), nil)
            }
            func generateLiveAgent(_ text: String, model: String, mode: String, stamp: String, ocr: String,
                                   update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                calls += 1; update(#"{"action":"done","summary":"ok"}"#); done(Data(), nil)
            }
            func cancelGeneration() {}
        }
        let clearProvider = ZeroCallProvider()
        let clearSettings = CopilotSettings(defaults: UserDefaults(suiteName: "test-paint-clear-\(UUID().uuidString)")!)
        clearSettings.actionSpeed = .fast
        let clearSession = VoiceSession(provider: clearProvider, model: "qwen.q4", mode: "Hybrid", settings: clearSettings, close: {})
        clearSession.muted = true
        clearSession.overrideFrontAppName = "ItsPaint"
        var clearDesk: LiveDesktop?
        var clearExecuted: [AgentAction] = []
        clearSession.startLiveStream = { desk in
            clearDesk = desk
            desk.injectTestFrame(drawnFrame, labels: toolbarLabels)
            desk.injectTestFrame(drawnFrame, labels: toolbarLabels)
        }
        clearSession.executeAgentAction = { action, _, _ in
            clearExecuted.append(action)
            if case .key(let name) = action, name == "backspace" {
                clearDesk?.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: blankFrame.image), labels: toolbarLabels)
            }
            return action.title
        }
        clearSession.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        for _ in 0..<25 where clearSession.phase != .idle { try await Task.sleep(for: .milliseconds(20)) }
        clearSession.submitDesktopText("Clear the screen.")
        for _ in 0..<120 where clearSession.phase != .idle { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(clearProvider.calls, 0)
        XCTAssertEqual(clearExecuted, [.hotkey(modifiers: ["command"], key: "a"), .key(name: "backspace"), .selectTool(name: "line")])
        XCTAssertEqual(clearSession.lastActionOutcome, .verified("Cleared the canvas."))
        clearSession.end()

        // 7. End-to-end: compound "Erase the screen and start drawing the pyramids again." pre-clears
        // and finishes in 1 single canvas_shapes model call with pixel verification.
        final class OneShotPyramidsProvider: NSObject, AneesVoiceProvider {
            var calls = 0
            var seenPrompts: [String] = []
            func unavailableReason(_ model: String, mode: String) -> String? { nil }
            func generate(_ text: String, model: String, mode: String, prior: Data,
                          update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                done(Data(), nil)
            }
            func projectLiveFrame(_ rgb: Data, width: Int, height: Int, stamp: String, done: @escaping (String?) -> Void) {
                done(nil)
            }
            func generateLiveAgent(_ text: String, model: String, mode: String, stamp: String, ocr: String,
                                   update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                calls += 1
                seenPrompts.append(text)
                update(#"{"action":"canvas_shapes","shapes":[{"kind":"pyramid","x":80,"y":180,"width":220,"height":300},{"kind":"pyramid","x":380,"y":180,"width":220,"height":300},{"kind":"pyramid","x":680,"y":180,"width":220,"height":300}]}"#)
                done(Data(), nil)
            }
            func cancelGeneration() {}
        }
        let pyrProvider = OneShotPyramidsProvider()
        let pyrSettings = CopilotSettings(defaults: UserDefaults(suiteName: "test-paint-pyr-\(UUID().uuidString)")!)
        pyrSettings.actionSpeed = .fast
        let pyrSession = VoiceSession(provider: pyrProvider, model: "qwen.q4", mode: "Hybrid", settings: pyrSettings, close: {})
        pyrSession.muted = true
        pyrSession.overrideFrontAppName = "ItsPaint"
        var pyrDesk: LiveDesktop?
        var pyrActions: [AgentAction] = []
        pyrSession.startLiveStream = { desk in
            pyrDesk = desk
            desk.injectTestFrame(drawnFrame, labels: toolbarLabels)
            desk.injectTestFrame(drawnFrame, labels: toolbarLabels)
        }
        pyrSession.executeAgentAction = { action, _, _ in
            pyrActions.append(action)
            switch action {
            case .key(let k) where k == "backspace":
                pyrDesk?.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: blankFrame.image), labels: toolbarLabels)
            case .drawCanvasShapes:
                pyrDesk?.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: drawnFrame.image), labels: toolbarLabels)
                return "Drew 3 pyramids (9 strokes)."
            default:
                break
            }
            return action.title
        }
        pyrSession.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        for _ in 0..<25 where pyrSession.phase != .idle { try await Task.sleep(for: .milliseconds(20)) }
        pyrSession.submitDesktopText("Erase the screen and start drawing the pyramids again.")
        for _ in 0..<150 where pyrSession.phase != .idle { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(pyrProvider.calls, 1)
        XCTAssertTrue(pyrProvider.seenPrompts.first?.contains("blank=yes") == true)
        XCTAssertEqual(pyrSession.lastActionOutcome, .verified("Drew 3 pyramids (9 strokes)."))
        XCTAssertTrue(pyrActions.contains { if case .drawCanvasShapes(let s, _, _) = $0 { return s.count == 3 }; return false })
        pyrSession.end()

        // 8. End-to-end: A→B→A→B hotkey/key loop stops cleanly via repeated_action_cycle instead of hitting 25 steps.
        final class AlternatingLoopProvider: NSObject, AneesVoiceProvider {
            var calls = 0
            func unavailableReason(_ model: String, mode: String) -> String? { nil }
            func generate(_ text: String, model: String, mode: String, prior: Data,
                          update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                done(Data(), nil)
            }
            func projectLiveFrame(_ rgb: Data, width: Int, height: Int, stamp: String, done: @escaping (String?) -> Void) {
                done(nil)
            }
            func generateLiveAgent(_ text: String, model: String, mode: String, stamp: String, ocr: String,
                                   update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                calls += 1
                update(#"{"steps":[{"action":"hotkey","keys":["command","a"]},{"action":"key","key":"backspace"}]}"#)
                done(Data(), nil)
            }
            func cancelGeneration() {}
        }
        let loopProvider = AlternatingLoopProvider()
        let loopSettings = CopilotSettings(defaults: UserDefaults(suiteName: "test-alt-loop-\(UUID().uuidString)")!)
        loopSettings.actionSpeed = .fast
        let loopSession = VoiceSession(provider: loopProvider, model: "qwen.q4", mode: "Hybrid", settings: loopSettings, close: {})
        loopSession.muted = true
        loopSession.overrideFrontAppName = "ItsPaint"
        loopSession.startLiveStream = { desk in
            desk.injectTestFrame(blankFrame, labels: toolbarLabels)
        }
        loopSession.executeAgentAction = { action, _, _ in action.title }
        loopSession.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        for _ in 0..<25 where loopSession.phase != .idle { try await Task.sleep(for: .milliseconds(20)) }
        loopSession.submitDesktopText("Remove the stray corner mark.")
        for _ in 0..<150 where loopSession.phase != .idle { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertLessThanOrEqual(loopProvider.calls, 4)
        XCTAssertEqual(loopSession.lastActionOutcome?.tag, "Sent (unverified)")
        loopSession.end()
    }

    func testUniversalPaintSVGPathsOrganicPrimitivesWindowBoundsAndBlankCanvasFastDraw() async throws {
        // 1. SVG path tessellator handles M/L/H/V/Q/C/A/Z and relative commands cleanly.
        let stemPolys = SVGPathTessellator.tessellate("M500 370 Q485 570 500 800 M500 610 C430 560 400 600 500 640 Z")
        XCTAssertEqual(stemPolys.count, 2)
        XCTAssertGreaterThanOrEqual(stemPolys[0].count, 7)
        XCTAssertGreaterThanOrEqual(stemPolys[1].count, 9)

        let arcPolys = SVGPathTessellator.tessellate("M200 400 A100 100 0 1 1 400 400")
        XCTAssertEqual(arcPolys.count, 1)
        XCTAssertGreaterThanOrEqual(arcPolys[0].count, 7)

        // 2. Flower + arbitrary organic primitives + SVG paths + inline <svg> + auto-viewBox scaling.
        let flowerJSON = #"{"action":"canvas_shapes","tool":"pencil","shapes":[{"kind":"circle","cx":500,"cy":320,"r":48},{"kind":"petal","cx":500,"cy":320,"r":125,"count":6}],"paths":["M500 370 Q488 570 500 800","M500 610 Q420 560 400 605 Q450 645 500 610"]}"#
        let flowerStep = try XCTUnwrap(AgentStep.parse(flowerJSON))
        guard case .drawCanvasShapes(let flowerShapes, _, let flowerTool) = flowerStep.action else {
            return XCTFail("Expected drawCanvasShapes for flower")
        }
        XCTAssertEqual(flowerTool, "pencil")
        XCTAssertEqual(flowerShapes.count, 4)
        XCTAssertEqual(flowerShapes[1].polylines().count, 6) // 6 radial petals
        XCTAssertTrue(flowerShapes[1].prefersContinuousStroke)
        XCTAssertEqual(flowerShapes[2].polylines().count, 1)

        // Small 0..100 SVG icon coordinates auto-scale into the main canvas instead of drawing tiny in top-left.
        let tinySVGStep = try XCTUnwrap(AgentStep.parse(#"{"action":"canvas_shapes","svg":"<circle cx='50' cy='35' r='12'/><path d='M50 47 Q45 70 50 90'/>"}"#))
        if case .drawCanvasShapes(let scaledShapes, _, _) = tinySVGStep.action {
            XCTAssertGreaterThanOrEqual(scaledShapes.count, 2)
            let maxY = scaledShapes.map { $0.boundingBox().maxY }.max() ?? 0
            XCTAssertGreaterThan(maxY, 600)
        } else {
            XCTFail("Expected auto-scaled SVG shapes")
        }

        // Organic shapes produce valid smooth polylines.
        for organicKind in ["heart", "cloud", "crescent", "leaf", "arc", "smile", "arrow"] {
            let s = CanvasShape(kind: organicKind, x: 200, y: 200, width: 240, height: 220)
            XCTAssertFalse(s.polylines().isEmpty, "Missing polylines for \(organicKind)")
            XCTAssertGreaterThanOrEqual(s.polylines()[0].count, 2)
        }

        // Truncated `paths` salvage recovers complete SVG paths before truncation.
        let truncatedPaths = #"{"action":"canvas_shapes","tool":"pencil","paths":["M500 370 Q488 570 500 800","M500 610 Q420 560 400 605","M500 600 Q580 54"#
        let salvagedPathSteps = AgentStep.parsePlan(truncatedPaths)
        XCTAssertEqual(salvagedPathSteps.count, 1)
        if case .drawCanvasShapes(let salvaged, _, _) = salvagedPathSteps[0].action {
            XCTAssertEqual(salvaged.count, 2)
        } else {
            XCTFail("Expected salvaged SVG paths")
        }

        // 3. Conversational lead-in question detection ("Cool, now read the screen.").
        XCTAssertTrue(AgentPromptBuilder.isQuestionGoal("Cool, now read the screen."))
        XCTAssertTrue(AgentPromptBuilder.isQuestionGoal("Okay, please describe what is on the canvas."))
        XCTAssertFalse(AgentPromptBuilder.isQuestionGoal("Cool, now draw a flower."))

        // 4. Floating paint window bounds prevent surrounding desktop wallpaper from breaking blank detection.
        let floatingWindow = DesktopChange.PaintCanvasBounds(minX: 80, minY: 60, maxX: 780, maxY: 760)
        let floatingLabels = [
            DesktopLabel(text: "Pencil", x: 102, y: 150, rect: CGRect(x: 0.088, y: 0.135, width: 0.028, height: 0.032), role: "button")
        ]
        let floatingCanvas = DesktopChange.inferPaintCanvasBounds(labels: floatingLabels, windowBounds: floatingWindow)
        XCTAssertGreaterThanOrEqual(floatingCanvas.minX, 120)
        XCTAssertLessThanOrEqual(floatingCanvas.maxX, 770)
        XCTAssertLessThanOrEqual(floatingCanvas.maxY, 750)
        let floatingPencil = try XCTUnwrap(PaintToolResolver.resolve(tool: "pencil", in: floatingLabels, windowBounds: floatingWindow))
        XCTAssertEqual(floatingPencil.canonical, "pencil")

        // Dark wallpaper outside [80..780, 60..760], blank white canvas inside.
        let floatingImg: CGImage = try {
            let img = NSImage(size: NSSize(width: 800, height: 500), flipped: true) { rect in
                NSColor.darkGray.setFill()
                rect.fill()
                NSColor.white.setFill()
                NSRect(x: 64, y: 30, width: 560, height: 350).fill()
                return true
            }
            var r = NSRect(origin: .zero, size: img.size)
            return try XCTUnwrap(img.cgImage(forProposedRect: &r, context: nil, hints: nil))
        }()
        let floatingFrame = DesktopFrame(display: CGMainDisplayID(), image: floatingImg)
        XCTAssertFalse(DesktopChange.canvasHasInk(floatingFrame, bounds: floatingCanvas))
        XCTAssertTrue(DesktopChange.canvasHasInk(floatingFrame, bounds: .standard)) // without window bounds, wallpaper looked like ink!

        // 5. End-to-end: "Draw a flower." on a verified blank canvas uses fast text-only `generateAgentText`
        // (skipping vision projection) and draws the flower cleanly in 1 turn.
        final class BlankCanvasFlowerProvider: NSObject, AneesVoiceProvider {
            var textCalls = 0
            var visionCalls = 0
            func unavailableReason(_ model: String, mode: String) -> String? { nil }
            func generate(_ text: String, model: String, mode: String, prior: Data,
                          update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                done(Data(), nil)
            }
            func generateAgentText(_ text: String, model: String, mode: String,
                                   update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                textCalls += 1
                update(#"{"action":"canvas_shapes","tool":"pencil","shapes":[{"kind":"circle","cx":500,"cy":320,"r":48},{"kind":"petal","cx":500,"cy":320,"r":125,"count":6}],"paths":["M500 370 Q488 570 500 800"]}"#)
                done(Data(), nil)
            }
            func generateLiveAgent(_ text: String, model: String, mode: String, stamp: String, ocr: String,
                                   update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                visionCalls += 1
                done(Data(), nil)
            }
            func cancelGeneration() {}
        }
        let flowerProvider = BlankCanvasFlowerProvider()
        let flowerSettings = CopilotSettings(defaults: UserDefaults(suiteName: "test-flower-\(UUID().uuidString)")!)
        flowerSettings.actionSpeed = .fast
        let flowerSession = VoiceSession(provider: flowerProvider, model: "qwen.iq2", mode: "Hybrid", settings: flowerSettings, close: {})
        flowerSession.muted = true
        flowerSession.overrideFrontAppName = "ItsPaint"
        let pureWhiteImg: CGImage = try {
            let img = NSImage(size: NSSize(width: 800, height: 500), flipped: true) { rect in
                NSColor.white.setFill(); rect.fill(); return true
            }
            var r = NSRect(origin: .zero, size: img.size)
            return try XCTUnwrap(img.cgImage(forProposedRect: &r, context: nil, hints: nil))
        }()
        let drawnFlowerImg: CGImage = try {
            let img = NSImage(size: NSSize(width: 800, height: 500), flipped: true) { rect in
                NSColor.white.setFill(); rect.fill()
                NSColor.black.setStroke()
                let p = NSBezierPath(ovalIn: NSRect(x: 360, y: 120, width: 80, height: 80))
                p.lineWidth = 2; p.stroke()
                return true
            }
            var r = NSRect(origin: .zero, size: img.size)
            return try XCTUnwrap(img.cgImage(forProposedRect: &r, context: nil, hints: nil))
        }()
        var flowerDesk: LiveDesktop?
        flowerSession.startLiveStream = { desk in
            flowerDesk = desk
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: pureWhiteImg), labels: floatingLabels)
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: pureWhiteImg), labels: floatingLabels)
        }
        flowerSession.executeAgentAction = { action, _, _ in
            if case .drawCanvasShapes = action {
                flowerDesk?.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: drawnFlowerImg), labels: floatingLabels)
                return "Drew 3 shapes (8 strokes)."
            }
            return action.title
        }
        flowerSession.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        for _ in 0..<25 where flowerSession.phase != .idle { try await Task.sleep(for: .milliseconds(20)) }
        flowerSession.submitDesktopText("Draw a flower.")
        for _ in 0..<150 where flowerSession.phase != .idle { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(flowerProvider.textCalls, 1)
        XCTAssertEqual(flowerProvider.visionCalls, 0)
        XCTAssertEqual(flowerSession.lastActionOutcome, .verified("Drew 3 shapes (8 strokes)."))
        flowerSession.end()

        // 6. DesktopStream ignores benign didChangeScreenParametersNotification events (e.g. Metal/ProMotion/Dock
        // notifications when opening ItsPaint) when the shared main display ID and bounds are unchanged,
        // while still stopping on genuine display switch, resolution change, disconnect, or sleep.
        let mainID: CGDirectDisplayID = 1
        let mainRect = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        XCTAssertFalse(DesktopStream.shouldStopOnScreenParametersChange(
            activeID: mainID, activeBounds: mainRect,
            currentMainID: mainID, currentBounds: mainRect,
            isActive: true, isAsleep: false
        ))
        XCTAssertTrue(DesktopStream.shouldStopOnScreenParametersChange(
            activeID: mainID, activeBounds: mainRect,
            currentMainID: 2, currentBounds: mainRect,
            isActive: true, isAsleep: false
        ))
        XCTAssertTrue(DesktopStream.shouldStopOnScreenParametersChange(
            activeID: mainID, activeBounds: mainRect,
            currentMainID: mainID, currentBounds: CGRect(x: 0, y: 0, width: 1512, height: 982),
            isActive: true, isAsleep: false
        ))
        XCTAssertTrue(DesktopStream.shouldStopOnScreenParametersChange(
            activeID: mainID, activeBounds: mainRect,
            currentMainID: mainID, currentBounds: mainRect,
            isActive: true, isAsleep: true
        ))
        XCTAssertTrue(DesktopStream.shouldStopOnScreenParametersChange(
            activeID: mainID, activeBounds: mainRect,
            currentMainID: mainID, currentBounds: mainRect,
            isActive: false, isAsleep: false
        ))
    }

    func testPaintDrawingRequestReadsSubjectAndPlace() throws {
        func parse(_ goal: String, speech: Bool = false, drawn: [String] = []) -> PaintDrawingRequest? {
            PaintDrawingRequest.parse(goal, fromSpeech: speech, drawn: drawn)
        }
        XCTAssertEqual(parse("Please draw a butterfly.")?.subject, "a butterfly")
        XCTAssertEqual(parse("Okay now please draw a ship.")?.subject, "a ship")
        let car = try XCTUnwrap(parse("Please draw a car on the top."))
        XCTAssertEqual(car.subject, "a car")
        XCTAssertEqual(car.placement, .region(horizontal: nil, vertical: -1))
        XCTAssertEqual(parse("Draw a tree in the bottom right corner, please.")?.placement, .region(horizontal: 1, vertical: 1))
        XCTAssertEqual(parse("Draw a cat in ItsPaint")?.subject, "a cat")
        XCTAssertEqual(parse("ارسم سفينة")?.subject, "سفينة")

        // "Ship" was transcribed as "shape" and the model then copied the flower example.
        let misheard = try XCTUnwrap(parse("Okay now please draw a shape.", speech: true))
        XCTAssertEqual(misheard.subject, "a ship")
        XCTAssertTrue(misheard.summary.contains("I heard “shape”"))
        XCTAssertEqual(parse("Draw a shape.")?.subject, "a shape") // typed text is taken literally
        XCTAssertFalse(misheard.prompt().lowercased().contains("flower"))

        // Positions relative to earlier drawings, but scenes stay whole.
        let beside = try XCTUnwrap(parse("Please draw a flower beside it.", drawn: ["a butterfly"]))
        XCTAssertEqual(beside.subject, "a flower")
        XCTAssertEqual(beside.placement, .relative(.beside, to: "a butterfly"))
        XCTAssertEqual(parse("Draw a tree to the left of the car", drawn: ["a red car", "a cat"])?.placement, .relative(.left, to: "a red car"))
        XCTAssertEqual(parse("Draw a house by the sea", drawn: ["a cat"])?.subject, "a house by the sea")

        // Edits, tools and multi-step requests stay with the agent loop.
        for goal in ["Draw it again.", "Draw a hat on it", "Draw with the brush", "Draw a ship and then save it",
                     "What did you draw?", "Open draw.io", "Clear the screen."] {
            XCTAssertNil(parse(goal, drawn: ["a cat"]), goal)
        }
        XCTAssertNil(parse("Draw a door on the house", drawn: ["a house"]))
    }

    /// Gemma once drew "a butterfly and don't forget the head and the tail" as a heart, a circle and a V.
    func testPaintRemindersAndGemmaPrompt() throws {
        func parse(_ goal: String) -> PaintDrawingRequest? { PaintDrawingRequest.parse(goal, fromSpeech: true) }
        for goal in ["Okay, now draw a butterfly and don't forget the head and the tail.",
                     "Draw a butterfly. Don’t forget the head and the tail.",
                     "Draw a butterfly, make sure it has the head and the tail"] {
            let request = try XCTUnwrap(parse(goal), goal)
            XCTAssertEqual(request.subject, "a butterfly", goal)
            XCTAssertEqual(request.details, "the head and the tail", goal)
            for model in ["gemma.q4", "qwen.q4"] {
                XCTAssertTrue(request.prompt(for: model).contains("It must show: the head and the tail."), model)
            }
        }
        for goal in ["ارسم فراشة وما تنساش الراس والديل", "ارسم فراشة ومتنساش الراس والديل", "ارسم فراشة ولا تنسى الراس والديل"] {
            XCTAssertEqual(parse(goal)?.subject, "فراشة", goal)
            XCTAssertEqual(parse(goal)?.details, "الراس والديل", goal)
        }
        XCTAssertEqual(parse("ارسم مضرب تنس كبير")?.subject, "مضرب تنس كبير")
        let left = try XCTUnwrap(parse("Draw a cat on the left and don't forget the tail"))
        XCTAssertEqual(left.placement, .region(horizontal: -1, vertical: nil))
        XCTAssertEqual(left.subject, "a cat")
        // "On the left of this" once left "a boy on the" as the subject.
        for drawn in [[], ["a girl"]] {
            let boy = try XCTUnwrap(PaintDrawingRequest.parse("Okay, draw a boy on the left of this.", drawn: drawn))
            XCTAssertEqual(boy.subject, "a boy")
            XCTAssertEqual(boy.placement, drawn.isEmpty ? .region(horizontal: -1, vertical: nil) : .relative(.left, to: "a girl"))
        }
        XCTAssertNil(parse("Draw a ship and don't forget to save it"))
        XCTAssertNil(try XCTUnwrap(parse("Draw a ship")).details)

        let butterfly = try XCTUnwrap(parse("Draw a butterfly"))
        XCTAssertTrue(butterfly.prompt(for: "gemma.q4").contains("upper wings"))
        XCTAssertFalse(butterfly.prompt(for: "gemma.q4").contains("simple black outline"))
        XCTAssertTrue(butterfly.prompt(for: "qwen.q4").contains("simple black outline"))
        XCTAssertFalse(butterfly.prompt(for: "qwen.q4").contains("upper wings"))
        XCTAssertFalse(try XCTUnwrap(parse("Draw a cat under a big tree")).prompt(for: "gemma.q4").contains("trunk"))
    }

    /// Requests from a real Arabic session that drew a compass instead of a boy and then crashed.
    func testArabicPaintRequests() throws {
        func parse(_ goal: String) -> PaintDrawingRequest? { PaintDrawingRequest.parse(goal, fromSpeech: true) }
        let right = PaintDrawingRequest.Placement.region(horizontal: 1, vertical: nil)
        for goal in ["ارسم ولد في الناحية اليمين.", "ارسم ولد على اليمين", "ارسم على اليمين ولد", "ارسم ولد ناحية اليمين",
                     "ارسم لي ولد على الجهة اليمنى من الشاشة", "ممكن ترسم ولد على اليمين لو سمحت؟"] {
            let request = try XCTUnwrap(parse(goal), goal)
            XCTAssertEqual(request.subject, "ولد", goal)
            XCTAssertEqual(request.placement, right, goal)
        }
        XCTAssertTrue(try XCTUnwrap(parse("ارسم ولد")).prompt().contains("front view"))
        XCTAssertFalse(try XCTUnwrap(parse("Draw a boy on a red bike")).prompt().contains("front view"))
        XCTAssertEqual(parse("ارسم بيت في أعلى يمين الشاشة")?.placement, .region(horizontal: 1, vertical: -1))
        XCTAssertEqual(parse("ارسم قطة تحت على الشمال")?.placement, .region(horizontal: -1, vertical: 1))
        XCTAssertEqual(parse("إرسيم ولد.")?.subject, "ولد")
        XCTAssertEqual(parse("ارسم شجرة تاني")?.subject, "شجرة")
        XCTAssertEqual(parse("ارسم ولد في الحديقة")?.subject, "ولد في الحديقة")
        for goal in ["ارسم على البيت قبعة", "هل ترسم ولد؟", "امسح الشاشة", "لا ترسم ولد"] { XCTAssertNil(parse(goal), goal) }

        let redo = "بس ده مش ولد. عاوزك تمسع الشاشة وترسم ولد من أول وجديد."
        XCTAssertEqual(parse(redo)?.subject, "ولد")
        XCTAssertEqual(parse(redo)?.placement, .automatic)
        XCTAssertTrue(PaintCanvasPlan.wantsClearBeforeDraw(redo, frontApp: "ItsPaint"))
        XCTAssertFalse(PaintCanvasPlan.wantsClearBeforeDraw("لا تمسح الشاشة وارسم ولد", frontApp: "ItsPaint"))

        func clears(_ goal: String) -> Bool { PaintCanvasPlan.matchesClearCanvasOnly(goal, frontApp: "ItsPaint") }
        for goal in ["امسح الشاشة.", "امسح الشيش.", "امسحشر.", "ممكن تمسح الشاشة", "امسح كل حاجة"] { XCTAssertTrue(clears(goal), goal) }
        for goal in [redo, "امسح الشاشة وارسم ولد", "امسح الشجرة", "امسح الشمس", "امسح الخط", "امسحها", "متمسحش الشاشة"] { XCTAssertFalse(clears(goal), goal) }

        // Clearing the drawing is not a system setting, so it needs no Bluetooth or battery status.
        XCTAssertFalse(AgentPromptBuilder.isSystemControlGoal(redo))
        XCTAssertTrue(AgentPromptBuilder.isSystemControlGoal("اقفل الشاشة"))
        XCTAssertTrue(AgentPromptBuilder.isLikelySpeechHallucination("ترجمة نانسي قنقر"))
        XCTAssertFalse(AgentPromptBuilder.isLikelySpeechHallucination("ارسم ولد"))
    }

    func testSystemSnapshotNeverTouchesBluetoothWithoutPermission() throws {
        // Reading Bluetooth prompts, or ends an app that has no usage description, so a snapshot must not ask.
        let before = CBManager.authorization
        let snapshot = MacSystemController.captureSnapshot()
        if before != .allowedAlways { XCTAssertNil(snapshot.bluetoothPowered) }
        XCTAssertEqual(CBManager.authorization, before)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let info = try XCTUnwrap(NSDictionary(contentsOf: root.appendingPathComponent("native/Info.plist")))
        XCTAssertFalse(try XCTUnwrap(info["NSBluetoothAlwaysUsageDescription"] as? String).isEmpty)
    }

    func testCloseTabScrollEdgeAndPointerPhrases() throws {
        let closeTab = AgentAction.hotkey(modifiers: ["command"], key: "w")
        for phrase in ["Close the current tape.", "Close the current to open the tab in Chrome right now.",
                       "Close the tab right now", "Close the current tab", "Okay, close this tab please", "close tab"] {
            XCTAssertEqual(AgentFastPath.parse(phrase)?.action, closeTab, phrase)
        }
        for phrase in ["Close all tabs", "Close the other tabs", "Close the tab and open YouTube"] {
            XCTAssertNil(AgentFastPath.parse(phrase), phrase)
        }
        XCTAssertEqual(AgentFastPath.parse("Close Outlook right now")?.action,
                       .windowAction(operation: "close_window", app: "Outlook"))
        // Command+W must only reach the browser that was meant.
        let tape = try XCTUnwrap(CloseTabIntent.parse("Close the current tape."))
        XCTAssertTrue(tape.applies(activeBrowser: "chrome"))
        XCTAssertFalse(tape.applies(activeBrowser: nil))
        let named = try XCTUnwrap(CloseTabIntent.parse("Close this tab in Google Chrome"))
        XCTAssertTrue(named.applies(activeBrowser: "chrome"))
        XCTAssertFalse(named.applies(activeBrowser: "safari"))
        XCTAssertFalse(named.applies(activeBrowser: nil))
        XCTAssertNil(CloseTabIntent.parse("Close tape"))

        for phrase in ["Scroll up till the beginning of the page.", "Scroll up to the top", "Scroll to the top of the page",
                       "Scroll all the way up", "Go to the top", "Scroll up until you reach the top"] {
            XCTAssertEqual(AgentFastPath.parse(phrase)?.action, .hotkey(modifiers: ["command"], key: "up"), phrase)
        }
        for phrase in ["Scroll down till the end of the page", "Scroll to the bottom", "Go to the end of the page"] {
            XCTAssertEqual(AgentFastPath.parse(phrase)?.action, .hotkey(modifiers: ["command"], key: "down"), phrase)
        }
        XCTAssertNil(AgentFastPath.pageEdge("go to the start"))
        XCTAssertNil(AgentFastPath.pageEdge("scroll up till you see the comments"))

        let move = "This is not the first video, you have clicked on the distance between the first two videos. So move the mouse a little bit to the right."
        XCTAssertEqual(RelativeMoveIntent.parse(move), RelativeMoveIntent(dx: 60, dy: 0))
        XCTAssertEqual(RelativeMoveIntent.parse("Move the cursor up")?.resolve(from: (500, 40)).action, .move(x: 500, y: 5))
        XCTAssertNil(RelativeMoveIntent.parse("Don't move the mouse to the right"))
        XCTAssertNil(RelativeMoveIntent.parse("Move the mouse to the right and click"))
        XCTAssertNil(RelativeMoveIntent.parse("Move the mouse to the right button"))
        XCTAssertTrue(AgentPlanGuard.isPointerMoveOnlyGoal("Move the mouse to the search box"))
        XCTAssertFalse(AgentPlanGuard.isPointerMoveOnlyGoal("Move the mouse to the search box and click it"))
    }

    func testOrdinalSideAndUnclosedJSONRepair() throws {
        // A YouTube grid of three columns.
        let grid = [(270, "Left video about cooking"), (560, "Middle video about cars"), (850, "Right video about planes")].flatMap { x, title in
            [DesktopLabel(text: title, x: x, y: 420, role: "link"), DesktopLabel(text: title + " part two", x: x, y: 760, role: "link")]
        }
        let right = try XCTUnwrap(OrdinalClickIntent.parse("Open the first video on the right."))
        XCTAssertEqual(right.resolve(in: grid)?.action, .click(x: 850, y: 420, button: .left, clicks: 1))
        XCTAssertEqual(OrdinalClickIntent.parse("Open the second video on the left side")?.resolve(in: grid)?.action,
                       .click(x: 270, y: 760, button: .left, clicks: 1))
        XCTAssertEqual(OrdinalClickIntent.parse("Open the first video on the page")?.resolve(in: grid)?.action,
                       .click(x: 270, y: 420, button: .left, clicks: 1))
        XCTAssertNil(right.resolve(in: [DesktopLabel(text: "Only one column here", x: 500, y: 400, role: "link")]))

        // The exact reply from the log.
        XCTAssertEqual(AgentStep.parsePlan(#"{"action":"hotkey","keys":["command","["#).count, 0, "cut inside a string")
        XCTAssertEqual(AgentStep.parsePlan(#"{"action":"hotkey","keys":["command","[""#).first?.action,
                       .hotkey(modifiers: ["command"], key: "["))
        XCTAssertEqual(AgentStep.parse(#"{"action":"key","key":"escape""#)?.action, .key(name: "escape"))
        XCTAssertNil(AgentStep.parse(#"{"action":"click","x":300,"y":19"#), "a cut number has an unknown value")
        XCTAssertNil(AgentStep.parse(#"{"action":"hotkey","keys":["command""#))
        XCTAssertNil(AgentStep.parse(#"{"action":"type_text","text":"Hello""#), "only simple input is repaired")
        XCTAssertNil(AgentStep.closeMissingBrackets(#"{"action":"done"}"#))
    }

    /// Replies with a fixed list, then repeats the last one, and keeps every prompt.
    private class ScriptProvider: NSObject, AneesVoiceProvider {
        let replies: [String]
        var prompts: [String] = []
        required init(_ replies: [String]) { self.replies = replies }
        func unavailableReason(_ model: String, mode: String) -> String? { nil }
        func generate(_ text: String, model: String, mode: String, prior: Data,
                      update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
            prompts.append(text)
            update(replies[min(prompts.count, replies.count) - 1])
            done(Data([1]), nil)
        }
        func generateLiveAgent(_ text: String, model: String, mode: String, stamp: String, ocr: String,
                               update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
            generate(text, model: model, mode: mode, prior: Data(), update: update, done: done)
        }
        func cancelGeneration() {}
    }

    /// Runs one command. `screen` gives the gray level shown after each action, so equal values mean nothing changed.
    private func replay(_ goal: String, replies: [String], app: String = "Google Chrome",
                        titles: (() -> String?)? = nil, pointer: (x: Int, y: Int)? = nil, fail: String? = nil,
                        screen: @escaping (Int) -> CGFloat) async throws
        -> (actions: [AgentAction], prompts: [String], outcome: DesktopActionOutcome?) {
        func frame(_ gray: CGFloat) throws -> DesktopFrame {
            let image = NSImage(size: NSSize(width: 320, height: 200), flipped: false) { r in
                NSColor(white: gray, alpha: 1).setFill(); r.fill(); return true
            }
            return DesktopFrame(display: CGMainDisplayID(), image: try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil)))
        }
        let provider = ScriptProvider(replies)
        let settings = CopilotSettings(defaults: UserDefaults(suiteName: "test-replay-\(UUID().uuidString)")!)
        settings.actionSpeed = .fast
        let session = VoiceSession(provider: provider, model: "gemma.q4", mode: "Hybrid", settings: settings, close: {})
        session.muted = true
        session.overrideFrontAppName = app
        session.readWindowTitle = { titles?() }
        session.readPointer = { _ in pointer }
        let labels = [DesktopLabel(text: "Sidebar", x: 50, y: 200, role: "text")]
        let first = try frame(screen(0))
        session.startLiveStream = { desk in
            desk.ocrFallbackOverride = { _ in [] }
            desk.injectTestFrame(first, labels: labels)
            desk.injectTestFrame(first, labels: labels)
        }
        struct Refused: LocalizedError { let errorDescription: String? }
        var actions: [AgentAction] = []
        session.executeAgentAction = { action, _, _ in
            actions.append(action)
            if let fail, actions.count == 1 { throw Refused(errorDescription: fail) }
            let next = try frame(screen(actions.count))
            Task { @MainActor in
                // One frame during the action and one after it settles, as the live stream does.
                try? await Task.sleep(for: .milliseconds(20))
                session.desktop?.injectTestFrame(next, labels: labels)
                try? await Task.sleep(for: .milliseconds(200))
                session.desktop?.injectTestFrame(DesktopFrame(display: next.display, image: next.image), labels: labels)
            }
            return action.title
        }
        session.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        try await Task.sleep(for: .milliseconds(50))
        session.submitDesktopText(goal)
        for _ in 0..<500 where session.phase != .idle { try await Task.sleep(for: .milliseconds(25)) }
        let outcome = session.lastActionOutcome
        session.end()
        return (actions, provider.prompts, outcome)
    }

    /// Also answers questions about the screen and draws.
    private final class AnsweringProvider: ScriptProvider {
        var answer = "", questions: [String] = [], pictures: [String] = []
        func generateAnswer(_ text: String, model: String, mode: String, stamp: String, ocr: String,
                            update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
            questions.append(text)
            update(answer)
            done(Data(), nil)
        }
        func generatePicture(_ text: String, model: String, mode: String,
                             update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
            pictures.append(text)
            update(#"<svg viewBox="0 0 200 200"><circle cx="50" cy="130" r="30"/><circle cx="150" cy="130" r="30"/><path d="M50 130 L100 60 L150 130"/></svg>"#)
            done(Data(), nil)
        }
    }

    /// A browser that stays open across several commands. `react` returns the page after an action.
    private struct Page { var title: String, gray: CGFloat, labels: [DesktopLabel] }
    private func converse(_ goals: [String], provider: ScriptProvider, start: Page, cards: Bool = true, language: String = "en",
                          react: @escaping (AgentAction, Page) throws -> Page) async throws
        -> (actions: [[AgentAction]], outcomes: [DesktopActionOutcome?], session: VoiceSession) {
        func frame(_ gray: CGFloat) throws -> DesktopFrame {
            let image = NSImage(size: NSSize(width: 320, height: 200), flipped: false) { r in
                NSColor(white: gray, alpha: 1).setFill(); r.fill(); return true
            }
            return DesktopFrame(display: CGMainDisplayID(), image: try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil)))
        }
        let settings = CopilotSettings(defaults: UserDefaults(suiteName: "test-converse-\(UUID().uuidString)")!)
        settings.actionSpeed = .fast
        settings.showOnScreenCards = cards
        let session = VoiceSession(provider: provider, model: "gemma.q4", mode: "Hybrid", settings: settings, close: {})
        session.muted = true
        session.speechLanguage = language
        session.skipAdPollMs = 5
        session.overrideFrontAppName = "Google Chrome"
        var page = start
        session.readWindowTitle = { page.title }
        session.readPointer = { _ in nil }
        let first = try frame(page.gray)
        session.startLiveStream = { desk in
            desk.ocrFallbackOverride = { _ in [] }
            desk.injectTestFrame(first, labels: page.labels)
            desk.injectTestFrame(first, labels: page.labels)
        }
        var actions: [[AgentAction]] = []
        session.executeAgentAction = { action, _, _ in
            actions[actions.count - 1].append(action)
            page = try react(action, page)
            let next = try frame(page.gray), labels = page.labels
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(20))
                session.desktop?.injectTestFrame(next, labels: labels)
                try? await Task.sleep(for: .milliseconds(200))
                session.desktop?.injectTestFrame(DesktopFrame(display: next.display, image: next.image), labels: labels)
            }
            return action.title
        }
        session.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        try await Task.sleep(for: .milliseconds(50))
        var outcomes: [DesktopActionOutcome?] = []
        for goal in goals {
            actions.append([])
            session.submitDesktopText(goal)
            for _ in 0..<600 where session.phase != .idle { try await Task.sleep(for: .milliseconds(25)) }
            XCTAssertEqual(session.phase, .idle, goal)
            outcomes.append(session.lastActionOutcome)
        }
        return (actions, outcomes, session)
    }

    /// The YouTube home page: an ad tile whose title sits below its thumbnail, then ordinary tiles.
    private static let home = [
        DesktopLabel(text: "Acme Tools picture", x: 193, y: 420, role: "link"),
        DesktopLabel(text: "Acme Tools – Founders Offer", x: 193, y: 578, role: "link"),
        DesktopLabel(text: "Second tile video", x: 526, y: 420, role: "link"),
        DesktopLabel(text: "Second tile title", x: 526, y: 578, role: "link"),
        DesktopLabel(text: "Third tile video", x: 850, y: 420, role: "link"),
        DesktopLabel(text: "Third tile title", x: 850, y: 578, role: "link")
    ]

    func testSecondVideoIsTheSecondTile() throws {
        for command in ["Open the second video", "Open the second video in the center of the screen", "Open the second video in the middle of the page"] {
            let step = try XCTUnwrap(OrdinalClickIntent.parse(command)?.resolve(in: Self.home), command)
            guard case .click(let x, _, _, _) = step.action else { return XCTFail(command) }
            XCTAssertEqual(x, 526, command)
        }
        // The videos beside a player are a list and keep counting downwards.
        let list = (0..<5).map { DesktopLabel(text: "Suggested video \($0)", x: 800, y: 250 + $0 * 95, role: "link") }
        guard case .click(_, let y, _, _) = try XCTUnwrap(OrdinalClickIntent.parse("Open the second video")?.resolve(in: list)).action else { return XCTFail() }
        XCTAssertEqual(y, 345)
        XCTAssertNil(OrdinalClickIntent.gridCards(list))
    }

    func testPickCorrectionParsing() throws {
        let intent = try XCTUnwrap(OrdinalClickIntent.parse("Open the second video"))
        let last = OrdinalPick(intent: intent, index: 1, titleBefore: "YouTube", titleAfter: "Clip")
        func index(_ text: String) -> Int? { PickCorrection.parse(text, last: last)?.index }
        XCTAssertEqual(index("This is not the second video"), 2)
        XCTAssertEqual(index("That's the wrong video"), 2)
        // What was opened counts as the first one, so the second is one further on.
        let close = try XCTUnwrap(PickCorrection.parse("This is the first video, so close the current tab and try again to open the second video", last: last))
        XCTAssertEqual(close.index, 2)
        XCTAssertTrue(close.closesTab)
        for other in ["This is not the first video. So move the mouse a little bit to the right.", "Open the third video",
                      "This is the second video", "Why is this not the second video?", "This is not the second video, scroll down", "Pause the video"] {
            XCTAssertNil(index(other), other)
        }
    }

    func testCorrectionUndoesOnceAndPicksAgain() async throws {
        let start = Page(title: "YouTube", gray: 1, labels: Self.home)
        var opened = 0
        let result = try await converse(["Open the second video", "This is the first video, so close the current tab and try again to open the second video"],
                                        provider: ScriptProvider([#"{"action":"ask_user","question":"?"}"#]), start: start) { action, _ in
            if case .click = action { opened += 1; return Page(title: "Clip \(opened)", gray: 0.2, labels: []) }
            return start
        }
        defer { result.session.end() }
        XCTAssertEqual(result.actions[0].count, 1)
        XCTAssertEqual(result.outcomes[0], .verified("Opened “Clip 1”."))
        guard result.actions[1].count == 2, case .click(let x, _, _, _) = result.actions[1][1] else { return XCTFail("\(result.actions[1])") }
        XCTAssertEqual(result.actions[1][0], .hotkey(modifiers: ["command"], key: "w"), "closes one tab only")
        XCTAssertEqual(x, 850)
        XCTAssertEqual(result.outcomes[1], .verified("Opened “Clip 2”."))
    }

    func testCorrectionClosesAPageThatCannotGoBack() async throws {
        let start = Page(title: "YouTube", gray: 1, labels: Self.home)
        let result = try await converse(["Open the second video", "This is not the second video"],
                                        provider: ScriptProvider([#"{"action":"ask_user","question":"?"}"#]), start: start) { action, page in
            switch action {
            case .click: return Page(title: "Clip", gray: 0.2, labels: [])
            case .hotkey(_, "w"): return start
            default: return page
            }
        }
        defer { result.session.end() }
        XCTAssertEqual(result.actions[1].prefix(2), [.hotkey(modifiers: ["command"], key: "["), .hotkey(modifiers: ["command"], key: "w")])
        XCTAssertEqual(result.actions[1].count, 3)
        XCTAssertEqual(result.outcomes[1]?.tag, "Verified")
    }

    func testPickThatOpensNothingIsNotVerified() async throws {
        let start = Page(title: "YouTube", gray: 1, labels: Self.home)
        let result = try await converse(["Open the second video", "Go back again"], provider: ScriptProvider(["{}"]), start: start) { _, page in page }
        defer { result.session.end() }
        XCTAssertEqual(result.outcomes[0]?.tag, "Sent (unverified)")
        XCTAssertEqual(result.actions[1], [.hotkey(modifiers: ["command"], key: "[")])
        XCTAssertEqual(result.outcomes[1]?.tag, "Sent (unverified)")
    }

    func testSkipAdNeverClicksAnythingElse() async throws {
        for yes in ["Click on Skip", "Skip the ad.", "Click on Skip, Skip the Advertisement. Learn something new today.", "skip", "تخطي الاعلان"] {
            XCTAssertTrue(SkipAdIntent.matches(yes), yes)
        }
        for no in ["Skip to the next video", "Skip the intro", "Skip this song", "Open the ad", "What does skip mean"] {
            XCTAssertFalse(SkipAdIntent.matches(no), no)
        }
        let provider = ScriptProvider([#"{"action":"click","x":500,"y":500}"#])
        let none = try await converse(["Click on Skip, Skip the Advertisement. Learn something new today."], provider: provider,
                                      start: Page(title: "Clip", gray: 1, labels: [DesktopLabel(text: "Learn more", x: 300, y: 700, role: "button"),
                                                                                  DesktopLabel(text: "Skip navigation", x: 60, y: 120, role: "button")])) { _, p in p }
        none.session.end()
        XCTAssertEqual(none.actions, [[]])
        XCTAssertEqual(none.outcomes[0]?.tag, "Sent (unverified)")
        XCTAssertEqual(provider.prompts.count, 0)
        let shown = try await converse(["Skip the ad"], provider: provider,
                                       start: Page(title: "Clip", gray: 1, labels: [DesktopLabel(text: "Skip", x: 640, y: 720, role: "button")])) { _, p in p }
        shown.session.end()
        XCTAssertEqual(shown.actions, [[.click(x: 640, y: 720, button: .left, clicks: 1)]])
    }

    func testHomeOfASiteOpensIt() {
        for goal in ["Go to the home of YouTube", "Go to the YouTube home page.", "Go back to YouTube home"] {
            guard case .openURL(let url, _)? = AgentFastPath.parse(goal, preferredBrowser: "Google Chrome")?.action else { XCTFail(goal); continue }
            XCTAssertTrue(url.absoluteString.contains("youtube.com"), url.absoluteString)
        }
        for site in ["Google", "GitHub", "Gmail", "LinkedIn", "Reddit"] {
            guard case .openURL? = AgentFastPath.parse("Go to the home of \(site)", preferredBrowser: "Google Chrome")?.action else { XCTFail(site); continue }
        }
    }

    func testAskUserKeysAndEchoedRequest() {
        for key in ["question", "query", "content", "answer"] {
            XCTAssertEqual(AgentStep.parse("{\"action\":\"ask_user\",\"\(key)\":\"I see a page\"}")?.action, .askUser(question: "I see a page"), key)
        }
        XCTAssertEqual(AgentPlanGuard.repeatLimit(.hotkey(modifiers: ["command"], key: "w"), screenChanged: true, goal: "close the current tab"), 1)
        XCTAssertGreaterThan(AgentPlanGuard.repeatLimit(.hotkey(modifiers: ["command"], key: "w"), screenChanged: true, goal: "close all tabs"), 1)
        XCTAssertTrue(AgentPromptBuilder.isCorrection("You missed the last part"))
        XCTAssertFalse(AgentPromptBuilder.isCorrection("Open the last tab"))
    }

    func testUnfinishedPartOfARequestIsAskedFor() async throws {
        let close = #"{"action":"hotkey","keys":["command","w"]}"#
        let result = try await replay("Please shut this page down with the keyboard and then open the video about cooking",
                                      replies: [close, close, #"{"action":"click","x":500,"y":400}"#, #"{"action":"done","summary":"Opened it."}"#]) {
            [1, 0.5, 0.1][min($0, 2)]
        }
        XCTAssertEqual(result.actions, [.hotkey(modifiers: ["command"], key: "w"), .click(x: 500, y: 400, button: .left, clicks: 1)])
        // “done” before the click is questioned once.
        let early = try await replay("Please shut this page down with the keyboard and then open the video about cooking",
                                     replies: [close, #"{"action":"done","summary":"Closed."}"#, #"{"action":"click","x":500,"y":400}"#, #"{"action":"done","summary":"Opened it."}"#]) {
            [1, 0.5, 0.1][min($0, 2)]
        }
        XCTAssertEqual(early.actions.count, 2)
        XCTAssertTrue(early.prompts[2].contains("still missing"), early.prompts[2])
    }

    func testScreenQuestionParsing() {
        func visual(_ text: String) -> ScreenQuestion.Visual? { ScreenQuestion.parse(text)?.visual }
        for text in ["Explain what you see", "Explain what you see on the screen.", "What is this page about?", "What do you see?", "اشرح اللي على الشاشة"] {
            XCTAssertEqual(visual(text), ScreenQuestion.Visual.none, text)
        }
        XCTAssertEqual(visual("Explain this with a flowchart"), .flowchart)
        XCTAssertEqual(visual("Draw a flowchart on the screen to explain this"), .flowchart)
        XCTAssertEqual(visual("How does photosynthesis work?"), .ifUseful)
        XCTAssertEqual(ScreenQuestion.parse("Explain how a bicycle works with a drawing"), ScreenQuestion(visual: .drawing, subject: "a bicycle"))
        for text in ["Open YouTube", "Click on the first video", "Draw a cat", "Scroll down", "Explain this and then open the first link",
                     "Where is the settings button?", "Draw a flowchart in draw.io to explain login", "Close the tab"] {
            XCTAssertNil(ScreenQuestion.parse(text), text)
        }
        XCTAssertNil(ScreenQuestion.parse("Draw a cat to explain how it looks", inPaintApp: true))
        XCTAssertTrue(ScreenQuestion.usesLiveData("What is the battery level?", officeActive: false))
        XCTAssertFalse(ScreenQuestion.usesLiveData("Explain what you see", officeActive: true))
    }

    func testScreenAnswerParsing() throws {
        let plain = try XCTUnwrap(ScreenAnswer(reply: #"{"action":"ask_user","query":"I see a video page."}"#))
        XCTAssertEqual(plain.text, "I see a video page.")
        let flow = try XCTUnwrap(ScreenAnswer(reply: "You sign in.\n\nFLOW\nOpen page -> Enter password\nEnter password -> Correct?\nCorrect? -> Home | yes\nCorrect? -> Enter password | no"))
        XCTAssertEqual(flow.text, "You sign in.")
        XCTAssertEqual(flow.flow?.steps, ["Open page", "Enter password", "Correct?", "Home"])
        XCTAssertEqual(flow.flow?.edges.last, .init(from: 2, to: 1, label: "no"))
        XCTAssertEqual(flow.flow?.rows, [[0], [1], [2], [3]])
        XCTAssertEqual(AnswerFlow(lines: ["A[Start] -->|go| B[End]"])?.steps, ["Start", "End"])
        XCTAssertEqual(ScreenAnswer(reply: "One. Two is cut…")?.text, "One.")
        XCTAssertEqual(ScreenAnswer(reply: "It rolls.\nDRAW: a bicycle")?.drawing, "a bicycle")
        XCTAssertNil(ScreenAnswer(reply: #"{"action":"click","x":1,"y":2}"#))
        XCTAssertNil(ScreenAnswer(reply: " "))
    }

    func testExplainingTheScreenAnswersWithoutActing() async throws {
        let provider = AnsweringProvider([#"{"action":"click","x":500,"y":500}"#])
        provider.answer = "This is a video page.\nFLOW\nSearch -> Pick a video\nPick a video -> Watch"
        let result = try await converse(["Explain what you see on the screen", "Explain this with a flowchart"], provider: provider,
                                        start: Page(title: "YouTube", gray: 1, labels: Self.home)) { _, p in p }
        defer { result.session.end() }
        XCTAssertEqual(result.actions, [[], []])
        XCTAssertEqual(provider.prompts.count, 0, "the clicking agent is not involved")
        XCTAssertEqual(provider.questions.count, 2)
        XCTAssertTrue(provider.questions[0].contains("“YouTube”"))
        XCTAssertFalse(provider.questions[0].contains("FLOW"))
        XCTAssertTrue(provider.questions[1].contains("always add a flowchart"))
        XCTAssertTrue(provider.questions[1].contains("Your previous answer: This is a video page."))
        let said = result.session.messages.map(\.text)
        XCTAssertTrue(said.contains("This is a video page."), "\(said)")
        XCTAssertTrue(said.last?.contains("Pick a video → Watch") ?? false, "\(said)")

        let drawing = AnsweringProvider(["{}"])
        drawing.answer = "Pedals turn the back wheel."
        let drawn = try await converse(["Explain how a bicycle works with a drawing"], provider: drawing,
                                       start: Page(title: "YouTube", gray: 1, labels: Self.home)) { _, p in p }
        drawn.session.end()
        XCTAssertEqual(drawing.pictures.count, 1)
        XCTAssertTrue(drawing.pictures[0].contains("a bicycle"))
    }

    func testExplanationIsFoundAnywhereInTheRequest() {
        for text in ["اجتبك تشرح لي كيفية موتورة العربية يشتغل.", "بص انا بكلمك بالعربي فكلمني بالعربي. عاوزك تشرح لي ازاي موطور العربية بيشتجل.",
                     "اعودك تشرح لي محرك الاحتراك الداخلي.", "ممكن توضحلي الصفحة دي", "Look, I speak English. I want you to explain how a motor works"] {
            XCTAssertNotNil(ScreenQuestion.parse(text), text)
        }
        for text in ["افتح يوتيوب وابحث عن فيديو يشرح المحرك", "Write an email to Sam, please explain the delay", "Search for videos, explain engines",
                     "عاوزك تشرح لي الصفحة وبعدين افتح اول لينك", "افتح الشرح", "Close the tab"] {
            XCTAssertNil(ScreenQuestion.parse(text), text)
            XCTAssertNil(ScreenQuestion.fallback(text), text)
        }
        XCTAssertNotNil(ScreenQuestion.fallback("محرك الاحتراق الداخلي بتاع العربية"))
        XCTAssertNil(ScreenQuestion.fallback("Okay now"))
        let arabic = ScreenQuestion(visual: .none).prompt(question: "اعودك تشرح لي محرك العربية", app: "Finder", window: nil, previousAnswer: nil, instructions: "")
        XCTAssertTrue(arabic.contains("Answer only in Arabic"))
        XCTAssertTrue(arabic.contains("This is a general question"))
        for text in ["Explain what you see", "What is this page about?", "اشرح اللي على الشاشة", "ممكن توضحلي الصفحة دي"] { XCTAssertTrue(ScreenQuestion.aboutScreen(text), text) }
        for text in ["How does a car engine work?", "بص انا بكلمك بالعربي فكلمني بالعربي. عاوزك تشرح لي ازاي موطور العربية بيشتجل."] { XCTAssertFalse(ScreenQuestion.aboutScreen(text), text) }
        XCTAssertEqual(AnswerFlow(lines: ["سحب ← ضغط", "ضغط -> اشتعال"])?.steps, ["سحب", "ضغط", "اشتعال"])
    }

    func testRefusalFromTheAgentBecomesAnAnswer() async throws {
        let refusal = #"{"action":"ask_user","question":"I cannot help with that."}"#
        let provider = AnsweringProvider([refusal])
        provider.answer = "The engine burns fuel."
        let start = Page(title: "Files", gray: 1, labels: Self.home)
        let result = try await converse(["The internal combustion engine of my car", "اعودك تشرح لي محرك الاحتراك الداخلي."], provider: provider, start: start) { _, p in p }
        result.session.end()
        // The second request goes straight to the answer, whose English reply is then translated.
        XCTAssertEqual(provider.prompts.filter { !$0.hasPrefix("Translate") }.count, 1)
        XCTAssertEqual(provider.questions.count, 2)
        XCTAssertEqual(result.actions, [[], []])
        // A question about an action is still the agent's to ask.
        let action = AnsweringProvider([refusal])
        let asked = try await converse(["Click on the thing over there"], provider: action, start: start) { _, p in p }
        asked.session.end()
        XCTAssertEqual(action.questions.count, 0)
    }

    func testArabicCommandsAreRestated() {
        for (heard, meaning) in [
            ("تمام طيب اقولك ايه افتح كده يوتيوب.", "open youtube"), ("تماميش. عاوزك تفتح حتاني فيديو.", "open the second video"),
            ("افتح تاني فيديو.", "open the second video"), ("عاوزك تفتحتاني فيديو", "open the second video"), ("عاوزك تفتحت تاني فيديو.", "open the second video"), ("اعوزك تحت تاني فيديو.", "open the second video"), ("شغل الفيديو التالت من اليمين", "open the third video from the right"),
            ("افتح الفيديو اللي في النص واللي هو تاني واحد من ناحية اليمين أو من الشمال.", "open the middle video"),
            ("اقفل التاب.", "close this tab"), ("اف الكروم تابت.", "close this tab in chrome"), ("اجدك تقفل كروم تاب.", "close this tab in chrome"),
            ("ارجع تاني", "go back"), ("إرغاتيني.", "go back"), ("تماما. كويس. عاوزك ترجع تاني للصفحة اليوتيوب الرئيسية.", "go to the youtube home page"),
            ("انزل تحت شوية", "scroll down"), ("اطلع فوق", "scroll up"), ("اطلافوك.", "scroll up"), ("اطلع لأول الصفحة", "scroll to the top"), ("افتح تاب جديد", "open new tab")
        ] { XCTAssertEqual(ArabicCommand.restate(heard), meaning, heard) }
        // Searches, drawings, windows and downloads keep their own words.
        for text in ["افتح يوتيوب وابحث عن تاني فيديو", "ارسم سفينة", "اقفل النافذة", "اقفل الشاشة", "نزل الفيديو", "اقفل كل التابات", "عرفت ازاي؟", "افتح ملف الميزانية", "Open YouTube"] {
            XCTAssertNil(ArabicCommand.restate(text), text)
        }
        // A complaint only leads to a new pick after Anees made one. “Close it” alone closes it.
        let complaint = "هذا ليس فيديو. فتحت اول فيديو من ناحية الشمال وكان اعلان ليس فيديو. فعاوزك تقفل التاب اللي انت فتحتها ورجعتنا على اليوتيوب"
        for after in [true, false] { XCTAssertEqual(ArabicCommand.restate(complaint, afterPick: after), "close this tab") }
        XCTAssertNil(ArabicCommand.restate("ده غلط"))
        XCTAssertEqual(ArabicCommand.restate("ده غلط", afterPick: true), "This is not the right video")
        XCTAssertEqual(ArabicCommand.clean("تمام. ابحث عن أغاني عمرو دياب لو سمحت"), "ابحث عن أغاني عمرو دياب")
        XCTAssertTrue(AgentPromptBuilder.isEmptyFiller("تمام. كويس. شكرا"))
        XCTAssertNotNil(ArabicCommand.missingTarget("افتح"))
        XCTAssertNil(ArabicCommand.missingTarget("افتح يوتيوب"))
        XCTAssertNotNil(ScreenQuestion.parse("تماما. حسنا. حسنا. عرفت ازاي؟"))
        XCTAssertNil(ScreenQuestion.parse("افتح اللينك ده ليه"))
    }

    func testCountingFromTheRightAndTheMiddle() throws {
        func x(_ command: String) throws -> Int? {
            guard case .click(let x, _, _, _) = try XCTUnwrap(OrdinalClickIntent.parse(command), command).resolve(in: Self.home)?.action else { return nil }
            return x
        }
        XCTAssertEqual(try x("Open the middle video"), 526)
        XCTAssertEqual(try x("Open the third video from the right"), 193)
        XCTAssertEqual(try x("Open the third video from the left"), 850)
        XCTAssertNil(try x("Open the fourth video from the right"))
        XCTAssertEqual(AgentStep.parse(#"{"action":"window","operation":"close","target":"Google Chrome"}"#)?.action, .windowAction(operation: "close_window", app: "Google Chrome"))
    }

    func testFixedRepliesHaveArabicWording() {
        let privacy = ["Allow this Anees app in System Settings → Privacy & Security → Accessibility. If Anees is already turned on after a rebuild, remove it (−), add this copy (+), then quit and reopen Anees.",
                       "Allow Anees in System Settings → Privacy & Security → Screen & System Audio Recording, then reopen Anees.", "Microphone access was denied."]
        for text in privacy + [
            "Click at (195, 578)", "Opened www.youtube.com.", "Opened “Clip 1”.", "Press command+w", "Stopped repeating “Click at (195, 578)” to avoid a loop.",
            "Click at (195, 578) changed the screen. Stopped before clicking the same spot again.", "No speech detected. Try again.", "Reached the 25-step limit. Say “continue” to keep going.",
            "Choose a visible point inside the active window, away from the menu bar, Dock and screen edges.", "Qwen returned an unreadable action step. Stopped safely.",
            "Battery is at 80% (charging).", "System volume set to 40%.", "Added worksheet “Budget” with the + button.", "Couldn’t find worksheet “Budget”.", "I couldn’t find Slack installed on this Mac.",
            "Step 2/25 · Planning next action…", "Paused (Manual input detected). Take over, type a redirect, or click Resume.", "The speech worker stopped. Try again.",
            "High-impact delete/removal action detected on Trash."
        ] {
            let said = ArabicReply.known(text) ?? ""
            XCTAssertTrue(!said.isEmpty && ArabicReply.isArabic(said), "\(text) → \(said)")
            XCTAssertFalse(said.contains("195"), said)
        }
        for text in privacy { XCTAssertEqual(DesktopAccess.privacySettingsURL(for: ArabicReply.known(text)!), DesktopAccess.privacySettingsURL(for: text), text) }
        XCTAssertNil(ArabicReply.known("The page talks about coffee and how to brew it."))
        XCTAssertFalse(ArabicReply.isArabic("The page is called قهوة and it is about coffee."))
        XCTAssertTrue(ArabicReply.isArabic("فتحت «How to brew coffee at home»."))
    }

    /// With Arabic selected, results, questions, errors and even an English reply from the model reach the person in Arabic.
    func testEveryReplyIsArabicWhenArabicIsSelected() async throws {
        let start = Page(title: "YouTube", gray: 1, labels: Self.home)
        final class English: ScriptProvider {
            override func generate(_ text: String, model: String, mode: String, prior: Data, update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                if text.hasPrefix("Translate") { prompts.append(text); update("الصفحة عن القهوة."); done(Data([1]), nil) }
                else { super.generate(text, model: model, mode: mode, prior: prior, update: update, done: done) }
            }
        }
        func run(_ goal: String, _ replies: [String], fail: Bool = false, translates: Bool = true) async throws -> (said: String, prompts: [String], actions: [AgentAction]) {
            let provider = translates ? English(replies) : ScriptProvider(replies)
            let result = try await converse([goal], provider: provider, start: start, language: "ar") { action, page in
                if fail { throw ScreenFailure(message: "An error nobody translated") }
                if case .click = action { return Page(title: "Clip", gray: 0.2, labels: []) }
                return page
            }
            defer { result.session.end() }
            return (result.session.messages.last?.text ?? "", provider.prompts, result.actions[0])
        }
        let opened = try await run("افتح تاني فيديو", [])
        XCTAssertEqual(opened.said, "فتحت «Clip».")
        guard case .click(526, _, _, _)? = opened.actions.first else { return XCTFail("\(opened.actions)") }
        let ask = try await run("افتح", [])
        XCTAssertTrue(ask.said.hasPrefix("أفتح إيه؟"), ask.said)
        XCTAssertTrue(ask.actions.isEmpty && ask.prompts.isEmpty)
        let english = try await run("Click on the thing over there", [#"{"action":"ask_user","question":"Which thing do you mean?"}"#])
        XCTAssertEqual(english.said, "الصفحة عن القهوة.")
        XCTAssertTrue(english.prompts[0].contains("Egyptian Arabic"))
        // The model may answer the translation request in English too.
        for (goal, reply, fail) in [("Click on the thing over there", #"{"action":"ask_user","question":"Which thing do you mean?"}"#, false), ("افتح تاني فيديو", "Still English", true)] {
            let said = try await run(goal, [reply], fail: fail, translates: false).said
            XCTAssertTrue(ArabicReply.isArabic(said) && !said.isEmpty, said)
        }
    }

    func testSpeechPrefersNaturalVoices() {
        let voices = [
            SpeechVoice(id: "com.apple.voice.super-compact.en-US.Samantha", name: "Samantha", language: "en-US", quality: 1),
            SpeechVoice(id: "com.apple.voice.compact.en-US.Samantha", name: "Samantha", language: "en-US", quality: 1),
            SpeechVoice(id: "com.apple.voice.premium.en-US.Ava", name: "Ava", language: "en-US", quality: 3),
            SpeechVoice(id: "joke", name: "Joke", language: "en-US", quality: 3, isNovelty: true),
            SpeechVoice(id: "ar.basic", name: "Majed", language: "ar-001", quality: 1)
        ]
        XCTAssertEqual(SpeechVoice.pick("en", preferred: "", from: voices)?.id, "com.apple.voice.premium.en-US.Ava")
        XCTAssertEqual(SpeechVoice.pick("en", preferred: "com.apple.voice.compact.en-US.Samantha", from: voices)?.name, "Samantha")
        XCTAssertEqual(SpeechVoice.pick("en", preferred: "removed", from: voices)?.id, "com.apple.voice.premium.en-US.Ava")
        XCTAssertNil(SpeechVoice.pick("ar", preferred: "", from: voices), "the system default is as good")
        XCTAssertEqual(SpeechVoice.choices("en", from: voices).map(\.id), ["com.apple.voice.premium.en-US.Ava", "com.apple.voice.compact.en-US.Samantha"])
        XCTAssertEqual(SpeechVoice.language(of: "Opened “Clip”."), "en")
        XCTAssertEqual(SpeechVoice.language(of: "محرك العربية في Finder بيشتغل"), "ar")
    }

    /// Plays at zero volume with the voices on this Mac. A turn must not end before its speech does.
    func testSpeechEndsAfterItIsHeard() async throws {
        let output = SpeechOutput()
        output.volume = 0
        var finished = 0
        output.onFinish = { finished += 1 }
        let voices = SpeechVoice.installed()
        for (language, text) in [("en", "A car engine burns fuel inside cylinders, and that pushes the pistons down."),
                                 ("ar", "محرك العربية بيحرق البنزين جوه السلندرات وده بيزق البستم.")] {
            finished = 0
            let started = Date()
            guard output.speak(text, language: language, voice: SpeechVoice.pick(language, preferred: "", from: voices)) else { continue }
            for _ in 0..<400 where finished == 0 { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(finished, 1, language)
            XCTAssertGreaterThan(-started.timeIntervalSinceNow, 2.5, language)
            XCTAssertFalse(output.isSpeaking)
        }
        finished = 0
        _ = output.speak("This is stopped early.", language: "en", voice: SpeechVoice.pick("en", preferred: "", from: voices))
        output.stop()
        try await Task.sleep(for: .milliseconds(1500))
        XCTAssertEqual(finished, 0)
    }

    func testNumbersAreWrittenOutForSpeech() {
        for (text, spoken) in [
            ("عندك 3 فيديوهات و 25 رسالة.", "عندك تلات فيديوهات و خمسة وعشرين رسالة."),
            ("عندك ٣ فيديوهات و٢٥ رسالة.", "عندك تلات فيديوهات وخمسة وعشرين رسالة."),
            ("ملف MP4", "ملف MP أربعة"),
            ("الساعة 7:45", "الساعة سبعة وخمسة وأربعين"),
            ("الساعة 3 و 10 دقايق", "الساعة تلاتة و عشر دقايق"),
            ("بـ $1,250 يعني 85%", "بـ ألف وميتين وخمسين دولار يعني خمسة وتمانين في المية"),
            ("سنة 2026", "سنة ألفين وستة وعشرين"),
            ("3.5 جيجا", "تلاتة نقطة خمسة جيجا"),
            ("0100200300", "صفر واحد صفر صفر اتنين صفر صفر تلاتة صفر صفر"),
            ("من غير أرقام", "من غير أرقام")
        ] { XCTAssertEqual(SpokenText.prepare(text, language: "ar"), spoken) }
        XCTAssertEqual(SpokenText.arabicNumber(1_111_000), "مليون ومية وحداشر ألف")
        XCTAssertEqual(SpokenText.arabicNumber(10_000), "عشر آلاف")
        for (text, spoken) in [
            ("It costs $12.50 at 7:45 PM in 2026.", "It costs 12 dollars and 50 cents at 7:45 PM in 2026."),
            ("There are 1,234 videos.", "There are one thousand two hundred thirty-four videos."),
            ("Version 2.5 has 3 parts.", "Version 2 point 5 has 3 parts."),
            ("Use 10.0.0.1 or MP4.", "Use 10.0.0.1 or MP4."),
            ("It is $1.", "It is 1 dollar.")
        ] { XCTAssertEqual(SpokenText.prepare(text, language: "en"), spoken) }
        XCTAssertEqual(SpokenText.prepare("Il y a 25 vidéos", language: "fr"), "Il y a 25 vidéos")
        XCTAssertEqual(SpokenText.sentences("One is 2.5. Two? تلاتة؟ 👍"), ["One is 2.5.", "Two?", "تلاتة؟"])
        let long = SpokenText.sentences(String(repeating: "a long clause, and more words ", count: 40))
        XCTAssertTrue(long.allSatisfy { $0.count <= 280 } && long.count > 3)
        XCTAssertEqual(long.joined(separator: " ").filter { $0 == "," }.count, 40)
    }

    /// Stands in for the helper program: answers each request after `reply` runs.
    private func fakeVoice(_ reply: String, idle: Duration = .seconds(60), patience: Duration = .seconds(20)) throws -> NaturalVoice {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("anees-voice-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        for sub in ["onnx", "voice_styles"] { try FileManager.default.createDirectory(at: folder.appendingPathComponent(sub), withIntermediateDirectories: true) }
        for file in ["duration_predictor.onnx", "text_encoder.onnx", "vector_estimator.onnx", "vocoder.onnx", "tts.json", "unicode_indexer.json"].map({ "onnx/" + $0 })
            + NaturalVoice.names.map({ "voice_styles/\($0).json" }) { try Data().write(to: folder.appendingPathComponent(file)) }
        let script = folder.appendingPathComponent("speak")
        // The rate is 8000. Each reply has 800 silent samples, which is a tenth of a second.
        try Data("""
        #!/bin/bash
        printf '\\0\\0\\0\\0\\100\\037\\0\\0'
        n=0
        while IFS= read -r line; do
            n=$((n + 1)); id=$(printf '%s' "$line" | /usr/bin/sed -E 's/.*"id":([0-9]+).*/\\1/')
            head() { printf "\\\\$(printf %03o "$id")\\0\\0\\0"; }
            \(reply)
        done
        """.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return NaturalVoice(executable: script, folder: folder, idle: idle, patience: patience)
    }
    private static let silence = "head; printf '\\040\\003\\0\\0'; /usr/bin/head -c 1600 /dev/zero"

    private func hear(_ output: SpeechOutput, _ text: String, _ voice: SpeechVoice) async throws -> Int {
        var finished = 0
        output.volume = 0
        output.onFinish = { finished += 1 }
        XCTAssertTrue(output.speak(text, language: "en", voice: voice))
        for _ in 0..<300 where output.isSpeaking { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(output.isSpeaking)
        return finished
    }

    func testSupertonicSpeaksInOrderAndUnloads() async throws {
        let natural = try fakeVoice(Self.silence, idle: .milliseconds(2500))
        let voices = natural.voices + [SpeechVoice(id: "ava", name: "Ava", language: "en-US", quality: 3)]
        XCTAssertEqual(natural.voices.count, 310)
        XCTAssertEqual(SpeechVoice.pick("en", preferred: "", from: voices)?.id, "supertonic.M1")
        XCTAssertEqual(SpeechVoice.pick("ar", preferred: "supertonic.F2", from: voices)?.name, "F2")
        XCTAssertEqual(SpeechVoice.pick("en", preferred: "ava", from: voices)?.name, "Ava")
        XCTAssertNil(SpeechVoice.pick("he", preferred: "supertonic.F2", from: voices), "Hebrew uses a Mac voice")
        let voice = try XCTUnwrap(SpeechVoice.pick("en", preferred: "", from: voices))
        let output = SpeechOutput(natural: natural)
        let heard = try await hear(output, "One. Two. Three.", voice)
        XCTAssertEqual(heard, 1)
        XCTAssertEqual(output.fallbacks, 0)
        XCTAssertTrue(natural.isRunning)
        for _ in 0..<100 where natural.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(natural.isRunning, "an idle helper gives its memory back")
        let again = try await hear(output, "Again.", voice)
        XCTAssertEqual(again, 1)
        XCTAssertEqual(output.fallbacks, 0)

        var finished = 0
        output.onFinish = { finished += 1 }
        _ = output.speak("One. Two. Three.", language: "en", voice: voice)
        output.stop()
        XCTAssertFalse(output.isSpeaking)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(finished, 0)
    }

    func testSupertonicFailureUsesAMacVoice() async throws {
        // A reported failure, a crash and a helper that never answers.
        for (reply, patience) in [("head; printf '\\377\\377\\377\\377'", 20.0), ("exit 1", 20), ("/bin/sleep 5", 0.4)] {
            let natural = try fakeVoice(reply, patience: .seconds(patience))
            let voice = try XCTUnwrap(natural.voices.first { $0.language == "en" })
            let output = SpeechOutput(natural: natural)
            let heard = try await hear(output, "One. Two.", voice)
            XCTAssertEqual(heard, 1, reply)
            XCTAssertEqual(output.fallbacks, 2, reply)
            natural.quit()
        }
    }

    /// Uses the packaged helper and the downloaded voice when both are present.
    func testInstalledSupertonicVoice() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let natural = NaturalVoice(executable: root.appendingPathComponent("Anees.app/Contents/Helpers/AneesSpeak"),
                                   folder: root.appendingPathComponent("models/supertonic-3"))
        guard natural.isInstalled else { throw XCTSkip("Build Anees and run ./download-voice.sh first.") }
        defer { natural.quit() }
        let sound: NaturalVoice.Sound? = await withCheckedContinuation { done in
            natural.request("أهلا! دي صفحة يوتيوب.", language: "ar", voice: "M1") { done.resume(returning: $0) }
        }
        let speech = try XCTUnwrap(sound)
        XCTAssertEqual(speech.rate, 44100)
        XCTAssertGreaterThan(speech.pcm.count, 44100 * 2)
        let peak = speech.pcm.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { abs(Int($0)) }.max() ?? 0 }
        XCTAssertGreaterThan(peak, 3000)
    }

    func testAnswerCardFitsItsScreen() throws {
        let flow = try XCTUnwrap(AnswerFlow(lines: ["Open the page -> Enter your password", "Enter your password -> Is it correct?",
                                                    "Is it correct? -> Home page | yes", "Is it correct? -> Try again | no", "Try again -> Enter your password"]))
        let drawing = try XCTUnwrap(PaintDrawing(svg: #"<svg viewBox="0 0 200 200"><circle cx="50" cy="130" r="30"/><circle cx="150" cy="130" r="30"/><path d="M50 130 L100 60 L150 130"/></svg>"#))
        let text = "This is a sign-in page. Enter your password, and the site checks it before it shows your home page."
        let samples: [(String, AnswerCard)] = [("text", AnswerCard(text: text, visual: nil)), ("flow", AnswerCard(text: text, visual: .flow(flow))),
                                               ("drawing", AnswerCard(text: text, visual: .drawing(drawing))),
                                               ("arabic", AnswerCard(text: "دي صفحة تسجيل الدخول. اكتب كلمة السر وبعدها هتظهر الصفحة الرئيسية.", visual: nil)),
                                               ("long", AnswerCard(text: String(repeating: text + " ", count: 14), visual: .flow(flow)))]
        for (name, card) in samples {
            let screen = CGRect(x: 0, y: 0, width: 900, height: 640)
            let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 900, pixelsHigh: 640, bitsPerSample: 8, samplesPerPixel: 4,
                                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSColor.gray.setFill(); screen.fill()
            let rect = card.draw(in: screen, background: .black, foreground: .white, accent: .systemTeal)
            NSGraphicsContext.restoreGraphicsState()
            XCTAssertTrue(screen.contains(rect), "\(name): \(rect)")
            let picture = XCTAttachment(data: try XCTUnwrap(rep.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
            picture.name = "card-\(name).png"
            picture.lifetime = .keepAlways
            add(picture)
        }
    }

    func testAgentReadsWhatEachStepChanged() async throws {
        let click = #"{"action":"click","x":511,"y":54}"#
        // A click that worked is reported, never repeated, and the model may then finish.
        let worked = try await replay("You have to close the tab, then YouTube is there", replies: [click, click, #"{"action":"done","summary":"Closed the tab."}"#]) {
            $0 == 0 ? 1 : 0.2
        }
        XCTAssertEqual(worked.actions.count, 1)
        XCTAssertTrue(worked.prompts[1].contains("the screen changed"), worked.prompts[1])
        XCTAssertTrue(worked.prompts[2].contains("already changed the screen"), worked.prompts[2])
        XCTAssertTrue(worked.prompts[0].contains(#"["command","w"]"#))
        XCTAssertEqual(worked.outcome, .verified("Closed the tab."))

        // A click that did nothing is reported too, and done right after it is not trusted.
        let missed = try await replay("Okay, go back again to YouTube.", replies: [#"{"action":"click","x":13,"y":98}"#, #"{"action":"done","summary":"Back."}"#]) { _ in 1 }
        XCTAssertTrue(missed.prompts[1].contains("no visible screen change"), missed.prompts[1])
        XCTAssertTrue(missed.prompts[0].contains("the page opened in its own tab"))
        XCTAssertEqual(missed.outcome?.tag, "Sent (unverified)")

        // Scrolling continues while the page moves and ends when it stops.
        let scroll = #"{"action":"scroll","direction":"up"}"#
        let scrolled = try await replay("Keep scrolling and scroll up slowly", replies: [scroll]) { CGFloat(min($0, 5)) * 0.18 }
        XCTAssertGreaterThanOrEqual(scrolled.actions.count, 6)
        XCTAssertLessThanOrEqual(scrolled.actions.count, 7)
        XCTAssertEqual(scrolled.outcome, .verified("Scrolled until the page stopped moving."))
    }

    func testVerifiedNeedsAnOpenedPageAndMovesFinish() async throws {
        // The screen changes (a hover effect), but the same page stays in front.
        let click = #"{"action":"click","x":800,"y":300}"#
        let done = #"{"action":"done","summary":"Opened."}"#
        let goal = "Click on the video which have a boy raising his hand."
        let same = try await replay(goal, replies: [click, done], titles: { "YouTube" }) { $0 == 0 ? 1 : 0.2 }
        XCTAssertEqual(same.outcome?.tag, "Sent (unverified)")
        XCTAssertTrue(same.prompts[1].contains("opened nothing"), same.prompts[1])
        var reads = 0
        let opened = try await replay(goal, replies: [click], titles: { reads += 1; return reads == 1 ? "YouTube" : "Raise your hand - YouTube" }) { $0 == 0 ? 1 : 0.2 }
        XCTAssertEqual(opened.outcome, .verified("Opened “Raise your hand - YouTube”."))

        // The relative move needs no model. A model move finishes the turn and gets the pointer position.
        let nudge = try await replay("This is not the first video. So move the mouse a little bit to the right.", replies: [done], pointer: (800, 300)) { _ in 1 }
        XCTAssertEqual(nudge.actions, [.move(x: 860, y: 300)])
        XCTAssertEqual(nudge.prompts.count, 0)
        let placed = try await replay("Move the mouse over the first two thumbnails", replies: [#"{"action":"mouse_move","x":380,"y":300}"#], pointer: (800, 300)) { _ in 1 }
        XCTAssertEqual(placed.actions.count, 1)
        XCTAssertTrue(placed.prompts[0].contains("Pointer now: x=800 y=300"))
        XCTAssertEqual(placed.outcome?.tag, "Verified")
    }

    func testMisheardCloseReachesTheModel() async throws {
        let ask = #"{"action":"ask_user","question":"Which one?"}"#
        let unknown = try await replay("Close zzqqxx vvkkjj", replies: [ask], fail: "zzqqxx vvkkjj is not currently running.") { _ in 1 }
        XCTAssertEqual(unknown.prompts.count, 1)
        XCTAssertTrue(unknown.prompts[0].contains("no app is called"))
        // The word “tape” means a tab only in a browser.
        let tab = try await replay("Close the current tape.", replies: [ask]) { _ in 1 }
        XCTAssertEqual(tab.actions, [.hotkey(modifiers: ["command"], key: "w")])
        XCTAssertEqual(tab.prompts.count, 0)
        XCTAssertEqual(tab.outcome?.tag, "Verified")
    }

    func testTelemetryLogsFailedAndInterruptedSteps() async throws {
        VoiceTelemetry.shared.clear()
        let image = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill(); return true
        }
        let cg = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let session = VoiceSession(provider: MockActionProvider(), model: "qwen.q4", mode: "Hybrid", close: {})
        session.muted = true
        session.startLiveStream = { desk in
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: cg))
        }
        struct NotRunning: LocalizedError { var errorDescription: String? { "It is not running." } }
        session.executeAgentAction = { _, _, _ in throw NotRunning() }
        session.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        try await Task.sleep(for: .milliseconds(50))

        // An instant command that fails keeps its action and the reason.
        session.submitDesktopText("Open Safari")
        for _ in 0..<50 where VoiceTelemetry.shared.commandHistory.last?.totalMs == nil {
            try await Task.sleep(for: .milliseconds(40))
        }
        let failed = try XCTUnwrap(VoiceTelemetry.shared.commandHistory.last)
        XCTAssertEqual(failed.route, "fast_path")
        XCTAssertEqual(failed.outcome, "Failed")
        XCTAssertEqual(failed.steps.map(\.result), ["Error: It is not running."])
        XCTAssertEqual(failed.steps.map(\.status), ["error"])

        // A new command closes the running one, even when its action ignores cancellation and fails late.
        var release: CheckedContinuation<Void, Never>?
        session.executeAgentAction = { _, _, _ in
            await withCheckedContinuation { release = $0 }
            throw NotRunning()
        }
        session.submitDesktopText("Open Safari")
        for _ in 0..<50 where release == nil { try await Task.sleep(for: .milliseconds(40)) }
        let late = try XCTUnwrap(release)
        session.executeAgentAction = { action, _, _ in action.title }
        session.submitDesktopText("Open Safari")
        late.resume()
        for _ in 0..<50 where VoiceTelemetry.shared.commandHistory.last?.totalMs == nil {
            try await Task.sleep(for: .milliseconds(40))
        }
        let history = VoiceTelemetry.shared.commandHistory
        XCTAssertEqual(history.map(\.outcome), ["Failed", "Interrupted", "Verified"])
        XCTAssertEqual(history.map(\.steps.count), [1, 1, 1])
        XCTAssertEqual(history[1].steps.map(\.result), ["Interrupted"])
        XCTAssertEqual(history[1].steps.map(\.status), ["cancelled"])
        session.end()

        // A step paused after its action returned keeps the result, and the report lists every kept command.
        let telemetry = VoiceTelemetry(fileLoggingEnabled: false)
        for index in 1...45 {
            telemetry.beginCommand(turnId: "t\(index)", command: "command \(index).", source: "typed", model: "qwen.q4", mode: "Hybrid")
        }
        telemetry.beginStep(turnId: "t45", step: 1, action: "Click", thought: "")
        telemetry.stepReturned(turnId: "t45", step: 1, result: "Clicked")
        telemetry.closeOpenStep(turnId: "t45", outcome: "Paused")
        telemetry.closeOpenStep(turnId: "t45", outcome: "Paused")
        XCTAssertEqual(telemetry.commandHistory.last?.steps.map(\.result), ["Paused after: Clicked"])
        let report = telemetry.diagnosticReport()
        XCTAssertFalse(report.contains("\"command 5.\""))
        XCTAssertTrue(report.contains("\"command 6.\""))
        XCTAssertTrue(report.contains("\"command 45.\""))
    }

    func testTelemetryRestoresCommandsAfterACrash() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("anees-restore-\(UUID().uuidString)")
        let file = folder.appendingPathComponent("voice-pipeline.jsonl")
        defer { try? FileManager.default.removeItem(at: folder) }
        let crashed = VoiceTelemetry(logFileURL: file, fileLoggingEnabled: true)
        crashed.beginCommand(turnId: "first", command: "ارسم ولد", source: "speech", model: "qwen.q4", mode: "Hybrid")
        crashed.recordStepSummary(turnId: "first", step: 1, action: "Draw", thought: "", result: "Drew it", status: "ok", durationMs: 5)
        crashed.record(stage: "turn.summary", durationMs: 9, turnId: "first", meta: ["outcome": "Verified", "route": "agent_loop"])
        crashed.beginCommand(turnId: "second", command: "امسح", source: "speech", model: "qwen.q4", mode: "Hybrid")
        crashed.flushFile()

        let relaunched = VoiceTelemetry(logFileURL: file, fileLoggingEnabled: true)
        relaunched.beginCommand(turnId: "third", command: "new", source: "typed", model: "qwen.q4", mode: "Hybrid")
        await relaunched.restorePreviousSession()
        await relaunched.restorePreviousSession()
        XCTAssertEqual(relaunched.commandHistory.map(\.id), ["first", "second", "third"])
        XCTAssertEqual(relaunched.commandHistory.map(\.outcome), ["Verified", "Interrupted", "Running…"])
        XCTAssertEqual(relaunched.commandHistory[0].steps.map(\.result), ["Drew it"])
        XCTAssertEqual(relaunched.recentEvents.count, 5)
    }

    func testPaintDrawingKeepsProportionsAndAvoidsExistingInk() throws {
        // A car as the local model writes it: fenced, with stroke-width beside width, and cut off.
        let reply = """
        ```svg
        <svg viewBox="0 0 200 200"><path id="body" d="M20 130 L20 100 L60 100 L75 70 L140 70 L155 100 L180 100 L180 130 Z"/>
        <circle cx="50" cy="130" r="15"/><circle cx="150" cy="130" r="3"/>
        <rect stroke-width="2" x="80" y="75" width="50" height="20"/><circle cx="1
        """
        let drawing = try XCTUnwrap(PaintDrawing(svg: reply))
        XCTAssertEqual(drawing.outlines.count, 4)
        XCTAssertNil(PaintDrawing(svg: #"{"action":"done"}"#))
        let window = drawing.outlines[3].map(\.x)
        XCTAssertEqual((window.max() ?? 0) - (window.min() ?? 0), 50, accuracy: 0.01)

        // Wheels stay round in pixels on a wide canvas, and the small one keeps its size and centre.
        let aspect: CGFloat = 1.6
        let box = PaintLayout(aspect: aspect, ink: []).box(for: drawing.bounds.size, placement: .automatic)
        let shapes = drawing.shapes(in: box)
        let wheel = shapes[1].boundingBox(), hub = shapes[2].boundingBox(), body = shapes[0].boundingBox()
        XCTAssertEqual(CGFloat(wheel.maxX - wheel.minX) * aspect, CGFloat(wheel.maxY - wheel.minY), accuracy: 4)
        XCTAssertEqual(CGFloat(hub.maxY - hub.minY) / CGFloat(wheel.maxY - wheel.minY), 0.2, accuracy: 0.05)
        XCTAssertGreaterThan(CGFloat(body.maxX - body.minX) * aspect, CGFloat(body.maxY - body.minY) * 2)

        let ink = stride(from: 5, to: 500, by: 10).flatMap { x in stride(from: 205, to: 800, by: 10).map { CGPoint(x: x, y: $0) } }
        let layout = PaintLayout(aspect: aspect, ink: ink)
        for placement in [PaintDrawingRequest.Placement.automatic, .region(horizontal: 1, vertical: -1), .relative(.beside, to: "a cat")] {
            let free = layout.box(for: drawing.bounds.size, placement: placement, reference: CGRect(x: 0, y: 200, width: 500, height: 600))
            XCTAssertFalse(ink.contains { free.contains($0) }, "\(placement)")
            XCTAssertTrue(CGRect(x: 0, y: 0, width: 1000, height: 1000).contains(free))
        }
        let top = layout.box(for: drawing.bounds.size, placement: .region(horizontal: nil, vertical: -1))
        XCTAssertLessThan(top.maxY, 540)

        // Polygon points written SVG-style inside JSON used to vanish without a word.
        let hull = try XCTUnwrap(AgentStep.parse(#"{"action":"canvas_shapes","shapes":[{"kind":"polygon","points":"250,650 300,750 700,750 750,650"}]}"#))
        guard case .drawCanvasShapes(let hullShapes, _, _) = hull.action else { return XCTFail("Expected the hull") }
        XCTAssertEqual(hullShapes.first?.points.count, 4)
    }

    func testPaintDrawsRequestedPictureOnUsedCanvas() async throws {
        final class PictureProvider: NSObject, AneesVoiceProvider {
            var prompts: [String] = []
            var agentCalls = 0
            var visionCalls = 0
            func unavailableReason(_ model: String, mode: String) -> String? { nil }
            func generate(_ text: String, model: String, mode: String, prior: Data,
                          update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) { done(Data(), nil) }
            func generateAgentText(_ text: String, model: String, mode: String,
                                   update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                agentCalls += 1
                done(Data(), nil)
            }
            func generatePicture(_ text: String, model: String, mode: String,
                                 update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                prompts.append(text)
                update(#"<svg viewBox="0 0 200 200"><polygon points="20,130 180,130 150,170 50,170"/><line x1="100" y1="130" x2="100" y2="40"/></svg>"#)
                done(Data(), nil)
            }
            func generateLiveAgent(_ text: String, model: String, mode: String, stamp: String, ocr: String,
                                   update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                visionCalls += 1
                done(Data(), nil)
            }
            func cancelGeneration() {}
        }
        func canvas(_ ovals: [NSRect]) throws -> CGImage {
            let image = NSImage(size: NSSize(width: 800, height: 500), flipped: true) { rect in
                NSColor.white.setFill(); rect.fill()
                NSColor.black.setStroke()
                for oval in ovals { let path = NSBezierPath(ovalIn: oval); path.lineWidth = 2; path.stroke() }
                return true
            }
            var rect = NSRect(origin: .zero, size: image.size)
            return try XCTUnwrap(image.cgImage(forProposedRect: &rect, context: nil, hints: nil))
        }
        // The canvas already holds a drawing on the left, as in the reported session.
        let old = NSRect(x: 100, y: 120, width: 200, height: 250)
        let before = try canvas([old]), after = try canvas([old, NSRect(x: 330, y: 80, width: 420, height: 380)])
        let labels = [DesktopLabel(text: "Pencil", x: 22, y: 80, rect: CGRect(x: 0.01, y: 0.06, width: 0.028, height: 0.032), role: "button")]
        let provider = PictureProvider()
        let settings = CopilotSettings(defaults: UserDefaults(suiteName: "test-picture-\(UUID().uuidString)")!)
        settings.actionSpeed = .fast
        let session = VoiceSession(provider: provider, model: "qwen.iq2", mode: "Hybrid", settings: settings, close: {})
        session.muted = true
        session.overrideFrontAppName = "ItsPaint"
        var desktop: LiveDesktop?
        var drawn: [CanvasShape] = []
        session.startLiveStream = { desk in
            desktop = desk
            for _ in 0..<2 { desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: before), labels: labels) }
        }
        session.executeAgentAction = { action, _, _ in
            if case .drawCanvasShapes(let shapes, _, let tool) = action {
                XCTAssertEqual(tool, "pencil")
                drawn = shapes
                desktop?.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: after), labels: labels)
            }
            return "Drew 2 shapes (2 strokes)."
        }
        session.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        for _ in 0..<25 where session.phase != .idle { try await Task.sleep(for: .milliseconds(20)) }
        session.submitDesktopText("Please draw a ship.")
        for _ in 0..<150 where session.phase != .idle { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(provider.prompts.count, 1)
        XCTAssertEqual(provider.agentCalls, 0)
        XCTAssertEqual(provider.visionCalls, 0)
        XCTAssertTrue(provider.prompts.first?.contains("picture: a ship") == true)
        XCTAssertEqual(session.lastActionOutcome, .verified("Drew a ship."))
        XCTAssertEqual(drawn.count, 2)
        // To the right of the old drawing, whose right edge is at 300 of 800 pixels.
        XCTAssertGreaterThan(drawn.map { $0.boundingBox().minX }.min() ?? 0, 340)
        session.end()
    }

    func testPaintToolRestorationAfterClearAndNonDrawingToolRecovery() async throws {
        // 1. Word-boundary matching: "Open" must never match "pen"; property controls like "Brush Size"
        // or "Select All" must be ignored; toolbar tabs/toggles and shortcut suffixes like "Pencil (P)" match.
        let trickyLabels = [
            DesktopLabel(text: "Open", x: 30, y: 24, role: "button"),
            DesktopLabel(text: "Select All", x: 90, y: 24, role: "button"),
            DesktopLabel(text: "Brush Size", x: 20, y: 260, role: "button"),
            DesktopLabel(text: "Line Width", x: 20, y: 300, role: "button"),
            DesktopLabel(text: "Select", x: 20, y: 60, role: "toggle", value: "selected"),
            DesktopLabel(text: "Pencil (P)", x: 20, y: 120, role: "tab"),
            DesktopLabel(text: "Brush", x: 20, y: 160, role: "button")
        ]
        XCTAssertEqual(PaintToolResolver.selectedTool(in: trickyLabels), "select")
        let resolvedPencil = try XCTUnwrap(PaintToolResolver.resolve(tool: "pencil", in: trickyLabels))
        XCTAssertEqual(resolvedPencil.label.text, "Pencil (P)")
        XCTAssertFalse(resolvedPencil.alreadySelected)

        // When only "Open" is present (no actual pencil/pen tool), resolving "pencil" must return nil.
        XCTAssertNil(PaintToolResolver.resolve(tool: "pencil", in: [DesktopLabel(text: "Open", x: 30, y: 24, role: "button")]))

        // 2. resolveDrawingTool never trusts stale memory and always switches off Select/non-drawing tools.
        let selectActivePlan = try XCTUnwrap(PaintToolResolver.resolveDrawingTool(
            requestedTool: "pencil", hasCurves: true, forceClick: false, in: trickyLabels
        ))
        XCTAssertEqual(selectActivePlan.canonical, "pencil")
        XCTAssertTrue(selectActivePlan.needsClick)

        // Even when requestedTool is nil or mistakenly "select", it clicks Pencil instead of dragging with Select.
        let nilToolPlan = try XCTUnwrap(PaintToolResolver.resolveDrawingTool(
            requestedTool: nil, hasCurves: false, forceClick: false, in: trickyLabels
        ))
        XCTAssertEqual(nilToolPlan.canonical, "pencil")
        XCTAssertTrue(nilToolPlan.needsClick)
        let selectRequestedPlan = try XCTUnwrap(PaintToolResolver.resolveDrawingTool(
            requestedTool: "select", hasCurves: false, forceClick: false, in: trickyLabels
        ))
        XCTAssertEqual(selectRequestedPlan.canonical, "pencil")
        XCTAssertTrue(selectRequestedPlan.needsClick)

        // Apps that omit AX selected state (value: nil) still require clicking Pencil so stale memory never skips it.
        let noStateLabels = [
            DesktopLabel(text: "Select", x: 20, y: 60, role: "button"),
            DesktopLabel(text: "Pencil", x: 20, y: 120, role: "button"),
            DesktopLabel(text: "Brush", x: 20, y: 160, role: "button")
        ]
        let noStatePlan = try XCTUnwrap(PaintToolResolver.resolveDrawingTool(
            requestedTool: "pencil", hasCurves: true, forceClick: false, in: noStateLabels
        ))
        XCTAssertEqual(noStatePlan.canonical, "pencil")
        XCTAssertTrue(noStatePlan.needsClick)

        // When live AX confirms Pencil is selected, needsClick is false UNLESS forceClick is true (post-clear).
        let pencilSelectedLabels = [
            DesktopLabel(text: "Select", x: 20, y: 60, role: "button"),
            DesktopLabel(text: "Pencil", x: 20, y: 120, role: "button", value: "selected"),
            DesktopLabel(text: "Line", x: 20, y: 200, role: "button")
        ]
        let alreadyActivePlan = try XCTUnwrap(PaintToolResolver.resolveDrawingTool(
            requestedTool: "pencil", hasCurves: true, forceClick: false, in: pencilSelectedLabels
        ))
        XCTAssertEqual(alreadyActivePlan.canonical, "pencil")
        XCTAssertFalse(alreadyActivePlan.needsClick)

        let postClearPlan = try XCTUnwrap(PaintToolResolver.resolveDrawingTool(
            requestedTool: "pencil", hasCurves: true, forceClick: true, in: pencilSelectedLabels
        ))
        XCTAssertEqual(postClearPlan.canonical, "pencil")
        XCTAssertTrue(postClearPlan.needsClick)

        // Curves require switching from Line to Pencil/Brush.
        let lineSelectedLabels = [
            DesktopLabel(text: "Line", x: 20, y: 80, role: "button", value: "selected"),
            DesktopLabel(text: "Brush", x: 20, y: 160, role: "button")
        ]
        let curveFromLinePlan = try XCTUnwrap(PaintToolResolver.resolveDrawingTool(
            requestedTool: nil, hasCurves: true, forceClick: false, in: lineSelectedLabels
        ))
        XCTAssertEqual(curveFromLinePlan.canonical, "brush")
        XCTAssertTrue(curveFromLinePlan.needsClick)

        // 3. PaintCanvasState.recordClear invalidates tracked activeTool.
        var state = PaintCanvasState()
        state.activeTool = "pencil"
        state.recordClear(blank: true)
        XCTAssertNil(state.activeTool)

        // 4. End-to-end: "Clear the screen." then "Draw a flower." in ItsPaint restores Pencil after clearing
        // and still enforces Pencil even if ItsPaint reports Select as active on the next turn.
        final class FlowerAfterClearProvider: NSObject, AneesVoiceProvider {
            var calls = 0
            func unavailableReason(_ model: String, mode: String) -> String? { nil }
            func generate(_ text: String, model: String, mode: String, prior: Data,
                          update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                done(Data(), nil)
            }
            func generateAgentText(_ text: String, model: String, mode: String,
                                   update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                calls += 1
                // Omit explicit "tool" to verify VoiceSession + PaintToolResolver still force pencil when Select is active.
                update(#"{"action":"canvas_shapes","shapes":[{"kind":"circle","cx":500,"cy":320,"r":48},{"kind":"petal","cx":500,"cy":320,"r":125,"count":6}]}"#)
                done(Data(), nil)
            }
            func generateLiveAgent(_ text: String, model: String, mode: String, stamp: String, ocr: String,
                                   update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
                calls += 1
                update(#"{"action":"canvas_shapes","shapes":[{"kind":"circle","cx":500,"cy":320,"r":48},{"kind":"petal","cx":500,"cy":320,"r":125,"count":6}]}"#)
                done(Data(), nil)
            }
            func cancelGeneration() {}
        }
        let whiteImg: CGImage = try {
            let img = NSImage(size: NSSize(width: 800, height: 500), flipped: true) { rect in
                NSColor.white.setFill(); rect.fill(); return true
            }
            var r = NSRect(origin: .zero, size: img.size)
            return try XCTUnwrap(img.cgImage(forProposedRect: &r, context: nil, hints: nil))
        }()
        let strokedImg: CGImage = try {
            let img = NSImage(size: NSSize(width: 800, height: 500), flipped: true) { rect in
                NSColor.white.setFill(); rect.fill()
                NSColor.black.setStroke()
                let p = NSBezierPath(ovalIn: NSRect(x: 340, y: 120, width: 120, height: 120))
                p.lineWidth = 2; p.stroke()
                return true
            }
            var r = NSRect(origin: .zero, size: img.size)
            return try XCTUnwrap(img.cgImage(forProposedRect: &r, context: nil, hints: nil))
        }()
        let provider = FlowerAfterClearProvider()
        let settings = CopilotSettings(defaults: UserDefaults(suiteName: "test-clear-then-flower-\(UUID().uuidString)")!)
        settings.actionSpeed = .fast
        let session = VoiceSession(provider: provider, model: "qwen.iq2", mode: "Hybrid", settings: settings, close: {})
        session.muted = true
        session.overrideFrontAppName = "ItsPaint"
        var deskRef: LiveDesktop?
        var actions: [AgentAction] = []
        session.startLiveStream = { desk in
            deskRef = desk
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: strokedImg), labels: pencilSelectedLabels)
            desk.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: strokedImg), labels: pencilSelectedLabels)
        }
        session.executeAgentAction = { action, _, _ in
            actions.append(action)
            switch action {
            case .key(let k) where k == "backspace":
                // Simulate ItsPaint switching to Select after Command+A + Backspace.
                deskRef?.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: whiteImg), labels: trickyLabels)
            case .drawCanvasShapes:
                deskRef?.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: strokedImg), labels: pencilSelectedLabels)
                return "Drew 2 shapes (7 strokes)."
            default:
                break
            }
            return action.title
        }
        session.toggleHandsFree(shareDesktop: true, controls: true, typedOnly: true, agentMode: true, agentAutoRun: true)
        for _ in 0..<25 where session.phase != .idle { try await Task.sleep(for: .milliseconds(20)) }

        session.submitDesktopText("Clear the screen.")
        for _ in 0..<120 where session.phase != .idle { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(session.lastActionOutcome, .verified("Cleared the canvas."))
        XCTAssertEqual(actions, [.hotkey(modifiers: ["command"], key: "a"), .key(name: "backspace"), .selectTool(name: "pencil")])

        // Even if Select is active again before the flower turn, drawCanvasShapes must request Pencil.
        deskRef?.injectTestFrame(DesktopFrame(display: CGMainDisplayID(), image: whiteImg), labels: trickyLabels)
        actions.removeAll()
        session.submitDesktopText("Draw a flower.")
        for _ in 0..<150 where session.phase != .idle { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(session.lastActionOutcome, .verified("Drew 2 shapes (7 strokes)."))
        let drawAction = actions.first { if case .drawCanvasShapes = $0 { return true }; return false }
        guard case .drawCanvasShapes(_, _, let resolvedTool) = drawAction else {
            return XCTFail("Expected drawCanvasShapes action")
        }
        XCTAssertEqual(resolvedTool, "pencil")
        session.end()
    }

    // MARK: - Full macOS System Control, N-Pane Tiling & System Settings Tests

    func testTileRectCalculatorAllCountsAndCoordinateConversion() {
        let landscape = CGRect(x: 0, y: 60, width: 1728, height: 1020) // Dock 60px bottom, Menu Bar 37px top on 1117px screen
        let primaryHeight: CGFloat = 1117

        for n in 1...12 {
            let frames = TileRectCalculator.computeFrames(count: n, visibleFrame: landscape, layout: .auto, gap: 0)
            XCTAssertEqual(frames.count, n, "Expected \(n) frames")
            var totalArea: CGFloat = 0
            for i in 0..<frames.count {
                let f = frames[i]
                XCTAssertGreaterThan(f.width, 0)
                XCTAssertGreaterThan(f.height, 0)
                XCTAssertGreaterThanOrEqual(f.minX, landscape.minX - 1)
                XCTAssertLessThanOrEqual(f.maxX, landscape.maxX + 1)
                XCTAssertGreaterThanOrEqual(f.minY, landscape.minY - 1)
                XCTAssertLessThanOrEqual(f.maxY, landscape.maxY + 1)
                totalArea += f.width * f.height
                // Zero pairwise overlaps
                for j in (i + 1)..<frames.count {
                    let inter = f.intersection(frames[j])
                    XCTAssertTrue(inter.isNull || inter.width <= 0.5 || inter.height <= 0.5,
                                  "Unexpected overlap for N=\(n) panes \(i) and \(j): \(inter)")
                }
            }
            let expectedArea = landscape.width * landscape.height
            XCTAssertEqual(totalArea, expectedArea, accuracy: expectedArea * 0.01, "Full coverage for N=\(n)")
        }

        // Verify exact landscape row distributions for 2..8
        XCTAssertEqual(TileRectCalculator.rowCounts(for: 2, aspectRatio: 1.6), [2])
        XCTAssertEqual(TileRectCalculator.rowCounts(for: 3, aspectRatio: 1.6), [3])
        XCTAssertEqual(TileRectCalculator.rowCounts(for: 4, aspectRatio: 1.6), [2, 2])
        XCTAssertEqual(TileRectCalculator.rowCounts(for: 5, aspectRatio: 1.6), [2, 3])
        XCTAssertEqual(TileRectCalculator.rowCounts(for: 6, aspectRatio: 1.6), [3, 3])
        XCTAssertEqual(TileRectCalculator.rowCounts(for: 7, aspectRatio: 1.6), [3, 4])
        XCTAssertEqual(TileRectCalculator.rowCounts(for: 8, aspectRatio: 1.6), [4, 4])

        // Verify portrait stacking for N=2 and main_left for N=4
        XCTAssertEqual(TileRectCalculator.rowCounts(for: 2, aspectRatio: 0.6), [1, 1])
        let mainLeft = TileRectCalculator.computeFrames(count: 4, visibleFrame: landscape, layout: .mainLeft, gap: 0, ratio: 0.6)
        XCTAssertEqual(mainLeft.count, 4)
        XCTAssertEqual(mainLeft[0].width, (landscape.width * 0.6).rounded(), accuracy: 2)
        XCTAssertEqual(mainLeft[0].height, landscape.height, accuracy: 2)

        // Verify AppKit bottom-left -> AX top-left conversion (primary & secondary displays)
        let topLeftAppKit = CGRect(x: 0, y: 570, width: 864, height: 510)
        let topLeftAX = TileRectCalculator.appKitToAX(topLeftAppKit, primaryScreenHeight: primaryHeight)
        XCTAssertEqual(topLeftAX.origin.x, 0)
        XCTAssertEqual(topLeftAX.origin.y, 37) // 1117 - (570 + 510) = 37 (menu bar height)
        XCTAssertEqual(topLeftAX.size.width, 864)
        XCTAssertEqual(topLeftAX.size.height, 510)
    }

    func testTileWindowsIntentAndJSONParsing() throws {
        // Arbitrary counts (2..8)
        let s4 = try XCTUnwrap(AgentFastPath.parse("Split the screen into 4 sections"))
        XCTAssertEqual(s4.action, .tileWindows(targets: [], count: 4, layout: .auto, displayIndex: nil, swapIndices: nil, restore: false))

        let s7 = try XCTUnwrap(AgentFastPath.parse("Divide screen into 7 panes"))
        XCTAssertEqual(s7.action, .tileWindows(targets: [], count: 7, layout: .auto, displayIndex: nil, swapIndices: nil, restore: false))

        let s8 = try XCTUnwrap(AgentFastPath.parse("Tile the top 8 windows on display 2"))
        XCTAssertEqual(s8.action, .tileWindows(targets: [], count: 8, layout: .auto, displayIndex: 2, swapIndices: nil, restore: false))

        // Named folders & apps
        let folders = try XCTUnwrap(AgentFastPath.parse("Split Downloads, Desktop, and Documents into 3"))
        XCTAssertEqual(folders.action, .tileWindows(
            targets: [.folder("downloads"), .folder("desktop"), .folder("documents")],
            count: 3, layout: .auto, displayIndex: nil, swapIndices: nil, restore: false
        ))

        let leftRight = try XCTUnwrap(AgentFastPath.parse("Put Safari on the left and Notes on the right"))
        XCTAssertEqual(leftRight.action, .tileWindows(
            targets: [.app("Safari"), .app("Notes")],
            count: 2, layout: .leftRight, displayIndex: nil, swapIndices: nil, restore: false
        ))

        // Swap & undo
        let swap = try XCTUnwrap(AgentFastPath.parse("Swap window 1 and 2"))
        XCTAssertEqual(swap.action, .tileWindows(targets: [], count: nil, layout: .auto, displayIndex: nil, swapIndices: TileSwapPair(first: 1, second: 2), restore: false))

        let undo = try XCTUnwrap(AgentFastPath.parse("Undo screen split"))
        XCTAssertEqual(undo.action, .tileWindows(targets: [], count: nil, layout: .auto, displayIndex: nil, swapIndices: nil, restore: true))

        // Arabic split & restore
        let arSplit = try XCTUnwrap(AgentFastPath.parse("قسم الشاشة 6 أجزاء"))
        XCTAssertEqual(arSplit.action, .tileWindows(targets: [], count: 6, layout: .auto, displayIndex: nil, swapIndices: nil, restore: false))

        let arRestore = try XCTUnwrap(AgentFastPath.parse("رجع النوافذ"))
        XCTAssertEqual(arRestore.action, .tileWindows(targets: [], count: nil, layout: .auto, displayIndex: nil, swapIndices: nil, restore: true))

        // Model JSON decoding
        let jsonStep = try XCTUnwrap(AgentStep.parse(#"{"action":"tile_windows","targets":["Safari","folder:Downloads","Notes"],"count":3,"layout":"columns"}"#))
        XCTAssertEqual(jsonStep.action, .tileWindows(
            targets: [.app("Safari"), .folder("Downloads"), .app("Notes")],
            count: 3, layout: .columns, displayIndex: nil, swapIndices: nil, restore: false
        ))
    }

    func testSystemControlIntentAndJSONParsing() throws {
        let bUp = try XCTUnwrap(AgentFastPath.parse("Increase screen brightness"))
        XCTAssertEqual(bUp.action, .systemControl(category: "brightness", operation: "increase", target: nil, value: nil))

        let bSet = try XCTUnwrap(AgentFastPath.parse("Set brightness to 70%"))
        XCTAssertEqual(bSet.action, .systemControl(category: "brightness", operation: "set", target: nil, value: "70%"))

        let arBright = try XCTUnwrap(AgentFastPath.parse("ارفع السطوع"))
        XCTAssertEqual(arBright.action, .systemControl(category: "brightness", operation: "increase", target: nil, value: nil))

        let mute = try XCTUnwrap(AgentFastPath.parse("Mute volume"))
        XCTAssertEqual(mute.action, .systemControl(category: "volume", operation: "mute", target: nil, value: nil))

        let dark = try XCTUnwrap(AgentFastPath.parse("Turn on Dark Mode"))
        XCTAssertEqual(dark.action, .systemControl(category: "appearance", operation: "dark_mode", target: nil, value: "dark"))

        let bat = try XCTUnwrap(AgentFastPath.parse("What's my battery percentage?"))
        XCTAssertEqual(bat.action, .systemQuery(topic: "battery"))

        let kb = try XCTUnwrap(AgentFastPath.parse("Switch keyboard language to Arabic"))
        XCTAssertEqual(kb.action, .systemControl(category: "keyboard", operation: "input_source", target: "arabic", value: nil))

        let dock = try XCTUnwrap(AgentFastPath.parse("Auto hide the Dock"))
        XCTAssertEqual(dock.action, .systemControl(category: "dock", operation: "autohide", target: nil, value: "on"))

        // Model JSON parsing
        let parsedCtrl = try XCTUnwrap(AgentStep.parse(#"{"action":"system_control","category":"brightness","operation":"set","value":65}"#))
        XCTAssertEqual(parsedCtrl.action, .systemControl(category: "brightness", operation: "set", target: nil, value: "65%"))

        let parsedQuery = try XCTUnwrap(AgentStep.parse(#"{"action":"system_query","topic":"wifi"}"#))
        XCTAssertEqual(parsedQuery.action, .systemQuery(topic: "wifi"))
    }

    func testSystemSettingsCatalogAndNotificationsIntent() throws {
        // Every catalog pane must produce a valid x-apple.systempreferences: URL
        XCTAssertGreaterThanOrEqual(MacSystemSettingsCatalog.allPanes.count, 35)
        for pane in MacSystemSettingsCatalog.allPanes {
            let url = try XCTUnwrap(pane.url, "Invalid URL for \(pane.id)")
            XCTAssertEqual(url.scheme, "x-apple.systempreferences", pane.id)
        }
        XCTAssertEqual(MacSystemSettingsCatalog.resolve("notifications")?.id, "notifications")
        XCTAssertEqual(MacSystemSettingsCatalog.resolve("bluetooth")?.id, "bluetooth")
        XCTAssertEqual(MacSystemSettingsCatalog.resolve("privacy accessibility")?.id, "privacy_accessibility")
        XCTAssertEqual(MacSystemSettingsCatalog.resolve("الإشعارات")?.id, "notifications")

        // Per-app notification voice intents (English & Arabic)
        let slackOff = try XCTUnwrap(AgentFastPath.parse("Turn off notifications for Slack"))
        XCTAssertEqual(slackOff.action, .openSystemSetting(
            pane: "notifications", targetApp: "Slack", settingQuery: "Allow notifications", desiredState: "off", autoClose: false
        ))

        let outlookOn = try XCTUnwrap(AgentFastPath.parse("Enable notifications for Outlook"))
        XCTAssertEqual(outlookOn.action, .openSystemSetting(
            pane: "notifications", targetApp: "Outlook", settingQuery: "Allow notifications", desiredState: "on", autoClose: false
        ))

        let arNotif = try XCTUnwrap(AgentFastPath.parse("أوقف إشعارات واتساب"))
        XCTAssertEqual(arNotif.action, .openSystemSetting(
            pane: "notifications", targetApp: "WhatsApp", settingQuery: "Allow notifications", desiredState: "off", autoClose: false
        ))

        let openBT = try XCTUnwrap(AgentFastPath.parse("Open Bluetooth settings"))
        XCTAssertEqual(openBT.action, .openSystemSetting(
            pane: "bluetooth", targetApp: nil, settingQuery: nil, desiredState: "open", autoClose: false
        ))

        // Model JSON parsing
        let parsedSetting = try XCTUnwrap(AgentStep.parse(#"{"action":"open_system_setting","pane":"notifications","target_app":"Mail","query":"Allow notifications","state":false,"auto_close":true}"#))
        XCTAssertEqual(parsedSetting.action, .openSystemSetting(
            pane: "notifications", targetApp: "Mail", settingQuery: "Allow notifications", desiredState: "off", autoClose: true
        ))
    }

    func testSystemControlSafetyInterceptorGuards() {
        // Benign reversible controls & tiling pass automatically
        let bright = AgentStep(thought: "Increase brightness", action: .systemControl(category: "brightness", operation: "increase", target: nil, value: nil))
        XCTAssertEqual(SafetyInterceptor.evaluate(step: bright, frontApp: "Safari", nearbyLabels: []), .allow)

        let query = AgentStep(thought: "Check battery", action: .systemQuery(topic: "battery"))
        XCTAssertEqual(SafetyInterceptor.evaluate(step: query, frontApp: "Safari", nearbyLabels: []), .allow)

        let tile = AgentStep(thought: "Split 4", action: .tileWindows(targets: [], count: 4, layout: .auto, displayIndex: nil, swapIndices: nil, restore: false))
        XCTAssertEqual(SafetyInterceptor.evaluate(step: tile, frontApp: "Finder", nearbyLabels: []), .allow)

        let notif = AgentStep(thought: "Toggle Slack notifications", action: .openSystemSetting(pane: "notifications", targetApp: "Slack", settingQuery: "Allow notifications", desiredState: "off", autoClose: false))
        XCTAssertEqual(SafetyInterceptor.evaluate(step: notif, frontApp: "System Settings", nearbyLabels: []), .allow)

        // Disruptive / security-sensitive controls ALWAYS require confirmation
        let restart = AgentStep(thought: "Restart Mac", action: .systemControl(category: "power", operation: "restart", target: nil, value: nil))
        XCTAssertTrue(SafetyInterceptor.evaluate(step: restart, frontApp: "Finder", nearbyLabels: []).requiresConfirmation)

        let trash = AgentStep(thought: "Empty Trash", action: .systemControl(category: "finder", operation: "empty_trash", target: nil, value: nil))
        XCTAssertTrue(SafetyInterceptor.evaluate(step: trash, frontApp: "Finder", nearbyLabels: []).requiresConfirmation)

        let privacyEdit = AgentStep(thought: "Disable FileVault", action: .openSystemSetting(pane: "filevault", targetApp: nil, settingQuery: "FileVault", desiredState: "off", autoClose: false))
        XCTAssertTrue(SafetyInterceptor.evaluate(step: privacyEdit, frontApp: "System Settings", nearbyLabels: []).requiresConfirmation)

        // Hard-blocked destructive OS actions
        if case .blocked = MacSystemController.safetyClassification(category: "general", operation: "erase_all_content") {
            // Expected
        } else {
            XCTFail("Expected erase_all_content to be hard-blocked")
        }

        // Security-critical bundles remain strictly blocked
        XCTAssertTrue(AgentStep.blockedBundleIDs.contains("com.apple.Terminal"))
        XCTAssertTrue(AgentStep.blockedBundleIDs.contains("com.apple.Passwords"))
        XCTAssertTrue(AgentStep.blockedBundleIDs.contains("com.apple.keychainaccess"))
        XCTAssertTrue(AgentStep.blockedBundleIDs.contains("com.apple.SecurityAgent"))
    }

    func testExcelTableClearAndBlankWorkbookPlans() throws {
        // 1. All natural phrasings from real voice sessions hit DocumentClearPlan -> atomic .clearSpreadsheet in Excel
        let excelClearPhrases = [
            "Remove the table on the screen.",
            "Delete the table.",
            "No, I need you to delete the table on the workbook.",
            "Okay, now remove the table again.",
            "Please clear the entire table in this workbook.",
            "Actually, remove the existing table from the sheet.",
            "I asked you to remove the table on the workbook.",
            "Clear the workbook.",
            "Clear everything on the sheet.",
            "امسح الجدول من الشاشة",
            "احذف الجدول في الشيت",
            "فضي الشيت"
        ]
        for phrase in excelClearPhrases {
            let plan = try XCTUnwrap(DocumentClearPlan.parse(phrase, frontApp: "Microsoft Excel"), "Expected DocumentClearPlan match for: \(phrase)")
            XCTAssertEqual(plan.map(\.action), [.clearSpreadsheet], "Expected single atomic clearSpreadsheet for: \(phrase)")
        }

        // Works when Anees is frontmost and Excel is the visible background app
        let visibleClear = try XCTUnwrap(DocumentClearPlan.parse("Remove the table on the screen.", frontApp: "Anees", visibleApp: "Microsoft Excel"))
        XCTAssertEqual(visibleClear.map(\.action), [.clearSpreadsheet])

        // Non-Excel editors keep Cmd+A + Backspace
        let wordClear = try XCTUnwrap(DocumentClearPlan.parse("Remove the table on the document.", frontApp: "Microsoft Word"))
        XCTAssertEqual(wordClear.map(\.action), [
            .hotkey(modifiers: ["command"], key: "a"),
            .key(name: "backspace")
        ])

        // Narrow/specific or compound requests must NOT wipe the entire sheet
        XCTAssertNil(DocumentClearPlan.parse("Delete row 3", frontApp: "Microsoft Excel"))
        XCTAssertNil(DocumentClearPlan.parse("Remove column B", frontApp: "Microsoft Excel"))
        XCTAssertNil(DocumentClearPlan.parse("Delete cell A1", frontApp: "Microsoft Excel"))
        XCTAssertNil(DocumentClearPlan.parse("Delete the second table", frontApp: "Microsoft Excel"))
        XCTAssertNil(DocumentClearPlan.parse("Delete the table and create a budget", frontApp: "Microsoft Excel"))
        XCTAssertNil(DocumentClearPlan.parse("Delete the workbook", frontApp: "Microsoft Excel"))
        XCTAssertNil(DocumentClearPlan.parse("Remove the table on the screen.", frontApp: "Safari"))

        // 2. JSON action parsing & SafetyInterceptor upfront confirmation for .clearSpreadsheet
        for alias in ["clear_spreadsheet", "clear_excel", "clear_excel_sheet", "clear_table", "delete_table", "remove_table"] {
            let parsed = try XCTUnwrap(AgentStep.parse(#"{"action":"\#(alias)"}"#), "Expected alias \(alias) to parse")
            XCTAssertEqual(parsed.action, .clearSpreadsheet)
        }
        let clearStep = AgentStep(thought: "Clear table and formatting in Excel", action: .clearSpreadsheet)
        let verdict = SafetyInterceptor.evaluate(step: clearStep, frontApp: "Microsoft Excel", nearbyLabels: [])
        guard case .requireConfirmation(let category, _) = verdict else {
            return XCTFail("Expected upfront deletingData safety confirmation for clearSpreadsheet")
        }
        XCTAssertEqual(category, .deletingData)

        // 3. AX menu title matchers for Excel's Edit -> Clear -> All (English & Arabic)
        XCTAssertTrue(AgentExecutor.isExcelEditMenuTitle("Edit"))
        XCTAssertTrue(AgentExecutor.isExcelEditMenuTitle("تحرير"))
        XCTAssertTrue(AgentExecutor.isExcelClearMenuTitle("Clear"))
        XCTAssertTrue(AgentExecutor.isExcelClearMenuTitle("مسح"))
        XCTAssertTrue(AgentExecutor.isExcelClearAllMenuTitle("All"))
        XCTAssertTrue(AgentExecutor.isExcelClearAllMenuTitle("Clear All"))
        XCTAssertTrue(AgentExecutor.isExcelClearAllMenuTitle("الكل"))
        XCTAssertFalse(AgentExecutor.isExcelClearAllMenuTitle("Contents"))
        XCTAssertTrue(AgentExecutor.isExcelClearContentsMenuTitle("Contents"))

        // 4. "Create a new blank workbook." must NOT trigger create_spreadsheet template generation
        XCTAssertFalse(AgentPromptBuilder.isSpreadsheetGoal("Create a new blank workbook.", frontApp: "Microsoft Excel"))
        XCTAssertFalse(AgentPromptBuilder.isSpreadsheetGoal("Open a blank workbook.", frontApp: "Microsoft Excel"))
        XCTAssertFalse(AgentPromptBuilder.isSpreadsheetGoal("Create a new workbook.", frontApp: "Microsoft Excel"))
        XCTAssertTrue(AgentPromptBuilder.isSpreadsheetGoal("Create a budget workbook in Excel.", frontApp: "Microsoft Excel"))
        XCTAssertTrue(AgentPromptBuilder.isSpreadsheetGoal("Create a payroll template in Excel"))

        // ExcelBlankWorkbookPlan resolves to Blank Workbook double-click on Gallery or Cmd+N in an open workbook
        XCTAssertTrue(ExcelBlankWorkbookPlan.matches("Create a new blank workbook.", frontApp: "Microsoft Excel"))
        XCTAssertTrue(ExcelBlankWorkbookPlan.matches("Open a new blank workbook", frontApp: "Microsoft Excel"))
        XCTAssertTrue(ExcelBlankWorkbookPlan.matches("New blank workbook", frontApp: "Finder"))
        XCTAssertFalse(ExcelBlankWorkbookPlan.matches("Create a budget template in Excel", frontApp: "Microsoft Excel"))
        XCTAssertNil(AgentClickIntent.parse("Open a blank workbook"))

        let galleryLabels = [DesktopLabel(text: "Blank Workbook", x: 140, y: 240, role: "button")]
        XCTAssertEqual(
            ExcelBlankWorkbookPlan.resolve(in: galleryLabels, excelIsActive: true).map(\.action),
            [.click(x: 140, y: 240, button: .left, clicks: 2)]
        )
        XCTAssertEqual(
            ExcelBlankWorkbookPlan.resolve(in: [], excelIsActive: true).map(\.action),
            [.hotkey(modifiers: ["command"], key: "n")]
        )
        XCTAssertEqual(
            ExcelBlankWorkbookPlan.resolve(in: [], excelIsActive: false).map(\.action),
            [.openApp(name: "Microsoft Excel"), .hotkey(modifiers: ["command"], key: "n")]
        )

        // 5. Excel erase prompt guidance references clear_spreadsheet instead of Forward Delete
        let excelErasePrompt = AgentPromptBuilder.prompt(
            goal: "Get rid of that budget grid",
            frontApp: "Microsoft Excel",
            step: 1,
            maxSteps: 10,
            history: []
        )
        XCTAssertFalse(excelErasePrompt.contains("create_spreadsheet"))
        let excelRemovePrompt = AgentPromptBuilder.prompt(
            goal: "Remove that whole grid please",
            frontApp: "Microsoft Excel",
            step: 1,
            maxSteps: 10,
            history: []
        )
        XCTAssertTrue(excelRemovePrompt.contains("office_action"))
    }

    func testFullOfficeSkillIntentsSafetyAndPlanGuard() throws {
        // 1. Exact failing utterances and corrective retries from real telemetry logs
        let spokenExist = try XCTUnwrap(MacOfficeIntents.parse(
            "Delete the table Exist on the current workbook.",
            frontApp: "Microsoft Excel"
        ))
        XCTAssertEqual(spokenExist.action, .officeAction(app: "excel", op: "clear_all", target: nil, params: [:]))

        let retryWithTable = try XCTUnwrap(MacOfficeIntents.parse(
            "The table still exists. It's not deleted yet. Please try again.",
            frontApp: "Microsoft Excel"
        ))
        XCTAssertEqual(retryWithTable.action, .officeAction(app: "excel", op: "clear_all", target: nil, params: [:]))

        let retryViaContext = try XCTUnwrap(MacOfficeIntents.parse(
            "It still exists. It's not deleted yet.",
            frontApp: "Microsoft Excel",
            recentContext: ["Delete the table => Deleted the table contents"]
        ))
        XCTAssertEqual(retryViaContext.action, .officeAction(app: "excel", op: "clear_all", target: nil, params: [:]))

        let arabicRetry = try XCTUnwrap(MacOfficeIntents.parse(
            "الجدول لسه موجود متمسحش",
            frontApp: "Microsoft Excel"
        ))
        XCTAssertEqual(arabicRetry.action, .officeAction(app: "excel", op: "clear_all", target: nil, params: [:]))

        let tryAgainDelete = try XCTUnwrap(MacOfficeIntents.parse(
            "Please try again to delete the table.",
            frontApp: "Microsoft Excel"
        ))
        XCTAssertEqual(tryAgainDelete.action, .officeAction(app: "excel", op: "clear_all", target: nil, params: [:]))

        let stillOnScreen = try XCTUnwrap(MacOfficeIntents.parse(
            "The table is still on the screen. I need to delete the table, existing on the workbook.",
            frontApp: "Microsoft Excel"
        ))
        XCTAssertEqual(stillOnScreen.action, .officeAction(app: "excel", op: "clear_all", target: nil, params: [:]))

        let explicitRangeClear = try XCTUnwrap(MacOfficeIntents.parse(
            "I need you to delete the table Exist on the workbook starting from cell A1 until H10.",
            frontApp: "Microsoft Excel"
        ))
        XCTAssertEqual(explicitRangeClear.action, .officeAction(app: "excel", op: "clear_all", target: "A1:H10", params: [:]))

        // 2. AgentPlanGuard MUST strip premature `done` bundled after click + Cmd+A on a delete/edit goal
        let fakeDeleteBatch = [
            AgentStep(thought: "Click", action: .click(x: 50, y: 150, button: .left, clicks: 1)),
            AgentStep(thought: "Select all", action: .hotkey(modifiers: ["command"], key: "a")),
            AgentStep(thought: "Done", action: .done(summary: "Deleted the table contents from the current workbook."))
        ]
        let sanitized = AgentPlanGuard.sanitizePlan(fakeDeleteBatch, goal: "Delete the table Exist on the current workbook.")
        XCTAssertEqual(sanitized.count, 2)
        XCTAssertFalse(sanitized.contains { if case .done = $0.action { return true }; return false })

        // Real mutating batch keeps `done`
        let realDeleteBatch = [
            AgentStep(thought: "Clear sheet", action: .officeAction(app: "excel", op: "clear_all", target: nil, params: [:])),
            AgentStep(thought: "Done", action: .done(summary: "Cleared."))
        ]
        XCTAssertEqual(AgentPlanGuard.sanitizePlan(realDeleteBatch, goal: "Delete the table").count, 2)

        // 3. Excel fast-path intents
        XCTAssertEqual(
            MacOfficeIntents.parse("Add a new sheet called Q2 Revenue", frontApp: "Microsoft Excel")?.action,
            .officeAction(app: "excel", op: "add_sheet", target: "Q2 Revenue", params: ["name": "Q2 Revenue"])
        )
        XCTAssertEqual(
            MacOfficeIntents.parse("Rename this sheet to Summary", frontApp: "Microsoft Excel")?.action,
            .officeAction(app: "excel", op: "rename_sheet", target: "Summary", params: ["name": "Summary"])
        )
        XCTAssertEqual(
            MacOfficeIntents.parse("Put =SUM(B3:B10) in B11", frontApp: "Microsoft Excel")?.action,
            .officeAction(app: "excel", op: "set_formula", target: "B11", params: ["formula": "=SUM(B3:B10)"])
        )
        XCTAssertEqual(
            MacOfficeIntents.parse("Format column C as currency", frontApp: "Microsoft Excel")?.action,
            .officeAction(app: "excel", op: "number_format", target: "C:C", params: ["format": "currency"])
        )
        XCTAssertEqual(
            MacOfficeIntents.parse("Auto-fit all columns", frontApp: "Microsoft Excel")?.action,
            .officeAction(app: "excel", op: "autofit", target: nil, params: [:])
        )
        XCTAssertEqual(
            MacOfficeIntents.parse("Freeze the top row", frontApp: "Microsoft Excel")?.action,
            .officeAction(app: "excel", op: "freeze_panes", target: "top_row", params: ["mode": "top_row"])
        )
        XCTAssertEqual(
            MacOfficeIntents.parse("Sort by B descending", frontApp: "Microsoft Excel")?.action,
            .officeAction(app: "excel", op: "sort_range", target: nil, params: ["by": "B", "order": "descending"])
        )
        XCTAssertEqual(
            MacOfficeIntents.parse("Delete row 5", frontApp: "Microsoft Excel")?.action,
            .officeAction(app: "excel", op: "delete_rows", target: "5", params: ["rows": "5"])
        )
        XCTAssertEqual(
            MacOfficeIntents.parse("Export this workbook as PDF", frontApp: "Microsoft Excel")?.action,
            .officeAction(app: "excel", op: "export_pdf", target: nil, params: [:])
        )

        // 4. Word & PowerPoint fast-path intents
        XCTAssertEqual(
            MacOfficeIntents.parse("Insert heading 2 Project Timeline", frontApp: "Microsoft Word")?.action,
            .officeAction(app: "word", op: "insert_heading", target: nil, params: ["level": "2", "text": "Project Timeline"])
        )
        XCTAssertEqual(
            MacOfficeIntents.parse("Delete the table in the document", frontApp: "Microsoft Word")?.action,
            .officeAction(app: "word", op: "delete_table", target: nil, params: [:])
        )
        XCTAssertEqual(
            MacOfficeIntents.parse("How many words are in this document?", frontApp: "Microsoft Word")?.action,
            .officeQuery(app: "word", topic: "word_count", target: nil)
        )
        XCTAssertEqual(
            MacOfficeIntents.parse("Add a new slide titled Q4 Highlights", frontApp: "Microsoft PowerPoint")?.action,
            .officeAction(app: "powerpoint", op: "add_slide", target: "Q4 Highlights", params: ["title": "Q4 Highlights"])
        )
        XCTAssertEqual(
            MacOfficeIntents.parse("Go to slide 4", frontApp: "Microsoft PowerPoint")?.action,
            .officeAction(app: "powerpoint", op: "goto_slide", target: "4", params: ["slide": "4"])
        )
        XCTAssertEqual(
            MacOfficeIntents.parse("Start the slideshow", frontApp: "Microsoft PowerPoint")?.action,
            .officeAction(app: "powerpoint", op: "start_slideshow", target: nil, params: [:])
        )

        // 5. JSON parsing for office_action & office_query
        let parsedExcel = try XCTUnwrap(AgentStep.parse(#"{"action":"office_action","app":"excel","op":"format_range","target":"A1:H1","params":{"bold":true,"align":"center","fill":"navy"}}"#))
        XCTAssertEqual(
            parsedExcel.action,
            .officeAction(app: "excel", op: "format_range", target: "A1:H1", params: ["bold": "true", "align": "center", "fill": "navy"])
        )
        let parsedQuery = try XCTUnwrap(AgentStep.parse(#"{"action":"office_query","app":"excel","topic":"tables"}"#))
        XCTAssertEqual(parsedQuery.action, .officeQuery(app: "excel", topic: "tables", target: nil))

        // 6. Safety classification & SafetyInterceptor integration
        let benign = AgentStep(thought: "Autofit", action: .officeAction(app: "excel", op: "autofit", target: nil, params: [:]))
        XCTAssertEqual(SafetyInterceptor.evaluate(step: benign, frontApp: "Microsoft Excel", nearbyLabels: []), .allow)

        let query = AgentStep(thought: "Inspect", action: .officeQuery(app: "excel", topic: "summary", target: nil))
        XCTAssertEqual(SafetyInterceptor.evaluate(step: query, frontApp: "Microsoft Excel", nearbyLabels: []), .allow)

        let destructive = AgentStep(thought: "Clear sheet", action: .officeAction(app: "excel", op: "clear_all", target: nil, params: [:]))
        guard case .requireConfirmation(let cat, _) = SafetyInterceptor.evaluate(step: destructive, frontApp: "Microsoft Excel", nearbyLabels: []) else {
            return XCTFail("Expected upfront confirmation for clear_all")
        }
        XCTAssertEqual(cat, .deletingData)

        if case .blocked = MacOfficeSafety.classify(app: .excel, op: "run_macro") {
            // Expected
        } else {
            XCTFail("Expected run_macro to be hard-blocked")
        }

        // 7. Bridge helpers, Automation TCC detection & live Office snapshot injection
        XCTAssertTrue(MacOfficeBridge.isAutomationDenied("execution error: Not authorized to send Apple events to Microsoft Excel. (-1743)"))
        XCTAssertFalse(MacOfficeBridge.isAutomationDenied("normal output"))
        let snap = MacOfficeSnapshot(
            app: .excel,
            documentName: "Budget.xlsx",
            locationSummary: "sheet=\"Budget\" (1)",
            selectionSummary: "A1",
            structureSummary: "used=A1:H10 tables=1",
            headersPreview: ["Category", "Planned", "Actual"]
        )
        let snapLine = snap.promptLine()
        XCTAssertTrue(snapLine.contains("Microsoft Excel"))
        XCTAssertTrue(snapLine.contains("used=A1:H10"))
        let officePrompt = AgentPromptBuilder.prompt(
            goal: "Make row 1 bold and auto-fit columns",
            frontApp: "Microsoft Excel",
            step: 1,
            maxSteps: 10,
            history: [],
            officeSnapshot: snapLine
        )
        XCTAssertTrue(officePrompt.contains("Office: Microsoft Excel"))
        XCTAssertTrue(officePrompt.contains("office_action"))
    }

    func testExcelUndoRoutingTableChartIntentsKeyQuoteRepairAndEchoGuard() throws {
        // 1. Spreadsheet undo/redo go to the Office action, which clicks Excel's own Edit ▸ Undo/Redo.
        let undoAction = AgentAction.officeAction(app: "excel", op: "undo", target: nil, params: [:])
        for phrase in ["Undo the changes.", "undo", "Okay, undo that please", "Revert what you just did", "Undo the last change you made", "تراجع"] {
            XCTAssertEqual(MacOfficeIntents.parseUndo(phrase, frontApp: "Microsoft Excel")?.action, undoAction, phrase)
            XCTAssertEqual(MacOfficeIntents.parse(phrase, frontApp: "Microsoft Excel")?.action, undoAction, phrase)
        }
        XCTAssertEqual(MacOfficeIntents.parseUndo("undo", frontApp: "Anees", visibleApp: "Numbers")?.action,
                       .officeAction(app: "numbers", op: "undo", target: nil, params: [:]))
        XCTAssertNil(MacOfficeIntents.parseUndo("undo", frontApp: "Safari"))
        XCTAssertNil(MacOfficeIntents.parseUndo("Undo the changes", frontApp: "Microsoft Word"))
        XCTAssertNil(MacOfficeIntents.parseUndo("Undo the formatting and then add a chart", frontApp: "Microsoft Excel"))
        let redoAction = AgentAction.officeAction(app: "excel", op: "redo", target: nil, params: [:])
        for phrase in ["Redo", "redo that please", "Undo the undo", "إعادة"] {
            XCTAssertEqual(MacOfficeIntents.parse(phrase, frontApp: "Microsoft Excel")?.action, redoAction, phrase)
        }
        XCTAssertNil(MacOfficeIntents.parseUndo("Redo the whole report from scratch", frontApp: "Microsoft Excel"))

        // 2. Op aliases never rename destructive ops; undo needs no confirmation.
        XCTAssertEqual(MacOfficeExcel.normalizedSpreadsheetOp("undo_last_change"), "undo")
        XCTAssertEqual(MacOfficeExcel.normalizedSpreadsheetOp("redo_last_change"), "redo")
        XCTAssertEqual(MacOfficeSafety.classify(app: .excel, op: "redo"), .allow)
        XCTAssertEqual(MacOfficeExcel.normalizedSpreadsheetOp("insert_table"), "create_table")
        XCTAssertEqual(MacOfficeExcel.normalizedSpreadsheetOp("add_chart"), "create_chart")
        XCTAssertEqual(MacOfficeExcel.normalizedSpreadsheetOp("delete_chart"), "delete_chart")
        XCTAssertEqual(MacOfficeExcel.normalizedSpreadsheetOp("clear_all"), "clear_all")
        XCTAssertEqual(MacOfficeSafety.classify(app: .excel, op: "undo"), .allow)
        let undoStep = AgentStep(thought: "Undo", action: undoAction)
        XCTAssertEqual(SafetyInterceptor.evaluate(step: undoStep, frontApp: "Microsoft Excel", nearbyLabels: []), .allow)

        // 3. Sample-value tables with a linked chart, and charts from existing data.
        XCTAssertEqual(
            MacOfficeIntents.parse("Add a table and add some random values and link it to charts.", frontApp: "Microsoft Excel")?.action,
            .officeAction(app: "excel", op: "create_table", target: nil, params: ["sample": "true", "chart": "column"])
        )
        XCTAssertEqual(
            MacOfficeIntents.parse("Create a table with sample data and a pie chart", frontApp: "Microsoft Excel")?.action,
            .officeAction(app: "excel", op: "create_table", target: nil, params: ["sample": "true", "chart": "pie"])
        )
        XCTAssertEqual(
            MacOfficeIntents.parse("Insert a table with random numbers", frontApp: "Microsoft Excel")?.action,
            .officeAction(app: "excel", op: "create_table", target: nil, params: ["sample": "true"])
        )
        XCTAssertEqual(
            MacOfficeIntents.parse("Create a line chart from A1:D7", frontApp: "Microsoft Excel")?.action,
            .officeAction(app: "excel", op: "create_chart", target: "A1:D7", params: ["type": "line"])
        )
        XCTAssertEqual(
            MacOfficeIntents.parse("Add a chart", frontApp: "Microsoft Excel")?.action,
            .officeAction(app: "excel", op: "create_chart", target: nil, params: ["type": "column"])
        )
        XCTAssertEqual(MacOfficeIntents.parse("Add a table", frontApp: "Microsoft Excel")?.action,
                       .officeAction(app: "excel", op: "create_table", target: nil, params: ["sample_if_empty": "true"]))
        XCTAssertNil(MacOfficeIntents.parse("Add some random values to the table", frontApp: "Microsoft Excel"))
        XCTAssertNil(MacOfficeIntents.parse("Put random numbers in the table", frontApp: "Microsoft Excel"))
        XCTAssertNil(MacOfficeIntents.parse("Add a table with random values", frontApp: "Microsoft Word"))

        // 4. Model JSON whose keys lost their opening quote (seen from qwen.iq2) still parses.
        let broken = "{\n\n\naction\": \"click\",\n\nx\": 217,\n\n\n\"y\": 54\n\n}"
        XCTAssertEqual(AgentStep.parse(broken)?.action, .click(x: 217, y: 54, button: .left, clicks: 1))
        XCTAssertEqual(AgentStep.parsePlan(broken).first?.action, .click(x: 217, y: 54, button: .left, clicks: 1))
        let officeBroken = #"{action": "office_action", app": "excel", "op": "undo"}"#
        XCTAssertEqual(AgentStep.parse(officeBroken)?.action, undoAction)
        // Valid JSON is never rewritten, even when a value looks like a broken key.
        let wellFormed = #"{"action":"office_action","app":"excel","op":"set_cell","target":"A1","params":{"value":"x, y\": z"}}"#
        XCTAssertEqual(AgentStep.parse(wellFormed)?.action,
                       .officeAction(app: "excel", op: "set_cell", target: "A1", params: ["value": #"x, y": z"#]))

        // 5. Writing the bare spoken request into a cell becomes a question instead.
        let echo = AgentStep(thought: "Set A1", action: .officeAction(app: "excel", op: "set_cell", target: "A1", params: ["value": "Okay now please."]))
        guard case .askUser = AgentPlanGuard.sanitizePlan([echo], goal: "Okay now please.").first?.action else {
            return XCTFail("Expected an echoed set_cell to become ask_user")
        }
        let asked = AgentStep(thought: "Set A1", action: .officeAction(app: "excel", op: "set_cell", target: "A1", params: ["value": "Hello"]))
        XCTAssertEqual(AgentPlanGuard.sanitizePlan([asked], goal: "Write Hello in A1"), [asked])
        let writeEcho = AgentStep(thought: "Set A1", action: .officeAction(app: "excel", op: "set_cell", target: "A1", params: ["value": "Write hello"]))
        XCTAssertEqual(AgentPlanGuard.sanitizePlan([writeEcho], goal: "Write hello"), [writeEcho])

        // 6. Prompt steers Excel undo to the undo op (Excel's own history) instead of clear_all.
        let undoPrompt = AgentPromptBuilder.prompt(goal: "Undo the changes.", frontApp: "Microsoft Excel",
                                                   step: 1, maxSteps: 10, history: [])
        XCTAssertTrue(undoPrompt.contains(#""op":"undo""#))
        XCTAssertTrue(undoPrompt.contains("Excel's own Edit > Undo"))
        XCTAssertFalse(undoPrompt.contains("cannot undo automated edits"))
        XCTAssertFalse(undoPrompt.contains("To remove a table or clear the active Excel sheet"))
        let clearPrompt = AgentPromptBuilder.prompt(goal: "Clear the sheet", frontApp: "Microsoft Excel",
                                                    step: 1, maxSteps: 10, history: [])
        XCTAssertTrue(clearPrompt.contains("To remove a table or clear the active Excel sheet"))
        XCTAssertTrue(clearPrompt.contains("params.sample:true"))
    }

    func testExcelUIHelpersBuildNameBoxReferencesPasteTextAndMenuChoices() {
        // Name Box references for rows, columns and ranges, and what the Name Box shows afterwards.
        XCTAssertEqual(ExcelUIActions.rowSpec("3", count: 2), "3:4")
        XCTAssertEqual(ExcelUIActions.rowSpec("5:7", count: 1), "5:7")
        XCTAssertNil(ExcelUIActions.rowSpec("7:5", count: 1))
        XCTAssertNil(ExcelUIActions.rowSpec("0", count: 1))
        XCTAssertEqual(ExcelUIActions.columnSpec("c", count: 1), "C:C")
        XCTAssertEqual(ExcelUIActions.columnSpec("Z", count: 2), "Z:AA")
        XCTAssertNil(ExcelUIActions.columnSpec("XFE", count: 1))
        XCTAssertEqual(ExcelUIDriver.nameBoxCaption(for: "11:12"), "A11")
        XCTAssertEqual(ExcelUIDriver.nameBoxCaption(for: "C:E"), "C1")
        XCTAssertEqual(ExcelUIDriver.nameBoxCaption(for: "b4:e10"), "B4")
        XCTAssertEqual(ExcelUIDriver.nameBoxCaption(for: "Chart 2"), "Chart 2")
        XCTAssertEqual(ExcelUIActions.rangeAddress(row: 4, col: 2, rows: 7, cols: 4), "B4:E10")
        XCTAssertEqual(ExcelUIActions.rangeAddress(row: 1, col: 1, rows: 1, cols: 1), "A1")
        XCTAssertEqual(ExcelUIActions.parseCell("aa10")?.col, 27)
        XCTAssertTrue(ExcelUIActions.isRangeRef("A1:D7"))
        XCTAssertFalse(ExcelUIActions.isRangeRef("Table1"))

        // A whole-sheet clear (generic word or the sheet's own name) also deletes charts; a range clear does not.
        XCTAssertTrue(ExcelUIActions.isWholeSheetTarget("", sheet: "Sales"))
        XCTAssertTrue(ExcelUIActions.isWholeSheetTarget("sales", sheet: "Sales"))
        XCTAssertFalse(ExcelUIActions.isWholeSheetTarget("B2:D9", sheet: "Sales"))
        XCTAssertFalse(ExcelUIActions.isWholeSheetTarget("Sales", sheet: nil))
        XCTAssertTrue(ExcelUIActions.isWholeSheetTarget("active_sheet", sheet: "Sales"))
        XCTAssertTrue(ExcelUIActions.isWholeSheetTarget("the current sheet", sheet: nil))
        XCTAssertTrue(ExcelUIActions.isWholeSheetTarget("whole workbook", sheet: nil))
        XCTAssertFalse(ExcelUIActions.isGenericTarget("Table1"))
        // Every app-facing step closes open menus first; overlays and waits touch nothing.
        XCTAssertTrue(AgentExecutor.clearsMenusBeforeRunning(.officeAction(app: "excel", op: "create_table", target: nil, params: [:])))
        XCTAssertTrue(AgentExecutor.clearsMenusBeforeRunning(.openApp(name: "Notes")))
        XCTAssertFalse(AgentExecutor.clearsMenusBeforeRunning(.wait(ms: 500)))
        XCTAssertFalse(AgentExecutor.clearsMenusBeforeRunning(.key(name: "down")))
        XCTAssertTrue(ExcelUIActions.clearRemovesCharts(op: "clear_all", wholeSheet: true))
        XCTAssertFalse(ExcelUIActions.clearRemovesCharts(op: "clear_all", wholeSheet: false))
        XCTAssertTrue(ExcelUIActions.clearRemovesCharts(op: "clear_sheet", wholeSheet: false))
        XCTAssertFalse(ExcelUIActions.clearRemovesCharts(op: "clear_contents", wholeSheet: true))

        // Clearing what is in the way never confirms anything.
        XCTAssertEqual(ScreenBlockerPolicy.dismissButton(["OK"]), "OK")
        XCTAssertEqual(ScreenBlockerPolicy.dismissButton(["Delete", "Cancel"]), "Cancel")
        XCTAssertEqual(ScreenBlockerPolicy.dismissButton(["Don’t Save", "Cancel", "Save"]), "Cancel")
        XCTAssertNil(ScreenBlockerPolicy.dismissButton(["Replace", "Keep Both"]))
        XCTAssertNil(ScreenBlockerPolicy.dismissButton(["Delete"]))
        XCTAssertNil(ScreenBlockerPolicy.dismissButton(["Continue"]))
        // A click inside an open menu, or on the menu bar, is deliberate; one elsewhere is swallowed.
        let editMenu = ScreenBlocker(kind: .menu, title: "Edit menu", frame: CGRect(x: 100, y: 25, width: 220, height: 400), buttons: [])
        let menuBar = CGRect(x: 0, y: 0, width: 1600, height: 24)
        XCTAssertFalse(ScreenBlockerPolicy.covers(editMenu, point: CGPoint(x: 150, y: 200), menuBar: menuBar))
        XCTAssertFalse(ScreenBlockerPolicy.covers(editMenu, point: CGPoint(x: 40, y: 10), menuBar: menuBar))
        XCTAssertTrue(ScreenBlockerPolicy.covers(editMenu, point: CGPoint(x: 600, y: 500), menuBar: menuBar))
        XCTAssertEqual(ScreenBlockerPolicy.note([editMenu]), "closed the Edit menu")
        XCTAssertTrue(AgentExecutor.retriesAfterClearingBlockers(.click(x: 1, y: 1, button: .left, clicks: 2)))
        XCTAssertTrue(AgentExecutor.retriesAfterClearingBlockers(.officeAction(app: "excel", op: "format_range", target: "A1:D1", params: [:])))
        XCTAssertFalse(AgentExecutor.retriesAfterClearingBlockers(.type(text: "hello", submit: false)))
        XCTAssertTrue(AgentPromptBuilder.needsRecoveryHint("Step 2: Click at (138, 240) failed (Couldn’t click) — use a different action"))
        XCTAssertTrue(AgentPromptBuilder.needsRecoveryHint("Step 3: Click produced no visible screen change — you may have clicked empty space"))
        XCTAssertFalse(AgentPromptBuilder.needsRecoveryHint("Step 1: Opened Microsoft Excel."))
        XCTAssertTrue(AgentStep.parseFailureHint(#"{"action": "office_action", "app": "excel", "op": "create_table", "target": "S"#)
            .contains("cut off"))

        // Pasted text keeps quotes and formulas, and never splits a value across cells.
        XCTAssertEqual(ExcelUIActions.tabSeparated([["Name", "Note"], [#"Mona "M""#, "a\tb\nc"], ["=B2-C2", ""]]),
                       "Name\tNote\n\"Mona \"\"M\"\"\"\ta b c\n=B2-C2\t")
        XCTAssertEqual(ExcelUIActions.gridFromParams(["rows_json": #"[["A","B"],[1,true],[2]]"#]),
                       [["A", "B"], ["1", "TRUE"], ["2", ""]])
        XCTAssertEqual(ExcelUIActions.gridFromParams(["rows_json": #"[{"b":2,"a":1}]"#]), [["a", "b"], ["1", "2"]])
        XCTAssertTrue(ExcelUIActions.sameCellText("1,200", "1200"))

        // Formats, colours and chart menus map onto Excel's own dialog choices.
        XCTAssertEqual(ExcelUIActions.numberFormatCode("Currency"), "$#,##0.00")
        XCTAssertEqual(ExcelUIActions.numberFormatCode("0.000"), "0.000")
        XCTAssertEqual(ExcelUIActions.standardColor(for: "#FFFF00", fill: true), "Yellow")
        XCTAssertEqual(ExcelUIActions.standardColor(for: "#0066CC", fill: false), "Blue")
        XCTAssertEqual(ExcelUIActions.standardColor(for: "none", fill: true), "No Color")
        XCTAssertNil(ExcelUIActions.standardColor(for: "none", fill: false))
        XCTAssertEqual(ExcelUIActions.standardColor(for: "white", fill: true), "White, Background 1")
        XCTAssertEqual(ExcelUIActions.chartMenuChoice("pie_chart").menu, "Pie")
        XCTAssertEqual(ExcelUIActions.chartMenuChoice("scatter").menu, "X Y (Scatter)")
        XCTAssertEqual(ExcelUIActions.chartMenuChoice("whatever").menu, "Column")
        XCTAssertEqual(ExcelUIActions.sanitizedSheetName("Q1/Q2: Budget"), "Q1-Q2- Budget")
        XCTAssertTrue(ExcelUIActions.supportedOps.contains("redo"))
        XCTAssertTrue(ExcelUIActions.supportedOps.contains("create_table"))
    }

    func testDrawTableAndChartFollowUpsStayInTheOpenExcelWorkbook() throws {
        // Seen in telemetry: both created a separate “Sales Performance Report” workbook.
        let tableInSheet = AgentAction.officeAction(app: "excel", op: "create_table", target: nil, params: ["sample_if_empty": "true"])
        for phrase in ["Draw a Table.", "Okay, please draw a table", "Create a new table in this sheet"] {
            XCTAssertEqual(MacOfficeIntents.parse(phrase, frontApp: "Microsoft Excel")?.action, tableInSheet, phrase)
            XCTAssertEqual(MacOfficeIntents.parseSheetTableOrChart(phrase, frontApp: "Anees", visibleApp: "Microsoft Excel")?.action, tableInSheet, phrase)
            XCTAssertFalse(AgentPromptBuilder.isSpreadsheetGoal(phrase, frontApp: "Microsoft Excel"), phrase)
        }
        XCTAssertEqual(MacOfficeIntents.parse("Draw a table and link it to a pie chart", frontApp: "Microsoft Excel")?.action,
                       .officeAction(app: "excel", op: "create_table", target: nil, params: ["sample_if_empty": "true", "chart": "pie"]))
        let chart = AgentAction.officeAction(app: "excel", op: "create_chart", target: nil, params: ["type": "column"])
        for phrase in ["I can't see any chart, I've asked you to draw a chart and to link this chart to the current table.",
                       "Link a chart to this table", "Where is the chart?"] {
            XCTAssertEqual(MacOfficeIntents.parse(phrase, frontApp: "Microsoft Excel")?.action, chart, phrase)
            XCTAssertFalse(AgentPromptBuilder.isSpreadsheetGoal(phrase, frontApp: "Microsoft Excel"), phrase)
        }
        XCTAssertNil(MacOfficeIntents.parse("How do I link a chart to a table?", frontApp: "Microsoft Excel"))
        XCTAssertNil(MacOfficeIntents.parse("Remove the chart linked to the table", frontApp: "Microsoft Excel")
            .flatMap { step -> AgentStep? in
                if case .officeAction(_, "create_chart", _, _) = step.action { return step }
                return nil
            })

        // Exact dimensions fill the open workbook instead of the new-file fast path.
        let dims = try XCTUnwrap(MacOfficeIntents.parseSheetTableOrChart("Draw a table of 3 columns and 2 rows", frontApp: "Microsoft Excel"))
        guard case .officeAction("excel", "create_table", nil, let params) = dims.action,
              let rowsJSON = params["rows_json"], let data = rowsJSON.data(using: .utf8) else {
            return XCTFail("Expected create_table with rows_json")
        }
        XCTAssertEqual(try JSONSerialization.jsonObject(with: data) as? [[String]],
                       [["Column 1", "Column 2", "Column 3"], ["Row 1", "", ""], ["Row 2", "", ""]])
        XCTAssertNil(MacOfficeIntents.parseSheetTableOrChart("Draw a table of 3 columns and 2 rows", frontApp: "Safari"))
        // Templates and Numbers keep their earlier routes.
        XCTAssertNil(MacOfficeIntents.parseSheetTableOrChart("Draw a budget table", frontApp: "Microsoft Excel"))
        XCTAssertNil(MacOfficeIntents.parseSheetTableOrChart("Draw a table", frontApp: "Numbers"))

        // A new file only when one is asked for.
        XCTAssertTrue(AgentPromptBuilder.isSpreadsheetGoal("Create a budget template", frontApp: "Microsoft Excel"))
        XCTAssertTrue(AgentPromptBuilder.isSpreadsheetGoal("Make a new spreadsheet for my expenses", frontApp: "Microsoft Excel"))
        XCTAssertFalse(AgentPromptBuilder.isSpreadsheetGoal("Draw a sales table in this workbook", frontApp: "Microsoft Excel"))
        XCTAssertFalse(AgentPromptBuilder.isSpreadsheetGoal("Create a budget table", frontApp: "Microsoft Excel"))
        XCTAssertTrue(AgentPromptBuilder.isSpreadsheetGoal("Create a budget table", frontApp: "Numbers"))
        XCTAssertTrue(AgentPromptBuilder.isSpreadsheetGoal("Create a payroll template in Excel"))
        let prompt = AgentPromptBuilder.prompt(goal: "Draw a sales table", frontApp: "Microsoft Excel", step: 1, maxSteps: 10, history: [])
        XCTAssertFalse(prompt.contains("Return ONLY ONE create_spreadsheet"))
        XCTAssertTrue(prompt.contains("Put tables and charts in the open workbook"))

        // A chart finds its data after the person clicks an empty cell.
        func state(_ json: String) throws -> ExcelSheetState {
            try JSONDecoder().decode(ExcelSheetState.self, from: Data(json.utf8))
        }
        let blankCell = try state(#"{"used":"$A$1:$D$7","usedBlank":false,"region":"$H$20","regionBlank":true,"tables":[{"name":"Table1","addr":"$A$1:$D$7"},{"name":"Sales","addr":"$F$1:$G$4"}]}"#)
        XCTAssertEqual(ExcelUIActions.chartSource(explicit: "", explicitRange: "", state: blankCell), "$F$1:$G$4")
        XCTAssertEqual(ExcelUIActions.chartSource(explicit: "table1", explicitRange: "", state: blankCell), "$A$1:$D$7")
        XCTAssertNil(ExcelUIActions.chartSource(explicit: "K1:L4", explicitRange: "K1:L4", state: blankCell))
        let inData = try state(#"{"region":"$A$1:$C$5","regionBlank":false,"tables":[]}"#)
        XCTAssertEqual(ExcelUIActions.chartSource(explicit: "", explicitRange: "", state: inData), "$A$1:$C$5")
        let empty = try state(#"{"used":"$A$1","usedBlank":true,"region":"$A$1","regionBlank":true}"#)
        XCTAssertNil(ExcelUIActions.chartSource(explicit: "", explicitRange: "", state: empty))
    }
}

@MainActor private final class ListeningRecorder: VoiceRecorder, HeardSpeechSource {
    var heard: HeardSpeech?
    private var completion: ((Result<String, Error>) -> Void)?
    func start(automatic: Bool, onEndpoint: @escaping () -> Void, completion: @escaping (Result<String, Error>) -> Void) {
        self.completion = completion
    }
    func finish() {}
    func cancel() { completion = nil; heard = nil }
    func takeHeard() -> HeardSpeech? { defer { heard = nil }; return heard }
    func say(_ text: String, confidence: Double?) {
        heard = HeardSpeech(text: text, confidence: confidence)
        let reply = completion
        completion = nil
        reply?(.success(text))
    }
}

private final class ListeningProvider: NSObject, AneesVoiceProvider {
    func unavailableReason(_ model: String, mode: String) -> String? { nil }
    func generate(_ text: String, model: String, mode: String, prior: Data,
                  update: @escaping (String) -> Void, done: @escaping (Data?, String?) -> Void) {
        update("Fine.")
        done(Data([1]), nil)
    }
    func cancelGeneration() {}
}

extension VoiceSessionTests {
    func testVeryUnsureTranscriptsAreDropped() {
        XCTAssertFalse(SpeechCheck.trusts("Open Exile. Open Exile.", confidence: 0.55))
        XCTAssertFalse(SpeechCheck.trusts("Oh, it's got a new one.", confidence: 0.40))
        XCTAssertFalse(SpeechCheck.trusts("امسح الشاشة. امسح الشاشة.", confidence: 0.55))
        for (text, confidence) in [("Undo.", 0.57), ("ارسم bicycle", 0.59), ("افتح اتس بينت", 0.62), ("Open itsPaint.", 0.74)] {
            XCTAssertTrue(SpeechCheck.trusts(text, confidence: confidence), text)
        }
        // An older helper reports no confidence, and the text alone decides as before.
        XCTAssertTrue(SpeechCheck.trusts("Open Excel", confidence: nil))
        XCTAssertEqual(SpeechCheck.agreement("أفتح إكسل", "افتح اكسل."), 1)
        XCTAssertEqual(SpeechCheck.agreement("", "افتح"), 0)
    }

    func testMisheardPaintCommandsAreRepaired() {
        for text in ["Please raise the canvas.", "Please can you raise the boat?", "This is a canvas.", "Banana, please do it. It is a canvas.",
                     "Can you please raise the canvas?", "Perform another action. And erase the canvas.",
                     "She has said, Erase the canvas, not raise the canvas. Are you stupid?", "Please erase the camera.", "I raised the board."] {
            XCTAssertEqual(PaintHearing.repair(text), "erase the canvas", text)
        }
        XCTAssertEqual(PaintHearing.repair("Throw banana again."), "draw banana again.")
        XCTAssertEqual(PaintHearing.repair("It's raw banana again."), "draw banana again.")
        XCTAssertEqual(PaintHearing.repair("Please raise the canvas and start to draw a donkey."), "Please erase the canvas and start to draw a donkey.")
        for text in ["نضع الشاشة", "يمسح الشاشة يمسح", "امسح الدوحة."] { XCTAssertEqual(PaintHearing.repair(text), "امسح الشاشة", text) }
        for text in ["Draw a ship", "Don't erase the canvas", "Why did you erase the canvas?", "Save it, then erase the canvas", "Undo",
                     "What is a canvas?", "This is the worst donkey I have ever seen.", "It's more!", "ارسم ولد", "عرفت إزاي؟"] {
            XCTAssertNil(PaintHearing.repair(text), text)
        }
        XCTAssertNil(PaintHearing.repair("Raise the boat", drawn: ["a boat"]))
        for text in ["حل افتح اتبنت", "افتح اتس بين.", "افتح إتس بينت"] { XCTAssertEqual(ArabicCommand.restate(text), "open ItsPaint", text) }
        for text in ["افتح ابن سينا", "افتح ابن", "افتح البنت", "افتح تاني"] { XCTAssertNotEqual(ArabicCommand.restate(text), "open ItsPaint", text) }
    }

    func testBlankWorkbookWrittenInArabicLetters() {
        for text in ["افتح بلانك ورق بوك", "افتح بلانك وركبوك.", "افتح blank workbook", "اعمل بلانك ورك بوك جديد"] {
            XCTAssertTrue(ExcelBlankWorkbookPlan.matches(ArabicCommand.restate(text) ?? ArabicCommand.clean(text), frontApp: "Finder"), text)
        }
        for text in ["افتح ورق", "ارسم بلانك ورق بوك", "افتح بلانك ورق بوك واكتب فيه اسمي"] {
            XCTAssertFalse(ExcelBlankWorkbookPlan.matches(ArabicCommand.restate(text) ?? ArabicCommand.clean(text), frontApp: "Finder"), text)
        }
    }

    func testUnconfirmedSpeechDoesNothingUntilRepeated() async throws {
        let provider = ListeningProvider(), mic = ListeningRecorder()
        let session = VoiceSession(provider: provider, model: "gemma.q4", mode: "Hybrid", close: {})
        session.installRecorder(mic)
        session.muted = true
        session.startLiveStream = { _ in }
        session.toggleHandsFree(shareDesktop: true)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(session.phase, .listening)

        mic.say("Clear.", confidence: 0.4)
        XCTAssertTrue(session.messages.isEmpty)
        XCTAssertEqual(session.phase, .listening)
        XCTAssertEqual(session.hearingNote, "Not sure I heard “Clear.”, so I did nothing. Please say it again.")
        mic.say("Clear.", confidence: 0.4)
        XCTAssertEqual(session.messages.first?.text, "Clear.")
        XCTAssertNil(session.hearingNote)
        try await Task.sleep(for: .milliseconds(60))

        // The transcript goes on at once, without a wait for the model.
        mic.say("Clear.", confidence: 0.6)
        XCTAssertNotEqual(session.phase, .transcribing)
        XCTAssertEqual(session.messages.filter(\.isUser).count, 2)
        try await Task.sleep(for: .milliseconds(60))

        session.speechLanguage = "ar"
        mic.say("افتح تاني فيديو", confidence: 0.4)
        XCTAssertEqual(session.messages.filter(\.isUser).count, 2)
        XCTAssertTrue(ArabicReply.isArabic(session.hearingNote ?? ""))
        session.end()
    }
}
#endif
