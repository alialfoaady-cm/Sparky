import SwiftUI
import ReplayKit
import CoreLocation
import UserNotifications

/// Hidden system "Start Broadcast" picker that our own big button opens.
final class BroadcastPickerHolder: ObservableObject {
    let picker: RPSystemBroadcastPickerView = {
        let p = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        p.preferredExtension = BroadcastPickerHolder.extensionBundleID
        p.showsMicrophoneButton = false
        return p
    }()

    /// Read from the app bundle, since sideloaders change bundle IDs.
    static var extensionBundleID: String? {
        guard let dir = Bundle.main.builtInPlugInsURL,
              let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        else { return nil }
        for u in items where u.pathExtension == "appex" {
            if let id = Bundle(url: u)?.bundleIdentifier { return id }
        }
        return nil
    }

    func show() {
        for case let button as UIButton in picker.subviews {
            button.sendActions(for: .allTouchEvents)
        }
    }
}

struct BroadcastPickerView: UIViewRepresentable {
    let holder: BroadcastPickerHolder
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView { holder.picker }
    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
}

/// Gets permission for and saves your location so the extension knows which store you're at.
final class LocationHelper: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var status: CLAuthorizationStatus = .notDetermined
    @Published var last: CLLocationCoordinate2D?
    private let manager = CLLocationManager()

    override init() {
        super.init()
        status = manager.authorizationStatus
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func request() {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else {
            refresh()
        }
    }

    func refresh() {
        let s = manager.authorizationStatus
        if s == .authorizedWhenInUse || s == .authorizedAlways { manager.requestLocation() }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        status = manager.authorizationStatus
        refresh()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let c = locations.last?.coordinate else { return }
        last = c
        LocationStore.save(c)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}

    var granted: Bool { status == .authorizedWhenInUse || status == .authorizedAlways }
}

enum NotificationPermission {
    static func request(_ done: @escaping (Bool) -> Void) {
        requestWithError { ok, _ in done(ok) }
    }

    /// Same as request, but also passes back iOS's error message (if iOS refuses to ask).
    static func requestWithError(_ done: @escaping (Bool, String?) -> Void) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { ok, error in
            if let error { ActivityLog.add("Notification permission error: \(error.localizedDescription)") }
            DispatchQueue.main.async { done(ok, error?.localizedDescription) }
        }
    }

    /// Plain-English summary of every notification setting that can block a banner.
    static func diagnose(_ done: @escaping (_ summary: String, _ denied: Bool) -> Void) {
        UNUserNotificationCenter.current().getNotificationSettings { s in
            var lines: [String] = []
            let auth: String
            switch s.authorizationStatus {
            case .authorized: auth = "Allowed ✅"
            case .denied: auth = "TURNED OFF ❌ (tap Open Settings → Notifications → turn on Allow Notifications)"
            case .notDetermined: auth = "Never asked ❌ (tap Allow)"
            case .provisional: auth = "Quiet delivery only ⚠️ (open Settings and choose Banners)"
            case .ephemeral: auth = "Temporary"
            @unknown default: auth = "Unknown"
            }
            lines.append("Permission: \(auth)")
            if s.authorizationStatus == .authorized {
                lines.append("Banners: \(s.alertSetting == .enabled ? "On ✅" : "OFF ❌ (Settings → Notifications → Sparky → turn on Banners)")")
                lines.append("Banner style: \(s.alertStyle == .none ? "None ❌ (pick Temporary or Persistent)" : s.alertStyle == .banner ? "Temporary ✅" : "Persistent ✅")")
                lines.append("Lock Screen: \(s.lockScreenSetting == .enabled ? "On ✅" : "Off")")
                lines.append("If a Focus (Do Not Disturb, Driving, Sleep) is on, add Sparky to its allowed apps.")
            }
            DispatchQueue.main.async { done(lines.joined(separator: "\n"), s.authorizationStatus == .denied) }
        }
    }

    static func check(_ done: @escaping (Bool) -> Void) {
        UNUserNotificationCenter.current().getNotificationSettings { s in
            DispatchQueue.main.async { done(s.authorizationStatus == .authorized) }
        }
    }
}
