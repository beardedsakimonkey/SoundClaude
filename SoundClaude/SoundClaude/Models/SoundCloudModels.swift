import Foundation

struct SoundCloudUser: Codable, Sendable, Hashable {
    let urn: String?
    let username: String
    let avatarURL: URL?
    let permalinkURL: URL
    var followersCount: Int? = nil
    var fullName: String? = nil
    var trackCount: Int? = nil
    var repostsCount: Int? = nil
    var playlistCount: Int? = nil
    var publicFavoritesCount: Int? = nil
    var stationURN: String? = nil
    var isVerified: Bool? = nil

    enum CodingKeys: String, CodingKey {
        case urn
        case username
        case avatarURL = "avatar_url"
        case permalinkURL = "permalink_url"
        case fullName = "full_name"
        case followersCount = "followers_count"
        case trackCount = "track_count"
        case repostsCount = "reposts_count"
        case playlistCount = "playlist_count"
        case publicFavoritesCount = "public_favorites_count"
        case stationURN = "station_urn"
        case isVerified = "verified"
    }
}

extension SoundCloudUser {
    // SoundCloud allows usernames made only of invisible characters (e.g.
    // U+200F marks), which render zero-width; fall back to the permalink slug
    // so the name still shows and stays clickable.
    static func visibleUsername(_ username: String, permalinkURL: URL) -> String {
        let isInvisible = username.unicodeScalars.allSatisfy {
            $0.properties.isWhitespace || $0.properties.generalCategory == .format
        }
        return isInvisible ? permalinkURL.lastPathComponent : username
    }
}

enum ArtistUserList: String, Codable, Sendable, Hashable, CaseIterable {
    case followers
    case following = "followings"

    var title: String {
        switch self {
        case .followers: "Followers"
        case .following: "Following"
        }
    }
}

enum ArtistTrackSortOrder: String, CaseIterable, Sendable {
    case recent
    case top

    var title: String {
        switch self {
        case .recent: "Newest"
        case .top: "Popular"
        }
    }
}

struct SoundCloudUserPage: Sendable {
    let users: [SoundCloudUser]
    let nextURL: URL?
}

struct RawUserPage: Decodable {
    let collection: [RawUser]
    let nextURL: URL?

    enum CodingKeys: String, CodingKey {
        case collection
        case nextURL = "next_href"
    }
}

struct SoundCloudWebProfile: Sendable, Identifiable {
    let url: URL
    let title: String
    let service: String

    var id: URL { url }

    var iconAsset: String? {
        switch service {
        case "facebook", "youtube", "spotify", "twitter", "bandcamp", "instagram", "tumblr": "Profile-\(service)"
        default: nil
        }
    }
}

struct RawWebProfile: Decodable {
    let url: String?
    let title: String?
    let service: String?
    var network: String? = nil

    func normalized() -> SoundCloudWebProfile? {
        guard let rawURL = url?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: rawURL),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty else { return nil }
        let service = (service ?? network)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let title = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let serviceName = switch service {
        case "youtube": "YouTube"
        case "facebook": "Facebook"
        case "spotify": "Spotify"
        case "instagram": "Instagram"
        case "twitter": "Twitter"
        case "tiktok": "TikTok"
        case "bandcamp": "Bandcamp"
        case "", "personal", "website": host
        default: service.capitalized
        }
        return SoundCloudWebProfile(url: url, title: title.isEmpty ? serviceName : title, service: service)
    }
}

struct SoundCloudArtistDetails: Sendable {
    let user: SoundCloudUser
    let description: String?
    let city: String?
    let country: String?
    let followersCount: Int?
    let followingsCount: Int?
    let trackCount: Int?
}

struct SoundCloudTrack: Codable, Identifiable, Sendable, Hashable {
    let urn: String
    let title: String
    let artist: SoundCloudUser
    let artworkURL: URL?
    let waveformURL: URL?
    let permalinkURL: URL
    let durationMilliseconds: Int
    let access: Access
    let secretToken: String?
    var likesCount: Int? = nil
    var repostsCount: Int? = nil
    var commentCount: Int? = nil
    var genre: String? = nil
    var createdAt: String? = nil
    var stationURN: String? = nil

    var id: String { urn }
    var uploader: String { artist.username }
    var displayArtworkURL: URL? { artworkURL ?? artist.avatarURL }

    enum Access: String, Codable, Sendable {
        case playable
        case preview
        /// Only DRM-encrypted streams, which play in SoundCloud's own player.
        case protected
        case blocked

        /// Maps api-v2 track policies. MONETIZE tracks play in full with ads on the website.
        init?(policy: String) {
            switch policy {
            case "ALLOW", "MONETIZE": self = .playable
            case "SNIP": self = .preview
            case "BLOCK": self = .blocked
            default: return nil
            }
        }
    }
}

extension Array where Element == SoundCloudTrack {
    func filtered(by searchText: String) -> [SoundCloudTrack] {
        // Normalize styled Unicode letters to their plain equivalents for matching.
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCompatibilityMapping
        guard !query.isEmpty else { return self }
        return filter {
            $0.title.precomposedStringWithCompatibilityMapping.localizedStandardContains(query)
                || $0.artist.username.precomposedStringWithCompatibilityMapping.localizedStandardContains(query)
        }
    }
}

struct SoundCloudTrackPage: Sendable {
    let tracks: [SoundCloudTrack]
    let nextURL: URL?
}

enum SoundCloudFeedContent: Codable, Sendable {
    case track(SoundCloudTrack)
    case playlist(SoundCloudPlaylist)

