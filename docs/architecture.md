# Architecture and repository layout

iPhone-use provides observations and actions for an external agent operating a physical iPhone. The calling agent chooses the task scope and judges outcomes. It can submit bounded plans and let the local executor interpret intermediate observations. iPhone-use owns device access, reference validity, execution facts, and session cleanup.

The current source supports explicit [standard and runner modes](control-modes.md). Standard uses the [Apple native backend](apple-native-backend.md) for CoreDevice screenshots and HID, with [read-only AXP observations](standard-ax.md) through an isolated native worker and shared device-service transport; runner uses XCTest. Read-only preview and recording run in a separate per-device capture process, independently of both control backends. An active session never switches its control backend automatically.

## Runtime components

```mermaid
flowchart LR
    Agent[External agent] --> CLI[iphone-use CLI]
    CLI -->|bounded task| Plan[Local executor]
    Plan -. opt-in only .-> Planner[Codex app server]
    Plan -->|one current action at a time| CLI
    CLI <-->|Unix socket / JSON| Host[Swift session host]
    Host <-->|standard control| Native[CoreDevice PNG / HID]
    Host <-->|runner control| Runner[XCTest Runner]
    Host <-->|standard observation| AXP[Native AXP worker]
    AXP <-->|shared device service / IPv6 TCP| USB[Owned USB CoreDeviceProxy]
    USB <--> Apps[iPhone apps]
    Native <--> Apps
    Runner <--> Apps
    CLI <-->|explicit preview by device| Capture[Independent capture process]
    Host <-->|optional recording / preview / full-resolution frames| Capture
    Capture <-->|CoreDevice display service| Media[Owned native media stream]
    Media --> Decode[Shared decoded frames]
    Decode --> Preview[Latest JPEG / loopback HTTP]
    Preview --> Service[Persistent device-bound preview service]
    Service --> Browser[Read-only local browser]
    Host -->|Control session lifetime| Viewer[AppKit viewer subprocess]
    Service -->|Read-only frames and gestures| Viewer
    Decode --> Recording[Recording pixel subscriber / MP4]
```

The CLI and host are two process roles of the same executable. A connection starts a host for that session and the selected control backend; runner mode launches the already-installed XCTest app with CoreDevice `--no-activate` and connects to its loopback listener through usbmuxd (USB only). Subsequent CLI calls reuse the host and its control connection. Recording always subscribes to the capture process’s decoded frames. With no preview running, recording opens its own media stream without starting a viewer.

| Component | Owns |
| --- | --- |
| [CLI](../Sources/IPhoneUse/IPhoneUse.swift) | Argument parsing, command dispatch, text/JSON output, and exit codes. |
| [Session client](../Sources/IPhoneUseCore/Session/Client/SessionClient.swift) | Host startup, local IPC, response matching, and transport uncertainty. |
| [Session host](../Sources/IPhoneUseCore/Session/Host/SessionHost.swift) | Serial request execution, device ownership, observation references, outcome classification, and lifecycle coordination. |
| [Observation cache](../Sources/IPhoneUseCore/Observation/Observation.swift) | AX compaction, cached snapshots, queries, pagination, and reference invalidation. |
| [XCTest backend](../Sources/IPhoneUseCore/Backends/XCTest/XCTestBackend.swift) | Standalone Runner process ownership, capability checks, USB loopback transport, and backend cleanup. |
| [Native device-service transport](../Sources/AppleNativeBridge/Transport/CoreDeviceProxy/DeviceServiceTransport.h) | Owned USB/RSD discovery and bounded IPv6/TCP byte streams for services; AXP semantics stay above it. Standard touch and the on-demand keyboard share one HID connection. The pasteboard service uses the paired tunnel. Preview and recording have separate ownership. |
| [Device discovery](../Sources/IPhoneUseCore/Device/DeviceDiscovery.swift) | Device metadata, installed-app queries, and native-tool diagnostics. Only the read-only `devices` listing retries once after an early CoreDevice service connection invalidation. It retains the same permissions and uses a fresh inventory. |
| [Runner setup](../Sources/IPhoneUseCore/Setup/RunnerSetup.swift) / [source build](../Sources/IPhoneUseCore/Setup/RunnerBuild.swift) | Preparing a packaged Runner with local signing, or building a signed Runner from source. |
| [iOS Runner](../Runner/LiveSessionTests.swift) | Screenshots, AX collection, app activation, input primitives, device-side checks, and execution facts. |

The Runner does not own agent-facing observation IDs, short references, snapshot caches, or task strategy. It receives resolved targets or coordinates from the host. Element actions use fresh AX identity binding; coordinate gestures use screen-context and local fingerprint checks. The host interprets returned execution facts as `completed`, `not_dispatched`, or `unknown`.

The host and native Xcode project depend on the local static Swift package [IPhoneUseRunnerSupport](../packages/runner-support/Package.swift). It contains shared AX identity/path algorithms, explicit input primitives, geometry, image comparison and bounded validation. It imports neither XCTest nor `IPhoneUseCore`/`AppleNativeBridge`; actual XCTest element access and Objective-C adapters remain in `Runner/`. The Runner links the package product instead of compiling individual Core source paths. Static linkage adds no embedded framework or runtime resource bundle. The production build does not depend on local experiments, an installed test Fixture app, or XcodeGen.

## Bounded execution in Standard mode

The agent chooses a plan and reviews the final observation. Single actions and batch steps enter the same host queue. [DeviceExecution](../Sources/IPhoneUseCore/Execution/DeviceExecution.swift) starts one cache transition, claims dispatch once and records the outcome before sampling the screen. A pre-dispatch rejection can publish the rejecting frame. After an input attempt, the [observation plan](../Sources/IPhoneUseCore/Execution/ActionObservationPlan.swift) can replace a failed read without access to the dispatch closure. The observation reports what the device exposed. Only the caller can decide whether the task succeeded.

