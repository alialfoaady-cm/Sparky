import Foundation

enum OfferKind: String {
    case curbside = "Curbside"
    case shopAndDeliver = "Shop & Deliver"
}

enum StoreBrand: String, CaseIterable {
    case walmart = "Walmart"
    case samsClub = "Sam's Club"
    case homeDepot = "The Home Depot"

    /// Lowercased text that must appear in a map result's name for it to count as this store.
    var nameKey: String {
        switch self {
        case .walmart: return "walmart"
        case .samsClub: return "sam"
        case .homeDepot: return "home depot"
        }
    }
}

struct ParsedOffer: Equatable {
    var kind: OfferKind
    var brand: StoreBrand?
    var storeAddress: String?
    var dropAddresses: [String]
    var dropCountHint: Int?
    var shopMinutes: Double?
    var pay: Double?
    var items: Int? = nil
    /// Total drops Spark says the order has ("3 stops" = store + 2 drops, or "2 drop-offs"). Nil if not on screen.
    var expectedDrops: Int? = nil
    /// Spark's ACCEPT and REJECT buttons are on screen, so this is really the Spark offer screen.
    var hasOfferButtons: Bool = false
    var sawShopping: Bool = false
    var sawCurbside: Bool = false

    /// Number of drops used for the per-drop minutes.
    var dropCount: Int { max(dropAddresses.count, dropCountHint ?? 0, expectedDrops ?? 0) }

    /// Same order = same set of drop-offs, whatever order or spelling the reader saw them in.
    var orderKey: String {
        kind.rawValue + "#" + Set(dropAddresses.map(OfferParser.dropKey)).sorted().joined(separator: "|")
    }
}

/// Turns the lines of text read from a screen into a Spark offer, or nil if it isn't an offer screen.
/// Pure text logic (no Apple frameworks beyond Foundation) so it is easy to tweak.
enum OfferParser {

    // MARK: Patterns (all case-insensitive)

    private static let streetSuffix =
        "St|Street|Ave|Av|Avenue|Rd|Road|Dr|Drive|Ln|Lane|Blvd|Boulevard|Ct|Court|Cir|Circle|Way|Pl|Place|" +
        "Pkwy|Parkway|Hwy|Highway|Ter|Terrace|Trl|Trail|Sq|Square|Loop|Pike|Row|Xing|Crossing|Path|Commons|Plaza|Run|Cv|Cove|Pt|Point|Aly|Alley"

    /// "1234 N Main St ..." anywhere in a line. Group 1 = number+street up to and including the suffix, group 2 = rest of line.
    private static let streetRegex = re(
        "\\b(\\d{1,6}[A-Za-z]?\\s+[A-Za-z0-9.'\\-]+(?:\\s+[A-Za-z0-9.'\\-]+){0,5}?\\s+(?:\(streetSuffix))\\b\\.?)(.*)$")

    /// "Westland, MI 48185" / "Garden City, MI" style line.
    private static let cityLineRegex = re(
        "^\\s*[A-Za-z][A-Za-z .'\\-]{1,40},\\s*(?-i:[A-Z]{2})\\b,?(?:\\s*\\d{5}(?:-\\d{4})?)?\\s*,?\\s*$")

    /// Address already has ", MI" etc. in it.
    private static let hasStateRegex = re(",\\s*(?-i:[A-Z]{2})\\b")

    /// "Apt 139", "Unit 4B", "#12" — removed so Maps finds the building.
    private static let unitPartRegex = re(",?\\s*(?:\\b(?:apt|apartment|unit|suite|ste|bldg|lot)\\b\\.?|#)\\s*[A-Za-z0-9-]+")

    /// A line that starts with a house number and a word (used when the next line is a city line).
    private static let numberStartRegex = re("^\\s*(?:\\d{1,2}[.)]\\s+)?(\\d{1,6}[A-Za-z]?\\s+[A-Za-z].*)$")

    /// Units that mean "this number is not a house number".
    private static let unitRegex = re("\\b\\d+(?:\\.\\d+)?\\s*(?:mi|miles?|min|mins|minutes?|hr|hrs|hours?|items?|orders?|stops?|drops?|deliveries|delivery|units?|lbs?)\\b")

