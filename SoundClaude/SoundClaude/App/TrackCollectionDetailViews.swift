import SwiftUI

enum DetailBackdropSource: Equatable {
    case track(artworkURL: URL?)
    // Resolved in the backdrop's body so playback changes do not invalidate the page.
    case collection(
        TrackQueue.Source, seedTrack: SoundCloudTrack?, firstTrack: SoundCloudTrack?, artworkURL: URL?
    )
}

struct DetailBackdropPreferenceKey: PreferenceKey {
    static let defaultValue: DetailBackdropSource? = nil

    static func reduce(value: inout DetailBackdropSource?, nextValue: () -> DetailBackdropSource?) {
        value = nextValue() ?? value
    }
}

// Keep the backdrop outside the route identity so its image survives navigation
// between detail pages and crossfades to the next page's artwork.
struct DetailBackdrop: View {
    let source: DetailBackdropSource
    let model: AppModel

    private var artworkURL: URL? {
        switch source {
        case let .track(artworkURL):
            artworkURL
        case let .collection(source, seedTrack, firstTrack, artworkURL):
            TrackCollection.displayedArtworkURL(
                source: source, seedTrack: seedTrack, firstTrack: firstTrack, artworkURL: artworkURL, in: model
            )
        }
    }

    var body: some View {
        let backdrop = TrackArtworkBackdropView(
            artworkURL: artworkURL,
            loader: model.artworkLoader,
            fadesToBottom: false,
            animatesChanges: true
        )
        .frame(height: 600)
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: 0.25),
                    .init(color: .black.opacity(0.5), location: 0.65),
                    .init(color: .clear, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }

        if #available(macOS 26.0, *) {
            backdrop.backgroundExtensionEffect()
        } else {
            backdrop
        }
    }
}

// Owns the track layout preference so toggling it re-renders only this section.
struct TrackCollectionSection<Content: View>: View {
    var title: LocalizedStringKey = "Tracks"
    let count: Int
    let errorMessage: String?
    @ViewBuilder let content: (TrackLayout) -> Content

    @AppStorage("playlistTrackLayout") private var trackLayout = TrackLayout.list

    var body: some View {
        VStack(alignment: .leading, spacing: trackLayout == .list ? 8 : 12) {
            HStack {
                CountedSectionHeader(title: title, count: count)
                Spacer()
                TrackLayoutPicker(trackLayout: $trackLayout)
            }
            .modifier(FadeInOnAppear())
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Color.accentColor)
            }
            content(trackLayout)
        }
    }
}

struct TrackCollectionTracks: View {
    let tracks: [SoundCloudTrack]
    let trackLayout: TrackLayout
    let model: AppModel
    let onSelectTrack: (SoundCloudTrack) -> Void
    let onSelectArtist: (SoundCloudUser) -> Void
    let onPlayTrack: (SoundCloudTrack) async -> Void
    var fadesInTracks = false
    var onRemoveFromPlaylist: ((SoundCloudTrack) -> Void)? = nil
    var isUpdatingPlaylist = false
    var removingTrackURN: String? = nil

