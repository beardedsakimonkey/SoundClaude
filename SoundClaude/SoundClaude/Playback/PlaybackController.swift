import AVFoundation
import Foundation
@preconcurrency import MediaPlayer
import Observation

private struct RemoteCommandTarget: @unchecked Sendable {
    let command: MPRemoteCommand
    let target: Any
}

struct SavedPlayback: Codable {
    let track: SoundCloudTrack
    let position: Double
    var isLiked: Bool? = nil
}

@MainActor
@Observable
final class PlaybackController {
    enum RepeatMode: String {
        case off, all, one

        var label: String {
            switch self {
            case .off: "Off"
            case .all: "Repeat all"
            case .one: "Repeat one"
            }
        }

        var nextAction: String {
            switch self {
            case .off: "Repeat all tracks"
            case .all: "Repeat current track"
            case .one: "Turn repeat off"
            }
        }
    }

    private(set) var repeatMode: RepeatMode = .off {
        didSet {
            defaults.set(repeatMode.rawValue, forKey: SettingsKey.repeatMode)
        }
    }
    enum TrackChangeDirection {
        case forward, backward
    }

    private(set) var trackChangeDirection: TrackChangeDirection = .forward

    struct PlayheadJump: Equatable {
        let id = UUID()
        let fromTime: Double
    }

    /// Set by discrete jumps (previous restarting the track, number keys),
    /// so waveforms can sweep the playhead instead of snapping.
    private(set) var lastPlayheadJump: PlayheadJump?

    private(set) var currentTrack: SoundCloudTrack? {
        didSet { updateCurrentTrackSelection() }
    }

    // A separate key path per URN prevents a selection change from invalidating
    // every track view. Keep the backing value outside automatic observation.
    @ObservationIgnored private let selectionObservation = ObservationRegistrar()
    @ObservationIgnored private var selectedTrackURN: String?

    subscript(isCurrentTrack urn: String) -> Bool {
        selectionObservation.access(self, keyPath: \.[isCurrentTrack: urn])
        return selectedTrackURN == urn
    }

    private func updateCurrentTrackSelection() {
        let urn = currentTrack?.urn
        guard selectedTrackURN != urn else { return }
        lastPlayheadJump = nil
        let changedURNs = [selectedTrackURN, urn].compactMap { $0 }
        for changedURN in changedURNs {
            selectionObservation.willSet(self, keyPath: \.[isCurrentTrack: changedURN])
        }
        selectedTrackURN = urn
        for changedURN in changedURNs {
            selectionObservation.didSet(self, keyPath: \.[isCurrentTrack: changedURN])
        }
    }

    private(set) var sessionToRestore: SavedPlayback?
    private(set) var isPlaying = false {
        didSet { updateIsPlaybackActive() }
    }
    private(set) var isLoading = false
    private var isWaitingForPlayback = false

    var isBuffering: Bool {
        currentTrack != nil && errorMessage == nil && !isLoading
            && (isSeekInProgress || (shouldPlayWhenReady && isWaitingForPlayback))
    }
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var errorMessage: String?
    private(set) var isShuffleEnabled = false {
        didSet {
            defaults.set(isShuffleEnabled, forKey: SettingsKey.isShuffleEnabled)
        }
    }
    var volume: Float = 1 {
        didSet {
            player.volume = volume
            volumeDefaults.set(volume, forKey: SettingsKey.volume)
        }
    }
    var isMuted = false {
        didSet {
            player.isMuted = isMuted
            volumeDefaults.set(isMuted, forKey: SettingsKey.isMuted)
        }
    }

    private(set) var playbackRate: Float = 1

    var speedAffectsPitch = true {
        didSet {
            guard speedAffectsPitch != oldValue else { return }
            defaults.set(speedAffectsPitch, forKey: SettingsKey.speedAffectsPitch)
            applySpeed()
        }
    }

    private var pitchAlgorithm: AVAudioTimePitchAlgorithm {
        speedAffectsPitch ? .varispeed : .spectral
    }

