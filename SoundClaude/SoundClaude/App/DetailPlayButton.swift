import SwiftUI

struct DetailPlayButtonConfiguration {
    let trackURN: String?
    var isCollection = false
    var isStarting = false
    let isPlaying: Bool
    var isEnabled = true
    let iconOnly: Bool
    var subject = ""

    var playLabel: String { isStarting ? "Start" : "Play" }

    var actionLabel: String {
        let action = isPlaying ? "Pause" : playLabel
        return subject.isEmpty ? action : "\(action) \(subject)"
    }
}

struct DetailPlayButton: View {
    let configuration: DetailPlayButtonConfiguration
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var foregroundColor: Color {
        guard configuration.isStarting else { return .primary }
        return colorScheme == .dark ? .black : .white
    }

    private var fillColor: Color {
        configuration.isStarting ? .primary : .primary.opacity(0.12)
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                Label(configuration.playLabel, systemImage: "play.fill")
                    .opacity(configuration.isPlaying ? 0 : 1)
                    .accessibilityHidden(configuration.isPlaying)
                Label("Pause", systemImage: "pause.fill")
                    .opacity(configuration.isPlaying ? 1 : 0)
                    .accessibilityHidden(!configuration.isPlaying)
            }
            .animation(nil, value: configuration.isPlaying)
            .foregroundStyle(foregroundColor)
            .font(.title3.weight(.semibold))
            .padding(.horizontal, configuration.iconOnly ? 0 : 20)
            .frame(width: configuration.iconOnly ? 44 : nil)
            .frame(minHeight: 24)
        }
        .labelStyle(DetailPlayButtonLabelStyle(iconOnly: configuration.iconOnly))
        .buttonStyle(TrackActionButtonStyle(
            fill: fillColor, dimsOnHover: configuration.isStarting
        ))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: configuration.isStarting)
        .disabled(!configuration.isEnabled)
        .contentHelp(configuration.actionLabel)
        .accessibilityLabel(configuration.actionLabel)
    }
}

private struct DetailPlayButtonLabelStyle: LabelStyle {
    let iconOnly: Bool

    func makeBody(configuration: Configuration) -> some View {
        if iconOnly {
            configuration.icon
        } else {
            HStack {
                configuration.icon
                configuration.title
            }
        }
    }
}

// The page supplies sizing and behavior; the navigation host keeps the button mounted.
struct DetailPlayButtonSlot: View {
    let configuration: DetailPlayButtonConfiguration
    let action: () -> Void

    var body: some View {
        DetailScrollSlot { scrollTarget in
            DetailPlayButton(configuration: configuration, action: action)
                .hidden()
                .accessibilityHidden(true)
                .anchorPreference(key: DetailPlayButtonPreferenceKey.self, value: .bounds) {
                    DetailPlayButtonSource(
                        bounds: $0, configuration: configuration, action: action, scrollTarget: scrollTarget
                    )
                }
        }
    }
}

// Reads playback state in its own body so play/pause does not invalidate the collection page.
struct CollectionPlayButtonSlot: View {
    let playback: PlaybackController
    let trackURN: String?
    let isStarting: Bool
    let isEnabled: Bool
    let iconOnly: Bool
    let subject: String
    let action: () -> Void

    var body: some View {
        DetailPlayButtonSlot(configuration: DetailPlayButtonConfiguration(
            trackURN: trackURN, isCollection: true,
            isStarting: isStarting, isPlaying: !isStarting && playback.isPlaybackActive,
            isEnabled: isEnabled, iconOnly: iconOnly, subject: subject
        ), action: action)
    }
}

struct DetailPlayButtonSource {
    let bounds: Anchor<CGRect>
    let configuration: DetailPlayButtonConfiguration
    let action: () -> Void
    let scrollTarget: DetailScrollTarget
}

struct DetailPlayButtonPreferenceKey: PreferenceKey {
    static let defaultValue: DetailPlayButtonSource? = nil

    static func reduce(value: inout DetailPlayButtonSource?, nextValue: () -> DetailPlayButtonSource?) {
        value = nextValue() ?? value
    }
}

struct DetailPlayButtonOverlay: ViewModifier {
    let routeID: AnyHashable

    func body(content: Content) -> some View {
        content.overlayPreferenceValue(DetailPlayButtonPreferenceKey.self) { source in
            GeometryReader { geometry in
                if let source {
                    let bounds = geometry[source.bounds]
                    DetailPlayButton(configuration: source.configuration, action: source.action)
                        .overlay(DetailScrollForwarder(target: source.scrollTarget))
                        .modifier(FadeInOnAppear())
                        .geometryGroup()
                        .frame(width: bounds.width, height: bounds.height)
                        .hitTestingBelowToolbar(bounds)
                        .position(x: bounds.midX, y: bounds.midY)
                        .modifier(DetailNavigationAnimation(
                            trackURN: source.configuration.trackURN,
                            isCollection: source.configuration.isCollection,
                            bounds: bounds, in: geometry
                        ))
                        .modifier(DetailControlLifetime(
                            routeID: routeID, trackURN: source.configuration.trackURN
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
