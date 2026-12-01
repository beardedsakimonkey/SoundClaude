import SwiftUI

struct TrackQueueView: View {
    let model: AppModel
    let onSelectTrack: (SoundCloudTrack) -> Void
    let onSelectArtist: (SoundCloudUser) -> Void
    let onSelectSource: () -> Void

    @Environment(\.queueTitlebarHeight) private var titlebarHeight
    private let likes: LikesController
    @State private var revealCurrentTrackRequest = 0

    init(
        model: AppModel,
        onSelectTrack: @escaping (SoundCloudTrack) -> Void,
        onSelectArtist: @escaping (SoundCloudUser) -> Void,
        onSelectSource: @escaping () -> Void
    ) {
        self.model = model
        self.onSelectTrack = onSelectTrack
        self.onSelectArtist = onSelectArtist
        self.onSelectSource = onSelectSource
        self.likes = model.likes
    }

    private var allTracks: [SoundCloudTrack] {
        model.queue.source == .likes
            ? model.queue.resolvedTracks(likes: likes.tracks)
            : model.queue.playbackTracks
    }

    // Playback skips protected tracks, so the queue does not list them.
    private var tracks: [SoundCloudTrack] {
        let currentURN = model.playback.currentTrack?.urn
        return allTracks.filter { $0.access != .protected || $0.urn == currentURN }
    }

    /// Maps a move in the visible list to offsets in the full queue, which still holds protected tracks.
    private func moveTracks(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        let all = allTracks
        let visible = tracks
        let fullIndex = Dictionary(all.enumerated().map { ($1.urn, $0) }, uniquingKeysWith: { first, _ in first })
        let fullOffsets = IndexSet(offsets.compactMap { visible.indices.contains($0) ? fullIndex[visible[$0].urn] : nil })
        let fullDestination = visible.indices.contains(destination)
            ? fullIndex[visible[destination].urn] ?? all.count
            : all.count
        model.moveQueueTracks(fromOffsets: fullOffsets, toOffset: fullDestination)
    }

    private var sourceLabel: QueueSourceLabel? {
        QueueSourceLabel(
            queue: model.queue,
            playlistTitle: model.queuePlaylist?.title,
            playlistIsAlbum: model.queuePlaylist?.isAlbum == true
        )
    }

    var body: some View {
        let tracks = self.tracks
        let currentURN = model.playback.currentTrack?.urn
        VStack(alignment: .leading, spacing: 0) {
            // The heading occupies the title bar. All queue controls sit below its drag area.
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Queue")
                Text("(\(tracks.count))")
                    .foregroundStyle(.secondary)
                    .fontWeight(.regular)
            }
            .font(.title2.weight(.semibold))
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: max(44, titlebarHeight))

            if !tracks.isEmpty {
                let canClear = tracks.contains { $0.urn != currentURN }
                let sourceLabel = self.sourceLabel
                if sourceLabel != nil || canClear {
                    HStack(spacing: 6) {
                        if let sourceLabel {
                            Text("Playing from:")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            QueueSourceButton(label: sourceLabel, action: onSelectSource)
                                .id(sourceLabel.title)
                        }
                        Spacer(minLength: 0)
                        if sourceLabel != nil, let currentURN,
                           tracks.contains(where: { $0.urn == currentURN }) {
                            QueueRevealCurrentTrackButton { revealCurrentTrackRequest += 1 }
                        }
                        if canClear { QueueClearButton(action: model.clearQueue) }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                }
            }

            Group {
                if tracks.isEmpty {
                    EmptyStateView("The queue is empty")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.bottom, 4)
                } else {
                    TrackQueueList(
                        tracks: tracks,
                        currentTrackURN: currentURN,
                        revealCurrentTrackRequest: revealCurrentTrackRequest,
                        onMove: moveTracks
                    ) { track in
                        QueueTrackRow(
                            track: track,
                            model: model,
                            onSelectTrack: onSelectTrack,
                            onSelectArtist: onSelectArtist
                        )
                    }
                    // A margin rather than padding, so the list reaches the window's bottom
                    // and its rows scroll under the footer's glass.
                    .contentMargins(.bottom, 4, for: .scrollContent)
                }
            }
            .padding(.horizontal, 16)
        }
        #if DEBUG
        .debugViewUpdates("TrackQueueView")
        #endif
    }
}

