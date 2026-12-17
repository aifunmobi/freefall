import Foundation

/// A ceiling on the Mac app's use of a connected session. This cannot grant
/// access in macOS, accept a provider disclosure, or turn a feature on.
public struct SessionAccess: Equatable, Sendable {
    public enum Capability: String, CaseIterable, Sendable {
        case screen, accessibility, microphone, control, inputMonitoring, memory
        case workspaces, workflows
    }

    public enum Duration: String, Codable, CaseIterable, Sendable {
        case off, session, day, always
    }

    private struct Grant: Codable, Equatable, Sendable {
        let duration: Duration
        let until: Date?

        func valid(at now: Date) -> Bool {
            switch duration {
            case .day: return until.map { now < $0 } ?? false
            case .always, .session: return until == nil
            case .off: return false
            }
        }
    }

    private var grants: [Capability: Grant] = [:]

    /// Compatibility for an install without limits, and for the standalone
    /// client. Once saved, missing entries are *off*, never reset to Always.
    public init() {
        // The two new local tools always start off, even on an existing Mac.
        for capability in Capability.allCases where capability != .workspaces && capability != .workflows {
            grants[capability] = Grant(duration: .always, until: nil)
        }
    }

    public func duration(_ capability: Capability, at now: Date = Date()) -> Duration {
        guard let grant = grants[capability], grant.valid(at: now) else { return .off }
        return grant.duration
    }

    public func allows(_ capability: Capability, at now: Date = Date()) -> Bool {
        duration(capability, at: now) != .off
    }

    public mutating func set(_ capability: Capability, to duration: Duration, at now: Date = Date(),
                             calendar: Calendar = .current) {
        // Store the actual next midnight, including 23- and 25-hour days.
        let end = duration == .day ? calendar.dateInterval(of: .day, for: now)?.end : nil
        let grant = Grant(duration: duration, until: end)
        grants[capability] = grant.valid(at: now) ? grant : nil
    }

    public var nextExpiry: Date? { grants.values.compactMap(\.until).min() }
    public var hasSessionGrants: Bool { grants.values.contains { $0.duration == .session } }

    /// An immutable copy travels with the client. Stop the old client at the
    /// first deadline even if the app's expiry timer has not fired yet.
    public func expired(at now: Date = Date()) -> Bool { nextExpiry.map { $0 <= now } ?? false }

    public mutating func expire(at now: Date = Date(), endingSession: Bool = false) {
        grants = grants.filter { _, grant in
            grant.valid(at: now) && !(endingSession && grant.duration == .session)
        }
    }

    /// Every real session needs both screen access and local secure-field
    /// checks. Never downgrade to sending an unmasked screen.
    public func permitsConnection(at now: Date = Date()) -> Bool {
        allows(.screen, at: now) && allows(.accessibility, at: now) && !expired(at: now)
    }

    public func limiting(_ mode: InputMode, at now: Date = Date()) -> InputMode {
        guard mode == .background || mode == .drive else { return mode }
        // Acting requires both control and the listen-only emergency stop tap.
        return allows(.control, at: now) && allows(.inputMonitoring, at: now) ? mode : .guide
    }

    /// Session grants never leave memory, even when replacing an Always grant
    /// or when Freefall quits unexpectedly. Loading a damaged record fails shut.
    public static let storageKey = "sessionAccess.v1"

    public func save(to defaults: UserDefaults) {
        var saved: [String: Grant] = [:]
        for (key, grant) in grants where grant.duration == .always || grant.duration == .day {
            saved[key.rawValue] = grant
        }
        defaults.set((try? JSONEncoder().encode(saved)) ?? Data(), forKey: Self.storageKey)
    }

    public init(from defaults: UserDefaults, at now: Date = Date()) {
        guard defaults.object(forKey: Self.storageKey) != nil else { self.init(); return }
        self.init()
        grants.removeAll()
        guard let data = defaults.data(forKey: Self.storageKey),
              let saved = try? JSONDecoder().decode([String: Grant].self, from: data) else { return }
        for (key, grant) in saved where grant.valid(at: now) && grant.duration != .session {
            guard let capability = Capability(rawValue: key) else { continue }
            grants[capability] = grant
        }
        // Don't let a later clock change bring an expired grant back to life.
        if grants.count != saved.count { save(to: defaults) }
    }
}
