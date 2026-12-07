import ActivityKit
import SwiftUI
import WidgetKit

@main
struct WalkActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WalkActivityAttributes.self) { context in
            let polish = context.attributes.polish
            let state = context.state
            HStack(spacing: 14) {
                Image(systemName: context.attributes.hiking ? "figure.hiking" : "figure.walk")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Color(red: 0.72, green: 0.91, blue: 0.71))
                    .frame(width: 42, height: 42)
                    .background(.white.opacity(0.13), in: Circle())
                VStack(alignment: .leading, spacing: 5) {
                    Text("Shiba Walk").font(.headline)
                    Text(state.pausedSeconds == nil
                         ? (polish ? "Trwa nagranie" : "Recording")
                         : (polish ? "Wstrzymano" : "Paused"))
                        .font(.caption).foregroundStyle(.white.opacity(0.78))
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 5) {
                    clock(state)
                        .font(.title3.weight(.bold).monospacedDigit())
                    Text(distance(state, polish: polish))
                        .font(.caption.weight(.medium).monospacedDigit())
                }
            }
            .padding(16)
            .foregroundStyle(.white)
            .activityBackgroundTint(Color(red: 0.06, green: 0.19, blue: 0.14))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("Shiba Walk", systemImage: context.attributes.hiking ? "figure.hiking" : "figure.walk")
                        .font(.caption.weight(.semibold))
                }
                DynamicIslandExpandedRegion(.trailing) {
                    clock(context.state)
                        .font(.headline.monospacedDigit())
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(distance(context.state, polish: context.attributes.polish))
                        .font(.title3.weight(.semibold))
                }
            } compactLeading: {
                Image(systemName: context.state.pausedSeconds == nil ? "figure.walk" : "pause.fill")
            } compactTrailing: {
                Text(distance(context.state, polish: context.attributes.polish))
                    .font(.caption.monospacedDigit()).fixedSize()
            } minimal: {
                Image(systemName: context.state.pausedSeconds == nil ? "figure.walk" : "pause.fill")
            }
        }
    }

    @ViewBuilder
    private func clock(_ state: WalkActivityAttributes.ContentState) -> some View {
        if let seconds = state.pausedSeconds {
            Text(verbatim: String(format: "%02d:%02d", seconds / 60, seconds % 60))
        } else {
            Text(timerInterval: state.clockStart...state.clockStart.addingTimeInterval(48 * 60 * 60),
                 countsDown: false, showsHours: true)
                .multilineTextAlignment(.trailing)
                .frame(minWidth: 52, idealWidth: 72)
        }
    }

    private func distance(_ state: WalkActivityAttributes.ContentState, polish: Bool) -> String {
        let locale = Locale(identifier: polish ? "pl_PL" : "en_US")
        return (state.distanceMeters / 1_000).formatted(.number.precision(.fractionLength(2)).locale(locale)) + " km"
    }
}
