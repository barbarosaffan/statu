public struct AppProfile: Codable, Equatable, Sendable {
    public static let systemSettings = "com.apple.systempreferences"
    public static let chatGPT = "com.openai.codex"

    public static func shouldReopenChat(lite: Bool, pending: Set<String>, attempt: Int) -> Bool {
        !lite && attempt == 8 && pending.contains(chatGPT)
    }

    public var routine: [String: String]
    public var lite: Set<String>

    public init(routine: [String: String], lite: Set<String>) {
        self.routine = routine
        self.lite = lite
    }

    public func changes(forLite: Bool, running: Set<String>) -> (open: [String], quit: [String]) {
        let managed = Set(routine.keys).subtracting(["com.apple.finder", "dev.statu.app"])
        let desired = forLite ? managed.intersection(lite) : managed
        var quit = running.intersection(managed).subtracting(desired)
        if forLite && running.contains(Self.systemSettings) && !lite.contains(Self.systemSettings) {
            quit.insert(Self.systemSettings)
        }
        return (desired.subtracting(running).sorted(), quit.sorted())
    }
}
