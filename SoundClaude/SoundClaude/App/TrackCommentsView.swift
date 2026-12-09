import AppKit
import SwiftUI

struct CommentSortMenu: View {
    @AppStorage("commentSortOrder") private var sortOrder = CommentSortOrder.newest
    var body: some View {
        SortMenu(
            label: "Sort comments",
            selection: $sortOrder,
            options: CommentSortOrder.allCases,
            title: { $0.title }
        )
    }
}

struct TrackCommentsView: View {
    let track: SoundCloudTrack
    let model: AppModel
    let onSelectArtist: (SoundCloudUser) -> Void

    /// +1 when the user posts a comment, -1 when they delete one.
    let onCommentCountChange: (Int) -> Void

    @AppStorage("commentSortOrder") private var sortOrder = CommentSortOrder.newest
    // The order `comments` is loaded in; nil before the first load.
    @State private var listSort: CommentSortOrder?
    // Bumped when the list restarts, so a page requested for the old list is dropped.
    @State private var listGeneration = 0
    // In loaded order, which the server sorts.
    @State private var comments: [SoundCloudComment] = []
    // Reply URN to the URN of the comment that starts its thread.
    @State private var parentURNs: [String: String] = [:]
    @State private var threader = SoundCloudCommentThreader()
    @State private var rows: [TrackCommentListRow] = []
    @State private var nextPageURL: URL?
    @State private var loadedPageURLs: Set<URL> = []
    @State private var hasLoaded = false
    @State private var isLoading = false
    // Reset with the list so a new sort fades in again.
    @State private var hasRevealedRows = false
    // Owned by the list, not the spinner, so scrolling the spinner away does not cancel it.
    @State private var pageTask: Task<Void, Never>?
    @State private var errorMessage: String?
    @State private var artworkAccent: ArtworkAccent?
    @State private var accentArtworkURL: URL?
    @State private var avatarPrefetcher = TrackScrollArtworkPrefetcher(
        rendition: .source, lookahead: 8, lookbehind: 8
    )
    #if DEBUG
    private let prefetchSettings = ArtworkPrefetchDebugSettings.shared
    private var prefetchEnabled: Bool { prefetchSettings.isEnabled }
    #else
    private let prefetchEnabled = true
    #endif
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Kept by the model so unsent drafts survive leaving the page.
    private var drafts: TrackCommentDrafts { model.commentDrafts.drafts(for: track) }
    private var replies: TrackCommentReplies { drafts.replies }
    // Kept by the model so counts show at once when the page comes back; a reload refreshes them.
    private var likes: TrackCommentLikes { model.commentLikeStore.likes(for: track) }

    var body: some View {
        let rowTimestampColor = timestampColor

        LazyVStack(alignment: .leading, spacing: 20) {
            TrackCommentComposer(track: track, model: model, savedDraft: drafts.comment) { comment in
                comments.removeAll { $0.urn == comment.urn }
                comments.insert(comment, at: 0)
                likes.merge([:], for: [comment])
                updateRows()
                onCommentCountChange(1)
            }
            .modifier(FadeInOnAppear())

            ForEach(rows) { row in
                TrackCommentRow(
                    comment: row.comment,
                    isReply: row.isReply,
                    track: track,
                    model: model,
                    likes: likes,
                    replies: replies,
                    timestampColor: rowTimestampColor,
                    onSelectArtist: onSelectArtist,
                    onReplyAdded: addReply,
                    onDeleted: deleteComment
                )
                .modifier(FadeInUntilRevealed(hasRevealed: $hasRevealedRows))
                .onAppear {
                    avatarPrefetcher.setVisible(row.id, isVisible: true, loader: model.artworkLoader)
                }
                .onDisappear {
                    avatarPrefetcher.setVisible(row.id, isVisible: false, loader: model.artworkLoader)
                }
            }

            if let errorMessage {
                VStack(spacing: 8) {
                    Text(errorMessage).foregroundStyle(.secondary)
                    Button("Try Again") { Task { await loadPage() } }
                }
                .frame(maxWidth: .infinity)
                .modifier(FadeInOnAppear())
            } else if isLoading || nextPageURL != nil {
                LoadingSpinner()
                    .accessibilityLabel("Loading comments")
                    .frame(maxWidth: .infinity)
                    .modifier(FadeInOnAppear())
                    .task {
                        guard nextPageURL != nil else { return }
                        startLoadingPage()
                    }
                    // A new spinner per page. Reusing the first-load spinner would
                    // request the next page while it is still built but off screen.
                    .id(nextPageURL)
            }
        }
        #if DEBUG
        .preference(key: TrackArtworkQueueDebugKey.self, value: [avatarPrefetcher.prefetcher])
        #endif
        .onChange(of: rows.map(\.id), initial: true) { configureAvatarPrefetch() }
        .onChange(of: prefetchEnabled) { configureAvatarPrefetch() }
        .onDisappear {
            pageTask?.cancel()
            avatarPrefetcher.stop(loader: model.artworkLoader)
            model.commentDrafts.prune(track)
        }
        // A loaded page continues only its own order, so a new sort starts the list over.
        .task(id: sortOrder) {
            if listSort != sortOrder { restartList(sortedBy: sortOrder) }
            if !hasLoaded { await loadPage() }
        }
        .task(id: track.displayArtworkURL) {
            artworkAccent = nil
            accentArtworkURL = nil
            guard let url = track.displayArtworkURL,
                  let accent = try? await model.artworkLoader.accentColor(for: url),
                  !Task.isCancelled else { return }
            artworkAccent = accent
            accentArtworkURL = url
        }
        #if DEBUG
        .debugViewUpdates("TrackCommentsView")
        #endif
    }

