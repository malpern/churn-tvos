import AVKit
import SwiftUI

/// Plays one item through Churn's proxy and records what happened, so the
/// spike's question ("does AVPlayer play what Churn serves?") has an answer
/// per title, quality and path.
struct PlayerScreen: View {
    @Environment(AppModel.self) private var model
    let target: PlayTarget
    @State private var probe = PlaybackProbe()
    @State private var quality: String
    @State private var askTvos: Bool
    private let scenario: Scenario

    init(target: PlayTarget, quality: String = "max", askTvos: Bool = false, scenario: Scenario = Scenario()) {
        self.target = target
        self.scenario = scenario
        _quality = State(initialValue: quality)
        _askTvos = State(initialValue: askTvos)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 40) {
            VStack(alignment: .leading, spacing: 20) {
                if let player = probe.player {
                    PlayerView(player: player)
                        .frame(width: 1120, height: 630)
                        .overlay(alignment: .bottomTrailing) {
                            if let label = probe.skipLabel {
                                Button(label) { probe.skipCurrentSegment() }.padding(40)
                            }
                        }
                } else {
                    Rectangle().fill(.black).frame(width: 1120, height: 630)
                        .overlay(Text(probe.phase).foregroundStyle(.secondary))
                }
                HStack {
                    ForEach(["max", "high", "medium", "low"], id: \.self) { option in
                        Button(option == quality ? "• \(option)" : option) { quality = option }
                    }
                    Button(askTvos ? "client=tvos ✓" : "client=tvos") { askTvos.toggle() }
                    Button("Play") {
                        Task { await probe.start(client: model.client, target: target, quality: quality, clientParam: askTvos ? "tvos" : nil, scenario: scenario) }
                    }
                }
            }
            ScrollView {
                Text(probe.report)
                    .font(.system(size: 22, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .focusable()
        }
        .padding(40)
        .navigationTitle(target.title)
        .task { await probe.start(client: model.client, target: target, quality: quality, clientParam: askTvos ? "tvos" : nil, scenario: scenario) }
        .onDisappear { probe.stop() }
    }
}

struct PlayerView: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
    }
}

/// What to do once playback starts, from launch arguments, so each check runs
/// from `simctl launch` with no remote:
///   -autoresume YES     seek to the saved position first
///   -autoseek 600       jump to 600 s after 3 s of playing
///   -autoskip YES       skip the intro and the credits when they come
///   -autoreport YES     send start, progress (every 10 s) and stop to churn
///   -autostopafter 120  stop after 120 s of watching and write a summary
struct Scenario {
    var resume = false
    var seekTo: Double?
    var skip = false
    var report = false
    var stopAfter: Double?

    var isActive: Bool { resume || seekTo != nil || skip || report || stopAfter != nil }

    static func fromLaunchArguments() -> Scenario {
        let d = UserDefaults.standard
        func number(_ key: String) -> Double? { d.string(forKey: key).flatMap(Double.init) }
        return Scenario(resume: d.bool(forKey: "autoresume"), seekTo: number("autoseek"),
                        skip: d.bool(forKey: "autoskip"), report: d.bool(forKey: "autoreport"),
                        stopAfter: number("autostopafter"))
    }
}

@Observable
final class PlaybackProbe {
    var player: AVPlayer?
    var phase = "Loading…"
    var lines: [String] = []
    var report: String { lines.joined(separator: "\n") }
    /// "Skip intro" or "Skip credits" while one is showing.
    var skipLabel: String?

    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var tokens: [NSObjectProtocol] = []
    @ObservationIgnored private var record: [String: Any] = [:]
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var written = false
    @ObservationIgnored private var timeout: Task<Void, Never>?

    // Scenario state.
    @ObservationIgnored private var scenario = Scenario()
    @ObservationIgnored private var client: ChurnClient?
    @ObservationIgnored private var item: PlaybackItem?
    @ObservationIgnored private var events: [String] = []
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var resumed = false
    @ObservationIgnored private var scenarioStarted = false
    @ObservationIgnored private var finished = false
    @ObservationIgnored private var skipped: Set<String> = []
    /// A seek in flight: its label and when it was asked for. Waiting during a
    /// seek is the seek's cost, not a stall.
    @ObservationIgnored private var pendingSeek: (label: String, askedAt: Date)?
    @ObservationIgnored private var stallStartedAt: Date?
    @ObservationIgnored private var stalls: [Double] = []
    @ObservationIgnored private var playingSince: Date?
    @ObservationIgnored private var watched: Double = 0
    @ObservationIgnored private var reportStatuses: [String: Int] = [:]