    var urn: String {
        switch self {
        case let .track(track): track.urn
        case let .playlist(playlist): playlist.urn
        }
    }

    var title: String {
        switch self {
        case let .track(track): track.title
        case let .playlist(playlist): playlist.title
        }
    }

    var displayArtworkURL: URL? {
        switch self {
        case let .track(track): track.displayArtworkURL
        case let .playlist(playlist): playlist.displayArtworkURL
        }
    }

    /// Repost endpoints expose content creation time, not the time it was reposted.
    static func sortedByCreationDate(_ contents: [Self]) -> [Self] {
        func date(for content: Self) -> Date {
            let timestamp: String?
            switch content {
            case let .track(track): timestamp = track.createdAt
            case let .playlist(playlist): timestamp = playlist.createdAt
            }
            return timestamp.flatMap(SoundCloudDate.parse) ?? .distantPast
        }

        return contents.map { (content: $0, date: date(for: $0)) }
            .sorted {
                if $0.date != $1.date { return $0.date > $1.date }
                return $0.content.urn < $1.content.urn
            }
            .map(\.content)
    }

    var owner: SoundCloudUser {
        switch self {
        case let .track(track): track.artist
        case let .playlist(playlist): playlist.owner
        }
    }

    var track: SoundCloudTrack? {
        guard case let .track(track) = self else { return nil }
        return track
    }
}

struct SoundCloudFeedItem: Codable, Identifiable, Sendable {
    let content: SoundCloudFeedContent
    let user: SoundCloudUser
    let isRepost: Bool
    let createdAt: Date

    // Content can appear more than once when different users repost it.
    var id: String {
        "\(content.urn)|\(user.urn ?? user.permalinkURL.absoluteString)|\(isRepost)|\(createdAt.timeIntervalSince1970)"
    }
}

/// What the search field offers while typing: ways to finish the query, then its top results.
struct SoundCloudSearchSuggestions: Sendable {
    var queries: [String] = []
    var results: [SoundCloudSearchResult] = []

    var isEmpty: Bool { queries.isEmpty && results.isEmpty }
}

enum SoundCloudSearchResult: Sendable, Equatable {
    case user(SoundCloudUser)
    case track(SoundCloudTrack)
    case playlist(SoundCloudPlaylist)
}

extension SoundCloudSearchResult: Identifiable {
    var id: String {
        switch self {
        case let .user(user): user.permalinkURL.absoluteString
        case let .track(track): track.urn
        case let .playlist(playlist): playlist.urn
        }
    }

    var title: String {
        switch self {
        case let .user(user): user.username
        case let .track(track): track.title
        case let .playlist(playlist): playlist.title
        }
    }

    var artworkURL: URL? {
        switch self {
        case let .user(user): user.avatarURL
        case let .track(track): track.displayArtworkURL
        case let .playlist(playlist): playlist.displayArtworkURL
        }
    }

    var isUser: Bool {
        if case .user = self { true } else { false }
    }
}

struct SoundCloudSearchResultPage: Sendable {
    let results: [SoundCloudSearchResult]
    let nextURL: URL?
}

// api-v2 /search mixes users, tracks, and playlists, told apart by `kind`.
struct RawSearchResult: Decodable {
    let result: SoundCloudSearchResult?

    private enum CodingKeys: String, CodingKey {
        case kind
    }

    init(from decoder: Decoder) throws {
        let kind = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(String.self, forKey: .kind)
        // Skip kinds and items the app cannot show rather than failing the page.
        result = switch kind {
        case "user": (try? RawUser(from: decoder))?.normalized().map(SoundCloudSearchResult.user)
        case "track": (try? RawTrack(from: decoder))?.normalized().map(SoundCloudSearchResult.track)
        case "playlist": (try? RawPlaylist(from: decoder))?.normalized().map(SoundCloudSearchResult.playlist)
        default: nil
        }
    }
}

struct RawSearchResultPage: Decodable {
    let collection: [RawSearchResult]
    let nextURL: URL?

    enum CodingKeys: String, CodingKey {
        case collection
        case nextURL = "next_href"
    }
}

struct SoundCloudFeedPage: Sendable {
    let items: [SoundCloudFeedItem]
    let nextURL: URL?
}

struct RawFeedPage: Decodable {
    let collection: [RawFeedActivity]
    let nextURL: URL?

    enum CodingKeys: String, CodingKey {
        case collection
        case nextURL = "next_href"
    }
}

// api-v2 /stream activities include the reposting user inline.
struct RawFeedActivity: Decodable {
    let content: SoundCloudFeedContent?
    let isRepost: Bool
    let user: SoundCloudUser?
    let createdAt: Date?

    enum CodingKeys: String, CodingKey {
        case type, track, playlist, user
        case createdAt = "created_at"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        isRepost = type == "track-repost" || type == "playlist-repost"
        switch type {
        case "track", "track-repost":
            content = try container.decodeIfPresent(RawTrack.self, forKey: .track)?
                .normalized().map(SoundCloudFeedContent.track)
        case "playlist", "playlist-repost":
            content = try container.decodeIfPresent(RawPlaylist.self, forKey: .playlist)?
                .normalized().map(SoundCloudFeedContent.playlist)
        default:
            content = nil
            user = nil
            createdAt = nil
            return
        }
        user = try container.decodeIfPresent(RawUser.self, forKey: .user)?.normalized()
        let timestamp = try container.decode(String.self, forKey: .createdAt)
        guard let date = SoundCloudDate.parse(timestamp) else {
            throw DecodingError.dataCorruptedError(
                forKey: .createdAt, in: container, debugDescription: "Invalid feed timestamp"
            )
        }
        createdAt = date
    }
}

