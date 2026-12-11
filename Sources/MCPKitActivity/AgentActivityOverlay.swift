import SwiftUI

/// What a window draws over its content for the tasks agents report on (agent activity spec
/// §3): one card, a page per task, or a pill once every task on it has folded. Never takes the
/// focus.
///
/// The app places it, as an overlay or in a stack it already has in a corner, and says which
/// tasks are this window's with `matches`. The pages run in the order the tasks started, and
/// the card stays on the page it shows while the others report: it moves when the person
/// swipes, presses a chevron or picks a task in the toolbar's list, when a task fails, and for
/// a task starting while nothing else is under way. A page that reported since the person last
/// saw it puts a dot on the chevron towards it. Draws nothing while the store's `isShown` is
/// false (the person turned reports off) or no task matches. Mentions resolve through the
/// store's `resolver`.
public struct AgentActivityOverlay: View {
  private let store: AgentActivityStore
  private let matches: (AgentTask) -> Bool

  /// Which way the last turn went, for the page to slide in from that side.
  @State private var turnedForward = true

  @available(*, deprecated, message: "The card's tasks are pages now; there are no pills under it.")
  public static let maximumPills = 3

  public init(store: AgentActivityStore, matches: @escaping (AgentTask) -> Bool) {
    self.store = store
    self.matches = matches
  }

  public var body: some View {
    let pages = store.pages(matching: matches)
    if let current = store.current(in: pages) {
      // Ticks only while a task is drawn: for a working task going quiet and a finished one
      // folding to a pill. The spinner and the bar animate on their own.
      TimelineView(.periodic(from: .now, by: 1)) { context in
        content(pages, current: current, now: context.date)
      }
    }
  }

  private func content(_ pages: [AgentTask], current: AgentTask, now: Date) -> some View {
    let index = pages.firstIndex { $0.id == current.id } ?? 0
    return Group {
      if store.isFolded(pages, now: now) {
        AgentTaskPill(task: current, others: pages.count - 1, now: now) {
          withAnimation(.snappy) { store.select(current.id) }
        }
      } else {
        AgentTaskCard(
          task: current, store: store, resolver: store.resolver, now: now,
          pager: AgentTaskCard.Pager(
            index: index, count: pages.count,
            newsBefore: pages[..<index].contains(where: store.hasUnseen),
            newsAfter: pages[(index + 1)...].contains(where: store.hasUnseen)),
          turn: { turn(by: $0, from: index, of: pages) },
          dismiss: { dismiss(at: index, of: pages) },
          fold: { withAnimation(.snappy) { store.fold(pages) } }
        )
        // One card per task: its "Earlier messages" stays with it when another takes its place.
        .id(current.id)
        .transition(.push(from: turnedForward ? .trailing : .leading))
      }
    }
    .animation(.snappy, value: current.id)
  }

  private func turn(by step: Int, from index: Int, of pages: [AgentTask]) {
    let target = index + step
    guard pages.indices.contains(target) else { return }
    turnedForward = step > 0
    withAnimation(.snappy) { store.select(pages[target].id) }
  }

  /// Closes the page shown and shows the next one, or the one before it at the end.
  private func dismiss(at index: Int, of pages: [AgentTask]) {
    let neighbour = pages.indices.contains(index + 1) ? index + 1 : index - 1
    turnedForward = neighbour > index
    withAnimation(.snappy) {
      store.dismiss(pages[index].id)
      if pages.indices.contains(neighbour) { store.select(pages[neighbour].id) }
    }
  }
}

/// A task drawn in full: what it is, what is happening, how far along, and what came before.
struct AgentTaskCard: View {
  /// Where the card's page is among its window's tasks, and whether those either side said
  /// something the person has not seen.
  struct Pager {
    var index: Int
    var count: Int
    var newsBefore: Bool
    var newsAfter: Bool
  }

