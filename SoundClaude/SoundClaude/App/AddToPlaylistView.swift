import SwiftUI

private struct AddToPlaylistKey: EnvironmentKey {
    static let defaultValue: (SoundCloudTrack) -> Void = { _ in }
}

extension EnvironmentValues {
    var addToPlaylist: (SoundCloudTrack) -> Void {
        get { self[AddToPlaylistKey.self] }
        set { self[AddToPlaylistKey.self] = newValue }
    }
}

struct AddToPlaylistView: View {
    let track: SoundCloudTrack
    let user: SoundCloudUser
    @ObservedObject var playlists: PlaylistsController
    let likes: LikesController
    let artworkLoader: ArtworkLoader
    @Environment(\.dismiss) private var dismiss
    /// Membership the server last confirmed.
    @State private var memberships: [String: Bool] = [:]
    /// Target membership while a request is in flight; clicks flip it (see `syncToggle`).
    @State private var pendingMemberships: [String: Bool] = [:]
    @State private var failedURNs: Set<String> = []
    @State private var errorMessage: String?

    private var ownedPlaylists: [SoundCloudPlaylist] {
        playlists.playlists.filter {
            ($0.owner.urn == user.urn && user.urn != nil)
                || $0.owner.permalinkURL == user.permalinkURL
        }
    }