struct SoundCloudPlaylist: Codable, Identifiable, Sendable, Hashable {
    let urn: String
    let title: String
    let owner: SoundCloudUser
    var artworkURL: URL?
    var permalinkURL: URL
    var description: String?
    let trackCount: Int?
    let durationMilliseconds: Int?
    let isPrivate: Bool
    var lastModified: String? = nil
    var createdAt: String? = nil

    var tagList: String? = nil
    /// nil where the API response did not say.
    var isAlbum: Bool? = nil

    var tags: [String] { SoundCloudTags.parse(tagList) }

    var isSystemPlaylist: Bool { urn.hasPrefix("soundcloud:system-playlists:") }

    /// Stations open on the station page rather than the playlist page.
    var isStation: Bool {
        urn.hasPrefix("soundcloud:system-playlists:track-stations:")
            || urn.hasPrefix("soundcloud:system-playlists:artist-stations:")
    }

    static func systemPlaylist(urn: String, title: String, contents: SoundCloudStation? = nil) -> Self {
        let url = URL(string: "https://soundcloud.com")!
        return Self(
            urn: urn, title: contents?.title ?? title,
            owner: SoundCloudUser(urn: nil, username: "SoundCloud", avatarURL: nil, permalinkURL: url),
            artworkURL: contents?.artworkURL,
            permalinkURL: contents?.permalinkURL ?? url.appending(path: "discover/sets")
                .appending(path: String(urn.dropFirst("soundcloud:system-playlists:".count))),
            description: contents?.description, trackCount: contents?.trackCount,
            durationMilliseconds: nil, isPrivate: false, lastModified: contents?.lastUpdated
        )
    }

    var id: String { urn }

    var displayArtworkURL: URL? { artworkURL ?? owner.avatarURL }
}

struct SoundCloudPlaylistPage: Sendable {
    let playlists: [SoundCloudPlaylist]
    let nextURL: URL?
}

struct SoundCloudTrackDetails: Sendable, Equatable {
    var tags: [String] = []
    let track: SoundCloudTrack
    let description: String?
    let genre: String?
    let createdAt: String?
    let playbackCount: Int?
    let favoritingsCount: Int?
    var commentCount: Int?
    var release: SoundCloudReleaseInfo?
}

/// Distributor metadata the website lists in place of a missing description.
struct SoundCloudReleaseInfo: Sendable, Equatable {
    let label: String?
    let releaseDate: Date?
    let pLine: String?
    let cLine: String?

    init?(label: String?, releaseDate: String?, pLine: String?, cLine: String?) {
        // The API prefixes P/C lines with "℗"/"©" even when the line itself is
        // empty, so require actual content rather than just non-whitespace.
        func nonempty(_ value: String?) -> String? {
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  trimmed.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains)
            else { return nil }
            return trimmed
        }
        self.label = nonempty(label)
        self.releaseDate = releaseDate.flatMap { try? Date($0, strategy: .iso8601) }
        self.pLine = nonempty(pLine)
        self.cLine = nonempty(cLine)
        if self.label == nil, self.releaseDate == nil, self.pLine == nil, self.cLine == nil {
            return nil
        }
    }
}

struct SoundCloudComment: Decodable, Identifiable, Sendable {
    let urn: String
    let body: String
    let user: SoundCloudUser?
    let createdAt: Date?
    let timestampMilliseconds: Int?
    /// Set on comments listed by user, which name the track they were posted on.
    let track: SoundCloudTrack?

    var id: String { urn }

    enum CodingKeys: String, CodingKey {
        case urn, id, body, user, timestamp, track
        case createdAt = "created_at"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let urn = try container.decodeIfPresent(String.self, forKey: .urn) {
            self.urn = urn
        } else {
            urn = "soundcloud:comments:\(try container.decode(Int.self, forKey: .id))"
        }
        body = try container.decode(String.self, forKey: .body)
        user = try container.decodeIfPresent(RawUser.self, forKey: .user)?.normalized()
        track = (try? container.decodeIfPresent(RawTrack.self, forKey: .track))?.normalized()

        // The schema uses a string, but the API example uses a number.
        let timestamp: Double?
        if let number = try? container.decode(Double.self, forKey: .timestamp) {
            timestamp = number
        } else if let string = try? container.decode(String.self, forKey: .timestamp) {
            timestamp = Double(string)
        } else {
            timestamp = nil
        }
        if let timestamp, timestamp.isFinite, timestamp >= 0 {
            timestampMilliseconds = Int(exactly: timestamp.rounded(.towardZero))
        } else {
            timestampMilliseconds = nil
        }

        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt).flatMap(SoundCloudDate.parse)
    }
}

/// api-v2 timestamps are ISO 8601, with or without fractional seconds; older records
/// use `2007/09/11 15:40:24 +0000`.
enum SoundCloudDate {
    // Formatters are costly to create, and decoding parses a date per item.
    private static let iso = Date.ISO8601FormatStyle()
    private static let fractionalISO = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let legacy: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy/MM/dd HH:mm:ss Z"
        return formatter
    }()

    static func parse(_ value: String) -> Date? {
        (try? iso.parse(value)) ?? (try? fractionalISO.parse(value)) ?? legacy.date(from: value)
    }
}

struct SoundCloudCommentLikes: Equatable, Sendable {
    var count: Int
    var isLiked: Bool
}

/// The comment endpoint's `sort` values. The server sorts so later pages continue the order.
enum CommentSortOrder: String, CaseIterable, Sendable {
    case newest
    case oldest
    case trackTime = "track-timestamp"