  let task: AgentTask
  let store: AgentActivityStore
  let resolver: any AgentMentionResolver
  let now: Date
  var pager = Pager(index: 0, count: 1, newsBefore: false, newsAfter: false)
  /// Goes a page forward (1) or back (-1).
  var turn: (Int) -> Void = { _ in }
  var dismiss: () -> Void = {}
  var fold: () -> Void = {}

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
        Button(action: fold) {
          Image(systemName: "chevron.up")
        }
        .help(localized("Collapse"))
        .accessibilityLabel(localized("Collapse"))
        Button(action: dismiss) {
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

      if pager.count > 1 { pages }
    }
    .padding(12)
    .frame(width: Self.width, alignment: .leading)
    .activitySurface(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    .horizontalSwipe(enabled: pager.count > 1) { turn($0) }
    .onAppear { store.markSeen(task) }
    .onChange(of: task.updated) { store.markSeen(task) }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("agentActivity.card")
    .accessibilityAction(named: Text(verbatim: localized("Next task"))) { turn(1) }
    .accessibilityAction(named: Text(verbatim: localized("Previous task"))) { turn(-1) }
  }

  /// "‹ 2 of 3 ›", a dot on a chevron when a page that way has news.
  private var pages: some View {
    HStack(spacing: 6) {
      Spacer(minLength: 0)
      chevron("chevron.left", label: localized("Previous task"), news: pager.newsBefore) {
        turn(-1)
      }
      .disabled(pager.index == 0)
      Text(verbatim: localized("\(pager.index + 1) of \(pager.count)"))
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
      chevron("chevron.right", label: localized("Next task"), news: pager.newsAfter) {
        turn(1)
      }
      .disabled(pager.index == pager.count - 1)
    }
    .buttonStyle(.borderless)
  }

  private func chevron(
    _ symbol: String, label: String, news: Bool, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.caption.weight(.semibold))
        .frame(width: 18, height: 18)
        .contentShape(Rectangle())
        .overlay(alignment: .topTrailing) {
          if news {
            Circle()
              .fill(.tint)
              .frame(width: 5, height: 5)
              .accessibilityHidden(true)
          }
        }
    }
    .help(label)
    .accessibilityLabel(label)
    .accessibilityValue(news ? Text(verbatim: localized("New messages")) : Text(verbatim: ""))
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
  /// The card's other pages, counted after the title.
  var others = 0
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
        if others > 0 {
          Text(verbatim: "+\(others)")
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
      }
      .font(.callout)
      .padding(.horizontal, 10)
      .padding(.vertical, 5)
      .frame(maxWidth: AgentTaskCard.width, alignment: .leading)
      .fixedSize()
      .activitySurface(in: Capsule(), interactive: true)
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

extension View {
  /// The card's and the pill's ground: Liquid Glass from macOS 26 and iOS 26, as the fleet's
  /// floating chrome is (swift-support-kit's SupportKitChrome), which draws its own edge and
  /// depth; plain glass for the card, which is no control, interactive for the pill, which is
  /// one. Reduce Transparency and Increase Contrast are the system's to apply. Before 26, the
  /// material and hairline the overlay had.
  @ViewBuilder
  func activitySurface(in shape: some Shape, interactive: Bool = false) -> some View {
    // The macOS 15 CI builds with an SDK that has no glass: Swift 6.2 comes with the 26 SDKs.
    #if compiler(>=6.2)
      if #available(macOS 26, iOS 26, *) {
        glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
      } else {
        materialSurface(in: shape, interactive: interactive)
      }
    #else
      materialSurface(in: shape, interactive: interactive)
    #endif
  }

  private func materialSurface(in shape: some Shape, interactive: Bool) -> some View {
    background(.regularMaterial, in: shape)
      .overlay(shape.stroke(.separator, lineWidth: 0.5))
      .shadow(color: .black.opacity(interactive ? 0 : 0.12), radius: 6, y: 2)
  }
}
