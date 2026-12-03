import AVFoundation
import CoreMedia

/// Saves the screen-watching session as an .mp4 in the shared App Group folder,
/// so the Sparky app can put it in Photos afterwards (for demo videos).
final class ScreenRecorder {
    private let queue = DispatchQueue(label: "sparktrip.recorder")
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var started = false
    private var fileURL: URL?
    private var failed = false

    /// Called for every video frame. Cheap: the phone's hardware encoder does the work.
    func append(_ sampleBuffer: CMSampleBuffer) {
        queue.sync {
            guard !failed else { return }
            if writer == nil { setUp(with: sampleBuffer) }
            guard let writer, let input else { return }
            if !started {
                guard writer.startWriting() else { fail(writer.error); return }
                writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
                started = true
            }
            if writer.status == .failed { fail(writer.error); return }
            if input.isReadyForMoreMediaData { input.append(sampleBuffer) }
        }
    }

    /// Finishes the file. Waits (up to 10 s) so iOS doesn't close the extension mid-write.
    func finish() {
        queue.sync {
            guard let writer, started, writer.status == .writing else { return }
            input?.markAsFinished()
            let done = DispatchSemaphore(value: 0)
            writer.finishWriting { done.signal() }
            _ = done.wait(timeout: .now() + 10)
            guard writer.status == .completed, let url = fileURL else { fail(writer.error); return }
            // Straight into the camera roll. If iOS won't let the extension do it,
            // the file waits and Sparky saves it the next time you open the app.
            if PhotoSaver.canSave {
                let saved = DispatchSemaphore(value: 0)
                PhotoSaver.save(url) { ok, error in
                    ActivityLog.add(ok ? "Recording saved to Photos"
                                       : "Recording will be saved to Photos when you open Sparky (\(error ?? "not allowed yet"))")
                    saved.signal()
                }
                _ = saved.wait(timeout: .now() + 15)
            } else {
                ActivityLog.add("Recording will be saved to Photos when you open Sparky")
            }
        }
    }

    private func setUp(with sampleBuffer: CMSampleBuffer) {
        guard let folder = Recordings.folder,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { failed = true; return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let url = folder.appendingPathComponent("Sparky \(stamp.string(from: Date())).mp4")

        let width = CVPixelBufferGetWidth(pixelBuffer) / 2 * 2
        let height = CVPixelBufferGetHeight(pixelBuffer) / 2 * 2
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 6_000_000,
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoMaxKeyFrameIntervalKey: 60,
            ],
        ]
        do {
            let w = try AVAssetWriter(outputURL: url, fileType: .mp4)
            let i = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            i.expectsMediaDataInRealTime = true
            guard w.canAdd(i) else { failed = true; return }
            w.add(i)
            writer = w
            input = i
            fileURL = url
        } catch {
            fail(error)
        }
    }

    private func fail(_ error: Error?) {
        failed = true
        ActivityLog.add("Recording stopped: \(error?.localizedDescription ?? "unknown error")")
    }
}
