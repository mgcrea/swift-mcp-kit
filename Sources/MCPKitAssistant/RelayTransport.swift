import Foundation
import MCPKit

/// How a turn reaches the model. The live one posts to the relay; tests hand in their own.
public protocol RelayTransport: Sendable {
  func turn(_ request: RelayTurnRequest) -> AsyncThrowingStream<RelayEvent, any Error>
  /// The app's skills, fetched once per conversation.
  func skills() async throws -> AssistantSkillCatalog
  /// Stores a picture on the relay for the model to fetch, and answers its address.
  func upload(image: Data, mimeType: String) async throws -> URL
  /// Tells the relay how a task ended, as the app judged it. Saying the same again is safe.
  func reportTaskOutcome(_ report: RelayTaskOutcomeReport) async throws
}

extension RelayTransport {
  public func skills() async throws -> AssistantSkillCatalog { .empty }

  public func upload(image: Data, mimeType: String) async throws -> URL {
    throw RelayError(code: .unavailable, message: "This relay does not keep pictures.")
  }

  public func reportTaskOutcome(_ report: RelayTaskOutcomeReport) async throws {
    throw RelayError(code: .unavailable, message: "This relay does not track tasks.")
  }
}

/// The relay over HTTPS: `POST <base>/v1/turn`, answered with server-sent events.
///
/// The credential is the app's proof of a subscription (a StoreKit signed transaction),
/// asked for on every turn so a renewal is picked up without a relaunch.
public struct HTTPRelayTransport: RelayTransport {
  public var baseURL: URL
  /// The app as the relay knows it, for its skills and pictures. Empty: no skills, no uploads.
  public var app: String
  public var credential: @Sendable () async throws -> String
  public var session: URLSession
  /// The app's version, build and system, sent with each turn for the relay's records.
  public var client: RelayClient

  /// The last catalog and its ETag, so a conversation's fetch is usually a 304.
  private let skillCache = SkillCache()