    var body: some View {
        let ownedPlaylists = ownedPlaylists
        let showsLoading = ownedPlaylists.isEmpty && playlists.isLoading
        VStack(alignment: .leading, spacing: 16) {
            Text("Add to playlist").font(.title2.bold())
            trackHeader
            CountedSectionHeader(
                title: "Playlists",
                count: showsLoading ? nil : ownedPlaylists.count,
                font: .headline
            )
            ScrollView {
                LazyVStack(spacing: Self.rowSpacing) {
                    likesRow
                    ForEach(ownedPlaylists) { playlist in
                        PlaylistToggleRow(
                            title: playlist.title,
                            trackCount: playlist.trackCount
                                ?? playlists.cache.contents[playlist.urn]?.tracks.count,
                            isMember: pendingMemberships[playlist.urn] ?? memberships[playlist.urn],
                            hasError: failedURNs.contains(playlist.urn)
                        ) {
                            toggle(playlist)
                        } artwork: {
                            PlaylistStackArtwork(
                                artworkURL: playlists.artworkURL(for: playlist),
                                loader: artworkLoader,
                                size: ToggleRowMetrics.artworkSize,
                                cornerRadius: TrackListRow.artworkCornerRadius
                            )
                        }
                        .task(id: playlist.urn) { await playlists.loadArtwork(for: playlist) }
                    }
                    if showsLoading {
                        LoadingSpinner()
                            .frame(maxWidth: .infinity)
                            .frame(height: Self.loadingHeight)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .frame(height: listHeight(playlistCount: ownedPlaylists.count, showsLoading: showsLoading))
            if let message = errorMessage ?? playlists.errorMessage {
                VStack(spacing: 8) {
                    Text(message)
                        .foregroundStyle(.red)
                        .font(.callout)
                        .multilineTextAlignment(.center)
                    if errorMessage == nil {
                        Button("Reload playlists") { Task { await playlists.load() } }
                            .disabled(playlists.isLoading)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(!pendingMemberships.isEmpty)
        .dismissOnOutsideClick(isEnabled: pendingMemberships.isEmpty)
        .task { await playlists.load() }
        .task(id: ownedPlaylists.map(\.urn)) { await loadMemberships() }
    }

    private static let rowSpacing: CGFloat = 2

    /// Likes is built in: it leads the list and needs no membership request.
    private var likesRow: some View {
        PlaylistToggleRow(
            title: "Likes",
            // The library count is exact only once every page has loaded.
            trackCount: likes.canLoadMore ? nil : likes.tracks.count,
            isMember: likes.isLiked(track),
            hasError: false
        ) {
            errorMessage = nil
            Task {
                do {
                    try await likes.toggleLike(track)
                } catch is CancellationError {
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        } artwork: {
            // The no-artwork cover, with a heart in place of the note.
            TrackArtworkView(
                artworkURL: nil,
                loader: artworkLoader,
                size: ToggleRowMetrics.artworkSize,
                shape: RoundedRectangle(cornerRadius: TrackListRow.artworkCornerRadius),
                placeholderSystemImage: "heart.fill"
            )
        }
    }

    private static let loadingHeight: CGFloat = 80

    /// Size the list from row count so short libraries shrink the sheet; long ones scroll.
    private func listHeight(playlistCount: Int, showsLoading: Bool) -> CGFloat {
        // Likes is always the first row.
        let rowCount = playlistCount + 1
        var height = CGFloat(rowCount) * ToggleRowMetrics.height + CGFloat(rowCount - 1) * Self.rowSpacing
        if showsLoading { height += Self.rowSpacing + Self.loadingHeight }
        // Show half of the next row as a cue that the list scrolls.
        return min(height, 6.5 * (ToggleRowMetrics.height + Self.rowSpacing))
    }

    private var trackHeader: some View {
        HStack(spacing: 12) {
            TrackArtworkView(
                artworkURL: track.displayArtworkURL,
                loader: artworkLoader,
                size: 38
            )
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if track.access == .protected {
                        ProtectedTrackIcon()
                    }
                    Text(track.title)
                        .opacity(0.95)
                }
                Text(track.artist.username)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
        }
        .opacity(track.access == .protected ? protectedTrackOpacity : 1)
        .accessibilityElement(children: .combine)
    }

    /// Check a few playlists at a time so large libraries do not flood the API.
    private func loadMemberships() async {
        var pending = ownedPlaylists.filter {
            memberships[$0.urn] == nil && !failedURNs.contains($0.urn)
        }[...]
        let controller = playlists
        let track = track
        await withTaskGroup(of: (String, Bool?).self) { group in
            func addNext() {
                guard !Task.isCancelled, let playlist = pending.popFirst() else { return }
                group.addTask {
                    (playlist.urn, try? await controller.contains(track, in: playlist))
                }
            }
            for _ in 0..<3 { addNext() }
            for await (urn, isMember) in group {
                if let isMember {
                    if memberships[urn] == nil { memberships[urn] = isMember }
                } else if !Task.isCancelled {
                    failedURNs.insert(urn)
                }
                addNext()
            }
        }
    }

    private func toggle(_ playlist: SoundCloudPlaylist) {
        let urn = playlist.urn
        if failedURNs.contains(urn) {
            failedURNs.remove(urn)
            Task { await loadMemberships() }
            return
        }
        guard let initial = memberships[urn] else { return }
        errorMessage = nil
        let isSyncing = pendingMemberships[urn] != nil
        pendingMemberships[urn] = !(pendingMemberships[urn] ?? initial)
        guard !isSyncing else { return }
        Task { @MainActor in
            let (confirmed, error) = await syncToggle(
                from: initial,
                target: { pendingMemberships[urn] }
            ) { isMember in
                if isMember {
                    try await playlists.addTrack(track, to: playlist)
                } else {
                    try await playlists.removeTrack(track, from: playlist)
                }
            }
            memberships[urn] = confirmed
            pendingMemberships.removeValue(forKey: urn)
            if let error, !(error is CancellationError) {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private enum ToggleRowMetrics {
    static let height: CGFloat = 52
    static let artworkSize: CGFloat = 44
}

private struct PlaylistToggleRow<Artwork: View>: View {
    let title: String
    let trackCount: Int?
    let isMember: Bool?
    let hasError: Bool
    let action: () -> Void
    @ViewBuilder let artwork: () -> Artwork

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                artwork()
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .opacity(0.95)
                    if let trackCountText {
                        Text(trackCountText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 8)
                indicator
                    .frame(width: 20, height: 20)
            }
            .frame(height: ToggleRowMetrics.height)
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.primary.opacity(isHovering && isEnabled ? 0.06 : 0))
            }
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onContentHover { isHovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            [title, trackCountText]
                .compactMap { $0 }
                .joined(separator: ", ")
        )
        .accessibilityValue(isMember == true ? "Added" : "Not added")
        .accessibilityAddTraits(.isToggle)
    }

    private var isEnabled: Bool { isMember != nil || hasError }

    private var trackCountText: String? {
        trackCount.map { "\($0.formatted()) \($0 == 1 ? "track" : "tracks")" }
    }

    @ViewBuilder
    private var indicator: some View {
        if hasError {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
                .contentHelp("Could not check this playlist. Click to retry.")
        } else if let isMember {
            Image(systemName: isMember ? "checkmark.square.fill" : "square")
                .font(.system(size: 16))
                .foregroundStyle(isMember ? Color.accentColor : Color.secondary)
        } else {
            LoadingSpinner().controlSize(.small)
        }
    }
}
