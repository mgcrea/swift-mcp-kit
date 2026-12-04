#if os(macOS)
  import Foundation

  /// Why an agent's path was not read or written. Each case is one check of
  /// `MCPSandboxScope`; folders are named as paths an agent can give back (`~/Recherches`).
  public enum MCPSandboxRefusal: Error, Sendable, Hashable {
    /// No folder granted, or none that still resolves.
    case noFolder
    /// A folder the app may read but not write in: a read-only grant, or one the system will
    /// not let it write.
    case notWritable(folder: String)
    /// Neither absolute nor starting `~/`, or holding a control character.
    case notAPath
    /// A name the app does not write: ending in `/`, `.`, `..`, hidden, or refused by the
    /// app's own rule (an extension, say).
    case badName
    /// Outside every granted folder, as written, once its links are resolved, or where the
    /// file opened is.
    case outside(folders: [String])
    /// Inside a granted folder as written, and no file there; that folder.
    case notFound(folder: String)
    /// The folder a file is to be written in does not exist, or is not a folder; the granted
    /// folder its path names.
    case noParent(folder: String)
    /// A folder, a pipe, a device: not a regular file.
    case notAFile
    /// Over the most the app reads of a file, in bytes.
    case tooLarge(limit: Int)
    /// Something is there already, and was not to be replaced, or is no plain file.
    case exists
    /// The system's reason the path or the file could not be read.
    case unreadable(String)
    /// The system's reason the file could not be written.
    case failed(name: String, reason: String)

    /// The sentence an agent reads, in English, about `path` as it gave it. It names the app
    /// and where the person grants a folder, so the agent can say what to do; it is part of
    /// the security surface, as the kit's "Allow writes" refusal is. An app that words its
    /// refusals its own way switches over the cases instead.
    public func sentence(for path: String, _ wording: MCPSandboxWording) -> String {
      let file = (path as NSString).lastPathComponent
      let app = wording.app
      switch self {
      case .noFolder:
        return "No folder is \(wording.purpose). Ask the person to add one in \(app)'s "
          + "\(wording.settings)."
      case .notWritable(let folder):
        return "\(app) may not write in \(folder), a folder \(wording.purpose)."
      case .notAPath:
        return "\"\(path)\" is not a full path: give one starting with / or ~/."
      case .badName:
        return "\"\(file)\" is not a file name \(app) writes."
      case .outside(let folders) where folders.count == 1:
        return "\"\(path)\" is outside \(folders[0]), the folder \(wording.purpose): use a path "
          + "inside it, or ask the person to add another in \(app)'s \(wording.settings)."
      case .outside(let folders):
        return "\"\(path)\" is outside the folders \(wording.purpose), "
          + "\(folders.joined(separator: ", ")): use a path inside one of them, or ask the "
          + "person to add another in \(app)'s \(wording.settings)."
      case .notFound(let folder):
        return "\"\(file)\" was not found in \(folder), a folder \(wording.purpose)."
      case .noParent(let folder):
        return "The folder \"\(path)\" goes in does not exist: write in \(folder) or a folder "
          + "already inside it."
      case .notAFile:
        return "\"\(file)\" is not a file."
      case .tooLarge(let limit):
        let size = ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .binary)
        return "\"\(file)\" is too large: \(app) reads at most \(size) of it."
      case .exists:
        return "\"\(path)\" is there already"
          + (wording.replaceHint.map { ": \($0)." } ?? ": give another name.")
      case .unreadable(let reason):
        return "\(app) could not read \"\(file)\": \(reason)."
      case .failed(let name, let reason):
        return "\(app) could not write \"\(name)\": \(reason)."
      }
    }
  }

  /// A write refused, and which of its files it was about: the path as the agent gave it.
  public struct MCPSandboxWriteRefusal: Error, Sendable, Hashable {
    public let refusal: MCPSandboxRefusal
    public let path: String

    public init(refusal: MCPSandboxRefusal, path: String) {
      self.refusal = refusal
      self.path = path
    }

    public func sentence(_ wording: MCPSandboxWording) -> String {
      refusal.sentence(for: path, wording)
    }
  }

  /// What a refusal's sentence says of the app and the grant.
  public struct MCPSandboxWording: Sendable, Hashable {
    /// The app's name: "Calque".
    public var app: String
    /// What the grant is, after "No folder is" and "the folder": "granted for exports",
    /// "agents may read".
    public var purpose: String
    /// Where the person adds a folder, after "in Calque's": "Settings › MCP Server › Exports".
    public var settings: String
    /// What to do when a file is there already, when the tool can replace it: "pass
    /// overwrite true to replace it, or give another name".
    public var replaceHint: String?

    public init(app: String, purpose: String, settings: String, replaceHint: String? = nil) {
      self.app = app
      self.purpose = purpose
      self.settings = settings
      self.replaceHint = replaceHint
    }
  }
#endif
