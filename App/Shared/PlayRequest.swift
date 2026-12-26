/// A movie or episode to play, on iPhone, iPad and Mac. Codable, so a Mac
/// player window can be restored with it.
struct PlayRequest: Identifiable, Hashable, Codable {
    let itemId: String
    let title: String
    /// Nil resumes where Churn says playback stopped; 0 starts from the beginning.
    var startSeconds: Double?
    /// Play, rather than Play from Beginning: a title already in Picture in
    /// Picture comes back where it is, even with `startSeconds` at 0.
    var bringsBack: Bool?
    /// A commentary to hear instead of the film's own sound, this once.
    var audio: Int?
    var id: String { itemId }
}
