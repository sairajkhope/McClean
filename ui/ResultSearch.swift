import Darwin
import Foundation

// One temporary index per active report. Store only UTF-8 bytes and offsets.
// Rows past the budget still participate, but are folded on demand.
struct ResultSearch {
  private var keys = [UInt8]()
  private var ends = [Int32]()
  private var last = ""
  private var hits = [Int]()
  private let budget: Int

  init(budget: Int = 4 * 1024 * 1024) { self.budget = budget }

  static func fold(_ input: String) -> String {
    if input.utf8.allSatisfy({ $0 < 128 }) { return input.lowercased() }
    return input.folding(
      options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive],
      locale: nil)
  }

  private static func key(_ row: Item) -> String { fold(row.path + "\n" + row.kind) }

  private mutating func index(_ rows: [Item]) {
    for row in rows {
      let text = Self.key(row)
      guard keys.count + text.utf8.count + (ends.count + 1) * 4 <= budget else { break }
      keys.append(contentsOf: text.utf8)
      ends.append(Int32(keys.count))
    }
  }

  mutating func matching(_ rows: [Item], _ query: String) -> [Int] {
    let search = Self.fold(query).trimmingCharacters(in: .whitespacesAndNewlines)
    if search == last && !last.isEmpty { return hits }
    if ends.isEmpty { index(rows) }
    let terms = search.split(whereSeparator: \.isWhitespace).map { Array($0.utf8) }
    let narrowing = !last.isEmpty && search.utf8.starts(with: last.utf8)
    let offsets = ends
    let found = keys.withUnsafeBufferPointer { buffer in
      func matches(_ i: Int) -> Bool {
        if i >= offsets.count {
          let text = Self.key(rows[i])
          return terms.allSatisfy { text.utf8.firstRange(of: $0) != nil }
        }
        let start = i == 0 ? 0 : Int(offsets[i - 1])
        let length = Int(offsets[i]) - start
        return terms.allSatisfy { term in
          term.withUnsafeBufferPointer {
            memmem(buffer.baseAddress! + start, length, $0.baseAddress!, $0.count) != nil
          }
        }
      }
      return narrowing ? hits.filter(matches) : rows.indices.filter(matches)
    }
    last = search
    hits = found
    return found
  }
}
