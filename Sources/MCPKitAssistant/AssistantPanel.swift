import MCPKitMarkdown
import MCPKitSymbols
import SwiftUI

/// The assistant's side panel: the conversation, the composer, the allowance, and what to do
/// when the relay says no.
///
/// Placed by the app beside its content (an inspector, a split pane). Links in replies go to
/// the environment's `openURL`, where the app takes its own (a person, a room).
public struct AssistantPanel: View {
  @Bindable var session: AssistantSession
  /// Shows the app's subscription offer; nil hides the button.
  let subscribe: (() -> Void)?
  /// The subscription the panel offers in the App Store's sheet, when it was given one.
  let subscription: AssistantSubscription?
  /// The app's privacy policy, linked from the consent sheet.
  let privacyPolicy: URL?

  /// The header's title in place of "Assistant" (`title(_:)`).
  private var title: Text?
  /// What the empty conversation offers above its suggestions (`starters(_:)`).
  private var starters: [AssistantStarter] = []
  /// The app's way to the purchase that opens the relay's trial (`trialOffer(_:action:)`),
  /// offered beside Subscribe when there is neither.
  private var trialOffer: TrialOffer?

  @Environment(\.isAssistantWindow) private var isWindow
  private var welcome: AnyView?
  /// The app's own actions in the header's More menu (`moreActions(_:)`).
  private var moreActions: AnyView?
  /// The MCP server's button in the header (`mcpServer(_:)`).
  private var mcpServer: AnyView?
  /// The column's way to a window of its own (`separateWindow(_:)`).
  private var separateWindow: (() -> Void)?
  /// `conversationDisabled(_:)`.
  private var isConversationDisabled = false
  /// `onAsk(_:)`.
  private var asking: (() -> Void)?
  /// The balance the app keeps itself (`allowance(_:showPlans:)`); nil shows the session's.
  private var appAllowance: AppAllowance?

  private struct AppAllowance {
    let balance: AssistantAllowance?
    let showPlans: (() -> Void)?
  }

  @State private var stronger = false

  public func windowWelcome<Content: View>(@ViewBuilder content: () -> Content) -> Self {
    var copy = self
    copy.welcome = AnyView(content())
    return copy
  }

  /// The app's own actions in the More menu of the panel's header: its plans, an export. Plain
  /// buttons: a menu's content is no place for a `task`, an alert or a file exporter, which go
  /// on the panel. Not drawn in a window of the panel's own, whose toolbar is the app's to fill.
  public func moreActions<Content: View>(@ViewBuilder _ content: () -> Content) -> Self {
    var copy = self
    copy.moreActions = AnyView(content())
    return copy
  }

  /// The app's MCP server in the panel's header, for the agents that are not this one: its
  /// `MCPToolbarButton`, with `besideAssistant()` (`MCPKitUI`). The window's toolbar then has
  /// no button for it, only a light on the Assistant toggle (`AssistantToolbarToggle`). Not
  /// drawn in a window of the panel's own.
  public func mcpServer<Content: View>(@ViewBuilder _ content: () -> Content) -> Self {
    var copy = self
    copy.mcpServer = AnyView(content())
    return copy
  }

  /// With Open in Separate Window in the header's More menu, for a panel in a column of the app's
  /// window: `action` opens the assistant's own window and puts the column back on the inspector.
  public func separateWindow(_ action: @escaping () -> Void) -> Self {
    var copy = self
    copy.separateWindow = action
    return copy
  }

  /// Shuts the conversation, its composer and New Conversation while the app waits for something
  /// else to be settled first. The header's More menu and the MCP server's button stay:
  /// `.disabled` on the whole panel would take those too.
  public func conversationDisabled(_ isDisabled: Bool) -> Self {
    var copy = self
    copy.isConversationDisabled = isDisabled
    return copy
  }

  /// The allowance as the app knows it, in place of the session's own, which has none before its
  /// first answer and misses what the app spends outside the conversation. Nil shows nothing.
  /// With `showPlans`, the bar and its figure are a button to the app's plans.
  public func allowance(_ balance: AssistantAllowance?, showPlans: (() -> Void)? = nil) -> Self {
    var copy = self
    copy.appAllowance = AppAllowance(balance: balance, showPlans: showPlans)
    return copy
  }

  /// Calls `action` as a question is asked from this panel, by whatever means (Return, the button,
  /// a suggestion, the consent sheet), and before the session's `onQuestion`. For an app with a
  /// panel in each of its windows, on one conversation: the session knows there is a question,
  /// not which window it came from, and two of an iPad's can be in front at once.
  public func onAsk(_ action: @escaping () -> Void) -> Self {
    var copy = self
    copy.asking = action
    return copy
  }

