import ChurnAPI
import SwiftUI

/// Everything Churn is getting, however it was started: what anyone
/// requested that isn't in the library yet, what's downloading, and what was
/// got on this iPhone, until it's ready (ChurnKit's ArrivalList, as on the TV).
struct OnItsWayView: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.screenLayout) private var layout
    let findSomething: () -> Void

    var body: some View {
        ScrollView {
            if !model.arrivals.items.isEmpty {
                ConnectionLine().padding(.horizontal, layout.margin).padding(.bottom, 8)
            }
            LazyVGrid(columns: layout.gridColumns, spacing: layout.gridSpacing.down) {
				ForEach(model.arrivals.items) { item in
					ArrivalCard(arrival:item)
						.onScrollVisibilityChange { if $0 { model.saw(item) } }
						.id(item.id + (item.readyAt == nil ? ".waiting" : ".ready"))
				}
            }
            .padding(.horizontal, layout.margin)
            .padding(.bottom, 24)
        }
        .overlay {
            if model.arrivals.items.isEmpty, model.isOffline {
                NeedsConnection("Seeing what's on its way needs a connection.")
            } else if model.arrivals.items.isEmpty {
                ContentUnavailableView {
                    Label("Nothing on Its Way", systemImage: "shippingbox")
                } description: {
                    Text("Movies and shows you get appear here until they're ready to watch.")
                } actions: {
                    Button("Find Something New", action: findSomething)
                        .buttonStyle(.glassProminent)
                        .tint(Brand.accent)
                        .foregroundStyle(Brand.onAccent)
                }
            }
        }
        .refreshesWhenPulled {
            await model.refreshDownloads()
            await model.refresh()
        }
    }
}

struct ArrivalCard: View {
    @Environment(PhoneModel.self) private var model
    let arrival: Arrival
    @State private var confirming = false
    @State private var stopping = false

    var body: some View {
        let status = model.status(of: arrival)
        Group {
            if let page = Page.show(arrival, in: model.library) {
                NavigationLink(value: page) { card(status) }
                    .accessibilityHint(Text("Opens the show to choose seasons or episodes"))
            } else if status.canRetry {
                Button { confirming = true } label: { card(status) }
            } else if let page = Page.movie(arrival, in: model.library) {
                // To play it once it's here, or stop its download.
                NavigationLink(value: page) { card(status) }
                    .accessibilityHint(Text("Opens its page"))
            } else {
                card(status)
            }
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityElement(children: .combine)
        .contextMenu { ArrivalMenu(arrival: arrival) { confirming = true } stop: { stopping = true } }
        .arrivalQuestions(arrival, asking: $confirming, stopping: $stopping)
    }

    private func card(_ status: Arrival.Status) -> some View {
        PosterCard(url: model.image(arrival.imageUrl), title: arrival.title,
                   symbol: arrival.kind == .movie ? "film" : "tv", status: status) {
            status.text.foregroundStyle(status.tint)
        }
    }
}