    /// Trailing "2.1 mi" / "12 min" etc. glued onto an address by the line merger.
    private static let trailingUnitRegex = re("\\s*[·•|-]?\\s*\\d+(?:\\.\\d+)?\\s*(?:mi|miles?|min|mins|minutes?|hr|hrs)\\b.*$")

    private static let dollarRegex = re("\\$\\s?(\\d{1,4}(?:[.,]\\d{2})?)")
    private static let dropCountRegex = re("\\b(\\d{1,2})\\s*(?:drop[\\s-]?offs?|drops|deliveries|customers)\\b")
    private static let hoursRegex = re("(\\d+(?:\\.\\d+)?)\\s*(?:h|hr|hrs|hour|hours)\\b")
    private static let minutesRegex = re("(\\d+)\\s*(?:m|min|mins|minute|minutes)\\b")
    private static let shopAndDeliverRegex = re("shop\\s*(?:&|and|\\+|n)?\\s*deliver|shopping|shop\\s*time|est\\.?\\s*shop")
    private static let offerWordRegex = re("\\b(?:accept|reject|decline|curbside|drop[\\s-]?offs?|estimated shopping|shop\\s*(?:&|and)\\s*deliver)\\b")
    private static let itemsRegex = re("\\b(\\d{1,3})\\s*items?\\b")
    private static let stopsRegex = re("\\b(\\d{1,2})\\s*stops\\b")
    private static let dropLabelRegex = re("^\\s*drop[\\s-]?off\\b")
    private static let acceptRegex = re("\\baccept\\b")
    private static let rejectRegex = re("\\b(?:reject|decline)\\b")
    private static let curbsideRegex = re("\\bcurbside\\b|\\bpick\\s?-?up\\b")

    private static let brandPatterns: [(StoreBrand, NSRegularExpression)] = [
        (.samsClub, re("sam['’]?\\s?s\\s*club")),
        (.homeDepot, re("home\\s*depot")),
        (.walmart, re("wal\\s?-?mart")),
    ]

    private static let dropWords = re("drop|deliver|customer|stop\\s*\\d")

    // MARK: Parse

    static func parse(lines rawLines: [String]) -> ParsedOffer? {
        let lines = rawLines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }
        let all = lines.joined(separator: "\n")

        // Must look like a Spark offer (Accept/Reject, Drop-off, Curbside...). Pay is optional:
        // the offer details screen doesn't show it.
        guard firstMatch(offerWordRegex, in: all) != nil else { return nil }
        let pays = matches(dollarRegex, in: all).compactMap { Double($0[1]?.replacingOccurrences(of: ",", with: ".") ?? "") }

        // Store brand (first one mentioned wins).
        var brand: StoreBrand?
        var brandLines = Set<Int>()
        for (i, line) in lines.enumerated() {
            for (b, rx) in brandPatterns where firstMatch(rx, in: line) != nil {
                if brand == nil { brand = b }
                brandLines.insert(i)
                break
            }
        }
        let brandLineIndex = brandLines.min()

        // Addresses, in screen order.
        var found: [(index: Int, text: String)] = []
        var consumed = Set<Int>()
        for i in lines.indices where !consumed.contains(i) {
            let line = lines[i]
            let next = i + 1 < lines.count ? lines[i + 1] : nil
            let nextIsCity = next.map { firstMatch(cityLineRegex, in: $0) != nil } ?? false

            if let m = firstMatch(streetRegex, in: line), let street = m[1] {
                if firstMatch(unitRegex, in: street) != nil { continue }   // "12 min drive" etc.
                var rest = m[2] ?? ""
                rest = replace(trailingUnitRegex, in: rest, with: "")
                var addr = replace(unitPartRegex, in: street + rest, with: "")
                    .trimmingCharacters(in: CharacterSet(charactersIn: " ,·•|-"))
                if nextIsCity, let n = next, firstMatch(hasStateRegex, in: addr) == nil {
                    addr += ", " + n
                    consumed.insert(i + 1)
                }
                found.append((index: i, text: addr))
            } else if nextIsCity, let n = next,
                      let m = firstMatch(numberStartRegex, in: line), let body = m[1],
                      firstMatch(unitRegex, in: body) == nil {
                let clean = replace(unitPartRegex, in: body, with: "").trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
                found.append((index: i, text: clean + ", " + n))
                consumed.insert(i + 1)
            }
        }

