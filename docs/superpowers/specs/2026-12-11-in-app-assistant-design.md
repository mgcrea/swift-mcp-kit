# In-app assistant: a cloud agent beside the MCP server

Status: design agreed 2026-12-11, not built. First app: Filiation, then Calque.

## Why

The MCP server serves people who already run Claude Code, Codex or another agent and can wire
one up. Everyone else never sees the apps' tools at all. The assistant gives them the same
tools through a chat in the window, paid by a subscription, with no setup.

## Decisions

- **Same tools, called in-process.** The assistant calls the app's `ToolTable` directly, not
  the loopback server: no token, no port, and it works on iPhone and iPad, where the server
  cannot run.
- **One auto-renewable subscription per app** ($9.99/month for Filiation, set 2026-12-11:
  priced as a premium feature, $4.99 being too thin a margin), which also unlocks
  Pro while active (`ProStore.Configuration.alsoEntitling`). No credits. A fleet-wide
  subscription is out of scope; the relay keys its ledger so one could be added later.
  **Trial (opt-in per app, 2026-12-20):** an app may name a one-time purchase of
  its own (`AssistantSubscription(productID:app:trialProductID:)`, Calque Pro), whose buyer's
  signed transaction opens a one-off trial on the relay: a week from first use, a fixed
  number of units, the standard model, the purchaser only (a Family Sharing or refunded copy
  never counts). A running subscription always wins; the relay answers `trial_ended` (402)
  once the trial's time or units are spent, and 429 to a third question in flight, which the
  kit shows in the relay's words and never asks again. A task keeps the tier its first turn
  took, so a subscription bought mid-task serves the next task, not the rest of that one; a
  task whose tier's credential is gone (refunded, lapsed) stops with `no_subscription` rather
  than reach another subscriber, and the next ordinary question goes on without it.
- **The relay chooses the model**: Haiku 5.5 by default; Sonnet 5.5 on "Try harder", or after
  repeated tool errors in one question. Apps never name a model.
- **No paid tool built on Geneanet** (2026-12-11). `mcp-genealogy`'s Geneanet source reads a
  site whose terms forbid automated access, and its site-wide search works only through a gap
  in Geneanet's Cloudflare protection that many users' traffic from our servers would get
  closed; App Review guideline 5.2.2 also asks for permission from the third party. Sources
  the relay may serve as tools are those with an API or open data (matchID's INSEE deaths,
  Geni, FamilySearch as a partner); Geneanet only with Geneanet's agreement.
- **Edits apply at once, one Undo step each**, as an MCP agent's do. The panel lists what
  changed, with Undo. A preview step (Calque and Filiation have `dry_run`) can come later.

## Pieces

### Toolbar (MCPKitUI, `MCPToolbarButton`)

The button is renamed "Agents", same icon and light. Its popover gets two sections:

1. **Assistant**: "Ask <App>…" (opens the panel), the month's allowance left, or
   "Subscribe…" when there is no subscription.
2. **Your own agent (MCP)**: today's switch, status, setup and guide, unchanged. Not on iOS.

### `MCPKitMarkdown` (new module, extracted from Drakar)

Drakar's renderer, moved here so the assistant and Drakar draw agent text with one renderer:

- From `DrakarRender`: `MarkdownBlock` (line-based, tolerant of a message cut off mid-stream,
  re-run on every delta) and `MarkdownSection`, with their tests (`MarkdownTests`).
- From the Drakar app: `MarkdownView`, `MarkdownText` (one `NSTextView` per prose run so a
  selection crosses blocks), `CodeBlock`, `TableBlockView`. The transcript's find marks,
  runner and session-folder link rewriting stay in Drakar, passed in rather than read from
  Drakar's environment keys.
- From DrakarMobile: its SwiftUI `MarkdownText`, as the iOS path.

Drakar then imports `MCPKitMarkdown` and deletes its copies. Not extracted: `Transcript`,
`TranscriptView`, `ToolKind` and the composer, which are built around Claude Code and Codex
session files (subagents, handover, elicitation, slash commands). The assistant's transcript
is much simpler and is written fresh, borrowing Drakar's tool-row disclosure style and the
composer's Return / Shift-Return chords.

### `MCPKitAssistant` (new module)

- `AssistantSession`: the conversation loop. Sends the turn to the relay (streamed), runs each
  `tool_use` against `ToolTable`, sends the results back, until the model stops or the turn
  cap is hit. Keeps the whole transcript, appended to, never edited (prompt caching).
- `AssistantConfiguration`, from the app: its instructions (its MCP server instructions plus a
  preamble for a non-technical person), suggested questions, tools withheld, and how to
  reveal an entity it names (Filiation: centre a person).
- `AssistantPanel`: the side panel. Transcript, composer, suggestions, allowance meter, "Try
  harder", and the consent sheet on first use. Progress also shows in the existing agent
  activity card.
- Talks to the relay only; holds no API key.

### Relay (Cloudflare Worker, its own repo)

