# What your Freefall can do

This is the feature inventory for the [Mac fork](https://github.com/aifunmobi/freefall), based on upstream 0.3.0. **Built** means implemented in this checkout. **Partial** names a supported subset. **Preview** features depend on a particular provider or platform. **Planned** items have no shipped control. The [original review](REVIEW.md) and [follow-up review](REVIEW-2026-12-18.md) describe the tests and their limits.

## Two different ways to repeat work

| | Workspaces | Workflows |
|---|---|---|
| Start here | **Session → Workspaces → Capture workspace** | **Session → Workflows → Record workflow** |
| Use it when | The screen is already arranged the way you like it. | You want Freefall to observe what changes as you work. |
| What it builds | One editable snapshot of the current Space across connected displays. | An ordered list of observed actions, starting after the recording indicator appears. |
| What gets copied | Selected supported windows, their positions, folders, tabs and known tools. | Only the windows used by recorded steps. An existing window gets a new copy when the recording first uses it. |
| Finish | Inspect the layout, choose windows and optionally save. | Choose **Finish recording** in Freefall or its menu. Edit steps and optionally save. |
| Start a run | **Review & duplicate… → Duplicate once** | **Review & replay… → Replay once** |
| Safe exit | Cancel the review. Stop leaves completed steps in place. | Cancel the review. Stop cancels the remaining steps. Discard abandons an in-progress recording. |

![Workspace preview with two panes in the first terminal and two other windows](assets/freefall-workspace-light.png)

### Keeping the timing of a demonstration

When there are gaps of a second or longer, the workflow editor offers **Keep recorded pauses**. It starts off. Switch it on to see the wait beside each affected step. Expand the step to edit or remove its wait. The review lists every enabled wait. Freefall measures the interval between detected changes to the nearest tenth of a second and caps a gap at 10 minutes. Launch time and scan latency can change the pace. Use a manual step when a tool needs you to sign in or check that it is ready.

![The workflow editor with a 3.2-second pause before the second terminal](assets/freefall-workflow-timed-dark.png)

### Three-terminal example

Open **Workflows → Three-terminal example**. This editable example starts Codex, Claude Code and Gemini CLI in three new Apple Terminal windows, then moves each into a vertical third of the screen. It starts in your home folder. Expand any step to set its working folder, arguments or position. Each program needs an installed executable. Freefall shows the resolved path. If detection misses it, choose **Other program** and enter the full executable path. The example is optional. You can capture a completely different arrangement or record a new sequence.

![Review of three launches followed by three window moves](assets/freefall-replay-light.png)

### What Freefall can reconstruct

| Capability | State | Behavior and limits |
|---|---|---|
| Window layout | Built | Captures visible, ordinary windows in the current Space, identifies the display and stores relative size and position. The preview shows the active tab's pane layout. |
| Multiple displays | Built | Uses the original display when available. Recomputes positions on the main display if it disappears and flags the change for review. A second change after review stops execution. |
| Apple Terminal | Built | Reads tab order, selected tab, process names and available working folders. Uses the tab’s tty to identify the foreground process. A Terminal version without the new-tab Apple event uses separate windows and says so before the run. |
| tmux | Partial | Reconstructs the visible tmux window for a matched client. Preserves measured pane proportions, working folders, known tools and active pane in a fresh server. A supported, complete tiling is required. Hidden tmux windows, unrecognized custom socket configurations and native shared-scrollback splits can be unavailable. |
| Recognizing CLI tools | Partial | Recognizes shells, Codex, Claude Code, Gemini CLI, OpenCode and Ollama. Uses process or tmux metadata first. For uncertain visible panes, Apple Vision can match a tool label locally. Choose a program and folder for unresolved panes. |
| Exact launch arguments | Partial | The editor accepts a program and literal arguments. Automatic detection does not recover the command line, model options, prompt or session ID. Enter them explicitly if needed. Never save a secret in an argument. |
| Finder | Built | Duplicates supported folder windows and can change the folder in a new copy during replay. Finder tabs, sidebar state and selections are outside the copy. |
| Chrome and Safari | Partial, opt-in | **Options → Include Chrome and Safari tabs** captures eligible HTTP(S) addresses and the selected tab. Record selection, appending a tab or changing the address of a single selected tab. Replay checks the prior address in the new copy before navigating. Ambiguous changes such as removing or reordering tabs switch that window to manual navigation. Skips Chrome private windows and URLs containing credentials, queries or fragments. Close private Safari windows first. Paths can still be sensitive. Forms, navigation history and page scroll position are excluded. |
| TextEdit and Preview | Partial, opt-in | **Options → Include saved TextEdit and Preview files** reads a supported saved file URL. A new app instance opens the same file on disk. Edits to that file can affect both windows. Executable files and symbolic links are excluded. Private mode disallows opening another process. |
| Other applications | Partial | Maps window positions and can identify accessible editor, sidebar, list, table and web regions. Coverage depends on each app’s Accessibility tree. Unsupported windows are excluded from automatic duplication. A recording can include manual steps. |
| Recording windows | Built | Compares successive observations for new windows, focus changes between tracked windows, movements, sizes, folders, tool launches, Terminal tab changes and supported browser changes. Coalesces consecutive motion while dragging. New tmux splits are combined into a single launch with the final layout. A brief change between observations can be missed. |
| Recording button clicks | Partial, opt-in | Choose one other app under **Options**. Replay needs one uniquely identified native button. Ambiguous interactions and sensitive controls require manual handling. Raw keystrokes, text fields, web content and arbitrary pixel clicks are outside this recorder. |
| Editing and saving | Built | Name, save, reopen, edit and delete independent snapshots and workflows. Change a tool or directory, type coordinates, tile windows, reorder or remove steps, insert waits and manual checkpoints. Unchecked windows are omitted when saving a snapshot. |
| Approval | Built | Each run presents a fresh plan with target windows, commands, paths, positions, URLs and button identities as applicable. Approval is consumed once. The model and MCP have no run endpoint for these libraries. macOS may separately ask for Automation access. |
| Stop and recovery | Built | Stop from the window or menu bar. Moving or using the pointer or keyboard during automatic replay can interrupt it. A manual step waits for Continue. There is no blind retry or automatic rollback. Already accepted app requests can finish. |
| Exact app state | Planned beyond the supported subset | Fresh windows cannot reconstruct unsaved edits, shell history, terminal output, live processes, existing agent conversations, remote connections or every intermediate click. The review describes the specific actions Freefall can repeat. |

These are rendered test examples. Folder names, executable locations and display sizes on your Mac can differ. Terminal may adjust a requested size to fit its character grid. The run reports adjusted windows. The Mac app can request a program launch but cannot certify that a provider accepted a login or that the program stayed running.

## Permissions and local data

Choose **Settings → Privacy → Session permissions**, the lock on the command bar, or the Session menu. Each row has four independent choices.

| Choice | Scope |
|---|---|
| Off | Block this capability until changed. |
| Session | Keep in memory until the current Mac client disconnects, gets replaced, ends, or quits. Can be selected before starting a connection. **End session** also clears these grants when using the local tools. |
| Day | Keep through restarts until the next local midnight calculated when selected. |
| Always | Keep until changed. |

| Mac permission in Freefall | Default on a fresh install | What it limits |
|---|---|---|
| Screen sharing | Always | Screen access for a model session or local observation. |
| Accessibility | Always | App inspection and password-field protection. The app requires this together with screen access. |
| Microphone | Always | Push to talk and Live audio. |
| Computer control | Always | Real actions. Switching it off leaves Guide and Dry-run available. |
| Input Monitoring | Always | Emergency stop and takeover detection. Required for acting, workflow observation and replay. |
| Task memory | Always | Remembered tasks and preferences when memory is enabled. History, app notes, logs and the desktop library are separate. |
| Workspace snapshots | **Off** | Inspect and duplicate a workspace. |
| Workflow recording | **Off** | Observe and repeat a sequence. |

The first six defaults preserve previous behavior. Freefall's permission choices limit what the app may do with existing macOS grants. They do not grant macOS permissions or accept a provider disclosure. Guide, Dry-run and the Demo provider allow plan previews only. Use Background or Drive for a real run. In Settings → General, enable Allow Drive mode, then select Drive. Check Accessibility and Input Monitoring in Settings → Privacy. Private mode restricts local observation and actions to the chosen app.

- Browser and document capture start off for each tool. Turning an option on in Workspaces leaves Workflows unchanged. The options reset on closing their respective windows.
- Opening either library pauses the Mac client’s model sharing. Closing both resumes sharing for a connected session. The libraries themselves use local inspection. A program or web page you open can independently contact its service.
- **Save** writes local data to `~/.freefall/desktop.json` with owner-only file permissions. It contains paths, chosen commands, arguments, selected web addresses and action descriptions. It does not contain screenshots, raw recognized text, recorded audio, clipboard contents or a keystroke log. The file is not encrypted by Freefall.
- Ending a session revokes temporary access. Saved items remain until you delete them. The limits are specific to the Mac app and its connected client. They do not govern independently run CLI or preview clients.

## Mac app and assistant features

| Area | State | Included |
|---|---|---|
| Installation and onboarding | Built | Native menu-bar app for macOS 14+, first-run permissions, agent/model choice, voice setup, provider disclosure, offline Demo, first look, dry-run tutorial and setup diagnostics. |
| Command bar | Built in fork | Show or hide with ⇧⌘Space by default. Drag to the top left, center or right. Type a request, use voice, review status, stop, access permissions and open the full popover. |
| Session controls | Built in fork | Separate show, hide, start/stop Live voice, stop task, stop and hide, and end session. The menu bar shows activity, sharing and local recording. |
| Requests | Built | Typed and spoken requests share the same assistant. A second draft stays editable while another request is starting. Replay of a model-generated History title is marked as such. |
| Answers | Built | Display replies, copy them and insert supported text. Optional speech output includes voice, rate and a test reply. |
| Companion and overlay | Built | Optional on-screen companion, cursor following, target previews, activity states, current steps, feedback, errors and confirmation countdowns. |
| Modes | Built | **Dry-run** simulates, **Guide** points and explains, **Background** uses supported app controls and **Drive** uses direct input with separate consent. |
| Action speed | Built in fork | Deliberate, Balanced and Fast change the minimum spacing between applicable model actions. Separate pointer speed settings affect movement. |
| Guide and drawing | Built | Labels, arrows, circles, highlights and clearing. Visibility and capture controls for drawings. Target and label checks around reported password fields. |
| Instant commands | Built | On a Mac, try “Make this window full size”, “Center this window”, “Minimize this window” or “Move this window to the left”. Fill and tiling depend on macOS shortcut support. Local matching also covers scrolling, tab switching, zooming, pressing a shortcut, clicking, typing, opening supported targets and selected repeat requests. |
| Model commands | Built | Streaming move, click, multi-click, drag, scroll, type, press, hold/release, wait, inspect, focus, element actions, open, say, task management and completion. See the [command reference](README.md#command-grammar). |
| Screen understanding | Built | Changed-frame capture, Retina scaling, display and window coordinates, target-app Accessibility tables, fresh-frame checks and local secure-field masking. Coverage depends on what an app exposes. |
| Privacy controls | Built | Whole-screen or Private app sharing, recipient disclosure, separate visibility controls for Freefall and its drawings, protected-field checks and eight independent duration settings. |
| Safety | Built | Risk checks on agent actions, configurable confirmations and countdowns, emergency stop, handling for interrupted work, held-input release, pointer sensitivity, and separate single-run approval for local workflows. |
| Push to talk | Built | Hold ⌃Space (or your configured shortcut) while speaking and release to submit. A click signals microphone start. A lower sound signals a problem. Change the sound setting under Settings → Shortcuts. Local transcription with the ChatGPT plan requires no API key. Uses a fallback when keyboard layouts conflict. Choose the microphone and transcription language. The command bar supports ⌘D. |
| Continuous voice | Preview | Live screen and voice sessions, a dedicated mute control, ⌘D while active and separate voice stop. Local-only speech disables Live. The Mac app’s cloud Live adapters require a Gemini or OpenAI API key. A ChatGPT plan login covers planning. |
| Speech recognition | Built, model dependent | Hosted speech, language selection, local Whisper server, supported downloadable speech models and on-device fallback paths. Local speech recognition alone does not make the planner local. |
| Model setup | Built, model dependent | Provider and model selection, saved keys via macOS Keychain, compatible local servers, agent sign-in detection and optional ChatGPT plan access via Codex CLI. |
| Memory and notes | Built | Optional task memory, clearing memory, per-app notes and removal controls. Recipient disclosure and the memory permission are separate. |
| History | Built | Recent tasks, task detail, mode and timing breakdown, confirmation wait, log copy and **Replay in Dry-run**. This re-submits the task for simulation. Use **Workflows** for recorded steps. |
| Shortcuts | Built | Record custom shortcuts to open, talk and stop. Conflicts and moved defaults are surfaced. |
| Session and diagnostics | Built | Automatic local brain startup, connection verification, configurable server, connection status, retries, disclosure changes, recovery prompts, readiness checks and a copyable diagnostic report. |
| App management | Built | Launch at login, update settings, manual checks, warnings before replacing the fork with an upstream build and available rollback controls. |

## Other clients, models and developer tools

| Area | State | Included |
|---|---|---|
| Python CLI | Built | One-shot text, microphone or WAV requests, a local server, doctor, per-app notes, timing replay, benchmarks and provider/configuration options. |
| Mac headless client | Built | Doctor and connect commands, capture/input configuration, target app and mode, without the Mac library windows. |
| Model adapters | Built or preview by provider | OpenAI, Anthropic, Gemini, Gemini Computer Use, OpenRouter, DeepSeek, local and OpenAI-compatible endpoints, ChatGPT via Codex and structured or local decisions. Real-account verification is separate. |
| Realtime adapters | Preview | Gemini Live and OpenAI Realtime integrations. Qwen realtime is experimental. |
| MCP | Built | Observe, start and follow tasks, list, decide, point, act, change mode when idle and stop through the existing service. Stdio and authenticated HTTP options. |
| Protocol routines | Backend only | A separate Python catalog handles bounded routines reconstructed from acknowledged tasks. There is no dedicated Mac editor for that protocol. The local Workflows library has its own representation and does not expose its files to the brain. |
| Timing and diagnostics | Built | Six timing stages, JSONL logs, protocol validation, offline fixtures, recorded-speech latency benchmark and regression suites. |
| Windows | Preview | Rust client and platform-specific backends. The two new library windows and duration settings are Mac features. |
| Linux | Preview | Rust client, platform-specific capture and input backends, and AppImage tooling. The Linux CI desktop check uses a virtual display. |

## What remains

The ten proposals below are distinct from the workspace and recording features. The [implementation criteria](REVIEW.md#ten-improvements-i-would-implement-next) describe a test for each.

1. Correct an active task from the command bar without starting over.
2. Highlight the likely target while you speak.
3. Let Guide perform a single approved action.
4. Restrict sharing to one specific window.
5. Save per-app permission presets.
6. Show a local permission-use log.
7. Pin temporary instructions for just one session.
8. Set time and usage budgets for a whole session.
9. Choose a display directly from the bar.
10. Review interrupted work and resume only the remaining steps.

Further workspace work includes more terminal and editor adapters, reproducing native splits outside tmux, better handling of short-lived changes and app-specific session resume. Reconstructing every arbitrary UI interaction or private app state is outside the implemented coverage.
