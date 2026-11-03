import AVFoundation
import Foundation
import PDRCore
import Testing
@testable import PDRHighlights

@MainActor
@Suite("Preview Clip Playback Controller")
struct PreviewClipPlaybackControllerTests {
    @Test("Starts playback from segment start and arms stop observer only after seek completes")
    func startsFromSegmentStartAndArmsObserverAfterSeek() {
        let controller = PreviewClipPlaybackController()
        let player = FakePreviewPlayer()
        let segment = makeSegment(startSecond: 12, endSecond: 15)

        var currentSecond: Double?
        controller.play(segment: segment, player: player) { currentSecond = $0 }

        #expect(currentSecond == 12)
        #expect(player.operations == [.pause, .seek(12)])
        #expect(player.activeObserverCount == 0)

        player.completeNextSeek()

        #expect(player.operations == [.pause, .seek(12), .addObserver, .play])
        #expect(player.activeObserverCount == 1)

        player.emitTime(seconds: 16)

        #expect(player.pauseCount == 2)
        #expect(player.operations == [.pause, .seek(12), .addObserver, .play, .pause, .seek(16), .removeObserver])
        #expect(player.activeObserverCount == 0)
    }

    @Test("Ignores stale seek completion when user quickly clicks a different highlight")
    func ignoresStaleSeekCompletionAfterRapidReclick() {
        let controller = PreviewClipPlaybackController()
        let player = FakePreviewPlayer()

        controller.play(segment: makeSegment(startSecond: 40, endSecond: 45), player: player) { _ in }
        controller.play(segment: makeSegment(startSecond: 5, endSecond: 8), player: player) { _ in }

        #expect(player.operations == [.pause, .seek(40), .pause, .seek(5)])
        #expect(player.activeObserverCount == 0)

        player.completeSeek(at: 0) // stale completion for first click

        #expect(player.operations == [.pause, .seek(40), .pause, .seek(5)])
        #expect(player.playCount == 0)
        #expect(player.activeObserverCount == 0)

        player.completeSeek(at: 0) // active completion for second click

        #expect(player.operations == [.pause, .seek(40), .pause, .seek(5), .addObserver, .play])
        #expect(player.playCount == 1)
        #expect(player.activeObserverCount == 1)
    }

    @Test("Canceling pending playback prevents stale seek completion from starting playback")
    func cancelPreventsStaleSeekCompletionFromPlaying() {
        let controller = PreviewClipPlaybackController()
        let player = FakePreviewPlayer()

        controller.play(segment: makeSegment(startSecond: 22, endSecond: 23), player: player) { _ in }
        controller.cancel(player: player)
        player.completeNextSeek()

        #expect(player.operations == [.pause, .seek(22)])
        #expect(player.playCount == 0)
        #expect(player.activeObserverCount == 0)
    }

    private func makeSegment(startSecond: Int, endSecond: Int) -> PlannedSegment {
        PlannedSegment(
            startSecond: startSecond,
            endSecond: endSecond,
            durationSeconds: max(1, endSecond - startSecond + 1),
            totalScore: 0,
            averageScore: 0,
            peakScore: 0
        )
    }
}

@MainActor
private final class FakePreviewPlayer: PreviewPlaybackControlling {
    enum Operation: Equatable {
        case pause
        case play
        case seek(Double)
        case addObserver
        case removeObserver
    }

    private struct ObserverToken {
        let id: Int
    }

    private var nextObserverID = 1
    private var seekCompletions: [@Sendable (Bool) -> Void] = []
    private var observersByID: [Int: @Sendable (CMTime) -> Void] = [:]

    private(set) var operations: [Operation] = []
    private(set) var pauseCount = 0
    private(set) var playCount = 0

    var activeObserverCount: Int {
        observersByID.count
    }

    func pause() {
        pauseCount += 1
        operations.append(.pause)
    }

    func play() {
        playCount += 1
        operations.append(.play)
    }

    func seek(
        to time: CMTime,
        toleranceBefore: CMTime,
        toleranceAfter: CMTime,
        completionHandler: @escaping @Sendable (Bool) -> Void
    ) {
        operations.append(.seek(time.seconds))
        seekCompletions.append(completionHandler)
    }

    func addPeriodicTimeObserver(
        forInterval interval: CMTime,
        queue: DispatchQueue?,
        using block: @escaping @Sendable (CMTime) -> Void
    ) -> Any {
        let token = ObserverToken(id: nextObserverID)
        nextObserverID += 1
        observersByID[token.id] = block
        operations.append(.addObserver)
        return token
    }

    func removeTimeObserver(_ observer: Any) {
        guard let token = observer as? ObserverToken else { return }
        observersByID[token.id] = nil
        operations.append(.removeObserver)
    }

    func completeNextSeek(finished: Bool = true) {
        guard !seekCompletions.isEmpty else { return }
        let completion = seekCompletions.removeFirst()
        completion(finished)
    }

    func completeSeek(at index: Int, finished: Bool = true) {
        guard seekCompletions.indices.contains(index) else { return }
        let completion = seekCompletions.remove(at: index)
        completion(finished)
    }

    func emitTime(seconds: Double) {
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        for block in observersByID.values {
            block(time)
        }
    }
}
