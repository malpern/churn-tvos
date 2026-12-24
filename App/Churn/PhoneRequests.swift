import ChurnAPI
import SwiftUI

/// An iPhone this TV hasn't met, waiting for someone to allow it.
struct PhoneAsking: Identifiable, Equatable {
    let id = UUID()
    let key: Data
    let device: String
    /// The title as Churn names it, not as the iPhone does.
    let title: String
}

/// iPhones on this Wi-Fi asking this TV to play something (PlayOnTV.swift).
@MainActor @Observable
final class PhoneRequests {
    /// Shown over the app until answered.
    private(set) var asking: PhoneAsking?
    private(set) var allowed: Set<Data>

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let patience: Duration
    @ObservationIgnored private var reply: CheckedContinuation<TVPlayAnswer, Never>?
    /// After "Don't Allow", nobody new is asked about until then, so nobody
    /// on the Wi-Fi can keep putting the question up.
    @ObservationIgnored private var quietUntil = Date.distantPast
    private static let saved = "allowedPhones"
    private static let quiet: TimeInterval = 60

    init(defaults: UserDefaults, patience: Duration = PlayOnTV.patience, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.patience = patience
        self.now = now
        allowed = Set((defaults.array(forKey: Self.saved) as? [Data]) ?? [])
    }

    /// Whether an unknown iPhone may be asked about now.
    var canAsk: Bool { asking == nil && now() >= quietUntil }

    /// Puts the question on the TV: `.playing` when allowed.
    func ask(_ request: TVPlayAsk, title: String) async -> TVPlayAnswer {
        guard canAsk else { return .busy }
        let question = PhoneAsking(key: request.key, device: request.shownDevice, title: title)
        let limit = Task { [weak self, patience] in
            try await Task.sleep(for: patience)
            self?.finish(.busy, question)
        }
        defer { limit.cancel() }
        let answer = await withCheckedContinuation { reply in
            self.reply = reply
            asking = question
        }
        if answer == .playing {
            allowed.insert(request.key)
            defaults.set(Array(allowed), forKey: Self.saved)
        }
        return answer
    }

    func allow() { finish(.playing, asking) }

    func refuse() {
        guard asking != nil else { return }
        quietUntil = now().addingTimeInterval(Self.quiet)
        finish(.denied, asking)
    }

    /// Something else came up on the TV: the iPhone can ask again later.
    func dismiss() { finish(.busy, asking) }

    /// The iPhone gave up: the question goes with it.
    func left(_ request: TVPlayAsk) { if asking?.key == request.key { dismiss() } }

    func forgetAll() {
        dismiss()
        allowed = []
        defaults.removeObject(forKey: Self.saved)
    }

    private func finish(_ answer: TVPlayAnswer, _ question: PhoneAsking?) {
        guard let question, question == asking else { return }
        asking = nil
        reply?.resume(returning: answer)
        reply = nil
    }
}

extension View {
    /// "Allow Sam's iPhone to play on this Apple TV?"
    func asksAboutPhones(_ phones: PhoneRequests) -> some View { modifier(PhoneQuestion(phones: phones)) }
}

private struct PhoneQuestion: ViewModifier {
    let phones: PhoneRequests

    func body(content: Content) -> some View {
        content.alert(Text("Allow \(phones.asking?.device ?? "") to play on this Apple TV?"),
                      isPresented: Binding(get: { phones.asking != nil }, set: { _ in }),
                      presenting: phones.asking) { _ in
            Button("Allow") { phones.allow() }
            Button("Don't Allow", role: .cancel) { phones.refuse() }
        } message: { asking in
            Text("It wants to play \(asking.title). Once allowed, it can start movies and shows here whenever Churn is open.")
        }
    }
}
