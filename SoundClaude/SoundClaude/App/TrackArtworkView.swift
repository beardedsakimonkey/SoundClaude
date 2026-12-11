import AppKit
import SwiftUI

struct ArtworkImageVisibleKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

/// Keeps a row's image while its artwork remounts, as when the row adds its controls.
/// The display cache is too small to promise the image again.
final class ArtworkHandoff {
    fileprivate var image: NSImage?
}

struct TrackArtworkView: View {
    let artworkURL: URL?
    let loader: ArtworkLoader
    let size: CGFloat
    let rendition: ArtworkLoader.Rendition
    let shape: RoundedRectangle
    let showsBorder: Bool
    let animatesChanges: Bool
    let showsPlaceholderIcon: Bool
    let placeholderSystemImage: String
    let handoff: ArtworkHandoff?

    @State private var image: NSImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        artworkURL: URL?,
        loader: ArtworkLoader,
        size: CGFloat,
        rendition: ArtworkLoader.Rendition = .source,
        shape: RoundedRectangle = RoundedRectangle(cornerRadius: 3),
        showsBorder: Bool = true,
        animatesChanges: Bool = false,
        showsPlaceholderIcon: Bool = true,
        placeholderSystemImage: String = "music.note",
        handoff: ArtworkHandoff? = nil
    ) {
        self.artworkURL = artworkURL
        self.loader = loader
        self.size = size
        self.rendition = rendition
        self.shape = shape
        self.showsBorder = showsBorder
        self.animatesChanges = animatesChanges
        self.showsPlaceholderIcon = showsPlaceholderIcon
        self.placeholderSystemImage = placeholderSystemImage
        self.handoff = handoff
    }

    var body: some View {
        ZStack {
            shape
                .fill(.quaternary)
            if let image = image ?? handoff?.image
                ?? artworkURL.flatMap({ loader.cachedImage(for: $0, rendition: rendition) }) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .id(ObjectIdentifier(image))
                    .transition(.opacity)
                    .zIndex(1)
                    .preference(key: ArtworkImageVisibleKey.self, value: true)
            } else if showsPlaceholderIcon {
                Image(systemName: placeholderSystemImage)
                    .font(.system(size: size * 0.4, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay {
            if showsBorder {
                shape
                    .strokeBorder(.white.opacity(0.15), lineWidth: 1)
            }
        }
        .accessibilityHidden(true)
        .task(id: artworkURL) {
            if let artworkURL, let cached = loader.cachedImage(for: artworkURL, rendition: rendition) {
                withAnimation(animatesChanges && !reduceMotion ? .easeInOut(duration: 0.3) : nil) {
                    image = cached
                }
                handoff?.image = cached
                return
            }
            if !animatesChanges {
                image = nil
            }
            // Rows that fly past in a fast scroll would each start a request that outlives them.
            guard (try? await ScrollScrubbing.shared.settled()) != nil else { return }
            let nextImage: NSImage?
            if let artworkURL,
               let loaded = try? await loader.image(for: artworkURL, rendition: rendition) {
                nextImage = loaded
            } else {
                nextImage = nil
            }
            guard !Task.isCancelled else { return }
            withAnimation(animatesChanges && !reduceMotion ? .easeInOut(duration: 0.3) : nil) {
                image = nextImage
            }
            handoff?.image = nextImage
        }
    }
}

/// Artwork drawn as the top of a stack, with the edges of two more covers showing below and
/// to the left of it, so a playlist reads differently from a track. The stack fills a square
/// of `size`.
struct PlaylistStackArtwork: View {
    private static let edgeOffset: CGFloat = 3

    let artworkURL: URL?
    let loader: ArtworkLoader
    let size: CGFloat
    let cornerRadius: CGFloat

    private var frontSize: CGFloat { size - Self.edgeOffset * 2 }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            edge(offset: Self.edgeOffset * 2, opacity: 0.16)
            edge(offset: Self.edgeOffset, opacity: 0.22)
            TrackArtworkView(
                artworkURL: artworkURL,
                loader: loader,
                size: frontSize,
                shape: RoundedRectangle(cornerRadius: cornerRadius)
            )
        }
        .frame(width: size, height: size, alignment: .topTrailing)
        .accessibilityHidden(true)
    }

    // Only the part outside the cover in front is drawn, so a translucent placeholder
    // has nothing showing through it.
    private func edge(offset: CGFloat, opacity: Double) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(Color.primary.opacity(opacity))
            // The same border the cover in front has.
            .strokeBorder(.white.opacity(0.15), lineWidth: 1)
            .frame(width: frontSize, height: frontSize)
            .offset(x: -offset, y: offset)
            .frame(width: size, height: size, alignment: .topTrailing)
            .mask {
                StackEdgeShape(
                    offset: offset,
                    step: Self.edgeOffset,
                    cardSize: frontSize,
                    cornerRadius: cornerRadius
                )
            }
    }
}

