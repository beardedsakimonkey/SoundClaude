import SwiftUI

struct TrackListRow: View {
    let track: SoundCloudTrack
    let playback: PlaybackController
    let analyzer: SpectrumAnalyzer
    let artworkLoader: ArtworkLoader
    let likes: LikesController
    var isCompact = false
    var titleColor: Color = .primary
    var showsDuration = true
    var showsLikeCount = true
    /// Off where dragging the row does something else, such as reordering the queue.
    var isPlaylistDraggable = true
    var onAddToQueue: ((SoundCloudTrack) -> Void)? = nil
    var onRemoveFromQueue: ((SoundCloudTrack) -> Void)? = nil
    var onRemoveFromPlaylist: ((SoundCloudTrack) -> Void)? = nil
    var isUpdatingPlaylist = false
    let onSelectTrack: (SoundCloudTrack) -> Void
    let onSelectArtist: (SoundCloudUser) -> Void
    let onPlayTrack: (SoundCloudTrack) async -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false
    @State private var hasHovered = false
    @State private var isHoveringArtwork = false
    @State private var isHoveringTitle = false
    @State private var isHoveringArtist = false
    @State private var isHoveringMenu = false
    @State private var likeErrorMessage: String?
    @State private var isStartingPlayback = false
    // Latched at mount; see ScrollScrubbing.
    @State private var isInteractive = !ScrollScrubbing.shared.isActive
    @State private var artworkHandoff = ArtworkHandoff()
    @GestureState private var isPressed = false

    static let artworkCornerRadius: CGFloat = 4
    private static let compactArtworkSize: CGFloat = 40
    /// Even on all sides, so the artwork's corners sit concentric with the row's.
    static let compactPadding: CGFloat = 5
    private static let compactCornerRadius = artworkCornerRadius + compactPadding
    /// Height of a compact row, for containers sized to a number of rows.
    static let compactHeight = compactArtworkSize + 2 * compactPadding

    var body: some View {
        if isInteractive {
            interactiveRow
        } else {
            rowContent
                .task {
                    guard (try? await ScrollScrubbing.shared.settledInTurn()) != nil else { return }
                    isInteractive = true
                }
        }
    }

    private var isPlaybackActive: Bool {
        playback[isCurrentTrack: track.urn] ? playback.isPlaybackActive : isStartingPlayback
    }