The optional `start` adapter groups local capability checks, device selection, connection and observation under one client call. A borrowed session keeps its original owner. Protocols requiring separate connection and observation still use those calls.

[Standard operations](../Sources/IPhoneUseCore/Actions/StandardCommand.swift) define the shared in-app gestures, typing and key presses. `BatchPlan` also supports observation, waits and list searches. `BatchExecution` passes each step to the same serial device queue. A step may repeat a previous one. The host uses the current observation for each request. Only taps and list searches address elements. Later references to the initial observation follow the same object on the same AX connection. A tap followed immediately by typing can use a lightweight preview receipt. The client receives the new observation ID and display context without a list of controls. It checks cancellation between the two requests and reports each action separately.

The executor accepts a request function, a monotonic clock and cancellation. Its decisions depend on typed frame and action facts. A different planner can supply the same bounded requests without owning the transport or receiving every frame. Preview events wake local capture consumers. A frame notification alone grants no control rights. No model, account or background screenshot uploader is required by the executor.

[Task execution](../Sources/IPhoneUseCore/Execution/Task/TaskExecution.swift) adds conditional navigation and reading to the same queue. It binds visible controls from the current in-memory snapshot, uses local Vision recognition for missing text, and retains bounded reading evidence without reusable action targets. The task can consume a settled video frame between reading swipes without requesting a tree. The display, live preview owner, guard lease and generation must still agree. A visual receipt has no AX nodes. A new control selection or a handoff uses a current observation. A released reading gesture can supply evidence even when the text and page counter stay in place. A preflight refusal may rebind a search field only when nothing was dispatched.

The [continuous loop](../Sources/IPhoneUseCore/Execution/Task/TaskExecution+Continuous.swift) takes an ordered route, literal queries, an optional result and reading conditions. For a new approved Standard app route, [`start-local`](../Sources/IPhoneUse/StartLocal.swift) owns a fresh connection, captures the origin and opens the app before handing the current page directly to that loop. Optional Home, scope and idle-search checks run at the relevant boundary. The Codex adapter can close its created session after capturing the result of a completed nonempty route. The CLI keeps it available for continuation. In an existing session the default entry is `run_local`. Both use the caller’s plan without starting a model. The host accepts an observation-bound, single-use checkpoint if it needs a decision. `resume_local` consumes the checkpoint and retrieves its current observation in one host request. It replaces the blocked step or changes the remaining route. An input with an uncertain outcome cannot create a checkpoint. Individual commands and `task` remain available. Separate calls from an agent cannot be combined retroactively.

A standalone `delegate-codex --device` starts its [Codex planner](../Sources/IPhoneUseCore/Execution/Task/CodexTaskPlanner.swift) alongside a new Standard connection. When the destination is known, the planner can propose a conditional route during startup. When planning depends on the opening view, the first request includes the screenshot and any available AX projection. The executor checks the destination and required conditions before acting. If the opening view has no AX identity, the planner can inspect the screenshot directly before acting on a speculative route. The requested application remains a scope for the route. It does not become an observed foreground identity. Explicit caller requirements such as a title or empty search field continue to apply. If a condition needs interpretation it holds the proposal for review. Only the standalone form releases its own session.

The planner uses the user's ChatGPT login through the local [Codex app server](https://learn.chatgpt.com/docs/app-server). It has no phone controls. [Startup](../Sources/IPhoneUseCore/Execution/Task/CodexStartup.swift) overlaps creation of an empty read-only thread with tool discovery. The planner waits for both replies and all tool pages before sending the goal, scope, progress or screenshots. Later turns include new or updated evidence and the current view. A new action requires a live observation. A final answer can cite evidence from earlier views. The [transport copy](../Sources/IPhoneUseCore/Execution/Task/PlannerImage.swift) may use high-quality JPEG for large opaque images when it saves at least 20% at the same pixel dimensions. Original captures remain unchanged. Planner timing separates elapsed time, overlap and actual wait, with per-turn image byte counts and time before and after the first output delta when available. The first turn uses the route protocol. The first review adds the evidence and correction protocol to the same thread. A streaming hint can move a read-only refresh into planning time. Only a completed and validated response can supply a step. See [privacy](privacy.md) and the [task contract](../skills/iphone-use/references/task.md).

A [visual choice](../Sources/IPhoneUseCore/Execution/Task/TaskVisualChoice.swift) after a standalone search can start with a [picture alone](../Sources/IPhoneUseCore/Backends/AppleNative/Capture/TaskResultView.swift). The image has no input ID. On an empty surface or a page of flat placeholders, the [local observer](../Sources/IPhoneUseCore/Execution/Task/TaskArrival.swift) briefly follows fresh preview frames for content. In a visual choice, a faint border with an empty body or a large flat gap within faded content can suggest a transition. Only fresh video can fill that gap, within the existing sampling window. A clear line of text can stand on its own. An absent stream or a missed sample leaves the latest available picture for review. This sampling hint cannot determine success or trigger another submission. A request to refresh a loading page preserves the outstanding choice and reading plan. It takes a fresh picture from the preview or native capture without starting a tree read. A streamed operation can start observation while the planner finishes. A point on a visual choice needs a fresh image and the application, layout and overlay structure. It skips remote candidate enumeration and grants no element references. A named operation can request candidates, including when it supersedes a point hint. With no hint the completed decision selects the same observation path. Only a completed decision can dispatch input. A known next query or named result can go straight to the combined observation.

For tasks that need separate entries, the planner can specify the number of visits before seeing the list. It chooses the actual entries on screen. After a selection, standalone delegation retains the opening and can read nearby content locally. If several faint lines appear above a large blank area, the reader can take newer video frames within the first-frame window. A missing frame still leaves the current picture available. An explicit next step takes precedence. The same thread receives new observations grouped by entry, including earlier headings and reading stops. It decides what the evidence establishes and when to change course.

