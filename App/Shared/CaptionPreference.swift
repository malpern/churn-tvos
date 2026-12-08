import ChurnAPI
import ChurnPlayback
import Foundation
import MediaAccessibility

/// The viewer's captions choice on this device, shared by the player and the
/// controls outside it. The system's "Closed Captions + SDH" setting decides
/// until the viewer chooses in Churn.
@MainActor
enum CaptionPreference {
    private static let store: CaptionStore = {
        CloudSettings.onChange { NotificationCenter.default.post(name: changed, object: nil) }
        return CaptionStore(defaults: .standard, cloud: CloudSettings.store)
    }()

    static var current: CaptionSettings {
        get { store.load(systemAlwaysOn: MACaptionAppearanceGetDisplayType(.user) == .alwaysOn) }
        set {
            store.save(newValue)
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    static let changed = Notification.Name("churn.captions.changed")

    static func best(_ tracks: [PlaybackSubtitle]) -> PlaybackSubtitle? {
        CaptionPick.best(tracks, wanted: current.language, preferredLanguages: Locale.preferredLanguages)
    }
}
