import Observation
import SwiftUI

enum TrackLayout: String, CaseIterable {
    case list
    case grid

    var title: String { self == .grid ? "Grid view" : "List view" }
    var symbol: String { self == .grid ? "square.grid.2x2.fill" : "list.bullet" }
}

struct TrackLayoutPicker: View {
    @Binding var trackLayout: TrackLayout
    @State private var hoveredLayout: TrackLayout?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 4) {
            ForEach(TrackLayout.allCases, id: \.self) { layout in
                let isSelected = trackLayout == layout
                let isHovered = hoveredLayout == layout && !isSelected

                Button {
                    trackLayout = layout
                } label: {
                    Image(systemName: layout.symbol)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                        .foregroundStyle(trackLayout == layout ? Color.accentColor : Color.secondary)
                        .background {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(isSelected
                                    ? Color.accentColor.opacity(0.12)
                                    : Color.primary.opacity(isHovered ? 0.1 : 0))
                        }
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: isHovered)
                }
                .buttonStyle(.plain)
                .onContentHover { isHovering in
                    if isHovering {
                        hoveredLayout = layout
                    } else if hoveredLayout == layout {
                        hoveredLayout = nil
                    }
                }
                .contentHelp(layout.title)
                .accessibilityLabel(layout.title)
                .accessibilityAddTraits(trackLayout == layout ? .isSelected : [])
            }
        }
    }
}

private enum TrackGridMetrics {
    // Cap artwork at 300 pixels at 2x, matching the .square300 rendition.
    static let maximumTileWidth: CGFloat = 150
    static let minimumTileWidth: CGFloat = 120
    static let columnSpacing: CGFloat = 16

    // Mirrors GridItem.adaptive: as many minimum-width columns as fit, grown up to the maximum.
    static func columnCount(forWidth width: CGFloat) -> Int {
        max(1, Int((width + columnSpacing) / (minimumTileWidth + columnSpacing)))
    }

    static func tileWidth(forWidth width: CGFloat) -> CGFloat {
        let count = CGFloat(columnCount(forWidth: width))
        return min(maximumTileWidth, max(0, (width - columnSpacing * (count - 1)) / count))
    }
}

private struct TrackGridTileWidthKey: EnvironmentKey {
    static let defaultValue = TrackGridMetrics.maximumTileWidth
}

private extension EnvironmentValues {
    var trackGridTileWidth: CGFloat {
        get { self[TrackGridTileWidthKey.self] }
        set { self[TrackGridTileWidthKey.self] = newValue }
    }
}

// The grid picks its column count during layout, so the first layout already has its real
// columns. The tile width is measured only to size the artwork, which the glass needs up
// front. It lives here so that resizing reuses the stored content instead of re-evaluating
// the parent's tiles, and it holds still while capped tiles leave space at the end.
private struct TrackGrid<Content: View>: View {
    @ViewBuilder let content: Content

    @State private var tileWidth = TrackGridMetrics.maximumTileWidth

    private static var columns: [GridItem] {
        [GridItem(
            .adaptive(
                minimum: TrackGridMetrics.minimumTileWidth,
                maximum: TrackGridMetrics.maximumTileWidth
            ),
            spacing: TrackGridMetrics.columnSpacing,
            alignment: .top
        )]
    }

    var body: some View {
        LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 20) {
            content
        }
        .environment(\.trackGridTileWidth, tileWidth)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { geometry in
            TrackGridMetrics.tileWidth(forWidth: geometry.size.width)
        } action: { tileWidth = $0 }
    }
}

// Share the same look-ahead behavior across likes, history, and collections.
// Visibility changes update a coordinator, not SwiftUI state for the whole grid.
struct TrackArtworkGrid<Content: View>: View {
    let tracks: [SoundCloudTrack]
    let loader: ArtworkLoader
    // Fades in the tiles visible on mount, not each tile as it scrolls in.
    var fadesIn = false
    @ViewBuilder let content: (SoundCloudTrack) -> Content

    @State private var hasRevealedTiles = false

    // Speculatively load two rows below the visible tiles, and two above.
    private static var prefetchRowCount: Int { 2 }

    @State private var coordinator = TrackScrollArtworkPrefetcher(
        rendition: .square300,
        lookahead: prefetchRowCount
    )
    #if DEBUG
    private let prefetchSettings = ArtworkPrefetchDebugSettings.shared
    private var prefetchEnabled: Bool { prefetchSettings.isEnabled }
    #else
    private let prefetchEnabled = true
    #endif

