import Foundation
import CoreLocation
import UserNotifications

/// Posts the banner.
enum Notifier {
    static let offerID = "sparktrip.offer"

    static func show(title: String, subtitle: String = "", body: String, id: String = offerID,
                     delay: TimeInterval = 0, completion: ((Error?) -> Void)? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.subtitle = subtitle
        content.body = body
        content.threadIdentifier = "sparktrip.offers"
        content.sound = .default
        if #available(iOS 15.0, *) { content.interruptionLevel = .active }
        let trigger = delay > 0 ? UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false) : nil
        let req = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(req) { error in
            if let error { ActivityLog.add("Banner error: \(error.localizedDescription)") }
            completion?(error)
        }
    }

    /// "Brush St · 1h 18m"
    static func title(for est: TripEstimate) -> String {
        let street = est.offer.dropAddresses.first.map(OfferParser.shortStreet) ?? "Order"
        return "\(street) · \(TripEstimate.format(est.totalMinutes))"
    }
}

/// Watches the screen frame by frame and sends exactly one banner per Spark order:
///  • only while Spark's offer screen (ACCEPT + REJECT buttons) is showing,
///  • only once every stop has been read (scroll the offer and it collects them),
///  • never again for the same order, even if you scroll around, leave and come back.
actor OfferEngine {
    static let shared = OfferEngine()

    /// Everything read so far about the offer currently on screen.
    private struct Session {
        let id = UUID()
        var lastSeen = Date()
        var lastChange = Date()
        var brand: StoreBrand?
        var storeAddress: String?
        var drops: [String] = []          // in the order they were first seen
        var dropKeys: [String] = []

        func knows(_ k: String) -> Bool { dropKeys.contains { OfferParser.sameDrop($0, k) } }
        var expectedDrops: Int?
        var shopMinutes: Double?
        var sawShopping = false
        var sawCurbside = false
        var pay: Double?
        var items: Int?
        var anchor: CLLocationCoordinate2D?
        var done = false                   // banner sent (or skipped as a repeat)
    }

    private var session: Session?

    /// iOS sends frames only when the screen changes, so time alone can't tell us you left:
    /// the order is closed after this many frames in a row that aren't Spark's offer screen.
    private let leaveFrames = 3
    private var offScreenFrames = 0
    /// With no stop count on screen, wait this long without anything new before deciding it's complete.
    private let settleTime: TimeInterval = 2.5
    /// The same order won't be announced again within this time.
    private let repeatWindow: TimeInterval = 3 * 3600
    private let sentKey = "sentOrderKeys"

    // MARK: Live screen frames

    func handleFrame(lines: [String], anchor: CLLocationCoordinate2D?) async {
        let now = Date()

        // Only Spark's offer screen counts. Anything else (other apps, Spark's map, your active trip) is ignored,
        // and a few such frames in a row mean you've left the offer.
        guard let frame = OfferParser.parse(lines: lines), frame.hasOfferButtons else {
            offScreenFrames += 1
            if offScreenFrames >= leaveFrames, session != nil {
                session = nil
                ActivityLog.setStatus("Running · waiting for an offer")
            }
            return
        }
        offScreenFrames = 0

        if var s = session, startsNewOrder(frame, comparedTo: s) == false {
            s.lastSeen = now
            if merge(frame, into: &s) { s.lastChange = now }
            if let anchor { s.anchor = anchor }
            session = s
        } else {
            var s = Session()
            s.anchor = anchor
            _ = merge(frame, into: &s)
            session = s
            ActivityLog.setLastOfferText(lines.joined(separator: "\n"))
        }
        await evaluate()
    }

    /// True when this frame clearly belongs to a different order than the one being collected.
    private func startsNewOrder(_ f: ParsedOffer, comparedTo s: Session) -> Bool {
        if let a = f.expectedDrops, let b = s.expectedDrops, a != b { return true }
        if let a = f.storeAddress, let b = s.storeAddress,
           !OfferParser.sameDrop(OfferParser.dropKey(a), OfferParser.dropKey(b)) { return true }
        if let a = f.shopMinutes, let b = s.shopMinutes, abs(a - b) >= 1 { return true }
        // None of the drops on screen belong to this order, and either several are showing
        // or this order is already full → it's a different order. (One stray misread is ignored.)
        let keys = f.dropAddresses.map(OfferParser.dropKey)
        if !keys.isEmpty, !keys.contains(where: { s.knows($0) }) {
            let full = s.expectedDrops.map { s.dropKeys.count >= $0 } ?? s.done
            if keys.count >= 2 || full { return true }
        }
        return false
    }

    /// Adds anything new from this frame. Returns true if something was new.
    private func merge(_ f: ParsedOffer, into s: inout Session) -> Bool {
        var changed = false
        if s.brand == nil, let b = f.brand { s.brand = b; changed = true }
        if s.storeAddress == nil, let a = f.storeAddress { s.storeAddress = a; changed = true }
        if s.expectedDrops == nil, let e = f.expectedDrops { s.expectedDrops = e; changed = true }
        if s.shopMinutes == nil, let m = f.shopMinutes { s.shopMinutes = m; changed = true }
        if f.sawShopping && !s.sawShopping { s.sawShopping = true; changed = true }
        if f.sawCurbside && !s.sawCurbside { s.sawCurbside = true; changed = true }
        if s.pay == nil, let p = f.pay { s.pay = p; changed = true }
        if let i = f.items, i > (s.items ?? 0) { s.items = i; changed = true }
        let storeKey = s.storeAddress.map(OfferParser.dropKey)
        for d in f.dropAddresses {
            let k = OfferParser.dropKey(d)
            if let sk = storeKey, OfferParser.sameDrop(k, sk) { continue }
            if s.knows(k) { continue }
            if let exp = s.expectedDrops, s.dropKeys.count >= exp { break }   // extra = misread, ignore
            s.dropKeys.append(k)
            s.drops.append(d)
            changed = true
        }
        return changed
    }

    /// Sends the banner once the order is fully read; otherwise checks again after it settles.
    private func evaluate() async {
        guard var s = session, !s.done else { return }
        let now = Date()
        let settled = now.timeIntervalSince(s.lastChange) >= settleTime

        // Spark's "N stops" tells us how many drops to collect. Without it, wait until nothing
        // new has appeared for a moment AND the top of the offer (store) has been seen.
        let haveAllDrops: Bool
        if let exp = s.expectedDrops { haveAllDrops = s.drops.count >= exp }
        else { haveAllDrops = !s.drops.isEmpty && settled && (s.storeAddress != nil || s.brand != nil) }
        let kindKnown = s.sawShopping || s.sawCurbside || settled
        let shopKnown = !s.sawShopping || s.shopMinutes != nil || settled
        let storeKnown = s.storeAddress != nil || s.brand != nil || settled

        guard haveAllDrops, kindKnown, shopKnown, storeKnown else {
            let total = s.expectedDrops.map(String.init) ?? "?"
            ActivityLog.setStatus("Running · reading offer: \(s.drops.count) of \(total) drops")
            if s.expectedDrops == nil || haveAllDrops {
                // Waiting only on "settle time": look again once it has passed.
                let id = s.id
                let wait = settleTime - now.timeIntervalSince(s.lastChange) + 0.1
                Task {
                    try? await Task.sleep(nanoseconds: UInt64(max(wait, 0.1) * 1_000_000_000))
                    await self.recheck(id)
                }
            }
            return
        }

        let offer = ParsedOffer(kind: s.sawShopping ? .shopAndDeliver : .curbside,
                                brand: s.brand,
                                storeAddress: s.storeAddress,
                                dropAddresses: s.drops,
                                dropCountHint: s.expectedDrops,
                                shopMinutes: s.shopMinutes,
                                pay: s.pay,
                                items: s.items,
                                expectedDrops: s.expectedDrops)

        // Mark done before the (slow) Maps lookups so no other frame can trigger a second banner.
        s.done = true
        session = s

        let key = offer.orderKey
        if alreadySent(key) {
            ActivityLog.setStatus("Running · same order as before, no banner")
            ActivityLog.add("Same order as before (\(offer.dropAddresses.first.map(OfferParser.shortStreet) ?? "?")), no new banner. Use “Forget orders already announced” to hear it again.")
            return
        }
        ActivityLog.setStatus("Running · banner sent for \(offer.dropAddresses.first.map(OfferParser.shortStreet) ?? "order")")
        markSent(key)
        await estimateAndNotify(offer, anchor: s.anchor, id: "sparktrip.offer." + key)
    }

    private func recheck(_ id: UUID) async {
        guard session?.id == id else { return }
        await evaluate()
    }

    // MARK: Repeat memory (kept across restarts of screen watching)

    /// True if this order (same kind, same drops, allowing a misread letter/digit) was announced recently.
    private func alreadySent(_ key: String) -> Bool {
        let d = (Shared.defaults.dictionary(forKey: sentKey) as? [String: Double]) ?? [:]
        let now = Date().timeIntervalSince1970
        func split(_ k: String) -> (String, [String]) {
            let parts = k.components(separatedBy: "#")
            return (parts.first ?? "", parts.count > 1 ? parts[1].components(separatedBy: "|") : [])
        }
        let (kind, drops) = split(key)
        for (old, t) in d where now - t < repeatWindow {
            let (oKind, oDrops) = split(old)
            guard oKind == kind, oDrops.count == drops.count else { continue }
            if drops.allSatisfy({ k in oDrops.contains { OfferParser.sameDrop($0, k) } }) { return true }
        }
        return false
    }

    private func markSent(_ key: String) {
        var d = (Shared.defaults.dictionary(forKey: sentKey) as? [String: Double]) ?? [:]
        let now = Date().timeIntervalSince1970
        d = d.filter { now - $0.value < repeatWindow }
        d[key] = now
        Shared.defaults.set(d, forKey: sentKey)
    }

    func forgetSentOrders() {
        Shared.defaults.removeObject(forKey: sentKey)
    }

    // MARK: Estimate + banner

    enum Outcome {
        case notAnOffer
        case estimated(TripEstimate)
        case failed(ParsedOffer, String)
    }

    @discardableResult
    private func estimateAndNotify(_ offer: ParsedOffer, anchor: CLLocationCoordinate2D?, id: String, notify: Bool = true) async -> Outcome {
        let settings = TripSettings.load()
        do {
            let est = try await TripEstimator.shared.estimate(offer, settings: settings, anchor: anchor)
            let title = Notifier.title(for: est)
            if notify { Notifier.show(title: title, body: est.body, id: id) }
            ActivityLog.add("\(title) — \(offer.kind.rawValue), \(offer.dropCount) drops")
            return .estimated(est)
        } catch {
            let msg = error.localizedDescription
            let base = offer.kind == .curbside ? settings.curbsideBaseMinutes : (offer.shopMinutes ?? settings.shopFallbackMinutes)
            let partial = base + Double(offer.dropCount) * settings.perDropMinutes
            let street = offer.dropAddresses.first.map(OfferParser.shortStreet) ?? "Order"
            if notify {
                Notifier.show(title: "\(street) · \(TripEstimate.format(partial)) + drive (unknown)",
                              body: "\(msg)\nDrops read: \(offer.dropAddresses.joined(separator: "; "))",
                              id: id)
            }
            ActivityLog.add("Failed: \(msg) — read \(offer.dropAddresses.count) address(es)")
            return .failed(offer, msg)
        }
    }

    // MARK: Screenshot test (one image, no waiting, no repeat check)

    func handleScreenshot(lines: [String], anchor: CLLocationCoordinate2D?) async -> Outcome {
        guard let offer = OfferParser.parse(lines: lines) else { return .notAnOffer }
        ActivityLog.setLastOfferText(lines.joined(separator: "\n"))
        return await estimateAndNotify(offer, anchor: anchor, id: "sparktrip.test")
    }
}
