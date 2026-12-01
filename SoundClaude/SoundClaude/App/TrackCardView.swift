import SwiftUI

/// A reusable track presentation. The caller supplies navigation and queue behavior.
struct TrackCardView: View {
    let track: SoundCloudTrack
    let model: AppModel
    @ObservedObject private var reposts: RepostsController
    private let likes: LikesController
    let onSelectTrack: (SoundCloudTrack) -> Void
    let onSelectArtist: (SoundCloudUser) -> Void
    let onPlayTrack: (SoundCloudTrack) async -> Void

    @State private var repostErrorMessage: String?
    @State private var isHoveringTitle = false
    @State private var hasAppeared = false
    @State private var animatesIconChange = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        track: SoundCloudTrack,
        model: AppModel,
        onSelectTrack: @escaping (SoundCloudTrack) -> Void,
        onSelectArtist: @escaping (SoundCloudUser) -> Void,
        onPlayTrack: @escaping (SoundCloudTrack) async -> Void
    ) {
        self.track = track
        self.model = model
        _reposts = ObservedObject(wrappedValue: model.reposts)
        self.likes = model.likes
        self.onSelectTrack = onSelectTrack
        self.onSelectArtist = onSelectArtist
        self.onPlayTrack = onPlayTrack
    }

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            TrackCardArtwork(track: track, loader: model.artworkLoader) {
                onSelectTrack(track)
            }
            .protectedTrackArtwork(track.access == .protected)
            .trackDraggable(track)
            .contentHelp("View track or drag to a playlist")
            .accessibilityLabel("Open track: \(track.title)")
            .trackContextMenu(
                track: track,
                likes: likes,
                onAddToQueue: model.addToQueue
            )

            VStack(alignment: .leading, spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    if let genre = track.genre?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !genre.isEmpty {
                        HStack(alignment: .top, spacing: 12) {
                            trackTitle
                                .fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: 0)
                            GenrePill(genre: genre)
                        }
                    }
                    trackTitle
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(track.access == .protected ? protectedTrackOpacity : 1)

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    ArtistLink(
                        artist: track.artist,
                        artworkLoader: model.artworkLoader,
                        avatarSize: 18,
                        avatarSpacing: 5,
                        showsAvatarBorder: true,
                        onSelect: onSelectArtist
                    )
                    .foregroundStyle(Color.secondary)

                    RelativeTimestampView(
                        timestamp: track.createdAt,
                        accessibilityPrefix: "Created"
                    )
                    .foregroundStyle(.tertiary)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .opacity(track.access == .protected ? protectedTrackOpacity : 1)

                Spacer(minLength: 0)

                HStack(spacing: 10) {
                    playButton
                    TrackWaveformView(
                        track: track,
                        model: model,
                        layout: .compact,
                        animatesBarTransitions: false,
                        onPlayTrack: onPlayTrack
                    )
                    .frame(maxWidth: .infinity)
                    .disabled(track.access == .protected)
                }
                .opacity(track.access == .protected ? protectedTrackOpacity : 1)

                Spacer(minLength: 0)

                TrackStatisticsLayout(spacing: 10) {
                    likeButton
                    repostButton
                    commentCount
                    Text(duration)
                        .monospacedDigit()
                        .accessibilityLabel("Duration: \(duration)")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: TrackCardArtwork.size, alignment: .top)
        }
        .task {
            // Retry on click and show any error there, once for the selected card.
            try? await reposts.load()
        }
        .alert("Could not update repost", isPresented: Binding(
            get: { repostErrorMessage != nil },
            set: { if !$0 { repostErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { repostErrorMessage = nil }
        } message: {
            Text(repostErrorMessage ?? "Please try again.")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(.primary.opacity(0.06), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .opacity(hasAppeared || reduceMotion ? 1 : 0)
        .onAppear {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                hasAppeared = true
            }
        }
        #if DEBUG
        .debugViewUpdates("TrackCardView")
        #endif
    }

    private var trackTitle: some View {
        HStack(alignment: .center, spacing: 6) {
            if track.access == .protected {
                ProtectedTrackIcon(font: .title2.weight(.semibold))
            }
            Button {
                onSelectTrack(track)
            } label: {
                Text(track.title)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(isCurrentTrack ? Color.accentColor : Color.primary)
                    .underline(isHoveringTitle)
                    .multilineTextAlignment(.leading)
                    .lineLimit(1)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .prefetch(.track(track)) { isHoveringTitle = $0 }
            .contentHelp(track.title)
            if track.access == .preview {
                TrackPreviewBadge()
            }
        }
        .modifier(TrackPlaybackTitleInset(inset: showsPlaybackIndicator ? 16 : 0))
        .overlay(alignment: .leading) {
            if showsPlaybackIndicator {
                TrackPlaybackIndicator(
                    isPlaying: model.playback.isPlaybackActive,
                    isLoading: model.playback.isLoading,
                    speed: model.playback.playbackRate
                )
            }
        }
        .animation(
            reduceMotion ? nil : .easeInOut(duration: 0.2),
            value: showsPlaybackIndicator
        )
    }

    private var showsPlaybackIndicator: Bool {
        isCurrentTrack && model.playback.isPlaybackActive
    }

    private var isCurrentTrack: Bool {
        model.playback[isCurrentTrack: track.urn]
    }

    private var playButton: some View {
        let isPlaying = isCurrentTrack && model.playback.isPlaybackActive

        return Button {
            animatesIconChange = true
            if isCurrentTrack {
                model.playback.togglePlayPause()
            } else {
                Task { await onPlayTrack(track) }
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
        .disabled(track.access == .protected)
        .contentHelp(isPlaying ? "Pause" : "Play")
        .accessibilityLabel("\(isPlaying ? "Pause" : "Play") \(track.title)")
    }

    private var likeButton: some View {
        let isLiked = likes.isLiked(track)

        return Button {
            Task {
                do {
                    try await likes.toggleLike(track)
                } catch {
                    model.likeErrorMessage = error.localizedDescription
                }
            }
        } label: {
            statistic(
                likes.likeCount(for: track),
                label: "likes",
                systemImage: isLiked ? "heart.fill" : "heart"
            )
        }
        .buttonStyle(TrackStatisticButtonStyle(
            color: .accentColor,
            isSelected: isLiked,
            iconOnly: likes.likeCount(for: track) == nil
        ))
        .opacity(likes.isUpdating(trackURN: track.urn) ? 0.5 : 1)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: likes.isUpdating(trackURN: track.urn))
        .contentHelp(isLiked ? "Unlike track" : "Like track")
        .accessibilityLabel(isLiked ? "Unlike track" : "Like track")
        .accessibilityValue(isLiked ? "Liked" : "Not liked")
    }

    private var repostButton: some View {
        let isReposted = reposts.isReposted(track)
        return Button {
            Task {
                do {
                    try await reposts.toggleRepost(track)
                } catch is CancellationError {
                } catch {
                    repostErrorMessage = error.localizedDescription
                }
            }
        } label: {
            statistic(reposts.repostCount(for: track), label: "reposts", systemImage: "arrow.2.squarepath")
        }
        .buttonStyle(TrackStatisticButtonStyle(
            color: .green,
            isSelected: isReposted,
            iconOnly: reposts.repostCount(for: track) == nil
        ))
        .disabled(reposts.isLoading)
        .opacity(reposts.isUpdating(trackURN: track.urn) ? 0.5 : 1)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: reposts.isUpdating(trackURN: track.urn))
        .contentHelp(isReposted ? "Undo repost" : "Repost track")
        .accessibilityLabel(isReposted ? "Undo repost" : "Repost track")
        .accessibilityValue(isReposted ? "Reposted" : "Not reposted")
    }

    @ViewBuilder
    private var commentCount: some View {
        if let count = track.commentCount {
            statistic(count, label: "comments", systemImage: "text.bubble")
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 5)
        }
    }

    private func statistic(_ count: Int?, label: String, systemImage: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .fontWeight(.semibold)
                .frame(width: count == nil ? 16 : nil, height: count == nil ? 16 : nil)
            if let count {
                Text(count.formatted(.number.notation(.compactName)))
            }
        }
            .monospacedDigit()
            .fixedSize()
            .contentHelp(count.map { "\($0.formatted()) \(label)" } ?? "\(label.capitalized) unavailable")
            .accessibilityLabel(
                count.map { "\($0.formatted()) \(label)" } ?? "\(label.capitalized) unavailable"
            )
    }

    private var duration: String {
        let seconds = max(track.durationMilliseconds, 0) / 1_000
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// Lays out the statistics left to right with the last view at the trailing edge.
/// Views after the first are dropped from the end when they don't fit, so narrow
/// cards keep shrinking instead of overflowing.
private struct TrackStatisticsLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let visible = visibleCount(sizes: sizes, width: proposal.width)
        let shown = sizes.prefix(visible) + (sizes.last.map { [$0] } ?? [])
        let width = shown.map(\.width).reduce(0, +) + CGFloat(max(shown.count - 1, 0)) * spacing
        let height = shown.map(\.height).max() ?? 0
        return CGSize(width: proposal.width.map { max($0, width) } ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let trailing = subviews.last else { return }
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let visible = visibleCount(sizes: sizes, width: bounds.width)
        var x = bounds.minX
        for index in subviews.indices.dropLast() {
            if index < visible {
                subviews[index].place(
                    at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: .unspecified
                )
                x += sizes[index].width + spacing
            } else {
                // A layout must place every subview; park dropped ones out of sight.
                subviews[index].place(
                    at: CGPoint(x: -100_000, y: bounds.midY), anchor: .leading, proposal: .unspecified
                )
            }
        }
        trailing.place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: .unspecified)
    }

    /// How many leading views (excluding the trailing one) fit, keeping at least the first.
    private func visibleCount(sizes: [CGSize], width: CGFloat?) -> Int {
        let leading = sizes.dropLast()
        guard let width, let trailing = sizes.last else { return leading.count }
        var count = leading.count
        while count > 1 {
            let used = leading.prefix(count).map(\.width).reduce(0, +)
                + CGFloat(count) * spacing + trailing.width
            if used <= width { break }
            count -= 1
        }
        return count
    }
}

private struct TrackStatisticButtonStyle: ButtonStyle {
    let color: Color
    var isSelected = false
    var iconOnly = false

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        let isHighlighted = isHovering && isEnabled

        configuration.label
            .foregroundStyle(
                isSelected
                    ? color.opacity(isHighlighted ? 1 : 0.9)
                    : (isHighlighted ? Color.primary.opacity(0.8) : Color.secondary)
            )
            .padding(.horizontal, iconOnly ? 5 : 10)
            .padding(.vertical, 5)
            .background(
                isSelected
                    ? color.opacity(isHighlighted ? 0.18 : 0.12)
                    : Color.primary.opacity(isHighlighted ? 0.1 : 0.06),
                in: Capsule()
            )
            .contentShape(Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.5)
            .onContentHover { isHovering = $0 }
    }
}