  /// The consent sheet is up. The question it holds back is in the composer, and nowhere else:
  /// putting the sheet away, or the panel, loses nothing, and what another panel sent meanwhile
  /// is not sent again.
  @State private var isAskingConsent = false
  /// The suggestion taken from this panel that the sheet holds back, if it is one.
  @State private var proposal: AssistantSession.Proposal.ID?
  @State private var isSubscribing = false
  /// Whether the assistant runs on its trial (`AssistantSubscription.showsTrial`), read
  /// when the panel appears and after each question: StoreKit and the relay's last
  /// `trial_ended`, never a call of its own to the relay.
  @State private var onTrial = false
  @AppStorage private var hasConsented: Bool
  @FocusState private var isComposing: Bool

  /// A panel whose Subscribe button calls `subscribe`, for an app with an offer of its own.
  public init(session: AssistantSession, subscribe: (() -> Void)? = nil, privacyPolicy: URL? = nil)
  {
    self.init(
      session: session, subscribe: subscribe, subscription: nil, privacyPolicy: privacyPolicy)
  }

  /// A panel whose Subscribe button shows the App Store's sheet for `subscription`, and
  /// closes it on a verified purchase, which the next question can use at once.
  public init(
    session: AssistantSession, subscription: AssistantSubscription, privacyPolicy: URL? = nil
  ) {
    self.init(
      session: session, subscribe: nil, subscription: subscription, privacyPolicy: privacyPolicy)
  }

  private init(
    session: AssistantSession, subscribe: (() -> Void)?, subscription: AssistantSubscription?,
    privacyPolicy: URL?
  ) {
    self.session = session
    self.subscribe = subscribe
    self.subscription = subscription
    self.privacyPolicy = privacyPolicy
    _hasConsented = AppStorage(
      wrappedValue: false, "MCPKitAssistant.consented.\(session.configuration.app)")
  }

  /// What the error card's Subscribe button does: the app's own offer, or the sheet.
  private var offer: (() -> Void)? {
    if let subscribe { return subscribe }
    if subscription != nil { return { isSubscribing = true } }
    return nil
  }

  /// The trial's door, in an app whose subscription names a trial product (or that offers
  /// its own subscription, which the panel cannot read).
  private var trialDoor: TrialOffer? {
    guard let subscription else { return trialOffer }
    return subscription.trialProductID == nil ? nil : trialOffer
  }

