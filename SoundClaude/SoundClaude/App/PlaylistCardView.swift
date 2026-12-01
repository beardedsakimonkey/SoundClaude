import SwiftUI

struct PlaylistCardView: View {
    let playlist: SoundCloudPlaylist
    let model: AppModel
    let playlists: PlaylistsController
    let onSelectPlaylist: (SoundCloudPlaylist) -> Void
    let onSelectTrack: (SoundCloudTrack) -> Void
    let onSelectArtist: (SoundCloudUser) -> Void

    @Environment(\.rememberedScrollPosition) private var pageState
    /// Set on toggle. Until then the page's remembered value applies, so going
    /// back to a page shows the card as it was left.
    @State private var toggledExpansion: Bool?
    @State private var isHoveringTrackToggle = false
    @State private var selectedTrackURN: String?
    @State private var animatesIconChange = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isExpanded: Bool {
        toggledExpansion ?? pageState?.expandedPlaylistURNs.contains(playlist.urn) ?? false
    }
    private var cardState: PlaylistCardState { playlists.cardState(for: playlist.urn) }
    private var contents: PlaylistContents? { cardState.contents }
    private var displayedPlaylist: SoundCloudPlaylist { contents?.playlist ?? playlist }
    private var tracks: [SoundCloudTrack] { contents?.tracks ?? [] }
    private var isLoading: Bool { cardState.isLoading }
    private var errorMessage: String? { cardState.errorMessage }
    private var waveformTrack: SoundCloudTrack? {
        (model[isQueueSource: .playlist(playlist.urn)]
            ? tracks.first(where: { model.playback[isCurrentTrack: $0.urn] }) : nil)
            ?? tracks.first(where: { $0.urn == selectedTrackURN })
            ?? tracks.first
    }
    private var trackCount: Int { max(displayedPlaylist.trackCount ?? 0, tracks.count) }
    /// Rows to reserve before the first page arrives, so the card keeps its final height.
    private var displayedRowCount: Int {
        if contents?.hasLoadedPage == true || errorMessage != nil { return tracks.count }
        return max(displayedPlaylist.trackCount ?? 0, tracks.count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            trackList
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(.primary.opacity(0.06), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .task(id: playlist.urn) {
            await playlists.loadPreview(playlist)
            // A card restored expanded shows every track, which the preview may not hold.
            if isExpanded { await playlists.loadPlaylist(playlist) }
        }
        #if DEBUG
        .debugViewUpdates("PlaylistCardView")
        #endif
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 20) {
            PlaylistCardArtwork(
                playlistURN: playlist.urn,
                displayedPlaylist: displayedPlaylist,
                tracks: tracks,
                model: model
            ) {
                onSelectPlaylist(displayedPlaylist)
            }
            .protectedTrackArtwork(waveformTrack?.access == .protected)
            .accessibilityLabel("Open playlist: \(displayedPlaylist.title)")
            .trackContextMenu(
                track: waveformTrack,
                likes: model.likes,
                onAddToQueue: model.addToQueue
            )

            VStack(alignment: .leading, spacing: 6) {
                PlaylistCardTitleRow(
                    playlist: displayedPlaylist,
                    cardState: cardState,
                    model: model,
                    playlists: playlists,
                    onSelect: { onSelectPlaylist(displayedPlaylist) }
                )

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    ArtistLink(
                        artist: displayedPlaylist.owner,
                        artworkLoader: model.artworkLoader,
                        avatarSize: 18,
                        avatarSpacing: 5,
                        showsAvatarBorder: true,
                        onSelect: onSelectArtist
                    )
                    if displayedPlaylist.trackCount != nil || !tracks.isEmpty {
                        Text("·")
                            .foregroundStyle(.tertiary)
                            .layoutPriority(1)
                            .accessibilityHidden(true)
                        Text("\(trackCount.formatted()) \(trackCount == 1 ? "track" : "tracks")")
                            .foregroundStyle(.tertiary)
                            .layoutPriority(1)
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)

                Spacer(minLength: 0)

                PlaylistCardNowPlaying(
                    playlistURN: playlist.urn,
                    model: model,
                    onSelectTrack: onSelectTrack,
                    onSelectArtist: onSelectArtist
                )

                Spacer(minLength: 0)

                if waveformTrack != nil || displayedRowCount > 0 {
                    HStack(spacing: 10) {
                        if let track = waveformTrack {
                            playButton(for: track)
                                .opacity(track.access == .protected ? protectedTrackOpacity : 1)
                        } else {
                            Button {} label: {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 16, weight: .semibold))
                                    .frame(width: 36, height: 36)
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.circle)
                            .disabled(true)
                            .accessibilityHidden(true)
                        }
                        // One view from the loading state on, so the flat bars it shows
                        // before the first track and its waveform arrive can rise into them.
                        TrackWaveformView(
                            track: waveformTrack,
                            model: model,
                            layout: .compact,
                            animatesBarTransitions: false,
                            keepsBarsVisible: true,
                            onPlayTrack: play
                        )
                        .frame(maxWidth: .infinity)
                        .allowsHitTesting(waveformTrack != nil)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: PlaylistCardArtwork.size)
        }
    }

    private var hasMoreTracks: Bool { trackCount > 5 || contents?.nextPageURL != nil }
    /// Rows are reserved for tracks that haven't arrived yet.
    private var showsSkeleton: Bool { tracks.isEmpty && displayedRowCount > 0 }
    private var hasLoadedTracks: Bool { contents?.hasLoadedPage == true }
    private var moreTracksLabel: String {
        let remaining = trackCount - 5
        guard remaining > 0 else { return "View more tracks" }
        return "View \(remaining.formatted()) more \(remaining == 1 ? "track" : "tracks")"
    }

    @ViewBuilder
    private var trackList: some View {
        // Keep the row hierarchy stable so toggling preserves loaded artwork.
        ScrollView {
            LazyVStack(spacing: 0) {
                trackRows(limit: isExpanded ? tracks.count : 5)
            }
        }
        .overlay(alignment: .top) {
            if showsSkeleton {
                PlaylistCardSkeletonRows(
                    count: min(displayedRowCount, 5), isAnimating: isLoading, loader: model.artworkLoader
                )
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: showsSkeleton)
        .frame(height: CGFloat(min(displayedRowCount, isExpanded ? 8 : 5)) * TrackListRow.compactHeight)
        .scrollDisabled(!isExpanded)
        // While collapsed, fade the bottom to hint at the tracks behind the toggle.
        .scrollEdgeFade(fadesBottom: !isExpanded && hasMoreTracks)

        if isExpanded || hasMoreTracks {
            Button(isExpanded ? "View fewer tracks" : moreTracksLabel) {
                guard hasLoadedTracks else { return }
                let expands = !isExpanded
                toggledExpansion = expands
                if expands {
                    pageState?.expandedPlaylistURNs.insert(playlist.urn)
                    Task { await playlists.loadPlaylist(playlist) }
                } else {
                    pageState?.expandedPlaylistURNs.remove(playlist.urn)
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(isHoveringTrackToggle ? Color.primary : Color.secondary)
            .font(.callout)
            .onContentHover { isHoveringTrackToggle = $0 }
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            // Expanding before the first page arrives would reveal empty rows, so dim the
            // toggle until then and fade it up with the rows. Dimmed by hand rather than
            // with `.disabled`, whose styling change doesn't animate.
            .opacity(hasLoadedTracks ? 1 : 0.4)
            .allowsHitTesting(hasLoadedTracks)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: hasLoadedTracks)
        }

        if let errorMessage {
            Text(errorMessage)
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Try Again") {
                Task {
                    if isExpanded { await playlists.loadPlaylist(playlist) }
                    else { await playlists.loadPreview(playlist) }
                }
            }
            .disabled(isLoading)
        }
        if !isLoading, contents?.hasLoadedPage == true, tracks.isEmpty, errorMessage == nil {
            Text(displayedPlaylist.trackCount == 0 ? "Empty playlist" : "No playable tracks")
                .foregroundStyle(.secondary)
                .padding(.vertical, 8)
        }
    }

    private func trackRows(limit: Int) -> some View {
        TrackArtworkList(tracks: Array(tracks.prefix(limit)), loader: model.artworkLoader) { track in
            TrackListRow(
                track: track,
                playback: model.playback,
                analyzer: model.analyzer,
                artworkLoader: model.artworkLoader,
                likes: model.likes,
                isCompact: true,
                onAddToQueue: model.addToQueue,
                onSelectTrack: onSelectTrack,
                onSelectArtist: onSelectArtist,
                onPlayTrack: play
            )
        }
    }

    private func playButton(for track: SoundCloudTrack) -> some View {
        let isCurrentTrack = model.playback[isCurrentTrack: track.urn]
        let isPlaying = isCurrentTrack && model.playback.isPlaybackActive

        return Button {
            animatesIconChange = true
            if isCurrentTrack {
                model.playback.togglePlayPause()
            } else {
                let startingTrack = model.playback.isShuffleEnabled ? (tracks.randomElement() ?? track) : track
                Task { await play(startingTrack) }
            }
        } label: {
            AnimatedPlayPauseIcon(
                isPlaybackActive: isPlaying,
                size: 16,
                animatesChange: animatesIconChange && !reduceMotion
            )
                .frame(width: 36, height: 36)
        }
        .buttonStyle(.bordered)
        .onChange(of: isPlaying) { animatesIconChange = false }
        .buttonBorderShape(.circle)
        .circularHoverHighlight()
        .contentHelp(isPlaying ? "Pause" : "Play")
        .accessibilityLabel("\(isPlaying ? "Pause" : "Play") \(track.title)")
    }

    private func play(_ track: SoundCloudTrack) async {
        selectedTrackURN = track.urn
        // The preview already contains the selected track. Start its stream
        // without waiting for playlist details, remaining pages, or disk writes.
        guard let loaded = contents else { return }
        await model.play(track, queue: TrackQueue(
            source: .playlist(playlist.urn),
            tracks: loaded.tracks,
            nextPageURL: loaded.nextPageURL, sourceTitle: loaded.playlist.title
        ), loadRemainingTracks: true)
    }
}

/// Placeholder rows matching the compact `TrackListRow` layout, shown before the first page loads.
private struct PlaylistCardSkeletonRows: View {
    let count: Int
    let isAnimating: Bool
    let loader: ArtworkLoader

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // One opacity pulse on the container, so loading cards don't redraw each row.
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<count, id: \.self) { _ in
                // The same fallback a track without artwork shows.
                TrackArtworkView(
                    artworkURL: nil,
                    loader: loader,
                    size: 40,
                    shape: RoundedRectangle(cornerRadius: TrackListRow.artworkCornerRadius)
                )
                .padding(TrackListRow.compactPadding)
                .frame(height: TrackListRow.compactHeight)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Pulses in phase with the loading waveform above.
        .loadingPulse(isAnimating && !reduceMotion)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Fades the scroll view's top and bottom edges while more content lies beyond them.
private struct ScrollEdgeFade: ViewModifier {
    var length: CGFloat = 32
    /// Fades the bottom edge even when the content does not extend past it.
    var fadesBottom = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var edges = Edges()

    private struct Edges: Equatable {
        var top = false
        var bottom = false
    }

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content
                .onScrollGeometryChange(for: Edges.self) { geometry in
                    let offset = geometry.contentOffset.y + geometry.contentInsets.top
                    let maxOffset = geometry.contentSize.height - geometry.containerSize.height
                        + geometry.contentInsets.top + geometry.contentInsets.bottom
                    return Edges(top: offset > 1, bottom: offset < maxOffset - 1)
                } action: { _, newEdges in
                    edges = newEdges
                }
                .mask {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.black.opacity(edges.top ? 0 : 1), .black], startPoint: .top, endPoint: .bottom)
                            .frame(height: length)
                        Rectangle()
                        LinearGradient(colors: [.black, .black.opacity(edges.bottom || fadesBottom ? 0 : 1)], startPoint: .top, endPoint: .bottom)
                            .frame(height: length)
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: edges)
                }
        } else {
            content
                .mask {
                    VStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(colors: [.black, .black.opacity(fadesBottom ? 0 : 1)], startPoint: .top, endPoint: .bottom)
                            .frame(height: length)
                    }
                }
        }
    }
}