    var body: some View {
        if trackLayout == .grid {
            TrackArtworkGrid(tracks: tracks, loader: model.artworkLoader, fadesIn: fadesInTracks) { track in
                TrackGridTile(
                    track: track,
                    playback: model.playback,
                    analyzer: model.analyzer,
                    artworkLoader: model.artworkLoader,
                    likes: model.likes,
                    onAddToQueue: model.addToQueue,
                    onRemoveFromPlaylist: onRemoveFromPlaylist,
                    isUpdatingPlaylist: isUpdatingPlaylist,
                    onSelectTrack: onSelectTrack,
                    onSelectArtist: onSelectArtist,
                    onPlayTrack: onPlayTrack
                )
                .opacity(removingTrackURN == track.urn ? 0.4 : 1)
                .animation(
                    .easeInOut(duration: 0.2),
                    value: removingTrackURN == track.urn
                )
            }
            .padding(.bottom, 16)
        } else {
            TrackArtworkList(tracks: tracks, loader: model.artworkLoader, fadesIn: fadesInTracks) { track in
                TrackListRow(
                    track: track,
                    playback: model.playback,
                    analyzer: model.analyzer,
                    artworkLoader: model.artworkLoader,
                    likes: model.likes,
                    onAddToQueue: model.addToQueue,
                    onRemoveFromPlaylist: onRemoveFromPlaylist,
                    isUpdatingPlaylist: isUpdatingPlaylist,
                    onSelectTrack: onSelectTrack,
                    onSelectArtist: onSelectArtist,
                    onPlayTrack: onPlayTrack
                )
                .opacity(removingTrackURN == track.urn ? 0.4 : 1)
                .animation(
                    .easeInOut(duration: 0.2),
                    value: removingTrackURN == track.urn
                )
            }
        }
    }
}

struct TrackCollection: Equatable {
    enum Kind { case playlist, station }

    let kind: Kind
    let urn: String
    let title: String
    let tracks: [SoundCloudTrack]
    var nextPageURL: URL? = nil
    var seedTrack: SoundCloudTrack? = nil
    // The collection's own cover, shown until one of its tracks is playing.
    var artworkURL: URL? = nil

    var source: TrackQueue.Source { kind == .playlist ? .playlist(urn) : .station(urn) }
    var subject: String { kind == .playlist ? "playlist" : "station" }

    // These read playback state; call them from a body that should observe it.
    @MainActor func currentTrack(in model: AppModel) -> SoundCloudTrack? {
        guard model.queue.source == source else { return nil }
        return model.playback.currentTrack
    }

    @MainActor func displayedTrack(in model: AppModel) -> SoundCloudTrack? {
        Self.displayedTrack(source: source, seedTrack: seedTrack, firstTrack: tracks.first, in: model)
    }

    @MainActor static func displayedTrack(
        source: TrackQueue.Source,
        seedTrack: SoundCloudTrack?,
        firstTrack: SoundCloudTrack?,
        in model: AppModel
    ) -> SoundCloudTrack? {
        if model.queue.source == source, let currentTrack = model.playback.currentTrack {
            return currentTrack
        }
        if let seedTrack, let currentTrack = model.playback.currentTrack,
           currentTrack.urn == seedTrack.urn {
            return currentTrack
        }
        return firstTrack ?? seedTrack
    }

    @MainActor func showsCollectionArtwork(in model: AppModel) -> Bool {
        Self.showsCollectionArtwork(source: source, artworkURL: artworkURL, in: model)
    }

    @MainActor static func showsCollectionArtwork(
        source: TrackQueue.Source, artworkURL: URL?, in model: AppModel
    ) -> Bool {
        artworkURL != nil && (model.queue.source != source || model.playback.currentTrack == nil)
    }

    @MainActor static func displayedArtworkURL(
        source: TrackQueue.Source,
        seedTrack: SoundCloudTrack?,
        firstTrack: SoundCloudTrack?,
        artworkURL: URL?,
        in model: AppModel
    ) -> URL? {
        if showsCollectionArtwork(source: source, artworkURL: artworkURL, in: model) { return artworkURL }
        return displayedTrack(source: source, seedTrack: seedTrack, firstTrack: firstTrack, in: model)?
            .displayArtworkURL
    }

    var backdropSource: DetailBackdropSource {
        .collection(source, seedTrack: seedTrack, firstTrack: tracks.first, artworkURL: artworkURL)
    }

    func queue(leadingTrack: SoundCloudTrack? = nil) -> TrackQueue {
        // The queue drops the leading track if the collection already contains it.
        TrackQueue(
            source: source, tracks: (leadingTrack.map { [$0] } ?? []) + tracks,
            nextPageURL: nextPageURL, sourceTitle: title
        )
    }
}

