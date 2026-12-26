import ChurnAPI
import SwiftUI

// This person's own rating of a title, on iPhone, iPad and Mac.

/// Three thumbs. Choosing the chosen one again takes the rating back.
/// Nothing at all when this Churn or this title can't be rated.
struct RatingThumbs: View {
    @Environment(PhoneModel.self) private var model
    let item: ChurnAPI.LibraryItem
    @State private var answer = Answer()
    /// The last tap here: what plays and what is felt.
    private struct Answer: Equatable { var taps = 0; var verdict: YourRating.Verdict? }

    var body: some View {
        if model.ratings.canRate(item) {
            let current = model.ratings.verdict(for: item)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 0) {
                    ForEach(YourRating.Verdict.allCases, id: \.self) { verdict in
                        let selected = current == verdict
                        Button {
                            answer = Answer(taps: answer.taps + 1, verdict: selected ? nil : verdict)
                            model.ratings.rate(item, selected ? nil : verdict)
                        } label: {
                            VerdictIcon(verdict: verdict, filled: selected,
                                        played: answer.verdict == verdict ? answer.taps : 0)
                                .font(.body.weight(.medium))
                                .foregroundStyle(selected ? Brand.accent : .primary)
                                .frame(minWidth: 58, minHeight: 44)
                                .contentShape(.capsule)
                        }
                        .buttonStyle(.plain)
                        #if os(iOS)
                        .hoverEffect(.highlight)
                        #endif
                        .help(verdict.label)
                        .accessibilityLabel(verdict.label)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 6)
                .glassEffect(.regular.interactive(), in: .capsule)
                if model.ratings.unsaved == item.id {
                    Text("Your rating couldn't be saved. Try again.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .sensoryFeedback(trigger: answer) { _, answer in Self.feel(of: answer.verdict) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Your Rating"))
        }
    }

    /// Each answer feels different: a double tap, a firm one or a soft one.
    /// Taking it back is only a tick.
    private static func feel(of verdict: YourRating.Verdict?) -> SensoryFeedback {
        #if os(macOS)
        .levelChange
        #else
        switch verdict {
        case .loved: .success
        case .liked: .impact(weight: .medium)
        case .disliked: .impact(flexibility: .soft, intensity: 0.6)
        case nil: .selection
        }
        #endif
    }
}

extension View {
    /// "What did you think?", along the bottom once something was watched.
    /// It takes nothing over, and goes away by itself.
    func asksForRatings(above margin: CGFloat) -> some View { modifier(RatingQuestionCard(margin: margin)) }
}

private struct RatingQuestionCard: ViewModifier {
    @Environment(PhoneModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    let margin: CGFloat

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let item = model.ratings.asking {
                    card(item)
                        .padding(.horizontal, 16)
                        .padding(.bottom, margin)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                        .task(id: item.id) {
                            AccessibilityNotification.Announcement(String(localized: "What did you think of \(item.name)?")).post()
                            // Time enough to notice it; VoiceOver may need longer.
                            guard !voiceOver, (try? await Task.sleep(for: .seconds(30))) != nil else { return }
                            model.ratings.doneAsking()
                        }
                }
            }
            .animation(reduceMotion ? .easeOut(duration: 0.2) : .smooth(duration: 0.35), value: model.ratings.asking)
    }

    private func card(_ item: ChurnAPI.LibraryItem) -> some View {
        VStack(spacing: 14) {
            HStack(alignment: .top) {
                Text("What did you think of \(item.name)?")
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    model.ratings.doneAsking()
                } label: {
                    Image(systemName: "xmark").font(.footnote.bold()).foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Not Now"))
                .padding(.top, -12).padding(.trailing, -12)
            }
            RatingThumbs(item: item)
        }
        .padding(18)
        .frame(maxWidth: 420)
        .background(.regularMaterial, in: .rect(cornerRadius: 26))
        .shadow(color: .black.opacity(0.25), radius: 18, y: 6)
        .accessibilityElement(children: .contain)
    }
}