Delegation tracks [input goals](../Sources/IPhoneUseCore/Execution/Task/TaskInputHistory.swift) by their order in the request. An in-place refinement can reuse the previous query. A known destination bar allows direct entry. When the opening shows only a generic search control, the thread chooses where to open the destination. It also plans independent destinations from each landing screen. A replan executes the new fragment and returns the resulting view without carrying an old queue across the transition. Edit history describes the observed field and dispatch outcome. It grants no authority to retry an uncertain action. The planner can deliberately enter the same text again using current controls.

An explicit `point` uses the supplied screen points, including after a refresh on the same display. Its caption is descriptive. An explicit `select` forwards the current element reference to the host even when the compact projection omitted that row. A cross-observation selection can follow the same object on the same connection. The executor never substitutes a similar title or promotes an evidence-only frame to an actionable reference.

[Visual history](../Sources/IPhoneUseCore/Execution/Task/TaskPictures.swift) retains up to four unsent views, expanding to six when several searches need comparison. The first painted document view and query results have priority over intermediate views. The evidence ledger records an empty editor independently of its picture. In a long read the section and expanded view can replace the editor image. After sustained motion, a quiet, stationary body can return the evidence to the same thread for review. This signal alone cannot establish that a field is absent. A live filter can show a result above the keyboard. The planner receives the search order and the associated observation IDs. Identical pixels travel once per thread, even when their AX labels differ. A control refresh for a visual point can omit a redundant picture from the next review while keeping its own AX, receipt and observation ID. The executor prepares transport copies in the background and releases them after delivery. Local tool replies keep their existing PNG limits.

On a standalone launch the planner returns the known route in one turn. It can leave the steps empty when it needs to interpret the starting screen. A streaming hint about planned work lets the serial executor refresh an expired view while the planner finishes. Partial output never supplies actions. A complete plan and current device evidence are required. Each correction describes only the fields for its operation. The planner and executor share the same allowed field sets.

In either continuous mode, if the video stream times out after a search Return or reading swipe, the executor can capture a fresh native image and AX together. This single observation carries no stability claim. The result observer can read a loading page again without repeating input. Composition, ordinary keyboard actions and active scrolling retain their own sampling policies.

The [delegated controller](../Sources/IPhoneUseCore/Execution/Task/TaskExecution+Continuous.swift) sends interpretation failures to the same thread with the current view, AX, dispatch facts and remaining goal. An unchanged view can carry a new outcome. The planner may correct the route or answer from evidence without executing a redundant part of its first plan. Corrections use the same thread and overall deadline. A control name that could imply a mutation requires context. The planner can identify an authorized read-only entry for the immediate step. Direct value controls stay outside read-only navigation. A missing release, uncertain write or pending restore never authorizes a retry.

When the planner explicitly requests a lookup only if missing, a query can locate a [named destination](../Sources/IPhoneUseCore/Execution/Task/TaskVisibleDestination.swift). The delegate can open a unique match on the current screen, including rows revealed by opening or focusing search. The executor uses the current AX projection or an available visual title. It records the selection without crediting a search. Explicit typing, scoped searches, rewrites, ranked results and caller-supplied local routes keep their original steps.

A continuous result choice can skip an autocomplete row, its text children and its image captions when they share the result's title. If the list is still loading, the executor can use a newer view. When a delegated named choice has no match, one letter out of place in a Latin title can prompt a [second reading](../Sources/IPhoneUseCore/Execution/Task/TaskCaption.swift) of the same image. The fast reader must see the exact title on the same unique line. The full reader supplies the location. Ambiguous rows return to the thread before scrolling. If the final request was never dispatched and no current frame exists, a standalone delegate can answer from the archive alone. This review exposes no live targets and cannot submit an action.

The delegate uses a single [monotonic deadline](../Sources/IPhoneUseCore/Execution/Task/TaskTiming.swift) for connection, planning, corrections and device execution. Device actions, observations, steps and planner turns are separate measurements. None limits the length of a task. Each reading segment still has a requested extent. Cancellation stops new work and interrupts planning. A started device operation drains before cleanup, so the final receipt may arrive after the deadline.

For a search that requires choosing entries, the delegate presents the result list before scanning individual details. A known title can still open directly. [Item evidence](../Sources/IPhoneUseCore/Execution/Task/TaskItems.swift) records the intended entry, source observation and subsequent evidence separately for each entry. A field mention never proves its value. When the text window fills, recent content can replace earlier pages. The same thread retains evidence already delivered.

[Reading progress](../Sources/IPhoneUseCore/Execution/Task/TaskBrowseProgress.swift) compares body text positions and existing visual samples, including when a timer or video changes. A completed swipe can leave the list in place. A subsequent gesture can start in another vertical band. A repeated region or continued lack of movement returns the outstanding plan, attempted paths and current evidence to the planner. This signal never defines the end of a document, a failed task or permission to repeat uncertain input.

For a scoped search the local executor can open the verified title menu and resolve the scoped search entry on the new screen. If the planner defers a visual choice, a confirmed selection with a live gallery counter or a current media pane can start up to two requested page turns before review. A section heading just above the viewport can be associated with a visible disclosure row when the current tree, a previously seen sibling and continuous page content agree. The live row and its chevron still determine whether it can be expanded.

For a specific passage the delegate can choose [local content location](../Sources/IPhoneUseCore/Execution/Task/TaskLocation.swift). The executor reads the visible body, then uses a document search control, outline or local scan as needed. It reuses a matching filter, replaces a different query and lets live results settle without an app-level Return. A counter can precede the document jump. The reader keeps a clipped heading or caption with the adjacent body, and passes unresolved choices back to the same thread with their observation IDs. The planner judges the answer. Explicit taps, typing, swipes and label searches keep their own semantics.