    var title: String {
        switch self {
        case .newest: "Newest"
        case .oldest: "Oldest"
        case .trackTime: "Track Time"
        }
    }
}

/// Comments have no reply field. A reply takes its thread's track time, and the threaded
/// endpoint lists it right after the comment that starts the thread, as the website reads it.
struct SoundCloudCommentThreader {
    private var root: (urn: String, timestamp: Int)?

    /// Maps each reply's URN to its thread's first comment, continuing a thread from the
    /// previous page. Untimed comments never form threads.
    mutating func parentURNs(in page: [SoundCloudComment]) -> [String: String] {
        var parents: [String: String] = [:]
        for comment in page {
            if let root, let timestamp = comment.timestampMilliseconds, timestamp == root.timestamp {
                parents[comment.urn] = root.urn
            } else {
                root = comment.timestampMilliseconds.map { (comment.urn, $0) }
            }
        }
        return parents
    }
}

struct SoundCloudCommentPage: Decodable, Sendable {
    let comments: [SoundCloudComment]
    let nextURL: URL?

    enum CodingKeys: String, CodingKey {
        case comments = "collection"
        case nextURL = "next_href"
    }
}

/// Activity on the signed-in user's content and profile, as soundcloud.com/notifications lists it.
struct SoundCloudNotification: Identifiable, Sendable {
    enum Kind {
        case like
        case repost
        case comment
        case mention
        case follow
    }

    let id: String
    let kind: Kind
    let user: SoundCloudUser
    let createdAt: Date?
    /// The track or playlist acted on. Nil for follows, and for comments on removed tracks.
    let content: SoundCloudFeedContent?
    /// Set for comments and mentions.
    let comment: SoundCloudComment?
}

struct SoundCloudNotificationPage: Sendable {
    let notifications: [SoundCloudNotification]
    let nextURL: URL?
}

/// soundcloud.com/notifications's filters. Each is its own api-v2 collection, so
/// filtered pages are full pages. Comments include mentions.
enum NotificationFilter: String, CaseIterable, Sendable {
    case all
    case likes
    case reposts
    case comments
    case follows

    var path: String {
        self == .all ? "activities" : "activities/\(rawValue)"
    }
}

struct RawNotificationPage: Decodable {
    let collection: [RawNotification]
    let nextURL: URL?

    enum CodingKeys: String, CodingKey {
        case collection
        case nextURL = "next_href"
    }
}

/// An unknown type or a malformed entry decodes to nil rather than failing its page.
struct RawNotification: Decodable {
    let notification: SoundCloudNotification?

    enum CodingKeys: String, CodingKey {
        case type, uuid, user, track, playlist, comment
        case createdAt = "created_at"
    }

    init(from decoder: Decoder) throws {
        notification = Self.parse(try decoder.container(keyedBy: CodingKeys.self))
    }

    private static func parse(_ container: KeyedDecodingContainer<CodingKeys>) -> SoundCloudNotification? {
        guard let type = try? container.decode(String.self, forKey: .type),
              let user = (try? container.decodeIfPresent(RawUser.self, forKey: .user))?.normalized()
        else { return nil }

        let kind: SoundCloudNotification.Kind
        let content: SoundCloudFeedContent?
        var comment: SoundCloudComment?
        switch type {
        case "track-like", "favoriting", "track-repost":
            kind = type == "track-repost" ? .repost : .like
            // A like of a removed track has nothing to show.
            guard let track = (try? container.decodeIfPresent(RawTrack.self, forKey: .track))?.normalized()
            else { return nil }
            content = .track(track)
        case "playlist-like", "playlist-repost":
            kind = type == "playlist-repost" ? .repost : .like
            guard let playlist = (try? container.decodeIfPresent(RawPlaylist.self, forKey: .playlist))?.normalized()
            else { return nil }
            content = .playlist(playlist)
        case "comment", "mention":
            kind = type == "comment" ? .comment : .mention
            guard let decoded = try? container.decodeIfPresent(SoundCloudComment.self, forKey: .comment)
            else { return nil }
            comment = decoded
            content = decoded.track.map(SoundCloudFeedContent.track)
        case "affiliation":
            kind = .follow
            content = nil
        default:
            return nil
        }

        let timestamp = try? container.decodeIfPresent(String.self, forKey: .createdAt)
        let uuid = try? container.decodeIfPresent(String.self, forKey: .uuid)
        return SoundCloudNotification(
            id: uuid ?? [
                type, user.accountID, content?.urn ?? "", comment?.urn ?? "", timestamp ?? "",
            ].joined(separator: "|"),
            kind: kind,
            user: user,
            createdAt: timestamp.flatMap(SoundCloudDate.parse) ?? comment?.createdAt,
            content: content,
            comment: comment
        )
    }
}

struct SoundCloudWaveform: Decodable, Sendable, Equatable {
    let width: Int
    let height: Int
    let samples: [Int]
}

struct PlaybackSource: Sendable, Equatable {
    enum Kind: String, Sendable {
        case hls
        case mp3
    }

    enum Codec: String, Sendable {
        case aac
        case mp3
    }

    let url: URL
    let kind: Kind
    let codec: Codec
    let bitrateKilobitsPerSecond: Int
    let isPreview: Bool
}

extension SoundCloudUser {
    /// Stable per-account key; older records may lack a URN.
    var accountID: String { urn ?? permalinkURL.absoluteString }
}

struct TokenRecord: Codable, Sendable, Equatable {
    let accessToken: String
    var user: SoundCloudUser?
}

/// api-v2 reports errors as `message`, `error`, or `errors: [{error_message}]`.
struct APIErrorBody: Decodable {
    let message: String?

