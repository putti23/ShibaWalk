import BackgroundTasks
import SwiftUI
import UIKit

@main
struct ShibaWalkApp: App {
    @UIApplicationDelegateAdaptor(LaunchDelegate.self) private var launchDelegate
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model = WalkModel.shared

    var body: some Scene {
        WindowGroup {
            ShibaTabs(model: model)
                .environment(\.locale, AppLanguage.locale)
                .preferredColorScheme(.light)
                .tint(TrailColor.pine)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active { model.becameActive() }
                    else if phase == .background { model.becameInactive() }
                }
        }
    }
}

private struct ShibaTabs: View {
    private enum Tab: Hashable { case start, history, discover, settings }

    @ObservedObject var model: WalkModel
    @State private var tab = Tab.start

    var body: some View {
        TabView(selection: $tab) {
            Dashboard(model: model, openHistory: { tab = .history }, openSettings: { tab = .settings })
                .tabItem { Label(AppLanguage.text("Start"), systemImage: "house.fill") }
                .tag(Tab.start)
            WalkHistory(model: model, openSettings: { tab = .settings })
                .tabItem { Label(AppLanguage.text("Historia"), systemImage: "clock.arrow.circlepath") }
                .tag(Tab.history)
            DiscoveryView(store: model.sharing)
                .tabItem { Label(AppLanguage.text("Wyszukaj"), systemImage: "magnifyingglass") }
                .tag(Tab.discover)
            SettingsView(model: model)
                .tabItem { Label(AppLanguage.text("Ustawienia"), systemImage: "gearshape.fill") }
                .tag(Tab.settings)
        }
    }
}

@MainActor
final class LaunchDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: WalkSharing.refreshID, using: nil) { task in
            guard let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in WalkModel.shared.sharing.runInBackground(refresh) }
        }
        WalkModel.shared.boot()
        return true
    }
}

enum TrailColor {
    static let canvas = Color(red: 0.965, green: 0.958, blue: 0.929)
    static let paper = Color(red: 1, green: 0.997, blue: 0.982)
    static let pine = Color(red: 0.07, green: 0.25, blue: 0.19)
    static let forest = Color(red: 0.018, green: 0.193, blue: 0.145)
    static let ink = Color(red: 0.075, green: 0.16, blue: 0.13)
    static let muted = Color(red: 0.32, green: 0.38, blue: 0.34)
    static let border = Color(red: 0.89, green: 0.90, blue: 0.85)
    static let moss = Color(red: 0.88, green: 0.93, blue: 0.84)
    static let peach = Color(red: 0.99, green: 0.87, blue: 0.72)
    static let rust = Color(red: 0.49, green: 0.21, blue: 0.12)
}

enum TrailFormat {
    static let locale = AppLanguage.locale

    static func kilometers(_ meters: Double) -> String {
        (meters / 1_000).formatted(.number.precision(.fractionLength(2)).locale(locale))
    }

    static func clock(_ interval: TimeInterval) -> String {
        let seconds = Int(max(0, interval))
        if seconds >= 3_600 {
            return String(format: "%d:%02d:%02d", seconds / 3_600, (seconds / 60) % 60, seconds % 60)
        }
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    static func duration(_ interval: TimeInterval) -> String {
        let seconds = Int(max(0, interval))
        if seconds < 60 { return "\(seconds) s" }
        if seconds < 3_600 { return "\(seconds / 60) min" }
        return AppLanguage.text("%lld godz. %lld min", seconds / 3_600, (seconds / 60) % 60)
    }
}

struct TrailButton: ButtonStyle {
    var background = TrailColor.pine
    var foreground = Color.white

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.headline, design: .rounded, weight: .bold))
            .frame(maxWidth: .infinity, minHeight: 58)
            .foregroundStyle(foreground)
            .background(background.opacity(configuration.isPressed ? 0.82 : 1),
                        in: RoundedRectangle(cornerRadius: 19))
    }
}