private extension View {
    func scrollEdgeFade(length: CGFloat = 32, fadesBottom: Bool = false) -> some View {
        modifier(ScrollEdgeFade(length: length, fadesBottom: fadesBottom))
    }
}

// Keep title hover state here so underlining doesn't update the whole card.
private struct PlaylistCardTitleRow: View {
    let playlist: SoundCloudPlaylist
    let cardState: PlaylistCardState
    let model: AppModel
    let playlists: PlaylistsController
    let onSelect: () -> Void

    @State private var isHoveringTitle = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: playlist.isAlbum == true ? "square.stack" : "music.note.list")
                .foregroundStyle(.secondary)
                .contentHelp(playlist.isAlbum == true ? "Album" : "Playlist")
                .accessibilityHidden(true)

            Button(action: onSelect) {
                Text(playlist.title)
                    .underline(isHoveringTitle)
                    .multilineTextAlignment(.leading)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .prefetch(.playlist(playlist)) { isHoveringTitle = $0 }
            .contentHelp(playlist.title)
            .accessibilityLabel("\(playlist.isAlbum == true ? "Album" : "Playlist"), \(playlist.title)")

            // Reserve the button's height so title rows match on cards that can't be liked.
            if playlist.isPrivate || playlist.isSystemPlaylist {
                likeButton.hidden()
            } else {
                likeButton
                    // The sidebar only loads likes while its section is expanded.
                    // Cards share one load; it's a no-op once loaded.
                    .task { await playlists.loadLikes() }
            }
        }
        .font(.title2.weight(.semibold))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var likeButton: some View {
        TrackCollectionLikeButton(
            isLiked: cardState.isLiked,
            isUpdating: cardState.isUpdatingLike,
            isLoading: cardState.isLoadingLike,
            subject: "playlist: \(playlist.title)",
            size: .card
        ) {
            Task {
                do {
                    try await playlists.toggleLike(playlist)
                } catch is CancellationError {
                } catch {
                    model.likeErrorMessage = error.localizedDescription
                }
            }
        }
    }
}