// Keep row actions independent of the queue array and drag layout state.
// Removing or moving another track must not change this row's inputs.
private struct QueueTrackRow: View {
    @Environment(\.colorSchemeContrast) private var contrast

    let track: SoundCloudTrack
    let model: AppModel
    let onSelectTrack: (SoundCloudTrack) -> Void
    let onSelectArtist: (SoundCloudUser) -> Void

    var body: some View {
        TrackListRow(
            track: track,
            playback: model.playback,
            analyzer: model.analyzer,
            artworkLoader: model.artworkLoader,
            likes: model.likes,
            titleColor: contrast == .increased ? .primary : .primary.opacity(0.82),
            showsDuration: false,
            showsLikeCount: false,
            isPlaylistDraggable: false,
            onRemoveFromQueue: model.removeFromQueue,
            onSelectTrack: onSelectTrack,
            onSelectArtist: onSelectArtist,
            onPlayTrack: { await model.play($0) }
        )
    }
}

struct QueueSourceLabel {
    let title: String
    let systemImage: String
    // Queues saved before source tracks and artists were recorded cannot open their source.
    let isNavigable: Bool

    init?(queue: TrackQueue, playlistTitle: String?, playlistIsAlbum: Bool = false) {
        switch queue.source {
        case .single:
            return nil
        case .feed:
            self.init(destination: .feed)
        case .likes:
            self.init(destination: .liked)
        case .history:
            self.init(destination: .history)
        case let .search(query):
            self.init(title: "“\(query)”", systemImage: "magnifyingglass")
        case let .genre(genre):
            self.init(title: genre, systemImage: "guitars")
        case let .tag(tag):
            self.init(title: "#\(tag)", systemImage: "number")
        case .playlist:
            self.init(
                title: playlistTitle ?? (playlistIsAlbum ? "Album" : "Playlist"),
                systemImage: playlistIsAlbum ? "square.stack" : "music.note.list"
            )
        case .station:
            self.init(title: queue.sourceTitle ?? "Station", systemImage: "dot.radiowaves.left.and.right")
        case .related:
            let title = queue.sourceTrack.map { "Related to \($0.title)" } ?? "Related tracks"
            self.init(title: title, systemImage: "sparkles", isNavigable: queue.sourceTrack != nil)
        case .artist:
            self.init(artist: queue.sourceArtist, tab: nil)
        case .artistReposts:
            self.init(artist: queue.sourceArtist, tab: "Reposts")
        case .artistLikes:
            self.init(artist: queue.sourceArtist, tab: "Likes")
        }
    }

    private init(title: String, systemImage: String, isNavigable: Bool = true) {
        self.title = title
        self.systemImage = systemImage
        self.isNavigable = isNavigable
    }

    private init(destination: SidebarDestination) {
        self.init(title: destination.title, systemImage: destination.systemImage)
    }

    private init(artist: SoundCloudUser?, tab: String?) {
        let name = artist?.username ?? "Artist"
        self.init(
            title: tab.map { "\(name) · \($0)" } ?? name,
            systemImage: "person",
            isNavigable: artist != nil
        )
    }
}

private struct QueueSourceButton: View {
    let label: QueueSourceLabel
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: label.systemImage)
                Text(label.title)
                    .underline(isHovered && label.isNavigable)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .font(.subheadline)
            .foregroundStyle(.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!label.isNavigable)
        .onContentHover { isHovered = $0 }
        .onDisappear { isHovered = false }
        .contentHelp("Playing from \(label.title)")
        .accessibilityLabel("Playing from \(label.title)")
    }
}

private struct QueueRevealCurrentTrackButton: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "scope")
                .font(.system(size: 13))
                .foregroundStyle(isHovered ? .primary : .secondary)
                // Wider than tall so the button does not heighten the source line.
                .frame(width: 28, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onContentHover { isHovered = $0 }
        .onDisappear { isHovered = false }
        .contentHelp("Scroll to current track")
        .accessibilityLabel("Scroll to current track")
    }
}

private struct QueueClearButton: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text("Clear")
                .font(.system(size: 12))
                .foregroundStyle(isHovered ? .primary : .secondary)
                .padding(.horizontal, 8)
                .frame(height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onContentHover { isHovered = $0 }
        .onDisappear { isHovered = false }
        .contentHelp("Clear track queue")
        .accessibilityLabel("Clear track queue")
    }
}
