import Foundation
import MCPKit

/// When an agent last reached the server, and when one was last turned away for its token.
///
/// Not a connection: each request stands alone over loopback HTTP, so there is no session to
/// call connected. When the last request came is the honest version of it. Fed from the
/// listener's `AuditSink`, which runs on a connection's thread; the app hops to wherever its
/// copy lives before calling `record`.
public struct MCPActivity: Equatable, Sendable {
  public var lastServed: Date?
  public var lastTurnedAway: Date?
  /// The tool the last served request called, from the audit entry's `name`: a name, never an
  /// argument. App-wide, as the listener is: it says what an agent last did, not where.
  public var lastTool: String?
  /// The name the last served client gave of itself (`AuditEntry.declaredClient`): "claude-code",
  /// say. Self-reported, so for display only. A client of the handshake era says it once, in
  /// `initialize`, and not with each call, so a request that names nobody leaves it as it was.
  public var lastClient: String?

  public init(
    lastServed: Date? = nil, lastTurnedAway: Date? = nil, lastTool: String? = nil,
    lastClient: String? = nil
  ) {
    self.lastServed = lastServed
    self.lastTurnedAway = lastTurnedAway
    self.lastTool = lastTool
    self.lastClient = lastClient
  }

  public enum Kind: Equatable, Sendable {
    /// Past the token, whatever became of it: an agent holding the right one asked.
    case served
    /// No token, or not the current one: a client set up before a Regenerate.
    case turnedAway

    /// `nil` for a refusal that says nothing about anybody's setup: a web page knocking with
    /// its own Origin, a wrong path or method.
    public init?(_ outcome: AuditOutcome) {
      switch outcome {
      case .refused(httpStatus: 401): self = .turnedAway
      case .refused: return nil
      case .served, .accepted, .toolError, .writeGateRefused, .unknownTool, .protocolError:
        self = .served
      }
    }
  }

  public mutating func record(_ kind: Kind, at date: Date) {
    switch kind {
    case .served: lastServed = date
    case .turnedAway: lastTurnedAway = date
    }
  }

  /// Records one audit line: its kind, and the tool it called when it called one. A request
  /// that called none (a listing, a handshake) leaves the last tool as it was, since "the
  /// agent listed the tools" says less than the tool it called before.
  public mutating func record(_ entry: AuditEntry, at date: Date) {
    guard let kind = Kind(entry.outcome) else { return }
    record(kind, at: date)
    if kind == .served, entry.method == "tools/call", let name = entry.name {
      lastTool = name
    }
    if kind == .served, let client = entry.declaredClient, !client.isEmpty {
      lastClient = client
    }
  }
}

/// What an app shows of its server at a glance: from its switch, whether the server is
/// available at all (a purchase, a platform), the listener, and what it heard.
public enum MCPStatus: Equatable, Sendable {
  /// The app does not offer the server here: not bought, say.
  case unavailable
  case off
  /// Switched on, and not bound yet.
  case starting
  case listening(port: Int)
  /// A request served within `workingWindow`.
  case working(port: Int)
  /// The latest request with a token was turned away for it, and none was served since.
  case turnedAway(port: Int)
  case failed(String)

  /// Long enough to span an agent thinking between two calls.
  public static let workingWindow: TimeInterval = 60

  public init(
    isAvailable: Bool, isEnabled: Bool, state: LoopbackListener.State, activity: MCPActivity,
    now: Date
  ) {
    guard isAvailable else {
      self = .unavailable
      return
    }
    guard isEnabled else {
      self = .off
      return
    }
    switch state {
    case .stopped:
      self = .starting
    case .failed(let message):
      self = .failed(message)
    case .running(let port):
      if let refused = activity.lastTurnedAway,
        activity.lastServed.map({ $0 < refused }) ?? true
      {
        self = .turnedAway(port: port)
      } else if let served = activity.lastServed,
        now.timeIntervalSince(served) <= Self.workingWindow
      {
        self = .working(port: port)
      } else {
        self = .listening(port: port)
      }
    }
  }

  public var isWorking: Bool {
    if case .working = self { return true }
    return false
  }
}