- Built in `~/Projects/mgcrea/mgcrea-assistant` (`apps/api`).
- `POST /v1/turn`: checks the StoreKit 2 signed transaction (Apple's certificate chain; App
  Attest later), reserves part of the allowance, picks the model, forwards to the Messages
  API with prompt caching, streams back, and settles the reservation from the response's
  `usage`.
- Ledger: a Durable Object per subscription, named by the SHA-256 of
  `<app>:<originalTransactionId>` (the same id names it in D1 and the logs), in units
  ($0.0001 each; a Sonnet turn about 20 Haiku turns), reset each billing period (the
  transaction's `expiresDate` names the period).
  - **Reserve, then settle.** Checking the allowance before a turn and charging after it let
    two turns started together both spend the last units, so `reserve` checks and reserves in
    one Durable Object call (100 units standard, 1,000 harder). A month can overrun by one
    turn, never by several at once.
  - A turn the app abandons (Stop, window closed) aborts the model's request and is charged
    its reservation, its real cost being unknown. A failure before any text streamed is
    charged nothing.
  - **Try Harder gets half.** Sonnet costs about 20 times Haiku, so a few hard questions could
    spend the month. Harder turns may spend only half the allowance; past that the relay
    refuses them with `harder_exhausted`, and the session asks again with the standard model,
    turns the toggle off and says why in the transcript (kit 1.16.0).
  - Filiation's allowance is 30,000 units ($3 of model cost) at $9.99 a month, which leaves
    about $7.08 in the EU after VAT and Apple's 15%.
- Which receipts pass: Production always, Sandbox (TestFlight, free purchases) only while
  `ALLOW_SANDBOX` is "true", which lets any TestFlight tester spend our model budget. Xcode's
  local StoreKit testing never passes (environment "Xcode", signed by Xcode's own certificate,
  not Apple's chain): test against the relay with its `DEV_TOKEN` instead.
- On the app side, `Transaction.currentEntitlements` can lag a purchase by a moment, so
  Filiation keeps the receipt of a purchase made from the assistant's window for the first
  question.
- Trims oversized tool results before forwarding; caps turns per question.
- Logs counts and cost only, never content. Every turn's outcome (answered, failed,
  cancelled, refused and why), tokens, units, timing and tool names go to Workers Logs and to
  D1 (`turns`, plus a `subscribers` copy of each Durable Object's figures for lists). The
  Durable Object alone decides a turn; D1 is never read for that, except the per-app pause.
- Admin (grant units for the current period, block a subscriber, pause an app, the lists) is
  an RPC entrypoint, `Admin`, with no route on `assistant.mgcrea.io`. The admin site is to be
  a separate Worker on its own hostname behind Cloudflare Access, bound to that entrypoint:
  Access cannot sit in front of `assistant.mgcrea.io`, which the apps call with receipts, and
  a page on another hostname cannot send Access's cookie to it.

### App Store and privacy

- Consent sheet before the first question: what is sent (what the assistant reads from the
  document), to whom (Anthropic, through the relay), and that nothing is kept. Required by
  App Review guideline 5.1.2(i).
- Each app's privacy page gets an assistant section; "nothing leaves your Mac" copy (Filiation,
  Carbone) becomes conditional.
- The subscription's App Store listing and review notes.

## Order

1. `MCPKitMarkdown` extracted (kit 1.15.0); Drakar moved onto it later, no behaviour change.
2. Relay, `MCPKitAssistant`, the toolbar sections; Filiation integration (kit 1.15.0 and
   1.16.0, relay deployed to `assistant.mgcrea.io`, Filiation merged, all 2026-12-11; checked
   live against a local relay: one question, four tool calls, $0.0034 on Haiku); TestFlight,
   which needs the subscription product created in App Store Connect first (the `.storekit`
   file only serves Xcode). Filiation's was created on 2026-12-12 through the API (the
   App Store Connect MCP server has no subscription tools): group "Filiation Assistant",
   $9.99/month with Apple's equalised price in all 175 territories, en-US and fr-FR, review
   note and a review screenshot of the subscribe sheet, READY_TO_SUBMIT. It goes to review
   with the first version whose build carries the assistant (App Store Connect's Add for
   Review on the version page). A driven Debug copy's subscribe sheet loaded it from the
   sandbox at once.
3. Calque, then the rest of the fleet.
4. Before tuning the allowance: the Haiku/Sonnet comparison on Filiation and Calque
   (`~/Projects/apps/ai-relay-eval`), deferred on 2026-12-11 to build first. A Geneanet-only
   question cost $0.004 on Haiku and $0.061 on Sonnet, with equally good answers.

## Open

- The relay uses an Anthropic key shared with another project: give it its own workspace and
  key, with a monthly spend limit, before real subscribers.
- `ALLOW_SANDBOX` to "false" before an App Store build ships the assistant.
- The App Store privacy label. The relay keeps no content (counts only), except tools'
  pictures in an app that uploads them (`imageTransport: .upload`), held a day for the
  model to fetch, which the consent sheet says; but whether
  Anthropic's own retention of API traffic ends "Data Not Collected" is not decided; until it
  is, Filiation's `PrivacyInfo.xcprivacy` declares nothing new and says so in its comment.
