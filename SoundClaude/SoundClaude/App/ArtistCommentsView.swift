import SwiftUI

struct ArtistCommentsView: View {
    let artist: SoundCloudUser
    let model: AppModel
    let onSelectTrack: (SoundCloudTrack) -> Void
    let onSelectArtist: (SoundCloudUser) -> Void

    @State private var header: CachedArtistHeader?
    @State private var isHeaderImageMissing: Bool
    @State private var comments: [SoundCloudComment]
    @State private var nextPageURL: URL?
    @State private var loadedPageURLs: Set<URL> = []
    @State private var hasLoaded: Bool
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var hasRevealedRows = false

    init(
        artist: SoundCloudUser,
        model: AppModel,
        onSelectTrack: @escaping (SoundCloudTrack) -> Void,
        onSelectArtist: @escaping (SoundCloudUser) -> Void
    ) {
        self.artist = artist
        self.model = model
        self.onSelectTrack = onSelectTrack
        self.onSelectArtist = onSelectArtist
        _header = State(initialValue: model.cachedArtistHeader(for: artist))
        _isHeaderImageMissing = State(initialValue: model.isArtistHeaderKnownMissing(artist))
        // The artist page's preview already requested the first page.
        let firstPage = model.cachedFirstArtistCommentPage(for: artist)
        _comments = State(initialValue: firstPage?.comments ?? [])
        _nextPageURL = State(initialValue: firstPage?.nextURL)
        _hasLoaded = State(initialValue: firstPage != nil)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 6) {
                    Text("Comments by")
                    ArtistLink(
                        artist: artist,
                        artworkLoader: model.artworkLoader,
                        showsAvatarBorder: true,
                        showsVerifiedBadge: true,
                        helpTitle: "View profile",
                        onSelect: onSelectArtist
                    )
                }
                .font(.title2)
                .lineLimit(1)
                .modifier(FadeInOnAppear())

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 320), spacing: 24, alignment: .topLeading)],
                    alignment: .leading,
                    spacing: 20
                ) {
                    ForEach(comments) { comment in
                        if let track = comment.track {
                            ArtistCommentRow(
                                comment: comment,
                                track: track,
                                playbackModel: model,
                                onSelectTrack: onSelectTrack,
                                onSelectArtist: onSelectArtist
                            )
                            .modifier(FadeInUntilRevealed(hasRevealed: $hasRevealedRows))
                        }
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                LazyVStack {
                    if let errorMessage {
                        VStack(spacing: 8) {
                            Text(errorMessage).foregroundStyle(.secondary)
                            Button("Try Again") { Task { await loadPage() } }
                                .disabled(isLoading)
                        }
                        .frame(maxWidth: .infinity)
                    } else if !hasLoaded || nextPageURL != nil {
                        LoadingSpinner()
                            .accessibilityLabel("Loading comments")
                            .frame(maxWidth: .infinity)
                            .task { await loadPage() }
                            // A new spinner per page, so an empty page moves on to the next.
                            .id(nextPageURL)
                    } else if comments.isEmpty {
                        EmptyStateView("No comments")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
            .scrollKeyNavigation()
            .remembersScrollPosition()
        }
        .background(alignment: .top) {
            ArtistArtworkBackdropView(
                artworkURL: header?.artworkURL ?? (isHeaderImageMissing ? artist.avatarURL : nil),
                loader: model.artworkLoader,
                cachedImage: header?.image
            )
            .ignoresSafeArea(edges: .top)
        }
        .navigationTitle("Comments by \(artist.username)")
        .toolbar {
            if #available(macOS 26.0, *) {
                ToolbarSpacer(.flexible, placement: .primaryAction)
            } else {
                ToolbarItem(placement: .primaryAction) { Spacer() }
            }
            ToolbarItem(placement: .primaryAction) {
                OpenInSoundCloudButton(url: artist.permalinkURL.appending(path: "comments"))
                    .contentHelp("Open this artist’s comments in your web browser")
            }
        }
        .task(id: artist.permalinkURL) {
            guard header == nil, !isHeaderImageMissing else { return }
            do {
                let loaded = try await model.artistHeader(for: artist)
                try Task.checkCancellation()
                header = loaded
                isHeaderImageMissing = loaded == nil
            } catch {
                // A failed lookup does not confirm that the header is absent.
            }
        }
    }

    private func loadPage() async {
        guard !isLoading, !hasLoaded || nextPageURL != nil else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let pageURL = nextPageURL
            let page = try await model.artistComments(for: artist, pageURL: pageURL)
            try Task.checkCancellation()
            if let nextURL = page.nextURL,
               nextURL == pageURL || loadedPageURLs.contains(nextURL) {
                throw SoundCloudError.invalidData
            }
            var knownURNs = Set(comments.map(\.urn))
            comments.append(contentsOf: page.comments.filter { knownURNs.insert($0.urn).inserted })
            if let pageURL { loadedPageURLs.insert(pageURL) }
            nextPageURL = page.nextURL
            hasLoaded = true
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }
}

