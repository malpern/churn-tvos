import AppIntents
import ChurnAPI

/// "Play South Park in Churn". Siri hands over what was said as text; the app
/// opens and plays the closest library title (`AppModel.playSpoken`).
struct PlayInChurnIntent: PlayVideoIntent {
    static let title: LocalizedStringResource = "Play in Churn"
    static let supportedCategories: [VideoCategory] = [.movies, .tv]

    @Parameter(title: "Title")
    var term: String

    @Dependency private var model: AppModel

    @MainActor
    func perform() async throws -> some IntentResult {
        model.playSpoken(term)
        return .result()
    }
}