    func setPlaybackRate(_ rate: Float) {
        guard rate.isFinite else { return }
        // Snap to semitones, so varispeed lands on musical intervals.
        let semitones = min(max((12 * log2(rate)).rounded(), -12), 12)
        playbackRate = Float(pow(2.0, Double(semitones) / 12))
        defaults.set(playbackRate, forKey: SettingsKey.playbackRate)
        applySpeed()
    }

    private func configureSpeed(for player: AVPlayer) {
        player.defaultRate = playbackRate
        player.currentItem?.audioTimePitchAlgorithm = pitchAlgorithm
    }

    private func applySpeed() {
        configureSpeed(for: player)
        for slot in preparations.keys {
            guard let prepared = preparations[slot]?.player else { continue }
            prepared.cancelPendingPrerolls()
            preparations[slot]?.isPrerolled = false
            configureSpeed(for: prepared)
        }
        canStartImmediately = false
        // Respect pause, loading, and pending seeks when changing speed.
        playIfReady()
        updateNowPlayingInfo()
    }

    private enum SettingsKey {
        static let playbackRate = "playback.rate"
        static let speedAffectsPitch = "playback.speedAffectsPitch"
        static let volume = "playback.volume"
        static let isMuted = "playback.isMuted"
        static let isShuffleEnabled = "playback.isShuffleEnabled"
        static let repeatMode = "playback.repeatMode"
        static let session = "playback.session"
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let volumeDefaults: UserDefaults
    @ObservationIgnored private let sessionDefaults: UserDefaults
    @ObservationIgnored private let makePrefetchPlayer: @MainActor (URL) -> AVPlayer
    @ObservationIgnored private(set) var player: AVPlayer
    @ObservationIgnored var onNeedsSource: ((SoundCloudTrack, UUID) -> Void)?
    @ObservationIgnored var onReadyToPlay: (() -> Void)?
    @ObservationIgnored var onTrackStarted: ((SoundCloudTrack) -> Void)?
    @ObservationIgnored var isTrackLiked: ((SoundCloudTrack) -> Bool)?
    @ObservationIgnored private var hasNotifiedTrackStarted = false
    @ObservationIgnored var onTrackEnded: (() -> Void)?
    @ObservationIgnored var onNext: (() -> Void)?
    @ObservationIgnored var onPrevious: (() -> Void)?

    @ObservationIgnored private var itemStatusObservation: NSKeyValueObservation?
    @ObservationIgnored private var playerStatusObservation: NSKeyValueObservation?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var seekTarget: Double?
    @ObservationIgnored private var seekFraction: Double?
    private var isSeekInProgress = false
    @ObservationIgnored private var loadingRequestID: UUID?
    private struct Preparation {
        let id: UUID
        let track: SoundCloudTrack
        let position: Double
        let task: Task<AVPlayer, Error>
        var player: AVPlayer?
        var isPrerolled = false
        var statusObservation: NSKeyValueObservation?
    }

    /// Standby players are kept per purpose so browsing never evicts the next queue track.
    enum PrefetchSlot {
        /// The next queue track, or the saved track before playback resumes.
        case next
        /// The track whose detail page is open.
        case viewed
    }

    @ObservationIgnored private var restoredPrefetchTask: Task<Void, Never>?
    @ObservationIgnored private var preparations: [PrefetchSlot: Preparation] = [:]
    @ObservationIgnored private var loadingPreparation: Preparation?
    @ObservationIgnored private var canStartImmediately = false
    private var shouldPlayWhenReady = false {
        didSet { updateIsPlaybackActive() }
    }
    @ObservationIgnored private var hasNotifiedReady = false
    @ObservationIgnored private var lastSaveTime = Date.distantPast
    private let remoteCommandCenter = MPRemoteCommandCenter.shared()
    @ObservationIgnored private var remoteCommandTargets: [RemoteCommandTarget] = []

