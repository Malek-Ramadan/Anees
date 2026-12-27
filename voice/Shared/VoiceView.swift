import SwiftUI
import UniformTypeIdentifiers

@MainActor
public struct VoiceView: View {
    @ObservedObject var session: VoiceSession
    @State private var importing = false
    @State private var allowOutlook = false
    @State private var shareDesktop = false
    @State private var systemAudio = false
    @State private var desktopControls = false
    @State private var agentMode = true
    @State private var agentAutoRun = true
    @State private var cloudSettings = false
    #if os(macOS)
    @State private var showCopilotSettings = false
    @State private var showTelemetry = false
    @State private var permissions = CopilotPermissionState.current()
    #endif
    public init(session: VoiceSession) { self.session = session }

    private var activity: String {
        switch session.phase {
        case .idle: return "Ready"
        case .listening: return session.handsFree ? "Listening…" : "Recording microphone"
        case .transcribing: return "Transcribing locally"
        case .readingScreen: return "Reading display…"
        case .generating: return "Preparing answer"
        case .proposing: return "Preparing action proposal"
        case .reviewing: return "Review input"
        case .executing: return "Running approved action"
        case .paused: return "Paused (user took control)"
        case .speaking: return "Speaking"
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "waveform.circle.fill")
                    .font(.system(size: 30)).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Anees Voice").font(.title2.bold())
                    Text(session.cloud.map { $0.route.rawValue + " · " + $0.host } ?? (session.isDemo ? "Session preview · simulated answers" : session.localModeLabel))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                #if os(macOS)
                Button {
                    showTelemetry.toggle()
                } label: {
                    Image(systemName: "gauge.with.dots.needle.67percent")
                }
                .help("Pipeline timing metrics and debug log")
                .popover(isPresented: $showTelemetry) {
                    VoiceTelemetryInspectorView(telemetry: .shared)
                }
                #endif
                if !session.isEnded {
                    Button("End session") { session.end() }
                        .accessibilityIdentifier("voice.end")
                } else {
                    Button("New session") { session.restart() }
                }
            }
            HStack {
                if let cloud = session.cloud {
                    Text(cloud.displayModel).font(.subheadline.bold())
                    Spacer()
                    if cloud.route == .gemini {
                        Button("Change key / model…") { cloudSettings = true }
                            .disabled(session.busy || session.handsFree || session.isEnded)
                    }
                    Button("Return to local mode") { session.useLocal() }.disabled(session.busy || session.handsFree || session.isEnded)
                } else {
                    Spacer()
                    Button("Connect remote mode…") { cloudSettings = true }.disabled(session.busy || session.handsFree || session.isEnded)
                }
            }
            if let cloud = session.cloud, cloud.route == .gemini {
                let currentModel = cloud.displayModel
                let options = VoiceCloud.geminiModels.contains(currentModel)
                    ? VoiceCloud.geminiModels
                    : [currentModel] + VoiceCloud.geminiModels
                Picker("Model", selection: Binding(
                    get: { currentModel },
                    set: { try? session.selectGeminiModel($0) }
                )) {
                    ForEach(options, id: \.self) { modelID in
                        Text(modelID).tag(modelID)
                    }
                }.disabled(session.busy || session.handsFree || session.isEnded)
            } else if session.cloud == nil || session.cloud?.route == .pairedMac {
            Picker("Model", selection: Binding(get: { session.selection }, set: { session.select($0) })) {
                ForEach(VoiceModel.choices) { model in
                    Text("\(model.name) · \(model.format)").tag(model.id)
                }
            }.disabled(session.busy || session.handsFree || session.isEnded)
            if !session.isDemo && session.cloud == nil {
                Picker("Loading", selection: Binding(get: { session.mode }, set: { session.setMode($0) })) {
                    ForEach(["Hybrid", "Core in RAM", "Full model in RAM"], id: \.self) { mode in
                        Text(mode).tag(mode)
                    }
                }.disabled(session.busy || session.handsFree || session.isEnded)
            }
            }
            Divider()
            HStack {
                if session.phase == .listening {
                    Image(systemName: "waveform").foregroundStyle(.tint)
                } else if session.busy { ProgressView().controlSize(.small) }
                Text(activity).font(.subheadline)
                Spacer()
                if session.recorderAvailable && !session.isDemo {
                    #if os(macOS)
                    Button {
                        if session.cloud != nil {
                            session.toggleHandsFree()
                        } else {
                            session.toggleHandsFree(allowOutlook: allowOutlook, shareDesktop: shareDesktop,
                                                    includeAudio: shareDesktop && systemAudio,
                                                    controls: shareDesktop && desktopControls,
                                                    agentMode: shareDesktop && desktopControls && agentMode,
                                                    agentAutoRun: shareDesktop && desktopControls && agentMode && agentAutoRun)
                        }
                    } label: {
                        Label(session.handsFree ? "Stop conversation" : "Start conversation",
                              systemImage: session.handsFree ? "stop.fill" : "mic.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("voice.talk")
                    .disabled(session.isEnded || (session.busy && !session.handsFree))
                    #else
                    Button(session.handsFree ? "End hands-free" : "Hands-free") { session.toggleHandsFree() }
                        .disabled(session.isEnded || (session.busy && !session.handsFree))
                    #endif
                }
                Toggle("Mute", isOn: $session.muted).toggleStyle(.switch)
                    .disabled(session.isDemo)
            }
            #if os(macOS)
            if session.recorderAvailable && !session.isDemo {
                if session.cloud != nil {
                    if !session.handsFree {
                        HStack {
                            Picker("Speech", selection: $session.speechLanguage) {
                                Text("English").tag("en")
                                Text("Arabic").tag("ar")
                                Text("Auto").tag("auto")
                            }.frame(maxWidth: 190)
                            Spacer()
                        }.disabled(session.isEnded || session.busy)
                    }
                } else if !session.handsFree {
                    if !permissions.allGranted {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Label("Permissions needed (\(permissions.missingCount))", systemImage: "checkmark.shield")
                                    .font(.caption.bold())
                                Spacer()
                                Button("Reveal App") {
                                    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                                }.controlSize(.mini)
                                Button("Refresh") { permissions = CopilotPermissionState.current() }
                                    .controlSize(.mini)
                            }
                            CopilotPermissionChecklistView(state: permissions, onRefresh: {
                                permissions = CopilotPermissionState.current()
                            })
                        }
                        .padding(10)
                        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }
                    HStack {
                        Picker("Speech", selection: $session.speechLanguage) {
                            Text("English").tag("en")
                            Text("Arabic").tag("ar")
                            Text("Auto").tag("auto")
                        }.frame(maxWidth: 190)
                        Spacer()
                        Button {
                            showCopilotSettings.toggle()
                        } label: {
                            Label("Co-Pilot Settings", systemImage: "slider.horizontal.3")
                        }
                        .controlSize(.small)
                        .popover(isPresented: $showCopilotSettings) {
                            CopilotPillSettingsView(settings: session.copilotSettings)
                        }
                        Toggle("Allow Outlook commands", isOn: $allowOutlook)
                            .accessibilityIdentifier("voice.outlook")
                    }.disabled(session.isEnded || session.busy)
                    HStack(spacing: 16) {
                        Toggle("Live desktop", isOn: $shareDesktop)
                            .accessibilityIdentifier("voice.desktop")
                        Toggle("Cursor and keyboard", isOn: Binding(
                            get: { desktopControls },
                            set: { enabled in
                                desktopControls = enabled
                                if enabled { shareDesktop = true }
                            }
                        ))
                        if shareDesktop {
                            Toggle("System audio", isOn: $systemAudio)
                        }
                    }.disabled(session.isEnded || session.busy)
                    if shareDesktop {
                        if desktopControls {
                            HStack(spacing: 16) {
                                Toggle("Qwen desktop agent", isOn: $agentMode)
                                    .accessibilityIdentifier("voice.agent")
                                if agentMode {
                                    Toggle("Auto-run steps", isOn: $agentAutoRun)
                                        .accessibilityIdentifier("voice.autorun")
                                }
                            }.disabled(session.isEnded || session.busy)
                        }
                        HStack(spacing: 12) {
                            Text(desktopControls && agentMode
                                 ? "Real-time Co-Pilot (\(session.copilotSettings.actionSpeed.label) speed, hotkey \(session.copilotSettings.hotkey.display), Esc×2 kill switch, safety interceptor on)."
                                 : "Share the main display locally. Type or say “Highlight Search”. Each input needs approval.")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button("Start with keyboard") {
                                session.toggleHandsFree(shareDesktop: true, includeAudio: systemAudio,
                                                        controls: desktopControls, typedOnly: true,
                                                        agentMode: desktopControls && agentMode,
                                                        agentAutoRun: desktopControls && agentMode && agentAutoRun)
                            }
                            .accessibilityIdentifier("voice.keyboard")
                            .disabled(session.isEnded || session.busy)
                        }
                    }
                    if allowOutlook {
                        Text("Until Stop, anyone nearby can open Outlook or show unread mail by voice. No further confirmation.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else if session.outlookAllowed {
                    Text("Outlook enabled · Say “Open Outlook”, then “Filter by unread messages”.")
                        .font(.callout)
                }
            }
            if let desktop = session.desktop {
                DesktopStatus(desktop: desktop, outcome: session.lastActionOutcome, progress: session.agentProgress)
            }
            #endif
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if session.messages.isEmpty {
                            Text(session.isDemo
                                 ? "Try typing a message to test the conversation controls."
                                 : session.handsFree && !session.microphoneEnabled ? "Switch to another app and type in the floating Anees bar."
                                 : session.handsFree ? "Ask a question. Pause for a moment to let Anees respond."
                                 : session.cloud != nil || !session.recorderAvailable ? "Type a message to begin."
                                 : "Start a conversation to speak and pause for a reply. Use Dictate if you want to edit first.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(session.messages) { message in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(message.isUser ? "You" : "Anees").font(.caption.bold())
                                    .foregroundStyle(.secondary)
                                Text(message.text.isEmpty ? "…" : message.text)
                                    .textSelection(.enabled)
                                if message.interrupted {
                                    Text("Interrupted · excluded from context").font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                                .background(message.isUser ? Color.accentColor.opacity(0.10) : Color.secondary.opacity(0.07),
                                            in: RoundedRectangle(cornerRadius: 12))
                                .id(message.id)
                        }
                    }.padding(2)
                }
                .onChange(of: session.messages.count) { _, _ in
                    if let last = session.messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }.frame(minHeight: 55)
            if !session.caption.isEmpty {
                Text(session.caption).italic().lineLimit(3).foregroundStyle(.secondary)
            }
            if session.handsFree {
                Text(session.microphoneEnabled ? "The microphone resumes after each reply. Say “Stop listening” to finish."
                     : "Microphone off. Use the floating bar to type, turn on the mic or stop sharing.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let status = session.status {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: "info.circle.fill").foregroundStyle(.orange)
                    Text(status).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    #if os(macOS)
                    if let settingsURL = Self.privacySettingsURL(for: status) {
                        HStack(spacing: 6) {
                            Button("Reveal App") {
                                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                            }.controlSize(.small)
                            Button("Open Settings") { NSWorkspace.shared.open(settingsURL) }
                                .controlSize(.small)
                        }
                    }
                    #endif
                }
                .padding(8)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            }
            if let approval = session.approval {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Review action").font(.headline)
                    Text(approval.action.title)
                    HStack {
                        Button("Reject") { session.rejectAction() }
                        Spacer()
                        Button("Approve once") { session.approveAction(approval.id) }
                            .buttonStyle(.borderedProminent)
                    }
                }.padding(12).background(Color.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 8))
            }
            if !session.handsFree {
            if !session.isDemo && session.cloud == nil {
                if session.screenImage != nil || !session.screenText.isEmpty {
                    HStack {
                        Text("Review screen · current turn only").font(.caption.bold())
                        Spacer()
                        Button("Remove") { session.clearScreen() }
                    }
                    if let image = session.screenImage {
                        Image(decorative: image, scale: 1).resizable().scaledToFit()
                            .frame(maxHeight: 100).accessibilityLabel("Selected screenshot")
                    }
                    TextEditor(text: $session.screenText)
                        .frame(height: 70).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.3)))
                        .accessibilityLabel("Extracted screen text")
                }
                HStack {
                    Button("Import screenshot") { importing = true }
                    #if os(macOS)
                    Button("Share window once") { session.captureWindow() }
                    #endif
                }.disabled(session.busy || session.handsFree || session.isEnded)
            }
            TextEditor(text: $session.draft)
                .frame(minHeight: 56, idealHeight: 76, maxHeight: 100)
                .padding(4).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.3)))
                .accessibilityLabel("Voice message").accessibilityIdentifier("voice.input")
                .disabled(session.isEnded)
            HStack {
                if session.isDemo {
                    Button("Try preview") { session.send("Hello") }
                        .accessibilityIdentifier("voice.demo")
                        .disabled(session.busy || session.handsFree || session.isEnded)
                } else {
                    if session.recorderAvailable {
                    Button {
                        session.record()
                    } label: {
                        Label(session.phase == .listening ? "Finish recording" : session.phase == .speaking ? "Interrupt & record" : "Dictate",
                              systemImage: session.phase == .listening ? "stop.circle" : "mic")
                    }.disabled(session.isEnded || (session.busy && session.phase != .listening && session.phase != .speaking))
                    }
                }
                #if os(macOS)
                if !session.isDemo && session.cloud == nil {
                    Button("Propose action") { session.proposeAction() }
                        .disabled(session.busy || session.isEnded || session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                #endif
                Spacer()
                Button("Stop") { session.stop() }
                    .accessibilityIdentifier("voice.stop").disabled(!session.busy)
                    .keyboardShortcut(.cancelAction)
                Button(session.cloud.map { "Send to " + $0.route.rawValue } ?? "Send") { session.send(session.draft) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("voice.send")
                    .disabled(session.busy || session.isEnded || session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
            }
            } else {
                HStack {
                    #if os(macOS)
                    if session.phase == .paused {
                        Button("Resume") { session.resumeAfterPause() }
                            .buttonStyle(.borderedProminent)
                    }
                    #endif
                    if session.phase == .speaking || session.phase == .generating {
                        Button(session.microphoneEnabled ? "Interrupt and listen" : "Interrupt") { session.interruptAndListen() }
                    }
                    Spacer()
                    Button("Stop") { session.stop() }.keyboardShortcut(.cancelAction)
                }
            }
        }.padding(20).frame(minWidth: 340)
            .sheet(isPresented: $cloudSettings) {
                VoiceCloudSettings(session: session)
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.image]) { result in
                if case .success(let url) = result { session.importScreen(url) }
            }
    }
}


