import AVFoundation
import PDRCore

protocol PreviewPlaybackControlling: AnyObject {
    func pause()
    func play()
    func seek(
        to time: CMTime,
        toleranceBefore: CMTime,
        toleranceAfter: CMTime,
        completionHandler: @escaping @Sendable (Bool) -> Void
    )
    func addPeriodicTimeObserver(
        forInterval interval: CMTime,
        queue: DispatchQueue?,
        using block: @escaping @Sendable (CMTime) -> Void
    ) -> Any
    func removeTimeObserver(_ observer: Any)
}

extension AVPlayer: PreviewPlaybackControlling {}

/// Plays one highlight clip: seek to its start, play, and pause at its end.
/// A newer `play` or `cancel` invalidates callbacks from earlier requests.
@MainActor
final class PreviewClipPlaybackController {
    private var playbackGeneration = 0
    private var stopObserver: Any?
    private weak var player: (any PreviewPlaybackControlling)?

    func cancel(player: (any PreviewPlaybackControlling)?) {
        playbackGeneration += 1
        clearStopObserver(player: player)
    }

    func play(
        segment: PlannedSegment,
        player: any PreviewPlaybackControlling,
        setCurrentSecond: (Double) -> Void
    ) {
        playbackGeneration += 1
        let generation = playbackGeneration
        clearStopObserver(player: player)
        self.player = player
        player.pause()

        let clipStart = Double(max(0, segment.startSecond))
        let clipEnd = max(clipStart, Double(max(segment.endSecond, segment.startSecond)) + 1)
        let startTime = CMTime(seconds: clipStart, preferredTimescale: 600)
        let endTime = CMTime(seconds: clipEnd, preferredTimescale: 600)
        setCurrentSecond(clipStart)

        player.seek(to: startTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Self.onMain {
                guard finished else { return }
                self?.seekDidFinish(generation: generation, endTime: endTime)
            }
        }
    }

    private func seekDidFinish(generation: Int, endTime: CMTime) {
        guard generation == playbackGeneration, let player else { return }

        stopObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.05, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Self.onMain {
                self?.timeDidAdvance(to: time, generation: generation, endTime: endTime)
            }
        }
        player.play()
    }

    private func timeDidAdvance(to time: CMTime, generation: Int, endTime: CMTime) {
        guard generation == playbackGeneration, time >= endTime, let player else { return }
        player.pause()
        player.seek(to: endTime, toleranceBefore: .zero, toleranceAfter: .zero) { _ in }
        clearStopObserver(player: player)
    }

    private func clearStopObserver(player: (any PreviewPlaybackControlling)?) {
        guard let stopObserver else { return }
        player?.removeTimeObserver(stopObserver)
        self.stopObserver = nil
    }

    /// AVPlayer does not document which queue seek completions arrive on; run inline when already
    /// on the main thread (keeps behavior synchronous) and hop otherwise.
    private nonisolated static func onMain(_ body: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(body)
        } else {
            Task { @MainActor in body() }
        }
    }
}
