import Foundation
import MapKit
import CoreLocation

struct TripEstimate {
    var offer: ParsedOffer
    var startName: String
    var baseMinutes: Double        // 5 for curbside, Spark's shop time for Shop & Deliver
    var dropMinutes: Double        // per-drop minutes x drops
    var driveMinutes: Double       // round trip
    var driveMiles: Double
    var routedDrops: Int
    var notes: [String]

    var totalMinutes: Double { baseMinutes + dropMinutes + driveMinutes }

    var perHour: Double? {
        guard let pay = offer.pay, totalMinutes > 0 else { return nil }
        return pay / (totalMinutes / 60)
    }

    var title: String {
        "\(TripEstimate.format(totalMinutes)) total · \(offer.kind.rawValue)"
    }

    /// Store + drop streets + items, so you can tell which offer the banner is about.
    var subtitle: String { TripEstimate.describe(offer, fallbackStore: startName) }

    static func describe(_ offer: ParsedOffer, fallbackStore: String?) -> String {
        var store = offer.brand?.rawValue ?? fallbackStore?.split(separator: ",").first.map(String.init) ?? "Store"
        if let addr = offer.storeAddress {
            let comps = addr.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            if comps.count >= 2 { store += " " + (comps[1] == comps[1].uppercased() ? comps[1].capitalized : comps[1]) }
        }
        var streets = offer.dropAddresses.map(OfferParser.shortStreet)
        if streets.isEmpty { streets = ["\(offer.dropCount) drops"] }
        var s = "\(store) → " + streets.joined(separator: " · ")
        if let items = offer.items { s += " · \(items) items" }
        if let pay = offer.pay { s += String(format: " · $%.2f", pay) }
        return s
    }

    var body: String {
        var parts: [String] = []
        let baseLabel = offer.kind == .curbside ? "Load" : "Shop"
        parts.append("\(offer.kind.rawValue): \(baseLabel.lowercased()) \(TripEstimate.format(baseMinutes)) + \(offer.dropCount) drop\(offer.dropCount == 1 ? "" : "s") \(TripEstimate.format(dropMinutes)) + drive \(TripEstimate.format(driveMinutes)) (\(String(format: "%.1f", driveMiles)) mi round trip)")
        if let pay = offer.pay {
            var s = String(format: "$%.2f", pay)
            if let ph = perHour { s += String(format: " ≈ $%.0f/hr", ph) }
            parts.append(s)
        }
        parts.append("From \(startName)")
        parts.append(contentsOf: notes)
        return parts.joined(separator: "\n")
    }

    static func format(_ minutes: Double) -> String {
        let m = Int(minutes.rounded())
        return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
    }
}

enum EstimateError: LocalizedError {
    case noStart, noDrops
    var errorDescription: String? {
        switch self {
        case .noStart: return "Couldn't find the starting store."
        case .noDrops: return "Couldn't find any drop-off addresses on the map."
        }
    }
}

