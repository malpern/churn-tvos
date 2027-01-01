import AVKit
import ChurnAPI
import ChurnPlayback
import MediaAccessibility
import UIKit

/// Captions for one title in the system player.
///
/// When the stream carries subtitle tracks (Churn's HLS streams do), the
/// player's own subtitle menu shows them and this only applies the viewer's
/// choice and remembers changes. When it doesn't (a file played as it is, or
/// a download), this draws the chosen WebVTT track over the video, and on
/// Apple TV adds a Subtitles menu to the player's controls.
///
/// A stream saved on the device (a .movpkg) still lists its subtitle tracks,
/// but usually without their text. The player asks Churn for one that's
/// chosen, and with no connection the movie doesn't play at all. So those are
/// never selected, and the captions saved beside it are drawn instead.
/// `SavedCaptions` decides; `followSaved` is the only place it's applied.
@MainActor
final class CaptionsDriver {
    private let player: AVPlayer
    private let item: AVPlayerItem
    private weak var controller: AVPlayerViewController?
    private let tracks: [PlaybackSubtitle]
    private let load: ((PlaybackSubtitle) async throws -> String)?
    /// A download's saved captions, used when nothing can be fetched.
    private let saved: CaptionTrack?
    private let preference: CaptionPreference.Access

    private var group: AVMediaSelectionGroup?
    /// Only for a stream saved on the device.
    private var inside: SavedCaptions<AVMediaSelectionOption>?
    /// The track this last selected in it; any other is the viewer's pick.
    private var applied: AVMediaSelectionOption?
    private var shown: PlaybackSubtitle?
    private var track: CaptionTrack?
    private var cache: [Int: CaptionTrack] = [:]
    private var view: CaptionView?
    private var timeObserver: Any?
    private var tokens: [any NSObjectProtocol] = []
    private var stopped = false
    private var changes: (any NSObjectProtocol)?
    private var videoBoundsObservation: NSKeyValueObservation?

    init(player: AVPlayer, item: AVPlayerItem, controller: AVPlayerViewController,
         tracks: [PlaybackSubtitle], saved: String? = nil, preference: CaptionPreference.Access = .init(),
         load: ((PlaybackSubtitle) async throws -> String)? = nil) {
        self.player = player
        self.item = item
        self.controller = controller
        self.tracks = tracks
        self.saved = saved.map(CaptionTrack.init(webVTT:))
        self.preference = preference
        self.load = load
    }

    /// Whether this is a stream saved on the device.
    static func isPackage(_ item: AVPlayerItem) -> Bool {
        (item.asset as? AVURLAsset)?.url.pathExtension == "movpkg"
    }

