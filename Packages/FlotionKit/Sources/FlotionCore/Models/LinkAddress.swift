import Foundation

/// The same destinations are allowed when creating, pasting and opening a link.
public enum LinkAddress {
    public static func fromField(_ text: String) -> String? {
        if url(text) != nil { return text }
        let email = text.contains("@") && !text.contains(where: { ":/?#".contains($0) })
        let address = (email ? "mailto:" : "https://") + text
        return validated(address)
    }

    public static func fromPaste(_ text: String) -> String? {
        let address = text.lowercased().hasPrefix("www.") ? "https://" + text : text
        return validated(address)
    }

    /// Check a supplied destination without adding a scheme or rewriting its spelling.
    public static func validated(_ address: String) -> String? {
        url(address) == nil ? nil : address
    }

    /// Never resolve a relative destination from an imported document as a website.
    /// Foundation may encode the URL for opening. Keep the original spelling in the note.
    public static func url(_ text: String) -> URL? {
        guard !text.isEmpty, !text.contains(where: { $0.isWhitespace || $0 == "\\" }),
              text.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        guard let parts = URLComponents(string: text),
              let url = parts.url, let scheme = parts.scheme?.lowercased() else { return nil }
        switch scheme {
        case "mailto":
            let pair = parts.path.split(separator: "@", omittingEmptySubsequences: false)
            guard parts.host == nil, pair.count == 2, !pair[0].isEmpty, !pair[0].contains("/"),
                  validHost(String(pair[1])) else { return nil }
        case "https", "http":
            guard let host = url.host, parts.user == nil, parts.password == nil,
                  validHost(host) || host == "localhost" || host.hasPrefix("["),
                  (1...65535).contains(parts.port ?? 443) else { return nil }
        default: return nil
        }
        return url
    }

    private static func validHost(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        return labels.count > 1 && labels.allSatisfy { part in
            !part.isEmpty && part.first != "-" && part.last != "-" &&
                part.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }
    }
}