/// A card at `offset` minus the card `step` in front of it.
private struct StackEdgeShape: Shape {
    let offset: CGFloat
    let step: CGFloat
    let cardSize: CGFloat
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let card = RoundedRectangle(cornerRadius: cornerRadius)
        // Cards are pinned to the top trailing corner and step down and to the left.
        let frontX = rect.maxX - cardSize
        let back = card.path(
            in: CGRect(x: frontX - offset, y: offset, width: cardSize, height: cardSize)
        )
        let front = card.path(
            in: CGRect(x: frontX - offset + step, y: offset - step, width: cardSize, height: cardSize)
        )
        return back.subtracting(front)
    }
}

struct DetailArtworkTrackAnimation: ViewModifier {
    /// The ID of a collection's own cover, as opposed to a track's artwork.
    static let collectionID = "collection"

    let trackURN: String?
    let artworkURL: URL?
    @State private var previousTrackURN: String?
    @State private var previousArtworkURL: URL?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Loading the first track is not a track change. Nor is switching between a
    // collection's cover and a track showing the same image, as when a playlist
    // without a cover of its own shows its first track's artwork.
    private var animates: Bool {
        guard let previousTrackURN, let trackURN else { return false }
        let involvesCollection = previousTrackURN == Self.collectionID || trackURN == Self.collectionID
        return !(involvesCollection && previousArtworkURL == artworkURL)
    }

    func body(content: Content) -> some View {
        content
            .animation(animates ? .easeInOut(duration: reduceMotion ? 0.2 : 0.45) : nil, value: trackURN)
            .onChange(of: trackURN, initial: true) { _, newValue in
                previousTrackURN = newValue
                previousArtworkURL = artworkURL
            }
            .onChange(of: artworkURL) { _, newValue in
                previousArtworkURL = newValue
            }
    }
}

struct DetailArtworkTransition: Transition {
    let playback: PlaybackController
    let reduceMotion: Bool

    func body(content: Content, phase: TransitionPhase) -> some View {
        // Removed views retain their transition. Read the current direction from
        // playback here so their exit does not reuse the direction of their entrance.
        let distance: CGFloat = playback.trackChangeDirection == .forward ? 60 : -60
        let offset: CGFloat = switch phase {
        case .willAppear: distance
        case .identity: 0
        case .didDisappear: -distance
        }

        content.modifier(DetailArtworkSlide(
            offset: reduceMotion ? 0 : offset,
            opacity: phase.isIdentity ? 1 : 0
        ))
    }
}

private struct DetailArtworkSlide: ViewModifier, Animatable {
    var offset: CGFloat
    var opacity: Double

    var animatableData: AnimatablePair<CGFloat, Double> {
        get { AnimatablePair(offset, opacity) }
        set {
            offset = newValue.first
            opacity = newValue.second
        }
    }

    func body(content: Content) -> some View {
        // Pass the interpolated position to the entire cover on every frame.
        // Newly loaded images then receive the current position, not the target.
        content
            .offset(x: offset)
            .opacity(opacity)
    }
}

struct ArtworkButtonStyle<ArtworkShape: Shape>: ButtonStyle {
    let isHovering: Bool
    let shape: ArtworkShape

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .artworkExpandIndicator(isHovering: isHovering)
            .clipShape(shape)
    }
}

extension View {
    func artworkExpandIndicator(isHovering: Bool) -> some View {
        modifier(ArtworkExpandIndicator(isHovering: isHovering))
    }
}

private struct ArtworkExpandIndicator: ViewModifier {
    let isHovering: Bool

    func body(content: Content) -> some View {
        content
            .overlay {
                if isHovering {
                    Color.black.opacity(0.5)
                        .overlay {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 48, weight: .regular))
                                .foregroundStyle(.white.opacity(0.8))
                        }
                        .transition(.opacity)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
            }
            .animation(.easeInOut(duration: 0.12), value: isHovering)
    }
}

struct FullSizeArtworkView: View {
    let title: String
    let artworkURL: URL?
    let loader: ArtworkLoader

    @Environment(\.dismiss) private var dismiss
    @State private var image: NSImage?
    @State private var isLoading: Bool
    @State private var errorMessage: String?

