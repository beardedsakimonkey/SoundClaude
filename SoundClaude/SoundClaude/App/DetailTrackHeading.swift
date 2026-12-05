import SwiftUI

// Detail pages reserve space here; the navigation host owns the visible heading.
struct DetailTrackHeadingSlot: View {
    let track: SoundCloudTrack
    var isCollection = false
    var collectionURN: String? = nil
    let artworkLoader: ArtworkLoader
    let onSelectTrack: (SoundCloudTrack) -> Void
    let onSelectArtist: (SoundCloudUser) -> Void

    var body: some View {
        DetailScrollSlot { scrollTarget in
            DetailTrackHeading(
                track: track, isCollection: isCollection, artworkLoader: artworkLoader,
                onSelectTrack: onSelectTrack, onSelectArtist: onSelectArtist
            )
            .hidden()
            .accessibilityHidden(true)
            .anchorPreference(key: DetailTrackHeadingPreferenceKey.self, value: .bounds) {
                DetailTrackHeadingSource(
                    bounds: $0, track: track, isCollection: isCollection, collectionURN: collectionURN,
                    onSelectTrack: onSelectTrack, onSelectArtist: onSelectArtist, scrollTarget: scrollTarget
                )
            }
        }
    }
}

struct DetailTrackHeading: View {
    let track: SoundCloudTrack
    let isCollection: Bool
    let artworkLoader: ArtworkLoader
    let onSelectTrack: (SoundCloudTrack) -> Void
    let onSelectArtist: (SoundCloudUser) -> Void
    @State private var isHoveringTitle = false

    private static let titleFont = Font.system(size: 28, weight: .semibold)

    // Match the title line and avatar row before a collection has a track.
    static var placeholder: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: " ").font(titleFont)
            Color.clear.frame(height: 24)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .hidden()
        .accessibilityHidden(true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Reserve full-size line height so scaling down a long title doesn't shift the rows below.
            Text(verbatim: " ")
                .font(Self.titleFont)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hidden()
                .overlay(alignment: Alignment(horizontal: .leading, vertical: .lastTextBaseline)) {
                    HStack(alignment: .center, spacing: 8) {
                        if track.access == .protected {
                            ProtectedTrackIcon(font: Self.titleFont)
                                .opacity(0.9)
                        }
                        Text(track.title)
                            .font(Self.titleFont)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .foregroundStyle(.primary)
                            .opacity(0.9)
                            .underline(isCollection && isHoveringTitle)
                            .textSelection(.disabled)
                            .contentShape(Rectangle())
                            .contextMenu {
                                TrackStationMenuItem(track: track)
                            }
                            .onTapGesture { if isCollection { onSelectTrack(track) } }
                            .prefetch(isCollection ? .track(track) : nil) { isHoveringTitle = $0 }
                            .trackDraggable(track, previewTitle: track.title)
                            .contentHelp(track.title)
                            .accessibilityAction(named: "View track") { onSelectTrack(track) }
                    }
                }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                ArtistLink(
                    artist: track.artist, artworkLoader: artworkLoader,
                    showsAvatarBorder: true, showsVerifiedBadge: true, onSelect: onSelectArtist
                )
                .layoutPriority(1)
                RelativeTimestampView(timestamp: track.createdAt, accessibilityPrefix: "Created")
                    .lineLimit(1)
            }
            .font(.title3)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(track.access == .protected ? protectedTrackOpacity : 1)
    }
}

struct DetailTrackHeadingSource {
    let bounds: Anchor<CGRect>
    let track: SoundCloudTrack
    let isCollection: Bool
    let collectionURN: String?
    let onSelectTrack: (SoundCloudTrack) -> Void
    let onSelectArtist: (SoundCloudUser) -> Void
    let scrollTarget: DetailScrollTarget
}

struct DetailTrackHeadingPreferenceKey: PreferenceKey {
    static let defaultValue: DetailTrackHeadingSource? = nil

    static func reduce(value: inout DetailTrackHeadingSource?, nextValue: () -> DetailTrackHeadingSource?) {
        value = nextValue() ?? value
    }
}

struct DetailTrackHeadingOverlay: ViewModifier {
    let artworkLoader: ArtworkLoader
    let routeID: AnyHashable
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlayPreferenceValue(DetailTrackHeadingPreferenceKey.self) { source in
            GeometryReader { geometry in
                if let source {
                    let bounds = geometry[source.bounds]
                    ZStack(alignment: .leading) {
                        DetailTrackHeading(
                            track: source.track, isCollection: source.isCollection,
                            artworkLoader: artworkLoader,
                            onSelectTrack: source.onSelectTrack, onSelectArtist: source.onSelectArtist
                        )
                        .id(source.track.urn)
                        .transition(source.isCollection ? .opacity : .identity)
                    }
                    .overlay(DetailScrollForwarder(target: source.scrollTarget))
                    // Track changes fade only while staying in the same collection.
                    .animation(nil, value: source.collectionURN)
                    .animation(
                        source.isCollection && !reduceMotion ? .easeInOut(duration: 0.3) : nil,
                        value: source.track.urn
                    )
                    .modifier(FadeInOnAppear())
                    .geometryGroup()
                    .frame(width: bounds.width, height: bounds.height)
                    .hitTestingBelowToolbar(bounds)
                    .position(x: bounds.midX, y: bounds.midY)
                    .modifier(DetailNavigationAnimation(
                        trackURN: source.track.urn, isCollection: source.isCollection,
                        bounds: bounds, in: geometry
                    ))
                    .modifier(DetailControlLifetime(
                        routeID: routeID, trackURN: source.track.urn
                    ))
                }
            }
            .mask {
                // Match the scroll view: content can pass behind the toolbar.
                Rectangle().ignoresSafeArea(edges: .top)
            }
        }
    }
}
