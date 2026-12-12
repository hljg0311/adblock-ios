import Foundation

final class Blocklist {
    static let appGroupID = "group.com.yang.adblock"
    static let updateURL = URL(string: "https://raw.githubusercontent.com/privacy-protection-tools/anti-AD/master/anti-ad-domains.txt")!

    private var domains: Set<String> = []
    private(set) var count: Int = 0

    func load() {
        var text: String?
        if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupID) {
            let file = container.appendingPathComponent("blocklist.txt")
            if let content = try? String(contentsOf: file, encoding: .utf8), content.count > 1000 {
                text = content
            }
        }
        if text == nil, let url = Bundle.main.url(forResource: "blocklist", withExtension: "txt") {
            text = try? String(contentsOf: url, encoding: .utf8)
        }
        guard let content = text else { return }
        var set = Set<String>()
        set.reserveCapacity(120000)
        for line in content.split(separator: "\n") {
            let domain = line.trimmingCharacters(in: .whitespaces).lowercased()
            if domain.isEmpty || domain.hasPrefix("#") { continue }
            set.insert(domain)
        }
        domains = set
        count = set.count
    }

    func isBlocked(_ domain: String) -> Bool {
        var current = domain
        while true {
            if domains.contains(current) { return true }
            guard let dot = current.firstIndex(of: ".") else { return false }
            current = String(current[current.index(after: dot)...])
            if !current.contains(".") {
                return domains.contains(current)
            }
        }
    }
}

enum SharedStats {
    static var defaults: UserDefaults? {
        UserDefaults(suiteName: Blocklist.appGroupID)
    }

    static func todayKey() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return "blocked_" + formatter.string(from: Date())
    }

    static func todayCount() -> Int {
        defaults?.integer(forKey: todayKey()) ?? 0
    }

    static func addBlocked(_ n: Int) {
        guard let defaults else { return }
        let key = todayKey()
        defaults.set(defaults.integer(forKey: key) + n, forKey: key)
    }
}
