import SwiftUI

/// What a window draws over its content for the tasks agents report on (agent activity spec
/// §3): the task updated last as a card, the others as pills under it. Never takes the focus.
///
/// The app places it, as an overlay or in a stack it already has in a corner, and says which
/// tasks are this window's with `matches`. The card is the newest of them the person has not
/// folded. Draws nothing while the store's `isShown` is false (the person turned reports off)
/// or no task matches. Mentions resolve through the store's `resolver`.
public struct AgentActivityOverlay: View {
  private let store: AgentActivityStore
  private let matches: (AgentTask) -> Bool

  /// The most pills drawn under the card; older tasks are in the toolbar's list.
  public static let maximumPills = 3

  public init(store: AgentActivityStore, matches: @escaping (AgentTask) -> Bool) {
    self.store = store
    self.matches = matches
  }

  public var body: some View {
    let tasks = store.visibleTasks(matching: matches)
    if !tasks.isEmpty {
      // Ticks only while a task is drawn: for a working task going quiet and a finished one
      // folding to a pill. The spinner and the bar animate on their own.
      TimelineView(.periodic(from: .now, by: 1)) { context in
        content(tasks, now: context.date)
      }
    }
  }

  private func content(_ tasks: [AgentTask], now: Date) -> some View {
    let card = tasks.first { !store.isCollapsed($0, now: now) }
    let pills = tasks.filter { $0.id != card?.id }.prefix(Self.maximumPills)
    return VStack(alignment: .trailing, spacing: 6) {
      if let card {
        // One card per task: its "Earlier messages" stays with it when another takes its place.
        AgentTaskCard(task: card, store: store, resolver: store.resolver, now: now)
          .id(card.id)
      }
      ForEach(Array(pills), id: \.id) { task in
        AgentTaskPill(task: task, now: now) {
          withAnimation(.snappy) { store.focus(task.id, among: tasks) }
        }
      }
    }
    .animation(.snappy, value: tasks.map(\.id))
  }
}

/// A task drawn in full: what it is, what is happening, how far along, and what came before.
struct AgentTaskCard: View {
  let task: AgentTask
  let store: AgentActivityStore
  let resolver: any AgentMentionResolver
  let now: Date

  @State private var showsEarlier = false

  static let width: CGFloat = 300

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        AgentPhaseIcon(phase: task.phase(now: now), hasProgress: task.progress != nil)
        Text(verbatim: task.title ?? localized("An agent at work"))
          .font(.headline)
          .lineLimit(2)
          .frame(maxWidth: .infinity, alignment: .leading)
        Button {
          withAnimation(.snappy) { store.collapse(task.id) }
        } label: {
          Image(systemName: "chevron.up")
        }
        .help(localized("Collapse"))
        .accessibilityLabel(localized("Collapse"))
        Button {
          withAnimation(.snappy) { store.dismiss(task.id) }
        } label: {
          Image(systemName: "xmark")
        }
        .help(localized("Dismiss"))
        .accessibilityLabel(localized("Dismiss"))
      }
      .buttonStyle(.borderless)
      .foregroundStyle(.secondary)

      AgentMessageText(task.message, task: task, resolver: resolver)
        .font(.callout)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)

      if let progress = task.progress {
        VStack(alignment: .leading, spacing: 2) {
          ProgressView(value: Double(progress.step), total: Double(progress.total))
          Text(verbatim: localized("Step \(progress.step) of \(progress.total)"))
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }

      if case .quiet(let since) = task.phase(now: now) {
        let time = since.formatted(date: .omitted, time: .shortened)
        Text(verbatim: localized("No report since \(time)"))
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      if task.entries.count > 1 {
        DisclosureGroup(isExpanded: $showsEarlier) {
          earlier
        } label: {
          Text(verbatim: localized("Earlier messages"))
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
    }
    .padding(12)
    .frame(width: Self.width, alignment: .leading)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(.separator, lineWidth: 0.5)
    )
    .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("agentActivity.card")
  }

  /// Every message before the latest, newest first, each with its time.
  private var earlier: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 6) {
        ForEach(Array(task.entries.dropLast().enumerated().reversed()), id: \.offset) { item in
          VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: item.element.date.formatted(date: .omitted, time: .shortened))
              .font(.caption2)
              .foregroundStyle(.tertiary)
            AgentMessageText(item.element.message, task: task, resolver: resolver)
              .font(.caption)
              .fixedSize(horizontal: false, vertical: true)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      .padding(.top, 4)
    }
    .frame(maxHeight: 160)
  }
}

/// A task folded: its state, its title and its step, a click from being the card.
struct AgentTaskPill: View {
  let task: AgentTask
  let now: Date
  let open: () -> Void

  var body: some View {
    Button(action: open) {
      HStack(spacing: 6) {
        AgentPhaseIcon(phase: task.phase(now: now), hasProgress: false)
        Text(verbatim: task.title ?? localized("An agent at work"))
          .lineLimit(1)
        if let progress = task.progress, !task.isFinished {
          Text(verbatim: "\(progress.step)/\(progress.total)")
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
      }
      .font(.callout)
      .padding(.horizontal, 10)
      .padding(.vertical, 5)
      .frame(maxWidth: AgentTaskCard.width, alignment: .leading)
      .fixedSize()
      .background(.regularMaterial, in: Capsule())
      .overlay(Capsule().strokeBorder(.separator, lineWidth: 0.5))
    }
    .buttonStyle(.plain)
    .help(localized("Show"))
    .accessibilityIdentifier("agentActivity.pill")
  }
}

/// A task's state as an icon: a spinner while it works without a count, nothing beside a bar,
/// a pause once it is quiet, a check when done and a cross when it failed.
struct AgentPhaseIcon: View {
  let phase: AgentTask.Phase
  let hasProgress: Bool

  var body: some View {
    Group {
      switch phase {
      case .working:
        if hasProgress {
          Image(systemName: "ellipsis.circle")
            .foregroundStyle(.secondary)
        } else {
          ProgressView()
            .controlSize(.small)
        }
      case .quiet:
        Image(systemName: "pause.circle")
          .foregroundStyle(.orange)
      case .done:
        Image(systemName: "checkmark.circle.fill")
          .foregroundStyle(.green)
      case .failed:
        Image(systemName: "xmark.octagon.fill")
          .foregroundStyle(.red)
      }
    }
    .accessibilityLabel(label)
  }

  private var label: String {
    switch phase {
    case .working: localized("Working")
    case .quiet: localized("Quiet")
    case .done: localized("Done")
    case .failed: localized("Failed")
    }
  }
}