// Subscribes to the queue source and current track here so track changes
// don't update the whole card.
private struct PlaylistCardNowPlaying: View {
    let playlistURN: String
    let model: AppModel
    let onSelectTrack: (SoundCloudTrack) -> Void
    let onSelectArtist: (SoundCloudUser) -> Void

    @State private var isHoveringTitle = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var track: SoundCloudTrack? {
        guard model[isQueueSource: .playlist(playlistURN)] else { return nil }
        return model.playback.currentTrack
    }

    var body: some View {
        // The placeholder sizes the line, so the waveform below doesn't shift
        // when playback starts or stops.
        Text(" ")
            .hidden()
            .accessibilityHidden(true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                if let track {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        TrackPlaybackIndicator(
                            isPlaying: model.playback.isPlaybackActive,
                            isLoading: model.playback.isLoading,
                            speed: model.playback.playbackRate,
                            color: .secondary
                        )
                        .accessibilityHidden(true)
                        Button {
                            onSelectTrack(track)
                        } label: {
                            Text(track.title)
                                .underline(isHoveringTitle)
                                .truncationMode(.tail)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .prefetch(.track(track)) { isHoveringTitle = $0 }
                        .contentHelp("View track: \(track.title)")
                        .accessibilityLabel("Now playing: \(track.title)")
                        .layoutPriority(1)
                        Text("by")
                            .foregroundStyle(.tertiary)
                            .fixedSize()
                        ArtistLink(artist: track.artist, onSelect: onSelectArtist)
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    .id(track.urn)
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: track?.urn)
            .font(.body)
            .onChange(of: track?.urn) { _, _ in isHoveringTitle = false }
    }
}

// Queue source and current-track metadata affect artwork independently of the
// card's track list. Keep those broader subscriptions, and hover, in this small subtree.
private struct PlaylistCardArtwork: View {
    let playlistURN: String
    let displayedPlaylist: SoundCloudPlaylist
    let tracks: [SoundCloudTrack]
    let model: AppModel
    let onSelect: () -> Void

    @State private var isHovering = false

    private var artworkURL: URL? {
        if let track = model.playback.currentTrack,
           model[isQueueSource: .playlist(playlistURN)] {
            return track.displayArtworkURL
        }
        return displayedPlaylist.artworkURL ?? tracks.first(where: { $0.displayArtworkURL != nil })?.displayArtworkURL
    }

    var body: some View {
        Button(action: onSelect) {
            TrackArtworkView(
                artworkURL: artworkURL,
                loader: model.artworkLoader,
                size: Self.size,
                rendition: .square500,
                shape: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous),
                showsBorder: false,
                animatesChanges: true
            )
            .modifier(ArtworkHoverZoom(
                isHovering: isHovering, cornerRadius: Self.cornerRadius, size: Self.size
            ))
        }
        .buttonStyle(.plain)
        // The pointer crosses large artwork on its way elsewhere.
        .prefetch(.playlist(displayedPlaylist), .pressOnly) { isHovering = $0 }
    }

    static let size: CGFloat = 150
    private static let cornerRadius: CGFloat = 10
}
