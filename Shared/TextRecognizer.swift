import Foundation
import Vision
import CoreVideo
import CoreGraphics
import ImageIO

/// On-device OCR with Apple's Vision framework (fast, private, no network), returning
/// screen rows top-to-bottom. Pieces of text on the same row are merged left-to-right.
enum TextRecognizer {

    static func lines(pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation, accurate: Bool) -> [String] {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])
        return run(handler, accurate: accurate)
    }

    static func lines(cgImage: CGImage, orientation: CGImagePropertyOrientation = .up, accurate: Bool) -> [String] {
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
        return run(handler, accurate: accurate)
    }

    private static func run(_ handler: VNImageRequestHandler, accurate: Bool) -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = accurate ? .accurate : .fast
        request.usesLanguageCorrection = accurate
        request.recognitionLanguages = ["en-US"]
        request.minimumTextHeight = 0.008
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        let observations = request.results ?? []
        return mergeIntoRows(observations)
    }

    private struct Piece { let text: String; let midY: CGFloat; let minX: CGFloat; let height: CGFloat }

    private static func mergeIntoRows(_ obs: [VNRecognizedTextObservation]) -> [String] {
        // Vision boxes are normalized with the origin at the bottom-left.
        let pieces: [Piece] = obs.compactMap { o in
            guard let t = o.topCandidates(1).first?.string, !t.isEmpty else { return nil }
            let b = o.boundingBox
            return Piece(text: t, midY: b.midY, minX: b.minX, height: b.height)
        }.sorted { $0.midY > $1.midY }   // top of screen first

        var rows: [[Piece]] = []
        for p in pieces {
            if let last = rows.last, let anchor = last.first,
               abs(anchor.midY - p.midY) < max(anchor.height, p.height) * 0.5 {
                rows[rows.count - 1].append(p)
            } else {
                rows.append([p])
            }
        }
        return rows.map { row in
            row.sorted { $0.minX < $1.minX }.map(\.text).joined(separator: "  ")
        }
    }
}
