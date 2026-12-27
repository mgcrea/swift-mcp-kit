import Foundation
import MCPKit
import Testing

@testable import MCPKitAssistant

struct RelayRequestTests {
  /// Two dictionaries of the same keys, filled in opposite orders, as a turn's are made again.
  @Test func aToolCallIsWrittenTheSameAtEveryTurn() throws {
    let keys = (0..<12).map { "key\($0)" }
    func body(_ keys: [String]) throws -> Data {
      var input: [String: JSONValue] = [:]
      for key in keys { input[key] = .object(["x": 1, "y": 2, "level": .string(key)]) }
      let call: JSONValue = .object([
        "type": "tool_use", "id": "call_1", "name": "calque_edit", "input": .object(input),
      ])
      return try RelayTurnRequest(
        app: "calque", system: "", tools: [],
        messages: [.object(["role": "assistant", "content": .array([call])])], effort: .standard
      ).body()
    }
    let first = try body(keys)
    for _ in 0..<10 {
      #expect(try body(keys) == first)
      #expect(try body(keys.reversed()) == first)
    }
    let text = String(decoding: first, as: UTF8.self)
    #expect(text.contains(#""id":"call_1","input":{"key0":{"level":"key0","x":1,"y":2},"key1":"#))
  }
}