    private struct Item: Decodable {
        let error_message: String?
        let message: String?
    }

    private enum CodingKeys: String, CodingKey { case message, error, errors }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let items = (try? container.decode([Item].self, forKey: .errors)) ?? []
        message = (try? container.decode(String.self, forKey: .message))
            ?? (try? container.decode(String.self, forKey: .error))
            ?? items.lazy.compactMap { $0.error_message ?? $0.message }.first
    }
}

struct RawTrackPage: Decodable {
    let collection: [RawTrack]
    let nextURL: URL?

    init(from decoder: Decoder) throws {
        if var container = try? decoder.unkeyedContainer() {
            var tracks: [RawTrack] = []
            while !container.isAtEnd {
                tracks.append(try container.decode(RawTrack.self))
            }
            collection = tracks
            nextURL = nil
        } else {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            collection = try container.decode([WrappedItem<RawTrack>].self, forKey: .collection)
                .compactMap(\.item)
            nextURL = try container.decodeIfPresent(URL.self, forKey: .nextURL)
        }
    }

    enum CodingKeys: String, CodingKey {
        case collection
        case nextURL = "next_href"
    }
}

struct RawPlaylistPage: Decodable {
    let collection: [RawPlaylist]
    let nextURL: URL?

    init(from decoder: Decoder) throws {
        if var container = try? decoder.unkeyedContainer() {
            var playlists: [RawPlaylist] = []
            while !container.isAtEnd {
                playlists.append(try container.decode(RawPlaylist.self))
            }
            collection = playlists
            nextURL = nil
        } else {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            collection = try container.decode([WrappedItem<RawPlaylist>].self, forKey: .collection)
                .compactMap(\.item)
            nextURL = try container.decodeIfPresent(URL.self, forKey: .nextURL)
        }
    }

    enum CodingKeys: String, CodingKey {
        case collection
        case nextURL = "next_href"
    }
}

protocol WrappableItem: Decodable {
    static var wrapperKey: String { get }
}

/// api-v2 collections hold either bare items or wrappers such as likes and reposts.
/// Wrappers for other content types decode to nil.
struct WrappedItem<Item: WrappableItem>: Decodable {
    let item: Item?

    private struct Key: CodingKey {
        let stringValue: String
        init(_ string: String) { stringValue = string }
        init?(stringValue: String) { self.stringValue = stringValue }
        var intValue: Int? { nil }
        init?(intValue: Int) { nil }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        if container.contains(Key(Item.wrapperKey)) {
            item = try container.decodeIfPresent(Item.self, forKey: Key(Item.wrapperKey))
        } else if container.contains(Key("type"))
                    || (try? container.decode(String.self, forKey: Key("kind"))) == "like" {
            item = nil
        } else {
            item = try Item(from: decoder)
        }
    }
}

// The likes endpoint returns metadata without hydrated tracks.
struct SoundCloudStationLikePage: Decodable, Sendable {
    struct Station: Codable, Sendable, Identifiable {
        let urn: String
        var title: String? = nil
        var id: String { urn }
        var displayTitle: String { title ?? "Station" }
        var isStation: Bool {
            urn.hasPrefix("soundcloud:system-playlists:track-stations:")
                || urn.hasPrefix("soundcloud:system-playlists:artist-stations:")
        }
    }
    let collection: [Station]
    let nextURL: URL?

    enum CodingKeys: String, CodingKey {
        case collection
        case nextURL = "next_href"
    }

    init(collection: [Station], nextURL: URL?) {
        self.collection = collection
        self.nextURL = nextURL
    }

    init(from decoder: Decoder) throws {
        if let stations = try? decoder.singleValueContainer().decode([Station].self) {
            collection = stations
            nextURL = nil
        } else {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            collection = try container.decode([Station].self, forKey: .collection)
            nextURL = try container.decodeIfPresent(URL.self, forKey: .nextURL)
        }
    }
}

struct SoundCloudStation: Sendable {
    let title: String?
    let description: String?
    let permalinkURL: URL?
    let lastUpdated: String?
    let trackCount: Int?
    let tracks: [SoundCloudTrack]
    var artworkURL: URL? = nil
}

struct RawSystemPlaylist: Decodable {
    let title: String?
    let description: String?
    let permalinkURL: URL?
    let lastUpdated: String?
    let trackCount: Int?
    let tracks: [RawTrack]
    let artworkURL: String?
    let calculatedArtworkURL: String?

    enum CodingKeys: String, CodingKey {
        case title, description, tracks
        case permalinkURL = "permalink_url"
        case lastUpdated = "last_updated"
        case trackCount = "track_count"
        case artworkURL = "artwork_url"
        case calculatedArtworkURL = "calculated_artwork_url"
    }

    func normalized() -> SoundCloudStation {
        normalized(tracks: tracks.compactMap { $0.normalized() })
    }

    /// api-v2 stations list track stubs; callers pass the hydrated tracks.
    func normalized(tracks: [SoundCloudTrack]) -> SoundCloudStation {
        SoundCloudStation(
            title: title, description: description, permalinkURL: permalinkURL,
            lastUpdated: lastUpdated, trackCount: trackCount ?? self.tracks.count,
            tracks: tracks,
            // Without artwork of its own, SoundCloud derives one from the playlist's tracks.
            artworkURL: [artworkURL, calculatedArtworkURL].lazy
                .compactMap { $0.flatMap { $0.isEmpty ? nil : URL(string: $0) } }.first
        )
    }
}