    init(
        title: String,
        artworkURL: URL?,
        loader: ArtworkLoader
    ) {
        self.title = title
        self.artworkURL = artworkURL
        self.loader = loader

        // Prefetched or previously viewed artwork opens at its size, without a spinner.
        let cachedImage = artworkURL
            .flatMap { loader.cachedData(for: $0, rendition: .original) }
            .flatMap(NSImage.init(data:))
        _image = State(initialValue: cachedImage)
        _isLoading = State(initialValue: cachedImage == nil)
    }

    var body: some View {
        let displaySize = artworkDisplaySize

        ZStack(alignment: .topTrailing) {
            Group {
                Color.black

                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .accessibilityLabel("Artwork for \(title)")
                } else if isLoading {
                    LoadingSpinner()
                        .accessibilityLabel("Loading artwork")
                        .tint(.white)
                        .foregroundStyle(.white)
                } else {
                    ContentUnavailableView {
                        Label(
                            "Could not load artwork",
                            systemImage: "photo.badge.exclamationmark"
                        )
                    } description: {
                        Text(errorMessage ?? "An unknown error occurred.")
                    } actions: {
                        Button("Try Again") {
                            Task { await load() }
                        }
                    }
                    .foregroundStyle(.white)
                }
            }
            .frame(width: displaySize.width, height: displaySize.height)

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(8)
                    .background(.black.opacity(0.65), in: Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .contentHelp("Close")
            .accessibilityLabel("Close artwork")
            .padding(12)
        }
        .frame(width: displaySize.width, height: displaySize.height)
        .dismissOnOutsideClick()
        .task(id: artworkURL) {
            guard image == nil else { return }
            await load()
        }
    }

    private var artworkDisplaySize: CGSize {
        guard let image,
              image.size.width > 0,
              image.size.height > 0 else {
            return CGSize(width: 480, height: 480)
        }

        let maximumDimension: CGFloat = 640
        let scale = maximumDimension
            / max(image.size.width, image.size.height)
        return CGSize(
            width: image.size.width * scale,
            height: image.size.height * scale
        )
    }

