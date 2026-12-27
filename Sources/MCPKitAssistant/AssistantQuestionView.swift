import MCPKitSymbols
import SwiftUI

/// The open question's options, under the reply that asks it: buttons that answer at once, or
/// boxes to tick and a button that sends them.
struct QuestionChoices: View {
  let question: AssistantQuestion
  @Binding var ticked: Set<String>
  let answer: ([String]) -> Void

  /// From this many boxes on, ticking them all or none by hand is a chore.
  private static let manyOptions = 5

  var body: some View {
    // In line with the question's text, whose margin holds the assistant's mark.
    HStack(alignment: .top, spacing: 8) {
      AgentsGlyph().font(.callout).hidden()
      Group {
        if question.allowsSeveral { several } else { single }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .contain)
      .accessibilityLabel(localized("Answers"))
    }
  }

  // MARK: - One answer

  @ViewBuilder private var single: some View {
    if question.options.contains(where: { $0.detail != nil }) {
      stack
    } else {
      // "Yes" and "No" side by side, anything longer one under the other.
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) {
          ForEach(question.options) { option in
            button(option) { Text(option.label).lineLimit(1).fixedSize() }
          }
        }
        stack
      }
    }
  }

  private var stack: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(question.options) { option in
        button(option) {
          OptionLabel(option: option).frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
  }

  private func button(
    _ option: AssistantQuestion.Option, @ViewBuilder label: () -> some View
  ) -> some View {
    Button {
      answer([option.label])
    } label: {
      label()
    }
    #if os(macOS)
      .buttonStyle(SuggestionButtonStyle())
    #else
      .buttonStyle(.bordered)
      // The capsule iOS gives a button cuts across the corners of a text of several lines.
      .buttonBorderShape(.roundedRectangle(radius: 12))
      .controlSize(.large)
    #endif
  }

  // MARK: - Several

  private var several: some View {
    VStack(alignment: .leading, spacing: 10) {
      if question.options.count >= Self.manyOptions {
        HStack(spacing: 16) {
          tickButton(localized("Select All")) { ticked = Set(question.options.map(\.label)) }
            .disabled(ticked.count == question.options.count)
          tickButton(localized("Select None")) { ticked = [] }
            .disabled(ticked.isEmpty)
        }
        .buttonStyle(.borderless)
        .font(.callout)
      }
      ForEach(question.options) { option in
        Toggle(isOn: isTicked(option)) {
          OptionLabel(option: option)
        }
        #if os(macOS)
          .toggleStyle(.checkbox)
        #endif
      }
      Button(localized("Continue")) { answer(Array(ticked)) }
        .buttonStyle(.borderedProminent)
        .padding(.top, 2)
    }
  }

  private func tickButton(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(title)
        #if !os(macOS)
          // Bare words are a thin target for a finger.
          .frame(minHeight: 44)
          .contentShape(.rect)
        #endif
    }
  }

  private func isTicked(_ option: AssistantQuestion.Option) -> Binding<Bool> {
    Binding {
      ticked.contains(option.label)
    } set: { isOn in
      if isOn { ticked.insert(option.label) } else { ticked.remove(option.label) }
    }
  }
}

/// An option's label over its detail, each on as many lines as it takes.
private struct OptionLabel: View {
  let option: AssistantQuestion.Option

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(option.label)
      if let detail = option.detail {
        // The colour, not the style: in iOS's tinted button that one is a paler tint.
        Text(detail).font(.callout).foregroundStyle(Color.secondary)
      }
    }
    .multilineTextAlignment(.leading)
    .fixedSize(horizontal: false, vertical: true)
  }
}

#if os(macOS)
  /// A question on as many lines as it takes: the Mac's bordered button cuts its label to one,
  /// and a window's column is narrower than the panel's window.
  struct SuggestionButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
      configuration.label
        .foregroundStyle(isEnabled ? .primary : .tertiary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
          configuration.isPressed ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.quaternary),
          in: .rect(cornerRadius: 6)
        )
        .contentShape(.rect(cornerRadius: 6))
    }
  }
#endif

// MARK: - Previews

#if DEBUG
  import MCPKit

  /// A relay whose every turn asks one question, for the previews.
  struct AskingRelay: RelayTransport {
    let input: JSONValue

    func skills() async throws -> AssistantSkillCatalog {
      AssistantSkillCatalog(
        setHash: "",
        skills: [AssistantSkill(name: "ask", title: .init(), description: "", body: "")],
        image: AssistantSkillCatalog.empty.image)
    }

    func turn(_ request: RelayTurnRequest) -> AsyncThrowingStream<RelayEvent, any Error> {
      AsyncThrowingStream { continuation in
        let call: JSONValue = [
          "type": "tool_use", "id": "1", "name": .string(AssistantSession.askSkillName),
          "input": input,
        ]
        continuation.yield(.message(content: [call], stopReason: "tool_use"))
        continuation.finish()
      }
    }

    static let yesOrNo: JSONValue = [
      "question": "Shall I add **Jeanne** as Marie's mother?",
      "options": [["label": "Yes"], ["label": "No"]],
    ]

    static let single: JSONValue = [
      "question": "Three people could be Marie's father. Which one is he?",
      "options": [
        ["label": "Jean Petit", "detail": "Born 1820 in Dieppe, a sailor"],
        [
          "label": "Jean-Baptiste Petit",
          "detail": "Born about 1818 in Neuville-lès-Dieppe, a rope maker, married there in 1846",
        ],
        ["label": "None of them"],
      ],
    ]

    static let several: JSONValue = [
      "question": "I found five children in the census. Which ones shall I add?",
      "multiple": true,
      "options": [
        ["label": "Marie", "detail": "12 March 1850, Dieppe", "selected": true],
        ["label": "Louis", "detail": "1852, Dieppe", "selected": true],
        [
          "label": "Augustine",
          "detail": "About 1855, and only in the census of 1856: her birth was not found in Dieppe",
        ],
        ["label": "Pierre", "selected": true],
        ["label": "Jeanne Marguerite Antoinette, called Jeannette, twin of Pierre"],
      ],
    ]
  }

  /// The panel on a question that waits.
  @MainActor
  struct QuestionPreview: View {
    @State private var session: AssistantSession

    init(_ input: JSONValue) {
      let session = AssistantSession(
        configuration: AssistantConfiguration(
          app: "preview", appName: "Filiation", instructions: ""),
        transport: AskingRelay(input: input), tools: ToolTable())
      session.send("Fill in Marie's family")
      _session = State(initialValue: session)
    }

    var body: some View {
      AssistantPanel(session: session).frame(width: 320, height: 560)
    }
  }

  #Preview("Yes or no") { QuestionPreview(AskingRelay.yesOrNo) }
  #Preview("Single") { QuestionPreview(AskingRelay.single) }
  #Preview("Several") { QuestionPreview(AskingRelay.several) }
#endif