@MainActor
private struct VoiceCloudSettings: View {
    @ObservedObject var session: VoiceSession
    @Environment(\.dismiss) private var dismiss
    @State private var route: VoiceCloud.Route
    @State private var address = ""
    @State private var token = ""
    @State private var geminiModelChoice: String
    @State private var customGeminiModel: String
    @State private var error: String?

    private static let customChoice = "__custom__"

    init(session: VoiceSession) {
        self.session = session
        let active = session.cloud
        _route = State(initialValue: active?.route ?? .gemini)
        if let active, active.route == .gemini {
            let current = active.displayModel
            if VoiceCloud.geminiModels.contains(current) {
                _geminiModelChoice = State(initialValue: current)
                _customGeminiModel = State(initialValue: "")
            } else {
                _geminiModelChoice = State(initialValue: Self.customChoice)
                _customGeminiModel = State(initialValue: current)
            }
        } else {
            _geminiModelChoice = State(initialValue: VoiceCloud.defaultGeminiModel)
            _customGeminiModel = State(initialValue: "")
        }
    }

    private var selectedGeminiModel: String {
        geminiModelChoice == Self.customChoice ? customGeminiModel : geminiModelChoice
    }

    private var descriptionText: String {
        switch route {
        case .openAI:
            return "Configure your own trusted HTTPS gateway. Sending a message shares its text and recent cloud turns with the gateway and OpenAI. API charges may apply."
        case .gemini:
            return "Connect directly to Google’s Gemini API with your API key. Sending a message shares its text and recent remote turns with generativelanguage.googleapis.com. API charges and Google’s terms apply."
        case .pairedMac:
            return "Configure a trusted HTTPS gateway running on your Mac. Sending a message shares its text and recent paired turns with that Mac. Select the installed model and quantization afterward."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Remote mode").font(.title2.bold())
            Picker("Execution", selection: $route) {
                ForEach(VoiceCloud.Route.allCases) { Text($0.rawValue).tag($0) }
            }
            .onChange(of: route) { _, _ in error = nil }
            Text(descriptionText).font(.callout)
            if route == .gemini {
                Picker("Model", selection: $geminiModelChoice) {
                    ForEach(VoiceCloud.geminiModels, id: \.self) { modelID in
                        Text(modelID).tag(modelID)
                    }
                    Text("Custom…").tag(Self.customChoice)
                }
                if geminiModelChoice == Self.customChoice {
                    TextField("Model ID (e.g. gemini-2.5-flash)", text: $customGeminiModel)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Custom Gemini model ID")
                }
                SecureField(session.cloud?.route == .gemini ? "New Gemini API key (leave blank to keep current)" : "Gemini API key", text: $token)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Gemini API key")
                Text("Your Gemini API key is held only in memory until you return to local mode or end the session. It is never written to disk or logs.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                TextField("https://your-gateway.example:8443", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Gateway HTTPS address")
                SecureField("Gateway application token", text: $token).textFieldStyle(.roundedBorder)
                Text("Use the gateway application token. OpenAI keys belong on the server. This app holds the token in memory until you leave remote mode.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Use " + route.rawValue + " mode") {
                    do {
                        if route == .gemini {
                            if session.cloud?.route == .gemini && token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                try session.selectGeminiModel(selectedGeminiModel)
                            } else {
                                try session.configureGemini(apiKey: token, model: selectedGeminiModel)
                            }
                        } else {
                            try session.configureCloud(address: address, token: token, route: route)
                        }
                        token = ""
                        dismiss()
                    } catch let failure { error = failure.localizedDescription }
                }.buttonStyle(.borderedProminent)
            }
        }.padding(22).frame(minWidth: 320, idealWidth: 440)
    }
}