/// Geocodes the store and drop-offs with Apple Maps and adds up the round-trip drive with live traffic.
actor TripEstimator {
    static let shared = TripEstimator()

    private var geocodeCache: [String: CLLocationCoordinate2D] = [:]
    private var storeCache: [String: (coord: CLLocationCoordinate2D, name: String)] = [:]

    func estimate(_ offer: ParsedOffer, settings: TripSettings, anchor: CLLocationCoordinate2D?) async throws -> TripEstimate {
        var notes: [String] = []

        // 1) Drop-offs (and the store, in parallel when we already know roughly where we are).
        async let dropsTask = geocodeAll(offer.dropAddresses, near: anchor)
        var start: (coord: CLLocationCoordinate2D, name: String)?
        if anchor != nil {
            start = await findStart(offer, reference: anchor!)
        }
        let geocoded = await dropsTask
        var drops = geocoded.compactMap { $0 }
        if drops.count < offer.dropAddresses.count {
            notes.append("⚠️ \(offer.dropAddresses.count - drops.count) address(es) not found on map")
        }
        if offer.dropAddresses.count < offer.dropCount {
            notes.append("⚠️ Read \(offer.dropAddresses.count) of \(offer.dropCount) addresses")
        }
        guard !drops.isEmpty else { throw EstimateError.noDrops }

        if start == nil {
            start = await findStart(offer, reference: centroid(drops))
        }
        guard let startPoint = start else { throw EstimateError.noStart }

        // 2) Order.
        if settings.optimizeOrder { drops = nearestNeighborOrder(from: startPoint.coord, drops) }

        // 3) Legs: start -> d1 -> ... -> dN -> start, all requested at once.
        let points = [startPoint.coord] + drops + [startPoint.coord]
        let legs = await withTaskGroup(of: (Int, Double, Double, Bool).self) { group -> [(Double, Double, Bool)] in
            for i in 0..<(points.count - 1) {
                let a = points[i], b = points[i + 1]
                group.addTask { let r = await Self.leg(a, b); return (i, r.0, r.1, r.2) }
            }
            var out = Array(repeating: (0.0, 0.0, false), count: points.count - 1)
            for await (i, sec, meters, approx) in group { out[i] = (sec, meters, approx) }
            return out
        }
        if legs.contains(where: { $0.2 }) { notes.append("≈ some legs estimated (Maps didn't answer)") }

        let driveMin = legs.reduce(0.0) { $0 + $1.0 } / 60
        let miles = legs.reduce(0.0) { $0 + $1.1 } / 1609.344

        let base: Double
        switch offer.kind {
        case .curbside:
            base = settings.curbsideBaseMinutes
        case .shopAndDeliver:
            if let s = offer.shopMinutes {
                base = s
            } else {
                base = settings.shopFallbackMinutes
                notes.append("⚠️ Shop time not read, used \(Int(settings.shopFallbackMinutes))m")
            }
        }

        return TripEstimate(offer: offer,
                            startName: startPoint.name,
                            baseMinutes: base,
                            dropMinutes: Double(offer.dropCount) * settings.perDropMinutes,
                            driveMinutes: driveMin,
                            driveMiles: miles,
                            routedDrops: drops.count,
                            notes: notes)
    }

    // MARK: Start store

    private func findStart(_ offer: ParsedOffer, reference: CLLocationCoordinate2D) async -> (coord: CLLocationCoordinate2D, name: String)? {
        if let addr = offer.storeAddress, let c = await geocode(addr, near: reference) {
            return (coord: c, name: "\(offer.brand?.rawValue ?? "Store"), \(addr)")
        }
        let brands = offer.brand.map { [$0] } ?? StoreBrand.allCases
        var best: (coord: CLLocationCoordinate2D, name: String, dist: CLLocationDistance)?
        await withTaskGroup(of: (CLLocationCoordinate2D, String)?.self) { group in
            for b in brands { group.addTask { await self.nearestStore(b, to: reference) } }
            for await r in group {
                guard let r else { continue }
                let d = Self.distance(r.0, reference)
                if best == nil || d < best!.dist { best = (r.0, r.1, d) }
            }
        }
        return best.map { (coord: $0.coord, name: $0.name) }
    }

    private func nearestStore(_ brand: StoreBrand, to ref: CLLocationCoordinate2D) async -> (CLLocationCoordinate2D, String)? {
        let key = "\(brand.rawValue)@\(String(format: "%.2f,%.2f", ref.latitude, ref.longitude))"
        if let hit = storeCache[key] { return (hit.coord, hit.name) }

        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = brand.rawValue
        req.resultTypes = .pointOfInterest
        req.region = MKCoordinateRegion(center: ref, latitudinalMeters: 40_000, longitudinalMeters: 40_000)
        guard let resp = try? await MKLocalSearch(request: req).start() else { return nil }

        let candidates = resp.mapItems.filter { ($0.name ?? "").lowercased().contains(brand.nameKey) }
        guard let best = candidates.min(by: {
            Self.distance($0.placemark.coordinate, ref) < Self.distance($1.placemark.coordinate, ref)
        }) else { return nil }

        let street = [best.placemark.subThoroughfare, best.placemark.thoroughfare].compactMap { $0 }.joined(separator: " ")
        let name = [best.name ?? brand.rawValue, street].filter { !$0.isEmpty }.joined(separator: ", ")
        storeCache[key] = (coord: best.placemark.coordinate, name: name)
        return (best.placemark.coordinate, name)
    }

    // MARK: Geocoding

    private func geocodeAll(_ addresses: [String], near: CLLocationCoordinate2D?) async -> [CLLocationCoordinate2D?] {
        await withTaskGroup(of: (Int, CLLocationCoordinate2D?).self) { group in
            for (i, a) in addresses.enumerated() {
                group.addTask { (i, await self.geocode(a, near: near)) }
            }
            var out = [CLLocationCoordinate2D?](repeating: nil, count: addresses.count)
            for await (i, c) in group { out[i] = c }
            return out
        }
    }

    private func geocode(_ address: String, near: CLLocationCoordinate2D?) async -> CLLocationCoordinate2D? {
        let key = OfferParser.normalize(address)
        if let hit = geocodeCache[key] { return hit }

        let typeOptions: [MKLocalSearch.ResultType] = [.address, [.address, .pointOfInterest]]
        for types in typeOptions {
            let req = MKLocalSearch.Request()
            req.naturalLanguageQuery = address
            req.resultTypes = types
            if let near { req.region = MKCoordinateRegion(center: near, latitudinalMeters: 80_000, longitudinalMeters: 80_000) }
            guard let resp = try? await MKLocalSearch(request: req).start() else { continue }
            var items = resp.mapItems
            if let near {
                // Ignore matches in another state (e.g. the same street name 500 miles away).
                items = items.filter { Self.distance($0.placemark.coordinate, near) < 150_000 }
            }
            if let c = items.first?.placemark.coordinate {
                geocodeCache[key] = c
                return c
            }
        }
        return nil
    }

    // MARK: Legs

    /// Returns (seconds, meters, wasApproximated).
    private static func leg(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) async -> (Double, Double, Bool) {
        if distance(a, b) < 30 { return (0, 0, false) }
        let req = MKDirections.Request()
        req.source = MKMapItem(placemark: MKPlacemark(coordinate: a))
        req.destination = MKMapItem(placemark: MKPlacemark(coordinate: b))
        req.transportType = .automobile
        req.departureDate = Date()
        if let eta = try? await MKDirections(request: req).calculateETA() {
            return (eta.expectedTravelTime, eta.distance, false)
        }
        // Fallback: straight line x 1.3 at 30 mph.
        let meters = distance(a, b) * 1.3
        return (meters / 13.4, meters, true)
    }

    // MARK: Geometry

    static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> CLLocationDistance {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }

    private func centroid(_ pts: [CLLocationCoordinate2D]) -> CLLocationCoordinate2D {
        let n = Double(pts.count)
        return CLLocationCoordinate2D(latitude: pts.map(\.latitude).reduce(0, +) / n,
                                      longitude: pts.map(\.longitude).reduce(0, +) / n)
    }

    private func nearestNeighborOrder(from start: CLLocationCoordinate2D, _ pts: [CLLocationCoordinate2D]) -> [CLLocationCoordinate2D] {
        var remaining = pts, current = start, ordered: [CLLocationCoordinate2D] = []
        while !remaining.isEmpty {
            let i = remaining.indices.min { Self.distance(current, remaining[$0]) < Self.distance(current, remaining[$1]) }!
            current = remaining.remove(at: i)
            ordered.append(current)
        }
        return ordered
    }
}