// Keep hover and sheet state local so artwork interactions do not rebuild the header.
private struct TrackCollectionArtwork: View {
    private let artworkSize: CGFloat = 250
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let track: SoundCloudTrack?
    // Overrides the track's artwork with the collection's cover.
    let collectionArtworkURL: URL?
    let title: String
    let model: AppModel
    let onRemoveFromPlaylist: ((SoundCloudTrack) -> Void)?
    let isUpdatingPlaylist: Bool

    @State private var isShowingArtwork = false

    private var artworkURL: URL? { collectionArtworkURL ?? track?.displayArtworkURL }
    // Switching from the collection's cover to its playing track animates like a track change.
    private var artworkID: String? {
        collectionArtworkURL != nil ? DetailArtworkTrackAnimation.collectionID : track?.urn
    }

    var body: some View {
        artwork
            .sheet(isPresented: $isShowingArtwork) {
                FullSizeArtworkView(
                    title: title,
                    artworkURL: artworkURL,
                    loader: model.artworkLoader
                )
            }
    }

    private var artwork: some View {
        ZStack {
            DetailArtworkView(
                artworkURL: artworkURL,
                title: title,
                loader: model.artworkLoader,
                size: artworkSize,
                cornerRadius: 12,
                track: track,
                likes: model.likes,
                onAddToQueue: model.addToQueue,
                onRemoveFromPlaylist: onRemoveFromPlaylist,
                isUpdatingPlaylist: isUpdatingPlaylist,
                onShowArtwork: { isShowingArtwork = true }
            )
            .id(artworkID)
            .transition(DetailArtworkTransition(playback: model.playback, reduceMotion: reduceMotion))
        }
        .modifier(DetailArtworkTrackAnimation(trackURN: artworkID, artworkURL: artworkURL))
        .modifier(DetailArtworkRotation(
            artworkSize: artworkSize,
            isShowingArtwork: isShowingArtwork,
            flattensOnHover: true
        ))
        // Flatten first so the shadow and glass layers don't show through the faded artwork.
        .compositingGroup()
        .protectedTrackArtwork(collectionArtworkURL == nil && track?.access == .protected)
        .modifier(DetailArtworkFootprint(size: artworkSize))
    }
}

// Starting playback re-renders this header only; the page body and track list do
// not read playback state.
struct TrackCollectionHeader<TitleRow: View, ControlsFooter: View>: View {
    let collection: TrackCollection
    let model: AppModel
    let likes: LikesController
    // Controls also show while the collection is playing.
    var showsControls = true
    var isLoadingPlayback = false
    var onRemoveFromPlaylist: ((SoundCloudTrack) -> Void)? = nil
    var isUpdatingPlaylist = false
    let onSelectTrack: (SoundCloudTrack) -> Void
    let onSelectArtist: (SoundCloudUser) -> Void
    @ViewBuilder let titleRow: () -> TitleRow
    @ViewBuilder let controlsFooter: () -> ControlsFooter

