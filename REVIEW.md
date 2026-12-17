# Freefall fork review

Reviewed on 17 December 2026 against [upstream 0.3.0, `8fc22dd`](https://github.com/walidboulanouar/freefall/commit/8fc22dd). This review covers the Swift Mac app and client, the Python brain, shared command and protocol implementations, selected Rust and Windows paths, packaging and CI. The main risk is a desktop assistant using an old decision after the user or the screen has moved on.

## What changed

The severity reflects potential user impact. The examples below are regression cases, including simulated failures. They are not claims that anyone experienced an incident. Swift suite names refer to `app/Tests`. Python suite names refer to `tests`.

| Priority | Failure or gap | Change and way to check it |
|---|---|---|
| High | A macOS grant could outlast the work it was meant for. There was no way to give the next connection a smaller set of permissions. | [SessionAccess](app/Sources/FreefallCore/SessionAccess.swift) limits eight capabilities independently, including the two local tools. The app replaces an active connection on Apply and clears transient grants on disconnect. The client also checks the deadline before sending data or accepting work. Check `SessionAccessTests`, `SessionAccessAppTests` and `SessionAccessClientTests` for expiry, daylight saving, relaunch, bad saved data and blocked operations. |
| High | Capture could race a privacy filter update or use the previous window's coordinates when the new crop had the same size. A lost stream could leave an actionable stale frame. | [Capture](app/Sources/FreefallClient/Capture.swift) invalidates old callbacks and serializes filter changes. [ClientSession](app/Sources/FreefallClient/ClientSession.swift) pauses work when it loses the stream, clears stale mappings and waits for the actual recipient disclosure before sharing. The setup demo uses synthetic frames. See `CaptureStartTests`, `DisplayMoveTests` and `QuietStreamTests`. |
| High | A late speech result could turn into a command after Stop. A disconnect or a new recording could also leave audio in the wrong session. | Bind recordings and recognition results to their owner, cancel them on stop or replacement, and identify audio errors on the wire. Reject a stale callback even if the recognizer ignored cancellation. See `OnDeviceSpeechTests`, `ListeningAudioWatchTests`, `BrainConnectionTests` and `test_speech_fallback.py`. |
| High | An action could target the wrong Windows foreground window after a terminal prompt. Held input cleanup could forget a failed release. | Verify both window and process identity and stop on failed refocus. The [Windows API](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-setforegroundwindow) can reject foreground changes. Track successfully posted input, report failed releases and keep them available for retry. See `test_cli_refocus.py`, `test_act.py` and `test_windows_policy.py`. Windows focus behavior was simulated on the Mac. |
| High | Ambiguous commands, malformed Live batches, fractional task identifiers and oversized coordinates could be interpreted differently across layers. | Validate complete batches before the first command, reject invalid numbers and identifiers, keep quoted strings and paths intact, and align the protocol schema with actual audio and pointer fields. See `test_server.py`, `test_live_act_limit.py`, `test_commands.py`, `test_protocol_spec.py`, Swift parser tests and the Rust parity fixtures. |
| High | A confirmation could be clipped or hidden, or its own button press interpreted as takeover. | Keep the confirmation visible independently of the companion, fit it to screen edges, preserve Cancel and the countdown, and distinguish the user's response from an interruption. Record time actually spent awaiting approval. See `ConfirmPillTests` and `TaskBookTests`. |
| High | A misspelled safety flag, an unavailable acting lock or a mismatched provider selection could silently change the intended behavior. | Reject invalid flags, require a working lock before acting, keep aliases within the selected service and exclude known text-only variants from vision auto-selection. See `test_acting_lock.py`, `test_first_model.py`, `ModelChoiceTests` and `test_review_regressions.py`. |
| Medium | Saving task data via an unexpected path could touch unrelated files. Paths with URI punctuation, damaged records and invalid audio metadata could cause data loss or break replay. | Restrict private stores, reject unsafe links, encode SQLite paths and validate audio before truncating a file. Handle malformed records and preserve useful failure reasons. Check `test_app_notes.py`, `test_replay_tail.py` and `test_review_regressions.py`. |
| Medium | Live setup or reconnect could drop early events, start two responses, lose transcript segments or leave a connection open. Retries could obscure how many actions had already run. | Coordinate response creation, clean up failed sessions, preserve early provider events, bound retries and keep dispatch counts accurate. Bound read-only control queries and avoid replaying actions. Check `test_live.py`, `test_live_duplex.py`, `test_model_blip_retry.py` and `test_server.py`. |
| Medium | A short push-to-talk request could lose its beginning or end. Starting Live during a recording could submit partial speech. A busy task could consume a new draft. | Buffer a bounded amount of audio for the matching connection, keep mute independent in Live, and leave new text available when the active task is busy. See `ComposerTests` and `ListeningAudioWatchTests`. |
| Medium | Action speed had no effect, and dry-run and executor timing used different clocks. | Apply interruptible minimum spacing between ordinary actions, with no extra pause while input is held. Use a shared clock and check delivery times at the executor in `ActionSpeedTests`. |
| Medium | A Guide label could overlap a reported password field even if its target was clear. | Check both target and label bounds. Verify that inaccessible private app scopes do not fall back to global AX reads. See **DrawClientTests** and **GuideEndToEndTests**. |
| Medium | Fixture scripts could interfere with another copy of the test app or leave a control endpoint behind. | Isolate test homes, processes, ports and sockets. Refuse a second fixture instead of stopping unrelated instances. |
| Medium | A checkout could pick a different installed brain. Updating could unexpectedly replace the fork. | Prefer the checkout's matching environment. Mark upstream replacements in the updater and require explicit confirmation. See `BrainLaunchTests`, `UpdateSettingsTests` and `test_update.py`. |
| Maintenance | Type checks skipped function bodies and were advisory. A number of failures only appeared in test isolation, setup cancellation or inconsistent platform parsers. | Type-check unannotated bodies, enforce the result in `make ci`, isolate test homes, serialize cancellation during model setup and compare common command fixtures. See `SpeechModelsTests`, `test_lines_parity_fixture.py` and [the CI targets](Makefile). |
| Medium | PowerShell staging tests lacked the current installer’s validation script. Two Windows tests assumed Unix permission bits and one assumed a 10 ms timer. | Stage the real import checker and a minimal client image, pass the running Python executable, test write denial across platforms and wait for actual frame decisions. Check **test_msi_paths.py**, **test_msi_rustflags.py**, **test_doctor_data_folder.py** and **test_live_burst.py**. |

## Desktop recording and duplication review

| Risk | Countermeasure and evidence |
|---|---|
| A workflow uses the original window, guesses a tab or sends a command to a busy shell. | Bind steps to fresh window IDs and Terminal ttys for this run. Require an idle shell for subsequent launches. Refuse missing bindings, changed process owners, reordered prerequisites and ambiguous button identities. See **DesktopReplayTests**. |
| A file, working folder or program disappears during review or a manual step. | Check every planned input before opening the first window and again before using it. **DesktopReplayTests** removes the working folder of a secondary tmux pane and makes a program unavailable during a checkpoint. |
| A draft or an old confirmation starts different work. | Build an immutable plan per review, consume the approval once, recheck grants and display geometry between steps and invalidate it on Stop or session changes. **DesktopControllerTests** covers stale approvals, double submission and Stop during a manual step. |
| Opening the editor leaks saved folders or arguments to a model. | Pause client capture, model traffic and inbound work while either library is open. Invalidate old frames and AX tables. Require separate opt-ins for browser tabs and saved document paths in each tool. |
| Text visible in a pane is mistaken for a command. | [Apple Vision](https://developer.apple.com/documentation/vision/recognizing-text-in-images) matches only known program labels locally. The editor accepts explicit arguments. Resolve trusted program paths before execution. Shell quoting treats each argument as one literal value. **WorkspaceScannerTests** exercises OCR, active tabs and ambiguous matches. |
| A folder ending in a semicolon is parsed as a tmux command boundary, or text becomes underscores when the GUI lacks a UTF-8 locale. | Disambiguate directory syntax and request UTF-8. **WorkspacePlanTests** duplicates four uneven panes between isolated tmux servers, compares actual directories, checks each tty and confirms the source survives. |
| Passive observation picks up unused terminals or stores more than intended. | Filter app metadata to visible windows, ignore initial background windows until used, exclude unchecked items from saves, coalesce drags and turn uncertain actions into checkpoints. Optional recorded pauses store elapsed intervals, capped at 10 minutes. See **WorkflowRecordingTests**. |
| After a page change the next tab append could no longer be matched, preventing review. | Show the old and new addresses for one eligible selected tab. Verify the copied window, number of tabs and prior address before navigating. Keep later page changes manual after an ambiguous change. Test redirect failures with simulated Apple Events and compile the Chrome and Safari templates in **WorkspacePlanTests**. |
| A saved item is corrupted or another process changed it on disk. | Use an owner-only file, bounded decoding, link checks, a revision check and atomic replacement. Fail without overwriting an unreadable library. **DesktopLibraryTests** exercises malformed data and concurrent edits. |

### Limitations

The app observes state changes and selected native buttons. A short-lived action can occur between observations. A visual label suggests a tool. Its exact launch arguments need human review. Commands start new sessions. [Supported app coverage](FEATURES.md#what-freefall-can-reconstruct) includes limitations for nondefault tmux sockets, native scrollback splits, private browsing, saved documents and manual steps. A program that starts can still exit or ask for sign-in.

## Using permissions safely

Open the lock on the bar or **Settings → Privacy → Session permissions**. As a simple test, set **Screen sharing** and **Accessibility** to **Day**, **Microphone** to **Session**, and **Computer control** to **Off**. Choose **Apply**. Guide and Dry-run remain available after macOS and provider approval. End the session, reopen permissions and check that Microphone is now Off and the two Day rows still have the same expiry.

- Session is one Mac client connection, including time between tasks. Stop ends work. Hiding the bar leaves the connection open. **End session** stops sharing and clears Session choices. Applying a new selection while connected ends the old task and voice input and starts a replacement if allowed.
- Day stores the instant of the next local midnight at selection time. Expiring any Day choice ends an open connection. Always is the compatibility default for the six original capabilities. Workspace snapshots and Workflow recording default to Off. After saving, missing, expired or unreadable entries are treated as Off.
- The choices constrain Freefall's use of existing permissions. They cannot grant macOS access or accept a provider disclosure. Screen sharing requires Accessibility for local secure-field checks. Computer control requires Input Monitoring for takeover. If Input Monitoring is off, use Stop in the menu bar.
- Task memory covers remembered context when the feature is enabled. History, app notes and logs are separate. Ending a session cannot recall data already sent to a provider. The standalone CLI and Windows and Linux preview clients do not inherit these Mac app settings.

## Comparison with Skydive

The live Mac Session menu exposed separate controls for stopping voice, stopping work and stopping work while hiding the composer. The floating window exposed a blank backdrop to the inspection tool, so the layout could not be compared pixel by pixel. The comparison also used [OpenAI's Mac guide](https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac) for composer placement, microphone controls and speed, and [OpenAI's product overview](https://openai.com/index/meet-skydive/) for steering during work.

Freefall now offers a movable top bar, separate hide, voice, task and session controls, a Live microphone toggle with ⌘D, and Deliberate, Balanced and Fast action pacing. The shortcut to show or hide the bar is ⇧⌘Space. The speed control adjusts spacing between actions. It does not change model latency. A draft submitted while busy is kept for later. Steering an active plan with that text remains the first proposal below. No live tasks were sent through Skydive and no comparative performance claim is intended.

## Ten improvements I would implement next

These are proposals, in priority order. Each includes an observable way to decide when it is ready.

| # | Improvement | Acceptance check |
|---|---|---|
| 1 | **Correct a running task from the bar.** Send an amendment tied to the active task, stop its pending commands, acknowledge the change and replan from a fresh frame. | Change the destination halfway through a search. Work already completed appears once, no pending click reaches the old destination and a late correction is never applied to the next task. |
| 2 | **Preview the target as you speak.** Use partial speech for a local, read-only highlight. Recheck the selected target after the final transcript. | Say “the first one … actually the second.” No click is sent before the final request and any required approval. Discard the preview on mute, cancellation or a changed screen. |
| 3 | **Hand off one step from Guide.** Let a user authorize the highlighted step, then return to Guide. | Perform just one reviewed step with the existing grants. If control or takeover detection is off, offer the permission sheet and perform no action. |
| 4 | **Share a single window.** Bind capture, app text and actions to a chosen window, including the case of two documents in the same app. | A sibling document never appears in a frame or in app text. Closing the chosen window pauses work until the user chooses again. |
| 5 | **Save permission presets per app.** Show the proposed limits before starting a session. | Switch from a browser to a notes app. Expired access stays off and the user must approve any increase in scope or duration. |
| 6 | **Show a local permission activity log.** Record when a capability was used, by which session and with which recipient. Offer retention and deletion controls. | The user can check when the microphone stopped and when the last frame was sent. No screen pixels, typed text, audio, tokens or account credentials are stored in the log. |
| 7 | **Add instructions for this session only.** Pin a temporary instruction under the composer and clear it on disconnect. | A temporary style preference applies to successive requests and never appears in saved memory, app notes or a later session. |
| 8 | **Set session time and usage budgets.** Sum usage across tasks, label estimates and show a warning before the limit. | Two short tasks share one budget. At the limit no new provider request starts without explicit extension. Unknown pricing is shown as unknown. |
| 9 | **Choose a display from the bar.** Preview the selected display, pause during a switch and rebuild the capture and coordinate mapping before resuming. | Switch between displays with different scaling, then unplug one. A command based on the old frame cannot land on the remaining display. |
| 10 | **Review interrupted work before resuming.** Show completed steps, uncertain outcomes and the proposed next step after a connection loss. | Disconnect immediately after a submission. Reconnecting never repeats it automatically. The user sees the uncertain outcome and can inspect it, replan or dismiss. |

## Verification

| Check | Local result on the development Mac |
|---|---|
| Python | The default run passed 5,107 tests with 44 skips. A fresh checkout with portable PowerShell passed 5,116 tests with 35 skips. Both had 89.73% line coverage. The ten protocol checks passed separately. Ruff and mypy passed across the configured targets. |
| Clean source install | Installed the final source in a separate home folder with an ad hoc debug build. Verified the virtual environment path, signature, diagnostic command and a five-step offline demo. |
| Rust | 328 test passes in debug and two in the release timing suite, including the test skipped by design in debug. These are executions across profiles. Windows and Linux were cross-checked from macOS. |
| Swift | 808 passed and eight opt-in tests skipped in the default run. Six of those eight passed separately, as detailed below. The two remaining checks use the login Keychain or a live account. |
| Mac packaging | The standalone app and the copy on a read-only disk image passed offline startup and a five-step demo. The delivered app also passed from a different working directory with a separate test home and only system tools on its search path. Provider disclosure blocked the first request until accepted in the test. Both loaded bundled Python 3.13.18. Signature integrity and the image checksum passed. The build is signed ad hoc and has no Apple notarization. Gatekeeper rejected the assessment as expected for this build. |

The offline benchmark used the Python brain on Apple silicon with recorded speech, a simulated application and scripted provider delays. Nine recordings were replayed ten times each. No endpoint was early or missing within three seconds. The clean clips ended 520–540 ms after speech. A fan extended detection to 820 ms and a cough to 1,780 ms.

| End-to-end scenario | Successful runs on a still screen | Median time to first feedback | Successful runs on a changing screen | Median time to first feedback |
|---|---:|---:|---:|---:|
| Search | 6/6 | 832 ms | 3/3 | 433 ms |
| Answer | 6/6 | 844 ms | 3/3 | 448 ms |
| Scroll | 6/6 | 852 ms | 3/3 | 533 ms |
| Find | 6/6 | 822 ms | 3/3 | 476 ms |
| Click | 6/6 | 800 ms | 3/3 | 404 ms |

The still-screen runs used voice activity detection. The changing-screen runs used a simulated release 180 ms after speech, with the screen changing every 250 ms. Both configurations used a fixed seed and simulated transcription, planning and decision latency. The two columns exercise different settings. They do not isolate the effect of screen motion or measure a live model.

The [hosted CI run for the first fork build](https://github.com/aifunmobi/freefall/actions/runs/50136602183) also passed the Windows client and desktop tests, Windows installer build and install check, Linux X11 and accessibility tests against two GTK windows, PipeWire build and Linux AppImage packaging. These jobs ran on GitHub-hosted machines. The first run also exposed the PowerShell and Windows test issues above. After fixing those tests, 65 targeted checks passed on this Mac with portable PowerShell, with only the Windows command-shell check skipped. The frame retry case also passed 250 times on independent event loops. GitHub reported that its four Mac jobs could not obtain runners. The local Mac runs included the later browser navigation change.

The [second hosted run on commit 42fb179](https://github.com/aifunmobi/freefall/actions/runs/50139843142/attempts/1) verified the test repairs. Windows passed 5,033 Python tests with 116 skips. Ubuntu passed 5,113 with 38 skips. The seven Windows failures and four Ubuntu failures from the first run were resolved. Both native Rust jobs also passed, along with the Windows and Linux desktop and packaging checks. All 12 jobs that started passed. The dependency review only runs on pull requests. GitHub marked this attempt unsuccessful because its four Apple silicon jobs could not acquire hosted runners. A request to rerun failed jobs listed no new jobs. The run overview showed a queue while GitHub reported the only attempt as complete, so the link above goes directly to its results. Swift, Python, Rust and a clean installation were verified locally on Apple silicon.

### Mac desktop checks

- **DesktopFixtureTests** launched only the project’s own two-pane test app. The first run missed the pane map while the test window was opening. The test now waits for stable bounds and feeds the actual scanner’s two regions to ScreenCaptureKit and Apple Vision. It recognized Codex on the left and Claude Code on the right without importing screen text as arguments or paths.
- **WorkspacePlanTests** created an isolated four-pane tmux layout, duplicated it in a second server, compared the active pane, positions and working folders, and checked client discovery through a test pseudo-terminal. The test stops its private servers.
- [**WorkflowRecordingTests**](app/Tests/FreefallAppTests/WorkflowRecordingTests.swift) used nine private pseudo-terminals to check both features. Three shells ran inert binaries named for the coding tools. Freefall identified the foreground processes and their working folders, recorded the launches and three layout changes, and reopened the serialized workflow. The replay and a separate snapshot each started three new copies in independent shells. The test checked the six copies against the originals, including directory identity, and verified the planned positions in thirds. It also passed five consecutive reruns. This test uses real process discovery and simulated window geometry.
- **DesktopReplayTests** checked the three installed program paths without starting any agent. The AppleScript templates were compiled against the available app dictionaries. Simulated Apple Event responses exercised three launches and three moves. A second test drove a nine-step observation through planning, then executed the generated shell commands under isolated zsh processes with temporary stand-ins. Each reported the correct working folder and five literal arguments, including spaces, quotes and an empty value. Window placement in this test used simulated responses. No personal Terminal windows were used.
- Opt-in native Accessibility, transient-target and Guide checks passed with the project’s test app. The Guide check used synthetic screen content and an offline provider. Local tests also rendered the command bar, permissions, workspace, workflow and review windows in light and dark mode.

### Reproduction

On a configured Mac development machine, follow [CONTRIBUTING.md](CONTRIBUTING.md) for the toolchains and targets. From the repository root run the following.

```bash
make ci check-linux
FREEFALL_SIGNING=adhoc make dmg dmg-check

# With tmux installed, run the nine-terminal test on its own.
# It uses a private server and three copies of a test program that sleeps.
app/scripts/test.sh --filter identifyAndRecreateThreeForegroundProgramsOnFreshTTYs

# Optional local tests on a Mac that already allows Accessibility and screen capture.
# The app bundle build above also builds FixtureApp. No AI agents are launched.
FREEFALL_LIVE_AX=1 app/scripts/test.sh --filter SecureFieldMaskLiveTests
FREEFALL_E2E_TRANSIENT=1 app/scripts/test.sh --filter TransientTargetsEndToEndTests
FREEFALL_E2E_GUIDE=1 app/scripts/test.sh --filter GuideEndToEndTests
FREEFALL_E2E_WORKSPACE=1 app/scripts/test.sh --filter DesktopFixtureTests
FREEFALL_VERIFY_LOCAL_CLIS=1 app/scripts/test.sh --filter theThreeInstalledToolsResolveBeforeApproval

.venv/bin/python scripts/bench_speed.py --label fork-endpoint --runs 10 --replay
.venv/bin/python scripts/bench_speed.py --label fork --runs 6
.venv/bin/python scripts/bench_speed.py --label fork-busy --runs 3 --busy-screen --endpoint release:180
```

The review covers the failures exercised here and the code paths inspected. Replay in a personal desktop app, a paid-provider run and interactive tests on physical Windows or Linux desktops are outside this verification. App-level controls do not replace platform security, and passing tests cannot establish that every defect has been found.
