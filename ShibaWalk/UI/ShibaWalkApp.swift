import AuthenticationServices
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
            AccountGate(model: model, store: model.sharing)
                .environment(\.locale, AppLanguage.locale)
                .tint(TrailColor.pine)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active { model.becameActive() }
                    else if phase == .background { model.becameInactive() }
                }
        }
    }
}

private struct AccountGate: View {
    @ObservedObject var model: WalkModel
    @ObservedObject var store: WalkSharing
    @State private var restoringSession = true
    @State private var acceptsTerms = false
    @State private var showsTerms = false
    @State private var showsReviewSignIn = false
    @State private var confirmsLocalReset = false
    @State private var nonce = ""
    @State private var signInError: String?

    var body: some View {
        Group {
            if store.launchAuthorized {
                ShibaTabs(model: model)
            } else if restoringSession && store.appTermsAccepted {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(TrailColor.canvas.ignoresSafeArea())
            } else {
                welcome
            }
        }
        .preferredColorScheme(store.launchAuthorized || (restoringSession && store.appTermsAccepted) ? .light : .dark)
        .task {
            await store.restoreLaunchSession()
            restoringSession = false
        }
        .confirmationDialog(AppLanguage.text("Wyczyścić dane ShibaWalk na tym iPhonie?"),
                            isPresented: $confirmsLocalReset, titleVisibility: .visible) {
            Button(AppLanguage.text("Wyczyść dane na tym iPhonie"), role: .destructive) {
                Task { await store.resetLocalAccount() }
            }
        } message: {
            Text(AppLanguage.text("Spacery, nagranie w toku, ustawienia i połączenie ze Stravą zostaną usunięte z tego iPhone’a. Konto i dane w chmurze pozostaną dostępne."))
        }
        .onChange(of: store.launchAuthorized) { _, authorized in
            if authorized { model.becameActive() }
        }
        .sheet(isPresented: $showsTerms) {
            NavigationStack {
                SharingTermsView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(AppLanguage.text("Gotowe")) { showsTerms = false }
                        }
                    }
            }
            .preferredColorScheme(.light)
        }
        .sheet(isPresented: $showsReviewSignIn) {
            ReviewSignIn(store: store, acceptsTerms: acceptsTerms)
                .preferredColorScheme(.light)
        }
    }

    private var welcome: some View {
        GeometryReader { geometry in
            Image(uiImage: UIImage(named: "WelcomeDog") ?? UIImage(named: "Shiba") ?? UIImage())
                .resizable()
                .scaledToFill()
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .center)
                .clipped()
                .accessibilityHidden(true)
                .overlay {
                    LinearGradient(stops: [
                        .init(color: .black.opacity(0.55), location: 0),
                        .init(color: .clear, location: 0.32),
                        .init(color: .clear, location: 0.49),
                        .init(color: TrailColor.forest.opacity(0.83), location: 0.75),
                        .init(color: TrailColor.forest, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
        }
        .background(TrailColor.forest)
        .ignoresSafeArea()
        .overlay(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 6) {
                Text("ShibaWalk").font(.system(.largeTitle, design: .rounded, weight: .heavy))
                    .accessibilityAddTraits(.isHeader)
                Text(AppLanguage.text("Zapisuj spacery z psem."))
                    .font(.subheadline.weight(.medium))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 24)
            .padding(.top, 16)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                if !store.appTermsAccepted {
                    Toggle(AppLanguage.text("Akceptuję regulamin"), isOn: $acceptsTerms)
                        .tint(TrailColor.moss.opacity(0.7))
                }
                Button(AppLanguage.text("Regulamin i prywatność")) { showsTerms = true }
                    .font(.footnote.weight(.semibold))
                    .underline()
                if let error = signInError ?? store.error {
                    Text(error).font(.footnote).foregroundStyle(TrailColor.peach)
                }
                if !store.available {
                    Text(AppLanguage.text("Logowanie jest niedostępne w tej wersji.")).font(.footnote)
                }
                if store.canResetLocalAccount {
                    Button(AppLanguage.text("Wyczyść dane na tym iPhonie")) { confirmsLocalReset = true }
                        .font(.footnote.weight(.semibold))
                        .disabled(store.busy)
                }
                if store.busy { ProgressView().tint(.white).frame(maxWidth: .infinity) }
                if store.appleSignInAvailable {
                    SignInWithAppleButton(.signIn) { request in
                        signInError = nil
                        nonce = SharingCrypto.randomBytes().map { String(format: "%02x", $0) }.joined()
                        request.nonce = SharingCrypto.digest(nonce)
                    } onCompletion: { result in
                        authenticate(result)
                    }
                    .signInWithAppleButtonStyle(.white)
                    .frame(height: 52)
                    .disabled(store.busy || (!acceptsTerms && !store.appTermsAccepted))
                    .opacity(!acceptsTerms && !store.appTermsAccepted ? 0.65 : 1)
                }
                if store.reviewSignInAvailable {
                    Button(AppLanguage.text("Demo dla recenzenta Apple")) {
                        signInError = nil
                        store.report(nil)
                        showsReviewSignIn = true
                    }
                    .font(.footnote.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .disabled(store.busy || (!acceptsTerms && !store.appTermsAccepted))
                }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: 440)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .tint(.white)
        }
    }

    private func authenticate(_ result: Result<ASAuthorization, Error>) {
        if case .failure(let error) = result, (error as? ASAuthorizationError)?.code == .canceled { return }
        guard case .success(let authorization) = result,
              let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let data = credential.identityToken,
              let token = String(data: data, encoding: .utf8), !nonce.isEmpty else {
            signInError = AppLanguage.text("Logowanie Apple nie powiodło się.")
            return
        }
        let requestNonce = nonce
        Task { await store.signInForLaunch(token: token, nonce: requestNonce, acceptsTerms: acceptsTerms) }
    }
}

private struct ReviewSignIn: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: WalkSharing
    let acceptsTerms: Bool
    @State private var email = ""
    @State private var password = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField(AppLanguage.text("Adres e-mail"), text: $email)
                    .keyboardType(.emailAddress)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField(AppLanguage.text("Hasło"), text: $password)
                    .textContentType(.password)
                Button(AppLanguage.text("Zaloguj do demo")) {
                    Task {
                        await store.signInForReview(email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                                                    password: password, acceptsTerms: acceptsTerms)
                        if store.launchAuthorized { dismiss() }
                    }
                }
                .disabled(store.busy || email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
                if store.busy { ProgressView() }
                if let error = store.error {
                    Text(error).font(.footnote).foregroundStyle(TrailColor.rust)
                }
            }
            .navigationTitle(AppLanguage.text("Demo dla recenzenta Apple"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLanguage.text("Anuluj")) { dismiss() }.disabled(store.busy)
                }
            }
            .interactiveDismissDisabled(store.busy)
        }
    }
}