        var storeAddress: String?
        var dropList: [String] = []
        let hasDropHeadings = lines.contains { firstMatch(dropLabelRegex, in: $0) != nil }

        if hasDropHeadings {
            // Spark layout: each customer address sits a few lines under a "Drop-off" heading,
            // and the store address sits under the store name. Anything else is ignored, so an
            // address whose heading is scrolled off-screen is simply picked up on another frame.
            let addressLines = Set(found.map(\.index))
            for f in found {
                var role = 0   // 1 = drop, 2 = store
                if brandLines.contains(f.index) { role = 2 }
                var j = f.index - 1
                while role == 0 && j >= 0 && j >= f.index - 5 {
                    let l = lines[j].lowercased()
                    if firstMatch(dropLabelRegex, in: lines[j]) != nil { role = 1 }
                    else if brandLines.contains(j) || l == "shopping" || l.hasPrefix("pickup") || l.hasPrefix("pick up") { role = 2 }
                    else if addressLines.contains(j) || consumed.contains(j) { break }
                    j -= 1
                }
                if role == 1 { dropList.append(f.text) }
                else if role == 2 && storeAddress == nil { storeAddress = f.text }
            }
        } else {
            // City-only fallback ("Westland, MI 48185") when no street addresses were readable.
            var approxOnly = false
            if found.isEmpty {
                for (i, line) in lines.enumerated() where firstMatch(cityLineRegex, in: line) != nil {
                    found.append((index: i, text: line)); approxOnly = true
                }
            }
            // The store's own address is right after the brand name and not labelled as a drop.
            if let bi = brandLineIndex, !approxOnly,
               let idx = found.firstIndex(where: { $0.index >= bi && $0.index <= bi + 2 }) {
                let f = found[idx]
                let labelledDrop = firstMatch(dropWords, in: lines[f.index]) != nil ||
                    (f.index > 0 && f.index - 1 != bi && firstMatch(dropWords, in: lines[f.index - 1]) != nil)
                if !labelledDrop && (found.count > 1 || f.index == bi) {
                    storeAddress = f.text
                    found.remove(at: idx)
                }
            }
            dropList = found.map(\.text)
        }

        // De-duplicate drops (same house number + street, however the reader spelled it).
        var seen = Set<String>()
        var drops: [String] = []
        for d in dropList where seen.insert(dropKey(d)).inserted { drops.append(d) }

        // Total drops as Spark states it: "2 drop-offs", or "3 stops" (which includes the store).
        var totals = matches(dropCountRegex, in: all).compactMap { Int($0[1] ?? "") }
        totals += matches(stopsRegex, in: all).compactMap { Int($0[1] ?? "") }.map { $0 - 1 }
        let expected = totals.filter { $0 > 0 && $0 <= 20 }.max()
        let headingCount = lines.filter { firstMatch(dropLabelRegex, in: $0) != nil }.count
        let countHint = [expected ?? 0, headingCount].max().flatMap { $0 > 0 ? $0 : nil }

        guard !drops.isEmpty || (countHint ?? 0) > 0 else { return nil }

        let sawShopping = firstMatch(shopAndDeliverRegex, in: all) != nil
        let kind: OfferKind = sawShopping ? .shopAndDeliver : .curbside