    var body: some View {
        let currentTrack = collection.currentTrack(in: model)
        let displayedTrack = collection.displayedTrack(in: model)
        let collectionArtworkURL = collection.showsCollectionArtwork(in: model) ? collection.artworkURL : nil
        let artworkTitle = collectionArtworkURL == nil ? displayedTrack?.title ?? collection.title : collection.title

        HStack(alignment: .top, spacing: 24) {
            TrackCollectionArtwork(
                track: displayedTrack,
                collectionArtworkURL: collectionArtworkURL,
                title: artworkTitle,
                model: model,
                onRemoveFromPlaylist: onRemoveFromPlaylist,
                isUpdatingPlaylist: isUpdatingPlaylist
            )

            VStack(alignment: .leading, spacing: 0) {
                titleRow()
                    .modifier(FadeInOnAppear())
                Group {
                    if let displayedTrack {
                        DetailTrackHeadingSlot(
                            track: displayedTrack,
                            isCollection: true,
                            collectionURN: collection.urn,
                            artworkLoader: model.artworkLoader,
                            onSelectTrack: onSelectTrack,
                            onSelectArtist: onSelectArtist
                        )
                    } else {
                        DetailTrackHeading.placeholder
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
                if showsControls || currentTrack != nil {
                    VStack(alignment: .leading, spacing: 16) {
                        ViewThatFits(in: .horizontal) {
                            playbackControls(currentTrack: currentTrack, displayedTrack: displayedTrack, iconOnly: false)
                                .labelStyle(.titleAndIcon)
                                .fixedSize(horizontal: true, vertical: false)
                            playbackControls(currentTrack: currentTrack, displayedTrack: displayedTrack, iconOnly: true)
                                .labelStyle(.iconOnly)
                                .fixedSize(horizontal: true, vertical: false)
                            playbackControls(currentTrack: currentTrack, displayedTrack: displayedTrack, iconOnly: true, showsShuffle: false)
                                .labelStyle(.iconOnly)
                        }
                        // Overflowing controls must not widen the column.
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        controlsFooter()
                    }
                    .padding(.top, 18)
                    .modifier(FadeInOnAppear())
                }
            }
            .modifier(DetailWaveformHeader(
                track: displayedTrack,
                isCollection: true,
                onPlayTrack: playTrack
            ))
        }
    }

    // Playback steps past copy-protected tracks, so a collection of only those cannot start.
    private var hasPlayableTrack: Bool {
        collection.tracks.contains { $0.access != .protected }
    }

    private func playbackControls(
        currentTrack: SoundCloudTrack?,
        displayedTrack: SoundCloudTrack?,
        iconOnly: Bool,
        showsShuffle: Bool = true
    ) -> some View {
        HStack(spacing: 12) {
            CollectionPlayButtonSlot(
                playback: model.playback,
                trackURN: displayedTrack?.urn,
                isStarting: isLoadingPlayback || currentTrack == nil,
                isEnabled: !isLoadingPlayback && (currentTrack != nil || hasPlayableTrack),
                iconOnly: iconOnly, subject: collection.subject
            ) {
                play(currentTrack: currentTrack)
            }
            if showsShuffle {
                shuffleButton(trackURN: displayedTrack?.urn)
            }
            stepButton(backward: true, currentTrack: currentTrack, displayedTrack: displayedTrack)
            stepButton(backward: false, currentTrack: currentTrack, displayedTrack: displayedTrack)
            if let track = displayedTrack {
                DetailLikeButton(
                    track: track,
                    likes: likes,
                    iconOnly: iconOnly,
                    subject: "track: \(track.title)"
                ) { error in
                    model.likeErrorMessage = error.localizedDescription
                }
                .detailSlot(trackURN: track.urn, isCollection: true)
            }
        }
    }

    private func stepButton(
        backward: Bool,
        currentTrack: SoundCloudTrack?,
        displayedTrack: SoundCloudTrack?
    ) -> some View {
        let title = backward ? "Previous track" : "Next track"
        return DetailSkipButton(isBackward: backward) {
            navigateTrack(backward: backward, currentTrack: currentTrack, displayedTrack: displayedTrack)
        }
        .contentHelp(title)
        .accessibilityLabel(title)
        .disabled(currentTrack == nil && !hasPlayableTrack)
        .detailSwapSlot(id: backward ? "previous" : "next", trackURN: displayedTrack?.urn, isCollection: true)
    }

    private func shuffleButton(trackURN: String?) -> some View {
        Button {
            guard let track = collection.tracks.randomElement() else { return }
            if !model.playback.isShuffleEnabled {
                model.toggleShuffle()
            }
            Task {
                await model.play(track, queue: collection.queue(), loadRemainingTracks: true)
            }
        } label: {
            Label("Shuffle \(collection.subject)", systemImage: "shuffle")
                .frame(width: 44, height: 24)
        }
        .labelStyle(.iconOnly)
        .font(.title3.weight(.semibold))
        .buttonStyle(TrackActionButtonStyle(fill: .clear, hoverForeground: .green))
        .contentHelp("Shuffle this \(collection.subject)")
        .disabled(!hasPlayableTrack)
        .detailSwapSlot(id: "shuffle", trackURN: trackURN, isCollection: true)
    }

    private func play(currentTrack: SoundCloudTrack?) {
        if currentTrack != nil {
            model.playback.togglePlayPause()
        } else if let seedTrack = collection.seedTrack,
                  model.playback.currentTrack?.urn == seedTrack.urn {
            model.continuePlaybackInStation(
                urn: collection.urn, title: collection.title,
                tracks: collection.tracks, continuingTrackURN: seedTrack.urn
            )
        } else if let track = collection.tracks.first {
            Task { await playTrack(track) }
        }
    }

    private func navigateTrack(
        backward: Bool,
        currentTrack: SoundCloudTrack?,
        displayedTrack: SoundCloudTrack?
    ) {
        if currentTrack != nil {
            if backward {
                model.playback.previous()
                if !model.playback.isPlaybackActive {
                    model.playback.togglePlayPause()
                }
            } else {
                model.playback.next()
            }
        } else if let track = displayedTrack {
            model.navigateTrack(
                from: track, offset: backward ? -1 : 1,
                queue: collection.queue(leadingTrack: track)
            )
        }
    }

    private func playTrack(_ track: SoundCloudTrack) async {
        await model.play(track, queue: collection.queue())
    }
}

// Each button owns its animation so a click does not update the whole detail view.
private struct DetailSkipButton: View {
    let isBackward: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animationTrigger = 0

    var body: some View {
        Button {
            if !reduceMotion { animationTrigger &+= 1 }
            action()
        } label: {
            AnimatedSkipIcon(isBackward: isBackward, trigger: animationTrigger, reduceMotion: reduceMotion)
                .frame(width: 21, height: 13)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .frame(width: 44, height: 24)
        }
        .buttonStyle(TrackActionButtonStyle(fill: .primary.opacity(0.12)))
    }
}

extension View {
    func trackCollectionTitleText() -> some View {
        foregroundStyle(Color.primary).opacity(0.9)
    }
}

/// "Playlist · Title" inside the title pill; the kind stays secondary and never truncates.
struct TrackCollectionKindTitle<Title: View>: View {
    let kind: String
    @ViewBuilder let title: () -> Title

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Group {
                Text(kind)
                Text("·")
            }
            .fixedSize()
            .accessibilityHidden(true)
            title()
        }
    }
}