  public var body: some View {
    VStack(spacing: 0) {
      Group {
        if !isWindow {
          header
          Divider()
        } else {
          Color.clear.frame(height: 0).toolbar {
            WindowTitle()
            // Beside New Conversation rather than in `.status`: the Mac sets `.status` in the
            // middle, next to the title, and the two shared one glass capsule.
            // Only once the relay said how much is left: an empty item still takes a slot.
            if let balance {
              BareItem {
                AllowanceGauge(allowance: balance, showPlans: appAllowance?.showPlans)
              }
            }
            ToolbarItem(placement: .primaryAction) { newConversation }
          }
        }
      }
      // Here rather than beside the consent sheet: two sheets on one view, and only one
      // of them shows.
      .sheet(isPresented: $isSubscribing) {
        if let subscription {
          AssistantSubscribeSheet(
            subscription: subscription, session: session, dismiss: { isSubscribing = false })
        }
      }
      transcript
        // The composer floats over the end of the transcript, which scrolls on under it, and
        // what the relay refused sits as a card just above it.
        .safeAreaInset(edge: .bottom, spacing: 0) {
          VStack(spacing: 8) {
            if let error = session.error {
              ErrorBanner(error: error, subscribe: offer, trialOffer: trialDoor)
            } else if onTrial {
              TrialLine(subscribe: offer)
            }
            if !session.items.isEmpty, !session.isWorking,
              session.task?.isOpen != true
            {
              HStack {
                Toggle(isOn: $stronger) {
                  Label(localized("Try Harder"), systemImage: stronger ? "checkmark" : "sparkles")
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .help(localized("Next message only. Uses more allowance."))
                if stronger {
                  Text(localized("Next message only. Uses more allowance."))
                    .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
              }
            }
            composer
          }
          .padding(12)
        }
        // Asks for no height of its own. A window takes its least size from its content measured
        // at no width at all, where an error card's text runs to a letter a line: one refusal
        // made the app's window as tall as the screen (Calque, 2026-12-26).
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .disabled(isConversationDisabled)
    }
    .onChange(of: session.items.isEmpty) { _, empty in if empty { stronger = false } }
    // Only an app with a trial asks StoreKit here: what the line says needs no relay call.
    // Again once the subscribe sheet closes, which may have bought what replaces the trial.
    .task(id: isSubscribing) {
      guard let subscription, subscription.trialProductID != nil else { return }
      _ = try? await subscription.credential()
      onTrial = subscription.showsTrial
    }
    .onChange(of: session.isWorking) { _, working in
      if !working, let subscription, subscription.trialProductID != nil {
        onTrial = subscription.showsTrial
      }
    }
    // Once the relay said the trial ended, the line would say otherwise: it goes, for every
    // panel of the app, until a subscription answers.
    .onChange(of: session.error?.code) { _, code in
      guard code == .trialEnded, let subscription, subscription.trialProductID != nil
      else { return }
      subscription.relayEndedTrial()
      onTrial = subscription.showsTrial
    }
    .sheet(
      isPresented: $isAskingConsent,
      onDismiss: {
        if let proposal { session.withdraw(proposal) }
        proposal = nil
      }
    ) {
      ConsentSheet(
        appName: session.configuration.appName,
        keepsPictures: session.configuration.imageTransport == .upload,
        privacyPolicy: privacyPolicy,
        accept: {
          hasConsented = true
          isAskingConsent = false
          submit()
        },
        decline: { isAskingConsent = false })
    }
    // Given in another panel.
    .onChange(of: hasConsented) { _, consented in if consented { isAskingConsent = false } }
  }

  // MARK: - Header

  /// The window's title, in the middle of its toolbar: the panel's name beside the same glyph
  /// as its header, read as a title rather than a control. From macOS 26 the toolbar sets every
  /// item on a shared glass capsule, which made this one look like a button and clipped its
  /// last letter (Calque, 2026-12-21), so it goes without.
  private struct WindowTitle: ToolbarContent {
    var body: some ToolbarContent {
      BareItem(placement: .principal) {
        Label {
          Text(localized("Assistant"))
        } icon: {
          AgentsGlyph()
        }
        .labelStyle(.titleAndIcon)
        .font(.headline)
        .fixedSize()
        .accessibilityAddTraits(.isHeader)
      }
    }
  }

  /// A toolbar item that is not a control, so goes without the glass the toolbar sets under
  /// its controls from macOS 26.
  private struct BareItem<Content: View>: ToolbarContent {
    var placement: ToolbarItemPlacement = .primaryAction
    @ViewBuilder var content: Content

    var body: some ToolbarContent {
      // The macOS 15 CI builds with an SDK that has no glass: Swift 6.2 comes with the 26 SDKs.
      #if compiler(>=6.2)
        if #available(macOS 26, iOS 26, *) {
          item.sharedBackgroundVisibility(.hidden)
        } else {
          item
        }
      #else
        item
      #endif
    }

    private var item: some ToolbarContent {
      ToolbarItem(placement: placement) { content }
    }
  }

  private var header: some View {
    HStack(spacing: 8) {
      // The figure is spelled out only where the whole title still fits beside it. The buttons stay
      // out of the choice: made again with it, one would drop the popover it holds open.
      ViewThatFits(in: .horizontal) {
        heading(spelledOut: true)
        heading(spelledOut: false)
      }
      Group {
        mcpServer
        more
        newConversation
      }
      .labelStyle(.iconOnly)
      .buttonStyle(.borderless)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
  }

  /// What is wanted now and then, in one menu: the header is a column's, with little room
  /// beside the name of what the conversation is about.
  @ViewBuilder private var more: some View {
    if moreActions != nil || separateWindow != nil {
      Menu {
        Group {
          moreActions
          if let separateWindow {
            Button(
              localized("Open in Separate Window"), systemImage: "macwindow.on.rectangle",
              action: separateWindow)
          }
        }
        .labelStyle(.titleAndIcon)
      } label: {
        Label(localized("More"), systemImage: "ellipsis.circle")
      }
      .menuStyle(.button)
      .menuIndicator(.hidden)
      // A menu's label draws in the primary colour, brighter than the buttons beside it, and takes
      // another from the tint alone.
      .tint(.secondary)
      .fixedSize()
      .help(localized("More"))
      .accessibilityIdentifier("assistant.more")
    }
  }

  private func heading(spelledOut: Bool) -> some View {
    HStack(spacing: 0) {
      Label {
        (title ?? Text(localized("Assistant"))).lineLimit(1).truncationMode(.middle)
      } icon: {
        AgentsGlyph()
      }
      .font(.headline)
      Spacer(minLength: 8)
      if let balance {
        AllowanceGauge(
          allowance: balance, isSpelledOut: spelledOut, showPlans: appAllowance?.showPlans)
      }
    }
  }

  /// What the header shows, once somebody said how much there is. Not beside the error card that
  /// says there is nothing to spend it with: the last balance outlives its subscription or trial.
  var balance: AssistantAllowance? {
    if let code = session.error?.code, code == .noSubscription || code == .trialEnded { return nil }
    let balance =
      if let appAllowance {
        appAllowance.balance
      } else {
        session.usage.map { AssistantAllowance(used: $0.used, allowance: $0.allowance) }
      }
    guard let balance, balance.allowance > 0 else { return nil }
    return balance
  }

  private var newConversation: some View {
    Button {
      session.clear()
    } label: {
      Label(localized("New Conversation"), systemImage: "square.and.pencil")
    }
    .labelStyle(.iconOnly)
    .disabled(session.items.isEmpty || isConversationDisabled)
    .help(localized("New Conversation"))
  }

  // MARK: - Transcript

  @ViewBuilder private var transcript: some View {
    let question = session.items.last { $0.isQuestion }?.id
    if session.items.isEmpty {
      // The welcome, read from its top however short the panel is.
      conversation
    } else if #available(macOS 15, iOS 18, *) {
      conversation.modifier(FollowsEnd(question: question, isWorking: session.isWorking))
    } else {
      // iOS 17 has one anchor for everything, which would also set a short conversation at the
      // bottom, and tells nothing of the scroll: the last row is brought into sight as it grows,
      // whoever scrolled up included.
      ScrollViewReader { proxy in
        conversation.onChange(of: session.items.last) { _, last in
          if let last { proxy.scrollTo(last.id, anchor: .bottom) }
        }
        .onChange(of: session.openQuestion) { _, question in
          if question != nil { proxy.scrollTo(Self.choices, anchor: .bottom) }
        }
      }
    }
  }

  /// The open question's options in the transcript, which are no item of it.
  private static let choices = "choices"

  private var conversation: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 12) {
        if session.items.isEmpty {
          Suggestions(
            welcome: welcome, appName: session.configuration.appName, starters: starters,
            suggestions: session.configuration.suggestions, start: start, ask: ask)
        }
        ForEach(session.items) { item in
          ItemView(item: item, isLast: item.id == session.items.last?.id && session.isWorking)
            .id(item.id)
        }
        if let question = session.openQuestion {
          QuestionChoices(
            question: question, ticked: $session.ticked,
            answer: { labels in
              // As a suggestion is asked: by way of the consent sheet, `onAsk` and Try Harder.
              if let message = question.answer(labels) { ask(message) }
            }
          )
          .disabled(session.isWorking)
          .id(Self.choices)
        }
        if session.isWorking, case .tool = session.items.last?.kind {
          ProgressView().controlSize(.small).padding(.leading, 4)
        }
      }
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  // MARK: - Composer

