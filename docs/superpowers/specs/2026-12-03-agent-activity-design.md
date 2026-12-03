# Agent activity: what an agent says it is doing, shown in the app

Status: approved design, 3 December 2026. Built in 1.12.0. The first consumer is Filiation
(its own spec: `apps/filiation/docs/superpowers/specs/2026-12-03-agent-activity-design.md`).

## Why

An agent filling a genealogy tree, filing a library of scans or matching a sale listing to a
parcel works for minutes, and most of that work happens out of the app's sight: searches on
another MCP server, pages read in a browser, its own reasoning. The app sees only the calls
made to it, and today it shows them as a light that pulses in the toolbar. The person cannot
follow what the agent is doing, nor see who it is talking about, without reading its
transcript in another window.

MCP gives a client no way to push its progress to a server: progress notifications go from
the server to the client, and the stateless revision (`2026-07-28`) has no stream for one to
ride on anyway. So the agent has to say it, with a tool.

## What ships

### 1. `<prefix>_report_progress`, a tool any app adds in one call (`MCPKit`)

```swift
table.addProgressTool(
  prefix: "filiation",
  target: AgentTarget(name: "tree", description: "The tree the task is about: its id or name. Left out, the frontmost window's."),
  mentionKinds: ["person": "a person's id"]
) { report in
  var report = report
  report.target = try await resolveTree(report.target)   // the app's own key, or a refusal
  return try await store.receiver(report)
}
```

Arguments:

| field | type | |
| --- | --- | --- |
| `task` | string, optional | The id the first report answered with. Left out, a new task starts. |
| `title` | string, optional, ≤ 120 | What the task is, said once: "Find the parents of Jean Durand". |
| `message` | string, required, ≤ 500 | What is happening now. Markdown links only (below). |
| `step`, `total` | integers, optional | Progress. Without `total`, the card spins. `step` ≤ `total`. |
| `state` | `working` \| `done` \| `failed`, optional | Default `working`. |
| *target* | string, optional | Present only when the app passes an `AgentTarget`, under the name it gives. |

Answer: `{ task, shown }`. `task` is minted by the server (eight hex characters) when none was
passed. An id the store has never seen simply starts a task under that id: the tool stays a
pure function of its arguments, as the rest of `MCPKit` is. `shown` is false while the person
has turned agent reports off, and the lede then tells the agent it need not report again, so
it stops spending calls on a card nobody sees.

Bad arguments are refused as a tool error naming the field (a message over 500 characters, a
`step` past `total`, a `task` that is not 1–64 letters, digits, `-` or `_`), so the model can
correct the call. The sink may throw too, for a target it cannot place (Filiation: a name no
tree in the library has), and its sentence goes back the same way.

