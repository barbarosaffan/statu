import Foundation
import Testing
import StatuCore

@Test func profileTransitions() throws {
    let profile = AppProfile(routine: ["a": "A", "b": "B", "com.apple.finder": "Finder", "dev.statu.app": "Statu"],
                             lite: ["b", "unknown"])
    let lite = profile.changes(forLite: true, running: ["a", "extra", "com.apple.finder", "dev.statu.app"])
    #expect(lite.open == ["b"])
    #expect(lite.quit == ["a"])
    let routine = profile.changes(forLite: false, running: ["b", "extra"])
    #expect(routine.open == ["a"])
    #expect(routine.quit.isEmpty)
    let repeated = profile.changes(forLite: true, running: ["b"])
    #expect(repeated.open.isEmpty && repeated.quit.isEmpty)
    #expect(try JSONDecoder().decode(AppProfile.self, from: JSONEncoder().encode(profile)) == profile)
}

@Test func liteClosesSettingsWithoutAddingItToRoutine() {
    let profile = AppProfile(routine: ["a": "A"], lite: ["a"])
    let settings = AppProfile.systemSettings
    let running: Set<String> = ["a", settings, "unrelated"]
    #expect(profile.changes(forLite: true, running: running).quit == [settings])
    #expect(profile.changes(forLite: false, running: running).quit.isEmpty)
    #expect(profile.changes(forLite: false, running: ["a"]).open.isEmpty)
    #expect(profile.changes(forLite: true, running: ["a"]).quit.isEmpty)
}

@Test func chatReopenIsBoundedAndOnlyForPendingRoutineWindow() {
    let chat: Set<String> = [AppProfile.chatGPT]
    let attempts = (0..<20).filter { AppProfile.shouldReopenChat(lite: false, pending: chat, attempt: $0) }
    #expect(attempts == [8])
    #expect(!AppProfile.shouldReopenChat(lite: true, pending: chat, attempt: 8))
    #expect(!AppProfile.shouldReopenChat(lite: false, pending: ["other"], attempt: 8))
}