    /// The row's appearance. Its controls are present only once the row is interactive.
    private var rowContent: some View {
        HStack(spacing: isCompact ? 12 : 14) {
            artwork
                .protectedTrackArtwork(track.access == .protected)
            trackDetails
                .opacity(track.access == .protected ? protectedTrackOpacity : 1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if showsDuration {
                Text(duration)
                    .font((isCompact ? Font.caption : .subheadline).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    // Keep the duration's width so hover does not change text truncation.
                    .opacity(isHovering ? 0 : track.access == .protected ? protectedTrackOpacity : 1)
                    .overlay {
                        // Mounting a Menu is expensive, so wait for the first hover. It stays
                        // mounted afterward so that leaving the row can't remove an open menu.
                        if hasHovered {
                            hoverButton
                                .opacity(isHovering ? 1 : 0)
                                .allowsHitTesting(isHovering)
                                .accessibilityHidden(!isHovering)
                        }
                    }
            } else if isHovering {
                // Without a duration, mount the button only while hovered rather than
                // reserving its width, so the title can use the full row at rest.
                hoverButton
            }
        }
        .padding(.vertical, isCompact ? Self.compactPadding : 6)
        .padding(.horizontal, isCompact ? Self.compactPadding : 7)
    }

    private var hoverButton: some View {
        trailingHoverButton
            .fixedSize()
            .background {
                Circle()
                    .fill(Color.primary.opacity(isHoveringMenu ? 0.1 : 0))
                    .frame(width: 28, height: 28)
            }
            .contentShape(Circle())
            .onContentHover { isHoveringMenu = $0 }
    }

    private var interactiveRow: some View {
        rowContent
            .contentShape(Rectangle())
            .trackDraggable(track, isEnabled: isPlaylistDraggable)
            .contextMenu {
                trackMenuItems
            }
            .onTapGesture {
                guard !isHoveringArtwork, !isHoveringTitle, !isHoveringArtist, !isHoveringMenu else { return }
                playOrPauseTrack()
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .updating($isPressed) { _, pressed, _ in
                        pressed = true
                    }
            )
            .background {
                RoundedRectangle(cornerRadius: isCompact ? Self.compactCornerRadius : 7)
                    .fill(rowBackground)
            }
            .onContentHover { hovering in
                isHovering = hovering
                if hovering {
                    hasHovered = true
                } else {
                    // The queue's button unmounts without reporting its hover ending.
                    isHoveringMenu = false
                }
            }
            .onChange(of: playback[isCurrentTrack: track.urn]) { _, _ in
                isStartingPlayback = false
            }
            .alert("Could not update like", isPresented: Binding(
                get: { likeErrorMessage != nil },
                set: { if !$0 { likeErrorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { likeErrorMessage = nil }
            } message: {
                Text(likeErrorMessage ?? "Please try again.")
            }
            .accessibilityAction(named: isPlaybackActive ? "Pause" : "Play") {
                playOrPauseTrack()
            }
        #if DEBUG
            .debugViewUpdates("TrackListRow")
        #endif
    }

    @ViewBuilder
    private var artwork: some View {
        let artwork = TrackArtworkView(
            artworkURL: track.displayArtworkURL,
            loader: artworkLoader,
            size: isCompact ? Self.compactArtworkSize : 50,
            shape: RoundedRectangle(cornerRadius: Self.artworkCornerRadius),
            handoff: artworkHandoff
        )
        if isInteractive {
            TrackArtworkPlayButton(
                track: track,
                artwork: artwork,
                isPlaybackActive: isPlaybackActive,
                showsOverlay: isHovering,
                isCompact: isCompact,
                action: playOrPauseTrack
            )
            .onContentHover { isHoveringArtwork = $0 }
        } else {
            artwork
        }
    }

    private var trackDetails: some View {
        let isCurrentTrack = playback[isCurrentTrack: track.urn]
        let showsPlaybackIndicator = isCurrentTrack && playback.isPlaybackActive
        let isLiked = likes.isLiked(track)

        return VStack(alignment: .leading, spacing: isCompact ? 4 : 5) {
            HStack(spacing: 6) {
                if track.access == .protected {
                    ProtectedTrackIcon(font: titleFont)
                }
                let title = Text(track.title)
                    .underline(isHoveringTitle)
                    .foregroundStyle(isCurrentTrack ? Color.accentColor : titleColor)
                Group {
                    if isInteractive {
                        Button {
                            onSelectTrack(track)
                        } label: {
                            title.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .prefetch(.track(track)) { isHoveringTitle = $0 }
                    } else {
                        title
                    }
                }
                .font(titleFont)
                .opacity(0.95)
                if track.access == .preview {
                    TrackPreviewBadge()
                }
            }
            .modifier(TrackPlaybackTitleInset(inset: showsPlaybackIndicator ? 16 : 0))
            .overlay(alignment: .leading) {
                if showsPlaybackIndicator {
                    TrackPlaybackIndicator(
                        isPlaying: playback.isPlaybackActive,
                        isLoading: playback.isLoading,
                        speed: playback.playbackRate
                    )
                    .opacity(0.9)
                }
            }
            .animation(
                reduceMotion ? nil : .easeInOut(duration: 0.2),
                value: showsPlaybackIndicator
            )
            let likeCount = showsLikeCount ? likes.likeCount(for: track) : nil
            let showsLikeIndicator = likeCount != nil || isLiked
            metadataLine(likeCount: likeCount, isLiked: isLiked, showsLikeIndicator: showsLikeIndicator)
                .font(isCompact ? .subheadline : .callout)
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
    }

    private var titleFont: Font {
        isCompact ? .body : .system(size: 14)
    }

    private func metadataLine(likeCount: Int?, isLiked: Bool, showsLikeIndicator: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Group {
                if isInteractive {
                    ArtistLink(artist: track.artist, onSelect: onSelectArtist)
                        .onContentHover { isHoveringArtist = $0 }
                } else {
                    Text(track.artist.username)
                }
            }
            // Truncate the like count before the artist name.
            .layoutPriority(1)
            if showsLikeIndicator {
                Text("·")
                    .fixedSize()
                    .accessibilityHidden(true)
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Image(systemName: isLiked ? "heart.fill" : "heart")
                    if let likeCount {
                        Text(likeCount.formatted())
                    }
                }
                .font(.system(size: isCompact ? 9 : 10))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    [isLiked ? "Liked" : nil, likeCount.map { "\($0.formatted()) likes" }]
                        .compactMap { $0 }
                        .joined(separator: ", ")
                )
            }
        }
    }

    @ViewBuilder
    private var trailingHoverButton: some View {
        if let onRemoveFromQueue {
            Button {
                onRemoveFromQueue(track)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(track.title) from queue")
            .contentHelp("Remove from queue")
        } else {
            Menu {
                trackMenuItems
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .opacity(track.access == .protected ? protectedTrackOpacity : 1)
            .accessibilityLabel("More options for \(track.title)")
            .contentHelp("More options")
        }
    }

    private var trackMenuItems: some View {
        TrackMenuItems(
            track: track,
            likes: likes,
            likeErrorMessage: $likeErrorMessage,
            onAddToQueue: onAddToQueue,
            onRemoveFromPlaylist: onRemoveFromPlaylist,
            isUpdatingPlaylist: isUpdatingPlaylist
        )
    }

    private func playOrPauseTrack() {
        guard track.access != .protected else { return }
        if playback[isCurrentTrack: track.urn] {
            playback.togglePlayPause()
        } else {
            guard !isStartingPlayback else { return }
            // Acknowledge the click before the async callback selects the track.
            isStartingPlayback = true
            Task {
                defer { isStartingPlayback = false }
                await onPlayTrack(track)
            }
        }
    }

    private var rowBackground: Color {
        if track.access == .protected {
            return Color.clear
        }
        if isPressed {
            return Color.white.opacity(0.12)
        }
        return isHovering ? Color.primary.opacity(0.06) : Color.clear
    }

    private var duration: String {
        let seconds = max(track.durationMilliseconds, 0) / 1_000
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// Opacity for tracks whose streams only play in SoundCloud's own player.
let protectedTrackOpacity = 0.55

extension View {
    /// Dims protected track artwork. Fading alone barely reads against a dark background,
    /// so dark mode also darkens it as a black overlay would, keeping the artwork's shape.
    func protectedTrackArtwork(_ isProtected: Bool) -> some View {
        modifier(ProtectedTrackArtwork(isProtected: isProtected))
    }
}

private struct ProtectedTrackArtwork: ViewModifier {
    let isProtected: Bool
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            // Multiplying by gray matches a 35% black overlay without needing the artwork's shape.
            .colorMultiply(isProtected && colorScheme == .dark ? Color(white: 0.65) : .white)
            .opacity(isProtected ? protectedTrackOpacity : 1)
    }
}

struct TrackArtworkPlayButton: View {
    let track: SoundCloudTrack
    let artwork: TrackArtworkView
    let isPlaybackActive: Bool
    let showsOverlay: Bool
    var isCompact = false
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            artwork.overlay {
                ZStack {
                    artwork.shape
                        .fill(.black.opacity(0.45))
                    ZStack {
                        Image(systemName: isPlaybackActive ? "pause.fill" : "play.fill")
                            .font(.system(size: isCompact ? 19 : 22, weight: .semibold))
                            .foregroundStyle(.white)
                            .opacity(0.9)
                            .id(isPlaybackActive)
                            .transition(reduceMotion ? .identity : .scale(scale: 0.01).combined(with: .opacity))
                    }
                    .animation(
                        reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.6),
                        value: isPlaybackActive
                    )
                }
                .opacity(showsOverlay && track.access != .protected ? 1 : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .artworkPlayButtonStyle(isProtected: track.access == .protected)
        .disabled(track.access == .protected)
        .contentHelp(isPlaybackActive ? "Pause" : "Play")
        .accessibilityLabel("\(isPlaybackActive ? "Pause" : "Play"): \(track.title)")
    }
}

extension View {
    /// The plain style, except that a protected track's disabled play button leaves its
    /// artwork as `protectedTrackArtwork` dims it. A disabled plain button halves its label's
    /// opacity, which rows mounted without controls during a fast scroll would lack.
    @ViewBuilder
    func artworkPlayButtonStyle(isProtected: Bool) -> some View {
        if isProtected {
            buttonStyle(UndimmedButtonStyle())
        } else {
            buttonStyle(.plain)
        }
    }
}

private struct UndimmedButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

struct ProtectedTrackIcon: View {
    var font: Font = .body

    var body: some View {
        Image(systemName: "lock.fill")
            .font(font)
            .imageScale(.small)
            .contentHelp("This track can only be played on SoundCloud.")
            .accessibilityLabel("Protected")
    }
}

struct TrackPreviewBadge: View {
    var font: Font = .caption

    var body: some View {
        Text("Preview")
            .font(font.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .overlay {
                Capsule()
                    .strokeBorder(.secondary.opacity(0.35), lineWidth: 1)
            }
            .fixedSize()
            .contentHelp("Only a preview of this track is available.")
            .accessibilityLabel("Preview only")
    }
}
