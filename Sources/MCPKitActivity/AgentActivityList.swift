import SwiftUI

/// The tasks agents reported on, as rows for a popover (the MCP toolbar button's): a row shows
/// its task again in the window as a card, dismissed or not. Draws nothing while there is none,
/// or while the store's `isShown` is false. Mentions read as the store's `resolver` words them.
public struct AgentActivityList: View {
  private let store: AgentActivityStore

  /// The most rows drawn: a popover is not a log.
  public static let maximumRows = 5

  public init(store: AgentActivityStore) {
    self.store = store
  }

  public var body: some View {
    if store.isShown, !store.tasks.isEmpty {
      TimelineView(.periodic(from: .now, by: 10)) { context in
        VStack(alignment: .leading, spacing: 8) {
          Text(verbatim: localized("Agent activity"))
            .font(.subheadline.weight(.semibold))
          ForEach(store.tasks.prefix(Self.maximumRows), id: \.id) { task in
            row(task, now: context.date)
          }
        }
      }
    }
  }

  private func row(_ task: AgentTask, now: Date) -> some View {
    Button {
      store.restore(task.id)
    } label: {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        AgentPhaseIcon(phase: task.phase(now: now), hasProgress: false)
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: task.title ?? localized("An agent at work"))
            .lineLimit(1)
          Text(
            verbatim: AgentMessageText.plain(task.message, task: task, resolver: store.resolver)
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(2)
        }
        Spacer(minLength: 0)
        Text(verbatim: task.updated.formatted(.relative(presentation: .named)))
          .font(.caption2)
          .foregroundStyle(.tertiary)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(localized("Show in the window"))
  }
}

/// The settings row that turns the cards on and off, with what it does under it. Each app
/// stores the preference itself and keeps the store's `isShown` in line with it.
public struct AgentActivityToggle: View {
  @Binding private var isOn: Bool

  public init(isOn: Binding<Bool>) {
    self._isOn = isOn
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Toggle(localized("Show what agents report"), isOn: $isOn)
      Text(
        verbatim: localized(
          "An agent at work can say what it is doing in a card over the window, with links to what it names."
        )
      )
      .font(.caption)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
    }
  }
}