    var body: some View {
        TrackGrid {
            ForEach(tracks) { track in
                content(track)
                    .modifier(FadeInUntilRevealed(hasRevealed: $hasRevealedTiles, isEnabled: fadesIn))
                    .onAppear { coordinator.setVisible(track.id, isVisible: true, loader: loader) }
                    .onDisappear { coordinator.setVisible(track.id, isVisible: false, loader: loader) }
            }
        }
        #if DEBUG
        .preference(key: TrackArtworkQueueDebugKey.self, value: [coordinator.prefetcher])
        #endif
        .onGeometryChange(for: Int.self) { geometry in
            TrackGridMetrics.columnCount(forWidth: geometry.size.width)
        } action: { columnCount in
            let tiles = columnCount * Self.prefetchRowCount
            coordinator.setLookahead(tiles, lookbehind: tiles, loader: loader)
        }
        .onChange(of: tracks, initial: true) { _, tracks in
            configure(tracks)
        }
        .onAppear { configure(tracks) }
        .onChange(of: prefetchEnabled) { _, _ in configure(tracks) }
        .onDisappear { coordinator.stop(loader: loader) }
    }

    private func configure(_ tracks: [SoundCloudTrack]) {
        coordinator.configure(ids: tracks.map(\.id), urls: tracks.map(\.displayArtworkURL),
                              loader: loader, isEnabled: prefetchEnabled)
    }
}

// Visibility changes update a coordinator, not SwiftUI state for the whole list.
struct TrackArtworkList<Content: View>: View {
    let tracks: [SoundCloudTrack]
    let loader: ArtworkLoader
    var fadesIn = false
    @ViewBuilder let content: (SoundCloudTrack) -> Content

    @State private var hasRevealedRows = false

    @State private var coordinator = TrackScrollArtworkPrefetcher(
        rendition: .source, lookahead: 8, lookbehind: 8
    )
    #if DEBUG
    private let prefetchSettings = ArtworkPrefetchDebugSettings.shared
    private var prefetchEnabled: Bool { prefetchSettings.isEnabled }
    #else
    private let prefetchEnabled = true
    #endif

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(tracks) { track in
                content(track)
                    .modifier(FadeInUntilRevealed(hasRevealed: $hasRevealedRows, isEnabled: fadesIn))
                    .onAppear { coordinator.setVisible(track.id, isVisible: true, loader: loader) }
                    .onDisappear { coordinator.setVisible(track.id, isVisible: false, loader: loader) }
            }
        }
        #if DEBUG
        .preference(key: TrackArtworkQueueDebugKey.self, value: [coordinator.prefetcher])
        #endif
        .onChange(of: tracks, initial: true) { _, tracks in
            configure(tracks)
        }
        .onAppear { configure(tracks) }
        .onChange(of: prefetchEnabled) { _, _ in configure(tracks) }
        .onDisappear { coordinator.stop(loader: loader) }
    }

    private func configure(_ tracks: [SoundCloudTrack]) {
        coordinator.configure(ids: tracks.map(\.id), urls: tracks.map(\.displayArtworkURL),
                              loader: loader, isEnabled: prefetchEnabled)
    }
}

// The tile width changes every frame of a resize, so only the artwork reads it,
// not the tile's body with its closures and controls.
private struct TrackGridTileArtwork: View {
    let artworkURL: URL?
    let loader: ArtworkLoader
    let cornerRadius: CGFloat
    let isHovering: Bool
    let handoff: ArtworkHandoff

    @Environment(\.trackGridTileWidth) private var tileWidth

    var body: some View {
        TrackArtworkView(
            artworkURL: artworkURL,
            loader: loader,
            size: tileWidth,
            rendition: .square300,
            shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
            showsBorder: false,
            handoff: handoff
        )
        .modifier(ArtworkHoverZoom(isHovering: isHovering, cornerRadius: cornerRadius, size: tileWidth))
    }
}

struct TrackGridTile: View {
    private static let artworkCornerRadius: CGFloat = 10

    let track: SoundCloudTrack
    let playback: PlaybackController
    let analyzer: SpectrumAnalyzer
    let artworkLoader: ArtworkLoader
    let likes: LikesController
    let onAddToQueue: (SoundCloudTrack) -> Void
    var onRemoveFromPlaylist: ((SoundCloudTrack) -> Void)? = nil
    var isUpdatingPlaylist = false
    let onSelectTrack: (SoundCloudTrack) -> Void
    let onSelectArtist: (SoundCloudUser) -> Void
    let onPlayTrack: (SoundCloudTrack) async -> Void