/// A row of recommendations from soundcloud.com/discover, such as "Curated by SoundCloud".
struct SoundCloudSelection: Identifiable, Sendable {
    struct Item: Identifiable, Sendable {
        let playlist: SoundCloudPlaylist
        /// Generated playlists come with a title and a summary sized for a card.
        var shortTitle: String? = nil
        var summary: String? = nil

        var id: String { playlist.urn }
    }

    let urn: String
    let title: String
    let items: [Item]

    var id: String { urn }
}

struct RawSelectionPage: Decodable {
    let collection: [RawSelection]
}

struct RawSelection: Decodable {
    struct Items: Decodable {
        let collection: [RawSelectionItem]
    }

    let urn: String?
    let title: String?
    let items: Items?

    func normalized() -> SoundCloudSelection? {
        var known = Set<String>()
        // A row can list the same item twice.
        let items = (items?.collection ?? []).compactMap(\.item).filter { known.insert($0.id).inserted }
        guard let urn, let title, !items.isEmpty else { return nil }
        return SoundCloudSelection(urn: urn, title: title, items: items)
    }
}

// Selections mix playlists and generated playlists, told apart by `kind`.
struct RawSelectionItem: Decodable {
    let item: SoundCloudSelection.Item?

    private enum CodingKeys: String, CodingKey {
        case kind
    }

    init(from decoder: Decoder) throws {
        let kind = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(String.self, forKey: .kind)
        // Skip kinds and items the app cannot show rather than failing the page.
        item = switch kind {
        case "playlist": (try? RawPlaylist(from: decoder))?.normalized().map { .init(playlist: $0) }
        case "system-playlist": (try? RawSelectionSystemPlaylist(from: decoder))?.normalized()
        default: nil
        }
    }
}

/// A generated playlist as a selection lists it. Its tracks load with its page.
struct RawSelectionSystemPlaylist: Decodable {
    let urn: String?
    let title: String?
    let shortTitle: String?
    let shortDescription: String?
    let description: String?
    let permalinkURL: URL?
    let artworkURL: String?
    let calculatedArtworkURL: String?

    enum CodingKeys: String, CodingKey {
        case urn, title, description
        case shortTitle = "short_title"
        case shortDescription = "short_description"
        case permalinkURL = "permalink_url"
        case artworkURL = "artwork_url"
        case calculatedArtworkURL = "calculated_artwork_url"
    }

    func normalized() -> SoundCloudSelection.Item? {
        guard let urn, let title else { return nil }
        var playlist = SoundCloudPlaylist.systemPlaylist(urn: urn, title: title)
        // Without artwork of its own, SoundCloud derives one from the playlist's tracks.
        playlist.artworkURL = [artworkURL, calculatedArtworkURL].lazy
            .compactMap { $0.flatMap { $0.isEmpty ? nil : URL(string: $0) } }.first
        if let permalinkURL { playlist.permalinkURL = permalinkURL }
        playlist.description = description
        return .init(playlist: playlist, shortTitle: shortTitle, summary: shortDescription)
    }
}

struct RawPlaylist: WrappableItem {
    static let wrapperKey = "playlist"
    let urn: String?
    let id: Int?
    let title: String?
    let user: RawUser?
    private let rawArtworkURL: String?
    let permalinkURL: URL?
    let description: String?
    let trackCount: Int?
    let duration: Int?
    let sharing: String?
    let lastModified: String?
    let createdAt: String?
    let tagList: String?
    let isAlbum: Bool?

    enum CodingKeys: String, CodingKey {
        case urn, id, title, user, description, duration, sharing
        case rawArtworkURL = "artwork_url"
        case permalinkURL = "permalink_url"
        case trackCount = "track_count"
        case lastModified = "last_modified"
        case createdAt = "created_at"
        case tagList = "tag_list"
        case isAlbum = "is_album"
    }

    func normalized() -> SoundCloudPlaylist? {
        guard let urn = urn ?? id.map({ "soundcloud:playlists:\($0)" }),
              let title, let owner = user?.normalized(),
              let permalinkURL else { return nil }
        let artworkURL = rawArtworkURL.flatMap { $0.isEmpty ? nil : URL(string: $0) }
        return SoundCloudPlaylist(
            urn: urn,
            title: title,
            owner: owner,
            artworkURL: artworkURL,
            permalinkURL: permalinkURL,
            description: description,
            trackCount: trackCount,
            durationMilliseconds: duration,
            isPrivate: sharing == "private",
            lastModified: lastModified,
            createdAt: createdAt,
            tagList: tagList,
            isAlbum: isAlbum
        )
    }
}

struct RawTrack: WrappableItem {
    static let wrapperKey = "track"
    let urn: String?
    let id: Int?
    let title: String?
    private let rawArtworkURL: String?
    var artworkURL: URL? {
        guard let rawArtworkURL, !rawArtworkURL.isEmpty else { return nil }
        return URL(string: rawArtworkURL)
    }
    private let rawWaveformURL: String?
    var waveformURL: URL? {
        guard let rawWaveformURL, !rawWaveformURL.isEmpty else { return nil }
        return URL(string: rawWaveformURL)
    }
    let permalinkURL: URL?
    let duration: Int?
    let access: SoundCloudTrack.Access?
    let policy: String?
    let secretURI: URL?
    let secretTokenValue: String?
    let user: RawUser?
    let description: String?
    let genre: String?
    let tagList: String?
    let createdAt: String?
    let playbackCount: Int?
    private let favoritingsCountValue: Int?
    private let likesCount: Int?
    var favoritingsCount: Int? { favoritingsCountValue ?? likesCount }
    let repostsCount: Int?
    let commentCount: Int?
    let stationURN: String?
    let media: Media?
    let labelName: String?
    let releaseDate: String?
    let publisherMetadata: PublisherMetadata?

