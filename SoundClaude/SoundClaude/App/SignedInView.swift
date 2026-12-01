import SwiftUI

struct SignedInView: View {
    let user: SoundCloudUser

    private let model: AppModel
    @State private var selectedDestination: SidebarDestination?
    private let selectionStore = SidebarSelectionStore()
    @State private var artistTabSelections: ArtistTabSelections
    @State private var prefetcher: Prefetcher
    @State private var rootScrollPositions = RootScrollPositions()
    @State private var navigationHistories: [SidebarDestination.ID: NavigationHistory] = [:]
    @State private var initialDetailArtworkRotation: Bool?
    @State private var playlistTrack: SoundCloudTrack?
    // Restoring Search at launch must not request keyboard focus.
    @State private var searchField = SearchFieldModel()
    @State private var likesSearchText = ""
    @State private var historySearchText = ""
    @State private var isShowingVisualizer = false
    @State private var queuePresentation = QueuePresentation()
    @State private var isOpeningCurrentTrackStation = false
    @State private var stationErrorMessage: String?
    @State private var footerHeight: CGFloat = 0

    init(user: SoundCloudUser, model: AppModel) {
        self.user = user
        self.model = model
        let selection = SidebarSelectionStore().restoreNavigation(for: user)
        _selectedDestination = State(initialValue: selection.destination)
        _navigationHistories = State(initialValue: selection.navigationHistories)
        let artistTabSelections = ArtistTabSelections()
        for (destinationID, tabs) in selection.artistTabs {
            for (artistURL, tab) in tabs {
                artistTabSelections.selection(for: artistURL, in: destinationID).tab = tab
            }
        }
        _artistTabSelections = State(initialValue: artistTabSelections)
        _prefetcher = State(initialValue: Prefetcher(model: model))
    }

    private var navigationSelection: NavigationSelection {
        var selection = NavigationSelection(
            destination: selectedDestination ?? .feed, histories: navigationHistories
        )
        // Save tab choices only for pages in the saved history, so they cannot accumulate.
        for (destinationID, history) in selection.histories {
            for route in history.routes {
                switch route {
                case let .artist(artist):
                    if let tab = artistTabSelections.tabs[destinationID]?[artist.permalinkURL]?.tab,
                       tab != .tracks {
                        selection.artistTabs[destinationID, default: [:]][artist.permalinkURL] = tab
                    }
                default:
                    break
                }
            }
        }
        return selection
    }

    private var destinationID: SidebarDestination.ID {
        (selectedDestination ?? .feed).id
    }

    private var currentRoute: Route? { path.last?.route }

    private var path: [NavigationEntry] {
        get { navigationHistories[destinationID, default: NavigationHistory()].path }
        nonmutating set {
            let newRoute = newValue.last?.route
            if currentRoute != newRoute {
                // Capture the source pose before replacing the page, including Back/Forward.
                switch (currentRoute, newRoute) {
                case (.track, .playlist), (.track, .station):
                    initialDetailArtworkRotation = false
                case (.playlist, .track), (.station, .track):
                    initialDetailArtworkRotation = true
                default:
                    initialDetailArtworkRotation = nil
                }
            }
            navigationHistories[destinationID, default: NavigationHistory()].path = newValue
        }
    }

    private var forwardPath: [NavigationEntry] {
        get { navigationHistories[destinationID, default: NavigationHistory()].forwardPath }
        nonmutating set { navigationHistories[destinationID, default: NavigationHistory()].forwardPath = newValue }
    }

    /// The search the toolbar's field starts from, on the pages that show the field:
    /// Search itself, with nothing typed, and every page of search results.
    private var searchFieldQuery: String? {
        switch currentRoute {
        case let .search(query), let .searchCategory(query, _): query
        case nil where selectedDestination == .search: ""
        default: nil
        }
    }

    private var searchFieldActions: SearchFieldActions {
        SearchFieldActions(
            onSearch: search,
            onSelectResult: { result in
                switch result {
                case let .user(user): showArtist(user)
                case let .track(track): showTrack(track)
                case let .playlist(playlist): showPlaylist(playlist)
                }
            },
            onRemoveRecent: { [searchField, user] query in
                searchField.recentSearches = RecentSearchStore().remove(query, for: user)
            }
        )
    }

    private var currentPlaylistURN: String? {
        guard case let .playlist(playlist) = currentRoute else { return nil }
        return playlist.urn
    }

    private var currentStationURN: String? {
        guard case let .station(urn, _, _) = currentRoute else { return nil }
        return urn
    }