    @MainActor
    func start(client: ChurnClient, target: PlayTarget, quality: String, clientParam: String?, scenario: Scenario = Scenario()) async {
        stop()
        lines = []
        written = false
        self.scenario = scenario
        self.client = client
        events = []; resumed = false; scenarioStarted = false; finished = false; skipped = []
        pendingSeek = nil; stallStartedAt = nil; stalls = []; playingSince = nil; watched = 0; reportStatuses = [:]
        startedAt = Date()
        record = ["itemId": target.id, "title": target.title, "quality": quality, "clientParam": clientParam ?? "", "at": ISO8601DateFormatter().string(from: startedAt)]
        log("item \(target.id) quality=\(quality) client=\(clientParam ?? "-")")

        let response: PlaybackItemResponse
        do {
            response = try await client.playback(itemId: target.id, quality: quality, client: clientParam)
        } catch {
            fail("playback info failed: \(error.localizedDescription)")
            return
        }
        guard let item = response.item else {
            fail("playback state=\(response.state) \(response.detail ?? "")")
            return
        }
        self.item = item
        record["method"] = item.playbackMethod
        record["directPlay"] = item.directPlay
        record["servedQuality"] = item.quality
        record["serverClient"] = item.client ?? ""
        record["subtitles"] = item.subtitles.count
        log("method=\(item.playbackMethod) directPlay=\(item.directPlay) quality=\(item.quality) client=\(item.client ?? "-")")
        log("subtitles: \(item.subtitles.map { $0.language ?? $0.title ?? "?" }.joined(separator: ", "))")
        log("streamUrl: \(redact(item.streamUrl))")
        if let segments = item.segments {
            log("segments: intro \(describe(segments.intro)) recap \(describe(segments.recap)) credits \(describe(segments.outro))")
        }
        if let ticks = item.positionTicks, ticks > 0 { log("saved position \(seconds(ticks)) s") }

        let url = client.url(item.streamUrl)
        await probeHTTP(url)

        let asset = AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: client.cookies])
        let playerItem = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: playerItem)
        self.player = player
        phase = "Starting…"
        watch(player: player, item: playerItem)
        player.play()

        timeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(45))
            guard let self, !Task.isCancelled, !self.written else { return }
            self.record["outcome"] = "timeout"
            self.log("no first frame within 45 s")
            self.write()
        }
    }

    func stop() {
        timeout?.cancel()
        tasks.forEach { $0.cancel() }
        tasks = []
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        skipLabel = nil
        player?.pause()
        observations.forEach { $0.invalidate() }
        observations = []
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens = []
        player = nil
    }

    /// One small ranged GET, to see the status and content type AVPlayer will get.
    @MainActor
    private func probeHTTP(_ url: URL) async {
        var request = URLRequest(url: url)
        request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = response as? HTTPURLResponse
            let type = http?.value(forHTTPHeaderField: "Content-Type") ?? "?"
            record["httpStatus"] = http?.statusCode ?? 0
            record["contentType"] = type
            log("GET → \(http?.statusCode ?? 0) \(type) \(data.count) bytes")
            if type.contains("mpegurl") {
                let text = String(decoding: data.prefix(600), as: UTF8.self)
                log("playlist head:\n" + redact(text))
            }
        } catch {
            log("GET failed: \(error.localizedDescription)")
        }
    }

    @MainActor
    private func watch(player: AVPlayer, item: AVPlayerItem) {
        observations.append(item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in self?.itemStatusChanged(item) }
        })
        observations.append(player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            Task { @MainActor in self?.timeControlChanged(player) }
        })
        let center = NotificationCenter.default
        tokens.append(center.addObserver(forName: AVPlayerItem.newErrorLogEntryNotification, object: item, queue: .main) { [weak self] _ in
            guard let event = item.errorLog()?.events.last else { return }
            self?.log("errorLog: \(event.errorStatusCode) \(event.errorDomain) \(event.errorComment ?? "")")
        })
        tokens.append(center.addObserver(forName: AVPlayerItem.newAccessLogEntryNotification, object: item, queue: .main) { [weak self] _ in
            guard let event = item.accessLog()?.events.last else { return }
            self?.record["indicatedBitrate"] = event.indicatedBitrate
            self?.log("accessLog: indicated=\(Int(event.indicatedBitrate)) observed=\(Int(event.observedBitrate)) stalls=\(event.numberOfStalls)")
        })
        tokens.append(center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] note in
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            self?.log("failed to play to end: \(error.map(String.init(describing:)) ?? "?")")
        })
    }

    @MainActor
    private func itemStatusChanged(_ item: AVPlayerItem) {
        switch item.status {
        case .readyToPlay:
            record["readySeconds"] = elapsed()
            let tracks = item.tracks.compactMap { $0.assetTrack?.mediaType.rawValue }
            log("readyToPlay after \(elapsed()) s; tracks: \(tracks.joined(separator: ","))")
            logMediaOptions(item)
            if scenario.resume, !resumed, let ticks = self.item?.positionTicks, ticks > 0 {
                resumed = true
                seek(to: Double(ticks) / 10_000_000, label: "resume")
            }
        case .failed:
            let error = item.error as NSError?
            record["error"] = "\(error?.domain ?? "") \(error?.code ?? 0) \(error?.localizedDescription ?? "")"
            if let underlying = error?.userInfo[NSUnderlyingErrorKey] as? NSError {
                record["underlying"] = "\(underlying.domain) \(underlying.code)"
            }
            fail("item failed: \(record["error"] ?? "") underlying=\(record["underlying"] ?? "-")")
        default:
            break
        }
    }

    @MainActor
    private func timeControlChanged(_ player: AVPlayer) {
        switch player.timeControlStatus {
        case .playing:
            phase = "Playing"
            if playingSince == nil { playingSince = Date() }
            if let pending = pendingSeek {
                pendingSeek = nil
                note("\(pending.label): playing again \(String(format: "%.1f", Date().timeIntervalSince(pending.askedAt))) s after asking, at \(String(format: "%.1f", player.currentTime().seconds)) s")
            } else if let since = stallStartedAt {
                let length = Date().timeIntervalSince(since)
                stalls.append(length)
                note("stall of \(String(format: "%.1f", length)) s ended at \(String(format: "%.1f", player.currentTime().seconds)) s")
            }
            stallStartedAt = nil
            if record["firstPlayingSeconds"] == nil {
                record["firstPlayingSeconds"] = elapsed()
                record["outcome"] = "playing"
                log("playing after \(elapsed()) s")
                write()
            }
            if scenario.isActive, !scenarioStarted {
                scenarioStarted = true
                startScenario(player)
            }
        case .waitingToPlayAtSpecifiedRate:
            log("waiting: \(player.reasonForWaitingToPlay?.rawValue ?? "?")")
            if let since = playingSince { watched += Date().timeIntervalSince(since); playingSince = nil }
            if record["firstPlayingSeconds"] != nil, pendingSeek == nil, stallStartedAt == nil {
                stallStartedAt = Date()
            }
        case .paused:
            if let since = playingSince { watched += Date().timeIntervalSince(since); playingSince = nil }
        default:
            break
        }
    }

    @MainActor
    private func startScenario(_ player: AVPlayer) {
        guard let item else { return }
        if scenario.report { sendReport("start") }
        if scenario.report {
            tasks.append(Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(10))
                    guard let self, !Task.isCancelled, !self.finished else { return }
                    self.sendReport("progress")
                }
            })
        }
        if let target = scenario.seekTo {
            tasks.append(Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard let self, !Task.isCancelled else { return }
                self.seek(to: target, label: "seek to \(Int(target)) s")
            })
        }
        if let limit = scenario.stopAfter {
            tasks.append(Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(limit))
                guard let self, !Task.isCancelled else { return }
                self.finish(reason: "stopped after \(Int(limit)) s")
            })
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds, segments: item.segments) }
        }
        tokens.append(NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(reason: "reached the end") }
        })
    }

    /// Show the skip button inside a segment; with -autoskip, press it.
    @MainActor
    private func tick(_ t: Double, segments: Segments?) {
        guard let segments else { return }
        let current: (name: String, range: SegmentRange)? =
            [("intro", segments.intro), ("recap", segments.recap), ("credits", segments.outro)]
                .compactMap { name, range in range.map { (name, $0) } }
                .first { $0.range.contains(t) }
        skipLabel = current.map { "Skip \($0.name)" }
        if scenario.skip, let current, !skipped.contains(current.name), pendingSeek == nil {
            note("in \(current.name) at \(String(format: "%.1f", t)) s; skipping")
            skipCurrentSegment()
        }
    }

    @MainActor
    func skipCurrentSegment() {
        guard let player, let segments = item?.segments else { return }
        let t = player.currentTime().seconds
        let ranges = [("intro", segments.intro), ("recap", segments.recap), ("credits", segments.outro)]
        guard let (name, range) = ranges.compactMap({ n, r in r.map { (n, $0) } }).first(where: { $0.1.contains(t) }) else { return }
        skipped.insert(name)
        skipLabel = nil
        seek(to: range.endSec, label: "skip \(name)")
    }

    @MainActor
    private func seek(to seconds: Double, label: String) {
        guard let player else { return }
        pendingSeek = (label, Date())
        stallStartedAt = nil
        let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] done in
            Task { @MainActor in
                guard let self, let player = self.player else { return }
                self.note("\(label): seek \(done ? "done" : "interrupted") landing at \(String(format: "%.1f", player.currentTime().seconds)) s (asked \(String(format: "%.1f", seconds)) s)")
            }
        }
    }

    @MainActor
    private func sendReport(_ kind: String) {
        guard let client, let item, let player else { return }
        let body = PlaybackReport(
            positionTicks: max(0, Int(player.currentTime().seconds * 10_000_000)),
            playSessionId: item.playSessionId, mediaSourceId: item.mediaSourceId,
            isPaused: player.rate == 0, playbackMethod: item.playbackMethod)
        tasks.append(Task { @MainActor [weak self] in
            let status = await client.report(itemId: item.id, kind: kind, body)
            guard let self else { return }
            self.reportStatuses["\(kind) \(status)", default: 0] += 1
            if kind != "progress" || status != 204 { self.note("report \(kind) at \(body.positionTicks / 10_000_000) s -> \(status)") }
        })
    }

    /// End a scenario: stop reporting, write one summary record.
    @MainActor
    private func finish(reason: String) {
        guard !finished, let player else { return }
        finished = true
        if let since = playingSince { watched += Date().timeIntervalSince(since); playingSince = nil }
        note(reason)
        let position = player.currentTime().seconds
        if scenario.report { sendReport("stop") }
        player.pause()
        let summary: [String: Any] = [
            "kind": "scenario", "itemId": item?.id ?? "", "method": item?.playbackMethod ?? "",
            "quality": record["quality"] ?? "", "clientParam": record["clientParam"] ?? "",
            "watchedSeconds": Int(watched), "endPosition": Int(position),
            "stalls": stalls.count, "stallSeconds": String(format: "%.1f", stalls.reduce(0, +)),
            "events": events, "at": ISO8601DateFormatter().string(from: Date()),
        ]
        // Give the stop report a moment, then record its status too.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self else { return }
            var summary = summary
            summary["reports"] = self.reportStatuses
            self.append(summary)
        }
    }

    @MainActor
    private func note(_ line: String) {
        events.append("[\(elapsed())] \(line)")
        log(line)
    }

    private func describe(_ range: SegmentRange?) -> String {
        range.map { String(format: "%.0f-%.0f s", $0.startSec, $0.endSec) } ?? "-"
    }

    private func seconds(_ ticks: Int) -> String { String(format: "%.1f", Double(ticks) / 10_000_000) }

    @MainActor
    private func logMediaOptions(_ item: AVPlayerItem) {
        Task { @MainActor in
            for characteristic in [AVMediaCharacteristic.audible, .legible] {
                guard let group = try? await item.asset.loadMediaSelectionGroup(for: characteristic) else { continue }
                let names = group.options.map { $0.displayName }
                record[characteristic == .audible ? "audioOptions" : "subtitleOptions"] = names.count
                log("\(characteristic.rawValue): \(names.joined(separator: ", "))")
            }
        }
    }

    @MainActor
    private func fail(_ message: String) {
        phase = message
        record["outcome"] = "failed"
        log(message)
        write()
    }

    @MainActor
    private func log(_ line: String) {
        lines.append("[\(elapsed())] \(line)")
        print("SPIKE \(line)")
    }

    private func elapsed() -> String { String(format: "%.1f", Date().timeIntervalSince(startedAt)) }

    /// Never keep a token in logs, even though Churn's URLs shouldn't carry one.
    private func redact(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?i)(api_?key|token)=[^&\s]+"#, with: "$1=REDACTED", options: .regularExpression)
    }

    /// Append the record to Documents/results.jsonl in the app's container.
    private func write() {
        written = true
        append(record)
    }

    private func append(_ record: [String: Any]) {
        guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
              let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) else { return }
        let file = dir.appendingPathComponent("results.jsonl")
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(data + Data("\n".utf8))
            try? handle.close()
        } else {
            try? (data + Data("\n".utf8)).write(to: file)
        }
    }
}
