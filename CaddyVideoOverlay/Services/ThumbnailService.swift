import AVFoundation
import AppKit
import Foundation

struct ThumbnailService: Sendable {
    func renderThumbnailData(for url: URL, preferredSecond: Double) async -> Data? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 180)

        let requested = CMTime(seconds: max(0, preferredSecond), preferredTimescale: 600)
        let fallback = CMTime.zero

        let cgImage: CGImage?
        if let requestedImage = await generateImage(with: generator, at: requested) {
            cgImage = requestedImage
        } else {
            cgImage = await generateImage(with: generator, at: fallback)
        }
        guard let cgImage else { return nil }

        let rep = NSBitmapImageRep(cgImage: cgImage)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
    }

    private func generateImage(with generator: AVAssetImageGenerator, at time: CMTime) async -> CGImage? {
        await withCheckedContinuation { continuation in
            generator.generateCGImagesAsynchronously(forTimes: [NSValue(time: time)]) { _, image, _, _, _ in
                continuation.resume(returning: image)
            }
        }
    }
}