    /// Call before `place`, which gives the item to a player.
    static func leaveOutUnsaved(_ item: AVPlayerItem) async {
        guard isPackage(item), let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) else { return }
        item.select(nil, in: group)
    }

    /// Gives a player its item so that iOS chooses no caption track of a saved
    /// stream. It chooses by itself before `start`, even over `select(nil)`:
    /// one of the system's captions language, or one of only the foreign lines.
    /// Turning off the automatic choice isn't enough, as the player's screen
    /// then looks for the foreign lines itself. So the choice stays on, for a
    /// language no track has: "zxx", no language at all. Anything else gets
    /// the system's own choice back, but only once the saved stream is gone.
    static func place(_ item: AVPlayerItem, in player: AVPlayer) {
        let package = isPackage(item)
        if package {
            player.setMediaSelectionCriteria(
                AVPlayerMediaSelectionCriteria(preferredLanguages: ["zxx"], preferredMediaCharacteristics: nil),
                forMediaCharacteristic: .legible)
        }
        player.replaceCurrentItem(with: item)
        if !package { player.setMediaSelectionCriteria(nil, forMediaCharacteristic: .legible) }
    }

    private static func isForced(_ option: AVMediaSelectionOption) -> Bool {
        option.hasMediaCharacteristic(.containsOnlyForcedSubtitles)
    }

    /// Whether a saved stream's captions are drawn when on. Known once started.
    var drawsSaved: Bool { inside?.draws ?? (Self.isPackage(item) && saved != nil) }

    private static func language(_ option: AVMediaSelectionOption) -> String? {
        option.extendedLanguageTag ?? option.locale?.identifier
    }

    private static func described(_ option: AVMediaSelectionOption) -> SavedCaptions<AVMediaSelectionOption>.Option {
        .init(option, language: language(option), title: option.displayName, forced: isForced(option))
    }

    func start() async {
        let group = try? await item.asset.loadMediaSelectionGroup(for: .legible)
        let cache = Self.isPackage(item) ? (item.asset as? AVURLAsset)?.assetCache : nil
        let usable = group.flatMap { cache?.mediaSelectionOptions(in: $0) } ?? []
        // The sound's language only chooses between tracks of the foreign lines.
        let sound = usable.filter(Self.isForced).count > 1
            ? try? await item.asset.loadMediaSelectionGroup(for: .audible) : nil
        guard !stopped else { return }
        if let group, Self.isPackage(item) {
            self.group = group
            let heard = sound.flatMap { item.currentMediaSelection.selectedMediaOption(in: $0) ?? $0.defaultOption }
            let inside = SavedCaptions(saved: usable.map(Self.described), textBeside: saved != nil,
                                       soundLanguage: heard.flatMap(Self.language))
            self.inside = inside
            followSaved()
            tokens.append(NotificationCenter.default.addObserver(
                forName: AVPlayerItem.mediaSelectionDidChangeNotification, object: item, queue: .main) { [weak self] _ in
                // Right after the announcement, and no later. Within it iOS can miss
                // the correction, and once it's fetching a track it can't reach, the
                // item ignores every later choice. Still missed about 1 time in 2,000.
                DispatchQueue.main.async { self?.pickedInSaved() }
            })
            changes = preference.center.addObserver(forName: CaptionPreference.changed, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.followSaved()
                    _ = Task { await self?.applyDrawn() }
                }
            }
            guard inside.draws else { return }
        } else if let group, !group.options.filter({ !Self.isForced($0) }).isEmpty {
            self.group = group
            applyInStream()
            tokens.append(NotificationCenter.default.addObserver(
                forName: AVPlayerItem.mediaSelectionDidChangeNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.rememberInStreamChoice() }
            })
            return
        }
        guard !tracks.isEmpty || saved != nil, let overlay = controller?.contentOverlayView else { return }
        let view = CaptionView()
        overlay.addSubview(view)
        view.pin(to: overlay)
        self.view = view
        #if os(iOS)
        // Keep the captions on the picture, not on the bars around it.
        videoBoundsObservation = controller?.observe(\.videoBounds, options: [.initial, .new]) { [weak view] controller, _ in
            MainActor.assumeIsolated { view?.videoRect = controller.videoBounds }
        }
        #endif
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.show(at: time.seconds) }
        }
        if changes == nil {
            changes = preference.center.addObserver(forName: CaptionPreference.changed, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { _ = Task { await self?.applyDrawn() } }
            }
        }
        await applyDrawn()
    }

    func stop() {
        stopped = true
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens = []
        changes.map(preference.center.removeObserver)
        changes = nil
        videoBoundsObservation = nil
        view?.removeFromSuperview()
    }

    // MARK: In the stream

    private func applyInStream() {
        guard let group else { return }
        let options = group.options.filter { !Self.isForced($0) }
        let settings = preference.get()
        let chosen = settings.on
            ? CaptionPick.best(options, wanted: settings.language, preferredLanguages: Locale.preferredLanguages,
                               language: Self.language, title: { $0.displayName })
            : nil
        item.select(chosen, in: group)
    }

    /// The viewer picked in the player's own menu: next time starts that way.
    private func rememberInStreamChoice() {
        guard let group else { return }
        let option = item.currentMediaSelection.selectedMediaOption(in: group).flatMap { Self.isForced($0) ? nil : $0 }
        var next = preference.get()
        next.on = option != nil
        if let tag = option.flatMap(Self.language) { next.language = tag }
        if next != preference.get() { preference.set(next) }
    }

    // MARK: In a stream saved on the device

    /// Selects what `SavedCaptions` says, keeping the viewer's pick if it fits.
    private func followSaved() {
        guard let group, let inside else { return }
        let selected = item.currentMediaSelection.selectedMediaOption(in: group)
        applied = inside.track(preference.get(), selected: selected, preferredLanguages: Locale.preferredLanguages)
        if selected != applied { item.select(applied, in: group) }
    }

    /// The player announces every change, this one's own too, and each twice.
    /// Off while captions are drawn is no change: the menu says so already, and
    /// iOS lets an app neither correct nor hide it. `PausedCaptionsButton` is
    /// the way to turn those off.
    private func pickedInSaved() {
        guard !stopped, let group, let inside else { return }
        let selected = item.currentMediaSelection.selectedMediaOption(in: group)
        guard selected != applied else { return }
        let next = inside.settings(after: selected.map(Self.described), from: preference.get())
        if next != preference.get() { preference.set(next) }
        followSaved()
    }

    // MARK: Drawn over the video

    private func applyDrawn() async {
        let settings = preference.get()
        updateMenu()
        guard settings.on else {
            shown = nil
            track = nil
            view?.text = nil
            return
        }
        guard let pick = CaptionPreference.best(tracks, language: settings.language), let load else {
            // A download: its saved track is the only one. Shown at once: a
            // paused movie has no next moment to show it at.
            track = saved
            show(at: player.currentTime().seconds)
            return
        }
        shown = pick
        if let cached = cache[pick.index] {
            track = cached
            return
        }
        do {
            let fetched = CaptionTrack(webVTT: try await load(pick))
            cache[pick.index] = fetched
            if shown == pick { track = fetched }
        } catch {
            track = saved
        }
    }

    private func show(at seconds: Double) {
        guard seconds.isFinite else { return }
        view?.text = track?.text(at: seconds)
    }

    /// Apple TV: Off and each track, in the player's own controls. iPhone has
    /// no such place; its controls are on the title page and, for a saved
    /// stream, over the paused movie.
    private func updateMenu() {
        #if os(tvOS)
        guard let controller, !tracks.isEmpty || saved != nil else { return }
        let settings = CaptionPreference.current
        var children: [UIMenuElement] = [
            UIAction(title: String(localized: "Off"), state: settings.on ? .off : .on) { _ in
                var next = CaptionPreference.current
                next.on = false
                CaptionPreference.current = next
            },
        ]
        if tracks.isEmpty {
            children.append(UIAction(title: String(localized: "On"), state: settings.on ? .on : .off) { _ in
                var next = CaptionPreference.current
                next.on = true
                CaptionPreference.current = next
            })
        } else {
            let current = settings.on ? CaptionPreference.best(tracks) : nil
            for track in tracks {
                children.append(UIAction(title: Self.label(track), state: track == current ? .on : .off) { _ in
                    CaptionPreference.current = CaptionSettings(on: true, language: track.language)
                })
            }
        }
        let menu = UIMenu(title: String(localized: "Subtitles"), image: UIImage(systemName: "captions.bubble"),
                          options: .singleSelection, children: children)
        controller.transportBarCustomMenuItems = [menu]
        #endif
    }

    static func label(_ track: PlaybackSubtitle) -> String {
        if let title = track.title, !title.isEmpty { return title }
        if let language = track.language, let code = CaptionPick.code(language),
           let name = Locale.current.localizedString(forLanguageCode: code) {
            return name
        }
        return String(localized: "Track \(track.index)")
    }
}

