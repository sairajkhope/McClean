import Foundation

// Read-only, in-memory fixture. Compares the matching step, not SwiftUI layout.
@main struct SearchTiming {
  static func main() throws {
    let rows = (0..<32_768).map { i in
      Item(
        path: "/Projects/Example-\(i / 512)/build/file-\(i).obj", kind: "Builds",
        token: "", identity: "", bytes: 128, modified: 0, directory: false, complete: true,
        group: nil)
    }
    let queries = ["file-1", "file-12", "file-123", "file-1234"]
    let clock = ProcessInfo.processInfo
    var results = [String: [Double]]()
    for run in 0...9 {
      var index = ResultSearch()
      for (i, query) in queries.enumerated() {
        func time(_ label: String, _ work: () -> [Int]) -> [Int] {
          let start = clock.systemUptime
          let found = work()
          let ms = (clock.systemUptime - start) * 1000
          if run > 0 { results["\(label)_\(i)_ms", default: []].append(ms) }
          return found
        }
        let old = time("localized") {
          rows.indices.filter { rows[$0].path.localizedCaseInsensitiveContains(query) }
        }
        let new = time("indexed") { index.matching(rows, query) }
        precondition(old == new && !new.isEmpty)
      }
    }
    let data = try JSONSerialization.data(withJSONObject: results, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
  }
}