extension View {
    func circularHoverHighlight() -> some View {
        modifier(CircularHoverHighlight())
    }
}

private struct CircularHoverHighlight: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    func body(content: Content) -> some View {
        let isHighlighted = isHovering && isEnabled
        content
            .overlay {
                Circle()
                    .fill(Color.primary.opacity(isHighlighted ? 0.08 : 0))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .animation(.easeInOut(duration: 0.15), value: isHighlighted)
            }
            .onContentHover { isHovering = $0 }
    }
}

// Keep hover state here so the zoom doesn't update the whole card.
private struct TrackCardArtwork: View {
    let track: SoundCloudTrack
    let loader: ArtworkLoader
    let onSelect: () -> Void

    static let size: CGFloat = 150
    private static let cornerRadius: CGFloat = 10

    @State private var isHovering = false

    var body: some View {
        Button(action: onSelect) {
            TrackArtworkView(
                artworkURL: track.displayArtworkURL,
                loader: loader,
                size: Self.size,
                rendition: .square500,
                shape: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous),
                showsBorder: false
            )
            .modifier(ArtworkHoverZoom(
                isHovering: isHovering, cornerRadius: Self.cornerRadius, size: Self.size
            ))
        }
        .buttonStyle(.plain)
        // The pointer crosses large artwork on its way elsewhere.
        .prefetch(.track(track), .pressOnly) { isHovering = $0 }
    }
}