/// White text on a dark band, low in the picture, sized for the screen.
final class CaptionView: UIView {
    private let label = UILabel()
    private let band = UIView()
    /// The picture's rectangle in this view; empty means all of it.
    var videoRect: CGRect = .zero { didSet { if videoRect != oldValue { setNeedsLayout() } } }

    var text: String? {
        get { label.text }
        set {
            guard newValue != label.text else { return }
            label.text = newValue
            band.isHidden = newValue == nil
            setNeedsLayout()
        }
    }

    #if os(tvOS)
    private let padding = UIEdgeInsets(top: 8, left: 20, bottom: 8, right: 20)
    #else
    private let padding = UIEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
    #endif

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        translatesAutoresizingMaskIntoConstraints = false
        band.backgroundColor = UIColor.black.withAlphaComponent(0.7)
        band.layer.cornerRadius = 6
        band.layer.cornerCurve = .continuous
        band.isHidden = true
        label.numberOfLines = 0
        label.textAlignment = .center
        label.textColor = .white
        #if os(tvOS)
        label.font = .systemFont(ofSize: 46, weight: .semibold)
        #else
        label.font = UIFontMetrics(forTextStyle: .title3).scaledFont(for: .systemFont(ofSize: 20, weight: .semibold))
        label.adjustsFontForContentSizeCategory = true
        #endif
        addSubview(band)
        band.addSubview(label)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: CaptionView, _) in
            view.setNeedsLayout()
        }
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    func pin(to overlay: UIView) {
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: overlay.leadingAnchor),
            trailingAnchor.constraint(equalTo: overlay.trailingAnchor),
            topAnchor.constraint(equalTo: overlay.topAnchor),
            bottomAnchor.constraint(equalTo: overlay.bottomAnchor),
        ])
    }

    /// Centred on the picture, at most 85% of its width, its bottom a tenth
    /// of the way up the picture.
    override func layoutSubviews() {
        super.layoutSubviews()
        let picture = videoRect.isEmpty ? bounds : videoRect
        let maxText = picture.width * 0.85 - padding.left - padding.right
        guard maxText > 0 else { return }
        let size = label.sizeThatFits(CGSize(width: maxText, height: .greatestFiniteMagnitude))
        let text = CGSize(width: min(ceil(size.width), maxText), height: ceil(size.height))
        let bandSize = CGSize(width: text.width + padding.left + padding.right,
                              height: text.height + padding.top + padding.bottom)
        let bottom = picture.maxY - picture.height * 0.1
        band.frame = CGRect(x: picture.midX - bandSize.width / 2, y: max(picture.minY, bottom - bandSize.height),
                            width: bandSize.width, height: bandSize.height)
        label.frame = CGRect(x: padding.left, y: padding.top, width: text.width, height: text.height)
    }
}