When a document toolbar temporarily displays a secondary function, the locator reads the new surface locally. It can use a visible passage, a delayed menu entry or a different mode's launcher. It resolves that launcher from the current observation. If the path loops or remains unclear, the same planner receives the observed menu states and route.

[Preview warmup](../Sources/IPhoneUseCore/Media/Preview/TapPreviewWarmup.swift) reports a failure code independently of frame readiness. Background discovery can bind a healthy stream while the device uses native observations. Discovery reads status only. It cannot acquire media, stop another owner or revive an explicitly closed binding. For a dispatched gesture, [post-action sampling](../Sources/IPhoneUseCore/Media/Preview/PreviewTapRequest.swift) uses the release receipt and its monotonic timestamp independently of pre-input diagnostics. Each published observation still records its actual source.

The reader checks requested terms against the current AX labels before starting OCR. A section lookup can use an already visible content panel while the image finishes rendering. Continuing a read past a matched cue retires that cue for the next segment. An exact [identifier match](../Sources/IPhoneUseCore/Execution/Task/TaskReadIdentity.swift) can link a requested term to a renamed control. The reader keeps the visible label, value and observation ID for review, including conflicting values on different rows. This evidence can pause reading. It cannot select a control or certify the final answer.

The delegated planner can place a sequence of named navigation steps inside a selected result. The reader keeps low-confidence heading captions separate from actionable text. An exact caption can prompt a look at the current section or a fresh AX lookup. When a new list shows enough entries but the requested word appears only in the heading, the planner sees the initial rows for review. Only matching row titles count towards a requested minimum.

For an opening passage, the planner can request a preview of the first prose in a document. The reader uses [line wrapping and alignment](../Sources/IPhoneUseCore/Execution/Task/TaskReadCondition.swift) in the existing recognition result. It preserves the first view and the likely passage for the same thread to inspect. The thread can answer, continue or choose another section. A passage hint cannot certify the content of a paragraph.

During continuous reading, a new full-size [reading frame](../Sources/IPhoneUseCore/Execution/Task/TaskReadingSurface.swift) can follow a temporary resolution change. The device, display, decoder orientation, preview owner and generation must agree. Directional movement of the document body can confirm progress by itself. A [short scroll](../Sources/IPhoneUseCore/Execution/Task/TaskReadBoundary.swift) following longer movements can pause the reader for review. It cannot prove that an item is missing. If the heading scrolls away before the body renders, the reader keeps the heading and the first visible passage together for review. All continuous reading swipes can use the short preview sampling window. A standalone reader can finish with a visual observation. When the session remains open, the last swipe can include current controls so the caller can keep working.

The continuous [row lookup](../Sources/IPhoneUseCore/Execution/Task/TaskLookup.swift) reuses the image used to measure scroll progress. A weak or split caption, or a matching row with unresolved visibility, can trigger one AX refresh before the next swipe. The executor repeats the lookup on that observation. Weak matches carry no authority to tap or report a successful find.

Standard keyboard commands carry an observation ID and never select an application element. When a search needs focus, the local or delegated task issues a separate tap. A search bar can expand into a different editor when tapped. After the tap is released the executor uses the keyboard with the new observation. The OS chooses the responder. An AX read can describe the recipient, its value and the active keyboard layout. The executor does not request fresh evidence of focus to send a key.

Explicit edits keep their text, mode and order. The caller and the delegated planner can request a point or element tap, typing and a key press in one plan. A [search surface](../Sources/IPhoneUseCore/Execution/Task/TaskSearchSurface.swift) can use keyboard evidence independently of editor metadata. Remembered unsuccessful entry choices guide automatic lookup within the task. Explicit commands bypass this lookup. A query for the exact text already in the focused editor may submit directly unless the caller asked for an edit. A submit request stays separate from input-method selection. An application that filters as the user types can provide evidence for the thread. Only a live query with submission disabled omits the requested submit phase.

[Search evidence](../Sources/IPhoneUseCore/Execution/Task/TaskSearchEvidence.swift) distinguishes the input record, a live filter, a visible status and text carried over from the previous page. A standalone delegate can take one later view after a terminal live edit when the response is unclear. A search follow-up after an empty preview can take a native image alongside the AX read. The same thread judges the result even when the read adds no information.

Ordinary and delegated edits use the [same planner](../Sources/IPhoneUseCore/Execution/Text/TextInputPlanner.swift). It considers the entire request before sending an editing shortcut. The [keyboard session](../Sources/IPhoneUseCore/Backends/AppleNative/Input/NativeKeyboardSession.swift) reads the active layout and, when needed, selects a supported source in the system Control-Space menu. The menu highlight can be the next source. Restoration uses the recorded initial layout. Layout and candidate observations belong to the current edit.

If the keyboard cannot reproduce the text, a connected `NativeTextInsertion` provider can offer an insertion for the requested mode. The default configuration has no provider. For whole-field replacement the host can set the value over a [separate AX connection](../Sources/AppleNativeBridge/AXP/AXPText.m), select one original character by UTF-16 range and retype it with HID to notify the editor. This gives limited undo. The AX reader remains read-only. An unavailable route can fall back to paste before the first write. Once delivery is possible, report progress without trying a second input method.

[Keyboard text plans](../Sources/IPhoneUseCore/Execution/Text/KeyboardTextPlan.swift) run inside one native edit. The host uses the active system keyboard, splits text into words, literal runs and line breaks, and sends an editing shortcut only once. The standard tools and delegated search share local Pinyin transcription and [candidate selection](../Sources/IPhoneUseCore/Execution/Text/KeyboardSelection.swift). A private AX read on the editor’s connection can project the floating system keyboard and the current responder. An exact match with a visible numbered candidate supplies the shortcut. Missing choices, expansion and touch selection use full AX. The projection never supplies a public observation or a touch target. A partial dispatch leaves its progress in the receipt and never triggers a paste or automatic replay.

