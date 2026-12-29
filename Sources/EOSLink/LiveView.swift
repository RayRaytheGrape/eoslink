import CoreImage
import SwiftUI
import UIKit

/// The live picture. It is apart from CameraModel so that only the viewfinder
/// redraws with every frame.
@MainActor
final class LiveView: ObservableObject {
    struct Picture: @unchecked Sendable {
        let image: UIImage
        let frame: LiveFrame
        let histogram: [Double]
    }

    @Published private(set) var picture: Picture?
    /// Where the owner just tapped, in fractions of the picture.
    @Published private(set) var tapped: CGPoint?

    func show(_ picture: Picture?) { self.picture = picture }

    func mark(_ point: CGPoint) {
        tapped = point
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            if tapped == point { tapped = nil }
        }
    }
}

/// Turns the camera's bytes into something to show. Runs away from the main thread.
enum FrameDecoder {
    static func decode(_ bytes: [UInt8], histogram: Bool, peaking: Bool) async -> LiveView.Picture? {
        await Task.detached(priority: .userInitiated) { () -> LiveView.Picture? in
            guard let frame = LiveFrame(bytes),
                  let image = UIImage(data: Data(frame.jpeg))?.preparingForDisplay()
            else { return nil }
            return LiveView.Picture(
                image: peaking ? markEdges(in: image) : image,
                frame: frame,
                histogram: histogram ? brightness(of: image) : [])
        }.value
    }

    /// How much of the picture is dark, medium and bright: 48 bars, the tallest is 1.
    private static func brightness(of image: UIImage) -> [Double] {
        guard let picture = image.cgImage else { return [] }
        let side = 96
        var pixels = [UInt8](repeating: 0, count: side * side)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            context.interpolationQuality = .none
            context.draw(picture, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return [] }
        var bars = [Double](repeating: 0, count: 48)
        for pixel in pixels { bars[Int(pixel) * 48 / 256] += 1 }
        let tallest = max(bars.max() ?? 1, 1)
        return bars.map { $0 / tallest }
    }

    private static let painter = CIContext()

    /// Paints sharp edges red, to see what is in focus.
    private static func markEdges(in image: UIImage) -> UIImage {
        guard let picture = image.cgImage else { return image }
        let input = CIImage(cgImage: picture)
        let edges = input.applyingFilter("CIEdges", parameters: ["inputIntensity": 4.0])
        let mask = edges
            .applyingFilter("CIMaximumComponent")
            .applyingFilter("CIColorThreshold", parameters: ["inputThreshold": 0.4])
        let red = CIImage(color: CIColor(red: 1, green: 0.2, blue: 0.2)).cropped(to: input.extent)
        let marked = red.applyingFilter(
            "CIBlendWithMask",
            parameters: ["inputBackgroundImage": input, "inputMaskImage": mask])
        guard let result = painter.createCGImage(marked, from: input.extent) else { return image }
        return UIImage(cgImage: result)
    }
}