    private func load() async {
        image = nil
        isLoading = true
        errorMessage = nil

        guard let artworkURL else {
            isLoading = false
            errorMessage = "This track does not have artwork."
            return
        }

        do {
            let data = try await loader.data(
                for: artworkURL,
                rendition: .original
            )
            guard let loadedImage = NSImage(data: data) else {
                throw ArtworkLoadError.invalidImage
            }
            image = loadedImage
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

private enum ArtworkLoadError: LocalizedError {
    case invalidImage

    var errorDescription: String? {
        "The artwork data is not a valid image."
    }
}

struct TrackArtworkBackdropView: View {
    let artworkURL: URL?
    let loader: ArtworkLoader
    var fadesToBottom = true
    var animatesChanges = false
    var cachedImage: NSImage? = nil

    private let transitionDuration: Double = 0.8

    @State private var image: NSImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if let image = cachedImage ?? image ?? artworkURL.flatMap({ loader.cachedImage(for: $0) }) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(
                            width: geometry.size.width,
                            height: geometry.size.height
                        )
                        .scaleEffect(1.15)
                        .blur(radius: 36)
                        .saturation(1.15)
                        .opacity(colorScheme == .dark ? 0.38 : 0.25)
                        .mask {
                            if fadesToBottom {
                                LinearGradient(
                                    stops: [
                                        .init(color: .black, location: 0),
                                        .init(color: .black.opacity(0.75), location: 0.6),
                                        .init(color: .clear, location: 1)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            } else {
                                Rectangle()
                            }
                        }
                        .id(ObjectIdentifier(image))
                        .transition(.opacity)
                }
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: artworkURL) {
            guard cachedImage == nil else { return }
            if let artworkURL, let cached = loader.cachedImage(for: artworkURL) {
                withAnimation(animatesChanges && !reduceMotion ? .easeOut(duration: transitionDuration) : nil) {
                    image = cached
                }
                return
            }
            if !animatesChanges {
                image = nil
            }
            let nextImage: NSImage?
            if let artworkURL,
               let loaded = try? await loader.image(for: artworkURL) {
                nextImage = loaded
            } else {
                nextImage = nil
            }
            guard !Task.isCancelled else { return }
            withAnimation(animatesChanges && !reduceMotion ? .easeOut(duration: transitionDuration) : nil) {
                image = nextImage
            }
        }
    }
}

/// Shared profile backdrop for the artist page and its comments.
struct ArtistArtworkBackdropView: View {
    let artworkURL: URL?
    let loader: ArtworkLoader
    var cachedImage: NSImage? = nil

    var body: some View {
        let backdrop = TrackArtworkBackdropView(
            artworkURL: artworkURL,
            loader: loader,
            fadesToBottom: false,
            cachedImage: cachedImage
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

enum DetailArtworkMotion {
    static let hoverLift: CGFloat = 1

    static let hoverIn: Animation = .spring(response: 0.35, dampingFraction: 0.65)
    static let hoverOut: Animation = .spring(response: 0.35 * 1.5, dampingFraction: 0.75)

    static let rotationIn: Animation = .spring(response: 0.4, dampingFraction: 0.7)
    static let rotationOut: Animation = .spring(response: 0.9, dampingFraction: 0.8)
}

struct DetailArtworkTransform {
    var y = 24.0
    var perspective = 0.7
}

extension EnvironmentValues {
    @Entry var initialDetailArtworkRotation: Bool? = nil
    @Entry var detailArtworkHoverActive = false
    // Target Y rotation in degrees; the artwork's slab edge animates toward it alongside the turn.
    @Entry var detailArtworkYRotation = 0.0
}

/// Rotates the artwork and its reflection together, resetting Y rotation on hover or while viewing artwork.
struct DetailArtworkRotation: ViewModifier {
    let artworkSize: CGFloat
    var transform = DetailArtworkTransform()
    var isRotated = true
    var isShowingArtwork = false
    var flattensOnHover = true
    // When supplied, the image owns hover tracking instead of the unrotated square.
    var imageHover: Bool? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    @Environment(\.initialDetailArtworkRotation) private var initialRotation
    @State private var hasAppeared = false

    #if DEBUG
    @AppStorage(DetailArtworkSlabTuning.turnKey) private var debugTurn = DetailArtworkTransform().y
    private var turn: Double { debugTurn }
    #else
    private var turn: Double { transform.y }
    #endif

    private var displayedRotation: Bool {
        if !reduceMotion, !hasAppeared, let initialRotation { return initialRotation }
        return isRotated
    }

    private var activeHover: Bool { imageHover ?? isHovering }
    private var isRotationFlat: Bool { (flattensOnHover && activeHover) || isShowingArtwork }
    private var targetRotation: Double { displayedRotation && !isRotationFlat ? turn : 0 }

    func body(content: Content) -> some View {
        hoverTracking(content
            // Share one hover state with the image and its reflection.
            .environment(\.detailArtworkHoverActive, activeHover || isShowingArtwork)
            .environment(\.detailArtworkYRotation, targetRotation)
            .animation(
                reduceMotion ? nil : (isRotationFlat
                    ? DetailArtworkMotion.rotationIn : DetailArtworkMotion.rotationOut)
            ) { artwork in
                rotated(artwork, perspective: displayedRotation ? transform.perspective : 0)
            }
            .onAppear { hasAppeared = true }
        )
    }

    @ViewBuilder
    private func hoverTracking<Artwork: View>(_ artwork: Artwork) -> some View {
        if imageHover != nil {
            artwork
        } else {
            artwork.modifier(DetailArtworkTurnedHover(artworkSize: artworkSize, transform: transform) {
                isHovering = $0
            })
        }
    }

    private func rotated<Artwork: View>(_ artwork: Artwork, perspective: Double) -> some View {
        artwork
            .rotation3DEffect(
                .degrees(targetRotation),
                axis: (x: 0, y: 1, z: 0),
                perspective: perspective
            )
    }
}

/// Tracks hover over the artwork's turned shape rather than its unrotated square.
/// Hover flattens the artwork, so once it begins the flat square holds it too.
struct DetailArtworkTurnedHover: ViewModifier {
    let artworkSize: CGFloat
    var transform = DetailArtworkTransform()
    let action: (Bool) -> Void

    @State private var isHovering = false

    #if DEBUG
    @AppStorage(DetailArtworkSlabTuning.turnKey) private var debugTurn = DetailArtworkTransform().y
    private var turn: Double { debugTurn }
    #else
    private var turn: Double { transform.y }
    #endif

    func body(content: Content) -> some View {
        let outline = turnedArtworkOutline
        let overhang = EdgeInsets(
            top: max(-outline.boundingRect.minY, 0), leading: max(-outline.boundingRect.minX, 0),
            bottom: 0, trailing: 0
        )
        // The turned shape stays part of the region, so flattening cannot end the hover it began.
        let region = isHovering
            ? outline.union(Path(CGRect(x: 0, y: 0, width: artworkSize, height: artworkSize)))
            : outline
        content
            // Hover events only arrive within the bounds, so grow them to reach the overhang.
            .padding(overhang)
            .contentShape(Rectangle())
            .onContentHover(in: region.offsetBy(dx: overhang.leading, dy: overhang.top)) {
                isHovering = $0
                action($0)
            }
            // Preserve the artwork's original layout size.
            .padding(EdgeInsets(top: -overhang.top, leading: -overhang.leading, bottom: 0, trailing: 0))
    }

    // The image's on-screen shape at the full turn, in layout coordinates. It stays fixed while
    // flattening: following the animation would move the target from under the pointer and flicker.
    private var turnedArtworkOutline: Path {
        // rotation3DEffect projects the whole view, so its center and scale include the reflection slot.
        let height = artworkSize + DetailArtworkView.reflectionSpacing + DetailArtworkView.reflectionSlotHeight
        let center = CGPoint(x: artworkSize / 2, y: height / 2)
        let angle = turn * .pi / 180
        let depthScale = transform.perspective / max(artworkSize, height)

        func projected(x: CGFloat, y: CGFloat) -> CGPoint {
            let dx = x - center.x
            let w = 1 + dx * sin(angle) * depthScale
            return CGPoint(x: center.x + dx * cos(angle) / w, y: center.y + (y - center.y) / w)
        }

        var path = Path()
        path.addLines([
            projected(x: 0, y: 0),
            projected(x: artworkSize, y: 0),
            projected(x: artworkSize, y: artworkSize),
            projected(x: 0, y: artworkSize)
        ])
        path.closeSubpath()
        return path
    }
}

/// Gives the artwork a fixed footprint beside the header's controls. An overlay does not
/// contribute to its parent's sizing, so the rotation spring cannot re-measure the header
/// on every frame.
struct DetailArtworkFootprint: ViewModifier {
    let size: CGFloat

    func body(content: Content) -> some View {
        Color.clear
            .frame(width: size, height: size + DetailArtworkView.reflectionSpacing + DetailArtworkView.reflectionSlotHeight)
            .overlay(alignment: .top) { content }
    }
}

struct DetailArtworkView: View {
    static let reflectionSpacing: CGFloat = 1
    // Space reserved for the visible reflection; its faint tail overflows.
    static let reflectionSlotHeight: CGFloat = 32

    enum HoverStyle {
        case lift, rotation
    }

    let artworkURL: URL?
    let title: String
    let loader: ArtworkLoader
    let size: CGFloat
    var animatesChanges = false
    var showsPlaceholderIcon = true
    var cornerRadius: CGFloat = 6
    var reflectionBlurRadius: CGFloat = 3
    // Depth of the glass slab, visible along the near edge while rotated.
    var slabThickness: CGFloat = 3
    var artworkLift: CGFloat = 0
    var hoverStyle: HoverStyle = .rotation
    var isShowingArtwork = false
    var onImageHover: ((Bool) -> Void)? = nil
    var track: SoundCloudTrack? = nil
    let likes: LikesController
    let onAddToQueue: (SoundCloudTrack) -> Void
    var onRemoveFromPlaylist: ((SoundCloudTrack) -> Void)? = nil
    var isUpdatingPlaylist = false
    let onShowArtwork: () -> Void

    private var reflectionHeight: CGFloat { size * 0.45 }
    private var displayedLift: CGFloat { reduceMotion ? 0 : artworkLift }
    // 0 at rest, 1 at a typical 8pt hover lift.
    private var liftProgress: CGFloat { min(displayedLift / 8, 1.5) }

    private enum ReflectionFade {
        // Opacity at the artwork's bottom edge (0...1).
        static let topOpacity: Double = 0.65
        // Distance down the reflection where it becomes invisible (0...1).
        static let fadeEnd: CGFloat = 0.85
        // Higher values fade faster near the top; 1 gives a linear fade.
        static let falloff: Double = 3.7

        static func stops(topOpacity: Double, fadeEnd: CGFloat, falloff: Double) -> [Gradient.Stop] {
            (0...32).map { step in
                let progress = Double(step) / 32
                return Gradient.Stop(
                    color: .black.opacity(topOpacity * pow(1 - progress, falloff)),
                    location: CGFloat(progress) * fadeEnd
                )
            }
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.detailArtworkYRotation) private var rotation
    @State private var likeErrorMessage: String?

    #if DEBUG
    @AppStorage(DetailArtworkSlabTuning.thicknessKey) private var debugSlabThickness = 3.0
    @AppStorage(DetailArtworkSlabTuning.shadeKey) private var debugSlabShade =
        PlayerArtworkGlassParameters.detail.slabShade
    @AppStorage(DetailArtworkSlabTuning.lipPositionKey) private var debugLipPosition =
        PlayerArtworkGlassParameters.detail.lipPosition
    @AppStorage(DetailArtworkSlabTuning.lipWidthKey) private var debugLipWidth =
        PlayerArtworkGlassParameters.detail.lipWidth
    @AppStorage(DetailArtworkSlabTuning.lipStrengthKey) private var debugLipStrength =
        PlayerArtworkGlassParameters.detail.reflectionStrength
    @AppStorage(DetailArtworkSlabTuning.turnKey) private var debugTurn = DetailArtworkTransform().y
    @AppStorage("debug.specular.strength") private var debugSpecularStrength =
        PlayerArtworkGlassParameters.detail.specularStrength
    @AppStorage("debug.specular.softness") private var debugSpecularSoftness =
        PlayerArtworkGlassParameters.detail.specularSoftness
    @AppStorage(DetailArtworkSlabTuning.tiltKey) private var debugTilt = DetailArtworkTiltMotion.angle
    @AppStorage("debug.slab.glint") private var debugSlabGlint =
        PlayerArtworkGlassParameters.detail.slabGlint
    @AppStorage("debug.refraction.width") private var debugRefractionWidth =
        PlayerArtworkGlassParameters.detail.refractionWidth
    @AppStorage("debug.refraction.strength") private var debugRefractionStrength =
        PlayerArtworkGlassParameters.detail.refractionStrength
    @AppStorage("debug.refraction.dispersion") private var debugDispersion =
        PlayerArtworkGlassParameters.detail.dispersion
    @AppStorage("debug.iridescence") private var debugIridescence =
        PlayerArtworkGlassParameters.detail.iridescence
    @AppStorage("debug.sheen.strength") private var debugSheenStrength =
        PlayerArtworkGlassParameters.detail.sheenStrength
    @AppStorage("debug.sheen.position") private var debugSheenPosition =
        PlayerArtworkGlassParameters.detail.sheenPosition
    @AppStorage("debug.rim.shadow") private var debugRimShadow =
        PlayerArtworkGlassParameters.detail.edgeDarkening
    @AppStorage("debug.rim.shadowWidth") private var debugRimShadowWidth =
        PlayerArtworkGlassParameters.detail.rimWidth
    @State private var isShowingSlabControls = false

    private var displayedSlabThickness: CGFloat { debugSlabThickness }
    private var glassParameters: PlayerArtworkGlassParameters {
        var parameters = PlayerArtworkGlassParameters.detail
        parameters.slabShade = debugSlabShade
        parameters.slabGlint = debugSlabGlint
        parameters.lipPosition = debugLipPosition
        parameters.lipWidth = debugLipWidth
        parameters.reflectionStrength = debugLipStrength
        parameters.specularStrength = debugSpecularStrength
        parameters.specularSoftness = debugSpecularSoftness
        parameters.refractionWidth = debugRefractionWidth
        parameters.refractionStrength = debugRefractionStrength
        parameters.dispersion = debugDispersion
        parameters.iridescence = debugIridescence
        parameters.sheenStrength = debugSheenStrength
        parameters.sheenPosition = debugSheenPosition
        parameters.edgeDarkening = debugRimShadow
        parameters.rimWidth = debugRimShadowWidth
        return parameters
    }
    #else
    private var displayedSlabThickness: CGFloat { slabThickness }
    private var glassParameters: PlayerArtworkGlassParameters { .detail }
    #endif

    private var slabPadding: CGFloat {
        PlayerArtworkGlass.slabPadding(thickness: displayedSlabThickness)
    }

    private var reflectionStops: [Gradient.Stop] {
        ReflectionFade.stops(
            topOpacity: ReflectionFade.topOpacity,
            fadeEnd: ReflectionFade.fadeEnd,
            falloff: ReflectionFade.falloff
        )
    }

    var body: some View {
        artworkStack
        #if DEBUG
        .popover(isPresented: $isShowingSlabControls, arrowEdge: .trailing) {
            slabControls
        }
        #endif
        .alert("Could not update like", isPresented: Binding(
            get: { likeErrorMessage != nil },
            set: { if !$0 { likeErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { likeErrorMessage = nil }
        } message: {
            Text(likeErrorMessage ?? "Please try again.")
        }
    }

    private var artworkStack: some View {
        VStack(spacing: Self.reflectionSpacing) {
            draggableArtworkControl
                .prefetch(artworkURL.map(PrefetchTarget.fullSizeImage)) { onImageHover?($0) }
                .contextMenu {
                    if let track {
                        TrackMenuItems(
                            track: track,
                            likes: likes,
                            likeErrorMessage: $likeErrorMessage,
                            onAddToQueue: onAddToQueue,
                            onRemoveFromPlaylist: onRemoveFromPlaylist,
                            isUpdatingPlaylist: isUpdatingPlaylist
                        )
                    }
                    #if DEBUG
                    Divider()
                    Button("Tune Glass…") { isShowingSlabControls = true }
                    #endif
                }
                .animation(
                    reduceMotion ? nil : (displayedLift > 0
                        ? DetailArtworkMotion.hoverIn : DetailArtworkMotion.hoverOut)
                ) { artwork in
                    artwork.shadow(
                        color: .black.opacity(0.22),
                        radius: 6 + 10 * liftProgress,
                        x: 0,
                        y: 4 + 10 * liftProgress
                    )
                }
                .offset(y: -displayedLift)
                .zIndex(1)

            artworkThumbnail(reflectionBlurRadius: reflectionBlurRadius)
                .scaleEffect(x: 1, y: -1)
                // Mirror the lift below the ground while keeping the fade fixed.
                .offset(y: displayedLift)
                .frame(height: reflectionHeight, alignment: .top)
                // The fade also clips the reflection's height; widen it to keep the slab edge.
                .mask {
                    LinearGradient(
                        stops: reflectionStops,
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .padding(.horizontal, -slabPadding)
                }
                .overlay(alignment: .top) { contactShadow }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .frame(height: Self.reflectionSlotHeight, alignment: .top)
        }
    }

    @ViewBuilder
    private var draggableArtworkControl: some View {
        if let track {
            artworkControl
                .trackDraggable(track)
                .contentHelp(artworkURL != nil ? "View full-size artwork or drag to a playlist" : "Drag to a playlist")
        } else {
            artworkControl
        }
    }

    @ViewBuilder
    private var artworkControl: some View {
        if artworkURL != nil {
            Button {
                onShowArtwork()
            } label: {
                artworkThumbnail()
            }
            .buttonStyle(.plain)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .contentHelp("View full-size artwork")
            .accessibilityLabel(
                "View full-size artwork for \(title)"
            )
        } else {
            artworkThumbnail()
        }
    }

    // Occlusion where the cover meets the floor; it spreads and fades as the cover lifts.
    private var contactShadow: some View {
        Ellipse()
            .fill(.black.opacity(0.4 - 0.22 * min(liftProgress, 1)))
            .frame(width: size * (0.96 + 0.04 * liftProgress), height: 6 + 6 * liftProgress)
            .blur(radius: 4 + 5 * liftProgress)
            .offset(y: -3)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func artworkThumbnail(reflectionBlurRadius: CGFloat? = nil) -> some View {
        TrackArtworkView(
            artworkURL: artworkURL,
            loader: loader,
            size: size,
            rendition: .square500,
            shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
            showsBorder: false,
            animatesChanges: animatesChanges,
            showsPlaceholderIcon: showsPlaceholderIcon
        )
        .modifier(PlayerArtworkGlass(
            cornerRadius: cornerRadius,
            rotation: rotation,
            slabThickness: displayedSlabThickness,
            size: CGSize(width: size, height: size),
            // The reflection re-renders on every tilt frame; skip what its blur hides.
            castsShadow: reflectionBlurRadius == nil
        ))
        .modifier(DetailArtworkReflectionBlur(
            radius: reflectionBlurRadius,
            cornerRadius: cornerRadius,
            slabThickness: displayedSlabThickness
        ))
        // A layer this far behind the face projects like the face shifted by depth * tan(angle);
        // positive angles bring the leading edge forward.
        .modifier(PlayerArtworkGlassSlab(
            shift: -displayedSlabThickness * tan(rotation * .pi / 180)
        ))
        // Match DetailArtworkRotation's springs so the edge tracks the turn.
        .animation(
            reduceMotion ? nil : (rotation == 0
                ? DetailArtworkMotion.rotationIn : DetailArtworkMotion.rotationOut),
            value: rotation
        )
        .environment(\.playerArtworkGlassParameters, {
            var parameters = glassParameters
            // The blur hides the bevel's bend, which costs three extra samples per edge pixel.
            if reflectionBlurRadius != nil { parameters.refractionStrength = 0 }
            return parameters
        }())
    }

    #if DEBUG
    private var slabControls: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Artwork glass").font(.headline)
                    Spacer()
                    Button("Reset") {
                        let defaults = PlayerArtworkGlassParameters.detail
                        debugSlabThickness = 4
                        debugSlabShade = defaults.slabShade
                        debugSlabGlint = defaults.slabGlint
                        debugLipPosition = defaults.lipPosition
                        debugLipWidth = defaults.lipWidth
                        debugLipStrength = defaults.reflectionStrength
                        debugTurn = DetailArtworkTransform().y
                        debugTilt = DetailArtworkTiltMotion.angle
                        debugSpecularStrength = defaults.specularStrength
                        debugSpecularSoftness = defaults.specularSoftness
                        debugRefractionWidth = defaults.refractionWidth
                        debugRefractionStrength = defaults.refractionStrength
                        debugDispersion = defaults.dispersion
                        debugIridescence = defaults.iridescence
                        debugSheenStrength = defaults.sheenStrength
                        debugSheenPosition = defaults.sheenPosition
                        debugRimShadow = defaults.edgeDarkening
                        debugRimShadowWidth = defaults.rimWidth
                    }
                }
                Text("Specular highlight").font(.subheadline.bold())
                slabSlider("Strength", value: $debugSpecularStrength, range: 0...0.5, step: 0.01)
                slabSlider("Softness", value: $debugSpecularSoftness, range: 0.05...0.6, step: 0.01)
                Divider()
                Text("Refraction").font(.subheadline.bold())
                slabSlider("Bevel width (pt)", value: $debugRefractionWidth, range: 0...30, step: 0.5)
                slabSlider("Bend (pt)", value: $debugRefractionStrength, range: 0...8, step: 0.1)
                slabSlider("Dispersion", value: $debugDispersion, range: 0...1, step: 0.01)
                Divider()
                Text("Coating").font(.subheadline.bold())
                slabSlider("Iridescence", value: $debugIridescence, range: 0...1, step: 0.01)
                slabSlider("Sheen strength", value: $debugSheenStrength, range: 0...0.6, step: 0.01)
                slabSlider("Sheen position", value: $debugSheenPosition, range: -0.8...0.8, step: 0.01)
                Divider()
                Text("Slab edge").font(.subheadline.bold())
                slabSlider("Thickness (pt)", value: $debugSlabThickness, range: 0...30, step: 0.5)
                slabSlider("Shade", value: $debugSlabShade, range: 0...1, step: 0.01)
                slabSlider("Side reflection", value: $debugSlabGlint, range: 0...1, step: 0.01)
                slabSlider("Turn (°)", value: $debugTurn, range: 0...35, step: 0.5)
                slabSlider("Hover tilt (°)", value: $debugTilt, range: 0...35, step: 0.5)
                Divider()
                Text("Rim").font(.subheadline.bold())
                slabSlider("Inner shadow", value: $debugRimShadow, range: 0...1, step: 0.01)
                slabSlider("Inner shadow width (pt)", value: $debugRimShadowWidth, range: 0...30, step: 0.5)
                slabSlider("Lip position (pt)", value: $debugLipPosition, range: 0...8, step: 0.1)
                slabSlider("Lip width (pt)", value: $debugLipWidth, range: 0.1...6, step: 0.05)
                slabSlider("Lip strength", value: $debugLipStrength, range: 0...2, step: 0.05)
            }
            .padding(20)
        }
        .frame(width: 360, height: 600)
    }

    private func slabSlider(
        _ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(value.wrappedValue, format: .number.precision(.fractionLength(2)))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step) { Text(title) }
        }
    }
    #endif
}

/// Blurs the reflection, then clips it to the face plus the slab edge so the silhouette
/// stays crisp while the edge animates with the turn.
private struct DetailArtworkReflectionBlur: ViewModifier {
    let radius: CGFloat?
    let cornerRadius: CGFloat
    // Matches the glass's slab edge so blur doesn't spill past it.
    let slabThickness: CGFloat

    @Environment(\.playerArtworkGlassSlabShift) private var turnShift
    @Environment(\.playerArtworkGlassTilt) private var tilt

    func body(content: Content) -> some View {
        if let radius {
            content
                .blur(radius: radius)
                .clipShape(SlabOutline(
                    shift: PlayerArtworkGlass.slabShift(
                        turnShift: turnShift, tilt: tilt?.normal ?? .zero, thickness: slabThickness
                    ),
                    cornerRadius: cornerRadius
                ))
        } else {
            content
        }
    }
}

/// The face's rounded rect stretched to cover the slab edge.
private struct SlabOutline: Shape {
    var shift: CGSize
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).path(in: CGRect(
            x: rect.minX + min(shift.width, 0),
            y: rect.minY + min(shift.height, 0),
            width: rect.width + abs(shift.width),
            height: rect.height + abs(shift.height)
        ))
    }
}

#if DEBUG
// Debug-only storage keys shared by the glass controls and artwork transforms.
enum DetailArtworkSlabTuning {
    static let thicknessKey = "debug.slab.thickness"
    static let shadeKey = "debug.slab.shade"
    static let turnKey = "debug.slab.turn"
    static let tiltKey = "debug.slab.tilt"
    static let lipPositionKey = "debug.slab.lipPosition"
    static let lipWidthKey = "debug.slab.lipWidth"
    static let lipStrengthKey = "debug.slab.lipStrength"
}
#endif