struct TrackCollectionTitleRow<Title: View, Actions: View>: View {
    @ViewBuilder let title: () -> Title
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 4) {
            title()
                .labelStyle(.titleAndIcon)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .overlay {
                    Capsule()
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                        .allowsHitTesting(false)
                }

            actions()
        }
    }
}

struct TrackCollectionLikeButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let isLiked: Bool
    /// A request is pending. Clicks still toggle so a second click can undo the first.
    let isUpdating: Bool
    /// The like state is unknown until the user's likes load, so clicks are ignored.
    let isLoading: Bool
    // Names the liked item, e.g. "playlist: Title".
    let subject: String
    let size: Size
    let action: () -> Void

    @State private var likeTaps = 0

    enum Size {
        case header
        case card

        var iconFont: Font {
            switch self {
            case .header: .system(size: 11, weight: .medium)
            case .card: .system(size: 14, weight: .medium)
            }
        }

        var frame: CGSize {
            switch self {
            case .header: CGSize(width: 16, height: 14)
            case .card: CGSize(width: 21, height: 19)
            }
        }
    }

    var body: some View {
        let actionLabel = "\(isLiked ? "Unlike" : "Like") \(subject)"
        Button {
            guard !isLoading else { return }
            if !isLiked { likeTaps += 1 }
            action()
        } label: {
            Image(systemName: isLiked ? "heart.fill" : "heart")
                .font(size.iconFont)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? 0 : likeTaps)
                .frame(width: size.frame.width, height: size.frame.height)
        }
        .buttonStyle(TrackCollectionLikeButtonStyle(isLiked: isLiked, dimsWhenIdle: size == .card))
        .opacity(isLoading || isUpdating ? 0.5 : 1)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isLiked)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isLoading || isUpdating)
        .contentHelp(actionLabel)
        .accessibilityLabel(actionLabel)
        .accessibilityValue(isUpdating || isLoading ? "Updating" : (isLiked ? "Liked" : "Not liked"))
    }
}