#if os(macOS)
private extension VoiceView {
    static func privacySettingsURL(for message: String) -> URL? {
        DesktopAccess.privacySettingsURL(for: message)
    }
}

@MainActor private struct DesktopStatus: View {
    @ObservedObject var desktop: LiveDesktop
    let outcome: DesktopActionOutcome?
    let progress: String?

    private var outcomeColor: Color {
        switch outcome {
        case .verified: return .green
        case .sentUnverified: return .orange
        case .cancelled: return .secondary
        case .failed: return .red
        case .none: return .secondary
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            if let image = desktop.preview {
                ZStack(alignment: .topLeading) {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 184, height: 108)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.red.opacity(0.6), lineWidth: 1.5))
                    HStack(spacing: 4) {
                        Circle().fill(.red).frame(width: 6, height: 6)
                        Text("LIVE")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.75), in: Capsule())
                    .padding(5)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Label("Streaming main display", systemImage: "display").font(.headline).foregroundStyle(.red)
                Text("Qwen vision + Accessibility · Live stream")
                Text((desktop.systemAudio ? "System audio on" : "System audio off") +
                     (desktop.agentMode ? (desktop.agentAutoRun ? " · Qwen Agent (Auto-run)" : " · Qwen Agent (Step review)")
                      : (desktop.controls ? " · Input by approval" : " · View only")))
                Text(progress ?? (desktop.liveFrameCount == 0
                                  ? "Connecting live display stream…"
                                  : "Live · \(desktop.liveFrameCount) frames (\(Int(desktop.liveFPS.rounded())) fps) · \(desktop.projectionCount) analyzed"))
                if let outcome {
                    Text(outcome.tag)
                        .font(.caption.bold())
                        .foregroundStyle(outcomeColor)
                        .accessibilityIdentifier("voice.outcome")
                }
            }.font(.caption)
        }
    }
}
#endif