  public init(
    baseURL: URL, app: String = "", session: URLSession = .shared,
    client: RelayClient = .current, credential: @escaping @Sendable () async throws -> String
  ) {
    self.baseURL = baseURL
    self.app = app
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
          let http = response as? HTTPURLResponse
          let status = http?.statusCode ?? 0
          // The turn's id and attempt first, for a task's accounting: a refusal names one
          // too, but never settles, so only an admitted turn's is passed on.
          if (200..<300).contains(status),
            let info = RelayTurnInfo(headers: { http?.value(forHTTPHeaderField: $0) })
          {
            continuation.yield(.turnStarted(info))
          }
          var parser = ServerSentEvents()
          // A refusal that is not an event (`{"error":…}`) is read whole once it ended.
          var refusal = ""
          for try await line in bytes.lines {
            for data in parser.consume(line) {
              if let event = Self.event(data) { continuation.yield(Self.received(event, status)) }
            }
            if !(200..<300).contains(status), refusal.utf8.count < 16_384 {
              refusal += line + "\n"
            }
          }
          for data in parser.finish() {
            if let event = Self.event(data) { continuation.yield(Self.received(event, status)) }
          }
          if !(200..<300).contains(status), parser.sawData == false {
            do {
              try Self.check(http, Data(refusal.utf8))
            } catch let error as RelayError {
              continuation.yield(.error(error))
            }
          }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  public func skills() async throws -> AssistantSkillCatalog {
    guard !app.isEmpty else { return .empty }
    var urlRequest = try await request(path: "v1/skills", method: "GET")
    // The first answer waits on this: a relay that does not answer soon means no skills.
    urlRequest.timeoutInterval = 10
    let cached = await skillCache.value
    if let cached { urlRequest.setValue(cached.etag, forHTTPHeaderField: "If-None-Match") }
    let (data, response) = try await session.data(for: urlRequest)
    let http = response as? HTTPURLResponse
    if http?.statusCode == 304, let cached { return cached.catalog }
    try Self.check(http, data)
    let catalog = try JSONDecoder().decode(AssistantSkillCatalog.self, from: data)
    if let etag = http?.value(forHTTPHeaderField: "ETag") {
      await skillCache.store(etag: etag, catalog: catalog)
    }
    return catalog
  }

  public func upload(image: Data, mimeType: String) async throws -> URL {
    guard !app.isEmpty else { throw RelayError(code: .unavailable, message: "No app named.") }
    var urlRequest = try await request(path: "v1/images", method: "PUT")
    urlRequest.setValue(mimeType, forHTTPHeaderField: "Content-Type")
    urlRequest.timeoutInterval = 60
    let (data, response) = try await session.upload(for: urlRequest, from: image)
    try Self.check(response as? HTTPURLResponse, data)
    struct Uploaded: Decodable { var url: URL }
    return try JSONDecoder().decode(Uploaded.self, from: data).url
  }

  public func reportTaskOutcome(_ report: RelayTaskOutcomeReport) async throws {
    var urlRequest = try await request(path: "v1/tasks/outcome", method: "POST", query: false)
    urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
    urlRequest.timeoutInterval = 30
    urlRequest.httpBody = try JSONEncoder().encode(report)
    let (data, response) = try await session.data(for: urlRequest)
    try Self.check(response as? HTTPURLResponse, data)
  }

  private func request(path: String, method: String, query: Bool = true) async throws
    -> URLRequest
  {
    var url = baseURL.appending(path: path)
    if query { url.append(queryItems: [URLQueryItem(name: "app", value: app)]) }
    var urlRequest = URLRequest(url: url)
    urlRequest.httpMethod = method
    urlRequest.setValue("Bearer \(try await credential())", forHTTPHeaderField: "Authorization")
    for (field, value) in client.headers {
      urlRequest.setValue(value, forHTTPHeaderField: field)
    }
    return urlRequest
  }

  /// Throws the relay's own error for a status outside 2xx. The relay writes its refusals as
  /// one server-sent event on every route, `data: {"type":"error",…}`, except a task outcome's
  /// conflict, which is JSON: `{"error":"task_conflict","message":…}`.
  static func check(_ response: HTTPURLResponse?, _ data: Data) throws {
    let status = response?.statusCode ?? 0
    guard !(200..<300).contains(status) else { return }
    if let json = try? JSONDecoder().decode(JSONValue.self, from: data),
      let code = json["error"]?.stringValue
    {
      throw busy(
        RelayError(
          code: RelayError.Code(rawValue: code) ?? .unavailable,
          message: json["message"]?.stringValue ?? "The assistant answered \(status)."),
        status)
    }
    var parser = ServerSentEvents()
    let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
    for line in lines {
      for event in parser.consume(String(line)) {
        if case .error(let error) = Self.event(event) { throw busy(error, status) }
      }
    }
    throw RelayError(code: .unavailable, message: "The assistant answered \(status).")
  }

  /// An event as the session gets it: a refusal under 429 read as `busy` reads it.
  static func received(_ event: RelayEvent, _ status: Int) -> RelayEvent {
    guard case .error(let error) = event else { return event }
    return .error(busy(error, status))
  }

  /// A 429 is the relay asking to wait (a trial answers two questions at a time), whatever
  /// code it names: `unavailable`, which the session never asks again and the panel shows
  /// in the relay's own words, rather than a code whose card would say something else (an
  /// allowance used up) or that the session would ask again on (`harder_exhausted`).
  static func busy(_ error: RelayError, _ status: Int) -> RelayError {
    guard status == 429 else { return error }
    return RelayError(code: .unavailable, message: error.message)
  }

  static func event(_ data: String) -> RelayEvent? {
    guard let json = try? JSONDecoder().decode(JSONValue.self, from: Data(data.utf8)) else {
      return nil
    }
    return RelayEvent(json: json)
  }
}

private actor SkillCache {
  private(set) var value: (etag: String, catalog: AssistantSkillCatalog)?

  func store(etag: String, catalog: AssistantSkillCatalog) { value = (etag, catalog) }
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
