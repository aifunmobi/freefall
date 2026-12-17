import Foundation
import FreefallCore
import Testing

struct SessionAccessTests {
    @Test func localObservationIsExplicitAndTheGrantsAreIndependent() {
        var access = SessionAccess()
        #expect(!access.allows(.workspaces))
        #expect(!access.allows(.workflows))
        access.set(.workspaces, to: .session)
        #expect(access.allows(.workspaces))
        #expect(!access.allows(.workflows))
        access.set(.workflows, to: .always)
        access.expire(endingSession: true)
        #expect(!access.allows(.workspaces))
        #expect(access.allows(.workflows))
    }

    @Test func permissionsAreIndependentAndOnlyPersistentGrantsSurviveRelaunch() throws {
        let name = "ai.freefall.tests.access.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var access = SessionAccess(from: defaults)
        #expect(access == SessionAccess())
        let today = Date(timeIntervalSince1970: 1_760_012_345)
        access.set(.microphone, to: .session, at: today)
        access.set(.control, to: .off, at: today)
        access.set(.screen, to: .day, at: today)
        access.set(.accessibility, to: .always, at: today)
        access.save(to: defaults)
        let tomorrow = try #require(access.nextExpiry)
        #expect(access.allows(.microphone, at: today))
        #expect(access.permitsConnection(at: today))
        #expect(access.limiting(.background, at: today) == .guide)
        let relaunched = SessionAccess(from: defaults, at: today)
        #expect(relaunched.duration(.screen, at: today) == .day)
        #expect(relaunched.nextExpiry == tomorrow)
        #expect(relaunched.duration(.microphone, at: today) == .off)
        #expect(relaunched.duration(.control, at: today) == .off)
        #expect(relaunched.duration(.accessibility, at: today) == .always)
        access.expire(at: today, endingSession: true)
        #expect(access == relaunched)
        #expect(!access.permitsConnection(at: tomorrow))
        #expect(!SessionAccess(from: defaults, at: tomorrow).allows(.screen, at: tomorrow))
        #expect(!SessionAccess(from: defaults, at: today).allows(.screen, at: today))
    }

    @Test func aDayExpiresAtTheNextLocalMidnightEvenAcrossDaylightSaving() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        for (month, day, hours) in [(3, 8, 23), (11, 1, 25)] {
            let start = try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: day)))
            let end = start.addingTimeInterval(TimeInterval(hours * 3600))
            var access = SessionAccess()
            access.set(.screen, to: .day, at: start, calendar: calendar)
            #expect(access.nextExpiry == end)
            #expect(access.permitsConnection(at: end.addingTimeInterval(-0.001)))
            #expect(access.expired(at: end))
            #expect(!access.permitsConnection(at: end))
            access.expire(at: end)
            #expect(access.nextExpiry == nil)
            #expect(access.duration(.screen, at: start) == .off)
        }
    }

    @Test func brokenOrIncompleteRecordsNeverGrantAccess() throws {
        let name = "ai.freefall.tests.access.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        for example in ["invalid", "{}", #"{"screen":{"duration":"day"}}"#,
                        #"{"screen":{"duration":"session"}}"#, #"{"screen":{"duration":"always","until":0}}"#] {
            defaults.set(Data(example.utf8), forKey: SessionAccess.storageKey)
            let loaded = SessionAccess(from: defaults)
            #expect(!loaded.permitsConnection())
            #expect(SessionAccess.Capability.allCases.allSatisfy { !loaded.allows($0) })
        }
    }

    @Test func changingAlwaysToSessionRemovesThePreviousGrantFromDisk() throws {
        let name = "ai.freefall.tests.access.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var access = SessionAccess()
        access.save(to: defaults)
        for key in SessionAccess.Capability.allCases {
            access.set(key, to: .session)
            access.save(to: defaults)
            #expect(access.duration(key) == .session)
            #expect(SessionAccess(from: defaults).duration(key) == .off)
        }
        access.expire(endingSession: true)
        #expect(SessionAccess.Capability.allCases.allSatisfy { !access.allows($0) })
    }
}
