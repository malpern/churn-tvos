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

    init(target: PlayTarget, quality: String = "max", askTvos: Bool = false) {
        self.target = target
        _quality = State(initialValue: quality)
        _askTvos = State(initialValue: askTvos)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 40) {
            VStack(alignment: .leading, spacing: 20) {
                if let player = probe.player {
                    PlayerView(player: player)
                        .frame(width: 1120, height: 630)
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
                        Task { await probe.start(client: model.client, target: target, quality: quality, clientParam: askTvos ? "tvos" : nil) }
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
        .task { await probe.start(client: model.client, target: target, quality: quality, clientParam: askTvos ? "tvos" : nil) }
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

@Observable
final class PlaybackProbe {
    var player: AVPlayer?
    var phase = "Loading…"
    var lines: [String] = []
    var report: String { lines.joined(separator: "\n") }

    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var tokens: [NSObjectProtocol] = []
    @ObservationIgnored private var record: [String: Any] = [:]
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var written = false
    @ObservationIgnored private var timeout: Task<Void, Never>?

    @MainActor
    func start(client: ChurnClient, target: PlayTarget, quality: String, clientParam: String?) async {
        stop()
        lines = []
        written = false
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
        record["method"] = item.playbackMethod
        record["directPlay"] = item.directPlay
        record["servedQuality"] = item.quality
        record["serverClient"] = item.client ?? ""
        record["subtitles"] = item.subtitles.count
        log("method=\(item.playbackMethod) directPlay=\(item.directPlay) quality=\(item.quality) client=\(item.client ?? "-")")
        log("subtitles: \(item.subtitles.map { $0.language ?? $0.title ?? "?" }.joined(separator: ", "))")
        log("streamUrl: \(redact(item.streamUrl))")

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
            if record["firstPlayingSeconds"] == nil {
                record["firstPlayingSeconds"] = elapsed()
                record["outcome"] = "playing"
                log("playing after \(elapsed()) s")
                write()
            }
        case .waitingToPlayAtSpecifiedRate:
            log("waiting: \(player.reasonForWaitingToPlay?.rawValue ?? "?")")
        default:
            break
        }
    }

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