    @State private var isHoveringArtwork = false
    @State private var hasHoveredArtwork = false
    @State private var isHoveringTitle = false
    @State private var isHoveringMenu = false
    @State private var likeErrorMessage: String?
    // Playback state flips asynchronously, so withAnimation can't scope this to a click.
    @State private var animatesIconChange = false
    // Latched at mount; see ScrollScrubbing.
    @State private var isInteractive = !ScrollScrubbing.shared.isActive
    @State private var artworkHandoff = ArtworkHandoff()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isCurrentTrack: Bool {
        playback.currentTrack?.urn == track.urn
    }

    // The current track shows its play state over the artwork, which is a control.
    private var showsControls: Bool {
        isInteractive || isCurrentTrack
    }

    var body: some View {
        if showsControls {
            interactiveTile
        } else {
            tileContent
                .task {
                    guard (try? await ScrollScrubbing.shared.settledInTurn()) != nil else { return }
                    isInteractive = true
                }
        }
    }

    /// The tile's appearance. Its controls are present only once the tile is interactive.
    private var tileContent: some View {
        let isLiked = likes.isLiked(track)
        let likeCount = likes.likeCount(for: track)

        return VStack(alignment: .leading, spacing: 8) {
            artwork
                .protectedTrackArtwork(track.access == .protected)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if track.access == .protected {
                        ProtectedTrackIcon(font: .callout.weight(.semibold))
                    }
                    let title = Text(track.title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(isCurrentTrack ? Color.accentColor : Color.primary)
                        .underline(isHoveringTitle)
                        .multilineTextAlignment(.leading)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if showsControls {
                        Button {
                            onSelectTrack(track)
                        } label: {
                            title.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .prefetch(.track(track)) { isHoveringTitle = $0 }
                        .contentHelp(track.title)
                    } else {
                        title
                    }
                    if track.access == .preview {
                        TrackPreviewBadge()
                    }
                }
                .modifier(TrackPlaybackTitleInset(inset: isCurrentTrack ? 16 : 0))
                .overlay(alignment: .leading) {
                    if isCurrentTrack {
                        TrackPlaybackIndicator(
                            isPlaying: playback.isPlaybackActive,
                            isLoading: playback.isLoading,
                            speed: playback.playbackRate
                        )
                    }
                }
                .animation(
                    reduceMotion ? nil : .easeInOut(duration: 0.2),
                    value: isCurrentTrack
                )

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if showsControls {
                        ArtistLink(artist: track.artist, onSelect: onSelectArtist)
                    } else {
                        Text(track.artist.username)
                    }
                    if likeCount != nil || isLiked {
                        Text("·")
                            .accessibilityHidden(true)
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Image(systemName: isLiked ? "heart.fill" : "heart")
                            if let likeCount {
                                Text(likeCount.formatted())
                            }
                        }
                        .font(.system(size: 9))
                        .fixedSize()
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(
                            [isLiked ? "Liked" : nil, likeCount.map { "\($0.formatted()) likes" }]
                                .compactMap { $0 }
                                .joined(separator: ", ")
                        )
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .opacity(track.access == .protected ? protectedTrackOpacity : 1)
        }
    }

    private var interactiveTile: some View {
        tileContent
            .contentShape(Rectangle())
            .trackDraggable(track)
            .contextMenu {
                trackMenuItems
            }
            .alert("Could not update like", isPresented: Binding(
                get: { likeErrorMessage != nil },
                set: { if !$0 { likeErrorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { likeErrorMessage = nil }
            } message: {
                Text(likeErrorMessage ?? "Please try again.")
            }
        #if DEBUG
            .debugViewUpdates("TrackGridTile")
        #endif
    }

    @ViewBuilder
    private var artwork: some View {
        let artwork = TrackGridTileArtwork(
            artworkURL: track.displayArtworkURL,
            loader: artworkLoader,
            cornerRadius: Self.artworkCornerRadius,
            isHovering: isHoveringArtwork && track.access != .protected,
            handoff: artworkHandoff
        )
        if showsControls {
            let isPlaybackActive = isCurrentTrack && playback.isPlaybackActive
            Button {
                animatesIconChange = true
                if isCurrentTrack {
                    playback.togglePlayPause()
                } else {
                    Task { await onPlayTrack(track) }
                }
            } label: {
                artwork.overlay {
                    AnimatedPlayPauseIcon(
                        isPlaybackActive: isPlaybackActive,
                        size: 32,
                        animatesChange: animatesIconChange
                    )
                        .foregroundStyle(.white)
                        // Tight contact shadow for edge definition on light artwork, plus a
                        // soft diffuse one so the icon lifts without a dark halo.
                        .shadow(color: .black.opacity(0.22), radius: 1, x: 0, y: 0.5)
                        .shadow(color: .black.opacity(0.28), radius: 6, x: 0, y: 1)
                        .scaleEffect(reduceMotion || isHoveringArtwork || isCurrentTrack ? 1 : 0.8)
                        .opacity((isHoveringArtwork || isCurrentTrack) && track.access != .protected ? 1 : 0)
                        .animation(
                            reduceMotion ? nil : .easeInOut(duration: 0.15),
                            value: isHoveringArtwork || isCurrentTrack
                        )
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .artworkPlayButtonStyle(isProtected: track.access == .protected)
            .onChange(of: isPlaybackActive) { animatesIconChange = false }
            .disabled(track.access == .protected)
            .contentHelp(isPlaybackActive ? "Pause" : "Play")
            .accessibilityLabel("\(isPlaybackActive ? "Pause" : "Play"): \(track.title)")
            .overlay(alignment: .bottomTrailing) {
                ZStack {
                    // Mounting a Menu is expensive, so wait for the first hover. It stays
                    // mounted afterward so that leaving the tile can't remove an open menu.
                    if hasHoveredArtwork {
                        overflowMenu
                            .padding(8)
                            .opacity(isHoveringArtwork ? 1 : 0)
                            .allowsHitTesting(isHoveringArtwork)
                            .accessibilityHidden(!isHoveringArtwork)
                            // Fade in on the first hover, when the menu is inserted already opaque.
                            .transition(.opacity)
                    }
                }
                .animation(
                    reduceMotion ? nil : .easeInOut(duration: 0.15),
                    value: isHoveringArtwork
                )
            }
            .onContentHover { hovering in
                isHoveringArtwork = hovering
                if hovering { hasHoveredArtwork = true }
            }
        } else {
            artwork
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

    private var overflowMenu: some View {
        Menu {
            trackMenuItems
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(.black.opacity(isHoveringMenu ? 0.75 : 0.55), in: Circle())
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("More options for \(track.title)")
        .contentHelp("More options")
        .onContentHover { isHoveringMenu = $0 }
    }
}

#if DEBUG
// Shared across lists, grids, and the debug panel; reset on each app launch.
@MainActor
@Observable
final class ArtworkPrefetchDebugSettings {
    static let shared = ArtworkPrefetchDebugSettings()
    var isEnabled = true
}

// Read counts only in this small overlay so artwork
// completions do not cause the grid itself to rebuild.
struct TrackArtworkQueueDebugKey: PreferenceKey {
    static let defaultValue: [TrackArtworkPrefetcher] = []

    static func reduce(value: inout [TrackArtworkPrefetcher], nextValue: () -> [TrackArtworkPrefetcher]) {
        value.append(contentsOf: nextValue())
    }
}

struct TrackArtworkQueueDebugOverlay: View {
    let prefetcher: TrackArtworkPrefetcher
    @AppStorage("debug.showArtworkQueues") private var isVisible = false
    @Bindable private var prefetchSettings = ArtworkPrefetchDebugSettings.shared

    private var scale: Int {
        max(24, prefetcher.visibleCount,
            prefetcher.prefetchWaitingCount + prefetcher.prefetchActiveCount)
    }

    var body: some View {
        if isVisible { panel }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Prefetch", isOn: $prefetchSettings.isEnabled)
                .toggleStyle(.switch)
                .foregroundStyle(.white)
                .frame(width: 240)
            queueBar("Visible", waiting: 0, active: prefetcher.visibleWaitingCount)
            queueBar("Prefetch", waiting: prefetcher.prefetchWaitingCount,
                     active: prefetcher.prefetchActiveCount)
            HStack(spacing: 16) {
                legend("Waiting", color: .orange)
                legend("Active", color: .cyan)
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .monospacedDigit()
        .padding(14)
        .background(.black.opacity(0.9), in: RoundedRectangle(cornerRadius: 10))
        .padding(16)
        .transaction { $0.animation = nil }
    }

    private func queueBar(_ title: String, waiting: Int, active: Int) -> some View {
        VStack(spacing: 5) {
            HStack {
                Text(title)
                Spacer()
                Text("\(waiting + active)")
            }
            .foregroundStyle(.white)

            ZStack(alignment: .leading) {
                Rectangle().fill(.white.opacity(0.15))
                HStack(spacing: 0) {
                    Rectangle().fill(.cyan)
                        .frame(width: 240 * CGFloat(active) / CGFloat(scale))
                    Rectangle().fill(.orange)
                        .frame(width: 240 * CGFloat(waiting) / CGFloat(scale))
                }
            }
            .frame(height: 24)
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
        .frame(width: 240)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(waiting) waiting, \(active) active")
    }

    private func legend(_ title: String, color: Color) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 12, height: 12)
            Text(title).foregroundStyle(.white)
        }
    }
}
#endif