private struct ShibaTabs: View {
    private enum Tab: Hashable { case start, history, discover, settings }

    @ObservedObject var model: WalkModel
    @State private var tab = Tab.start
    @State private var showsFollowMap = false

    var body: some View {
        TabView(selection: $tab) {
            Dashboard(model: model, openHistory: { tab = .history }, openSettings: { tab = .settings })
                .tabItem { Label(AppLanguage.text("Start"), systemImage: "house.fill") }
                .tag(Tab.start)
            WalkHistory(model: model, openSettings: { tab = .settings })
                .tabItem { Label(AppLanguage.text("Historia"), systemImage: "clock.arrow.circlepath") }
                .tag(Tab.history)
            DiscoveryView(model: model) {
                tab = .start
                showsFollowMap = true
            }
                .tabItem { Label(AppLanguage.text("Wyszukaj"), systemImage: "magnifyingglass") }
                .tag(Tab.discover)
            SettingsView(model: model)
                .tabItem { Label(AppLanguage.text("Ustawienia"), systemImage: "gearshape.fill") }
                .tag(Tab.settings)
        }
        .task(id: model.sharing.selectedDog) {
            if let id = model.sharing.selectedDog { await model.sharing.loadDogAvatars([id]) }
        }
        .fullScreenCover(isPresented: $showsFollowMap) { LiveWalkView(model: model) }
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
        WalkModel.shared.boot(locationLaunch: options?[.location] != nil)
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
