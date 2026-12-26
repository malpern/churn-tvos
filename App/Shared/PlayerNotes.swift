import ChurnAPI
import SwiftUI

extension TitleNotesRequest {
    /// Whether the player has something to show, or to ask for. Nothing comes
    /// up over a film only to say that there is nothing.
    var isWorthOffering: Bool {
        guard let notes else { return false }
        if writing || !notes.notice.isEmpty { return true }
        return canAsk && (notes.state == .ready || notes.state == .unavailable)
    }
}

/// What to look and listen for, read in the player: the part of a movie's
/// introduction that is about the film in front of you. The rest stays on the
/// movie's page, since following it would mean leaving the film.
struct PlayerNotes: View {
    let request: TitleNotesRequest

    #if os(tvOS)
    var columns = true
    private let gap = 56.0
    private let spacing = 20.0
    private let line = 8.0
    private let small = Font.caption2
    #else
    var columns = false
    private let gap = 24.0
    private let spacing = 14.0
    private let line = 2.0
    private let small = Font.caption
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            if let notes = request.notes {
                let layout = columns ? AnyLayout(HStackLayout(alignment: .top, spacing: gap))
                                     : AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                if !notes.notice.isEmpty {
                    layout {
                        ForEach(notes.notice) { note in
                            VStack(alignment: .leading, spacing: line) {
                                Text(verbatim: note.heading).font(.callout.weight(.semibold))
                                // Brighter than secondary, which is hard to read on glass over a film.
                                Text(verbatim: note.text).font(.callout).foregroundStyle(.primary.opacity(0.8))
                            }
                            .frame(maxWidth: columns ? 520 : .infinity, alignment: .leading)
                            .accessibilityElement(children: .combine)
                            .transition(.opacity)
                        }
                    }
                }
                if request.writing {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        if notes.why == nil { Text("Reading about it…") } else { Text("Writing…") }
                    }
                    .font(small).foregroundStyle(.secondary)
                    .accessibilityElement(children: .combine)
                } else if let problem = request.problem {
                    problem.font(.callout).foregroundStyle(.secondary)
                } else if let source = notes.source, !notes.notice.isEmpty {
                    Text("Written by Claude from \(source.name). It can be wrong.").font(small).foregroundStyle(.secondary)
                } else if notes.notice.isEmpty, notes.state == .ok {
                    Text("Claude had nothing to point out in this one.").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        // Fades in only while someone watches it being written.
        .animation(request.watched ? .easeOut(duration: 0.5) : nil, value: request.pieces)
    }
}