Continuous search hands the requested text to the same device planner. [Pending input](../Sources/IPhoneUseCore/Execution/Task/TaskSearchKeys.swift) describes composition visible after an edit. The [composition loop](../Sources/IPhoneUseCore/Execution/Task/TaskComposition.swift) finishes the word independently of the application's submit action. It prefers the keyboard's actual shortcut for a matching candidate. Chinese conversion can continue in segments. A word still composing in a phonetic layout needs a literal match. The executor can observe a late candidate strip, expand it and select an unnumbered word on the current system keyboard. Only phonetic conversions use candidate scrolling. A literal can use the visible strip or one expansion to reveal a clipped word. [Page tracking](../Sources/IPhoneUseCore/Execution/Text/KeyboardPages.swift) retains the candidate text for the current word and discards the old coordinates. It never infers the key from the row order. Live filters need no application Return. Text from an unfinished spelling can help distinguish a pending status from a new response.

The virtual keyboard gives the input method extra time between Pinyin letters. When a fully released spelling appears with reordered letters in the same editor, [local correction](../Sources/IPhoneUseCore/Execution/Task/TaskSpellingRepair.swift) can clear it with the field's clear control or cancel an active numbered composition with Escape. A new insert uses the empty editor in the resulting observation. A partial spelling or uncertain delivery never triggers a rewrite. The same thread can resume candidate selection or request a correction for a missing word separator. The executor keeps the correction separate from submission and avoids tapping the app's moving autocomplete rows to finish an edit. Unknown layouts retain their ordinary input paths.

A failed keyboard selection can still return a usable observation. The delegate keeps the original outcome and shows the same planner the current image, AX, dispatch facts and unfinished edit. When all letters were released and the same editor shows the complete Latin spelling, the planner can resume selection or open an actual result with a new action. Leaving that edit retires its pending selection without claiming a submission. Unresolved delivery permits only evidence review.

When the host reports a failed capture after release, the continuous loop can request a new observation. It preserves the original receipt and checks the outcome against the new page. Only an explicit pre-dispatch refusal with no input evidence allows the executor to resolve the same action again. A page turn can resume at a confirmed index after the counter fades if the media surface and surrounding content remain identifiable.

## Session lifecycle

1. `connect` resolves the device, acquires its lock within the state directory, starts the backend, and returns a session ID after readiness checks.
2. Independent CLI processes send requests through the session's Unix socket. Device requests run serially; the host retains observations between calls.
3. Starting a new observation invalidates previous references. The cache keeps the latest two successful observations; `inspect` can read a retained snapshot without making its references current again.
4. Before a device action, the host resolves the reference and marks existing references pending. Completion, an unknown outcome, or a detected target change invalidates them. A confirmed pre-dispatch rejection can preserve them when no other invalidation occurred.
5. `disconnect` stops admission, finishes accepted work, and releases the session's resources. Idle expiry follows the same cleanup path. Socket and observation files are removed; diagnostic files may remain.

In standard mode, after AX automation preparation, the host prepares the AX and screenshot workers concurrently and waits for both results. It signals readiness over a private socket pair. The creating CLI then checks status and confirms the handoff on the same socket. Runner keeps polling for authorization progress and status and confirms over a one-way pipe. EOF before confirmation cancels startup and schedules cleanup. A confirmed host survives the CLI's exit. Borrowed sessions do not participate in this handoff. If the disconnect reply is lost, the client may recover the matching session and request ID from the exit receipt. Without a matching receipt the outcome remains unknown. The client never repeats the request.

Each new host holds a lock on its private session directory. A local helper waits for that lock to be released and removes a leftover observation cache and IPC socket even if the host was killed. This helper has no phone connection and produces no device cleanup receipt. Killing both processes or losing host power can still leave local files. Device-side AX recovery follows the [AX automation journal](standard-ax.md).

The idle timeout defaults to 30 minutes and accepts `s`, `m`, or `h` units through `connect --idle-timeout`. Successful `apps`, `observe`, and `inspect` renew it when they finish. Valid `open` and locally resolved action requests also renew it, including unknown outcomes. Argument/reference failures do not renew it. `status` checks health without renewing the timeout. Accepted, queued, or running requests are protected from idle cleanup.

The host does not automatically replay unknown actions or restore old references after restarting. See [observations](observations.md), [actions](actions.md), and [screen guards](screen-guard.md) for detailed contracts.

The CLI's optional action `--observe` composes two existing host requests and returns their responses separately. It needs no new host or Runner protocol and does not reserve the serial queue between requests. Observation failure cannot overwrite action facts, and neither operation is replayed. See the [combined response contract](actions.md#动作后观察).

## Display identity

CoreDevice's single active display is authoritative on multi-display devices; `primary` can name an inactive outer screen. Ambiguous or incomplete activity fails closed. Older single-screen inventories without activity flags must have one integrated primary display. Additional displays must be non-primary wireless entries with the backlight off or empty slots with all-zero bounds. Empty slots must be wireless-only with unknown backlight or external-only (TVOut) with the backlight off. An unknown backlight alone never establishes that a display is unused. Screenshot capture binds the display's unique identifier, while Runner screenshots and coordinate windows match its numeric display ID. Runner normalizes screenshot orientation before image comparison and uses the selected display's screen-point bounds. A display change invalidates prior input targets.

CLI and Runner require matching `displaySelectionVersion=1` support. Startup and explicit Home navigation activate SpringBoard through XCTest; bootstrap still requires XCTest's real background notification. Neither an acknowledged button event nor a successful navigation call proves the destination screen.

## Shared native preview and recording

An explicit `preview --device UDID` starts a per-device capture process and a read-only loopback viewer. It does not create or require a control session, HID, Runner, UI Automation authorization or an unlocked-screen preflight. Capture uses CoreDevice topology and decoded frame orientation, never XCTest observations. A private per-device process lock fences media ownership separately from the control lock. Existing session preview commands delegate to the same capture process. Viewer startup failure is reported separately from control startup.

