import CoreLocation
import MapKit
import SwiftUI

struct Dashboard: View {
    @ObservedObject var model: WalkModel
    @State private var showsSettings = false
    @State private var selectedWalk: Walk?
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
                automationCard
                history
            }
            .padding(.horizontal, 22)
            .padding(.top, 12)
            .padding(.bottom, 30)
            .frame(maxWidth: 570)
            .frame(maxWidth: .infinity)
        }
        .background(TrailColor.canvas.ignoresSafeArea())
        .foregroundStyle(TrailColor.ink)
        .sheet(isPresented: $showsSettings) { SettingsView(model: model) }
        .sheet(item: $selectedWalk) { walk in ActivityDetail(model: model, walkID: walk.id) }
        .confirmationDialog("Odrzucić nagranie?", isPresented: discardPresented, titleVisibility: .visible,
                            presenting: recordingToDiscard) { id in
            Button("Odrzuć nagranie", role: .destructive) { model.discardRecording(id) }
            Button("Kontynuuj nagrywanie", role: .cancel) {}
        } message: { _ in
            Text("Bieżąca trasa zostanie skasowana.")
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
            Text("Shiba Walk")
                .font(.system(.title2, design: .rounded, weight: .heavy))
                .tracking(-0.7)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button {
                showsSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 20, weight: .semibold))
                    .frame(width: 46, height: 46)
                    .background(TrailColor.paper, in: Circle())
                    .overlay { Circle().strokeBorder(TrailColor.border) }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Ustawienia")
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
            .accessibilityHint("Rozpoczyna nagrywanie GPS.")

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
                Text(model.settings.defaultKind == .walk ? "Czas na\nspacer." : "Czas na\nwędrówkę.")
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
                    Label(recording.automatic ? "Nagrywanie automatyczne" : "Trwa nagrywanie",
                          systemImage: "record.circle")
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
                    metric(TrailFormat.clock(context.date.timeIntervalSince(recording.started)),
                           label: "Czas", icon: "clock")
                }
                metric(TrailFormat.kilometers(recording.distance) + " km", label: "Dystans", icon: "location")
            }
            if recording.points.count >= 2 {
                let coordinates = recording.points.map {
                    CLLocationCoordinate2D(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude)
                }
                Map(interactionModes: []) {
                    MapPolyline(coordinates: coordinates).stroke(TrailColor.pine, lineWidth: 4)
                }
                .mapStyle(.standard(pointsOfInterest: .excludingAll))
                .frame(height: 155)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .accessibilityLabel("Mapa nagranego odcinka")
            } else {
                Label(recording.points.isEmpty ? "Oczekiwanie na sygnał GPS" : "Oczekiwanie na kolejne punkty GPS",
                      systemImage: "location.circle")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.78))
            }
            Button {
                model.finish()
            } label: {
                Label("Zakończ", systemImage: "stop.fill")
            }
            .buttonStyle(TrailButton(background: TrailColor.peach, foreground: TrailColor.ink))

            Button(role: .destructive) {
                recordingToDiscard = recording.id
            } label: {
                Label("Odrzuć nagranie", systemImage: "trash")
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
        return Button {
            showsSettings = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: status.icon)
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 42, height: 42)
                    .background(TrailColor.moss, in: RoundedRectangle(cornerRadius: 13))
                    .foregroundStyle(TrailColor.pine)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(status.title).font(.system(.subheadline, design: .rounded, weight: .bold))
                    Text(status.description).font(.footnote).foregroundStyle(TrailColor.muted)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(TrailColor.muted)
                    .accessibilityHidden(true)
            }
            .padding(12)
            .background(TrailColor.paper, in: RoundedRectangle(cornerRadius: 19))
            .overlay { RoundedRectangle(cornerRadius: 19).strokeBorder(TrailColor.border) }
        }
        .buttonStyle(.plain)
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Ostatnie aktywności")
                .font(.system(.title2, design: .serif, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            if model.walks.isEmpty {
                HStack(spacing: 13) {
                    Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(.title2)
                        .foregroundStyle(TrailColor.pine)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Brak spacerów").font(.system(.subheadline, design: .rounded, weight: .bold))
                        Text("Zapisane trasy i ich status pojawią się tutaj.")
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
                    ForEach(model.walks) { walk in
                        ActivityRow(walk: walk, model: model,
                                    openDetails: { selectedWalk = walk },
                                    openSettings: { showsSettings = true })
                    }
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
        if model.syncing.contains(walk.id) { return ("Synchronizacja", "arrow.triangle.2.circlepath", TrailColor.pine) }
        if walk.isLocalOnly {
            return ("Tylko w dzienniku · poniżej \(walk.minimumUploadMinutes) min", "iphone", TrailColor.muted)
        }
        switch walk.syncStatus {
        case .pending: return ("Czeka na wysyłkę", "clock", TrailColor.muted)
        case .processing: return ("Strava przetwarza", "clock.arrow.circlepath", TrailColor.pine)
        case .synced: return ("Wysłano do Strava", "checkmark.circle.fill", TrailColor.pine)
        case .failed: return ("Błąd wysyłki", "exclamationmark.circle.fill", TrailColor.rust)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: openDetails) {
                HStack(spacing: 10) {
                    Image(systemName: walk.kind.icon)
                        .font(.system(size: 20, weight: .semibold))
                        .frame(width: 42, height: 42)
                        .background(TrailColor.moss, in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityHidden(true)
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
            .accessibilityHint("Otwiera szczegóły i mapę trasy.")

            HStack {
                Label(status.0, systemImage: status.1)
                    .font(.system(.caption, weight: .semibold))
                    .foregroundStyle(status.2)
                Spacer(minLength: 5)
                if let id = walk.stravaID, let url = URL(string: "https://www.strava.com/activities/\(id)") {
                    Link(destination: url) {
                        Image(systemName: "arrow.up.right").frame(minWidth: 36, minHeight: 28)
                    }
                    .accessibilityLabel("Otwórz aktywność w Strava")
                } else if walk.canSync && model.stravaConnected {
                    Button(walk.syncStatus == .processing ? "Sprawdź" : "Ponów") { model.retry(walk.id) }
                        .font(.system(.footnote, weight: .bold))
                        .frame(minHeight: 28)
                        .disabled(!model.syncing.isEmpty || model.changingStrava)
                } else if walk.canSync {
                    Button("Połącz Strava", action: openSettings)
                        .font(.system(.footnote, weight: .bold))
                        .frame(minHeight: 28)
                }
            }
            if walk.canSync, let message = walk.syncMessage {
                Text(message).font(.caption).foregroundStyle(TrailColor.muted)
            }
        }
        .padding(13)
        .background(TrailColor.paper, in: RoundedRectangle(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(TrailColor.border) }
    }
}