/// A comment an artist posted, and the track it was posted on.
struct ArtistCommentRow: View {
    let comment: SoundCloudComment
    let track: SoundCloudTrack
    /// The profile preview omits the artwork and playback controls.
    var playbackModel: AppModel? = nil
    var bodyLineLimit: Int? = nil
    let onSelectTrack: (SoundCloudTrack) -> Void
    let onSelectArtist: (SoundCloudUser) -> Void

    @State private var isHoveringTitle = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let playbackModel {
                CommentTrackArtwork(track: track, model: playbackModel)
            }

            VStack(alignment: .leading, spacing: 6) {
                Button {
                    onSelectTrack(track)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("on")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                        if track.access == .protected {
                            ProtectedTrackIcon(font: .callout.weight(.medium))
                                .foregroundStyle(.secondary)
                                .opacity(trackOpacity)
                        }
                        Text(track.title)
                            .underline(isHoveringTitle)
                            .opacity(trackOpacity)
                    }
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .prefetch(.track(track)) { isHoveringTitle = $0 }
                .contentHelp(track.title)

                commentBody
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)

                RelativeTimestampView(
                    date: comment.createdAt,
                    accessibilityPrefix: "Posted",
                    showsSeparator: false
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize()
            }
        }
    }

    @ViewBuilder
    private var commentBody: some View {
        let text = ArtistMentionText(comment.body, isQuoted: true, onSelectArtist: onSelectArtist)
        if let bodyLineLimit {
            text.lineLimit(bodyLineLimit)
                .textSelection(.disabled)
        } else {
            text.textSelection(.enabled)
        }
    }

    private var trackOpacity: Double {
        track.access == .protected ? protectedTrackOpacity : 1
    }
}

private struct CommentTrackArtwork: View {
    let track: SoundCloudTrack
    let model: AppModel

    @State private var isHovering = false
    @State private var isStartingPlayback = false

    var body: some View {
        let isCurrent = model.playback[isCurrentTrack: track.urn]
        let isPlaybackActive = isCurrent ? model.playback.isPlaybackActive : isStartingPlayback
        TrackArtworkPlayButton(
            track: track,
            artwork: TrackArtworkView(
                artworkURL: track.displayArtworkURL,
                loader: model.artworkLoader,
                size: 50
            ),
            isPlaybackActive: isPlaybackActive,
            showsOverlay: isHovering || isPlaybackActive
        ) {
            if model.playback[isCurrentTrack: track.urn] {
                model.playback.togglePlayPause()
            } else if !isStartingPlayback {
                isStartingPlayback = true
                Task {
                    defer { isStartingPlayback = false }
                    await model.play(track)
                }
            }
        }
        .onContentHover { isHovering = $0 }
        .onChange(of: isCurrent) { isStartingPlayback = false }
        .protectedTrackArtwork(track.access == .protected)
    }
}
