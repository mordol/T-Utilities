/// Priority-list rules, kept free of CoreAudio so they can be tested.
enum PinPolicy {
    /// First run: the device in use goes first, so turning the module on changes nothing. Later: devices seen for
    /// the first time go last, so a new headset never takes over by itself.
    static func merged(priority: [String], connected: [String], current: String?) -> [String] {
        var result = priority
        if result.isEmpty, let current { result.append(current) }
        for uid in connected where !result.contains(uid) {
            result.append(uid)
        }
        return result
    }

    /// The highest-ranked connected device, or nil when none of them is connected.
    static func target(priority: [String], connected: Set<String>) -> String? {
        priority.first(where: connected.contains)
    }

    static func promoted(_ uid: String, in priority: [String]) -> [String] {
        [uid] + priority.filter { $0 != uid }
    }
}
