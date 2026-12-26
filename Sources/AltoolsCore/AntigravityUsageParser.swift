import Foundation

/// Parses the JSON output of `agy usage --json` into normalized quota windows.
public enum AntigravityUsageParser {
  public struct Window: Equatable, Sendable {
    public var id: String
    public var name: String
    /// Percentage used in 0...100.
    public var usedPercent: Double
    public var resetsAt: Date?

    public init(id: String, name: String, usedPercent: Double, resetsAt: Date?) {
      self.id = id
      self.name = name
      self.usedPercent = usedPercent
      self.resetsAt = resetsAt
    }
  }

  public enum ParseResult: Equatable, Sendable {
    case ok([Window])
    case signedOut
    case noData(String)
    case failed(String)
  }

  public static func parse(_ data: Data) -> ParseResult {
    guard let raw = String(data: data, encoding: .utf8) else {
      return .failed("Invalid UTF-8 output from agy")
    }
    return parse(raw)
  }

  public static func parse(_ text: String) -> ParseResult {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return .failed("Empty output from agy") }

    let jsonString: String
    if let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}"), start <= end {
      jsonString = String(trimmed[start...end])
    } else {
      if isSignedOutMessage(trimmed) { return .signedOut }
      return .failed(trimmed)
    }

    guard let jsonData = jsonString.data(using: .utf8),
          let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
      if isSignedOutMessage(trimmed) { return .signedOut }
      return .failed("Invalid JSON from agy usage")
    }

    if let status = root["status"] as? String, status.uppercased() != "SUCCESS" {
      let detail = (root["error"] as? String)
        ?? (root["response"] as? String)
        ?? "agy usage failed (\(status))"
      if isSignedOutMessage(detail) { return .signedOut }
      return .failed(detail)
    }

    guard let command = root["command"] as? [String: Any],
          let dataObj = command["data"] as? [String: Any],
          let groups = dataObj["groups"] as? [[String: Any]] else {
      let response = (root["response"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      if isSignedOutMessage(response) { return .signedOut }
      return .noData(response.isEmpty ? "No quota data from agy" : response)
    }

    var windows: [Window] = []
    for group in groups {
      let groupName = group["name"] as? String ?? ""
      let groupShort = shortGroupName(groupName)
      guard let buckets = group["buckets"] as? [[String: Any]] else { continue }

      let ordered = buckets.enumerated().sorted { lhs, rhs in
        let lRank = windowSortRank(lhs.element["window"] as? String)
        let rRank = windowSortRank(rhs.element["window"] as? String)
        return lRank != rRank ? lRank < rRank : lhs.offset < rhs.offset
      }.map(\.element)

      for bucket in ordered {
        guard let remaining = (bucket["remaining_fraction"] as? NSNumber)?.doubleValue else { continue }
        let clamped = min(max(remaining, 0), 1)
        let usedPercent = (1.0 - clamped) * 100.0
        let windowShort = shortWindowName(
          window: bucket["window"] as? String,
          fallback: bucket["name"] as? String
        )
        let label = groupShort.isEmpty ? windowShort : "\(groupShort) · \(windowShort)"
        let id = (bucket["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? label
        let resetsAt = (bucket["reset_time"] as? String).flatMap(parseISODate)
        windows.append(Window(id: id, name: label, usedPercent: usedPercent, resetsAt: resetsAt))
      }
    }

    guard !windows.isEmpty else { return .noData("No quota windows in agy usage") }
    return .ok(windows)
  }

  private static func shortGroupName(_ name: String) -> String {
    let lower = name.lowercased()
    if lower.contains("gemini") { return "Gemini" }
    if lower.contains("claude") && lower.contains("gpt") { return "Claude/GPT" }
    let stripped = name.replacingOccurrences(
      of: #"\s+models$"#,
      with: "",
      options: [.regularExpression, .caseInsensitive]
    )
    return stripped.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func shortWindowName(window: String?, fallback: String?) -> String {
    switch (window ?? "").lowercased() {
    case "5h": return "5h"
    case "weekly", "week", "7d": return "week"
    case let other where !other.isEmpty: return other
    default: return (fallback ?? "Quota").trimmingCharacters(in: .whitespacesAndNewlines)
    }
  }

  private static func windowSortRank(_ window: String?) -> Int {
    switch (window ?? "").lowercased() {
    case "5h": return 0
    case "weekly", "week", "7d": return 1
    default: return 2
    }
  }

  private static func isSignedOutMessage(_ text: String) -> Bool {
    let lower = text.lowercased()
    return lower.contains("not logged in")
      || lower.contains("not signed in")
      || lower.contains("sign in")
      || lower.contains("agy login")
      || lower.contains("unauthenticated")
      || lower.contains("unauthorized")
  }

  private static func parseISODate(_ string: String) -> Date? {
    let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return fractional.date(from: trimmed) ?? ISO8601DateFormatter().date(from: trimmed)
  }
}