    private var timestampColor: Color {
        let blue = NSColor.systemBlue.usingColorSpace(.sRGB)!
        let fallback = ArtworkAccent(
            red: blue.redComponent, green: blue.greenComponent, blue: blue.blueComponent
        )
        let accent = accentArtworkURL == track.displayArtworkURL
            ? artworkAccent ?? fallback : fallback
        let contrastedAccent = accent.contrasted(
            isDark: colorScheme == .dark,
            increasedContrast: colorSchemeContrast == .increased
        )
        return Color(
            .sRGB, red: contrastedAccent.red,
            green: contrastedAccent.green, blue: contrastedAccent.blue
        )
    }

    private func configureAvatarPrefetch() {
        avatarPrefetcher.configure(ids: rows.map(\.id), urls: rows.map(\.comment.user?.avatarURL),
                                   loader: model.artworkLoader, isEnabled: prefetchEnabled)
    }

    // Threads keep loaded order; replies stay in posted order beneath their first comment.
    private func updateRows() {
        let urns = Set(comments.map(\.urn))
        func parent(of comment: SoundCloudComment) -> String? {
            parentURNs[comment.urn].flatMap { urns.contains($0) ? $0 : nil }
        }
        let replies = Dictionary(grouping: comments.filter { parent(of: $0) != nil }) { parent(of: $0)! }
        rows = comments.filter { parent(of: $0) == nil }
            .flatMap { root in
                [TrackCommentListRow(comment: root, isReply: false)]
                    + (replies[root.urn] ?? []).map { TrackCommentListRow(comment: $0, isReply: true) }
            }
    }

    // The new reply joins the end of its parent's thread, as the threaded endpoint lists it.
    private func addReply(_ reply: SoundCloudComment, to parent: SoundCloudComment) {
        let threadURN = parentURNs[parent.urn].flatMap { urn in
            comments.contains { $0.urn == urn } ? urn : nil
        } ?? parent.urn
        comments.removeAll { $0.urn == reply.urn }
        comments.append(reply)
        parentURNs[reply.urn] = threadURN
        likes.merge([:], for: [reply])
        // The posted reply takes the closing composer's place in one move.
        withAnimation(reduceMotion ? nil : TrackCommentReplies.animation) {
            updateRows()
            replies.close(parent)
        }
        onCommentCountChange(1)
    }

    // Replies to a deleted thread start stay in the list as comments of their own.
    private func deleteComment(_ comment: SoundCloudComment) {
        guard comments.contains(where: { $0.urn == comment.urn }) else { return }
        comments.removeAll { $0.urn == comment.urn }
        parentURNs[comment.urn] = nil
        replies.close(comment)
        updateRows()
        onCommentCountChange(-1)
    }

    // Likes and reply drafts are keyed by comment, so they carry over.
    private func restartList(sortedBy sort: CommentSortOrder) {
        listSort = sort
        listGeneration += 1
        pageTask?.cancel()
        pageTask = nil
        comments = []
        parentURNs = [:]
        threader = SoundCloudCommentThreader()
        rows = []
        hasRevealedRows = false
        nextPageURL = nil
        loadedPageURLs = []
        hasLoaded = false
        isLoading = false
        errorMessage = nil
    }

    private func startLoadingPage() {
        guard pageTask == nil else { return }
        let generation = listGeneration
        pageTask = Task {
            await loadPage()
            if generation == listGeneration { pageTask = nil }
        }
    }

    // Hearts show as outlines while their page's likes load; a failure hides them.
    private func loadLikes(for page: [SoundCloudComment]) {
        Task { [likes] in
            guard let loaded = try? await model.commentLikes(for: track, comments: page) else {
                likes.markUnavailable(page)
                return
            }
            likes.merge(loaded, for: page)
        }
    }

