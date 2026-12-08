import Foundation

struct SMBServer: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var displayName: String
    var host: String
    var port: Int = 445
    var username: String = ""
    var domain: String = ""
    var useGuest: Bool = false

    var baseURL: URL? {
        let hostname = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let invalidHostCharacters = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: "/\\?#@"))
        guard (1...65_535).contains(port), !hostname.isEmpty,
              hostname.rangeOfCharacter(from: invalidHostCharacters) == nil else {
            return nil
        }

        var components = URLComponents()
        components.scheme = "smb"
        components.host = hostname
        if port != 445 {
            components.port = port
        }
        return components.url
    }

    var resolvedUsername: String {
        if useGuest {
            return "guest"
        }
        return username.isEmpty ? "guest" : username
    }
}