The viewer service persists device-scoped random capabilities under the private configuration directory; it accepts authenticated source registration over a private Unix socket and never persists source URLs or frames. Source leases and browser decode-generation checks isolate reconnections. The capture process owns its own cancellation and topology timer. Control disconnect or idle expiry releases a session’s own background preview and leaves independent previews running; explicit preview stop does not close control. Recordings reuse the capture process and are associated with the requesting client's owner ID; disconnect ends only that owner's recording. Capturing preview never renews the control idle deadline. After all media consumers stop, the capture process exits following ten idle minutes. HTTP remains read-only; geometric gesture receipts are optional asynchronous decoration and cannot delay/fail input.

The session host binds its AppKit window to its own warm lease. Reuse preserves a closed window. Promoting the preview to independent capture revokes the old window even when the video stream stays the same. Runner can start a managed preview before authorization. Its control and observation path stays on XCTest. Setup verification releases only its own video and reports any unconfirmed cleanup.

Standard tools and continuous plans share the same [gesture geometry](../Sources/IPhoneUseCore/Backends/AppleNative/Input/GestureGeometry.swift). The host [binds the display](../Sources/IPhoneUseCore/Backends/AppleNative/Input/NativeInputFrames.swift) and sends a concrete action once. Comparing pixels is opt-in. A queued release and a new observation allow the next independent action. The transport receipt retains its `unknown` outcome.

