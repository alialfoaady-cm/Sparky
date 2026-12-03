import Foundation
import Photos

/// Puts finished screen recordings into the camera roll, then deletes the temporary copy.
enum PhotoSaver {
    static var canSave: Bool {
        let s = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        return s == .authorized || s == .limited
    }

    /// Asks for "Add to Photos" permission (app only; the extension can't show the prompt).
    static func requestPermission(_ done: @escaping (Bool) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            DispatchQueue.main.async { done(status == .authorized || status == .limited) }
        }
    }

    static func save(_ url: URL, completion: @escaping (Bool, String?) -> Void) {
        PHPhotoLibrary.shared().performChanges({
            PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: nil)
        }) { ok, error in
            if ok { try? FileManager.default.removeItem(at: url) }
            completion(ok, error?.localizedDescription)
        }
    }

    /// Saves every recording still waiting in the shared folder. Calls back with how many were saved.
    static func saveAllPending(_ done: ((Int) -> Void)? = nil) {
        guard canSave else { done?(0); return }
        var remaining = Recordings.all()
        var saved = 0
        func next() {
            guard !remaining.isEmpty else {
                if saved > 0 { ActivityLog.add("Saved \(saved) recording(s) to Photos") }
                DispatchQueue.main.async { done?(saved) }
                return
            }
            let url = remaining.removeFirst()
            save(url) { ok, error in
                if ok { saved += 1 } else { ActivityLog.add("Couldn't save \(url.lastPathComponent): \(error ?? "unknown error")") }
                next()
            }
        }
        next()
    }
}
