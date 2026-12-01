import SwiftUI

struct DetailLikeButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let track: SoundCloudTrack
    let likes: LikesController
    var iconOnly = false
    let subject: String
    let onError: (Error) -> Void

    @State private var likeTaps = 0

    private var isLiked: Bool { likes.isLiked(track) }
    private var isUpdating: Bool { likes.isUpdating(trackURN: track.urn) }
    private var likeCount: Int? { likes.likeCount(for: track) }

    private var hasCount: Bool { !iconOnly && (likeCount ?? 0) != 0 }
    private var actionLabel: String { "\(isLiked ? "Unlike" : "Like") \(subject)" }

    var body: some View {
        Button {
            if !isLiked { likeTaps += 1 }
            Task {
                do {
                    try await likes.toggleLike(track)
                } catch {
                    onError(error)
                }
            }
        } label: {
            ZStack {
                label(systemImage: "heart")
                    .opacity(isLiked ? 0 : 1)
                    .accessibilityHidden(isLiked)
                label(systemImage: "heart.fill")
                    .foregroundStyle(Color.accentColor)
                    .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? 0 : likeTaps)
                    .opacity(isLiked ? 1 : 0)
                    .accessibilityHidden(!isLiked)
            }
            .labelStyle(.titleAndIcon)
            .font(.title3.weight(.semibold))
            .padding(.horizontal, hasCount ? 20 : 0)
            .frame(width: hasCount ? nil : 44)
            .frame(minHeight: 24)
        }
        .buttonStyle(TrackActionButtonStyle(
            fill: isLiked ? .accentColor.opacity(0.12) : .primary.opacity(0.12)
        ))
        // Keep the button enabled so a pending request cannot interrupt its release spring.
        .opacity(isUpdating ? 0.5 : 1)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isLiked)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isUpdating)
        .contentHelp(actionLabel)
        .accessibilityLabel(actionLabel)
        .accessibilityValue(isUpdating ? "Updating" : (isLiked ? "Liked" : "Not liked"))
    }

    @ViewBuilder
    private func label(systemImage: String) -> some View {
        if hasCount, let likeCount {
            Label(likeCount.formatted(.number), systemImage: systemImage)
        } else {
            Image(systemName: systemImage)
        }
    }
}

extension DetailLikeButton {
    // Reserve the button's layout here while the navigation host owns its visible view.
    func detailSlot(trackURN: String, isCollection: Bool = false) -> some View {
        DetailScrollSlot { scrollTarget in
            hidden()
                .accessibilityHidden(true)
                .anchorPreference(key: DetailLikeButtonPreferenceKey.self, value: .bounds) {
                    DetailLikeButtonSource(
                        bounds: $0, trackURN: trackURN, isCollection: isCollection, button: self,
                        scrollTarget: scrollTarget
                    )
                }
        }
    }
}

struct DetailLikeButtonSource {
    let bounds: Anchor<CGRect>
    let trackURN: String
    let isCollection: Bool
    let button: DetailLikeButton
    let scrollTarget: DetailScrollTarget
}

struct DetailLikeButtonPreferenceKey: PreferenceKey {
    static let defaultValue: DetailLikeButtonSource? = nil

    static func reduce(value: inout DetailLikeButtonSource?, nextValue: () -> DetailLikeButtonSource?) {
        value = nextValue() ?? value
    }
}

struct DetailLikeButtonOverlay: ViewModifier {
    let routeID: AnyHashable

    func body(content: Content) -> some View {
        content.overlayPreferenceValue(DetailLikeButtonPreferenceKey.self) { source in
            GeometryReader { geometry in
                if let source {
                    let bounds = geometry[source.bounds]
                    source.button
                        .overlay(DetailScrollForwarder(target: source.scrollTarget))
                        .modifier(FadeInOnAppear())
                        .geometryGroup()
                        .frame(width: bounds.width, height: bounds.height)
                        .hitTestingBelowToolbar(bounds)
                        .position(x: bounds.midX, y: bounds.midY)
                        .modifier(DetailNavigationAnimation(
                            trackURN: source.trackURN, isCollection: source.isCollection,
                            bounds: bounds, in: geometry
                        ))
                        .modifier(DetailControlLifetime(
                            routeID: routeID, trackURN: source.trackURN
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