    var body: some View {
        #if DEBUG
        let _ = Self._printChanges()
        #endif
        // Keep overlays anchored to the window when a pushed page changes the split view's layout.
        GeometryReader { geometry in
            navigationView
                .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .onChange(of: navigationSelection) { _, selection in
            selectionStore.save(selection, for: user)
        }
        // The reference never changes, so publishing it leaves the menu bar's other state alone.
        .focusedSceneValue(\.queuePresentation, queuePresentation)
        // The field shows the search its page is for, dropping edits left behind on another.
        .onChange(of: searchFieldQuery, initial: true) { _, query in
            searchField.text = query ?? ""
        }
        .onAppear {
            searchField.recentSearches = RecentSearchStore().restore(for: user)
        }
        // Preserve page and scroll state, but suppress page drawing and frame timelines.
        .opacity(isShowingVisualizer ? 0 : 1)
        .environment(\.contentAnimationsPaused, isShowingVisualizer)
        .environment(\.contentHoverEnabled, !isShowingVisualizer)
        .toolbar(isShowingVisualizer ? .hidden : .automatic, for: .windowToolbar)
        .allowsHitTesting(!isShowingVisualizer)
        .accessibilityHidden(isShowingVisualizer)
        .overlay {
            if isShowingVisualizer {
                VisualizerView(
                    playback: model.playback,
                    spectrumBuffer: model.analyzer.spectrumBuffer,
                    artworkLoader: model.artworkLoader,
                    onClose: { isShowingVisualizer = false }
                )
                .ignoresSafeArea()
                .onAppear { model.audioTap.setVisualizerVisible(true) }
                .onDisappear { model.audioTap.setVisualizerVisible(false) }
                .accessibilityAction(named: "Close visualizer") {
                    isShowingVisualizer = false
                }
                .background { visualizerShortcuts }
            }
        }
        .overlay(alignment: .bottom) {
            if !isShowingVisualizer {
                QueuePresentationReader(presentation: queuePresentation) { isShowingQueue in
                    PlayerFooterView(
                        model: model,
                        isShowingQueue: isShowingQueue,
                        isShowingVisualizer: $isShowingVisualizer,
                        onSelectTrack: showTrack,
                        onSelectArtist: showArtist,
                        onSelectPlaylist: showPlaylist,
                        onSelectStation: { urn, title in
                            if case let .station(currentURN, _, _) = currentRoute,
                               currentURN == urn { return }
                            showStation(urn, seedArtistName: title)
                        }
                    )
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
                .onGeometryChange(for: CGFloat.self) { geometry in
                    geometry.size.height
                } action: { height in
                    footerHeight = height
                }
            }
        }
        .environment(\.openTrackStation) { track in
            Task { await showTrackStation(track) }
        }
        .environment(\.openArtistStation) { artist in
            Task { await showArtistStation(artist) }
        }
        .environment(\.waveformCommentArtistAction, showArtist)
        .environment(\.addToPlaylist, { playlistTrack = $0 })
        .sheet(item: $playlistTrack) { track in
            AddToPlaylistView(
                track: track,
                user: user,
                playlists: model.playlists,
                likes: model.likes,
                artworkLoader: model.artworkLoader
            )
        }
        .environment(\.searchGenre, showGenreSearch)
        .environment(\.searchTag, showTagSearch)
        .environment(\.prefetcher, prefetcher)
        // An artist page reopens on the tab last chosen in this destination.
        .onChange(of: destinationID, initial: true) { _, id in
            prefetcher.rememberedArtistTab = { [artistTabSelections] artist in
                artistTabSelections.tabs[id]?[artist.permalinkURL]?.tab
            }
        }
        .background {
            CurrentStationShortcut(
                playback: model.playback,
                isOpeningStation: isOpeningCurrentTrackStation,
                action: showCurrentStation
            )
        }
        .task(id: isOpeningCurrentTrackStation) {
            guard isOpeningCurrentTrackStation else { return }
            defer { isOpeningCurrentTrackStation = false }
            await showCurrentTrackStation()
        }
        // soundcloud.com polls every 2 to 32 minutes.
        .task {
            while !Task.isCancelled {
                await model.pollNotifications()
                try? await Task.sleep(for: .seconds(5 * 60))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.pollNotifications() }
        }
        .alert("Could not open station", isPresented: Binding(
            get: { stationErrorMessage != nil },
            set: { if !$0 { stationErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { stationErrorMessage = nil }
        } message: {
            Text(stationErrorMessage ?? "Please try again.")
        }
        .background {
            NavigationBackEventView(
                onBack: navigateBack,
                onForward: navigateForward
            )
        }
        .background {
            playbackShortcuts
        }
        #if DEBUG
        .debugViewUpdates("SignedInView")
        #endif
    }

    private var playbackShortcuts: some View {
        Group {
            Button("Seek Back 5 Seconds") {
                model.playback.seek(by: -5)
            }
            .keyboardShortcut("j", modifiers: [])
            Button("Seek Forward 5 Seconds") {
                model.playback.seek(by: 5)
            }
            .keyboardShortcut("k", modifiers: [])
            Button("Increase Volume") {
                model.playback.volume = min(model.playback.volume + 0.05, 1)
            }
            .keyboardShortcut("u", modifiers: [])
            Button("Decrease Volume") {
                model.playback.volume = max(model.playback.volume - 0.05, 0)
            }
            .keyboardShortcut("d", modifiers: [])
        }
        .hidden()
        .accessibilityHidden(true)
    }

    // The footer owns these shortcuts in normal mode. Keep them available when it is absent.
    private var visualizerShortcuts: some View {
        Group {
            Button("Close visualizer") { isShowingVisualizer = false }
                .keyboardShortcut("v", modifiers: [])
            Button("Play or Pause", action: model.playback.togglePlayPause)
                .keyboardShortcut(.space, modifiers: [])
            Button("Previous Track", action: model.playback.previous)
                .keyboardShortcut("p", modifiers: [])
            Button("Next Track", action: model.playback.next)
                .keyboardShortcut("n", modifiers: [])
            Button("Focus current track") {
                if let track = model.playback.currentTrack { showTrack(track) }
            }
            .keyboardShortcut("f", modifiers: [])
            Button("Focus current artist") {
                if let track = model.playback.currentTrack { showArtist(track.artist) }
            }
            .keyboardShortcut("a", modifiers: [])
            // The View menu can open the queue while the visualizer covers the window.
            QueuePresentationReader(presentation: queuePresentation) { isShowingQueue in
                Color.clear.onChange(of: isShowingQueue.wrappedValue) { _, isShowing in
                    if isShowing { isShowingVisualizer = false }
                }
            }
        }
        .hidden()
        .accessibilityHidden(true)
    }

    private var navigationView: some View {
        NavigationSplitView {
            SidebarView(
                selection: selectedDestination,
                onSelect: selectDestination,
                currentPlaylistURN: currentPlaylistURN,
                currentStationURN: currentStationURN,
                playbackSource: model.queue.source,
                playback: model.playback,
                playlists: model.playlists,
                likes: model.likes,
                user: user,
                artworkLoader: model.artworkLoader,
                onPlayLikes: playLikes,
                onShuffleLikes: shuffleLikes,
                onSelectStation: { station in
                    isShowingVisualizer = false
                    if station.isStation {
                        guard currentStationURN != station.urn else { return }
                        showStation(station.urn, seedArtistName: station.displayTitle)
                    } else {
                        showPlaylist(.systemPlaylist(urn: station.urn, title: station.displayTitle))
                    }
                },
                onPlayStation: { station, shuffle in
                    let contents = try await model.station(urn: station.urn)
                    try Task.checkCancellation()
                    guard let track = shuffle ? contents.tracks.randomElement() : contents.tracks.first else {
                        throw SoundCloudError.api("This station has no playable tracks.")
                    }
                    if shuffle && !model.playback.isShuffleEnabled {
                        model.toggleShuffle()
                    }
                    await model.play(track, queue: TrackQueue(
                        source: station.isStation ? .station(station.urn) : .playlist(station.urn),
                        tracks: contents.tracks,
                        sourceTitle: contents.title ?? station.displayTitle
                    ))
                },
                onSelectPlaylist: showPlaylist,
                onPlayPlaylist: { playlist, contents, shuffle in
                    guard let track = shuffle
                        ? contents.tracks.randomElement() : contents.tracks.first else { return }
                    if shuffle && !model.playback.isShuffleEnabled {
                        model.toggleShuffle()
                    }
                    await model.play(track, queue: TrackQueue(
                        source: .playlist(playlist.urn),
                        tracks: contents.tracks,
                        nextPageURL: contents.nextPageURL, sourceTitle: contents.playlist.title
                    ))
                },
                onDeletePlaylist: removeDeletedPlaylist,
                onSelectProfile: showArtist,
                notificationBadge: model.notificationBadge,
                onSelectNotifications: showNotifications,
                onReselect: {
                    navigationHistories[destinationID] = NavigationHistory()
                    artistTabSelections.tabs[destinationID] = nil
                    if selectedDestination == .search { searchField.focusRequest = UUID() }
                },
                onSignOut: model.signOut
            )
                .modifier(SidebarFooterInset(footerHeight: footerHeight))
                .toolbar(removing: .sidebarToggle)
                .background(NonCollapsingSidebar())
                .navigationSplitViewColumnWidth(
                    min: 180,
                    ideal: 220,
                    max: 320
                )
        } detail: {
            // Inside the detail column, the queue runs the window's full height,
            // takes its width from the detail alone, and moves the detail's toolbar beside it.
            QueueInspector(
                presentation: queuePresentation,
                footerHeight: footerHeight,
                content: detailPage,
                queue: TrackQueueView(
                    model: model,
                    onSelectTrack: showTrack,
                    onSelectArtist: showArtist,
                    onSelectSource: showQueueSource
                )
            )
        }
        .background {
            Button("Open search", action: openSearch)
                .keyboardShortcut("/", modifiers: [])
                .hidden()
                .accessibilityHidden(true)
        }
    }

    private var detailPage: some View {
        selectedView
            // A page's minimum width must not push the sidebar off screen when the queue opens.
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .background(QueueToolbarSeparator())
            #if DEBUG
            .overlayPreferenceValue(TrackArtworkQueueDebugKey.self, alignment: .topTrailing) { queues in
                if let prefetcher = queues.last {
                    TrackArtworkQueueDebugOverlay(prefetcher: prefetcher)
                }
            }
            #endif
    }

    private func openDestination(_ destination: SidebarDestination) {
        isShowingVisualizer = false
        if selectedDestination == destination {
            navigationHistories[destination.id] = NavigationHistory()
            artistTabSelections.tabs[destination.id] = nil
        }
        selectDestination(destination)
    }

    private func openSearch() {
        navigationHistories[SidebarDestination.search.id] = NavigationHistory()
        artistTabSelections.tabs[SidebarDestination.search.id] = nil
        selectDestination(.search)
    }

    // Keep browser history as data. Rendering a native stack of all visited pages
    // makes layout and row updates grow with browsing depth, even when pages hide.
    // Top-level pages unmount too, so a page away from view costs nothing.
    // Only their scroll offsets stay behind, as do those of the routes in history.
    private var selectedView: some View {
        NavigationStack {
            CurrentNavigationPage(route: currentRoute) {
                rootView(selectedDestination ?? .feed)
                    .environment(\.rememberedScrollPosition, rootScrollPositions.position(for: destinationID))
                    .navigationTitle((selectedDestination ?? .feed).title)
            } destination: { route in
                routeView(route)
                    .environment(\.rememberedScrollPosition, path.last?.scrollPosition)
                    .environment(\.initialDetailArtworkRotation, initialDetailArtworkRotation)
                    .id(destinationID)
            }
            .backgroundPreferenceValue(DetailBackdropPreferenceKey.self) { source in
                if let source {
                    DetailBackdrop(source: source, model: model)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .ignoresSafeArea(edges: .top)
                }
            }
            .modifier(DetailWaveformOverlay(model: model, routeID: AnyHashable(currentRoute)))
            .modifier(DetailTrackHeadingOverlay(
                artworkLoader: model.artworkLoader, routeID: AnyHashable(currentRoute)
            ))
            .modifier(DetailPlayButtonOverlay(routeID: AnyHashable(currentRoute)))
            .modifier(DetailLikeButtonOverlay(routeID: AnyHashable(currentRoute)))
            .modifier(DetailSwapButtonOverlay(routeID: AnyHashable(currentRoute)))
            .modifier(NavigationPageActivity())
            .safeAreaPadding(.bottom, footerHeight)
            .mask { BottomFadeMask() }
            .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
            .modifier(NavigationPageViewport())
            .overlay {
                if searchFieldQuery != nil {
                    SearchSuggestionDropdown(
                        model: searchField,
                        artworkLoader: model.artworkLoader,
                        bottomInset: footerHeight,
                        actions: searchFieldActions
                    )
                }
            }
            .toolbar { navigationToolbar }
        }
    }

    private func searchPage(query: String, category: SearchCategory?) -> some View {
        ScrollbarReservedScrollView {
            SearchResultsView(
                query: query,
                category: category,
                model: model,
                onSelectTrack: showTrack,
                onSelectPlaylist: showPlaylist,
                onSelectArtist: showArtist,
                onSelectCategory: { push(.searchCategory(query, $0)) }
            )
            .remembersScrollPosition()
        }
        .background(alignment: .top) {
            RouteGradientBackdrop()
        }
    }

    @ViewBuilder
    private func routeView(_ route: Route) -> some View {
        switch route {
        case let .search(query):
            searchPage(query: query, category: nil).id(route)
        case let .searchCategory(query, category):
            searchPage(query: query, category: category).id(route)
        case let .tag(tag):
            ScrollView {
                SearchResultsView(
                    query: tag,
                    isTagSearch: true,
                    model: model,
                    onSelectTrack: showTrack,
                    onSelectPlaylist: showPlaylist,
                    onSelectArtist: showArtist
                )
                .scrollKeyNavigation()
                .remembersScrollPosition()
            }
            .background(alignment: .top) {
                RouteGradientBackdrop()
            }
            .id(route)
        case let .genre(genre):
            ScrollView {
                SearchResultsView(
                    query: genre,
                    isGenreSearch: true,
                    model: model,
                    onSelectTrack: showTrack,
                    onSelectPlaylist: showPlaylist,
                    onSelectArtist: showArtist
                )
                .scrollKeyNavigation()
                .remembersScrollPosition()
            }
            .background(alignment: .top) {
                RouteGradientBackdrop()
            }
            .id(route)
        case let .track(track):
            TrackDetailView(
                track: track,
                model: model,
                onSelectTrack: showTrack,
                onSelectArtist: showArtist,
                onSelectPlaylist: showPlaylist,
                onSelectRelatedTracks: { push(.relatedTracks($0)) },
                onSelectTrackPlaylists: { push(.trackPlaylists($0)) },
                onSelectStation: { urn, seedTrack in
                    push(.station(
                        urn,
                        seedTrack: seedTrack
                    ))
                }
            )
            .id(track.urn)
        case let .relatedTracks(track):
            RelatedTracksView(
                track: track, model: model,
                onSelectTrack: showTrack,
                onSelectArtist: showArtist
            )
            .id(route)
        case let .trackPlaylists(track):
            TrackPlaylistsView(
                track: track, model: model,
                onSelectTrack: showTrack,
                onSelectArtist: showArtist,
                onSelectPlaylist: showPlaylist
            )
            .id(route)
        case let .playlist(playlist):
            PlaylistDetailView(
                playlist: playlist,
                model: model,
                onSelectTrack: showTrack,
                onSelectArtist: showArtist,
                onDeletePlaylist: removeDeletedPlaylist,
                playlists: model.playlists,
                likes: model.likes
            )
            .id(playlist.urn)
        case let .station(urn, seedTrack, seedArtistName):
            StationDetailView(
                urn: urn,
                seedTrack: seedTrack,
                seedArtistName: seedArtistName,
                model: model,
                likes: model.likes,
                onSelectTrack: showTrack,
                onSelectArtist: showArtist
            )
            .id(urn)
        case let .artist(artist):
            ArtistDetailView(
                artist: artist,
                model: model,
                tabSelection: artistTabSelection(for: artist),
                onSelectTrack: showTrack,
                onSelectArtist: showArtist,
                onSelectPlaylist: showPlaylist,
                onSelectUsers: showArtistUsers,
                onSelectComments: showArtistComments,
                onSelectStation: showStation
            )
            .id(artist.permalinkURL)
        case let .artistUsers(artist, list):
            ArtistUsersView(
                artist: artist, list: list, model: model,
                onSelectArtist: showArtist
            )
            .id(route)
        case let .artistComments(artist):
            ArtistCommentsView(
                artist: artist, model: model,
                onSelectTrack: showTrack,
                onSelectArtist: showArtist
            )
            .id(route)
        case .notifications:
            NotificationsView(
                model: model,
                onSelectTrack: showTrack,
                onSelectPlaylist: showPlaylist,
                onSelectArtist: showArtist
            )
            .id(route)
        }
    }

    private func artistTabSelection(for artist: SoundCloudUser) -> ArtistTabSelection {
        let selection = artistTabSelections.selection(for: artist.permalinkURL, in: destinationID)
        // Tab changes do not update the navigation tree, so save them here.
        selection.onChange = { selectionStore.save(navigationSelection, for: user) }
        return selection
    }

    @ViewBuilder
    private func rootView(_ destination: SidebarDestination) -> some View {
        switch destination {
        case .feed:
            FeedView(
                model: model,
                onSelectPlaylist: showPlaylist,
                onSelectTrack: showTrack,
                onSelectArtist: showArtist,
                feed: model.feed
            )
        case .search:
            SearchView {
                SearchDiscover(
                    model: model,
                    onSelectPlaylist: { playlist in
                        if playlist.isStation {
                            showStation(playlist.urn, seedArtistName: playlist.title)
                        } else {
                            showPlaylist(playlist)
                        }
                    },
                    onSelectArtist: showArtist
                )
            }
        case .history:
            HistoryView(
                model: model,
                searchText: $historySearchText,
                onSelectTrack: showTrack,
                onSelectArtist: showArtist
            )
        case .liked:
            LikesView(
                user: user,
                searchText: $likesSearchText,
                likes: model.likes,
                playback: model.playback,
                analyzer: model.analyzer,
                artworkLoader: model.artworkLoader,
                appErrorMessage: model.errorMessage,
                onSelectArtist: showArtist,
                onSelectTrack: showTrack,
                onAddToQueue: model.addToQueue,
                onPlayTrack: model.playLikedTrack
            )
        }
    }

    // Only the current page contributes toolbar content.
    @ToolbarContentBuilder
    private var navigationToolbar: some ToolbarContent {
        // A control group is not a navigation item to the toolbar, which then puts it
        // on the trailing side. Separate buttons stay on the leading side, sharing a background.
        ToolbarItemGroup(placement: .navigation) {
            Button {
                _ = navigateBack()
            } label: {
                Label("Back", systemImage: "chevron.left")
                    .frame(width: 16, height: 16)
            }
            .disabled(path.isEmpty)
            .contentHelp("Go back")

            Button {
                _ = navigateForward()
            } label: {
                Label("Forward", systemImage: "chevron.right")
                    .frame(width: 16, height: 16)
            }
            .disabled(forwardPath.isEmpty)
            .contentHelp("Go forward")
        }
        if searchFieldQuery != nil {
            ToolbarItem(placement: .principal) {
                SearchField(
                    model: searchField,
                    suggest: { [model] in await model.searchSuggestions(for: $0) },
                    actions: searchFieldActions
                )
                .frame(width: 320)
            }
        }
    }

    private func push(_ route: Route) {
        forwardPath.removeAll()
        path.append(NavigationEntry(route: route))
    }

    private func search(_ query: String) {
        searchField.recentSearches = RecentSearchStore().record(query, for: user)
        guard currentRoute != .search(query) else { return }
        push(.search(query))
    }

    private func showTagSearch(_ tag: String) {
        guard !tag.isEmpty else { return }
        push(.tag(tag))
    }

    private func showGenreSearch(_ genre: String) {
        guard !genre.isEmpty else { return }
        push(.genre(genre))
    }

    private func showTrack(_ track: SoundCloudTrack) {
        isShowingVisualizer = false
        if case let .track(current) = currentRoute,
           current.urn == track.urn { return }
        push(.track(track))
    }

    private func playLikes() async {
        guard !Task.isCancelled,
              let track = model.playback.isShuffleEnabled
                ? model.likes.tracks.randomElement() : model.likes.tracks.first else { return }
        await model.playLikedTrack(track)
    }

    private func shuffleLikes() async {
        guard !Task.isCancelled, let track = model.likes.tracks.randomElement() else { return }
        if !model.playback.isShuffleEnabled {
            model.toggleShuffle()
        }
        await model.playLikedTrack(track)
    }

    private func showPlaylist(_ playlist: SoundCloudPlaylist) {
        if case let .playlist(current) = currentRoute,
           current.urn == playlist.urn { return }
        push(.playlist(playlist))
    }

    private func removeDeletedPlaylist(_ playlist: SoundCloudPlaylist) {
        // These pages use custom history, so SwiftUI's dismiss can close the window.
        // Remove all visits, including forward history, so deletion cannot be undone by navigation.
        navigationHistories = navigationHistories.mapValues { history in
            var history = history
            let isDeletedPlaylist: (NavigationEntry) -> Bool = { entry in
                guard case let .playlist(candidate) = entry.route else { return false }
                return candidate.urn == playlist.urn
            }
            history.path.removeAll(where: isDeletedPlaylist)
            history.forwardPath.removeAll(where: isDeletedPlaylist)
            return history
        }
    }

    private func showCurrentStation() {
        guard model.playback.currentTrack != nil else { return }
        switch model.queue.source {
        case let .station(urn):
            isShowingVisualizer = false
            if case let .station(currentURN, _, _) = currentRoute, currentURN == urn { return }
            showStation(urn, seedArtistName: model.queue.sourceTitle ?? "Station")
        default:
            isOpeningCurrentTrackStation = true
        }
    }

    private func showCurrentTrackStation() async {
        guard let track = model.playback.currentTrack else { return }
        await showTrackStation(track, requiresCurrentTrack: true)
    }

    private func showTrackStation(_ track: SoundCloudTrack, requiresCurrentTrack: Bool = false) async {
        let source = model.queue.source
        do {
            var seedTrack = track
            var urn = track.stationURN?.trimmingCharacters(in: .whitespacesAndNewlines)
            if urn?.isEmpty != false {
                seedTrack = try await model.trackDetails(for: track).track
                urn = seedTrack.stationURN?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            try Task.checkCancellation()
            if requiresCurrentTrack {
                guard model.playback.currentTrack?.urn == track.urn,
                      model.queue.source == source else { return }
            }
            guard let urn, !urn.isEmpty else {
                stationErrorMessage = "No station is available for this track."
                return
            }
            isShowingVisualizer = false
            if case let .station(currentURN, _, _) = currentRoute, currentURN == urn { return }
            push(.station(urn, seedTrack: seedTrack))
        } catch {
            guard !Task.isCancelled else { return }
            if requiresCurrentTrack {
                guard model.playback.currentTrack?.urn == track.urn,
                      model.queue.source == source else { return }
            }
            stationErrorMessage = error.localizedDescription
        }
    }

    private func showArtistStation(_ artist: SoundCloudUser) async {
        do {
            var user = artist
            var urn = user.stationURN?.trimmingCharacters(in: .whitespacesAndNewlines)
            if urn?.isEmpty != false {
                user = try await model.artistDetails(for: artist).user
                urn = user.stationURN?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            try Task.checkCancellation()
            guard let urn, !urn.isEmpty else {
                stationErrorMessage = "No station is available for this artist."
                return
            }
            isShowingVisualizer = false
            if case let .station(currentURN, _, _) = currentRoute, currentURN == urn { return }
            showStation(urn, seedArtistName: user.username)
        } catch is CancellationError {
        } catch {
            stationErrorMessage = error.localizedDescription
        }
    }

    private func showQueueSource() {
        let queue = model.queue
        switch queue.source {
        case .single:
            return
        case .feed:
            openDestination(.feed)
        case .likes:
            openDestination(.liked)
        case .history:
            openDestination(.history)
        case let .search(query):
            showQueueSourceRoute(.search(query))
        case let .genre(genre):
            showQueueSourceRoute(.genre(genre))
        case let .tag(tag):
            showQueueSourceRoute(.tag(tag))
        case let .playlist(urn):
            let title = model.queuePlaylist?.title ?? "Playlist"
            Task {
                if let playlist = await model.playlistDetails(urn: urn, title: title) {
                    showPlaylist(playlist)
                }
            }
        case let .station(urn):
            if case let .station(currentURN, _, _) = currentRoute, currentURN == urn { return }
            showStation(urn, seedArtistName: queue.sourceTitle ?? "Station")
        case .related:
            if let track = queue.sourceTrack { showQueueSourceRoute(.relatedTracks(track)) }
        case .artist:
            showQueueSourceArtist(queue.sourceArtist, tab: .tracks)
        case .artistReposts:
            showQueueSourceArtist(queue.sourceArtist, tab: .reposts)
        case .artistLikes:
            showQueueSourceArtist(queue.sourceArtist, tab: .likes)
        }
    }

    private func showQueueSourceRoute(_ route: Route) {
        guard currentRoute != route else { return }
        push(route)
    }

    private func showQueueSourceArtist(_ artist: SoundCloudUser?, tab: ArtistContentTab) {
        guard let artist else { return }
        artistTabSelection(for: artist).tab = tab
        showArtist(artist)
    }

    private func showStation(_ urn: String, seedArtistName: String) {
        push(.station(urn, seedArtistName: seedArtistName))
    }

    private func showArtist(_ artist: SoundCloudUser) {
        isShowingVisualizer = false
        if case let .artist(current) = currentRoute,
           current.permalinkURL == artist.permalinkURL { return }
        push(.artist(artist))
    }

    private func showArtistUsers(_ artist: SoundCloudUser, list: ArtistUserList) {
        push(.artistUsers(artist, list))
    }

    private func showArtistComments(_ artist: SoundCloudUser) {
        push(.artistComments(artist))
    }

    private func showNotifications() {
        isShowingVisualizer = false
        guard currentRoute != .notifications else { return }
        push(.notifications)
    }

    private func navigateBack() -> Bool {
        if isShowingVisualizer {
            isShowingVisualizer = false
            return true
        }

        guard let entry = path.popLast() else {
            return false
        }

        forwardPath.append(entry)
        if selectedDestination == .search, path.isEmpty {
            searchField.focusRequest = UUID()
        }
        return true
    }

    private func navigateForward() -> Bool {
        guard let entry = forwardPath.popLast() else {
            return false
        }

        path.append(entry)
        return true
    }

    // Pass the selection as a value. SwiftUI cannot compare a computed Binding,
    // so it would invalidate the sidebar on unrelated graph updates such as scrolling.
    private func selectDestination(_ destination: SidebarDestination) {
        if destination == .search,
           navigationHistories[destination.id, default: NavigationHistory()].path.isEmpty {
            searchField.focusRequest = UUID()
        }
        initialDetailArtworkRotation = nil
        selectedDestination = destination
    }

}

/// Fades scrolling content out as it passes behind the footer's glass.
private struct BottomFadeMask: View {
    var ignoredEdges: Edge.Set = [.top, .leading, .trailing]

    var body: some View {
        VStack(spacing: 0) {
            Color.black
            LinearGradient(
                colors: [.black, .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 100)
        }
        // Preserve artwork that extends behind the toolbar and sidebar.
        .ignoresSafeArea(edges: ignoredEdges)
    }
}

/// Ends the sidebar's scrollbar and last row at the footer's glass.
private struct SidebarFooterInset: ViewModifier {
    let footerHeight: CGFloat
    // macOS 26 floats the sidebar above the window's bottom edge. macOS 27 runs it to the edge.
    @State private var gapBelowSidebar: CGFloat = 0

    func body(content: Content) -> some View {
        content
            // Stop at the glass, not at the 8pt margin above it.
            .safeAreaPadding(.bottom, max(0, footerHeight - 8 - gapBelowSidebar))
            .background(WindowBottomGapReader { gapBelowSidebar = $0 })
    }
}

/// Reports how far its bottom edge sits above the window's bottom edge.
private struct WindowBottomGapReader: NSViewRepresentable {
    let onChange: (CGFloat) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: ReaderView, context: Context) {
        nsView.onChange = onChange
    }

    final class ReaderView: NSView {
        var onChange: ((CGFloat) -> Void)?
        private var gap: CGFloat = 0

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            report()
        }

        override func layout() {
            super.layout()
            report()
        }

        private func report() {
            guard window != nil else { return }
            let newGap = convert(bounds, to: nil).minY
            guard newGap != gap else { return }
            gap = newGap
            // Layout can run inside a SwiftUI update, where state changes are dropped.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.onChange?(self.gap)
            }
        }
    }
}

private struct NavigationPageActivity: ViewModifier {
    @Environment(\.contentAnimationsPaused) private var animationsPaused
    @State private var isVisible = false

    func body(content: Content) -> some View {
        content
            .environment(\.contentAnimationsPaused, animationsPaused || !isVisible)
            .onAppear { isVisible = true }
            .onDisappear { isVisible = false }
    }
}

private struct QueueBlurModifier: AnimatableModifier {
    var radius: CGFloat

    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    func body(content: Content) -> some View {
        content.blur(radius: max(0, radius))
    }
}

// Pages behind the visualizer retain their state without running continuous animation timelines.
extension EnvironmentValues {
    @Entry var contentAnimationsPaused = false
}

// Observe track availability here, outside the navigation view's body.
private struct CurrentStationShortcut: View {
    let playback: PlaybackController
    let isOpeningStation: Bool
    let action: () -> Void

    var body: some View {
        Button("Open Active Station or Current Track Station", action: action)
            .keyboardShortcut("s", modifiers: [])
            .disabled(playback.currentTrack == nil || isOpeningStation)
            .hidden()
            .accessibilityHidden(true)
    }
}

// Preserve tab choices across navigation without invalidating the navigation tree.
private final class ArtistTabSelections {
    var tabs: [SidebarDestination.ID: [URL: ArtistTabSelection]] = [:]

    func selection(for artistURL: URL, in historyID: SidebarDestination.ID) -> ArtistTabSelection {
        if let selection = tabs[historyID]?[artistURL] { return selection }
        let selection = ArtistTabSelection()
        tabs[historyID, default: [:]][artistURL] = selection
        return selection
    }
}

// Scrolling writes these often, so keep them outside the navigation view's state.
private final class RootScrollPositions {
    private var positions: [SidebarDestination.ID: RememberedScrollPosition] = [:]

    func position(for id: SidebarDestination.ID) -> RememberedScrollPosition {
        if let position = positions[id] { return position }
        let position = RememberedScrollPosition()
        positions[id] = position
        return position
    }
}

/// Docks the queue beside the content, which narrows to make room, so it can stay open.
/// Only this view observes visibility, so toggling the queue leaves the navigation body alone.
private struct QueueInspector<Content: View, Queue: View>: View {
    @Bindable var presentation: QueuePresentation
    let footerHeight: CGFloat
    let content: Content
    // Constructed by the parent, so visibility changes reuse the same content.
    let queue: Queue

    var body: some View {
        content
            .inspector(isPresented: $presentation.isVisible) {
                queue
                    // Run the queue to the window's top, beside the toolbar.
                    .ignoresSafeArea(.container, edges: .top)
                    // Inset the list's content to the footer's glass; rows still scroll beneath it.
                    .safeAreaPadding(.bottom, max(0, footerHeight - 8))
                    // Reaching past the column's sides would cancel the content's own fade.
                    .mask { BottomFadeMask(ignoredEdges: .top) }
                    .onGeometryChange(for: CGFloat.self, of: \.size.width) { presentation.saveWidth($0) }
                    .inspectorColumnWidth(
                        min: QueuePresentation.widthRange.lowerBound,
                        ideal: presentation.initialWidth,
                        max: QueuePresentation.widthRange.upperBound
                    )
            }
    }
}
