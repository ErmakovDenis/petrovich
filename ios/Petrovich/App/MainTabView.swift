import SwiftUI

enum AppTab: Hashable {
    case home, park, chat, problems, settings
}

struct MainTabView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var fleet: FleetRepository
    @EnvironmentObject private var notifications: NotificationStore
    @EnvironmentObject private var push: PushRegistration
    @Environment(\.petrovichColors) private var c
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab: AppTab = .home
    @State private var problemsInitialTab: ProblemsTab = .new
    @State private var parkFilterHint: String?
    @State private var lastResumeRefresh = Date.distantPast
    @State private var chatAnomalyId: String?
    @State private var chatVehicleId: String?
    @State private var chatStartVoice = false

    private var openProblems: Int {
        fleet.anomalies
            .filter { !settings.mutedKinds.contains($0.kind) }
            .filter(\.isNew)
            .count
    }

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack { HomeView() }
                .tabItem { Label("Главная", systemImage: "house") }
                .tag(AppTab.home)

            NavigationStack { ParkView(initialFilterHint: parkFilterHint) }
                .tabItem { Label("Парк", systemImage: "truck.box") }
                .tag(AppTab.park)

            NavigationStack {
                ChatView(
                    anomalyId: chatAnomalyId,
                    vehicleId: chatVehicleId,
                    autoStartVoice: chatStartVoice,
                    onVoiceStarted: { chatStartVoice = false }
                )
            }
                .tabItem { Label("Петрович", systemImage: "bubble.left.and.bubble.right") }
                .tag(AppTab.chat)

            NavigationStack { ProblemsView(initialTab: problemsInitialTab) }
                .tabItem { Label("Проблемы", systemImage: "exclamationmark.triangle") }
                .tag(AppTab.problems)
                .badge(openProblems)

            NavigationStack { SettingsView() }
                .tabItem { Label("Настройки", systemImage: "gearshape") }
                .tag(AppTab.settings)
        }
        .tint(c.accent)
        .onReceive(NotificationCenter.default.publisher(for: .openProblemsTab)) { note in
            if let raw = note.userInfo?["problemsTab"] as? String,
               let t = ProblemsTab(rawValue: raw) {
                problemsInitialTab = t
            } else {
                problemsInitialTab = .new
            }
            tab = .problems
        }
        .onReceive(NotificationCenter.default.publisher(for: .openHomeTab)) { _ in
            tab = .home
        }
        .onReceive(NotificationCenter.default.publisher(for: .openChatTab)) { note in
            chatAnomalyId = note.userInfo?["anomalyId"] as? String
            chatVehicleId = note.userInfo?["vehicleId"] as? String
            chatStartVoice = note.userInfo?["startVoice"] as? Bool ?? false
            tab = .chat
        }
        .onReceive(NotificationCenter.default.publisher(for: .openParkTab)) { note in
            parkFilterHint = note.userInfo?["filter"] as? String
            tab = .park
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            // Не чаще раза в 2 минуты — как мягкий аналог Android resume refresh.
            guard Date().timeIntervalSince(lastResumeRefresh) > 120 else { return }
            lastResumeRefresh = Date()
            Task { await refreshOnResume() }
        }
        .task {
            await syncMutedKindsFromTelegram()
            await push.refreshAuthorization()
            await push.syncStoredTokenIfNeeded()
        }
    }

    private func refreshOnResume() async {
        guard !settings.demoMode, !settings.sessionToken.isEmpty else { return }
        _ = await fleet.pollAnomaliesOnResume()
        notifications.syncFromAnomalies(fleet.anomalies, settings: settings)
        await push.syncStoredTokenIfNeeded()
    }

    /// Как Android AppRoot: при старте подтянуть mutedKinds из единственного Telegram-чата.
    private func syncMutedKindsFromTelegram() async {
        guard !settings.demoMode, !settings.sessionToken.isEmpty else { return }
        do {
            let resp = try await fleet.telegramChats()
            settings.telegramLinked = !resp.chats.isEmpty
            if let first = resp.chats.first {
                settings.mutedKinds = Set(first.subscription.mutedKinds)
            }
        } catch {
            // Тихо: экран Telegram покажет ошибку при явном открытии.
        }
    }
}
