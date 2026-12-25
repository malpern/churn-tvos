import AVFoundation

extension AVPlayer {
    /// The app's player. Debug builds stay silent under tests and with the demo
    /// Churn, whose sample videos beep out of the Mac running the simulator.
    @MainActor static func forApp() -> AVPlayer {
        let player = AVPlayer()
        #if DEBUG
        player.isMuted = Demo.isOn() || isSilent(ProcessInfo.processInfo.environment)
        #endif
        return player
    }

    nonisolated static func isSilent(_ environment: [String: String]) -> Bool {
        environment["CHURN_DEMO"] == "1" || environment["XCTestConfigurationFilePath"] != nil
    }
}
