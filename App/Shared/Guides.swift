import ChurnAPI
import SwiftUI

// Guides to a director, a kind of film, a movement or a technique. Claude
// writes one when someone who searched for it asks, and the household keeps it.

#if os(tvOS)
private typealias GuideModel = AppModel
#else
private typealias GuideModel = PhoneModel
#endif

/// Follows a guide until it is finished, and has it written only when someone
/// pressed something to ask for it.
@MainActor @Observable
final class GuideRequest {
    private(set) var guide: Guide?
    /// Churn didn't answer.
    private(set) var failed = false
    /// Whether it was written while this page was open, when its parts fade in.
    private(set) var watched = false
    private var asking = false
    /// Pressed, and not yet asked for.
    @ObservationIgnored private var pressed: Bool
    @ObservationIgnored private let pause: @Sendable () async throws -> Void

    init(pressed: Bool, pause: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(1)) }) {
        self.pressed = pressed
        self.pause = pause
    }

    var writing: Bool { asking || guide?.state == .writing }

    /// Changes as each part arrives.
    var pieces: Int {
        (guide?.story?.blocks ?? []).reduce(0) { count, block in
            if case .text(let text) = block { count + Story.paragraphs(text).count } else { count + 1 }
        }
    }

    /// Ask the next time the page looks.
    func press() { pressed = true }

    /// For as long as the page is open. Coming back to it asks for nothing again.
    func follow(_ id: String, client: ChurnClient) async {
        failed = false
        var next: Guide?
        if pressed {
            pressed = false
            asking = true
            watched = true
            next = try? await client.askForGuide(id)
            asking = false
        } else {
            next = try? await client.guide(id)
        }
        var missed = 0
        while !Task.isCancelled {
            if let next {
                guide = next
                missed = 0
                guard next.state == .writing else { return }
                watched = true
            } else {
                missed += 1
                // The server goes on writing; only this page has lost touch.
                if guide?.state != .writing || missed > 5 { return failed = true }
            }
            do { try await pause() } catch { return }
            next = try? await client.guide(id)
        }
    }
}

/// Discover's row of finished guides. Nothing until someone has had one written.
struct GuidesShelf: View {
    var body: some View {
        StoryShelf("Guides") { try await $0.guides() } opens: {
            .guide(GuideOffer(state: .ok, id: $0.id, title: $0.title, subtitle: $0.subtitle))
        }
    }
}

/// Under the results of a search for a subject: its guide, or the way to have
/// one written.
struct GuideOfferCard: View {
    let offer: GuideOffer

    var body: some View {
        NavigationLink(value: route) { card }
            #if os(tvOS)
            .buttonStyle(.card)
            #else
            .buttonStyle(.plain)
            .pointerHover()
            #endif
    }

    private var route: StoryRoute {
        offer.isStory ? .story(StorySummary(id: offer.id, title: offer.title, subtitle: offer.subtitle)) : .guide(offer)
    }

    private var card: some View {
        HStack(spacing: Self.gap) {
            Image(systemName: "book").font(.title2).foregroundStyle(.tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                if offer.state == .ready {
                    Text("Write a guide to \(offer.title)").font(.headline)
                } else {
                    Text("A guide to \(offer.title)").font(.headline)
                }
                detail.font(.subheadline).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(Self.gap)
        .background(.primary.opacity(0.08))
        .clipShape(.rect(cornerRadius: 14))
        .contentShape(.rect(cornerRadius: 14))
        .frame(maxWidth: Self.width)
        .accessibilityElement(children: .combine)
    }

    private var detail: Text {
        if offer.state == .writing { return Text("Being written now") }
        if let subtitle = offer.subtitle { return Text(verbatim: subtitle) }
        return Text("By Claude, from around the web. Takes about two minutes.")
    }

    #if os(tvOS)
    private static let gap: CGFloat = 28
    private static let width: CGFloat = 1000
    #else
    private static let gap: CGFloat = 16
    private static let width: CGFloat = 560
    #endif
}

/// A guide, section by section while it is written.
struct GuidePage: View {
    @Environment(GuideModel.self) private var model
    let offer: GuideOffer
    @State private var request: GuideRequest
    @State private var attempt = 0

    private struct LoadKey: Equatable {
        let client: ChurnClient?
        let attempt: Int
    }

    init(offer: GuideOffer) {
        self.offer = offer
        // "Write a guide to…" was pressed to get here.
        _request = State(initialValue: GuideRequest(pressed: offer.state == .ready))
    }

    private var guide: Guide? { request.guide }

    var body: some View {
        StoryScreen(title: offer.title, story: guide?.story) {
            VStack(alignment: .leading, spacing: 28) {
                if let story = guide?.story {
                    StoryContents(story: story, isBeingWritten: request.writing)
                    if request.writing { progress(Text("Writing…")) }
                    if request.failed { lostTouch }
                } else {
                    beginning
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Fades in only while someone watches it being written.
            .animation(request.watched ? .easeOut(duration: 0.5) : nil, value: request.pieces)
        }
        .task(id: LoadKey(client: model.client, attempt: attempt)) {
            if let client = model.client { await request.follow(offer.id, client: client) }
        }
    }

    /// Before there is anything to read.
    private var beginning: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Guide").font(.subheadline.weight(.semibold)).textCase(.uppercase).foregroundStyle(.tint)
                Text(verbatim: guide?.title ?? offer.title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                if request.writing {
                    progress(Text("Reading about it…"))
                } else if guide == nil, !request.failed {
                    ProgressView()
                }
            }
            #if os(tvOS)
            // Something for the remote to rest on until there is text.
            .focusable(request.writing)
            #endif
            if request.failed {
                lostTouch
            } else if let state = guide?.state, !request.writing {
                explanation(state).foregroundStyle(.secondary)
                if state == .ready || state == .unavailable {
                    Button(state == .ready ? "Write the Guide" : "Try Again") {
                        request.press()
                        attempt += 1
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func explanation(_ state: TitleNotes.State) -> Text {
        switch state {
        case .ready: Text("Nobody has asked for this guide yet. Claude writes it from around the web, which takes about two minutes.")
        case .off: Text("Guides need Claude, which an admin can turn on in Settings.")
        case .unsourced: Text("Too little has been written about this to make a guide.")
        default: state.problem ?? Text("Claude couldn't write this just now. Try again in a while.")
        }
    }

    private var lostTouch: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Churn didn't answer.").foregroundStyle(.secondary)
            Button("Try Again") { attempt += 1 }
        }
    }

    private func progress(_ text: Text) -> some View {
        HStack(spacing: 10) {
            ProgressView()
                #if !os(tvOS)
                .controlSize(.small)
                #endif
            text
        }
        .font(.callout).foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}