    struct PublisherMetadata: Decodable {
        let pLine: String?
        let cLine: String?

        enum CodingKeys: String, CodingKey {
            case pLine = "p_line_for_display"
            case cLine = "c_line_for_display"
        }
    }

    struct Media: Decodable {
        struct Transcoding: Decodable {
            struct Format: Decodable { let `protocol`: String? }
            let format: Format?
        }
        let transcodings: [Transcoding]?

        /// api-v2 lists transcodings on every track; label tracks may offer only encrypted ones.
        var isProtected: Bool {
            let protocols = (transcodings ?? []).map { $0.format?.protocol }
            return !protocols.isEmpty
                && !protocols.contains { StreamResponse.playableProtocols.contains($0 ?? "") }
        }
    }

    enum CodingKeys: String, CodingKey {
        case urn
        case id
        case policy
        case secretTokenValue = "secret_token"
        case likesCount = "likes_count"
        case title
        case rawArtworkURL = "artwork_url"
        case rawWaveformURL = "waveform_url"
        case permalinkURL = "permalink_url"
        case duration
        case access
        case secretURI = "secret_uri"
        case user
        case description
        case genre
        case tagList = "tag_list"
        case createdAt = "created_at"
        case playbackCount = "playback_count"
        case favoritingsCountValue = "favoritings_count"
        case repostsCount = "reposts_count"
        case commentCount = "comment_count"
        case stationURN = "station_urn"
        case media
        case labelName = "label_name"
        case releaseDate = "release_date"
        case publisherMetadata = "publisher_metadata"
    }

    func normalized() -> SoundCloudTrack? {
        guard let urn = urn ?? id.map({ "soundcloud:tracks:\($0)" }),
              let title,
              let permalinkURL,
              let policyAccess = access ?? policy.flatMap(SoundCloudTrack.Access.init(policy:)),
              policyAccess == .playable || policyAccess == .preview,
              let artist = user?.normalized() else {
            return nil
        }
        let access: SoundCloudTrack.Access = media?.isProtected == true ? .protected : policyAccess
        return SoundCloudTrack(
            urn: urn,
            title: title,
            artist: artist,
            artworkURL: artworkURL,
            waveformURL: waveformURL,
            permalinkURL: permalinkURL,
            durationMilliseconds: duration ?? 0,
            access: access,
            secretToken: Self.extractSecretToken(from: secretURI) ?? secretTokenValue,
            likesCount: favoritingsCount,
            repostsCount: repostsCount,
            commentCount: commentCount,
            genre: genre,
            createdAt: createdAt,
            stationURN: stationURN
        )
    }

    func normalizedDetails() -> SoundCloudTrackDetails? {
        guard let track = normalized() else { return nil }
        return SoundCloudTrackDetails(
            tags: SoundCloudTags.parse(tagList),
            track: track,
            description: description,
            genre: genre,
            createdAt: createdAt,
            playbackCount: playbackCount,
            favoritingsCount: favoritingsCount,
            commentCount: commentCount,
            release: SoundCloudReleaseInfo(
                label: labelName,
                releaseDate: releaseDate,
                pLine: publisherMetadata?.pLine,
                cLine: publisherMetadata?.cLine
            )
        )
    }

    private static func extractSecretToken(from url: URL?) -> String? {
        guard let url else { return nil }
        if let queryToken = URLComponents(
            url: url,
            resolvingAgainstBaseURL: false
        )?.queryItems?.first(where: { $0.name == "secret_token" })?.value {
            return queryToken
        }
        return url.pathComponents.reversed().first { component in
            component.hasPrefix("s-")
        }
    }
}

struct RawUser: Decodable {
    let fullName: String?
    let urn: String?
    let username: String?
    let avatarURL: URL?
    let permalinkURL: URL?
    let description: String?
    let city: String?
    let country: String?
    let followersCount: Int?
    let followingsCount: Int?
    let trackCount: Int?
    let repostsCount: Int?
    let playlistCount: Int?
    let publicFavoritesCount: Int?
    let likesCount: Int?
    let countryCode: String?
    let stationURN: String?
    let verified: Bool?

    enum CodingKeys: String, CodingKey {
        case urn, description, city, country, verified
        case likesCount = "likes_count"
        case countryCode = "country_code"
        case fullName = "full_name"
        case followersCount = "followers_count"
        case followingsCount = "followings_count"
        case trackCount = "track_count"
        case repostsCount = "reposts_count"
        case playlistCount = "playlist_count"
        case publicFavoritesCount = "public_favorites_count"
        case stationURN = "station_urn"
        case username
        case avatarURL = "avatar_url"
        case permalinkURL = "permalink_url"
    }

    func normalized() -> SoundCloudUser? {
        guard let username, let permalinkURL else { return nil }
        return SoundCloudUser(
            urn: urn,
            username: SoundCloudUser.visibleUsername(username, permalinkURL: permalinkURL),
            avatarURL: avatarURL,
            permalinkURL: permalinkURL,
            followersCount: followersCount,
            fullName: fullName,
            trackCount: trackCount,
            repostsCount: repostsCount,
            playlistCount: playlistCount,
            publicFavoritesCount: publicFavoritesCount ?? likesCount,
            stationURN: stationURN,
            isVerified: verified
        )
    }

    func normalizedArtistDetails() -> SoundCloudArtistDetails? {
        guard let user = normalized() else { return nil }
        return SoundCloudArtistDetails(
            user: user,
            description: description,
            city: city,
            country: country ?? countryCode.flatMap { Locale.current.localizedString(forRegionCode: $0) },
            followersCount: followersCount,
            followingsCount: followingsCount,
            trackCount: trackCount
        )
    }
}

