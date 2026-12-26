import ChurnAPI
import SwiftUI

// This person's own rating of a title, on Apple TV.

/// Three thumbs beside Play. Choosing the chosen one again takes the rating
/// back. Nothing at all when this Churn or this title can't be rated.
struct RatingThumbs: View {
    @Environment(AppModel.self) private var model
    let item: LibraryItem
    @State private var played: [YourRating.Verdict: Int] = [:]

    var body: some View {
        if model.ratings.canRate(item) {
            let current = model.ratings.verdict(for: item)
            ForEach(YourRating.Verdict.allCases, id: \.self) { verdict in
                Button {
                    if current != verdict { played[verdict, default: 0] += 1 }
                    model.ratings.rate(item, current == verdict ? nil : verdict)
                } label: {
                    VerdictIcon(verdict: verdict, filled: current == verdict, played: played[verdict, default: 0], reach: nil)
                }
                .accessibilityLabel(verdict.label)
                .accessibilityAddTraits(current == verdict ? .isSelected : [])
                .overlay { if verdict == .loved { Hearts(played: played[verdict, default: 0], reach: 110) } }
            }
            if model.ratings.unsaved == item.id {
                Text("Your rating couldn't be saved. Try again.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// "What did you think?" once something was watched: one press answers, Back
/// skips it, and left alone it goes away by itself.
struct RatingQuestionSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    let item: LibraryItem
    private enum Choice: Hashable { case verdict(YourRating.Verdict), notNow }
    @FocusState private var focus: Choice?
    @State private var played: [YourRating.Verdict: Int] = [:]

    var body: some View {
        VStack(spacing: 44) {
            Text("What did you think of \(item.name)?").font(.title2).fontWeight(.semibold)
                .multilineTextAlignment(.center)
            HStack(spacing: 32) {
                ForEach(YourRating.Verdict.allCases, id: \.self) { verdict in
                    Button {
                        // It stays long enough to see the answer land.
                        played[verdict, default: 0] += 1
                        model.ratings.rate(item, verdict)
                    } label: {
                        VStack(spacing: 14) {
                            VerdictIcon(verdict: verdict, filled: model.ratings.verdict(for: item) == verdict,
                                        played: played[verdict, default: 0], reach: nil)
                                .font(.title2)
                            verdict.label.font(.callout)
                        }
                        .frame(width: 260, height: 130)
                    }
                    .focused($focus, equals: .verdict(verdict))
                    .overlay { if verdict == .loved { Hearts(played: played[verdict, default: 0], reach: 190) } }
                }
            }
            if model.ratings.unsaved == item.id {
                Text("Your rating couldn't be saved. Try again.").font(.callout).foregroundStyle(.secondary)
            }
            Button("Not Now") { model.ratings.doneAsking() }.focused($focus, equals: .notNow)
        }
        .padding(60)
        .defaultFocus($focus, .verdict(.liked))
        // Starts again whenever the focus moves: someone is choosing.
        .task(id: focus) {
            guard !voiceOver, (try? await Task.sleep(for: .seconds(30))) != nil else { return }
            model.ratings.doneAsking()
        }
    }
}
