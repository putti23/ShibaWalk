import CoreLocation
import MapKit
import SwiftUI

struct Dashboard: View {
    @ObservedObject var model: WalkModel
    let openHistory: () -> Void
    let openSettings: () -> Void
    @State private var showsLiveMap = false
    @State private var dogSheet: DogProfileSheet.Mode?
    @State private var recordingToDiscard: UUID?

    private var alertPresented: Binding<Bool> {
        Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })
    }

    private var discardPresented: Binding<Bool> {
        Binding(get: { recordingToDiscard != nil }, set: { if !$0 { recordingToDiscard = nil } })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                if let recording = model.current { activePanel(recording) }
                else { startPanel }
                if model.canAddReviewWalk {
                    Button(AppLanguage.text("Dodaj przykładowy spacer"), systemImage: "figure.walk") {
                        model.addReviewWalk()
                    }
                    .buttonStyle(.bordered)
                }
                automationCard
                Button(action: openHistory) { statistics }.buttonStyle(.plain)
                    .accessibilityHint(AppLanguage.text("Otwiera historię aktywności."))
                WalkHistory(model: model, limit: 5, openHistory: openHistory, openSettings: openSettings)
            }
            .padding(.horizontal, 22)
            .padding(.top, 12)
            .padding(.bottom, 30)
            .frame(maxWidth: 570)
            .frame(maxWidth: .infinity)
        }
        .background(TrailColor.canvas.ignoresSafeArea())
        .foregroundStyle(TrailColor.ink)
        .fullScreenCover(isPresented: $showsLiveMap) { LiveWalkView(model: model) }
        .sheet(item: $dogSheet) { DogProfileSheet(store: model.sharing, mode: $0) }
        .confirmationDialog(AppLanguage.text("Odrzucić nagranie?"), isPresented: discardPresented, titleVisibility: .visible,
                            presenting: recordingToDiscard) { id in
            Button(AppLanguage.text("Odrzuć nagranie"), role: .destructive) { model.discardRecording(id) }
            Button(AppLanguage.text("Kontynuuj nagrywanie"), role: .cancel) {}
        } message: { _ in
            Text(AppLanguage.text("Bieżąca trasa zostanie skasowana."))
        }
        .onChange(of: model.current?.id) { _, id in
            if recordingToDiscard != id { recordingToDiscard = nil }
        }
        .alert("Shiba Walk", isPresented: alertPresented) {
            Button("OK", role: .cancel) { model.notice = nil }
        } message: {
            Text(model.notice ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image("Shiba")
                .resizable()
                .scaledToFit()
                .frame(width: 43, height: 43)
                .clipShape(RoundedRectangle(cornerRadius: 13))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Shiba Walk")
                    .font(.system(.title2, design: .rounded, weight: .heavy))
                    .tracking(-0.7)
                    .accessibilityAddTraits(.isHeader)
                if model.sharing.isReviewAccount {
                    Text(AppLanguage.text("Demo dla recenzenta Apple"))
                        .font(.caption).foregroundStyle(TrailColor.muted)
                }
            }
            Spacer()
            let store = model.sharing
            Menu {
                ForEach(store.selectableDogs) { dog in
                    Button {
                        store.choose(dog.id)
                    } label: {
                        if dog.id == store.selectedDog {
                            Label(store.dogName(dog.id), systemImage: "checkmark")
                        } else { Text(store.dogName(dog.id)) }
                    }
                }
                if let id = store.selectedDog {
                    Button(AppLanguage.text("Profil psa"), systemImage: "pawprint") { dogSheet = .profile(id) }
                }
                if store.supportsMultipleDogProfiles, store.defaultDog != nil {
                    Button(AppLanguage.text("Dodaj psa"), systemImage: "plus") { dogSheet = .add }
                }
                if store.selectedDog == nil {
                    Button(AppLanguage.text("Psy"), systemImage: "pawprint") { dogSheet = .directory }
                }
            } label: {
                DogAvatar(photo: store.dogAvatar(store.selectedDog), size: 46)
            }
            .accessibilityLabel(AppLanguage.text("Wybór psa"))
            .accessibilityValue(store.dogName(store.selectedDog))
        }
    }

    private var startPanel: some View {
        VStack(spacing: 12) {
            hero
            Button {
                model.start(model.settings.defaultKind)
            } label: {
                Label("Start", systemImage: "play.fill")
            }
            .buttonStyle(TrailButton())
            .accessibilityHint(AppLanguage.text("Rozpoczyna nagrywanie GPS."))

            HStack(spacing: 8) {
                ForEach(ActivityKind.allCases) { kind in
                    let selected = kind == model.settings.defaultKind
                    Button {
                        model.updateSettings { $0.defaultKind = kind }
                    } label: {
                        Label(kind.title, systemImage: kind.icon)
                            .font(.system(.subheadline, design: .rounded, weight: .bold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundStyle(selected ? TrailColor.pine : TrailColor.muted)
                            .background(selected ? TrailColor.moss : TrailColor.paper,
                                        in: RoundedRectangle(cornerRadius: 15))
                            .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(TrailColor.border) }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    private var hero: some View {
        ZStack(alignment: .leading) {
            TrailColor.forest
            GeometryReader { proxy in
                let side = min(proxy.size.width * 0.67, proxy.size.height + 35)
                Image("Shiba")
                    .resizable()
                    .scaledToFill()
                    .frame(width: side, height: side)
                    .mask {
                        LinearGradient(stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black, location: 0.25)
                        ], startPoint: .leading, endPoint: .trailing)
                    }
                    .position(x: proxy.size.width - side / 2 + 5, y: proxy.size.height / 2 + 5)
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: "pawprint.fill")
                    .font(.title3)
                    .foregroundStyle(TrailColor.peach)
                    .accessibilityHidden(true)
                Text(model.settings.defaultKind == .walk ? AppLanguage.text("Czas na\nspacer.") : AppLanguage.text("Czas na\nwędrówkę."))
                    .font(.system(.largeTitle, design: .serif, weight: .semibold))
                    .tracking(-1.1)
                    .foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(22)
            .background(alignment: .leading) {
                TrailColor.forest.opacity(0.82)
                    .blur(radius: 20)
                    .padding(12)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 205)
        .clipShape(RoundedRectangle(cornerRadius: 27))
    }

    private func activePanel(_ recording: Recording) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Label(recording.isPaused ? AppLanguage.text("Wstrzymano nagranie")
                          : recording.automatic ? AppLanguage.text("Nagrywanie automatyczne") : AppLanguage.text("Trwa nagrywanie"),
                          systemImage: recording.isPaused ? "pause.circle" : "record.circle")
                        .font(.system(.footnote, design: .rounded, weight: .bold))
                        .foregroundStyle(TrailColor.peach)
                    Text(recording.kind.title)
                        .font(.system(.largeTitle, design: .serif, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                }
                Spacer()
                Image(systemName: recording.kind.icon)
                    .font(.title2)
                    .frame(width: 48, height: 48)
                    .background(.white.opacity(0.12), in: Circle())
                    .accessibilityHidden(true)
            }
            HStack(spacing: 12) {
                TimelineView(.periodic(from: recording.started, by: 1)) { context in
                    metric(TrailFormat.clock(recording.elapsed(at: context.date)),
                           label: AppLanguage.text("Czas"), icon: "clock")
                }
                metric(TrailFormat.kilometers(recording.distance) + " km", label: AppLanguage.text("Dystans"), icon: "location")
            }
            Button {
                showsLiveMap = true
            } label: {
                ZStack(alignment: .topTrailing) {
                    if recording.points.isEmpty {
                        Label(AppLanguage.text("Oczekiwanie na sygnał GPS"), systemImage: "location.circle")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(maxWidth: .infinity, minHeight: 55)
                    } else {
                        LiveRouteMap(segments: recording.routeSegments, interaction: [], reference: recording.referenceRoute)
                            .frame(height: 155)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                            .allowsHitTesting(false)
                    }
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .padding(9)
                        .foregroundStyle(TrailColor.ink)
                        .background(TrailColor.paper, in: Circle())
                        .padding(7)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(AppLanguage.text("Otwórz mapę nagrania na pełnym ekranie"))
            Button {
                model.togglePause(recording.id)
            } label: {
                Label(recording.isPaused ? AppLanguage.text("Wznów") : AppLanguage.text("Wstrzymaj"), systemImage: recording.isPaused ? "play" : "pause")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.plain)
            Button {
                model.finish()
            } label: {
                Label(AppLanguage.text("Zakończ"), systemImage: "stop.fill")
            }
            .buttonStyle(TrailButton(background: TrailColor.peach, foreground: TrailColor.ink))

            Button(role: .destructive) {
                recordingToDiscard = recording.id
            } label: {
                Label(AppLanguage.text("Odrzuć nagranie"), systemImage: "trash")
                    .font(.system(.subheadline, design: .rounded, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(TrailColor.peach)
            }
            .buttonStyle(.plain)
        }
        .padding(18)
        .foregroundStyle(.white)
        .background(TrailColor.forest, in: RoundedRectangle(cornerRadius: 27))
    }

    private func metric(_ value: String, label: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(label, systemImage: icon)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.8))
            Text(value)
                .font(.system(.title2, design: .rounded, weight: .bold).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }

    private var automationCard: some View {
        let status = model.detectionStatus
        return VStack(alignment: .leading, spacing: 3) {
            Toggle(isOn: Binding(get: { model.settings.autoStart },
                                 set: { enabled in model.updateSettings { $0.autoStart = enabled } })) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(AppLanguage.text("Autostart")).font(.subheadline.weight(.bold))
                    Text(status.description).font(.footnote).foregroundStyle(TrailColor.muted)
                }
            }
            .toggleStyle(AutostartCheckbox())
            if model.settings.autoStart && (!model.canDetect || model.locationStatus != .authorizedAlways || !model.sharing.hasAutoStartDog || model.backgroundRefreshLimited) {
                Button(AppLanguage.text("Ustawienia autostartu"), action: openSettings)
                    .font(.footnote.weight(.semibold))
            }
        }
        .padding(12)
        .background(TrailColor.paper, in: RoundedRectangle(cornerRadius: 19))
        .overlay { RoundedRectangle(cornerRadius: 19).strokeBorder(TrailColor.border) }
    }

    private var statistics: some View {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let days = (0...6).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
        let recent = model.walks.filter { $0.started >= (days.first ?? today) }
        let distances = days.map { day in
            recent.filter { calendar.isDate($0.started, inSameDayAs: day) }.reduce(0.0) { $0 + $1.distance }
        }
        let maximum = max(distances.max() ?? 0, 1)
        return VStack(alignment: .leading, spacing: 11) {
            Text(AppLanguage.text("Statystyki"))
                .font(.system(.title2, design: .serif, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 15) {
                HStack(alignment: .top, spacing: 14) {
                    statisticsSummary(AppLanguage.text("Łącznie"), walks: model.walks)
                    Rectangle().fill(TrailColor.border).frame(width: 1, height: 56)
                    statisticsSummary(AppLanguage.text("Ostatnie 7 dni"), walks: recent)
                }
                HStack(alignment: .bottom, spacing: 10) {
                    ForEach(days.indices, id: \.self) { index in
                        VStack(spacing: 4) {
                            Capsule()
                                .fill(index == days.indices.last ? TrailColor.pine : TrailColor.moss)
                                .frame(height: max(4, 45 * distances[index] / maximum))
                            Text(days[index].formatted(.dateTime.weekday(.abbreviated).locale(TrailFormat.locale)))
                                .font(.caption2.weight(.medium)).foregroundStyle(TrailColor.muted)
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(days[index].formatted(.dateTime.weekday(.wide).locale(TrailFormat.locale)))
                        .accessibilityValue(TrailFormat.kilometers(distances[index]) + " km")
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(AppLanguage.text("Dystans w poszczególne dni"))
            }
            .padding(16)
            .background(TrailColor.paper, in: RoundedRectangle(cornerRadius: 19))
            .overlay { RoundedRectangle(cornerRadius: 19).strokeBorder(TrailColor.border) }
        }
    }

    private func statisticsSummary(_ period: String, walks: [Walk]) -> some View {
        let count = walks.filter { $0.kind == .walk }.count
        let distance = walks.reduce(0.0) { $0 + $1.distance }
        return VStack(alignment: .leading, spacing: 5) {
            Text(period).font(.footnote.weight(.semibold)).foregroundStyle(TrailColor.muted)
            Text(TrailFormat.kilometers(distance) + " km")
                .font(.system(.title2, design: .rounded, weight: .heavy).monospacedDigit())
                .foregroundStyle(TrailColor.pine)
            Label(AppLanguage.text("Spacery • %lld", count), systemImage: "figure.walk")
                .font(.subheadline)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

}

private struct AutostartCheckbox: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                    .font(.title2).foregroundStyle(TrailColor.pine).accessibilityHidden(true)
                configuration.label
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(AppLanguage.text(configuration.isOn ? "Włączony" : "Wyłączony"))
    }
}

struct WalkHistory: View {
    @ObservedObject var model: WalkModel
    var limit: Int? = nil
    var openHistory: (() -> Void)? = nil
    let openSettings: () -> Void
    @State private var selectedWalk: Walk?
    @State private var dogFilter: UUID?

    private var walks: [Walk] {
        if let limit { return Array(model.walks.prefix(limit)) }
        guard let dogFilter, model.sharing.selectableDogs.contains(where: { $0.id == dogFilter }) else { return model.walks }
        return model.walks.filter {
            ($0.dogProfileID ?? $0.sharingAssignment?.dog ?? model.sharing.defaultDog) == dogFilter
        }
    }

    var body: some View {
        Group {
            if limit == nil {
                ScrollView {
                    list.padding(22).frame(maxWidth: 570).frame(maxWidth: .infinity)
                }
                .background(TrailColor.canvas.ignoresSafeArea())
            } else {
                list
            }
        }
        .sheet(item: $selectedWalk) { walk in ActivityDetail(model: model, identity: walk.historyID) }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(AppLanguage.text(limit == nil ? "Historia" : "Ostatnie aktywności"))
                .font(.system(.title2, design: .serif, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            if limit == nil && model.sharing.selectableDogs.count > 1 {
                Picker(AppLanguage.text("Pies"), selection: $dogFilter) {
                    Text(AppLanguage.text("Wszystkie psy")).tag(nil as UUID?)
                    ForEach(model.sharing.selectableDogs) { dog in
                        Text(dog.label).tag(Optional(dog.id))
                    }
                }
            }
            if walks.isEmpty {
                HStack(spacing: 13) {
                    Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(.title2)
                        .foregroundStyle(TrailColor.pine)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(AppLanguage.text("Brak spacerów")).font(.system(.subheadline, design: .rounded, weight: .bold))
                        Text(AppLanguage.text("Zapisane trasy i ich status pojawią się tutaj."))
                            .font(.footnote)
                            .foregroundStyle(TrailColor.muted)
                    }
                    Spacer(minLength: 0)
                }
                .padding(16)
                .background(TrailColor.paper, in: RoundedRectangle(cornerRadius: 18))
                .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(TrailColor.border) }
            } else {
                LazyVStack(spacing: 9) {
                    ForEach(walks, id: \.historyID) { walk in
                        ActivityRow(walk: walk, model: model,
                                    openDetails: { selectedWalk = walk },
                                    openSettings: openSettings)
                    }
                }
            }
            if limit == nil, model.sharing.hasOlderGroupWalks {
                Button(AppLanguage.text("Wczytaj starsze")) {
                    Task { await model.sharing.loadOlderGroupWalks() }
                }
                .buttonStyle(.bordered)
                .disabled(model.sharing.busy)
                if let error = model.sharing.error {
                    Text(error).font(.footnote).foregroundStyle(TrailColor.rust)
                }
            }
            if let openHistory {
                Button(action: openHistory) {
                    Label(AppLanguage.text("Zobacz całą historię"), systemImage: "arrow.right")
                        .font(.subheadline.weight(.semibold))
                }
            }
        }
    }
}

private struct ActivityRow: View {
    let walk: Walk
    @ObservedObject var model: WalkModel
    let openDetails: () -> Void
    let openSettings: () -> Void

    private var status: (String, String, Color) {
        if model.syncing.contains(walk.id) { return (AppLanguage.text("Synchronizacja"), "arrow.triangle.2.circlepath", TrailColor.pine) }
        if walk.isLocalOnly {
            return (AppLanguage.text("Tylko w dzienniku · poniżej %lld min", Int(walk.minimumUploadMinutes)), "iphone", TrailColor.muted)
        }
        switch walk.syncStatus {
        case .pending: return (AppLanguage.text("Czeka na wysyłkę"), "clock", TrailColor.muted)
        case .processing: return (AppLanguage.text("Strava przetwarza"), "clock.arrow.circlepath", TrailColor.pine)
        case .synced: return (AppLanguage.text("Wysłano do Strava"), "checkmark.circle.fill", TrailColor.pine)
        case .failed: return (AppLanguage.text("Błąd wysyłki"), "exclamationmark.circle.fill", TrailColor.rust)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: openDetails) {
                HStack(spacing: 10) {
                    DogAvatar(photo: model.sharing.dogAvatar(walk.dogProfileID ?? walk.sharingAssignment?.dog), size: 42)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(walk.kind.title).font(.system(.headline, design: .rounded))
                        Text(walk.started.formatted(.dateTime.day().month(.abbreviated).year().hour().minute()))
                            .foregroundStyle(TrailColor.muted)
                            .font(.footnote)
                    }
                    Spacer(minLength: 2)
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(TrailFormat.kilometers(walk.distance) + " km")
                            .font(.system(.headline, design: .rounded).monospacedDigit())
                        Text(TrailFormat.duration(walk.elapsed)).font(.footnote).foregroundStyle(TrailColor.muted)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(TrailColor.muted)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(AppLanguage.text("Otwiera szczegóły i mapę trasy."))

            HStack(spacing: 8) {
                Label(model.sharing.dogName(for: walk), systemImage: "pawprint")
                    .font(.caption).foregroundStyle(TrailColor.muted)
                Label(model.sharing.caregiver(for: walk), systemImage: "person")
                    .font(.caption)
                    .foregroundStyle(TrailColor.muted)
                if walk.fitnessExport == .saved {
                    FitnessMark()
                        .accessibilityLabel(AppLanguage.text("Zapisano w Apple Fitness"))
                }
                if model.sharing.isDuplicate(walk) {
                    Image(systemName: "person.2")
                        .foregroundStyle(TrailColor.muted)
                        .accessibilityLabel(AppLanguage.text("Wspólny spacer"))
                }
                if model.sharing.isUploaded(walk) {
                    Image(systemName: "cylinder.split.1x2.fill")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.gray)
                        .accessibilityLabel(AppLanguage.text("Zapisano w chmurze"))
                }
                if walk.syncStatus == .synced {
                    if let id = walk.stravaID, let url = URL(string: "https://www.strava.com/activities/\(id)") {
                        Link(destination: url) { stravaMark }
                            .accessibilityLabel(AppLanguage.text("Otwórz aktywność w Strava"))
                    } else {
                        stravaMark.accessibilityLabel(AppLanguage.text("Wysłano do Strava"))
                    }
                }
                Spacer(minLength: 0)
            }
            if model.isLocal(walk), walk.syncStatus != .synced {
                stravaControls
            }
        }
        .padding(13)
        .background(TrailColor.paper, in: RoundedRectangle(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(TrailColor.border) }
    }

    private var stravaMark: some View {
        StravaMark()
            .fill(Color(red: 0.99, green: 0.30, blue: 0.01))
            .frame(width: 14, height: 18)
            .padding(.horizontal, 4)
    }

    private var stravaControls: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(status.0, systemImage: status.1)
                    .font(.system(.caption, weight: .semibold))
                    .foregroundStyle(status.2)
                Spacer(minLength: 5)
                if walk.canSync && model.stravaConnected {
                    Button(walk.stravaID != nil ? AppLanguage.text("Ponów wyciszenie")
                           : walk.syncStatus == .processing ? AppLanguage.text("Sprawdź") : AppLanguage.text("Ponów")) {
                        model.retry(walk.id)
                    }
                        .font(.system(.footnote, weight: .bold))
                        .frame(minHeight: 28)
                        .disabled(!model.syncing.isEmpty || model.changingStrava)
                } else if walk.canSync {
                    Button(AppLanguage.text("Połącz Strava"), action: openSettings)
                        .font(.system(.footnote, weight: .bold))
                        .frame(minHeight: 28)
                }
            }
            if walk.canSync, let message = walk.syncMessage {
                Text(message).font(.caption).foregroundStyle(TrailColor.muted)
            }
        }
    }
}

private struct FitnessMark: View {
    var body: some View {
        ZStack {
            ring(.pink, inset: 0, progress: 0.88)
            ring(.green, inset: 2.5, progress: 0.72)
            ring(.cyan, inset: 5, progress: 0.58)
        }
        .frame(width: 14, height: 14)
    }

    private func ring(_ color: Color, inset: CGFloat, progress: CGFloat) -> some View {
        Circle().trim(from: 0, to: progress)
            .stroke(color, style: StrokeStyle(lineWidth: 1.65, lineCap: .round))
            .rotationEffect(.degrees(-90))
            .padding(inset)
    }
}

private struct StravaMark: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var path = Path()
        path.move(to: CGPoint(x: 0.42 * w, y: 0))
        path.addLines([CGPoint(x: 0, y: 0.62 * h), CGPoint(x: 0.23 * w, y: 0.62 * h),
                       CGPoint(x: 0.42 * w, y: 0.31 * h), CGPoint(x: 0.61 * w, y: 0.62 * h),
                       CGPoint(x: 0.84 * w, y: 0.62 * h)])
        path.closeSubpath()
        path.move(to: CGPoint(x: 0.47 * w, y: 0.62 * h))
        path.addLines([CGPoint(x: 0.74 * w, y: h), CGPoint(x: w, y: 0.62 * h),
                       CGPoint(x: 0.84 * w, y: 0.62 * h), CGPoint(x: 0.74 * w, y: 0.78 * h),
                       CGPoint(x: 0.63 * w, y: 0.62 * h)])
        path.closeSubpath()
        return path
    }
}

struct LiveRouteMap: View {
    let segments: [[RoutePoint]]
    let interaction: MapInteractionModes
    var reference: RouteReference?

    var body: some View {
        Map(interactionModes: interaction) {
            if let reference {
                ForEach(reference.segments.indices, id: \.self) { index in
                    let line = reference.segments[index].map {
                        CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                    }
                    MapPolyline(coordinates: line)
                        .stroke(.purple, style: StrokeStyle(lineWidth: 5, lineCap: .round, dash: [7, 7]))
                }
                if let first = reference.segments.first?.first {
                    Marker(AppLanguage.text("Start trasy publicznej"), systemImage: "flag.fill",
                           coordinate: .init(latitude: first.latitude, longitude: first.longitude)).tint(.purple)
                }
            }
            ForEach(segments.indices, id: \.self) { index in
                let line = segments[index].map {
                    CLLocationCoordinate2D(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude)
                }
                if line.count > 1 {
                    MapPolyline(coordinates: line)
                        .stroke(reference == nil ? TrailColor.pine : TrailColor.rust,
                                style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                }
            }
            if let point = segments.first?.first {
                Marker("Start", systemImage: "location.fill", coordinate: CLLocationCoordinate2D(
                    latitude: point.coordinate.latitude, longitude: point.coordinate.longitude
                )).tint(TrailColor.pine)
            }
            if reference != nil, let point = segments.last?.last {
                Annotation(AppLanguage.text("Twój ślad GPS"), coordinate: .init(
                    latitude: point.coordinate.latitude, longitude: point.coordinate.longitude
                )) {
                    Circle().fill(TrailColor.rust).frame(width: 11, height: 11)
                        .overlay { Circle().strokeBorder(.white, lineWidth: 2) }
                }
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
    }
}

struct LiveWalkView: View {
    @ObservedObject var model: WalkModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsDiscard = false

    var body: some View {
        NavigationStack {
            if let recording = model.current {
                LiveRouteMap(segments: recording.routeSegments, interaction: .all, reference: recording.referenceRoute)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        controls(recording)
                    }
                    .navigationTitle(recording.isPaused ? AppLanguage.text("Wstrzymano") : recording.kind.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(AppLanguage.text("Zamknij")) { dismiss() }
                        }
                    }
                    .confirmationDialog(AppLanguage.text("Odrzucić nagranie?"), isPresented: $confirmsDiscard, titleVisibility: .visible) {
                        Button(AppLanguage.text("Odrzuć nagranie"), role: .destructive) { model.discardRecording(recording.id) }
                        Button(AppLanguage.text("Anuluj"), role: .cancel) {}
                    }
            }
        }
        .foregroundStyle(TrailColor.ink)
        .tint(TrailColor.pine)
        .onChange(of: model.current?.id) { _, id in if id == nil { dismiss() } }
        .alert("Shiba Walk", isPresented: Binding(get: { model.notice != nil },
                                                 set: { if !$0 { model.notice = nil } })) {
            Button("OK", role: .cancel) { model.notice = nil }
        } message: {
            Text(model.notice ?? "")
        }
    }

    private func controls(_ recording: Recording) -> some View {
        VStack(spacing: 12) {
            Label(model.sharing.dogName(recording.dogProfileID ?? recording.sharingAssignment?.dog), systemImage: "pawprint.fill")
                .font(.footnote.weight(.semibold))
            if let route = recording.referenceRoute {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(route.title, systemImage: "line.diagonal").foregroundStyle(.purple)
                            .accessibilityLabel(AppLanguage.text("Trasa publiczna") + ": " + route.title)
                        Label(AppLanguage.text("Twój ślad GPS"), systemImage: "location.fill")
                            .foregroundStyle(TrailColor.rust)
                    }
                    Spacer()
                    Button { model.updateReference(nil) } label: {
                        Image(systemName: "eye.slash")
                            .accessibilityLabel(AppLanguage.text("Ukryj trasę publiczną"))
                    }
                    .buttonStyle(.bordered)
                }
                .font(.footnote.weight(.semibold))
            }
            HStack {
                metric(model.recordingSteps?.formatted() ?? "—", AppLanguage.text("Kroki"))
                TimelineView(.periodic(from: recording.started, by: 1)) { context in
                    metric(TrailFormat.clock(recording.elapsed(at: context.date)), AppLanguage.text("Czas"))
                }
                metric(TrailFormat.kilometers(recording.distance) + " km", AppLanguage.text("Dystans"))
            }
            HStack(spacing: 12) {
                Button(recording.isPaused ? AppLanguage.text("Wznów") : AppLanguage.text("Wstrzymaj")) { model.togglePause(recording.id) }
                    .buttonStyle(.bordered)
                Button(AppLanguage.text("Zakończ")) { model.finish() }
                    .buttonStyle(.borderedProminent)
                Button(AppLanguage.text("Odrzuć"), role: .destructive) { confirmsDiscard = true }
                    .buttonStyle(.borderless)
            }
            .controlSize(.large)
        }
        .padding(15)
        .frame(maxWidth: .infinity)
        .background(TrailColor.paper)
    }

    private func metric(_ value: String, _ label: String) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.system(.headline, design: .rounded).monospacedDigit())
            Text(label).font(.footnote).foregroundStyle(TrailColor.muted)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}