    private func loadPage() async {
        guard let sort = listSort, !isLoading, !hasLoaded || nextPageURL != nil else { return }
        let generation = listGeneration
        isLoading = true
        errorMessage = nil
        defer { if generation == listGeneration { isLoading = false } }
        do {
            let pageURL = nextPageURL
            let page = try await model.trackComments(for: track, sort: sort, pageURL: pageURL)
            try Task.checkCancellation()
            guard generation == listGeneration else { return }
            if let nextURL = page.nextURL,
               nextURL == pageURL || loadedPageURLs.contains(nextURL) {
                throw SoundCloudError.invalidData
            }
            // Thread before dropping known comments so a known comment can still start a thread.
            let pageParentURNs = threader.parentURNs(in: page.comments)
            var knownURNs = Set(comments.map(\.urn))
            let newComments = page.comments.filter { knownURNs.insert($0.urn).inserted }
            if !newComments.isEmpty {
                for comment in newComments {
                    parentURNs[comment.urn] = pageParentURNs[comment.urn]
                }
                comments.append(contentsOf: newComments)
                updateRows()
                loadLikes(for: newComments)
            }
            if let pageURL { loadedPageURLs.insert(pageURL) }
            nextPageURL = page.nextURL
            hasLoaded = true
        } catch {
            guard !Task.isCancelled, generation == listGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }
}

/// The comment a reply answers. As on the website, a reply is an ordinary comment that
/// takes its thread's track time and starts with a mention of the comment's author.
private struct TrackCommentReplyTarget {
    let mention: String
    let timestampMilliseconds: Int

    init?(_ comment: SoundCloudComment) {
        guard let permalink = comment.user?.permalinkURL.lastPathComponent, !permalink.isEmpty,
              // Untimed comments never form threads, so a reply to one would not appear under it.
              let timestamp = comment.timestampMilliseconds else { return nil }
        mention = "@\(permalink): "
        timestampMilliseconds = timestamp
    }
}

// Keep composer interaction state local so hover, focus, and typing do not update the list.
private struct TrackCommentComposer: View {
    let track: SoundCloudTrack
    let model: AppModel
    let reply: TrackCommentReplyTarget?
    /// Outlives the composer; the composer edits its own copy and writes each change back.
    let savedDraft: TrackCommentDraft
    /// Changes each time the user asks to reply again while this composer is open.
    let focusRequest: Int
    let onCancel: () -> Void
    let onCommentAdded: (SoundCloudComment) -> Void

    @State private var draft: String
    @FocusState private var isCommentFocused: Bool
    @State private var isCommentHovered = false
    @State private var commentTimestampMilliseconds: Int?
    @State private var isPosting = false
    @State private var postingErrorMessage: String?

    private static let avatarSize: CGFloat = 28

    init(
        track: SoundCloudTrack,
        model: AppModel,
        reply: TrackCommentReplyTarget? = nil,
        savedDraft: TrackCommentDraft,
        focusRequest: Int = 0,
        onCancel: @escaping () -> Void = {},
        onCommentAdded: @escaping (SoundCloudComment) -> Void
    ) {
        self.track = track
        self.model = model
        self.reply = reply
        self.savedDraft = savedDraft
        self.focusRequest = focusRequest
        self.onCancel = onCancel
        self.onCommentAdded = onCommentAdded
        _draft = State(initialValue: savedDraft.text ?? reply?.mention ?? "")
        _commentTimestampMilliseconds = State(
            initialValue: reply?.timestampMilliseconds ?? savedDraft.timestampMilliseconds
        )
    }

    // An open reply composer always shows its controls; the top one shows them while
    // in use or holding a draft.
    private var showsComposerControls: Bool {
        showsComposerBackground || isPosting
    }

    private var showsComposerBackground: Bool {
        reply != nil || !draft.isEmpty || isCommentFocused || isCommentHovered
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                field
                // The X keeps its slot while hidden, so it appearing does not narrow
                // the field and both composers share one width.
                Button(action: reply != nil ? onCancel : discardDraft) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                .buttonStyle(CommentIconButtonStyle())
                .contentHelp(closeLabel)
                .accessibilityLabel(closeLabel)
                .disabled(isPosting)
                .opacity(showsCloseButton ? 1 : 0)
                .allowsHitTesting(showsCloseButton)
                .accessibilityHidden(!showsCloseButton)
            }
            .animation(.easeInOut(duration: 0.15), value: showsCloseButton)

            if let postingErrorMessage {
                Text(postingErrorMessage)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: 480, alignment: .leading)
        .onAppear {
            // A reply composer opens because the user asked to write one; one restored
            // on returning to the page does not take focus. Wait a turn: while the Reply
            // click is still being handled, the request focuses the list's top composer
            // instead of this one.
            guard savedDraft.focusesOnAppear else { return }
            savedDraft.focusesOnAppear = false
            DispatchQueue.main.async { isCommentFocused = true }
        }
        .onChange(of: draft) { _, draft in savedDraft.text = draft }
        .onChange(of: commentTimestampMilliseconds) { _, timestamp in
            savedDraft.timestampMilliseconds = timestamp
        }
        .onChange(of: focusRequest) { _, _ in
            DispatchQueue.main.async { isCommentFocused = true }
        }
        #if DEBUG
        .debugViewUpdates("TrackCommentComposer")
        #endif
    }

