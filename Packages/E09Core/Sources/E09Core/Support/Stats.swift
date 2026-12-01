import Foundation

// MARK: - Descriptive statistics

/// Small statistics helpers used by every experiment report.
///
/// Values are plain `Double`s; the caller decides the unit (seconds, packets per second, KB/s).
public enum Stats {

    /// Nearest-rank percentile.
    ///
    /// - Parameters:
    ///   - values: samples in any order.
    ///   - p: fraction in `0...1` (0.5 is the median, 0.95 the 95th percentile).
    /// - Returns: the sample at that rank, or `nil` for an empty array.
    public static func percentile(_ values: [Double], _ p: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let index = min(sorted.count - 1, max(0, Int((p * Double(sorted.count)).rounded(.up)) - 1))
        return sorted[index]
    }

    /// Count, min, median, 95th percentile and max as a JSON-friendly dictionary.
    /// Empty input gives `["count": 0]`.
    public static func summary(_ values: [Double]) -> [String: Any] {
        guard let minimum = values.min(), let maximum = values.max() else { return ["count": 0] }
        return [
            "count": values.count,
            "min": minimum,
            "median": percentile(values, 0.5) ?? minimum,
            "p95": percentile(values, 0.95) ?? maximum,
            "max": maximum,
        ]
    }
}
