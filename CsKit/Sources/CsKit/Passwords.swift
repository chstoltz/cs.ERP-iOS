import Foundation

/// Kennwörter nach Vorgabe, wie in cs.ERP, cs.Client und cs.ERP (Android); sie entstehen auf dem Gerät und gehen nie an den Server.
public struct PasswordRule: Hashable, Sendable {
    public var length = 16, digits = 3, marks = 2
    public var lower = true, upper = true
    /// Verwechselbare Zeichen (0 und O, 1, l und I) weglassen
    public var clear = true
    public var allowed = "!#$%&*+-=?@_"
    public var count = 5
    public init(length: Int = 16, digits: Int = 3, marks: Int = 2, lower: Bool = true, upper: Bool = true, clear: Bool = true) {
        self.length = length; self.digits = digits; self.marks = marks; self.lower = lower; self.upper = upper; self.clear = clear
    }

    private func pick(_ t: String) -> [Character] {
        var seen = Set<Character>()
        return t.filter { (!clear || !"0O1lI|".contains($0)) && seen.insert($0).inserted }.map { $0 }
    }
    private var lowers: [Character] { lower ? pick("abcdefghijklmnopqrstuvwxyz") : [] }
    private var uppers: [Character] { upper ? pick("ABCDEFGHIJKLMNOPQRSTUVWXYZ") : [] }
    private var numbers: [Character] { pick("0123456789") }
    private var signs: [Character] { let s = pick(allowed); return s.isEmpty ? Array("!#$%&*+-=?@_") : s }
    private var size: Int { min(128, max(min(max(length, 4), 128), digits + marks + (lower ? 1 : 0) + (upper ? 1 : 0))) }

    public func make() -> String {
        var random = SystemRandomNumberGenerator()                               // vom System, für Schlüssel geeignet
        var rest = lowers + uppers
        if rest.isEmpty { rest = (digits > 0 || marks == 0 ? numbers : []) + (marks > 0 ? signs : []) }   // ohne Buchstaben füllen Ziffern und Sonderzeichen auf
        var out: [Character] = []
        for (from, n) in [(lowers, 1), (uppers, 1), (numbers, digits), (signs, marks), (rest, size)] {
            for _ in 0..<n where out.count < size { if let c = from.randomElement(using: &random) { out.append(c) } }
        }
        out.shuffle(using: &random)
        return String(out)
    }

    public var bits: Int {
        let pool = lowers.count + uppers.count + (digits > 0 ? numbers.count : 0) + (marks > 0 ? signs.count : 0)
        return Int((Double(size) * log2(Double(max(pool, 2)))).rounded())
    }
}