    private var field: some View {
        HStack(spacing: 10) {
            if case let .signedIn(user) = model.auth.state {
                TrackArtworkView(
                    artworkURL: user.avatarURL,
                    loader: model.artworkLoader,
                    size: Self.avatarSize,
                    shape: RoundedRectangle(cornerRadius: Self.avatarSize / 2),
                    showsBorder: false,
                    showsPlaceholderIcon: false
                )
                .clipShape(Circle())
                .overlay {
                    Circle()
                        .strokeBorder(.white.opacity(0.2), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }

            textField

            Button {
                Task { await postComment() }
            } label: {
                ZStack {
                    if isPosting {
                        LoadingSpinner()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "paperplane.fill")
                            .font(.system(size: 13, weight: .semibold))
                    }
                }
            }
            .buttonStyle(CommentIconButtonStyle())
            .foregroundStyle(.primary)
            .accessibilityLabel(isPosting ? "Posting \(noun)" : "Send \(noun)")
            .contentHelp("Send \(noun) (Return)")
            .disabled(isPosting || !hasMessage)
            .opacity(showsComposerControls ? 1 : 0)
            .allowsHitTesting(showsComposerControls)
            .accessibilityHidden(!showsComposerControls)
            .animation(.easeInOut(duration: 0.15), value: showsComposerControls)
        }
        .padding(5)
        .background {
            Capsule()
                .fill(.primary.opacity(showsComposerBackground ? 0.06 : 0))
                .animation(.easeInOut(duration: 0.15), value: showsComposerBackground)
        }
        .contentShape(Capsule())
        .onTapGesture {
            guard !isPosting else { return }
            isCommentFocused = true
        }
        .onContentHover { isCommentHovered = $0 }
        .overlay {
            Capsule()
                .strokeBorder(
                    .primary.opacity(showsComposerControls ? (isCommentFocused ? 0.35 : 0.15) : 0),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
                .animation(.easeInOut(duration: 0.15), value: showsComposerControls)
                .animation(.easeInOut(duration: 0.15), value: isCommentFocused)
        }
        .background {
            SearchOutsideClickView(isFocused: isCommentFocused)
        }
        // Align the avatar with the rows while keeping the capsule's inset.
        .padding(.leading, -5)
    }

    @ViewBuilder private var textField: some View {
        let field = TextField("", text: $draft)
            .textFieldStyle(.plain)
            .font(.system(size: 14))
            // Keep the placeholder outside the native field's focus layout.
            .overlay(alignment: .leading) {
                if draft.isEmpty {
                    TrackCommentPlaceholder(
                        playback: model.playback,
                        trackURN: track.urn,
                        isReply: reply != nil,
                        focusedTimestampMilliseconds: isCommentFocused ? commentTimestampMilliseconds : nil,
                        showsLiveTimestamp: isCommentHovered
                    )
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .focused($isCommentFocused)
            .onChange(of: isCommentFocused) { _, isFocused in
                guard isFocused, !isPosting else { return }
                if reply != nil {
                    moveInsertionPointToEnd()
                } else {
                    commentTimestampMilliseconds = model.playback.currentTrack?.urn == track.urn
                        ? Int(max(0, model.playback.currentTime) * 1_000) : nil
                }
            }
            .onExitCommand {
                // Close a reply that has nothing beyond its mention; otherwise keep the draft.
                if reply != nil, !hasMessage {
                    onCancel()
                } else {
                    isCommentFocused = false
                }
            }
            .onSubmit { Task { await postComment() } }
            .accessibilityLabel(reply != nil ? "Reply" : "Comment")
            .disabled(isPosting)

        // A reply field is opened on purpose, so it may take focus as it appears.
        if reply == nil {
            field.modifier(PreventAutomaticSearchFocus())
        } else {
            field
        }
    }

    private var noun: String { reply != nil ? "reply" : "comment" }

    private var showsCloseButton: Bool { reply != nil || !draft.isEmpty }

    private var closeLabel: String { reply != nil ? "Cancel reply" : "Discard comment" }

    private func discardDraft() {
        draft = ""
        postingErrorMessage = nil
        isCommentFocused = false
        commentTimestampMilliseconds = nil
    }

    /// Whether the draft says anything beyond a reply's prefilled mention.
    private var hasMessage: Bool {
        var message = Substring(draft)
        if let mention = reply?.mention.trimmingCharacters(in: .whitespaces),
           message.hasPrefix(mention) {
            message = message.dropFirst(mention.count)
        }
        return !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // A focused text field selects all its text; put the insertion point after the mention instead.
    private func moveInsertionPointToEnd() {
        DispatchQueue.main.async {
            guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView,
                  editor.isFieldEditor, editor.string == draft else { return }
            editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        }
    }

    private func postComment() async {
        guard !isPosting, hasMessage else { return }
        isPosting = true
        postingErrorMessage = nil
        defer { isPosting = false }
        do {
            let comment = try await model.addTrackComment(
                for: track, body: draft, timestampMilliseconds: commentTimestampMilliseconds
            )
            isCommentFocused = false
            // Clear the saved draft directly: if the user left the page while posting,
            // this composer is gone and its changes no longer reach it.
            savedDraft.text = nil
            savedDraft.timestampMilliseconds = nil
            if reply == nil {
                draft = ""
                commentTimestampMilliseconds = nil
            }
            onCommentAdded(comment)
        } catch {
            postingErrorMessage = error.localizedDescription
        }
    }
}

/// Reads the playhead only while hovered, so playback updates re-render just this text.
private struct TrackCommentPlaceholder: View {
    let playback: PlaybackController
    let trackURN: String
    let isReply: Bool
    /// The timestamp the focused composer will post at.
    let focusedTimestampMilliseconds: Int?
    /// While hovered, follow the playhead: focusing posts at that time. This also covers
    /// the frame after a click, before the focused composer records its timestamp.
    let showsLiveTimestamp: Bool

    /// The last timestamp shown, so the suffix keeps its text while it fades out.
    @State private var lastTimestamp: String?

    var body: some View {
        if isReply {
            Text("Write a reply")
        } else {
            let timestamp = self.timestamp
            HStack(spacing: 0) {
                Text("Write a comment")
                if let shown = timestamp ?? lastTimestamp {
                    Text(" at \(shown)")
                        .opacity(timestamp != nil ? 1 : 0)
                }
            }
            .animation(.easeInOut(duration: 0.15), value: timestamp != nil)
            .onChange(of: timestamp) { _, timestamp in
                if let timestamp { lastTimestamp = timestamp }
            }
        }
    }

    private var timestamp: String? {
        guard let milliseconds = focusedTimestampMilliseconds ?? liveTimestampMilliseconds else {
            return nil
        }
        let seconds = milliseconds / 1_000
        return "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
    }

    private var liveTimestampMilliseconds: Int? {
        guard showsLiveTimestamp, playback.currentTrack?.urn == trackURN else { return nil }
        return Int(max(0, playback.currentTime) * 1_000)
    }
}

private struct TrackCommentListRow: Identifiable {
    let comment: SoundCloudComment
    let isReply: Bool

    var id: String { comment.urn }
}

private struct TrackCommentRow: View {
    let comment: SoundCloudComment
    let isReply: Bool
    let track: SoundCloudTrack
    let model: AppModel
    let likes: TrackCommentLikes
    let replies: TrackCommentReplies
    let timestampColor: Color
    let onSelectArtist: (SoundCloudUser) -> Void
    let onReplyAdded: (SoundCloudComment, SoundCloudComment) -> Void
    let onDeleted: (SoundCloudComment) -> Void

    @State private var isDeleting = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let avatarSize: CGFloat = 50
    private static let replyAvatarSize: CGFloat = 36
    private static let avatarSpacing: CGFloat = 14

    private var avatarSize: CGFloat { isReply ? Self.replyAvatarSize : Self.avatarSize }

    private var canDelete: Bool {
        guard case let .signedIn(user) = model.auth.state, let urn = user.urn else { return false }
        return comment.user?.urn == urn || track.artist.urn == urn
    }

    var body: some View {
        let replyTarget = TrackCommentReplyTarget(comment)

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                content(canReply: replyTarget != nil, canDelete: canDelete)
                TrackCommentLikeButton(comment: comment, track: track, model: model, likes: likes)
            }

            if let replyTarget {
                // Below the heart's row so opening it does not move the heart.
                TrackCommentReplyComposerSlot(
                    comment: comment,
                    target: replyTarget,
                    track: track,
                    model: model,
                    replies: replies,
                    onReplyAdded: onReplyAdded
                )
                .padding(.leading, avatarSize + Self.avatarSpacing)
            }
        }
        // Dim the comment, and keep it from being liked or answered, while it is deleted.
        .opacity(isDeleting ? 0.4 : 1)
        .disabled(isDeleting)
        .animation(.easeInOut(duration: 0.15), value: isDeleting)
        // Start replies under the body of the comment they answer.
        .padding(.leading, isReply ? Self.avatarSize + Self.avatarSpacing : 0)
        #if DEBUG
        .debugViewUpdates("TrackCommentRow")
        #endif
    }

    private func content(canReply: Bool, canDelete: Bool) -> some View {
        HStack(alignment: .top, spacing: Self.avatarSpacing) {
            if let user = comment.user {
                TrackCommentAvatar(user: user, loader: model.artworkLoader, size: avatarSize)
            } else {
                Image(systemName: "person.crop.circle")
                    .resizable()
                    .frame(width: avatarSize, height: avatarSize)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 6) {
                header

                ArtistMentionText(comment.body, onSelectArtist: onSelectArtist)
                    .font(.system(size: 14))
                    .textSelection(.enabled)
                    .foregroundStyle(.primary.opacity(0.95))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)

                if canReply || canDelete {
                    HStack(spacing: 12) {
                        if canReply {
                            Button("Reply") {
                                withAnimation(reduceMotion ? nil : TrackCommentReplies.animation) {
                                    replies.open(comment)
                                }
                            }
                                .buttonStyle(CommentReplyButtonStyle())
                                .accessibilityLabel("Reply to \(comment.user?.username ?? "comment")")
                        }
                        if canDelete {
                            TrackCommentDeleteButton(
                                comment: comment, track: track, model: model,
                                isDeleting: $isDeleting, onDeleted: onDeleted
                            )
                        }
                    }
                }
            }
            // Center short comments on the avatar; taller ones stay top-aligned.
            .frame(minHeight: avatarSize, alignment: .leading)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let user = comment.user {
                ArtistLink(
                    artist: user,
                    showsVerifiedBadge: true,
                    onSelect: onSelectArtist
                )
                .font(.body)
                .fontWeight(.medium)
                .opacity(0.85)
                // Truncate the relative age before the username.
                .layoutPriority(1)
            } else {
                Text("Unknown user")
                    .foregroundStyle(.secondary)
                    .layoutPriority(1)
            }
            if let timestamp = comment.timestampMilliseconds {
                let seconds = timestamp / 1_000
                let timeLabel = "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
                Text("at")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                if track.access == .protected {
                    Text(timeLabel)
                        .font(.subheadline.monospacedDigit())
                        .fixedSize()
                        .foregroundStyle(timestampColor)
                        .opacity(protectedTrackOpacity)
                } else {
                    Button {
                        let position = Double(timestamp) / 1_000
                        if model.playback.currentTrack?.urn == track.urn {
                            model.playback.seek(to: position)
                        } else {
                            Task { await model.play(track, position: position) }
                        }
                    } label: {
                        Text(timeLabel)
                    }
                    .buttonStyle(CommentTimestampButtonStyle(color: timestampColor))
                    .font(.subheadline.monospacedDigit())
                    .fixedSize()
                    .foregroundStyle(timestampColor)
                    .contentHelp("Jump to \(timeLabel)")
                    .accessibilityLabel("Jump to \(timeLabel) in \(track.title)")
                }
            }
            if let createdAt = comment.createdAt {
                RelativeTimestampView(
                    date: createdAt,
                    accessibilityPrefix: "Posted",
                    showsSeparator: false
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .lineLimit(1)
    }
}

/// Which comments have a reply composer open. Each comment's state is observed only by
/// its own composer slot, so opening a reply does not update the list or the other rows.
@MainActor
final class TrackCommentReplies {
    /// Opening and closing a composer animate in a transaction, so the rows below it
    /// slide along with it instead of jumping.
    static let animation = Animation.easeInOut(duration: 0.25)

    private var states: [String: TrackCommentReplyState] = [:]

    func state(for comment: SoundCloudComment) -> TrackCommentReplyState {
        if let state = states[comment.urn] { return state }
        let state = TrackCommentReplyState()
        states[comment.urn] = state
        return state
    }

    var hasOpenComposer: Bool { states.values.contains { $0.isOpen } }

    func open(_ comment: SoundCloudComment) {
        let state = state(for: comment)
        if !state.isOpen { state.draft.focusesOnAppear = true }
        state.isOpen = true
        state.focusRequest += 1
    }

    func close(_ comment: SoundCloudComment) {
        guard let state = states[comment.urn] else { return }
        state.isOpen = false
        state.draft = TrackCommentDraft()
    }

    func removeClosed() {
        states = states.filter { $0.value.isOpen }
    }
}

@MainActor @Observable
final class TrackCommentReplyState {
    fileprivate(set) var isOpen = false
    /// Changes each time the user clicks Reply, so an open composer takes focus again.
    fileprivate(set) var focusRequest = 0
    @ObservationIgnored fileprivate(set) var draft = TrackCommentDraft()
}

/// Unsent comments and replies by track, so leaving a track's page and coming back
/// restores them.
@MainActor
final class TrackCommentDraftStore {
    private var tracks: [String: TrackCommentDrafts] = [:]

    func drafts(for track: SoundCloudTrack) -> TrackCommentDrafts {
        if let drafts = tracks[track.urn] { return drafts }
        let drafts = TrackCommentDrafts()
        tracks[track.urn] = drafts
        return drafts
    }

    /// Forgets what a page no longer showing kept for comments without a draft.
    func prune(_ track: SoundCloudTrack) {
        guard let drafts = tracks[track.urn] else { return }
        drafts.replies.removeClosed()
        if drafts.isEmpty { tracks[track.urn] = nil }
    }

    func removeAll() {
        tracks.removeAll()
    }
}

@MainActor
final class TrackCommentDrafts {
    let comment = TrackCommentDraft()
    let replies = TrackCommentReplies()

    var isEmpty: Bool {
        (comment.text ?? "").isEmpty && !replies.hasOpenComposer
    }
}

/// A composer's unsent text. Not observed, so typing does not update other views.
@MainActor
final class TrackCommentDraft {
    /// nil until the composer changes it; a reply then starts with its mention.
    var text: String?
    var timestampMilliseconds: Int?
    /// Set when the user asks to reply, so the composer takes focus as it opens but not
    /// when it is restored.
    var focusesOnAppear = false
}

private struct TrackCommentReplyComposerSlot: View {
    let comment: SoundCloudComment
    let target: TrackCommentReplyTarget
    let track: SoundCloudTrack
    let model: AppModel
    let replies: TrackCommentReplies
    let onReplyAdded: (SoundCloudComment, SoundCloudComment) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let state = replies.state(for: comment)
        if state.isOpen {
            TrackCommentComposer(
                track: track,
                model: model,
                reply: target,
                savedDraft: state.draft,
                focusRequest: state.focusRequest,
                onCancel: {
                    withAnimation(reduceMotion ? nil : TrackCommentReplies.animation) {
                        replies.close(comment)
                    }
                },
                onCommentAdded: { onReplyAdded($0, comment) }
            )
            // Fades with the animated open and close; Reduce Motion shows it at once.
            .transition(.opacity)
        }
    }
}

// Keep the confirmation and error local; only progress reaches the row, which dims.
private struct TrackCommentDeleteButton: View {
    let comment: SoundCloudComment
    let track: SoundCloudTrack
    let model: AppModel
    @Binding var isDeleting: Bool
    let onDeleted: (SoundCloudComment) -> Void

    @State private var isConfirming = false
    @State private var errorMessage: String?

    var body: some View {
        Button("Delete") { isConfirming = true }
            .buttonStyle(CommentReplyButtonStyle())
            .accessibilityLabel(isDeleting ? "Deleting comment" : "Delete comment")
            .confirmationDialog(
                "Delete this comment?",
                isPresented: $isConfirming,
                titleVisibility: .visible
            ) {
                Button("Delete Comment", role: .destructive) {
                    Task { await delete() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This will permanently delete the comment from SoundCloud.")
            }
            .alert("Could not delete comment", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "Please try again.")
            }
    }

    private func delete() async {
        guard !isDeleting else { return }
        isDeleting = true
        defer { isDeleting = false }
        do {
            try await model.deleteTrackComment(comment, on: track)
            onDeleted(comment)
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct CommentReplyButtonStyle: ButtonStyle {
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .foregroundStyle(isHovering ? .secondary : .tertiary)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
            .onContentHover { isHovering = $0 }
    }
}

/// Like state for recently shown tracks, so a returning page shows its counts at once.
@MainActor
final class TrackCommentLikeStore {
    private static let trackLimit = 20
    private var tracks: [String: TrackCommentLikes] = [:]
    // Least recently used first.
    private var order: [String] = []

    func likes(for track: SoundCloudTrack) -> TrackCommentLikes {
        let urn = track.urn
        if let likes = tracks[urn] {
            if order.last != urn {
                order.removeAll { $0 == urn }
                order.append(urn)
            }
            return likes
        }
        let likes = TrackCommentLikes()
        tracks[urn] = likes
        order.append(urn)
        if order.count > Self.trackLimit {
            tracks[order.removeFirst()] = nil
        }
        return likes
    }

    func removeAll() {
        tracks.removeAll()
        order.removeAll()
    }
}

/// Like state for one track's comments. Rows read it only in their hearts, so a toggle
/// does not update the list or the rest of the row.
@MainActor @Observable
final class TrackCommentLikes {
    private(set) var likes: [String: SoundCloudCommentLikes] = [:]
    /// Comments whose likes failed to load; their hearts are hidden.
    private(set) var unavailableURNs: Set<String> = []
    private var pendingURNs: Set<String> = []

    func isPending(_ urn: String) -> Bool { pendingURNs.contains(urn) }

    func markUnavailable(_ comments: [SoundCloudComment]) {
        for comment in comments where likes[comment.urn] == nil {
            unavailableURNs.insert(comment.urn)
        }
    }

    /// Comments missing from `loaded` have no likes.
    func merge(_ loaded: [String: SoundCloudCommentLikes], for comments: [SoundCloudComment]) {
        for comment in comments where !pendingURNs.contains(comment.urn) {
            unavailableURNs.remove(comment.urn)
            likes[comment.urn] = loaded[comment.urn] ?? SoundCloudCommentLikes(count: 0, isLiked: false)
        }
    }

    /// Clicks during a pending request flip the shown state; see `syncToggle`.
    func toggle(_ comment: SoundCloudComment, on track: SoundCloudTrack, model: AppModel) async {
        let urn = comment.urn
        guard let current = likes[urn] else { return }
        likes[urn] = Self.toggled(current)
        guard pendingURNs.insert(urn).inserted else { return }
        defer { pendingURNs.remove(urn) }
        let (confirmed, error) = await syncToggle(from: current.isLiked, target: { likes[urn]?.isLiked }) { isLiked in
            try await model.setCommentLiked(isLiked, comment: comment, on: track)
        }
        guard let error else { return }
        likes[urn] = confirmed == current.isLiked ? current : Self.toggled(current)
        if !(error is CancellationError) {
            model.likeErrorMessage = error.localizedDescription
        }
    }

    private static func toggled(_ state: SoundCloudCommentLikes) -> SoundCloudCommentLikes {
        let isLiked = !state.isLiked
        return SoundCloudCommentLikes(count: max(0, state.count + (isLiked ? 1 : -1)), isLiked: isLiked)
    }
}

private struct TrackCommentLikeButton: View {
    let comment: SoundCloudComment
    let track: SoundCloudTrack
    let model: AppModel
    let likes: TrackCommentLikes

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var likeTaps = 0
    @State private var isHovering = false

    var body: some View {
        let state = likes.likes[comment.urn]
        let isUnavailable = likes.unavailableURNs.contains(comment.urn)
        let isLiked = state?.isLiked == true
        let isPending = likes.isPending(comment.urn)
        let count = state?.count ?? 0
        let actionLabel = isLiked ? "Unlike comment" : "Like comment"

        VStack(spacing: 0) {
            Button {
                if !isLiked { likeTaps += 1 }
                Task { await likes.toggle(comment, on: track, model: model) }
            } label: {
                Image(systemName: isLiked ? "heart.fill" : "heart")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(
                        isLiked ? AnyShapeStyle(Color.accentColor)
                            : count > 0 || isHovering ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary)
                    )
                    .animation(.easeInOut(duration: 0.15), value: isHovering)
                    .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? 0 : likeTaps)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(CommentIconButtonStyle())
            .onContentHover { isHovering = $0 }
            .contentHelp(actionLabel)
            .accessibilityLabel(actionLabel)
            .accessibilityValue(count == 1 ? "1 like" : "\(count) likes")
            // Stay enabled while pending so a second click can undo the first.
            .opacity(isPending ? 0.5 : 1)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isPending)

            // Reserve the count's line so hearts align across rows. A hidden count reads 1, and
            // only its opacity animates, so a first like fades in "1" (and an unlike fades it
            // out) without cross-fading through "0".
            Text(max(count, 1).formatted(.number.notation(.compactName)))
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    $0.opacity(count > 0 ? 1 : 0)
                }
                .accessibilityHidden(true)
        }
        .frame(width: 36)
        // Show an outline heart until the likes arrive; accept clicks only once they have.
        .opacity(isUnavailable ? 0 : 1)
        .allowsHitTesting(state != nil)
        .accessibilityHidden(isUnavailable)
    }
}

private struct CommentIconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: 28, height: 28)
            .background(.primary.opacity(isHovering && isEnabled ? 0.08 : 0), in: Circle())
            .contentShape(Circle())
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
            .pressBounce(configuration.isPressed)
            .onContentHover { isHovering = $0 }
            .animation(.easeInOut(duration: 0.15), value: isHovering)
    }
}

// Keep the sheet state local so opening a picture does not update the row.
private struct TrackCommentAvatar: View {
    let user: SoundCloudUser
    let loader: ArtworkLoader
    let size: CGFloat

