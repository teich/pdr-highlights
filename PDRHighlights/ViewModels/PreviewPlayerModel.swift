import AVFoundation
import Observation
import PDRCore

/// Owns the detail pane's AVPlayer plus the playhead/play-state the timeline draws.
@Observable
@MainActor
final class PreviewPlayerModel {
    private(set) var player: AVPlayer?
    private(set) var currentSecond: Double?
    private(set) var isPlaying = false

    @ObservationIgnored private var loadedFileID: FileItem.ID?
    @ObservationIgnored private var timeObserver: (player: AVPlayer, token: Any)?
    @ObservationIgnored private var timeControlObservation: NSKeyValueObservation?
    @ObservationIgnored private let clipController = PreviewClipPlaybackController()

    /// Shows `file` in the player, keeping the current player when it is already loaded.
    func show(_ file: FileItem?) {
        guard let file else {
            teardown()
            return
        }
        guard loadedFileID != file.id else { return }

        teardown()
        loadedFileID = file.id
        let player = AVPlayer(url: file.url)
        self.player = player
        installObservers(on: player)
    }

    func play(segment: PlannedSegment) {
        guard let player else { return }
        clipController.play(segment: segment, player: player) { [weak self] clipStart in
            self?.currentSecond = clipStart
        }
    }

    func teardown() {
        clipController.cancel(player: player)
        if let timeObserver {
            timeObserver.player.removeTimeObserver(timeObserver.token)
        }
        timeObserver = nil
        timeControlObservation = nil
        player?.pause()
        player = nil
        loadedFileID = nil
        currentSecond = nil
        isPlaying = false
    }

    private func installObservers(on player: AVPlayer) {
        currentSecond = Self.seconds(player.currentTime())
        isPlaying = player.timeControlStatus != .paused

        let token = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.05, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, let player = self.player else { return }
                if let second = Self.seconds(time) {
                    self.currentSecond = second
                }
                self.isPlaying = player.timeControlStatus != .paused
            }
        }
        timeObserver = (player, token)

        // KVO can fire on any thread; read the value there and hop to the main actor with plain values.
        timeControlObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            let playing = player.timeControlStatus != .paused
            let second = Self.seconds(player.currentTime())
            Task { @MainActor in
                self?.isPlaying = playing
                self?.currentSecond = second
            }
        }
    }

    private nonisolated static func seconds(_ time: CMTime) -> Double? {
        time.seconds.isFinite ? max(0, time.seconds) : nil
    }
}