  private var composer: some View {
    HStack(alignment: .bottom, spacing: 8) {
      TextField(
        session.openQuestion == nil
          ? localized("Ask \(session.configuration.appName)")
          : localized("Or type your own answer"),
        text: $session.draft, axis: .vertical
      )
      .textFieldStyle(.plain)
      .lineLimit(1...6)
      .focused($isComposing)
      .onKeyPress(.return, phases: .down) { press in
        // Shift-Return writes a new line; Return asks.
        guard !press.modifiers.contains(.shift) else { return .ignored }
        submit()
        return .handled
      }
      if session.isWorking {
        Button {
          session.stop()
        } label: {
          Label(localized("Stop"), systemImage: "stop.circle.fill")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .keyboardShortcut(".", modifiers: .command)
        .help(localized("Stop"))
      } else {
        Button(action: submit) {
          Label(localized("Ask"), systemImage: "arrow.up.circle.fill")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .disabled(session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .help(localized("Ask"))
      }
    }
    .font(.body)
    .padding(.horizontal, 12)
    .padding(.vertical, 12)
    .assistantSurface(tint: stronger ? .accentColor : nil)
    .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
    #if os(macOS)
      // On iOS the field waits for a tap: focusing it here would raise the keyboard at once,
      // which pushes a sheet holding the panel to full height over the app's content.
      // A column coming out makes its views before its window can focus one of them, and drops
      // the request (Filiation, 2026-12-26): asked again until it holds, for a second at most.
      .task {
        var held = 0
        for _ in 0..<10 where held < 2 {
          held = isComposing ? held + 1 : 0
          isComposing = true
          try? await Task.sleep(for: .milliseconds(100))
          if Task.isCancelled { return }
        }
      }
    #endif
  }

  private func submit() {
    let question = session.draft.trimmingCharacters(in: .whitespacesAndNewlines)
    // Shut too when the app closed the conversation under the consent sheet.
    guard !question.isEmpty, !session.isWorking, !isConversationDisabled else { return }
    guard hasConsented else {
      isAskingConsent = true
      return
    }
    session.takeDraft()
    send(question)
  }

  private func start(_ starter: AssistantStarter) {
    switch starter.kind {
    case .action(let perform):
      perform()
    case .draft(let text):
      // Written into the composer and left there: the person finishes the sentence.
      session.draft = text
      isComposing = true
    }
  }

  private func send(_ question: String) {
    asking?()
    session.send(question, stronger: stronger && session.task?.isOpen != true)
    stronger = false
  }

  /// Asks a suggestion as it is.
  private func ask(_ suggestion: String) {
    // Not a second one tapped as the consent sheet comes up for the first.
    guard !session.isWorking, !isAskingConsent,
      !suggestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return }
    if hasConsented {
      send(suggestion)
    } else {
      proposal = session.propose(suggestion)
      isAskingConsent = true
    }
  }
}

extension AssistantPanel {
  /// With `title` in the panel's own header, where an app's surroundings already say
  /// Assistant: the document the conversation is about, say. A dedicated window
  /// (`assistantWindowStyle()`) has no such header and keeps its title.
  public func title(_ title: Text) -> Self {
    var copy = self
    copy.title = title
    return copy
  }

  /// With the app's own ways to begin, drawn as buttons in the middle of an empty
  /// conversation, above the suggested questions: a file to open, a request to finish.
  public func starters(_ starters: [AssistantStarter]) -> Self {
    var copy = self
    copy.starters = starters
    return copy
  }

  /// With a second way in beside Subscribe when the relay finds no subscription: the app's
  /// purchase that opens the assistant's trial ("Get Calque Pro, with a week of the
  /// assistant"), which `action` shows in the app's own place for it. Offered only when the
  /// panel's subscription names a `trialProductID`; without this, the panel offers
  /// Subscribe alone, as before trials.
  ///
  /// - Parameter title: the button's title, in the person's language.
  public func trialOffer(_ title: String, action: @escaping () -> Void) -> Self {
    var copy = self
    copy.trialOffer = TrialOffer(title: title, action: action)
    return copy
  }
}

/// The app's offer of the purchase that opens the trial.
struct TrialOffer {
  let title: String
  let action: () -> Void
}

/// One way to begin a conversation, offered while it is empty. Unlike a suggestion, which is
/// a whole question and is asked as it is, a starter either runs the app's own action (a
/// file picker, say) or writes the beginning of a request into the composer for the person
/// to finish.
public struct AssistantStarter: Identifiable {
  enum Kind {
    case action(() -> Void)
    case draft(String)
  }

  public let id: String
  let title: String
  let systemImage: String
  let kind: Kind

  /// A starter that runs `perform`. `title` is the app's, already in the person's language.
  public static func action(
    _ title: String, systemImage: String, perform: @escaping () -> Void
  ) -> AssistantStarter {
    AssistantStarter(id: title, title: title, systemImage: systemImage, kind: .action(perform))
  }

  /// A starter that writes `text` into the composer, the cursor after it, and asks nothing.
  public static func draft(_ title: String, systemImage: String, text: String) -> AssistantStarter {
    AssistantStarter(id: title, title: title, systemImage: systemImage, kind: .draft(text))
  }
}

// MARK: - Pieces

/// Opens the transcript at its end and keeps it there as it grows, until the person scrolls up to
/// read, whom growth then leaves where they are. A new question brings the end back into sight,
/// and following with it.
///
/// The scroll view's own anchor does it, not a `scrollTo` at each change: animated, that one cost
/// more than the text it followed, and it took back whoever had scrolled up. But the anchor holds
/// only from the very end, and once a lazy row's height or the composer's catches it a little
/// short, it lets go for good (seen in a Release build, 2026-12-26): `FollowedEnd` says when
/// the end was lost to anything but the person, and it is taken again.
@available(macOS 15, iOS 18, *)
private struct FollowsEnd: ViewModifier {
  let question: UUID?
  let isWorking: Bool
  /// The answer ended a moment ago, and its last words and the composer's row that comes back
  /// with them are in place. From then on nothing is followed: a tool's row opened to be read
  /// grows the transcript too, and stays where it was clicked.
  @State private var isSettled = false
  @State private var position = ScrollPosition(edge: .bottom)
  @State private var isFollowing = true
  @State private var isScrolling = false

  func body(content: Content) -> some View {
    content
      .defaultScrollAnchor(.bottom, for: .initialOffset)
      .defaultScrollAnchor(isSettled ? nil : .bottom, for: .sizeChanges)
      .scrollPosition($position)
      .onScrollGeometryChange(for: FollowedEnd.self) { geometry in
        FollowedEnd(
          offset: geometry.contentOffset.y,
          // `containerSize` leaves the insets out, the composer's here (measured on macOS 27).
          end: geometry.contentSize.height - geometry.containerSize.height
            - geometry.contentInsets.top)
      } action: { old, new in
        let follows = new.isFollowed(from: old, following: isFollowing, byPerson: isScrolling)
        if follows != isFollowing { isFollowing = follows }
        // As it grows only: taken again at every move, the end would fight the scroller's knob.
        if follows, !isSettled, !new.isAtEnd, new.end != old.end {
          position.scrollTo(edge: .bottom)
        }
      }
      // Reported for a trackpad and for a wheel without gestures alike.
      .onScrollPhaseChange { _, phase in
        isScrolling = phase != .idle && phase != .animating
      }
      .task(id: isWorking) {
        guard !isWorking else {
          isSettled = false
          return
        }
        try? await Task.sleep(for: .milliseconds(300))
        if !Task.isCancelled { isSettled = true }
      }
      .onChange(of: question) { _, question in
        guard question != nil else { return }
        isFollowing = true
        isSettled = false
        position.scrollTo(edge: .bottom)
      }
  }
}

/// Where the transcript is scrolled to, and the offset that shows its end.
struct FollowedEnd: Equatable {
  var offset: CGFloat
  var end: CGFloat

  /// At its end, or all in sight.
  var isAtEnd: Bool { end - offset < 2 }

  /// How far short of the end a move nobody made may leave it. A text view that grows can nudge
  /// the transcript up by its padding, 12 points.
  static let nudge: CGFloat = 40

  /// Whether the end is still followed after a move from `old`: no longer once it went up
  /// while the person was scrolling, or by more than a `nudge` otherwise (the scroller's knob, a
  /// key); again once back at the end; as before when it only
  /// grew.
  func isFollowed(from old: FollowedEnd, following: Bool, byPerson: Bool) -> Bool {
    if isAtEnd { return true }
    // From the end at most, so a transcript that shrank is not a move up: a row that proves shorter than guessed leaves the offset past the
    // end for one change, and the next one brings it back.
    let up = min(old.offset, old.end, end) - offset
    guard up > 0 else { return following }
    return !byPerson && following && end - offset <= Self.nudge
  }
}

private struct ItemView: View {
  let item: AssistantItem
  let isLast: Bool

  var body: some View {
    switch item.kind {
    case .question(let text):
      Text(text)
        .textSelection(.enabled)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
        .frame(maxWidth: .infinity, alignment: .trailing)
    case .reply(let text):
      // The assistant's mark in the margin, so a reply is told from a notice at a glance. It
      // takes the tint for as long as this reply is still being written. It used to pulse: an
      // effect left running lays the whole transcript out again at every frame, three quarters
      // of a core while an answer streamed (2026-12-26).
      HStack(alignment: .top, spacing: 8) {
        AgentsGlyph()
          .font(.callout)
          .foregroundStyle(isLast ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
          .padding(.top, 2)
          .accessibilityHidden(true)
        if text.isEmpty {
          ProgressView().controlSize(.small)
        } else {
          MarkdownView(text)
        }
      }
    case .tool(let call):
      ToolRow(call: call)
    case .notice(let text):
      Text(text)
        .font(.callout)
        .foregroundStyle(.secondary)
    }
  }
}

private struct ToolRow: View {
  let call: AssistantToolCall
  @State private var isExpanded = false

  var body: some View {
    DisclosureGroup(isExpanded: $isExpanded) {
      Text(verbatim: call.result.isEmpty ? "…" : call.result)
        .font(.caption.monospaced())
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
        .lineLimit(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 4)
    } label: {
      HStack(spacing: 6) {
        icon
        Text(call.title)
        if !call.summary.isEmpty {
          Text(call.summary)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
      }
      .font(.callout)
    }
  }

  @ViewBuilder private var icon: some View {
    switch call.state {
    case .running:
      ProgressView().controlSize(.mini)
    case .done:
      Image(systemName: call.mutates ? "pencil.circle.fill" : "checkmark.circle")
        .foregroundStyle(call.mutates ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        .help(call.mutates ? Self.undoHint : String())
    case .failed:
      Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
    }
  }

  /// How a change is taken back: the Mac's Edit menu, or iOS's Undo, which has no menu bar.
  private static var undoHint: String {
    #if os(macOS)
      localized("Changed. Edit › Undo takes it back.")
    #else
      localized("Changed. Undo takes it back.")
    #endif
  }
}

private struct Suggestions: View {
  let welcome: AnyView?
  let appName: String
  let starters: [AssistantStarter]
  let suggestions: [String]
  let start: (AssistantStarter) -> Void
  let ask: (String) -> Void

  /// The empty conversation's first words. The Mac names its window and its Edit menu; iOS
  /// has neither, so it names the screen and Undo alone.
  private var hint: String {
    #if os(macOS)
      localized(
        "Ask anything about what is open in \(appName). Changes are made in the window, and Edit › Undo takes them back."
      )
    #else
      localized(
        "Ask anything about what is open in \(appName). Changes are made on screen, and Undo takes them back."
      )
    #endif
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      VStack(spacing: 12) {
        if let welcome {
          welcome
        } else {
          AssistantMark()
          Text(hint)
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        if !starters.isEmpty {
          VStack(spacing: 8) {
            ForEach(starters) { starter in
              Button {
                start(starter)
              } label: {
                Label(starter.title, systemImage: starter.systemImage)
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .padding(.vertical, 4)
              }
              .controlSize(.large)
            }
          }
          .padding(.top, 4)
        }
      }
      .frame(maxWidth: .infinity)
      .padding(.top, 20)
      .padding(.bottom, 8)
      ForEach(welcome == nil ? suggestions : [], id: \.self) { suggestion in
        Button {
          ask(suggestion)
        } label: {
          Text(suggestion)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        #if os(macOS)
          .buttonStyle(SuggestionButtonStyle())
        #else
          .buttonStyle(.bordered)
        #endif
      }
    }
  }
}

/// The assistant's mark, large, on a disc of the accent: what an empty conversation opens on,
/// and what an app puts on a page of its own about the assistant (an offer, a first run) so
/// that it reads as the same thing.
public struct AssistantMark: View {
  private let diameter: CGFloat

  public init(diameter: CGFloat = 72) {
    self.diameter = diameter
  }

  public var body: some View {
    AgentsGlyph()
      .font(.system(size: diameter * 0.44, weight: .medium))
      .foregroundStyle(.tint)
      .frame(width: diameter, height: diameter)
      .background(
        LinearGradient(
          colors: [.accentColor.opacity(0.22), .accentColor.opacity(0.06)],
          startPoint: .top, endPoint: .bottom),
        in: Circle()
      )
      .overlay(Circle().strokeBorder(.tint.opacity(0.25), lineWidth: 1))
      .accessibilityHidden(true)
  }
}

private struct ErrorBanner: View {
  let error: RelayError
  let subscribe: (() -> Void)?
  let trialOffer: TrialOffer?

  /// Subscribe, where a subscription is what would answer.
  private var offersSubscription: Bool {
    error.code == .noSubscription || error.code == .trialEnded
  }

  /// The trial's door, only where nothing answers yet: once the trial ran out, the purchase
  /// that opened it opens nothing more.
  private var door: TrialOffer? { error.code == .noSubscription ? trialOffer : nil }

  var body: some View {
    if let door {
      // Two buttons, one of them the app's long title: under the message, not beside it.
      VStack(alignment: .trailing, spacing: 10) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          icon
          text
          Spacer(minLength: 0)
        }
        HStack(spacing: 8) {
          Button(door.title, action: door.action)
          if let subscribe {
            Button(localized("Subscribe…"), action: subscribe)
          }
        }
      }
      .padding(12)
      .assistantSurface(tint: .orange)
    } else {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        icon
        text
        Spacer(minLength: 0)
        if offersSubscription, let subscribe {
          Button(localized("Subscribe…"), action: subscribe)
        }
      }
      .padding(12)
      .assistantSurface(tint: .orange)
    }
  }

  private var icon: some View {
    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
  }

  private var text: some View {
    Text(message)
      .font(.callout)
      .fixedSize(horizontal: false, vertical: true)
  }

  private var message: String {
    switch error.code {
    case .noSubscription:
      localized("The assistant comes with a subscription.")
    case .allowanceExhausted:
      localized("This month's allowance is used up. It renews with your subscription.")
    case .harderExhausted:
      localized(
        "Try Harder's share of this month's allowance is used up. Standard answers still work.")
    case .trialEnded:
      localized("The assistant's trial has ended. It goes on with a subscription.")
    case .refused:
      localized("The assistant declined to answer this. Try asking another way.")
    case .unavailable, .taskUnconfigured:
      localized("The assistant could not answer: \(error.message)")
    case .taskRefused:
      localized("The assistant cannot do this kind of task right now. Try again later.")
    case .taskConflict:
      localized(
        "This task is busy, or was already retried or closed. Wait for it to finish, then try again."
      )
    case .taskExhausted:
      localized("This task used up its attempts. Start it again to try once more.")
    case .taskHarderExhausted:
      localized(
        "This month's Try Harder allowance is used up, so this task cannot move to a stronger model."
      )
    }
  }
}

private struct ConsentSheet: View {
  let appName: String
  /// Whether tools' pictures are stored on the relay (`ImageTransport.upload`), which keeps
  /// each for a day for the model to fetch: the sheet must not say nothing is kept.
  let keepsPictures: Bool
  let privacyPolicy: URL?
  let accept: () -> Void
  let decline: () -> Void
  #if !os(macOS)
    @Environment(\.dynamicTypeSize) private var textSize
  #endif

  var body: some View {
    #if os(macOS)
      VStack(alignment: .leading, spacing: 12) {
        explanation
        HStack {
          Spacer()
          Button(localized("Not Now"), role: .cancel, action: decline)
            .keyboardShortcut(.cancelAction)
          Button(localized("Continue"), action: accept)
            .keyboardShortcut(.defaultAction)
        }
      }
      .fixedSize(horizontal: false, vertical: true)
      .padding(20)
      .frame(width: 420)
    #else
      // The text scrolls and the buttons stay in sight: at the largest text sizes the first is
      // taller than an iPhone.
      VStack(spacing: 0) {
        ScrollView {
          VStack(alignment: .leading, spacing: 12) { explanation }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 24)
            .padding([.horizontal, .bottom], 20)
        }
        .scrollBounceBehavior(.basedOnSize)
        VStack(spacing: 4) {
          Button(action: accept) {
            Text(localized("Continue")).frame(maxWidth: .infinity)
          }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
          Button(role: .cancel, action: decline) {
            Text(localized("Not Now"))
              .frame(maxWidth: .infinity, minHeight: 44)
              .contentShape(.rect)
          }
          .buttonStyle(.borderless)
          .keyboardShortcut(.cancelAction)
        }
        .controlSize(.large)
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 4)
      }
      .presentationDetents(textSize.isAccessibilitySize ? [.large] : [.medium, .large])
    #endif
  }

  @ViewBuilder private var explanation: some View {
    Label {
      Text(localized("Before your first question"))
    } icon: {
      AgentsGlyph()
    }
    .font(.headline)
    Text(
      localized(
        "To answer, the assistant reads what is open in \(appName), and sends the parts it reads, with your questions, to a third-party AI provider through our server."
      ))
    Text(keeping)
    if let privacyPolicy {
      Link(localized("Privacy Policy"), destination: privacyPolicy)
    }
  }

  private var keeping: String {
    keepsPictures
      ? localized(
        "Our server does not keep them, except pictures, which it holds for a day so the model can read them. Nothing is sent until you ask."
      )
      : localized(
        "Our server does not keep them. Nothing is sent until you ask."
      )
  }
}

/// The quiet line over the composer while the assistant runs on the relay's trial, with the
/// way to keep it once the trial is over.
private struct TrialLine: View {
  let subscribe: (() -> Void)?

