import ActivityKit
import ChurnAPI
import SwiftUI
import WidgetKit

@main
struct ChurnWidgets: WidgetBundle {
    var body: some Widget {
        OnItsWayLiveActivity()
        ContinueWatchingWidget()
        OnItsWayWidget()
    }
}

/// Churn's colours: the wordmark's peach on a warm near-black.
enum Palette {
    static let peach = Color(red: 1.0, green: 0.878, blue: 0.761)
    static let night = Color(red: 0.067, green: 0.067, blue: 0.067)
}

struct OnItsWayLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: OnItsWayAttributes.self) { context in
            LockScreenView(summary: context.state)
                .activityBackgroundTint(Palette.night)
                .activitySystemActionForegroundColor(Palette.peach)
                .widgetURL(URL(string: "churn://on-its-way"))
        } dynamicIsland: { context in
            let summary = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    StageIcon(stage: summary.lead?.stage).font(.title2).padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let lead = summary.lead { TimeLeft(item: lead).font(.headline).padding(.trailing, 4) }
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(verbatim: summary.lead?.title ?? "").font(.headline).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        if let lead = summary.lead { Bar(item: lead) }
                        if summary.items.count + summary.more > 1 {
                            Text("\(summary.items.count + summary.more - 1) more on the way")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } compactLeading: {
                StageIcon(stage: summary.lead?.stage)
            } compactTrailing: {
                Ring(item: summary.lead)
            } minimal: {
                Ring(item: summary.lead)
            }
            .keylineTint(Palette.peach)
            .widgetURL(URL(string: "churn://on-its-way"))
        }
    }
}

/// The Lock Screen: up to three titles, nearest to done first.
private struct LockScreenView: View {
    let summary: OnItsWaySummary

    private var allReady: Bool { summary.items.allSatisfy { $0.stage == .ready } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: "Churn").font(.headline.weight(.heavy)).foregroundStyle(Palette.peach)
                Spacer()
                Text(allReady ? "Ready to Watch" : "On Its Way")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            }
            ForEach(summary.items) { item in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Spacer(minLength: 8)
                        TimeLeft(item: item).font(.subheadline).foregroundStyle(.secondary)
                    }
                    if item.stage == .downloading || item.stage == .importing { Bar(item: item) }
                }
            }
            if summary.more > 0 {
                Text("and \(summary.more) more").font(.caption).foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.white)
        .padding(16)
    }
}

struct StageIcon: View {
    let stage: OnItsWaySummary.Item.Stage?

    var body: some View {
        Image(systemName: stage == .ready ? "play.circle.fill" : "arrow.down.circle.fill")
            .foregroundStyle(Palette.peach)
            .accessibilityHidden(true)
    }
}

/// The time left while downloading, otherwise what is happening.
struct TimeLeft: View {
    let item: OnItsWaySummary.Item
    var compact = false
    /// Says when it will be ready instead of counting down: a widget's
    /// countdown fills its width and reads as a clock.
    var readyBy = false

    var body: some View {
        switch item.stage {
        case .downloading:
            if readyBy, let finishes = item.finishes, finishes > .now {
                Text("Ready by \(finishes, style: .time)")
            } else if let finishes = item.finishes, finishes > .now {
                Text(timerInterval: Date.now...finishes, countsDown: true)
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
            } else if let progress = item.progress {
                Text(progress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            }
        case .importing: Text(compact ? "Almost" : "Almost ready")
        case .waiting: Text(compact ? "Queued" : "Waiting to start")
        case .finding: Text(compact ? "Finding" : "Finding a copy")
        case .ready: Text(compact ? "Ready" : "Ready to watch").foregroundStyle(Palette.peach)
        }
    }
}

/// The Dynamic Island's compact and minimal view: a ring that fills on its
/// own while downloading, otherwise a word or an icon.
struct Ring: View {
    let item: OnItsWaySummary.Item?

    var body: some View {
        if let item, item.stage == .downloading, let started = item.started, let finishes = item.finishes,
           started < finishes {
            ProgressView(timerInterval: started...finishes, countsDown: false) {
                EmptyView()
            } currentValueLabel: {
                EmptyView()
            }
            .progressViewStyle(.circular)
            .tint(Palette.peach)
        } else if let item, item.stage != .downloading {
            TimeLeft(item: item, compact: true).font(.caption2.weight(.semibold)).lineLimit(1)
        } else {
            StageIcon(stage: item?.stage)
        }
    }
}

/// Fills on its own from the estimated start and finish; otherwise shows
/// the last known progress.
struct Bar: View {
    let item: OnItsWaySummary.Item

    var body: some View {
        Group {
            if let started = item.started, let finishes = item.finishes, started < finishes {
                ProgressView(timerInterval: started...finishes, countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
            } else {
                ProgressView(value: item.progress ?? 0)
            }
        }
        .progressViewStyle(.linear)
        .tint(Palette.peach)
    }
}
