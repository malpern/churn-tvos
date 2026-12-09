import ChurnAPI
import SwiftUI

/// Something on its way, on Home's On Its Way shelf: everything Churn is
/// getting, however it was started, until it's ready (ChurnKit's ArrivalList,
/// as on the TV).
struct ShelfArrival: View {
    @Environment(\.screenLayout) private var layout
    let arrival: Arrival

    var body: some View {
        ArrivalCard(arrival: arrival).frame(width: layout.shelfPosterWidth)
    }
}

struct ArrivalCard: View {
    @Environment(PhoneModel.self) private var model
    let arrival: Arrival
    @State private var confirming = false

    var body: some View {
        let status = model.status(of: arrival)
        Button {
            if status.canRetry { confirming = true }
        } label: {
            PosterCard(url: model.image(arrival.imageUrl), title: arrival.title,
                       symbol: arrival.kind == .movie ? "film" : "tv", status: status) {
                status.text.foregroundStyle(status.tint)
            }
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityElement(children: .combine)
        .confirmationDialog(Text(verbatim: arrival.title), isPresented: $confirming, titleVisibility: .visible) {
            Button("Try Again") { Task { await model.get(arrival.result) } }
        } message: {
            if case let .noCopy(detail?) = status { Text(verbatim: detail) }
            else if case let .failed(message) = status { Text(verbatim: message) }
        }
    }
}