private struct TrackCollectionLikeButtonStyle: ButtonStyle {
    let isLiked: Bool
    /// Dims the outline heart until hovered, so it recedes on cards.
    let dimsWhenIdle: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        let isHighlighted = isEnabled && (isHovered || configuration.isPressed)
        let fill = isLiked
            ? Color.accentColor.opacity(isHighlighted ? 0.2 : 0.12)
            : Color.primary.opacity(isHighlighted ? 0.12 : 0)
        let foreground: AnyShapeStyle = isLiked
            ? AnyShapeStyle(Color.accentColor)
            : dimsWhenIdle && !isHighlighted ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.primary)
        configuration.label
            .foregroundStyle(foreground)
            .padding(4)
            .contentShape(Rectangle())
            .opacity(isEnabled ? 0.9 : 0.5)
            .background {
                // The heart is wider than tall. Aspect fill keeps the circle round
                // without letting it affect the button's layout.
                Circle()
                    .fill(fill)
                    .aspectRatio(1, contentMode: .fill)
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: isHighlighted)
            .pressBounce(configuration.isPressed)
            .contentShape(Rectangle())
            .onContentHover { isHovered = $0 }
            .onDisappear { isHovered = false }
    }
}

// Starting playback invalidates the page header. Compare only the inputs the row
// closures capture so the rows are not re-rendered with fresh closures.
struct TrackCollectionTrackList: View, Equatable {
    let collection: TrackCollection
    let trackLayout: TrackLayout
    let model: AppModel
    let onSelectTrack: (SoundCloudTrack) -> Void
    let onSelectArtist: (SoundCloudUser) -> Void
    var onRemoveFromPlaylist: ((SoundCloudTrack) -> Void)? = nil
    var isUpdatingPlaylist = false
    var removingTrackURN: String? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.collection == rhs.collection && lhs.trackLayout == rhs.trackLayout
            && (lhs.onRemoveFromPlaylist == nil) == (rhs.onRemoveFromPlaylist == nil)
            && lhs.isUpdatingPlaylist == rhs.isUpdatingPlaylist
            && lhs.removingTrackURN == rhs.removingTrackURN
    }

    var body: some View {
        TrackCollectionTracks(
            tracks: collection.tracks, trackLayout: trackLayout, model: model,
            onSelectTrack: onSelectTrack, onSelectArtist: onSelectArtist,
            onPlayTrack: playTrack,
            fadesInTracks: true,
            onRemoveFromPlaylist: onRemoveFromPlaylist,
            isUpdatingPlaylist: isUpdatingPlaylist,
            removingTrackURN: removingTrackURN
        )
    }

    private func playTrack(_ track: SoundCloudTrack) async {
        await model.play(track, queue: collection.queue())
    }
}

struct TrackCollectionLoadStatus: View {
    let errorMessage: String?
    let isLoading: Bool
    let isEmpty: Bool
    let loadingLabel: String
    let emptyMessage: LocalizedStringKey
    let onRetry: () -> Void

    var body: some View {
        if let errorMessage {
            Text(errorMessage).foregroundStyle(.secondary)
            Button("Try Again", action: onRetry)
                .disabled(isLoading)
        }
        if isLoading {
            LoadingSpinner()
                .accessibilityLabel(loadingLabel)
                .frame(maxWidth: .infinity)
        } else if isEmpty, errorMessage == nil {
            EmptyStateView(emptyMessage)
        }
    }
}