    init(
        defaults: UserDefaults = .standard,
        sessionDefaults: UserDefaults? = nil,
        volumeDefaults: UserDefaults? = nil,
        makePrefetchPlayer: @escaping @MainActor (URL) -> AVPlayer = { AVPlayer(url: $0) }
    ) {
        self.defaults = defaults
        let volumeDefaults = volumeDefaults ?? defaults
        self.volumeDefaults = volumeDefaults
        // Migrate before registering defaults so saved values take precedence.
        if volumeDefaults !== defaults {
            for key in [SettingsKey.volume, SettingsKey.isMuted] {
                if volumeDefaults.object(forKey: key) == nil,
                   let value = defaults.object(forKey: key) {
                    volumeDefaults.set(value, forKey: key)
                }
                defaults.removeObject(forKey: key)
            }
        }
        volumeDefaults.register(defaults: [
            SettingsKey.volume: Float(1),
            SettingsKey.isMuted: false,
        ])
        self.sessionDefaults = sessionDefaults ?? defaults
        self.makePrefetchPlayer = makePrefetchPlayer
        defaults.register(defaults: [
            SettingsKey.playbackRate: Float(1),
            SettingsKey.speedAffectsPitch: true,
            SettingsKey.isShuffleEnabled: false,
        ])
        let savedVolume = volumeDefaults.float(forKey: SettingsKey.volume)
        volume = savedVolume.isFinite ? min(max(savedVolume, 0), 1) : 1
        isMuted = volumeDefaults.bool(forKey: SettingsKey.isMuted)
        isShuffleEnabled = defaults.bool(forKey: SettingsKey.isShuffleEnabled)
        repeatMode = RepeatMode(rawValue: defaults.string(forKey: SettingsKey.repeatMode) ?? "") ?? .off
        let savedRate = defaults.float(forKey: SettingsKey.playbackRate)
        playbackRate = savedRate.isFinite ? min(max(savedRate, 0.5), 2) : 1
        speedAffectsPitch = defaults.bool(forKey: SettingsKey.speedAffectsPitch)
        player = AVPlayer()
        configureSpeed(for: player)
        player.automaticallyWaitsToMinimizeStalling = true
        player.volume = volume
        player.isMuted = isMuted
        player.preventsDisplaySleepDuringVideoPlayback = false
        // Publish saved metadata before the first view, without starting audio.
        if let session = savedSession {
            sessionToRestore = session
            currentTrack = session.track
            duration = Double(session.track.durationMilliseconds) / 1_000
            currentTime = duration > 0 ? min(session.position, duration) : session.position
        }
        updateCurrentTrackSelection()
        observePlayer()
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor [weak self] in
                guard let self,
                      notification.object as? AVPlayerItem === player.currentItem else {
                    return
                }
                if repeatMode == .one {
                    seek(to: 0)
                    play()
                } else {
                    shouldPlayWhenReady = false
                    isPlaying = false
                    saveSession()
                    updateNowPlayingInfo()
                    onTrackEnded?()
                }
            }
        }
        configureRemoteCommands()
        updateRemoteCommandAvailability()
    }

    deinit {
        restoredPrefetchTask?.cancel()
        for preparation in preparations.values {
            preparation.task.cancel()
            preparation.statusObservation?.invalidate()
        }
        loadingPreparation?.task.cancel()
        itemStatusObservation?.invalidate()
        playerStatusObservation?.invalidate()
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        for target in remoteCommandTargets {
            target.command.removeTarget(target.target)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    private func observePlayer() {
        playerStatusObservation = player.observe(
            \.timeControlStatus,
            options: [.initial, .new]
        ) { [weak self] player, _ in
            Task { @MainActor [weak self] in
                guard let self, self.player === player else { return }
                isPlaying = player.timeControlStatus == .playing
                if isPlaying, !isLoading, !hasNotifiedTrackStarted,
                   let track = currentTrack, player.currentItem?.status == .readyToPlay {
                    hasNotifiedTrackStarted = true
                    onTrackStarted?(track)
                }
                isWaitingForPlayback = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                updateNowPlayingInfo()
            }
        }
        let observedPlayer = player
        timeObserver = observedPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self, weak observedPlayer] time in
            let seconds = time.seconds
            Task { @MainActor [weak self, weak observedPlayer] in
                guard let self, let observedPlayer, player === observedPlayer else { return }
                if seekTarget == nil, let item = player.currentItem, item.status != .failed {
                    currentTime = seconds.isFinite ? seconds : 0
                }
                let itemDuration = player.currentItem?.duration.seconds ?? 0
                let updatedDuration = itemDuration.isFinite && itemDuration > 0
                    ? itemDuration : duration
                if duration != updatedDuration {
                    duration = updatedDuration
                }
                if seekFraction != nil {
                    seekIfNeeded()
                }
                if Date().timeIntervalSince(lastSaveTime) >= 5 {
                    saveSession()
                }
            }
        }
    }

    private func replacePlayer(with prepared: AVPlayer) {
        playerStatusObservation?.invalidate()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        player.replaceCurrentItem(with: nil)
        player = prepared
        configureSpeed(for: player)
        player.automaticallyWaitsToMinimizeStalling = true
        isWaitingForPlayback = false
        player.cancelPendingPrerolls()
        player.currentItem?.cancelPendingSeeks()
        player.volume = volume
        player.isMuted = isMuted
        player.preventsDisplaySleepDuringVideoPlayback = false
        observePlayer()
    }

    var savedSession: SavedPlayback? {
        guard let data = sessionDefaults.data(forKey: SettingsKey.session),
              let session = try? JSONDecoder().decode(SavedPlayback.self, from: data),
              session.position.isFinite, session.position >= 0 else { return nil }
        return session
    }

    /// The saved like state only covers launch, until the like library is available.
    func discardRestoredLikeState() {
        sessionToRestore?.isLiked = nil
    }

    func saveSession() {
        guard let track = currentTrack,
              player.currentItem?.status != .failed else { return }
        // Use the observer's position instead of a blocking player-clock read.
        // Pending seeks retain their exact requested position.
        let seconds = seekTarget ?? currentTime
        let position = seconds.isFinite ? max(seconds, 0) : currentTime
        let session = SavedPlayback(
            track: track, position: position,
            isLiked: sessionToRestore?.isLiked ?? isTrackLiked?(track)
        )
        guard let data = try? JSONEncoder().encode(session) else { return }
        sessionDefaults.set(data, forKey: SettingsKey.session)
        lastSaveTime = Date()
    }

    func resetSession(preservingPlayback: Bool = true) {
        if preservingPlayback { saveSession() }
        let session = preservingPlayback ? savedSession : nil
        restoredPrefetchTask?.cancel()
        restoredPrefetchTask = nil
        pause()
        discardPreparation(in: .next)
        discardPreparation(in: .viewed)
        loadingPreparation?.task.cancel()
        loadingPreparation = nil
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        loadingRequestID = nil
        canStartImmediately = false
        player.replaceCurrentItem(with: nil)
        currentTrack = session?.track
        sessionToRestore = session
        currentTime = session?.position ?? 0
        duration = Double(session?.track.durationMilliseconds ?? 0) / 1_000
        seekTarget = nil
        seekFraction = nil
        isSeekInProgress = false
        isLoading = false
        isPlaying = false
        isWaitingForPlayback = false
        errorMessage = nil
        if session == nil {
            sessionDefaults.removeObject(forKey: SettingsKey.session)
        }
        updateNowPlayingInfo()
        updateRemoteCommandAvailability()
    }

    @discardableResult
    func beginLoading(
        track: SoundCloudTrack,
        position: Double = 0,
        autoplay: Bool = true,
        direction: TrackChangeDirection = .forward
    ) -> UUID {
        restoredPrefetchTask?.cancel()
        restoredPrefetchTask = nil
        sessionToRestore = nil
        pause()
        canStartImmediately = false
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        loadingPreparation?.task.cancel()
        loadingPreparation = nil
        if let slot = [PrefetchSlot.next, .viewed].first(where: { slot in
            preparations[slot].map { isUsable($0, for: track) } ?? false
        }), var preparation = preparations.removeValue(forKey: slot) {
            preparation.statusObservation?.invalidate()
            preparation.statusObservation = nil
            loadingPreparation = preparation
        }
        // The queue's following track changes with the selection. A viewed
        // track stays prepared while its page remains open.
        discardPreparation(in: .next)
        player.replaceCurrentItem(with: nil)
        let requestID = UUID()
        loadingRequestID = requestID
        seekTarget = nil
        seekFraction = nil
        isSeekInProgress = false
        hasNotifiedReady = false
        hasNotifiedTrackStarted = false
        errorMessage = nil
        trackChangeDirection = direction
        currentTrack = track
        duration = Double(track.durationMilliseconds) / 1_000
        let safePosition = position.isFinite ? max(position, 0) : 0
        currentTime = duration > 0 ? min(safePosition, duration) : safePosition
        seekTarget = currentTime
        shouldPlayWhenReady = autoplay
        isLoading = true
        isPlaying = false
        isWaitingForPlayback = false
        updateNowPlayingInfo(elapsedTime: currentTime)
        saveSession()
        updateRemoteCommandAvailability()
        if let preparation = loadingPreparation, let prepared = preparation.player {
            loadingPreparation = nil
            load(prepared: prepared, requestID: requestID, isPrerolled: preparation.isPrerolled,
                 preparedPosition: preparation.position)
        }
        return requestID
    }

    /// Delay audio work until startup is complete. Play can consume the same preparation.
    func scheduleRestoredPrefetch(
        delay: Duration = .seconds(1),
        resolve: @escaping @MainActor (SoundCloudTrack) async throws -> PlaybackSource
    ) {
        restoredPrefetchTask?.cancel()
        guard sessionToRestore != nil else { return }
        restoredPrefetchTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, !Task.isCancelled, sessionToRestore != nil,
                  let track = currentTrack else { return }
            prefetch(track, position: currentTime) { try await resolve(track) }
            restoredPrefetchTask = nil
        }
    }

    /// Prepare one silent standby player per slot, then reuse it when its track is selected.
    func prefetch(
        _ track: SoundCloudTrack?,
        position: Double = 0,
        slot: PrefetchSlot = .next,
        resolve: @escaping @MainActor () async throws -> PlaybackSource
    ) {
        if let track, let existing = preparations[slot], isUsable(existing, for: track) { return }
        discardPreparation(in: slot)
        guard let track else { return }
        let id = UUID()
        let makePlayer = makePrefetchPlayer
        let task = Task { @MainActor [weak self] in
            let source = try await resolve()
            try Task.checkCancellation()
            let prepared = makePlayer(source.url)
            prepared.isMuted = true
            prepared.preventsDisplaySleepDuringVideoPlayback = false
            if let self, preparations[slot]?.id == id {
                preparations[slot]?.player = prepared
                configureSpeed(for: prepared)
                prepareBuffer(for: prepared, id: id, slot: slot)
            }
            return prepared
        }
        preparations[slot] = Preparation(id: id, track: track, position: position, task: task)
    }

    /// Release a slot's standby player, unless it now holds a different track.
    func discardPrefetch(of track: SoundCloudTrack, in slot: PrefetchSlot) {
        guard let preparation = preparations[slot], matches(preparation, track: track) else { return }
        discardPreparation(in: slot)
    }

    /// Share an unfinished resolution with Next; failures fall back to a fresh request.
    func loadPrefetched(requestID: UUID) async -> Bool {
        guard loadingRequestID == requestID else { return true }
        guard let preparation = loadingPreparation else { return false }
        defer {
            if loadingPreparation?.id == preparation.id { loadingPreparation = nil }
        }
        do {
            let prepared = try await preparation.task.value
            guard !Task.isCancelled, loadingRequestID == requestID else { return true }
            guard prepared.currentItem?.status != .failed else { return false }
            load(prepared: prepared, requestID: requestID)
            return true
        } catch {
            return Task.isCancelled || loadingRequestID != requestID
        }
    }

    private func matches(_ preparation: Preparation, track: SoundCloudTrack) -> Bool {
        preparation.track.urn == track.urn
            && preparation.track.secretToken == track.secretToken
    }

    private func isUsable(_ preparation: Preparation, for track: SoundCloudTrack) -> Bool {
        matches(preparation, track: track) && preparation.player?.currentItem?.status != .failed
    }

    private func discardPreparation(in slot: PrefetchSlot) {
        guard let preparation = preparations.removeValue(forKey: slot) else { return }
        preparation.statusObservation?.invalidate()
        preparation.task.cancel()
        preparation.player?.cancelPendingPrerolls()
        preparation.player?.replaceCurrentItem(with: nil)
    }

    private func prepareBuffer(for prepared: AVPlayer, id: UUID, slot: PrefetchSlot) {
        preparations[slot]?.statusObservation = prepared.currentItem?.observe(
            \.status, options: [.initial, .new]
        ) { [weak self, weak prepared] _, _ in
            Task { @MainActor [weak self, weak prepared] in
                guard let self, let prepared, preparations[slot]?.id == id,
                      prepared.currentItem?.status == .readyToPlay else { return }
                preparations[slot]?.statusObservation?.invalidate()
                preparations[slot]?.statusObservation = nil
                if let position = preparations[slot]?.position, position > 0 {
                    let finished = await prepared.seek(
                        to: CMTime(seconds: position, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero
                    )
                    guard finished, preparations[slot]?.id == id else { return }
                }
                prepared.preroll(atRate: playbackRate) { [weak self] finished in
                    Task { @MainActor [weak self] in
                        guard let self, preparations[slot]?.id == id else { return }
                        preparations[slot]?.isPrerolled = finished
                    }
                }
            }
        }
    }

    private func load(
        prepared: AVPlayer, requestID: UUID, isPrerolled: Bool = false,
        preparedPosition: Double = 0
    ) {
        guard loadingRequestID == requestID, let item = prepared.currentItem else { return }
        replacePlayer(with: prepared)
        // Preserve a completed preroll at the requested resume position.
        // If the user sought elsewhere, use the normal seek path instead.
        if seekFraction == nil, seekTarget == preparedPosition,
           preparedPosition == 0 || isPrerolled {
            seekTarget = nil
            canStartImmediately = isPrerolled
        }
        load(item: item, requestID: requestID)
    }

    func load(source: PlaybackSource, requestID: UUID) {
        guard loadingRequestID == requestID else { return }
        load(item: AVPlayerItem(url: source.url), requestID: requestID)
    }

    private func load(item: AVPlayerItem, requestID: UUID) {
        guard loadingRequestID == requestID else { return }
        loadingRequestID = nil
        item.audioTimePitchAlgorithm = pitchAlgorithm
        if player.currentItem !== item {
            player.replaceCurrentItem(with: item)
        }
        saveSession()
        updateRemoteCommandAvailability()
        itemStatusObservation = item.observe(
            \.status,
            options: [.new]
        ) { [weak self, weak item] _, _ in
            Task { @MainActor [weak self, weak item] in
                guard let self, let item else { return }
                updateItemStatus(item)
            }
        }
        // A prepared item can already be ready. Avoid a loading flash while
        // waiting for an asynchronous observation callback.
        updateItemStatus(item)
    }

    private func updateItemStatus(_ item: AVPlayerItem) {
        guard item === player.currentItem else { return }
        switch item.status {
        case .readyToPlay:
            isLoading = false
            seekIfNeeded()
            playIfReady()
        case .failed:
            isLoading = false
            shouldPlayWhenReady = false
            errorMessage = item.error?.localizedDescription
                ?? "The track could not be played."
        case .unknown:
            break
        @unknown default:
            break
        }
    }

    func failLoading(requestID: UUID, message: String? = nil) {
        guard loadingRequestID == requestID else { return }
        loadingRequestID = nil
        isLoading = false
        shouldPlayWhenReady = false
        errorMessage = message
        saveSession()
        updateNowPlayingInfo(elapsedTime: currentTime)
    }

    // Keep transport controls stable while playback loads, seeks, or buffers.
    // Stored so seeks, which briefly pause the player, do not notify readers.
    private(set) var isPlaybackActive = false

    private func updateIsPlaybackActive() {
        let isActive = isPlaying || shouldPlayWhenReady
        if isPlaybackActive != isActive { isPlaybackActive = isActive }
    }

    func togglePlayPause() {
        if isPlaybackActive {
            pause()
        } else {
            play()
        }
    }

    @objc func play() {
        if sessionToRestore != nil, let track = currentTrack, let onNeedsSource {
            let fraction = seekFraction
            let request = beginLoading(track: track, position: currentTime)
            if let fraction { seek(toFraction: fraction) }
            onNeedsSource(track, request)
            return
        }
        guard isLoading || player.currentItem != nil else { return }
        shouldPlayWhenReady = true
        saveSession()
        playIfReady()
    }

    private func playIfReady() {
        guard shouldPlayWhenReady, seekTarget == nil, !isSeekInProgress,
              player.currentItem?.status == .readyToPlay else { return }
        if canStartImmediately {
            // Preroll already filled the initial buffer. Avoid another stall-
            // avoidance wait on Next, but retain normal recovery after a stall.
            canStartImmediately = false
            player.playImmediately(atRate: playbackRate)
        } else {
            player.play()
        }
        if !hasNotifiedReady {
            hasNotifiedReady = true
            onReadyToPlay?()
        }
    }

    @objc func pause() {
        shouldPlayWhenReady = false
        player.pause()
        saveSession()
    }

    func seek(to seconds: Double) {
        seek(to: seconds, fraction: nil)
    }

    /// Resolve waveform positions against the playable stream, including previews.
    func seek(toFraction fraction: Double) {
        guard fraction.isFinite else { return }
        let fraction = min(max(fraction, 0), 1)
        seek(to: fraction * duration, fraction: fraction)
    }

    private func seek(to seconds: Double, fraction: Double?) {
        guard seconds.isFinite,
              currentTrack != nil,
              sessionToRestore != nil || isLoading || player.currentItem != nil,
              player.currentItem?.status != .failed else { return }
        canStartImmediately = false
        let upperBound = duration > 0 ? duration : seconds
        let target = min(max(seconds, 0), upperBound)
        seekTarget = target
        seekFraction = fraction
        currentTime = target
        updateNowPlayingInfo(elapsedTime: target)
        saveSession()
        seekIfNeeded()
    }

    func seek(by offset: Double) {
        seek(to: currentTime + offset)
    }

    func toggleMute() {
        isMuted.toggle()
    }

    func toggleShuffle() {
        isShuffleEnabled.toggle()
    }

    func cycleRepeatMode() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
    }

    @objc func next() {
        onNext?()
    }

    /// Reuse the loaded item when queue navigation returns the current track.
    func restartIfLoaded(_ track: SoundCloudTrack) -> Bool {
        guard currentTrack?.urn == track.urn,
              player.currentItem?.status == .readyToPlay else { return false }
        restartFromBeginning()
        play()
        return true
    }

    @objc func previous() {
        if currentTime > 3 {
            restartFromBeginning()
        } else {
            onPrevious?()
        }
    }

    private func restartFromBeginning() {
        lastPlayheadJump = PlayheadJump(fromTime: currentTime)
        seek(to: 0)
    }

    /// Seek for a discrete jump that waveforms should sweep to.
    func jump(toFraction fraction: Double) {
        lastPlayheadJump = PlayheadJump(fromTime: currentTime)
        seek(toFraction: fraction)
    }

    private func seekIfNeeded() {
        guard !isSeekInProgress,
              let requestedTarget = seekTarget,
              let item = player.currentItem,
              item.status == .readyToPlay else { return }

        let itemDuration = item.duration.seconds
        let hasDuration = itemDuration.isFinite && itemDuration > 0
        // A fraction must wait for the stream duration, never the track metadata.
        if seekFraction != nil, !hasDuration { return }
        let resolvedTarget = seekFraction.map { $0 * itemDuration } ?? requestedTarget
        seekFraction = nil
        if hasDuration { duration = itemDuration }
        let target = itemDuration.isFinite && itemDuration > 0
            ? min(resolvedTarget, itemDuration) : resolvedTarget
        seekTarget = target
        currentTime = target

        // Let this seek finish while newer requests replace only the target.
        isSeekInProgress = true
        // Keep audio silent until the final seek completes. Resuming from a
        // paused rate lets AVPlayer evaluate buffering at the new position.
        // Do not use pause(), which would clear the user's playback intent.
        player.pause()
        player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self, weak item] finished in
            Task { @MainActor [weak self, weak item] in
                guard let self, let item, item === player.currentItem else {
                    return
                }
                isSeekInProgress = false
                if let latestTarget = seekTarget, latestTarget != target || seekFraction != nil {
                    seekIfNeeded()
                } else {
                    seekTarget = nil
                    // A successful zero-tolerance seek reached this target.
                    // The periodic observer supplies subsequent clock updates.
                    if finished { currentTime = target }
                    updateNowPlayingInfo()
                    saveSession()
                    playIfReady()
                }
            }
        }
    }

    private func configureRemoteCommands() {
        addRemoteTarget(to: remoteCommandCenter.playCommand) {
            controller,
            _ in
            controller.play()
        }
        addRemoteTarget(to: remoteCommandCenter.pauseCommand) {
            controller,
            _ in
            controller.pause()
        }
        addRemoteTarget(
            to: remoteCommandCenter.togglePlayPauseCommand
        ) { controller, _ in
            controller.togglePlayPause()
        }
        addRemoteTarget(
            to: remoteCommandCenter.previousTrackCommand
        ) { controller, _ in
            controller.previous()
        }
        addRemoteTarget(to: remoteCommandCenter.nextTrackCommand) {
            controller,
            _ in
            controller.next()
        }

        remoteCommandCenter.skipBackwardCommand.preferredIntervals = [5]
        addRemoteTarget(to: remoteCommandCenter.skipBackwardCommand) {
            controller,
            event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 5
            controller.seek(by: -interval)
        }

        remoteCommandCenter.skipForwardCommand.preferredIntervals = [5]
        addRemoteTarget(to: remoteCommandCenter.skipForwardCommand) {
            controller,
            event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 5
            controller.seek(by: interval)
        }

        addRemoteTarget(
            to: remoteCommandCenter.changePlaybackPositionCommand
        ) { controller, event in
            guard let positionEvent = event
                as? MPChangePlaybackPositionCommandEvent else {
                return
            }
            controller.seek(to: positionEvent.positionTime)
        }
    }

    private func addRemoteTarget(
        to command: MPRemoteCommand,
        handler: @escaping @MainActor (
            PlaybackController,
            MPRemoteCommandEvent
        ) -> Void
    ) {
        let target = command.addTarget { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self else { return }
                handler(self, event)
            }
            return .success
        }
        remoteCommandTargets.append(
            RemoteCommandTarget(command: command, target: target)
        )
    }

    private func updateRemoteCommandAvailability() {
        let hasTrack = currentTrack != nil
        remoteCommandCenter.playCommand.isEnabled = hasTrack
        remoteCommandCenter.pauseCommand.isEnabled = hasTrack
        remoteCommandCenter.togglePlayPauseCommand.isEnabled = hasTrack
        remoteCommandCenter.previousTrackCommand.isEnabled = hasTrack
        remoteCommandCenter.nextTrackCommand.isEnabled = hasTrack
        remoteCommandCenter.skipBackwardCommand.isEnabled = hasTrack
        remoteCommandCenter.skipForwardCommand.isEnabled = hasTrack
        remoteCommandCenter.changePlaybackPositionCommand.isEnabled = hasTrack
    }

    private func updateNowPlayingInfo(elapsedTime: Double? = nil) {
        guard let track = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
            return
        }

        let playbackTime = elapsedTime ?? seekTarget ?? currentTime
        let safePlaybackTime = playbackTime.isFinite ? playbackTime : 0
        let isPlayerPlaying = player.timeControlStatus == .playing
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.uploader,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: safePlaybackTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlayerPlaying ? playbackRate : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: playbackRate,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyExternalContentIdentifier: track.urn,
            MPNowPlayingInfoPropertyServiceIdentifier: "SoundCloud",
        ]
        MPNowPlayingInfoCenter.default().playbackState = isPlayerPlaying
            ? .playing
            : .paused
    }
}
