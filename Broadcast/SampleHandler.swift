import ReplayKit
import CoreMedia
import CoreLocation
import ImageIO

/// The screen-recording extension. iOS hands it every frame of your screen while the
/// "Sparky" broadcast is running; we OCR a frame whenever the last one is finished.
final class SampleHandler: RPBroadcastSampleHandler {

    private let ocrQueue = DispatchQueue(label: "sparktrip.ocr", qos: .userInitiated)
    private let lock = NSLock()
    private var cachedAnchor: CLLocationCoordinate2D?
    private var busy = false
    private var lastRun: CFAbsoluteTime = 0
    private let minInterval: CFAbsoluteTime = 0.25
    private var accurate = true
    private let locationManager = CLLocationManager()
    private var frames = 0
    private var recorder: ScreenRecorder?

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        let settings = TripSettings.load()
        accurate = settings.accurateOCR
        recorder = settings.saveRecording ? ScreenRecorder() : nil
        ActivityLog.setStatus("Running since \(DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short))")
        ActivityLog.add("Screen watching started")
    }

    override func broadcastPaused() { ActivityLog.setStatus("Paused") }
    override func broadcastResumed() { ActivityLog.setStatus("Running") }

    override func broadcastFinished() {
        recorder?.finish()
        ActivityLog.setStatus("Not running")
        ActivityLog.add("Screen watching stopped")
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video else { return }
        recorder?.append(sampleBuffer)   // every frame goes into the demo video (if turned on)

        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        if busy || now - lastRun < minInterval {
            lock.unlock()
            return
        }
        busy = true
        lastRun = now
        lock.unlock()

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { finish(); return }
        let orientation = Self.orientation(of: sampleBuffer)
        let accurate = self.accurate

        ocrQueue.async { [weak self] in
            guard let self else { return }
            let lines: [String] = autoreleasepool {
                TextRecognizer.lines(pixelBuffer: pixelBuffer, orientation: orientation, accurate: accurate)
            }
            self.finish()   // OCR is done; the next frame can start while we route this one.

            self.frames += 1
            if self.frames % 20 == 1 {
                DispatchQueue.main.async { self.refreshAnchor() }
            }

            let anchor = self.currentAnchor()
            Task {
                await OfferEngine.shared.handleFrame(lines: lines, anchor: anchor)
            }
        }
    }

    private func finish() {
        lock.lock()
        busy = false
        lock.unlock()
    }

    /// Best guess of where you are: a fresh location if iOS lets the extension read one,
    /// otherwise the last spot the Sparky app saved (within 45 minutes).
    private func currentAnchor() -> CLLocationCoordinate2D? {
        lock.lock()
        let fresh = cachedAnchor
        lock.unlock()
        return fresh ?? LocationStore.recent(maxAge: 45 * 60)
    }

    /// Runs on the main thread (where the location manager lives).
    private func refreshAnchor() {
        let status = locationManager.authorizationStatus
        guard status == .authorizedWhenInUse || status == .authorizedAlways,
              let loc = locationManager.location, -loc.timestamp.timeIntervalSinceNow < 600 else { return }
        LocationStore.save(loc.coordinate)
        lock.lock()
        cachedAnchor = loc.coordinate
        lock.unlock()
    }

    private static func orientation(of sampleBuffer: CMSampleBuffer) -> CGImagePropertyOrientation {
        if let n = CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber,
           let o = CGImagePropertyOrientation(rawValue: n.uint32Value) {
            return o
        }
        return .up
    }
}
