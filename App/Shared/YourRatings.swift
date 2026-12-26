import ChurnAPI
import ChurnPlayback
import SwiftUI

/// What the signed-in person thought of the library's titles, and the one
/// question Churn asks after something was watched. The same in every app.
@MainActor @Observable
final class YourRatings {
    /// Nil until Churn has said, and always with a Churn too old for ratings:
    /// then no app shows any thumbs.
    private var ratings: [YourRating]?
    /// The title being asked about.
    private(set) var asking: ChurnAPI.LibraryItem?
    /// The title whose rating couldn't be saved.
    private(set) var unsaved: ChurnAPI.LibraryItem.ID?
    @ObservationIgnored private var client: ChurnClient?
    /// Watched, and to be asked about once the player has closed.
    @ObservationIgnored private var waiting: RatingQuestion?
    /// Counts changes made here, so an older answer doesn't undo a newer one.
    @ObservationIgnored private var changes = 0
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// How long the question stays after an answer: enough to see it filled in.
    @ObservationIgnored private let pause: Duration

    init(pause: Duration = .seconds(1.1)) { self.pause = pause }

    func clear() {
        ratings = nil
        asking = nil
        unsaved = nil
        client = nil
        waiting = nil
        saving = nil
        changes += 1
    }

    func load(_ client: ChurnClient) async {
        self.client = client
        let before = changes
        // Out of reach: what's known stays.
        guard let found = try? await client.yourRatings(), before == changes else { return }
        ratings = found
    }

    func canRate(_ item: ChurnAPI.LibraryItem) -> Bool { ratings != nil && item.tmdbId != nil }

    func verdict(for item: ChurnAPI.LibraryItem) -> YourRating.Verdict? { entry(for: item)?.verdict }

    private func entry(for item: ChurnAPI.LibraryItem) -> YourRating? { ratings?.first { $0.isFor(item) } }

    /// Shows at once, and goes back if Churn couldn't save it. Nil takes the
    /// rating back. Saved one after another, so the last thumb pressed is kept.
    @discardableResult
    func rate(_ item: ChurnAPI.LibraryItem, _ verdict: YourRating.Verdict?) -> Task<Void, Never> {
        guard let client, let tmdbId = item.tmdbId else { return Task {} }
        changes += 1
        let (change, before, earlier) = (changes, ratings, saving)
        unsaved = nil
        ratings = [YourRating(kind: item.type == .movie ? .movie : .show, tmdbId: tmdbId, verdict: verdict)]
            + (ratings ?? []).filter { !$0.isFor(item) }
        let task = Task {
            await earlier?.value
            let saved = try? await client.rate(item, verdict)
            guard change == changes else { return }
            ratings = saved ?? before
            guard saved != nil else {
                unsaved = item.id
                return
            }
            // Answered, on the question or on the title's own page.
            guard asking?.id == item.id else { return }
            Task {
                try? await Task.sleep(for: pause)
                if change == changes, asking?.id == item.id { doneAsking() }
            }
        }
        saving = task
        return task
    }

    // MARK: Asking

    /// Playback of something stopped. The question waits for the player to
    /// close, so going on to the next season isn't interrupted.
    func watched(_ question: RatingQuestion?) {
        if let question { waiting = question }
    }

    /// The player closed: ask about what was watched, unless this person has
    /// rated it or been asked before, here or on another device.
    /// - Parameter busy: whether something is playing again.
    func ask(in library: [ChurnAPI.LibraryItem], busy: () -> Bool) async {
        guard let client, let question = waiting, !busy() else { return }
        waiting = nil
        let before = changes
        guard let item = library.first(where: { $0.id == question.itemId }), item.tmdbId != nil,
              let latest = try? await client.yourRatings(), before == changes else { return }
        ratings = latest
        guard entry(for: item) == nil else { return }
        guard !busy() else {
            waiting = question
            return
        }
        asking = item
        // Losing this only means being asked once more.
        try? await client.askedAbout(item)
    }

    func doneAsking() { asking = nil }
}

extension YourRating.Verdict {
    var label: Text {
        switch self {
        case .disliked: Text("Not for Me")
        case .liked: Text("I Liked It")
        case .loved: Text("I Loved It")
        }
    }
}

/// One thumb down, one up, or two up; filled when it's the one chosen.
/// Each answer moves in its own way when `played` goes up: a dip, a bounce, or
/// two bounces and a burst of hearts. With Reduce Motion it only fills in.
struct VerdictIcon: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let verdict: YourRating.Verdict
    let filled: Bool
    var played = 0
    /// How far the hearts fly. Nil where the button would cut them off, and
    /// draws them itself (Apple TV).
    var reach: CGFloat? = 38
    @State private var first = 0
    @State private var second = 0

    var body: some View {
        Group {
            switch verdict {
            case .disliked:
                Image(systemName: filled ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                    .symbolEffect(.bounce.down, value: first)
            case .liked: up(first)
            case .loved:
                HStack(spacing: -3) { up(first); up(second) }
                    .overlay { if let reach { Hearts(played: played, reach: reach) } }
            }
        }
        .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
        .onChange(of: played) { before, now in
            // Back to zero when another thumb was chosen.
            guard now > before, !reduceMotion else { return }
            first += 1
            Task {
                try? await Task.sleep(for: .milliseconds(130))
                second += 1
            }
        }
    }

    private func up(_ bounces: Int) -> some View {
        Image(systemName: filled ? "hand.thumbsup.fill" : "hand.thumbsup")
            .symbolEffect(.bounce.up, value: bounces)
    }
}

/// A few small hearts that fly out and fade, once each time `played` goes up.
struct Hearts: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let played: Int
    let reach: CGFloat
    private struct Flight { var distance = 0.0, scale = 0.2, opacity = 0.0 }
    private static let count = 7
    @State private var flights = 0

    var body: some View {
        ZStack {
            ForEach(0..<Self.count, id: \.self) { index in
                // A fan above the thumbs, every other heart a little nearer and smaller.
                let angle = Angle.degrees(-170 + 160 * Double(index) / Double(Self.count - 1)).radians
                let near = index.isMultiple(of: 2) ? 1 : 0.7
                Image(systemName: "heart.fill")
                    .font(.system(size: reach * 0.3 * near))
                    .foregroundStyle(.pink)
                    .keyframeAnimator(initialValue: Flight(), trigger: flights) { heart, flight in
                        heart.scaleEffect(flight.scale).opacity(flight.opacity)
                            .offset(x: cos(angle) * flight.distance, y: sin(angle) * flight.distance)
                    } keyframes: { _ in
                        KeyframeTrack(\.distance) {
                            CubicKeyframe(reach * near, duration: 0.35)
                            CubicKeyframe(reach * near * 1.15, duration: 0.35)
                        }
                        KeyframeTrack(\.scale) {
                            SpringKeyframe(1, duration: 0.3)
                            CubicKeyframe(0.6, duration: 0.4)
                        }
                        KeyframeTrack(\.opacity) {
                            LinearKeyframe(1, duration: 0.08)
                            LinearKeyframe(1, duration: 0.3)
                            LinearKeyframe(0, duration: 0.32)
                        }
                    }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: played) { before, now in
            guard now > before, !reduceMotion else { return }
            Task {
                // With the second thumb's bounce.
                try? await Task.sleep(for: .milliseconds(130))
                flights += 1
            }
        }
    }
}

/// A line under a recommended film: which film this person loved led to it.
struct BecauseYouLoved: View {
    let title: String
    var body: some View { Text("Because you loved \(title)") }
}
