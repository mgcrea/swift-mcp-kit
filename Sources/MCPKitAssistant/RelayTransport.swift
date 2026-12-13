import Foundation
import MCPKit

/// How a turn reaches the model. The live one posts to the relay; tests hand in their own.
public protocol RelayTransport: Sendable {
  func turn(_ request: RelayTurnRequest) -> AsyncThrowingStream<RelayEvent, any Error>
}

/// The relay over HTTPS: `POST <base>/v1/turn`, answered with server-sent events.
///
/// The credential is the app's proof of a subscription (a StoreKit signed transaction),
/// asked for on every turn so a renewal is picked up without a relaunch.
public struct HTTPRelayTransport: RelayTransport {
  public var baseURL: URL
  public var credential: @Sendable () async throws -> String
  public var session: URLSession
  /// The app's version, build and system, sent with each turn for the relay's records.
  public var client: RelayClient

  public init(
    baseURL: URL, session: URLSession = .shared, client: RelayClient = .current,
    credential: @escaping @Sendable () async throws -> String
  ) {
    self.baseURL = baseURL
    self.session = session
    self.client = client
    self.credential = credential
  }

  public func turn(_ request: RelayTurnRequest) -> AsyncThrowingStream<RelayEvent, any Error> {
    AsyncThrowingStream { continuation in
      let task = Task {
        do {
          var urlRequest = URLRequest(url: baseURL.appending(path: "v1/turn"))
          urlRequest.httpMethod = "POST"
          urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
          urlRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
          urlRequest.setValue(
            "Bearer \(try await credential())", forHTTPHeaderField: "Authorization")
          for (field, value) in client.headers {
            urlRequest.setValue(value, forHTTPHeaderField: field)
          }
          urlRequest.httpBody = try JSONEncoder().encode(request)
          urlRequest.timeoutInterval = 300

          let (bytes, response) = try await session.bytes(for: urlRequest)
          let status = (response as? HTTPURLResponse)?.statusCode ?? 0
          var parser = ServerSentEvents()
          for try await line in bytes.lines {
            for data in parser.consume(line) {
              if let event = Self.event(data) { continuation.yield(event) }
            }
          }
          for data in parser.finish() {
            if let event = Self.event(data) { continuation.yield(event) }
          }
          if !(200..<300).contains(status), parser.sawData == false {
            continuation.yield(
              .error(RelayError(code: .unavailable, message: "The assistant answered \(status).")))
          }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  static func event(_ data: String) -> RelayEvent? {
    guard let json = try? JSONDecoder().decode(JSONValue.self, from: Data(data.utf8)) else {
      return nil
    }
    return RelayEvent(json: json)
  }
}

/// The data of server-sent events, read a line at a time. The relay writes each event's data
/// on a single `data:` line, so every such line is one event; `URLSession`'s `lines` drops
/// the blank lines between events, which therefore carry nothing to wait for.
struct ServerSentEvents {
  private(set) var sawData = false

  mutating func consume(_ line: String) -> [String] {
    guard line.hasPrefix("data:") else { return [] }
    sawData = true
    var data = line.dropFirst(5)
    if data.first == " " { data = data.dropFirst() }
    return [String(data)]
  }

  mutating func finish() -> [String] { [] }
}
