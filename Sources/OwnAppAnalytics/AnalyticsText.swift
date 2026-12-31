/// A name or a value written in the source code of the app.
///
/// It can only be made from a literal, so something the user typed, a place or a file name cannot be sent by mistake:
///
///     OwnAnalytics.logEvent("share", parameters: ["format": "gpx"])    // compiles
///     OwnAnalytics.logEvent("share", parameters: ["file": fileName])   // does not compile
///
/// To send one value among several, choose between literals: `isMetric ? "metric" : "imperial"`.
public struct AnalyticsText: Hashable, Sendable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByBooleanLiteral {
    let value: String

    // `StaticString` refuses interpolation, which `String` would accept.
    public init(stringLiteral value: StaticString) { self.value = value.description }
    public init(integerLiteral value: Int) { self.value = String(value) }
    public init(booleanLiteral value: Bool) { self.value = String(value) }

    /// `"true"` or `"false"`, the only values that may come from a variable.
    public init(_ flag: Bool) { value = String(flag) }

    /// Rule of the server for names (spec/README.md).
    var isName: Bool {
        guard let first = value.utf8.first, (97...122).contains(first), value.utf8.count <= 40 else { return false }
        return value.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }
    }

    /// Rule of the server for values.
    var isValue: Bool {
        (1...100).contains(value.unicodeScalars.count) && value.unicodeScalars.allSatisfy { $0.value >= 32 && $0.value != 127 }
    }
}
