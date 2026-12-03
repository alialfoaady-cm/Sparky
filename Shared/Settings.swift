import Foundation
import CoreLocation

/// Values shared between the app and the screen-recording extension (via the App Group).
enum Shared {
    static let baseAppGroup = "group.com.alialfoaady.sparktrip"

    /// SideStore/AltStore rename the App Group when they re-sign (they add your team ID),
    /// so read the real one from this build's signing profile. Falls back to the base name (Xcode installs).
    static let appGroup: String = {
        let fm = FileManager.default
        for g in provisionedAppGroups() where g.hasPrefix(baseAppGroup) {
            if fm.containerURL(forSecurityApplicationGroupIdentifier: g) != nil { return g }
        }
        return baseAppGroup
    }()

    static let defaults: UserDefaults = UserDefaults(suiteName: appGroup) ?? .standard

    /// App Groups listed in embedded.mobileprovision (present in both the app and the extension bundle).
    private static func provisionedAppGroups() -> [String] {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex)
        else { return [] }
        let plistData = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let plist = (try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil)) as? [String: Any],
              let ent = plist["Entitlements"] as? [String: Any],
              let groups = ent["com.apple.security.application-groups"] as? [String]
        else { return [] }
        return groups
    }
}

struct TripSettings {
    var curbsideBaseMinutes: Double
    var perDropMinutes: Double
    var shopFallbackMinutes: Double
    var accurateOCR: Bool
    var optimizeOrder: Bool
    var saveRecording: Bool

    private enum Key {
        static let curbside = "curbsideBaseMinutes"
        static let perDrop = "perDropMinutes"
        static let shopFallback = "shopFallbackMinutes"
        static let accurate = "accurateOCR"
        static let optimize = "optimizeOrder"
        static let record = "saveRecording"
    }

    static func load() -> TripSettings {
        let d = Shared.defaults
        func num(_ k: String, _ fallback: Double) -> Double {
            d.object(forKey: k) == nil ? fallback : d.double(forKey: k)
        }
        func flag(_ k: String, _ fallback: Bool) -> Bool {
            d.object(forKey: k) == nil ? fallback : d.bool(forKey: k)
        }
        return TripSettings(
            curbsideBaseMinutes: num(Key.curbside, 5),
            perDropMinutes: num(Key.perDrop, 3),
            shopFallbackMinutes: num(Key.shopFallback, 30),
            accurateOCR: flag(Key.accurate, true),
            optimizeOrder: flag(Key.optimize, false),
            saveRecording: flag(Key.record, false)
        )
    }

    func save() {
        let d = Shared.defaults
        d.set(curbsideBaseMinutes, forKey: Key.curbside)
        d.set(perDropMinutes, forKey: Key.perDrop)
        d.set(shopFallbackMinutes, forKey: Key.shopFallback)
        d.set(accurateOCR, forKey: Key.accurate)
        d.set(optimizeOrder, forKey: Key.optimize)
        d.set(saveRecording, forKey: Key.record)
    }
}

/// Last known phone location, written by the app (and the extension when it can get one).
enum LocationStore {
    private static let latKey = "lastLat", lonKey = "lastLon", timeKey = "lastLocTime"

    static func save(_ c: CLLocationCoordinate2D) {
        let d = Shared.defaults
        d.set(c.latitude, forKey: latKey)
        d.set(c.longitude, forKey: lonKey)
        d.set(Date().timeIntervalSince1970, forKey: timeKey)
    }

    /// Returns the saved location if it is newer than `maxAge` seconds.
    static func recent(maxAge: TimeInterval) -> CLLocationCoordinate2D? {
        let d = Shared.defaults
        guard d.object(forKey: latKey) != nil else { return nil }
        let t = d.double(forKey: timeKey)
        guard Date().timeIntervalSince1970 - t <= maxAge else { return nil }
        return CLLocationCoordinate2D(latitude: d.double(forKey: latKey),
                                      longitude: d.double(forKey: lonKey))
    }
}

/// Small rolling log the app shows, so you can see what the extension read and calculated.
enum ActivityLog {
    private static let entriesKey = "logEntries"
    private static let lastTextKey = "lastOfferText"
    private static let statusKey = "extensionStatus"

    static func add(_ line: String) {
        let d = Shared.defaults
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        var arr = d.stringArray(forKey: entriesKey) ?? []
        arr.insert("[\(stamp)] \(line)", at: 0)
        if arr.count > 40 { arr = Array(arr.prefix(40)) }
        d.set(arr, forKey: entriesKey)
    }

    static var entries: [String] { Shared.defaults.stringArray(forKey: entriesKey) ?? [] }

    static func clear() { Shared.defaults.removeObject(forKey: entriesKey) }

    static func setLastOfferText(_ s: String) { Shared.defaults.set(s, forKey: lastTextKey) }
    static var lastOfferText: String { Shared.defaults.string(forKey: lastTextKey) ?? "" }

    static func setStatus(_ s: String) { Shared.defaults.set(s, forKey: statusKey) }
    static var status: String { Shared.defaults.string(forKey: statusKey) ?? "Not running" }
}

/// Demo videos saved by the screen-watching extension, waiting to go to Photos.
enum Recordings {
    static var folder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Shared.appGroup)?
            .appendingPathComponent("Recordings", isDirectory: true)
    }

    /// Newest first.
    static func all() -> [URL] {
        guard let folder,
              let items = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])
        else { return [] }
        return items.filter { $0.pathExtension == "mp4" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    static func sizeText(_ url: URL) -> String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
