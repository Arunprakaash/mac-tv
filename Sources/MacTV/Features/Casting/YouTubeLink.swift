import Foundation

/// A validated link to an official YouTube video, ready for either the 10-foot TV interface or a
/// desktop browser.
struct YouTubeLink: Equatable, Hashable, Sendable {
    let videoID: String
    let playlistID: String?
    let startSeconds: Int?

    private static let officialHosts: Set<String> = [
        "youtube.com",
        "www.youtube.com",
        "m.youtube.com",
        "music.youtube.com",
        "youtu.be",
        "youtube-nocookie.com",
        "www.youtube-nocookie.com",
    ]

    init?(videoID: String, playlistID: String? = nil, startSeconds: Int? = nil) {
        guard Self.isValidVideoID(videoID) else { return nil }
        if let playlistID, !Self.isValidPlaylistID(playlistID) { return nil }
        self.videoID = videoID
        self.playlistID = playlistID
        self.startSeconds = startSeconds.flatMap { $0 > 0 ? $0 : nil }
    }

    func withStartSeconds(_ seconds: Int?) -> YouTubeLink {
        YouTubeLink(videoID: videoID, playlistID: playlistID, startSeconds: seconds ?? startSeconds) ?? self
    }

    /// URL for Mac TV's built-in 10-foot YouTube player (`youtube.com/tv`).
    var tvURL: URL {
        var query = ["v=\(videoID)"]
        if let playlistID { query.append("list=\(playlistID)") }
        if let startSeconds, startSeconds > 0 { query.append("t=\(startSeconds)s") }
        return URL(string: "https://www.youtube.com/tv#/watch?\(query.joined(separator: "&"))")!
    }

    /// URL for a desktop browser such as Brave or Chrome.
    var desktopURL: URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.youtube.com"
        components.path = "/watch"
        var items = [URLQueryItem(name: "v", value: videoID)]
        if let playlistID { items.append(URLQueryItem(name: "list", value: playlistID)) }
        if let startSeconds, startSeconds > 0 { items.append(URLQueryItem(name: "t", value: "\(startSeconds)s")) }
        components.queryItems = items
        return components.url!
    }

    /// Parses a YouTube URL or a bare 11-character video ID.
    static func parse(_ raw: String) -> YouTubeLink? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 4096,
              !trimmed.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        if isValidVideoID(trimmed) {
            return YouTubeLink(videoID: trimmed)
        }
        guard let url = WebsiteAddress.url(from: trimmed) else { return nil }
        return parse(url)
    }

    /// Parses an official YouTube HTTP or HTTPS URL into a video link.
    static func parse(_ url: URL) -> YouTubeLink? {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host?.lowercased(), officialHosts.contains(host),
              url.user == nil, url.password == nil,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }

        var query = queryDictionary(from: components.queryItems)
        var pathSegments = components.path.split(separator: "/").map(String.init)

        // youtube.com/tv puts the route and parameters inside the fragment: `#/watch?v=...`
        if let fragment = components.fragment, !fragment.isEmpty {
            let fragmentParts = fragment.split(separator: "?", maxSplits: 1).map(String.init)
            if fragmentParts.count == 2,
               let fragmentQuery = URLComponents(string: "https://youtube.com/?" + fragmentParts[1])?.queryItems {
                for (key, value) in queryDictionary(from: fragmentQuery) where query[key] == nil {
                    query[key] = value
                }
            }
            if pathSegments.first?.lowercased() == "tv" {
                let fragmentPath = fragmentParts[0].split(separator: "/").map(String.init)
                if !fragmentPath.isEmpty { pathSegments = fragmentPath }
            }
        }

        let videoID: String?
        if host == "youtu.be" {
            videoID = pathSegments.first
        } else if let queryVideo = query["v"] {
            videoID = queryVideo
        } else if pathSegments.count >= 2,
                  ["shorts", "live", "embed", "v"].contains(pathSegments[0].lowercased()) {
            videoID = pathSegments[1]
        } else {
            videoID = nil
        }

        guard let videoID else { return nil }
        let playlist = query["list"].flatMap { isValidPlaylistID($0) ? $0 : nil }
        let start = (query["t"] ?? query["start"]).flatMap(parseTimestamp)
        return YouTubeLink(videoID: videoID, playlistID: playlist, startSeconds: start)
    }

    /// A YouTube service configured to play this video in Mac TV.
    static func service(for link: YouTubeLink) -> Service {
        Service(
            id: "youtube",
            name: "YouTube",
            kind: .web(link.tvURL),
            icon: "youtube.png",
            accent: "#FF2D2D",
            deep: "#2B0606",
            userAgent: UserAgent.smartTV,
            dpadNavigation: false
        )
    }

    static func isValidVideoID(_ value: String) -> Bool {
        value.count == 11 && value.unicodeScalars.allSatisfy { scalar in
            (scalar >= "a" && scalar <= "z")
                || (scalar >= "A" && scalar <= "Z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "-" || scalar == "_"
        }
    }

    static func isValidPlaylistID(_ value: String) -> Bool {
        (2...128).contains(value.count) && value.unicodeScalars.allSatisfy { scalar in
            (scalar >= "a" && scalar <= "z")
                || (scalar >= "A" && scalar <= "Z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "-" || scalar == "_"
        }
    }

    /// Parses YouTube timestamps like `90`, `90s`, `2m15s`, or `1h2m3s`.
    static func parseTimestamp(_ raw: String) -> Int? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !value.isEmpty else { return nil }
        if let plain = Int(value), plain >= 0 { return plain }
        var total = 0
        var number = ""
        var matchedUnit = false
        for char in value {
            if char.isNumber {
                number.append(char)
            } else if let amount = Int(number), !number.isEmpty {
                switch char {
                case "h": total += amount * 3600
                case "m": total += amount * 60
                case "s": total += amount
                default: return nil
                }
                number = ""
                matchedUnit = true
            } else {
                return nil
            }
        }
        if !number.isEmpty {
            guard matchedUnit, let trailing = Int(number) else { return nil }
            total += trailing
        }
        return matchedUnit && total >= 0 ? total : nil
    }

    private static func queryDictionary(from items: [URLQueryItem]?) -> [String: String] {
        var result: [String: String] = [:]
        for item in items ?? [] {
            let key = item.name.lowercased()
            if result[key] == nil, let value = item.value, !value.isEmpty {
                result[key] = value
            }
        }
        return result
    }
}