        return ParsedOffer(kind: kind,
                           brand: brand,
                           storeAddress: storeAddress,
                           dropAddresses: drops,
                           dropCountHint: countHint,
                           shopMinutes: sawShopping ? shopMinutes(lines) : nil,
                           pay: pays.filter { $0 < 1000 }.max(),
                           items: matches(itemsRegex, in: all).compactMap { Int($0[1] ?? "") }.max(),
                           expectedDrops: expected,
                           hasOfferButtons: firstMatch(acceptRegex, in: all) != nil && firstMatch(rejectRegex, in: all) != nil,
                           sawShopping: sawShopping,
                           sawCurbside: firstMatch(curbsideRegex, in: all) != nil)
    }

    /// Finds Spark's estimated shopping time ("32 mins estimated shopping time").
    /// Ignores "arrive within 25 mins" and distances.
    static func shopMinutes(_ lines: [String]) -> Double? {
        let lower = lines.map { $0.lowercased() }
        func usable(_ i: Int) -> Double? {
            guard i >= 0, i < lines.count else { return nil }
            let l = lower[i]
            if l.contains("arrive") || l.contains("within") || l.contains("mile") || l.contains("drive") { return nil }
            return duration(in: lines[i])
        }
        let strong = lower.indices.filter {
            let l = lower[$0]
            return l.contains("shopping time") || l.contains("shop time") || (l.contains("est") && l.contains("shop"))
        }
        for i in strong {
            if let d = usable(i) ?? usable(i + 1) ?? usable(i - 1) { return d }
        }
        let weak = lower.indices.filter { lower[$0].contains("shop") && !lower[$0].contains("deliver") && !strong.contains($0) }
        for i in weak {
            if let d = usable(i) ?? usable(i + 1) { return d }
        }
        return nil
    }

    /// "1 hr 5 min" -> 65, "45 min" -> 45, "1.5 hrs" -> 90.
    static func duration(in s: String) -> Double? {
        let h = firstMatch(hoursRegex, in: s).flatMap { $0[1] }.flatMap { Double($0) }
        let m = firstMatch(minutesRegex, in: s).flatMap { $0[1] }.flatMap { Double($0) }
        if h == nil && m == nil { return nil }
        return (h ?? 0) * 60 + (m ?? 0)
    }

    /// "2900 Brush St, Detroit, MI" -> "Brush St"
    static func shortStreet(_ address: String) -> String {
        let first = address.split(separator: ",").first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? address
        var words = first.split(separator: " ").map(String.init)
        if words.count > 1, words[0].first?.isNumber == true { words.removeFirst() }
        let s = words.joined(separator: " ")
        return s == s.uppercased() ? s.capitalized : s
    }

    /// "2900 Brush St, Apt 139, Detroit" and "2900 BRUSH STREET" -> "2900 brus".
    /// House number + start of the street name, so small reading differences still match.
    static func dropKey(_ address: String) -> String {
        let first = address.split(separator: ",").first.map(String.init) ?? address
        var tokens = normalize(first).split(separator: " ").map(String.init)
        guard !tokens.isEmpty else { return normalize(address) }
        let number = tokens[0].first?.isNumber == true ? tokens.removeFirst() : ""
        let directions: Set<String> = ["n", "s", "e", "w", "ne", "nw", "se", "sw", "north", "south", "east", "west"]
        let name = tokens.first { !directions.contains($0) } ?? tokens.first ?? ""
        return number + " " + String(name.prefix(4))
    }

    /// Two drop keys are the same address if one character of the house number or street was misread.
    static func sameDrop(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let pa = a.split(separator: " ", maxSplits: 1).map(String.init)
        let pb = b.split(separator: " ", maxSplits: 1).map(String.init)
        guard pa.count == 2, pb.count == 2 else { return false }
        if pa[0] == pb[0] { return editDistance(pa[1], pb[1]) <= 1 }
        if pa[1] == pb[1] { return pa[0].count == pb[0].count && editDistance(pa[0], pb[0]) <= 1 }
        return false
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var prev = Array(0...y.count)
        for i in 1...x.count {
            var cur = [i] + Array(repeating: 0, count: y.count)
            for j in 1...y.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[y.count]
    }

    static func normalize(_ s: String) -> String {
        s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    // MARK: Regex helpers

    private static func re(_ p: String) -> NSRegularExpression {
        // Patterns are constants; a bad one is a programming error caught on first launch.
        try! NSRegularExpression(pattern: p, options: [.caseInsensitive, .anchorsMatchLines])
    }

    private static func groups(_ m: NSTextCheckingResult, _ s: String) -> [String?] {
        (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            guard r.location != NSNotFound, let rr = Range(r, in: s) else { return nil }
            return String(s[rr])
        }
    }

    static func firstMatch(_ rx: NSRegularExpression, in s: String) -> [String?]? {
        guard let m = rx.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return groups(m, s)
    }

    static func matches(_ rx: NSRegularExpression, in s: String) -> [[String?]] {
        rx.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { groups($0, s) }
    }

    static func replace(_ rx: NSRegularExpression, in s: String, with t: String) -> String {
        rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: t)
    }
}
