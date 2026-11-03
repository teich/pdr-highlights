import AVFoundation
import AppKit
import Foundation

public struct ThumbnailService: Sendable {
    public init() {}

    /// JPEG data for a small frame near `preferredSecond`, falling back to the first frame.
    @concurrent
    public func renderThumbnailData(for url: URL, preferredSecond: Double) async -> Data? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 180)

        let requested = CMTime(seconds: max(0, preferredSecond), preferredTimescale: 600)
        let image: CGImage
        if let requestedImage = try? await generator.image(at: requested).image {
            image = requestedImage
        } else if let firstImage = try? await generator.image(at: .zero).image {
            image = firstImage
        } else {
            return nil
        }

        return NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.85])
    }
}