**Gate and annotations.** `ToolGate.always`: a research agent working with writes off must
still be able to report, and the toggle governs the person's data, which this does not touch
(see `ToolGate`'s own note). Annotated `readOnly`: it changes what a window shows, never what
the app holds, and a client that approves read-only tools without asking then lets an agent
report ten times in a task without ten prompts.

**Instructions.** `AgentReport.instructions(toolName:)` is the paragraph an app appends to its
server instructions: report at milestones rather than at every call, link each thing named,
end with `done` or `failed`, stop when `shown` is false.

### 2. Links

The message is Markdown restricted to inline text: bold, italic and links. Two kinds of link
survive:

- `mcp:<kind>/<id>`, a thing in the app (`mcp:person/3f2a…`, `mcp:parcel/94033000AB0123`).
  The app registers the kinds it knows through `AgentMentionResolver`, which, for each link,
  answers `.link(label)` (drawn as a link, labelled with the **app's** name for it),
  `.text(label)` (drawn as plain text, in the app's words: for something the app's own window
  would not name either. Filiation does not use it for living people, since its window shows
  them in full; see its spec) or `.unknown` (drawn as the agent's label, plain:
  an id the agent made up links nowhere). A click calls the resolver's `open`.
- `https:` links, drawn with their host after the label and opened in the browser: an agent
  citing the register page it read is worth a click.

Everything else (other schemes, images, code, headings, lists) is drawn as its plain text. The
text came from an agent that may have read a hostile page; the card can say things, and the
only things it can do are open the app's own objects and an `https` page.

Parsing is a pure function, `AgentMessage.parse(_:)`, into runs (`text`, `mention`, `web`),
tested without a view.

### 3. The store and the views (`MCPKitActivity`, macOS and iOS)

A new product, depending on `MCPKit` and SwiftUI only, so an iOS app can show tasks that
reach it some other way later (below). `MCPKitUI` depends on it.

- `AgentActivityStore` (`@MainActor @Observable`): tasks keyed by id, newest first, each with
  its title, target, state, progress and its messages (the last 50). It keeps 20 tasks and
  forgets the oldest finished one first. Memory only: nothing survives a quit, and in
  Filiation each write's Undo step is already the record of what changed.
  - `isShown` is the person's preference, which the app keeps in line: while it is off no
    window draws a card, the toolbar lists nothing, and `deliver` answers `hidden`. Reports
    are taken all the same.
  - `resolver` is the app's `AgentMentionResolver`, which the card and the toolbar's list both
    draw mentions through, so neither names what the app withholds.
  - `receiver` is the end of the tool's sink: it hops to the main actor and `deliver`s.
  - `dismiss(_:)` hides that task from every window, however much more it reports; a new
    task still shows, and `restore(_:)` (a row of the toolbar's list) brings it back.
  - A task's `phase(now:)` is `working`, `quiet(since:)` once five minutes pass without a
    report while working (an agent that stopped never says `done`; the card says "No report
    since 14:02"), `done` or `failed`. A task the person folded unfolds when it reports
    working again.
- `AgentActivityOverlay(store:matches:)`: what a window draws over its content, where the app
  places it. The tasks `matches` accepts (the app's test: this window's target) are the pages
  of one card, in the order they started (`pages(matching:)`). A card holds the title, the
  latest message, the progress bar or spinner, the step count, a disclosure for earlier
  messages, a close button, and with several pages "‹ 2 of 3 ›". The page shown
  (`current(in:)`) changes only when the person swipes sideways on it (two fingers on a
  trackpad, a finger on a touch screen), presses a chevron or picks a row of the toolbar's list
  (`select(_:)`), when a task fails, and for a task starting while nothing else is under way
  for its target: two agents reporting at once never flip the card under the reader
  (1.12.1). A page that reported since the person last had it on screen puts a dot on the
  chevron towards it (`hasUnseen(_:)`). Closing a page shows the next. The card folds to a
  pill, "+2" for its other pages, when every page has: five seconds after `done` unless the
  person expanded it, or by its fold button; `failed` stays open until closed. On the Mac the
  pointer is a hand over a link in a message (1.12.1).
- `AgentActivityList(store:)`: the tasks as rows, for a popover; a row restores its task.
- `AgentActivityToggle(isOn:)`: the settings row, "Show what agents report", with the
  footnote saying what it does. Each app stores the preference itself.

Every word is looked up in the module's own catalog (en, fr, de, it, es), checked by
`MCPKitUILocalizationTests`, which now scans both UI modules.

### 4. The toolbar button and the status line (`MCPKitUI`)

- `MCPToolbarButton` lists the store's tasks in its popover when the window's environment holds
  an `AgentActivityStore` (`.environment(store)`). An environment value rather than a new
  parameter, so none of the sixteen apps' calls has to change.
- `MCPActivity` keeps the last tool served (`lastTool`, a name from the audit entry, never an
  argument), and `MCPStatusLabel` says it: "Last request from an agent: filiation_get_person,
  2 minutes ago". That is the whole fallback for an agent that does not report, and it stays
  app-wide: one listener serves every window and, in Filiation, closed trees too, so the
  audit line cannot say which window a call was about.

## Left out

- **Who is reporting.** Every client of an app shares one token, `KeychainTokenStore.verdict`
  answers `client: nil`, and the handler is not told the request's self-declared
  `clientInfo`. Tasks are told apart by their id alone.
- **Keeping the log after a quit.** Memory only (above).
- **Reports from elsewhere.** The store takes `AgentReport` values and does not care where
  they come from: `AgentReport.source` is `.loopback` for this tool and `.remote` for the later
  case of a job run by an agent in the cloud, whose transport (a poll, a push) is a design of
  its own. Nothing here assumes the loopback listener, which is why the store and views are
  not in `MCPKitUI`.
- **Inferring a story from the calls.** The audit cannot carry arguments, by design, and a
  report the agent writes says more than anything the server could guess.
