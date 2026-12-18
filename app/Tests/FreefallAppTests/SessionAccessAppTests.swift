import AppKit
import SwiftUI
import Testing
@testable import FreefallApp
@testable import FreefallClient
@testable import FreefallCore

private final class PermissionMic: MicrophoneStreaming {
    var onChunk: ((Data) -> Void)?
    var onLevel: ((Double) -> Void)?
    var deviceID: UInt32?
    var starts = 0, stops = 0
    func start() throws { starts += 1 }
    var tail: Data?
    func stop() {
        stops += 1
        if let tail { onChunk?(tail) }
    }
}

@MainActor
struct SessionAccessAppTests {
    private func withApp(_ test: (AppState, PermissionMic) throws -> Void) throws {
        let name = "ai.freefall.permissions.test.\(UUID())"
        let store = try #require(UserDefaults(suiteName: name))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer {
            store.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: dir)
        }
        let mic = PermissionMic()
        let state = AppState(store: store, memory: MemoryStore(directory: dir), mic: mic)
        state.onboarded = true
        state.provider = "OpenAI"
        state.model = "gpt-6-luna"
        state.keyIsSaved = { _ in false }
        state.recordReadiness = { _ in }
        state.readPermissions = { .init(screenRecording: true, accessibility: true, microphone: .allowed) }
        state.consent = Disclosure.Consent(accepted: Set(state.recipients(includeLive: true)))
        state.startAudioWatch = { _ in { } }
        state.ensureBrain = { _, _ in Issue.record("unexpected connection") }
        state.scheduleReconnect = { _, _ in Issue.record("unexpected reconnect") }
        defer { state.endSession() }
        try test(state, mic)
    }

    @discardableResult private func attach(_ state: AppState) -> ClientSession {
        var config = SessionConfig()
        config.access = state.sessionAccess
        let client = ClientSession(config: config)
        state.session = client
        state.wire(client)
        state.status = .connected
        state.brainSession = "test"
        return client
    }

    @Test func missingScreenOrAccessibilityPreventsAllRealInputDespiteSystemGrants() throws {
        for key in [SessionAccess.Capability.screen, .accessibility] {
            try withApp { state, mic in
                var selection = state.sessionAccess
                selection.set(key, to: .off)
                state.applySessionAccess(selection)
                state.connect()
                state.draft = "Test request"
                state.ask(state.draft)
                state.startListening()
                state.setLive(true)
                #expect(state.session == nil && state.status == .off)
                #expect(state.draft == "Test request" && state.pendingText.isEmpty)
                #expect(state.answer?.contains("Session permissions") == true)
                #expect(!state.listening && !state.live && mic.starts == 0)
            }
        }
    }

    @Test func idleVoiceAndActiveMenusFollowTheActualSession() throws {
        _ = NSApplication.shared
        try withApp { state, mic in
            let client = attach(state)
            let app = AppDelegate(state: state)
            let idle = app.statusMenu()
            #expect(idle.item(withTitle: "Start Live voice")?.isEnabled == true)
            #expect(idle.item(withTitle: "Stop task")?.isEnabled == false)
            #expect(idle.item(withTitle: "End session")?.isEnabled == true)
            #expect(idle.item(withTitle: "Session permissions…")?.isEnabled == true)
            app.startVoice()
            let talking = app.statusMenu()
            #expect(state.live && mic.starts == 1)
            #expect(talking.item(withTitle: "Start Live voice") == nil)
            #expect(talking.item(withTitle: "Stop Live voice")?.isEnabled == true)
            #expect(talking.item(withTitle: "Stop task and hide")?.isEnabled == true)
            app.stopVoice()
            #expect(!state.live && mic.stops == 1 && state.session === client && !client.stopped)
            app.endSession()
            #expect(state.session == nil && client.stopped)
            var access = state.sessionAccess
            access.set(.microphone, to: .off)
            state.applySessionAccess(access)
            #expect(state.liveMenuTitle.contains("permissions"))
            #expect(app.statusMenu().item(withTitle: state.liveMenuTitle)?.isEnabled == false)
            app.startVoice()
            #expect(!state.live && mic.starts == 1)
        }
    }

    @Test func localSpeechExplainsWhyLiveIsDisabled() throws {
        try withApp { state, mic in
            state.voiceLocal = true
            let app = AppDelegate(state: state)
            #expect(state.liveMenuTitle.contains("Local speech"))
            #expect(app.statusMenu().item(withTitle: state.liveMenuTitle)?.isEnabled == false)
            app.startVoice()
            #expect(!state.live && mic.starts == 0)
        }
    }

    @Test func settingsPanelsFitInBothAppearances() throws {
        try withApp { state, _ in
            let size = NSSize(width: 700, height: 520)
            for scheme in [ColorScheme.light, .dark] {
                for pane in [SettingsView.Pane.general, .privacy, .shortcuts] {
                    let view = SettingsView(state: state, pane: pane).environment(\.colorScheme, scheme)
                    let host = NSHostingView(rootView: view)
                    let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size),
                                          styleMask: [.borderless], backing: .buffered, defer: false)
                    window.contentView = host
                    window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
                    host.setFrameSize(size)
                    host.layoutSubtreeIfNeeded()
                    #expect(host.fittingSize == size)
                    guard let folder = ProcessInfo.processInfo.environment["FREEFALL_TEST_ARTIFACTS"] else { continue }
                    let file = "settings-\(pane.rawValue)-\(scheme == .light ? "light" : "dark").png"
                    let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: rep)
                    let png = try #require(rep.representation(using: .png, properties: [:]))
                    try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(file))
                }
            }
        }
    }

    @Test func activeTaskKeepsASecondTypedDraftUntilExplicitResubmission() throws {
        try withApp { state, _ in
            let client = attach(state)
            state.tasks = [TaskRecord(id: "1", title: "Current", state: "active", started: Date(), mode: "background")]
            state.draft = "Follow up"
            state.ask(state.draft)
            #expect(state.draft == "Follow up" && client.connection.sentEvents == 0 && state.pendingText.isEmpty)
            state.tasks[0].state = "done"
            #expect(client.connection.sentEvents == 0)
            state.ask(state.draft)
            #expect(state.draft.isEmpty && client.connection.sentEvents == 1)
        }
    }

    @Test func twoRapidSubmissionsKeepTheSecondDraftUntilTheFirstTaskFinishes() throws {
        try withApp { state, _ in
            let client = attach(state)
            state.draft = "Open the chart"
            state.ask(state.draft)
            #expect(state.draft.isEmpty && state.canStopTask)
            state.draft = "Read the first number"
            state.ask(state.draft)
            #expect(client.connection.sentEvents == 1)
            #expect(state.draft == "Read the first number")
            client.events.task(.init(taskID: "1", state: "active", title: "Open the chart"))
            state.ask(state.draft)
            #expect(client.connection.sentEvents == 1 && state.draft == "Read the first number")
            client.events.task(.init(taskID: "1", state: "done", title: "Open the chart"))
            #expect(client.connection.sentEvents == 1)
            state.ask(state.draft)
            #expect(client.connection.sentEvents == 2 && state.draft.isEmpty)
            state.stop()
            #expect(!state.canStopTask)
        }
    }

    @Test func refusalRestoresOnlyMyRequestAndNeverOverwritesNewerText() throws {
        try withApp { state, _ in
            let client = attach(state)
            state.draft = "Find a button"
            state.ask(state.draft)
            client.events.error(.init(code: "missing_key", message: "No key"))
            #expect(state.draft == "Find a button" && client.connection.sentEvents == 1)
            state.ask(state.draft)
            state.draft = "Keep me"
            client.events.error(.init(code: "bad_event", message: "Busy"))
            #expect(state.draft == "Keep me" && client.connection.sentEvents == 2)
            state.ask("Previous task", replay: true)
            #expect(state.draft == "Keep me" && client.connection.sentEvents == 3)
            state.draft = ""
            client.events.error(.init(code: "dry_run_only", message: "Dry run only"))
            #expect(state.draft.isEmpty)
        }
    }

    @Test func connectingRequestStaysExclusiveAndIsNeverReplayedAfterLoss() throws {
        try withApp { state, _ in
            var selection = state.sessionAccess
            selection.set(.screen, to: .session)
            state.applySessionAccess(selection)
            let client = attach(state)
            state.status = .connecting
            state.draft = "Open the chart"
            state.ask(state.draft)
            client.events.connected(SessionCreated(session: "now"))
            let count = client.connection.sentEvents
            #expect(count > 0 && state.pendingText.isEmpty)
            state.draft = "Wait"
            state.ask(state.draft)
            #expect(state.draft == "Wait" && count == client.connection.sentEvents)
            client.events.disconnected("lost")
            #expect(state.draft == "Wait" && state.pendingText.isEmpty && !state.canStopTask)
            state.applySessionAccess(selection)
            let replacement = attach(state)
            state.ask(state.draft)
            #expect(replacement.connection.sentEvents == 1 && state.draft.isEmpty)
            client.events.error(.init(code: "bad_event", message: "Old connection"))
            #expect(state.draft.isEmpty && state.canStopTask)
        }
    }

    @Test func failedConnectionRestoresUnsentTextAndNeverResubmitsIt() throws {
        try withApp { state, _ in
            state.ensureBrain = { _, done in done(.failed("Startup failed")) }
            state.draft = "Open the chart"
            state.ask(state.draft)
            #expect(state.draft == "Open the chart" && state.pendingText.isEmpty)
            let replacement = attach(state)
            state.ask(state.draft)
            #expect(replacement.connection.sentEvents == 1 && state.draft.isEmpty)
        }
    }

    @Test func startingLiveNeverSubmitsAnUnfinishedPushToTalk() throws {
        try withApp { state, mic in
            let client = attach(state)
            state.startListening()
            #expect(state.listening && !state.canStartLive && mic.starts == 1)
            state.setLive(true)
            #expect(state.listening && !state.live && mic.stops == 0 && client.connection.sentEvents == 0)
            state.stop()
            #expect(!state.listening && mic.stops == 1)
        }
    }

    @Test func microphoneOffStillAllowsTextAndDoesNotRequestVoiceDisclosure() throws {
        try withApp { state, mic in
            var selection = state.sessionAccess
            selection.set(.microphone, to: .off)
            state.applySessionAccess(selection)
            let client = attach(state)
            state.startListening()
            state.setLive(true)
            #expect(mic.starts == 0 && !state.wantsLive && !state.live && !state.needsDisclosure)
            #expect(client.connection.sentEvents == 0)
            state.ask("What is selected?")
            #expect(client.connection.sentEvents == 1 && client.connection.sentFrames == 0)
        }
    }

    @Test func endingSessionStopsMicAndClearsOnlyTemporaryGrantsAndPendingWork() throws {
        try withApp { state, mic in
            var selection = state.sessionAccess
            selection.set(.microphone, to: .session)
            selection.set(.control, to: .session)
            selection.set(.screen, to: .day)
            state.applySessionAccess(selection)
            let client = attach(state)
            state.taskUpdated(TaskUpdated(taskID: "1", state: "active", title: "Example task"))
            state.startListening()
            #expect(mic.starts == 1 && state.listening)
            let late = mic.onChunk
            state.pendingText = ["queued"]
            state.endSession()
            late?(Data([0, 0]))
            state.stopListening()
            #expect(mic.stops == 1 && !state.listening && !state.live)
            #expect(client.stopped && client.connection.sentFrames == 0)
            #expect(state.session == nil && state.status == .off && state.sessionEnded)
            #expect(state.current == nil && state.pendingText.isEmpty)
            #expect(state.sessionAccess.duration(.microphone) == .off)
            #expect(state.sessionAccess.duration(.screen) == .day)
            #expect(state.sessionAccess.duration(.accessibility) == .always)
            #expect(state.effectiveMode == .guide && state.mode == .background)
            client.events.connected(SessionCreated(session: "stale"))
            #expect(state.status == .off && state.brainSession == nil)
        }
    }

    @Test func lostConnectionNeverReusesASessionGrant() throws {
        try withApp { state, _ in
            var selection = state.sessionAccess
            selection.set(.screen, to: .session)
            state.applySessionAccess(selection)
            let client = attach(state)
            client.events.disconnected("lost")
            #expect(!state.sessionAccess.allows(.screen))
            #expect(state.session == nil && state.reconnectAttempt == 0)
            state.connect()
            #expect(state.status == .off && !state.sessionAccess.permitsConnection())
        }
    }

    @Test func editingAccessWhileLiveStopsAudioAndStartsAFreshLimitedConnection() throws {
        try withApp { state, mic in
            var starts = 0
            state.ensureBrain = { _, _ in starts += 1 }
            let old = attach(state)
            state.setLive(true)
            #expect(state.live && mic.starts == 1)
            state.pendingText = ["discard this"]
            var selection = state.sessionAccess
            selection.set(.microphone, to: .off)
            selection.set(.inputMonitoring, to: .off)
            state.applySessionAccess(selection)
            #expect(!state.live && mic.stops == 1 && old.stopped)
            #expect(state.effectiveMode == .guide && state.pendingText.isEmpty)
            #expect(starts == 1 && state.status == .connecting)
            state.setLive(true)
            #expect(!state.live && mic.starts == 1)
        }
    }

    @Test func endingDuringStartupCancelsLateLaunchAndScheduledRetry() throws {
        try withApp { state, _ in
            var launches = 0
            var finish: ((BrainProcess.Outcome) -> Void)?
            var retry: DispatchWorkItem?
            state.scheduleReconnect = { _, work in retry = work }
            state.ensureBrain = { _, completion in launches += 1; finish = completion }
            state.connect()
            #expect(launches == 1)
            state.recover(after: "lost")
            state.endSession()
            finish?(.failed("late launch"))
            retry?.perform()
            #expect(state.session == nil && state.status == .off && launches == 1)
            #expect(state.reconnectAttempt == 0 && state.brainNote == nil)
        }
    }

    @Test func midnightEndsAnActiveStreamAndNeverRestoresItsSessionGrants() throws {
        try withApp { state, mic in
            var selection = state.sessionAccess
            selection.set(.control, to: .day)
            selection.set(.microphone, to: .session)
            state.applySessionAccess(selection)
            let deadline = try #require(selection.nextExpiry)
            let client = attach(state)
            state.startListening()
            state.refreshSessionAccess(at: deadline.addingTimeInterval(-0.001))
            #expect(!client.stopped && state.sessionOpen)
            state.refreshSessionAccess(at: deadline)
            #expect(client.stopped && !state.sessionOpen && mic.stops == 1)
            #expect(state.effectiveMode == .guide && !state.microphoneAllowed)
            #expect(state.sessionAccess.nextExpiry == nil)
            #expect(!SessionAccess(from: state.defaults).allows(.control))
        }
    }

    @Test func memoryRestrictionCoversExistingContextAndNewTasksWithoutDeletingTheStore() throws {
        try withApp { state, _ in
            state.companion.memoryEnabled = true
            state.remember(task: "Open the worksheet")
            let before = state.memoryContext
            #expect(!before.isEmpty)
            var selection = state.sessionAccess
            selection.set(.memory, to: .off)
            state.applySessionAccess(selection)
            #expect(state.memoryContext.isEmpty)
            state.remember(task: "This should not be saved")
            #expect(state.memory.context() == before)
            selection.set(.memory, to: .session)
            state.applySessionAccess(selection)
            #expect(state.memoryContext == before)
            state.companion.memoryEnabled = false
            #expect(state.memoryContext.isEmpty)
        }
    }

    @Test func liveMuteClosesHardwareButKeepsTheSessionAndDraft() throws {
        try withApp { state, mic in
            let client = attach(state)
            state.setLive(true)
            state.draft = "Keep this text"
            mic.onChunk?(Data([1, 0]))
            let late = mic.onChunk
            let events = client.connection.sentEvents
            #expect(client.connection.sentFrames == 1)
            state.toggleVoiceInput()
            late?(Data([2, 0]))
            #expect(state.live && state.liveMuted && !state.microphoneOpen)
            #expect(!state.menuBarActivity.microphoneOpen && !client.stopped)
            #expect(state.menuBarActivity.isActive && !state.sendingText.contains("voice"))
            #expect(!state.menuBarTitle.contains("when you ask"))
            #expect(mic.stops == 1 && client.connection.sentFrames == 1)
            #expect(client.connection.sentEvents == events)
            state.toggleVoiceInput()
            late?(Data([3, 0]))
            mic.onChunk?(Data([4, 0]))
            #expect(mic.starts == 2 && client.connection.sentFrames == 2)
            #expect(!state.liveMuted && state.microphoneOpen && state.session === client)
            #expect(state.draft == "Keep this text")
            state.setLiveMuted(true)
            state.endSession()
            #expect(!state.live && !state.liveMuted && mic.stops == 2)
        }
    }

    @Test func pushDuringStartupIsSentOnceAfterConsentEvenIfAlreadyReleased() throws {
        try withApp { state, mic in
            state.ensureBrain = { _, _ in }
            state.startListening()
            #expect(state.listening && state.status == .connecting)
            mic.onChunk?(Data([1, 0]))
            mic.tail = Data([2, 0])
            state.stopListening()
            let client = attach(state)
            var sent: [String] = []
            client.connection.sentTap = { sent.append($0.type) }
            #expect(client.connection.sentFrames == 0)
            client.events.connected(SessionCreated(session: "connected"))
            #expect(client.connection.sentFrames == 2)
            #expect(sent.filter { $0 == EventType.inputAudioEnd }.count == 1)
            state.stopListening()
            #expect(sent.filter { $0 == EventType.inputAudioEnd }.count == 1)
        }
    }

    @Test func cancelledStartupTalkNeverReachesTheNextSession() throws {
        try withApp { state, mic in
            state.ensureBrain = { _, _ in }
            state.startListening()
            mic.onChunk?(Data([1, 0]))
            mic.tail = Data([2, 0])
            state.stop()
            let client = attach(state)
            client.events.connected(SessionCreated(session: "fresh"))
            #expect(client.connection.sentFrames == 0)
            state.startListening()
            state.stopListening()
            #expect(client.connection.sentFrames == 1)
        }
    }

    @Test func pendingVoiceIsNeverForwardedToANewProviderAfterDisclosureChanges() throws {
        try withApp { state, mic in
            state.provider = "Local"
            state.model = "qwen2.5vl:7b"
            state.ensureBrain = { _, _ in }
            state.consent = Disclosure.Consent(accepted: Set(state.recipients(includeLive: false)))
            state.startListening()
            mic.onChunk?(Data([1, 0]))
            state.stopListening()
            let client = attach(state)
            client.events.connected(SessionCreated(session: "foreign", provider: "anthropic:test"))
            #expect(state.needsDisclosure && client.stopped && client.connection.sentFrames == 0)
            state.acceptDisclosure()
            let next = attach(state)
            next.events.connected(SessionCreated(session: "accepted", provider: "anthropic:test"))
            #expect(next.connection.sentFrames == 0)
        }
    }

    @Test func permissionsWindowFitsAndShowsIndependentDurations() throws {
        try withApp { state, _ in
            var selection = state.sessionAccess
            selection.set(.screen, to: .day)
            selection.set(.microphone, to: .session)
            selection.set(.control, to: .off)
            state.applySessionAccess(selection)
            attach(state)
            let appWindow = AppWindows.make("permissions", state: state)
            #expect(appWindow is FreefallWindow)
            let size = NSHostingView(rootView: SessionAccessView(state: state)).fittingSize
            let contentSize = try #require(appWindow.contentView?.fittingSize)
            #expect(contentSize.width == size.width && abs(contentSize.height - size.height) < 2)
            #expect(size.width <= 700 && size.height <= 640 && size.height > 400)
            guard let folder = ProcessInfo.processInfo.environment["FREEFALL_TEST_ARTIFACTS"] else { return }
            for scheme in [ColorScheme.light, .dark] {
                let view = SessionAccessView(state: state).environment(\.colorScheme, scheme)
                let host = NSHostingView(rootView: view)
                let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host
                window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
                let file = "permissions-\(scheme == .light ? "light" : "dark").png"
                host.setFrameSize(size)
                host.layoutSubtreeIfNeeded()
                let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                let png = try #require(rep.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(file))
            }
        }
    }
}
