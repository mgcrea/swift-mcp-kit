import MCPKit

/// The answers the assistant offers to a question it asked, which the panel draws as buttons
/// or as boxes to tick. The question itself is the text of the conversation's last reply.
public struct AssistantQuestion: Sendable, Equatable {
  /// One answer. Its label is its identity: no two options of a question share one.
  public struct Option: Sendable, Equatable, Identifiable {
    /// What the button says, and what is sent when it is chosen.
    public let label: String
    /// What tells this option from the others, when the label alone does not.
    public let detail: String?
    /// Ticked to begin with. Always false in a question that takes one answer.
    public let isSelected: Bool

    public var id: String { label }
  }

  public let options: [Option]
  /// Whether several options may be ticked, or none, rather than one chosen.
  public let allowsSeveral: Bool

  /// The options as a Markdown list: what the person reads back once the buttons are gone, and
  /// what the model reads of them.
  var list: String { Self.list(options) }

  /// What the model reads after the question it asked. It names the tool, because the call
  /// itself is not kept: an earlier question that read as plain text with a list under it
  /// would teach the model to write the next one that way, without buttons.
  var record: String {
    let how = allowsSeveral ? "to tick, any number of them" : "to choose one"
    return "[Asked with \(AssistantSession.askSkillName), these options shown \(how):]\n\(list)"
  }

  /// The message that answers with `labels`, in the options' order whatever theirs, or nil when
  /// they are no answer to this question.
  func answer(_ labels: [String]) -> String? {
    let chosen = Set(labels)
    guard chosen.isSubset(of: options.map(\.label)) else { return nil }
    let ticked = options.map(\.label).filter(chosen.contains)
    if ticked.count == 1 { return ticked[0] }
    guard allowsSeveral else { return nil }
    if ticked.isEmpty { return localized("None of these") }
    return ticked.map { "- \($0)" }.joined(separator: "\n")
  }

  static func list(_ options: [Option]) -> String {
    options.map { option in
      "- " + [option.label, option.detail].compactMap { $0 }.joined(separator: ": ")
    }
    .joined(separator: "\n")
  }
}

extension AssistantQuestion {
  /// More buttons than this are a list to read, not a choice to make.
  static let mostOptions = 12

  /// What the options of a call to `ask_skill_question` come to.
  enum Offer: Equatable {
    /// None that can be drawn: the question is asked on its own.
    case none
    case buttons(AssistantQuestion)
    /// Options that buttons cannot carry, for the question's own text: none may be left out
    /// without a word, as the one left out may be the answer.
    case text(String)
  }

  /// Reads the options a model gave. Whatever is wrong with them, the question is still asked:
  /// one that is no option, or that repeats another, is dropped.
  static func offer(from input: JSONValue) -> Offer {
    let allowsSeveral = input["multiple"]?.boolValue ?? false
    var options: [Option] = []
    var hasNamesakes = false
    for value in input["options"]?.arrayValue ?? [] {
      guard let label = line(value["label"]) else { continue }
      let detail = line(value["detail"])
      if let same = options.first(where: { $0.label == label }) {
        if same.detail == detail { continue }
        hasNamesakes = true
      }
      options.append(
        Option(
          label: label, detail: detail,
          isSelected: allowsSeveral && value["selected"]?.boolValue == true))
    }
    guard !options.isEmpty else { return .none }
    // One to tick is a choice, taken or left. One to choose is none: it is read in the text, as
    // dropping it would hide what the question is about.
    guard options.count > 1 || allowsSeveral else { return .text(list(options)) }
    // Two people of one name, told apart by their dates: a button's label is all the answer
    // says, so it could not say which. Read in the text, they can be answered in words.
    guard !hasNamesakes, options.count <= mostOptions else { return .text(list(options)) }
    return .buttons(AssistantQuestion(options: options, allowsSeveral: allowsSeveral))
  }

  /// A string on one line, or nil when there is nothing in it: an answer of several labels has
  /// one a line.
  private static func line(_ value: JSONValue?) -> String? {
    let words = (value?.stringValue ?? "").split(whereSeparator: \.isWhitespace)
    return words.isEmpty ? nil : words.joined(separator: " ")
  }
}
