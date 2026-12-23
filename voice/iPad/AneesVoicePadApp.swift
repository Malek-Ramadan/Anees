import AneesVoiceKit
import SwiftUI
import AVFoundation

@main
@MainActor
struct AneesVoicePadApp: App {
    var body: some Scene {
        WindowGroup {
            VoiceScene()
        }
    }
}

@MainActor
private struct VoiceScene: View {
    @StateObject private var session = VoiceSession()
    @StateObject private var actions = ActionWorkspace()
    @ObservedObject private var router = PadRouter.shared
    @Environment(\.scenePhase) private var phase
    @State private var probeBusy = false

    var body: some View {
        ZStack {
            // Keep the transcript out of the app switcher. A return to the
            // foreground must never restart an interrupted turn.
            if phase == .active {
                TabView(selection: $router.selectedTab) {
                    VoiceView(session: session)
                        .disabled(probeBusy)
                        .tabItem { Label("Voice", systemImage: "waveform") }.tag(0)
                    ActionCanvas(workspace: actions)
                        .disabled(probeBusy)
                        .tabItem { Label("Actions", systemImage: "pencil.and.outline") }.tag(1)
                    LocalModelProbe(session: session, probeBusy: $probeBusy)
                        .tabItem { Label("Model test", systemImage: "cpu") }.tag(2)
                    VoiceWikiView().tabItem { Label("Help", systemImage: "book") }.tag(3)
                }
            } else {
                Color(uiColor: .systemBackground).ignoresSafeArea()
                Text("Anees Voice").font(.title)
            }
        }
        .onChange(of: router.selectedTab) { previous, current in
            if current == 1 && session.busy { session.stop() }
            if previous == 1 { actions.cancel() }
        }
        .onChange(of: router.pendingActionPrompt) { _, queued in
            guard let queued, phase == .active else { return }
            router.pendingActionPrompt = nil
            actions.cancel()
            actions.prompt = queued
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in
            session.stop()
            actions.cancelDictation()
        }
        .onChange(of: phase) { previous, current in
            if previous == .active && current != .active {
                session.end()
                actions.cancelDictation(unlessAuthorizing: true)
            }
            if current == .active, let queued = router.pendingActionPrompt {
                router.pendingActionPrompt = nil
                actions.cancel()
                actions.prompt = queued
            }
            if current == .background { actions.clear() }
        }
    }
}

private struct WikiTopic: Decodable, Identifiable {
    let page: String
    let title: String
    let body: String
    var id: String { title }
}

private struct VoiceWikiView: View {
    @State private var search = ""
    @State private var topics: [WikiTopic] = []
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let error { Text(error).foregroundStyle(.secondary) }
                ForEach(topics.filter {
                    search.isEmpty || ($0.title + " " + $0.body).localizedCaseInsensitiveContains(search)
                }) { topic in
                    NavigationLink {
                        ScrollView {
                            Text(topic.body).textSelection(.enabled).padding()
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.navigationTitle(topic.title)
                    } label: {
                        VStack(alignment: .leading) {
                            Text(topic.title)
                            Text(topic.page).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }.navigationTitle("Anees Wiki")
                .searchable(text: $search)
        }.task {
            do {
                guard let url = Bundle.main.url(forResource: "AneesWiki", withExtension: "json") else {
                    error = "Offline help is unavailable."
                    return
                }
                let data = try Data(contentsOf: url)
                guard data.count <= 4 * 1024 * 1024 else { return }
                let all = try JSONDecoder().decode([WikiTopic].self, from: data)
                topics = all.filter { $0.page == "Anees Voice" } + all.filter { $0.page != "Anees Voice" }
            } catch { self.error = "Could not open the bundled wiki." }
        }
    }
}