Standard observations can use native screenshots or fresh, full-resolution decoded frames from a ready preview. The viewer’s JPEG is never used for control. Visual input guards retain the observation’s image source, validate display identity, orientation and geometry, and compare target pixels. An explicit coordinate gesture comparison may reuse the latest full-resolution frame after verifying that the preview stream is healthy and idle. Preview-backed visual checks require fresh lock and active-display checks before and after frame acquisition. During a visual check the host decodes the PNG once, retaining the original oriented image for guard comparisons while computing the fingerprint in sRGB. Home uses the current session’s observation ID without checking screenshot age or pixels. A pre-dispatch preview frame can help detect the transition after Home. See [screenshots and input](apple-native-backend.md#screenshots-and-input). Unknown input is never replayed. Independent capture still refuses to replace another application's native media stream.

Full-resolution input checks, post-action sampling and the frame refresh during AX capture share a decoder notification mechanism. Readers subscribe before checking the latest frame and wait only when no eligible frame is available. A new frame, a source change or a closed request wakes the reader. Each reader rechecks the binding and frame eligibility on the preview queue within its original deadline. A gap in the frame sequence restarts the stability window. The capture process compares the selected frame with a newer one during the AX read and exports only the newer PNG. Losing the preview binding during a visual guard blocks dispatch. Losing it during post-action observation discards the preview result and triggers native observation.

For conventional native screenshot sampling, a visible change from the first post-action sample can shorten the observation period once the full stability window passes. Unchanged screens, reversals, display changes, explicit exclusions and stability that depends on local pixel tolerance retain the usual minimum period. Ordinary taps on the native screenshot path use a separate adjacent-frame comparison. See [post-action observation](actions.md#动作后观察) for timing and fallback rules.

`NativePreview` keeps only the latest JPEG and uses two bounded CPU conversion slots; superseded results are discarded. The source target is 30 fps with JPEG quality 0.7. The browser requests its screen aperture × DPR; one shared encode follows the largest active viewer demand (five-second expiry), capped at actual source pixels including reduced active rectangles. Bootstrap and legacy clients use a 960-pixel longest edge. Resolution revisions discard superseded asynchronous encodes and re-encode quiet frames without changing source ownership. Receiver and snapshot decode queues use `userInitiated` QoS, with separate queue-wait/decode timing. Core Image exports JPEGs directly; conversion and compression are reported as one combined duration.

When a full-resolution frame is available, the capture process prepares the recording encoder before subscribing and starts the recording clock after preparation. This keeps cold encoder setup off the bounded pixel queue. A cached first frame must be at most 500 ms old. Otherwise the recorder waits for a fresh frame. See the [recording contract](runner-recording.md) for timing and omitted frames. The recording writer releases encoder resources before complete file validation. Resource pressure can still cause stalls or recording backpressure; stable 30 fps has not passed acceptance.

Read-only preview accepts a negotiated smaller canvas only when its aspect ratio matches the bound display within one pixel of rounding. Native screenshot geometry retains its stricter native-size checks; recording keeps its existing geometry policy. Independent capture validates decoded frame geometry against CoreDevice topology without requesting an XCTest screenshot.

After a successful media rebind, known transient read failures or geometry conflicts may defer validation while the replacement source remains healthy. Each binding gets at most three samples and starts no further sample after six seconds; each underlying read is separately bounded. A fresh CoreDevice topology read must identify the same physical display surface, with frame geometry matching its current direction. Persistent geometry conflict, media loss or identified transient read failures retain the preview publisher and URL, end the recording segment, and release owned media. Only acknowledged stream and tunnel cleanup permits a fresh connection, with retry delays of 2, 4, 8, 16 and then 30 seconds until validation succeeds. Recovery clears stale pixels, rejects recording admission, and never restarts a recording or replays input. Explicit stop/cancellation, uncertain media startup, unconfirmed cleanup, malformed replies and identity failures do not enter automatic recovery.

The browser clears old-generation pixels while retaining the last confirmed aperture. For the exact Duo product identifier, only frames matching its known inner or outer aspect ratio select the corresponding independently drawn frame. A two-sided hinged presentation bridges the switch after a valid new frame arrives, using only that new generation’s pixels on the appropriate faces. The presentation reuses pixel-free bezel snapshots, follows current-generation decoded frames, and hands off at matching geometry without a two-image crossfade. Old-generation pixels are never retained for the transition; cancellation removes all presentation images. Reduced motion uses a fade. Replacement generations and hidden pages cancel active animation.

For paired device media, the receiver looks for an up point-to-point interface with a distinct local address in the device’s unique-local IPv6 /64. A concrete point-to-point peer must equal the device address. Without a concrete peer, the interface must report an exact /64 mask. A VPN with only a /128 address cannot qualify by prefix alone. A unique match scopes both UDP source selection and the RTP/RTCP socket to that interface so a VPN cannot redirect the default source selection. With no match, normal system routing applies. Ambiguous matches or a failed interface bind stop media setup.

On an unchanged display surface, recognized complete-frame RTP orientation tags rotate the read-only preview without replacing its media stream or clearing its JPEG. They never authorize observation pixels or input coordinates. Periodic CoreDevice topology and media-health checks retain recovery for unknown tags, conflicting geometry and decoder loss. A recognized frame rotation ends the fixed-orientation recording segment before the new axes are written; preview continues. Explicit recording startup may still resynchronize stale system metadata through owned-stream cleanup. See [local preview](local-preview.md) for the current implementation, lifecycle, usage and limitations, and [testing](testing.md) for validation procedures.

## Repository layout

```text
iPhone-use/
├── .agents/plugins/                 # Codex Git marketplace
├── .claude-plugin/                  # Claude Code Git marketplace
├── .github/workflows/               # CI and release workflows
├── Package.swift                    # Executable, core library, and test resources
├── Package.resolved                 # Pinned Swift dependency resolution
├── Sources/
│   ├── IPhoneUse/                   # CLI entry point
│   ├── AppleNativeBridge/          # macOS Objective-C runtime adapters
│   └── IPhoneUseCore/
│       ├── Session/                # Client, host, lifecycle and session storage
│       ├── Actions/                # Validated actions and input requests
│       ├── Observation/            # Complete AX cache, references and presentation
│       ├── Backends/               # Shared contract; AppleNative and XCTest adapters
│       ├── Execution/              # Single-dispatch engine, observation planning and bounded tasks
│       ├── Media/                  # Streaming, decoding, recording and preview
│       ├── Device/                 # Discovery, display metadata and device locks
│       ├── Transport/              # IPC, USB and Apple service transports
│       ├── Setup/                  # Runner build, signing and installation preparation
│       ├── Configuration/          # Mode, preview and timeout configuration
│       ├── Output/                 # Agent-facing formatting
│       └── Utilities/              # JSON and error helpers
├── packages/runner-support/         # macOS/iOS static package; no host/runtime dependencies
│   ├── Sources/IPhoneUseRunnerSupport/
│   └── Tests/IPhoneUseRunnerSupportTests/
├── Runner/
│   ├── IPhoneUseRunner.xcodeproj/   # Shared project and scheme
│   └── LiveSessionTests.swift       # Device-side Runner
├── Tests/IPhoneUseCoreTests/
│   ├── Fixtures/Observations/       # Sanitized AX regression data
│   ├── Support/                    # Synthetic image/network helpers
│   └── <responsibility>/          # Mirrors Core responsibilities, in one test target
├── docs/
│   ├── examples/observe/            # Curated CLI output example
│   └── *.md                        # Public guides and architecture
├── scripts/                         # Engineering tools grouped by responsibility
├── skills/iphone-use/                # Canonical skill, client adapters and preflight
├── plugins/iphone-use/               # Generated self-contained dual-client plugin
├── packaging/homebrew-tap/          # Tap setup and update workflow
├── README.md                        # Default English entry point
├── README.zh-CN.md                  # Chinese entry point
└── LICENSE
```

Commit files needed to build, test, distribute, or understand the public project. Keep the Swift lockfile, shared Xcode project/scheme, release scripts, and sanitized test fixtures in Git. Xcode user settings are local; do not ignore all `.xcodeproj` files.

Codex starts the plugin’s local Python MCP server over stdio. The server validates the executable selected by preflight and invokes the CLI once per phone action. Device input and observation identity remain the CLI and session host’s responsibility. The server delivers the CLI receipt, PNG and Compact AX together. For deferred AX it reads the full UTF-8 document from the same session and observation cache entry. A delivery error preserves the original action receipt and any available image or text. If the client cancels an in-flight start, the server waits for its final receipt before releasing a confirmed newly created session or stopping that specific recording. A borrowed session stays connected. Other client adapters use the CLI directly.

The shared skill includes the client instructions and preflight script. Edit `skills/iphone-use/`, then run `python3 scripts/plugin/sync-plugin.py` to update the committed distribution. CI rejects drift. The [public website](https://iphone-use.com) is maintained in the separate [iphone-use-website](https://github.com/HughLee824/iphone-use-website) repository and deployed through Cloudflare Workers Static Assets at `iphone-use.com`. The public client installation path is documented in [public access release](public-access-release.md).

Test inputs belong under `Tests/IPhoneUseCoreTests/Fixtures` and are loaded through SwiftPM's resource bundle. `Package.swift` explicitly copies the JSON and PNG inputs; fixture documentation is excluded. Individual copies appear at the bundle root and preserve image bytes. Add new fixture files to the manifest deliberately. Tests must pass in a fresh checkout without `.local/`, private device captures, or files under `docs/examples`. Published examples should illustrate the current interface, use placeholder paths and IDs, and identify any omitted media.

SwiftPM discovers source files within each target's conventional `Sources/<target>` or `Tests/<target>` directory. The root package uses only the bridge, Core, CLI and Core test targets; RunnerSupport has its own package and tests. Repository documentation, brand assets, scripts, the Runner Xcode project and local archives are outside those target roots and are not compiled or bundled by these manifests. Their presence in an editor's package navigator does not make them build inputs.

See the [engineering tools directory](../scripts/README.md) for check, release, plugin, device and brand tool ownership. The root `scripts/check.py` remains the shared orchestration entry point.

## Engineering checks

Run `python3 scripts/check.py` from a full-Xcode macOS environment with SwiftLint and Node.js 22+. Local development, CI and draft releases use this same device-free entry point. It checks documentation links, runs strict lint, builds the CLI, runs the independent shared-package and Core Swift tests plus Objective-C runtime doubles, supplies the built CLI path to Python integration tests, runs all Node test files, builds the unsigned iOS Runner, and checks/packages the plugin. A missing CLI is an error in this full check, rather than a silently skipped integration suite. Build concurrency defaults to two jobs (`--jobs` can override it).

Core directory grouping does not introduce additional Swift module boundaries. The shared package is the one extracted module: dependencies run from Core and Runner to it, never back to either consumer. Its public declarations are the repository-internal cross-module contract, not a separately versioned SDK. Keep type extensions together and assign files by responsibility, not by `Native`/`Runner` prefixes. `SessionBackend` belongs to both adapters; media implementation is shared by both modes. Resource fixtures remain at the Core test target root and load through `Bundle.module`. AX/path, input primitive and XCTest-default tests run independently in the shared package; tests that exercise host serialization, observations or native capture remain in Core. Root `swift test` does not run dependency-package tests; `scripts/check.py` runs both suites explicitly.

The retired XCTest attachment recording experiment was removed; its findings remain in [Runner recording](runner-recording.md). The ordinary `NativeTextProbe` App and current acceptance tools remain available for physical-device validation. Device tests are explicit and are not part of the automated check entry point.

## Local-only files

The [.gitignore](../.gitignore) separates local development material from the public tree:

| Local material | Location or pattern |
| --- | --- |
| Swift/Xcode build output | `.build/`, `.swiftpm/`, `build/`, `DerivedData/`, `*.xcresult/`, `*.xcarchive/`, `*.dSYM/`, `*.ipa` |
| Personal notes, investigation logs and raw device evidence | `.local/` |
| Archived early device experiments and evidence | `.local/spikes/` |
| Archived design drafts, previews and video projects | `.local/output/`; final public brand assets live in `assets/brand/`. |
| Original observation drafts and captures | `.local/`; only curated examples and sanitized test fixtures stay public. |
| Machine settings and caches | `.DS_Store`, `xcuserdata/`, `*.xcuserstate`, `__pycache__/`, Python bytecode, `*.log` |
| Signing and environment files | `*.mobileprovision`, `*.provisionprofile`, `*.p12`, `*.pfx`, `*.p8`, `.env*` except `.env.example` and `.env.*.example` |

New private notes and device records should go under `.local/`. The former root `output/` and `spikes/` directories have been archived there; their old paths remain ignored so older tools cannot accidentally add generated files. Share only intentionally curated, sanitized excerpts; do not add broad exceptions for raw evidence directories.

Root-level design QA and alignment notes are archived under `.local/` too. Their former filenames remain ignored. Optional personal skill installations and their local lockfile are excluded explicitly; `.agents/plugins/marketplace.json` remains a public project input. Repository ignore rules carry this policy across clones rather than relying on `.git/info/exclude`.

Ignore rules do not remove files already tracked by Git. Use `git rm --cached` for a file that should remain on disk but leave the repository, and commit that change. An ordinary removal affects later commits; earlier commits still contain their original contents.

## Runtime storage

Session files default to `/private/tmp/iphone-use-<uid>`; `IPHONE_USE_STATE_DIR` can choose a different, short path. Directory permissions are `0700`. Every host holds a device lock in the default root plus its selected state directory when different, preventing concurrent device ownership across custom roots. Locks are released when their holder exits.

Packaged Runner preparation is stored in `~/Library/Application Support/iphone-use`, separate from the source checkout and install directory. It contains locally re-signed artifacts and the user's provisioning profile. Private keys remain in Keychain. The device token stays in host memory and the XCTest subprocess environment rather than configuration files or CLI output.

See [installation](install.md), [onboarding](onboarding.md), and [release tooling](release-setup.md) for setup, renewal, and distribution.


## Runner 路径定位与完整 AX 采集

`observationVersion=4` 通过 `snapshotWithParameters:error:` 显式请求 `snapshotKeyHonorModalViews=true` 的标准属性快照，不读取查询对象缓存的根快照。每次观察和动作校验都重新请求。导出不再固定截断为 200 个节点；宿主保存模态过滤后返回树的全部节点，展示按视口精简，不再设置 60 行上限；精简正文与属性完整返回，异常超大结果通过完整文件和同一缓存分段读取，`inspect` 使用相同交付机制并保留节点分页，详见[观察输出](observations.md#异常超大文本)。既有传输大小与时间限制继续生效，超限明确失败，不静默返回部分树。App 未向 XCTest 暴露的节点无法凭此补齐；模态过滤也不代表所有节点可见或可操作，执行前仍检查上下文、enabled，并按动作检查 hittable 或键盘焦点。

`actionVersion=13` 的元素动作沿新快照的祖先身份链解析；同一父节点内允许唯一身份改变同级序号。绑定后重新读取元素及根快照验证，拒绝替换、跨父节点移动或歧义。祖先 label/value/frame 不再作为不变量。键盘输入检查真实 `hasKeyboardFocus`；只有需要触摸的动作检查 hittable。坐标动作仍走独立画面保护路径。

`focus`、`type`、`press` 和 `clear` 是显式动作，replace/append 由 agent 基于新观察组合，不再隐式聚焦、清空重写或等待旧布局恢复。执行、结果检查与画面采集分别报告。完整契约、兼容性和边界见 [Runner actions](runner-actions.md)。原生 AX 身份复用和最后一次校验到事件发送的竞态不能被完全消除。