  var body: some View {
    HStack(spacing: 8) {
      Text(localized("You are trying the assistant."))
        .font(.callout)
        .foregroundStyle(.secondary)
      Spacer(minLength: 0)
      if let subscribe {
        Button(localized("Subscribe…"), action: subscribe)
          .buttonStyle(.borderless)
          .font(.callout)
      }
    }
    .padding(.horizontal, 12)
  }
}

// MARK: - Surface

extension View {
  /// The floating cards' surface, in a continuous rounded rectangle because the composer grows to
  /// six lines: Liquid Glass on macOS and iOS 26, tinted for a warning; before 26, a material
  /// with a hairline and a soft shadow.
  @ViewBuilder
  fileprivate func assistantSurface(tint: Color? = nil) -> some View {
    let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
    // The macOS 15 CI builds with an SDK that has no glass: Swift 6.2 comes with the 26 SDKs.
    #if compiler(>=6.2)
      if #available(macOS 26, iOS 26, *) {
        glassEffect(.regular.tint(tint?.opacity(0.15)), in: shape)
      } else {
        materialSurface(in: shape, tint: tint)
      }
    #else
      materialSurface(in: shape, tint: tint)
    #endif
  }

  private func materialSurface(in shape: some Shape, tint: Color?) -> some View {
    background((tint ?? .clear).opacity(0.08), in: shape)
      .background(.regularMaterial, in: shape)
      .overlay(shape.stroke(.separator, lineWidth: 0.5))
      .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
  }
}