    @State private var isShowingPicture = false
    @State private var isHovering = false

    var body: some View {
        let thumbnail = TrackArtworkView(
            artworkURL: user.avatarURL,
            loader: loader,
            size: size,
            showsBorder: false,
            showsPlaceholderIcon: false
        )
        .scaleEffect(isHovering ? 1.15 : 1)
        .clipShape(Circle())
        .overlay {
            Circle()
                .strokeBorder(.white.opacity(0.2), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .animation(
            .spring(response: 0.35, dampingFraction: 0.75),
            value: isHovering
        )

        if user.avatarURL != nil {
            Button {
                isShowingPicture = true
            } label: {
                thumbnail
            }
            .buttonStyle(TrackCommentAvatarButtonStyle())
            .contentShape(Circle())
            .prefetch(
                user.avatarURL.map(PrefetchTarget.fullSizeImage),
                in: Circle().path(in: CGRect(x: 0, y: 0, width: size, height: size))
            ) { isHovering = $0 }
            .contentHelp("View full-size picture")
            .accessibilityLabel("View full-size picture of \(user.username)")
            .sheet(isPresented: $isShowingPicture) {
                FullSizeArtworkView(
                    title: user.username,
                    artworkURL: user.avatarURL,
                    loader: loader
                )
            }
        } else {
            thumbnail
        }
    }
}

private struct TrackCommentAvatarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

private struct CommentTimestampButtonStyle: ButtonStyle {
    let color: Color

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        let isHighlighted = isHovering && isEnabled

        configuration.label
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.12), in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(color.opacity(isHighlighted ? 0.6 : 0), lineWidth: 1)
            }
            .contentShape(Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.5)
            .pressBounce(configuration.isPressed)
            .onContentHover { isHovering = $0 }
    }
}