struct StreamResponse: Decodable {
    /// Unencrypted protocols; the cbc-/ctr-encrypted-hls variants need FairPlay/Widevine.
    static let playableProtocols: Set<String> = ["hls", "progressive"]

    struct Transcoding: Decodable {
        struct Format: Decodable {
            let `protocol`: String
            let mimeType: String

            enum CodingKeys: String, CodingKey {
                case `protocol`
                case mimeType = "mime_type"
            }
        }

        let url: URL
        let preset: String?
        let snipped: Bool?
        let format: Format
    }

    struct Media: Decodable {
        let transcodings: [Transcoding]
    }

    let media: Media?
    let trackAuthorization: String?

    enum CodingKeys: String, CodingKey {
        case media
        case trackAuthorization = "track_authorization"
    }

    /// Unencrypted streams, best first: full before previews, AAC before MP3, then bitrate.
    var candidates: [(transcoding: Transcoding, source: PlaybackSource)] {
        (media?.transcodings ?? []).compactMap { transcoding in
            let kind: PlaybackSource.Kind
            switch transcoding.format.protocol {
            case "hls": kind = .hls
            case "progressive": kind = .mp3
            default: return nil
            }
            let mimeType = transcoding.format.mimeType.lowercased()
            let codec: PlaybackSource.Codec = mimeType.contains("mp4") || mimeType.contains("aac")
                || mimeType.contains("mpegurl") ? .aac : .mp3
            // Presets look like "aac_160k" or "mp3_1_0"; adaptive presets omit a bitrate.
            let bitrate = (transcoding.preset ?? "").split(separator: "_").lazy
                .compactMap { $0.hasSuffix("k") ? Int($0.dropLast()) : nil }.first
                ?? (codec == .aac ? 160 : 128)
            return (transcoding, PlaybackSource(
                url: transcoding.url, kind: kind, codec: codec,
                bitrateKilobitsPerSecond: bitrate, isPreview: transcoding.snipped == true
            ))
        }
        .sorted { lhs, rhs in
            let left = lhs.source, right = rhs.source
            if left.isPreview != right.isPreview { return !left.isPreview }
            if left.codec != right.codec { return left.codec == .aac }
            if left.bitrateKilobitsPerSecond != right.bitrateKilobitsPerSecond {
                return left.bitrateKilobitsPerSecond > right.bitrateKilobitsPerSecond
            }
            // Adaptive presets omit a bitrate; prefer a fixed preset at the same rate.
            let leftFixed = lhs.transcoding.preset?.contains("abr") != true
            let rightFixed = rhs.transcoding.preset?.contains("abr") != true
            return leftFixed && !rightFixed
        }
    }
}

// The public API does not expose profile headers. SoundCloud's profile page
// includes them in its user hydration data; treat this optional data as best effort.
enum SoundCloudProfileHeader {
    static func profileURL(_ url: URL) -> URL? {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              ["soundcloud.com", "www.soundcloud.com"].contains(url.host?.lowercased() ?? ""),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        components.scheme = "https"
        components.host = "soundcloud.com"
        components.port = nil
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        components.path = "/" + url.path.split(separator: "/").joined(separator: "/")
        return components.url
    }

    static func imageURL(in html: String, for user: SoundCloudUser) -> URL? {
        guard let marker = html.range(of: "window.__sc_hydration = "),
              let end = html.range(of: "</script>", range: marker.upperBound..<html.endIndex),
              let data = html[marker.upperBound..<end.lowerBound]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: ";"))
                .data(using: .utf8),
              let entries = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return nil }

        for entry in entries where entry["hydratable"] as? String == "user" {
            guard let profile = entry["data"] as? [String: Any],
                  matches(profile, user: user),
                  let visuals = profile["visuals"] as? [String: Any],
                  visuals["enabled"] as? Bool != false,
                  let images = visuals["visuals"] as? [[String: Any]] else { continue }
            for image in images {
                guard let value = image["visual_url"] as? String,
                      let url = URL(string: value),
                      url.scheme == "https",
                      let host = url.host?.lowercased(),
                      host.hasSuffix(".sndcdn.com") else { continue }
                return url
            }
        }
        return nil
    }

    private static func matches(_ profile: [String: Any], user: SoundCloudUser) -> Bool {
        if let urn = user.urn, let profileURN = profile["urn"] as? String {
            return urn == profileURN
        }
        guard let permalink = profile["permalink_url"] as? String,
              let url = URL(string: permalink),
              let canonicalURL = profileURL(url),
              let expectedURL = profileURL(user.permalinkURL) else { return false }
        return canonicalURL == expectedURL
    }

}

struct PlaylistArtwork: Sendable {
    enum Format: String, Sendable {
        case gif, jpeg, png

        var mimeType: String { "image/\(rawValue)" }
    }

    let data: Data
    let format: Format
}

private enum SoundCloudTags {
    static func parse(_ tagList: String?) -> [String] {
        var tags: [String] = []
        var tag = ""
        var isQuoted = false
        for character in tagList ?? "" {
            if character == "\"" {
                isQuoted.toggle()
            } else if character.isWhitespace && !isQuoted {
                if !tag.isEmpty { tags.append(tag) }
                tag = ""
            } else {
                tag.append(character)
            }
        }
        if !tag.isEmpty { tags.append(tag) }
        // Machine tags are metadata and are not shown on SoundCloud pages.
        return tags.filter {
            $0.range(of: #"^[^:\s]+:[^=\s]+="#, options: .regularExpression) == nil
                && !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}
