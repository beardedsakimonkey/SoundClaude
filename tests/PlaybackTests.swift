import AVFoundation
import Foundation

// Drive AVPlayer's waiting state without relying on network timing.
private final class BufferingTestPlayer: AVPlayer {
    private var simulatedStatus: AVPlayer.TimeControlStatus?

    override var timeControlStatus: AVPlayer.TimeControlStatus {
        simulatedStatus ?? super.timeControlStatus
    }

    func simulateStatus(_ status: AVPlayer.TimeControlStatus?) {
        willChangeValue(forKey: "timeControlStatus")
        simulatedStatus = status
        didChangeValue(forKey: "timeControlStatus")
    }
}

// Control preroll completion to check both startup paths without network timing.
private final class PrerollTestPlayer: AVPlayer {
    var completePreroll: (@Sendable (Bool) -> Void)?
    var immediateStarts = 0
    var normalStarts = 0
    var currentTimeReads = 0

    override func currentTime() -> CMTime {
        currentTimeReads += 1
        return super.currentTime()
    }

    override func preroll(atRate rate: Float, completionHandler: (@Sendable (Bool) -> Void)? = nil) {
        completePreroll = completionHandler
    }

    override func playImmediately(atRate rate: Float) {
        immediateStarts += 1
        super.playImmediately(atRate: rate)
    }

    override func play() {
        normalStarts += 1
        super.play()
    }
}

// Hold stream resolution between beginLoading and load. A local silent file
// tests AVPlayer readiness without credentials, network access, or audio output.
@main
struct PlaybackTests {
    @MainActor
    static func main() async throws {
        let suite = "SoundClaude.PlaybackTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var preparedPlayers: [AVPlayer] = []
        let playback = PlaybackController(defaults: defaults) { url in
            let player = BufferingTestPlayer(url: url)
            preparedPlayers.append(player)
            return player
        }
        var startedTracks: [SoundCloudTrack] = []
        playback.onTrackStarted = { startedTracks.append($0) }
        let user = SoundCloudUser(
            urn: "user:1", username: "Test", avatarURL: nil,
            permalinkURL: URL(string: "https://soundcloud.com/test")!
        )
        func track(_ id: Int, durationMilliseconds: Int = 2000) -> SoundCloudTrack {
            SoundCloudTrack(
                urn: "track:\(id)", title: "Track \(id)", artist: user,
                artworkURL: nil, waveformURL: nil,
                permalinkURL: URL(string: "https://soundcloud.com/test/\(id)")!,
                durationMilliseconds: durationMilliseconds, access: .playable, secretToken: nil
            )
        }
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("playback-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        try writeSilence(to: fileURL)
        let source = PlaybackSource(
            url: fileURL, kind: .hls, codec: .aac,
            bitrateKilobitsPerSecond: 160, isPreview: false
        )

        // Speed changes preserve pause intent and survive seeks and new items.
        do {
            // Speeds snap to semitones.
            func semitones(_ count: Int) -> Float { Float(pow(2.0, Double(count) / 12)) }
            let controller = PlaybackController(defaults: defaults)
            controller.isMuted = true
            controller.setPlaybackRate(semitones(3))
            let request = controller.beginLoading(track: track(1), autoplay: false)
            controller.load(source: source, requestID: request)
            try await until { !controller.isLoading && !controller.isBuffering }
            precondition(controller.player.rate == 0)
            precondition(controller.player.defaultRate == semitones(3))
            precondition(controller.player.currentItem?.audioTimePitchAlgorithm == .varispeed)
            controller.togglePlayPause()
            try await until { controller.isPlaying }
            precondition(controller.player.rate == semitones(3))
            controller.setPlaybackRate(semitones(-4))
            precondition(controller.player.rate == semitones(-4))
            controller.setPlaybackRate(0.8)
            precondition(controller.player.rate == semitones(-4))
            precondition(controller.player.currentItem?.audioTimePitchAlgorithm == .varispeed)
            controller.setPlaybackRate(1.5)
            precondition(controller.player.rate == semitones(7))
            precondition(controller.player.currentItem?.audioTimePitchAlgorithm == .varispeed)
            controller.seek(to: 0.5)
            try await until { !controller.isBuffering && controller.player.rate == semitones(7) }
            controller.pause()
            controller.setPlaybackRate(0.75)
            precondition(controller.player.rate == 0)
            let restored = PlaybackController(defaults: defaults)
            precondition(restored.playbackRate == semitones(-5))
            precondition(restored.player.rate == 0)
            controller.setPlaybackRate(.nan)
            precondition(controller.playbackRate == semitones(-5))
            controller.setPlaybackRate(4)
            precondition(controller.playbackRate == 2)
            controller.setPlaybackRate(0)
            precondition(controller.playbackRate == 0.5)
            controller.prefetch(track(2)) { source }
            try await Task.sleep(for: .milliseconds(100))
            controller.setPlaybackRate(semitones(3))
            let nextRequest = controller.beginLoading(track: track(2))
            let consumed = await controller.loadPrefetched(requestID: nextRequest)
            precondition(consumed)
            try await until { controller.isPlaying }
            precondition(controller.player.rate == semitones(3))
            precondition(controller.player.currentItem?.audioTimePitchAlgorithm == .varispeed)
            controller.speedAffectsPitch = false
            precondition(controller.player.currentItem?.audioTimePitchAlgorithm == .spectral)
            precondition(controller.player.rate == semitones(3))
            precondition(!PlaybackController(defaults: defaults).speedAffectsPitch)
            controller.speedAffectsPitch = true
            precondition(controller.player.currentItem?.audioTimePitchAlgorithm == .varispeed)
            controller.resetSession(preservingPlayback: false)
            for key in ["playback.rate", "playback.speedAffectsPitch", "playback.isMuted"] {
                defaults.removeObject(forKey: key)
            }
        }

        // A one-track queue wraps to the loaded track without replacing its
        // player or item. Next also resumes a paused track from the start.
        for repeatMode in ["all", "one"] {
            defaults.set(repeatMode, forKey: "playback.repeatMode")
            let controller = PlaybackController(defaults: defaults)
            precondition(!controller.restartIfLoaded(track(1)))
            let request = controller.beginLoading(track: track(1), position: 1, autoplay: false)
            precondition(!controller.restartIfLoaded(track(1)))
            controller.load(source: source, requestID: request)
            try await until { !controller.isLoading && !controller.isBuffering }
            let player = controller.player
            let item = player.currentItem!
            precondition(!controller.restartIfLoaded(track(2)))
            controller.onNext = {
                precondition(controller.restartIfLoaded(track(1)))
            }
            for _ in 0..<2 {
                controller.next()
                precondition(controller.currentTime == 0 && !controller.isLoading)
                precondition(controller.isPlaybackActive)
                try await until { controller.isPlaying && !controller.isBuffering }
                precondition(controller.player === player && player.currentItem === item)
                precondition(player.currentTime().seconds < 0.5)
            }
            controller.onNext = nil
            controller.resetSession(preservingPlayback: false)
        }
        defaults.removeObject(forKey: "playback.repeatMode")

        // Only a completed preroll can bypass the initial buffering wait.
        // A seek invalidates that buffer, and a later resume uses normal waiting.
        let preparationCases: [(Bool?, Double)] = [(true, 0), (false, 0), (nil, 0), (true, 0.5)]
        for (finished, position) in preparationCases {
            var standby: PrerollTestPlayer?
            let controller = PlaybackController(defaults: defaults) { url in
                let player = PrerollTestPlayer(url: url)
                standby = player
                return player
            }
            controller.prefetch(track(2)) { source }
            try await until { standby?.completePreroll != nil }
            if let finished {
                standby!.completePreroll?(finished)
                // The production callback publishes its result on the main actor.
                try await Task.sleep(for: .milliseconds(30))
            }
            let request = controller.beginLoading(track: track(2), position: position)
            let consumed = await controller.loadPrefetched(requestID: request)
            precondition(consumed)
            try await until { standby!.immediateStarts + standby!.normalStarts > 0 }
            precondition(standby!.immediateStarts == (finished == true && position == 0 ? 1 : 0))
            precondition(standby!.normalStarts == (finished == true && position == 0 ? 0 : 1))
            precondition(controller.player.automaticallyWaitsToMinimizeStalling)
            precondition(standby!.currentTimeReads == 0,
                         "Prepared playback and seek completion must use known positions, not synchronous clock reads")
            let timeReads = standby!.currentTimeReads
            let displayedPosition = controller.currentTime
            controller.saveSession()
            precondition(standby!.currentTimeReads == timeReads,
                         "Saving a session must not synchronously query AVPlayer's clock")
            precondition(controller.savedSession?.position == displayedPosition)
            controller.pause()
            if finished == nil {
                // Completion after selection must not re-arm immediate startup.
                standby!.completePreroll?(true)
                try await Task.sleep(for: .milliseconds(30))
            }
            // AVPlayer publishes the paused status asynchronously.
            try await until { !controller.isPlaying }
            let normalStarts = standby!.normalStarts
            controller.togglePlayPause()
            precondition(standby!.normalStarts == normalStarts + 1)
            controller.resetSession(preservingPlayback: false)
        }

        // Sessions save the track and position without playback state.
        let encoded = try JSONEncoder().encode(
            SavedPlayback(track: track(1), position: 0.75, isLiked: true)
        )
        var legacy = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        precondition(legacy["wasPlaying"] == nil)
        defaults.set(encoded, forKey: "playback.session")
        precondition(playback.savedSession?.position == 0.75)

        // Once the like library is available, it replaces the saved like state.
        let likesRestored = PlaybackController(defaults: defaults)
        likesRestored.isTrackLiked = { _ in false }
        likesRestored.discardRestoredLikeState()
        precondition(likesRestored.sessionToRestore?.track == track(1))
        precondition(likesRestored.sessionToRestore?.isLiked == nil)
        likesRestored.saveSession()
        precondition(likesRestored.savedSession?.isLiked == false)

        // Previously active sessions still restore paused at their saved position.
        legacy["wasPlaying"] = true
        defaults.set(try JSONSerialization.data(withJSONObject: legacy), forKey: "playback.session")
        let relaunched = PlaybackController(defaults: defaults)
        precondition(relaunched.sessionToRestore?.isLiked == true)
        relaunched.saveSession()
        precondition(relaunched.savedSession?.isLiked == true)
        relaunched.isTrackLiked = { _ in false }
        precondition(relaunched.currentTrack == track(1),
                     "Saved title, artist, and artwork must be available before startup awaits")
        precondition(relaunched.currentTime == 0.75 && relaunched.duration == 2)
        precondition(relaunched.player.currentItem == nil && !relaunched.isPlaybackActive)
        precondition(relaunched.sessionToRestore?.track == track(1))
        relaunched.onTrackStarted = { _ in
            fatalError("Paused session restore must not record a play")
        }
        let session = relaunched.savedSession!
        let resume = relaunched.beginLoading(
            track: session.track, position: session.position, autoplay: false
        )
        precondition(relaunched.sessionToRestore == nil)
        precondition(relaunched.savedSession?.isLiked == false)
        relaunched.load(source: source, requestID: resume)
        try await until {
            !relaunched.isLoading && abs(relaunched.player.currentTime().seconds - 0.75) < 0.05
        }
        precondition(!relaunched.isPlaybackActive && !relaunched.isPlaying)
        precondition(relaunched.player.rate == 0)

        // A restored session waits for Play, including remote commands routed
        // through the same transport path. Paused seeks update the resume point.
        defaults.set(encoded, forKey: "playback.session")
        let deferred = PlaybackController(defaults: defaults)
        var sourceRequests = 0
        var deferredRequest: UUID?
        deferred.onNeedsSource = { selected, request in
            sourceRequests += 1
            precondition(selected == track(1))
            deferredRequest = request
        }
        deferred.seek(to: 1)
        precondition(deferred.currentTime == 1 && deferred.player.currentItem == nil)
        precondition(sourceRequests == 0 && !deferred.isLoading)
        deferred.togglePlayPause()
        precondition(sourceRequests == 1 && deferred.isLoading && deferred.isPlaybackActive)
        deferred.togglePlayPause()
        precondition(sourceRequests == 1 && !deferred.isPlaybackActive)
        deferred.load(source: source, requestID: deferredRequest!)
        try await until { !deferred.isLoading && abs(deferred.player.currentTime().seconds - 1) < 0.05 }
        precondition(!deferred.isPlaybackActive)
        deferred.resetSession(preservingPlayback: false)

        // Delayed restore prepares the saved position silently and reuses its player.
        defaults.set(encoded, forKey: "playback.session")
        var restoredPlayer: PrerollTestPlayer?
        let warmed = PlaybackController(defaults: defaults) { url in
            let player = PrerollTestPlayer(url: url)
            restoredPlayer = player
            return player
        }
        var restoreResolutions = 0
        warmed.onTrackStarted = { _ in fatalError("Prefetch must not record a play") }
        warmed.scheduleRestoredPrefetch(delay: .milliseconds(100)) { _ in
            restoreResolutions += 1
            return source
        }
        precondition(restoreResolutions == 0 && warmed.player.currentItem == nil)
        try await until { restoredPlayer?.completePreroll != nil }
        precondition(restoreResolutions == 1 && warmed.sessionToRestore != nil)
        precondition(!warmed.isLoading && !warmed.isPlaybackActive)
        precondition(restoredPlayer!.rate == 0 && restoredPlayer!.isMuted)
        precondition(abs(restoredPlayer!.currentTime().seconds - 0.75) < 0.05)
        restoredPlayer!.completePreroll?(true)
        try await Task.sleep(for: .milliseconds(50))
        warmed.onNeedsSource = { _, _ in }
        warmed.togglePlayPause()
        precondition(warmed.player === restoredPlayer)
        precondition(restoredPlayer!.immediateStarts == 1)
        warmed.pause()
        warmed.resetSession(preservingPlayback: false)

        // Early Play cancels the timer and does not start a second resolution.
        defaults.set(encoded, forKey: "playback.session")
        let early = PlaybackController(defaults: defaults)
        early.scheduleRestoredPrefetch(delay: .milliseconds(50)) { _ in
            fatalError("Early Play must cancel delayed prefetch")
        }
        early.onNeedsSource = { _, _ in }
        early.togglePlayPause()
        try await Task.sleep(for: .milliseconds(100))
        early.resetSession(preservingPlayback: false)

        // Signing out clears the timer before it can access the network.
        defaults.set(encoded, forKey: "playback.session")
        let cleared = PlaybackController(defaults: defaults)
        cleared.scheduleRestoredPrefetch(delay: .milliseconds(50)) { _ in
            fatalError("Cleared sessions must not prefetch")
        }
        cleared.resetSession(preservingPlayback: false)
        try await Task.sleep(for: .milliseconds(100))

        // Selection and saved position update before a stream URL is available.
        let first = playback.beginLoading(track: track(1), position: 0.5)
        precondition(playback.currentTrack == track(1))
        precondition(playback.isLoading && playback.isPlaybackActive && !playback.isPlaying)
        precondition(playback.player.currentItem == nil)
        precondition(playback.currentTime == 0.5 && playback.duration == 2)
        precondition(playback.savedSession?.track == track(1))
        precondition(playback.savedSession?.position == 0.5)
        let saved = try JSONSerialization.jsonObject(
            with: defaults.data(forKey: "playback.session")!
        ) as! [String: Any]
        precondition(saved["wasPlaying"] == nil)

        // Pause and seek during resolution must survive source attachment.
        playback.togglePlayPause()
        playback.seek(to: 1)
        precondition(!playback.isPlaybackActive && playback.currentTime == 1)
        playback.load(source: source, requestID: first)
        try await until { !playback.isLoading && abs(playback.player.currentTime().seconds - 1) < 0.05 }
        precondition(!playback.isPlaybackActive && !playback.isPlaying)
        precondition(playback.savedSession?.position == 1)

        // Remove the old item immediately; late status/time callbacks cannot
        // restore its position or duration while the next source is resolving.
        let second = playback.beginLoading(track: track(2))
        precondition(playback.player.currentItem == nil)
        precondition(playback.currentTrack == track(2) && playback.currentTime == 0)
        try await Task.sleep(for: .milliseconds(300))
        precondition(playback.currentTime == 0 && playback.duration == 2)

        // Rapid skips and reverse navigation reject stale completions/failures.
        let third = playback.beginLoading(track: track(3), direction: .backward)
        precondition(playback.trackChangeDirection == .backward)
        playback.load(source: source, requestID: second)
        playback.failLoading(requestID: second, message: "Old failure")
        precondition(playback.currentTrack == track(3) && playback.player.currentItem == nil)
        precondition(playback.isLoading && playback.errorMessage == nil)
        playback.failLoading(requestID: third, message: "Stream unavailable")
        precondition(!playback.isLoading && !playback.isPlaybackActive)
        precondition(playback.errorMessage == "Stream unavailable")
        playback.load(source: source, requestID: third)
        precondition(playback.player.currentItem == nil)

        // A paused restore can be resumed while its stream URL is resolving.
        let restored = playback.beginLoading(track: track(1), position: 0.75, autoplay: false)
        precondition(!playback.isPlaybackActive && playback.errorMessage == nil)
        playback.togglePlayPause()
        precondition(playback.isPlaybackActive)
        playback.pause()
        playback.load(source: source, requestID: restored)
        try await until { !playback.isLoading && abs(playback.player.currentTime().seconds - 0.75) < 0.05 }
        precondition(!playback.isPlaybackActive)

        precondition(startedTracks.isEmpty, "Skipped, failed, and paused tracks must not enter history")

        // Finishing the last track clears playback intent before advancing the queue.
        var didEnd = false
        playback.onTrackEnded = {
            precondition(!playback.isPlaybackActive)
            didEnd = true
        }
        playback.togglePlayPause()
        precondition(playback.isPlaybackActive)
        try await until { didEnd }
        precondition(!playback.isPlaybackActive && !playback.isPlaying)

        precondition(startedTracks == [track(1)], "Actual playback must record the track")

        // Preparation readies audio without changing the selected track or position.
        let beforePrefetch = playback.beginLoading(track: track(1), autoplay: false)
        playback.load(source: source, requestID: beforePrefetch)
        try await until { !playback.isLoading }
        var resolutions = 0
        playback.prefetch(track(2)) {
            resolutions += 1
            return source
        }
        try await until { preparedPlayers.last?.currentItem?.status == .readyToPlay }
        let preparedPlayer = preparedPlayers.last!
        let preparedItem = preparedPlayer.currentItem!
        precondition(preparedPlayer.isMuted && preparedPlayer.rate == 0)
        precondition(playback.currentTrack == track(1))
        precondition(playback.savedSession?.track == track(1))
        precondition(!playback.isPlaybackActive && playback.player.rate == 0)
        playback.prefetch(track(2)) {
            fatalError("An unchanged next track must share preparation")
        }
        playback.volume = 0.37
        let preparedSelection = playback.beginLoading(track: track(2), autoplay: false)
        precondition(!playback.isLoading)
        precondition(playback.player === preparedPlayer)
        precondition(playback.player.isMuted == playback.isMuted)
        precondition(playback.player.volume == 0.37)
        let reused = await playback.loadPrefetched(requestID: preparedSelection)
        precondition(reused && resolutions == 1)
        precondition(playback.player.currentItem === preparedItem)
        try await until { !playback.isLoading }
        precondition(playback.currentTime == 0 && !playback.isPlaybackActive)

        precondition(startedTracks == [track(1)], "Prefetch and paused selection must not enter history")

        // A pending seek pulses even while paused, then clears on completion.
        playback.seek(to: 0.5)
        precondition(playback.isBuffering && !playback.isLoading)
        try await until { !playback.isBuffering }
        precondition(abs(playback.currentTime - 0.5) < 0.05)
        precondition(!playback.isPlaybackActive)

        // Buffering after readiness pulses until playback resumes. Pausing
        // clears the indicator even before the player's status callback.
        let bufferingPlayer = preparedPlayer as! BufferingTestPlayer
        playback.togglePlayPause()
        bufferingPlayer.simulateStatus(.waitingToPlayAtSpecifiedRate)
        try await until { playback.isBuffering }
        precondition(!playback.isLoading)
        playback.saveSession()
        playback.pause()
        precondition(!playback.isBuffering)
        playback.togglePlayPause()
        try await until { playback.isBuffering }
        bufferingPlayer.simulateStatus(.playing)
        try await until { !playback.isBuffering && playback.isPlaying }
        playback.pause()
        bufferingPlayer.simulateStatus(nil)
        try await until { !playback.isPlaying }

        // Seeking during playback stops audio immediately, preserves intent,
        // and resumes only after the latest target has been reached.
        playback.togglePlayPause()
        try await until { playback.isPlaying }
        playback.seek(to: 0.25)
        precondition(playback.player.rate == 0)
        precondition(playback.isBuffering && playback.isPlaybackActive)
        playback.seek(to: 0.75)
        precondition(playback.player.rate == 0)
        try await until { !playback.isBuffering && playback.isPlaying }
        precondition(abs(playback.currentTime - 0.75) < 0.15)
        precondition(startedTracks.count == 2, "Pause, resume, and seeks must not record duplicate plays")

        // Pause during a seek must prevent its completion from restarting audio.
        playback.seek(to: 0.5)
        playback.pause()
        try await until { !playback.isBuffering }
        precondition(playback.player.rate == 0)
        precondition(!playback.isPlaybackActive)

        // Play during a paused seek waits for that seek to complete too.
        playback.seek(to: 0.25)
        playback.togglePlayPause()
        precondition(playback.player.rate == 0)
        try await until { !playback.isBuffering && playback.isPlaying }
        playback.pause()

        // Queue edits drop an obsolete player and retain only the new next track.
        playback.prefetch(track(3)) { source }
        try await until { preparedPlayers.count == 2 }
        let discardedPlayer = preparedPlayers.last!
        playback.prefetch(track(4)) { source }
        precondition(discardedPlayer.currentItem == nil)
        try await until { preparedPlayers.count == 3 }
        let clearedPlayer = preparedPlayers.last!
        playback.prefetch(nil) { fatalError("An empty queue must not resolve audio") }
        precondition(clearedPlayer.currentItem == nil)

        // Next can consume an in-flight resolution even while the following
        // track is prepared. Pause and seek still apply before attachment.
        var releaseResolution: CheckedContinuation<Void, Never>?
        playback.prefetch(track(3)) {
            resolutions += 1
            await withCheckedContinuation { releaseResolution = $0 }
            return source
        }
        try await until { releaseResolution != nil }
        let inFlight = playback.beginLoading(track: track(3))
        playback.prefetch(track(4)) { source }
        playback.pause()
        playback.seek(to: 0.5)
        releaseResolution?.resume()
        let sharedResolution = await playback.loadPrefetched(requestID: inFlight)
        precondition(sharedResolution)
        try await until { !playback.isLoading && abs(playback.player.currentTime().seconds - 0.5) < 0.05 }
        precondition(resolutions == 2 && !playback.isPlaybackActive)
        try await until { preparedPlayers.count == 5 }

        // An unfinished preparation cannot attach after a second skip.
        playback.prefetch(track(5)) {
            await withCheckedContinuation { releaseResolution = $0 }
            return source
        }
        releaseResolution = nil
        try await until { releaseResolution != nil }
        let skipped = playback.beginLoading(track: track(5))
        let skippedLoad = Task { await playback.loadPrefetched(requestID: skipped) }
        await Task.yield()
        let latest = playback.beginLoading(track: track(6), autoplay: false)
        releaseResolution?.resume()
        let ignoredSkip = await skippedLoad.value
        precondition(ignoredSkip)
        precondition(playback.currentTrack == track(6) && playback.player.currentItem == nil)
        let latestHasPreparation = await playback.loadPrefetched(requestID: latest)
        precondition(!latestHasPreparation)
        playback.load(source: source, requestID: latest)
        try await until { !playback.isLoading }

        // Failed preparation falls back to normal resolution without a UI error.
        playback.prefetch(track(7)) { throw CancellationError() }
        let failedPreparation = playback.beginLoading(track: track(7), autoplay: false)
        let failedHasPreparation = await playback.loadPrefetched(requestID: failedPreparation)
        precondition(!failedHasPreparation)
        precondition(playback.isLoading && playback.errorMessage == nil)
        playback.load(source: source, requestID: failedPreparation)
        try await until { !playback.isLoading }

        // A standby player cannot start itself when the current track ends.
        let countBeforeEnd = preparedPlayers.count
        playback.prefetch(track(8)) { source }
        try await until { preparedPlayers.count == countBeforeEnd + 1 }
        let standbyAtEnd = preparedPlayers.last!
        didEnd = false
        playback.togglePlayPause()
        try await until { didEnd }
        precondition(playback.currentTrack == track(7))
        precondition(standbyAtEnd.rate == 0)

        // A viewed track's standby player survives queue prefetches and other
        // selections, then serves Play once its own track is selected.
        let countBeforeViewed = preparedPlayers.count
        playback.prefetch(track(12), slot: .viewed) { source }
        try await until { preparedPlayers.count == countBeforeViewed + 1 }
        let viewedPlayer = preparedPlayers.last!
        playback.prefetch(track(13)) { source }
        try await until { preparedPlayers.count == countBeforeViewed + 2 }
        let queuedPlayer = preparedPlayers.last!
        let otherSelection = playback.beginLoading(track: track(14), autoplay: false)
        precondition(queuedPlayer.currentItem == nil, "Selection drops the queue's standby player")
        precondition(viewedPlayer.currentItem != nil, "Selection keeps the viewed track's player")
        playback.load(source: source, requestID: otherSelection)
        try await until { !playback.isLoading }
        let viewedSelection = playback.beginLoading(track: track(12), autoplay: false)
        precondition(playback.player === viewedPlayer)
        let viewedConsumed = await playback.loadPrefetched(requestID: viewedSelection)
        precondition(viewedConsumed)
        try await until { !playback.isLoading }
        precondition(preparedPlayers.count == countBeforeViewed + 2)

        // Leaving a page releases its player, but not one a newer page prepared.
        playback.prefetch(track(15), slot: .viewed) { source }
        try await until { preparedPlayers.count == countBeforeViewed + 3 }
        let leftPagePlayer = preparedPlayers.last!
        playback.discardPrefetch(of: track(16), in: .viewed)
        precondition(leftPagePlayer.currentItem != nil)
        playback.discardPrefetch(of: track(15), in: .viewed)
        precondition(leftPagePlayer.currentItem == nil)

        // Sign-out keeps the track and position, but invalidates the old source.
        let suspendedRequest = playback.beginLoading(track: track(2), position: 0.75)
        playback.resetSession()
        playback.load(source: source, requestID: suspendedRequest)
        playback.failLoading(requestID: suspendedRequest, message: "Late failure")
        precondition(playback.currentTrack == track(2) && playback.currentTime == 0.75)
        precondition(playback.sessionToRestore?.track == track(2))
        precondition(playback.savedSession?.position == 0.75)
        precondition(playback.player.currentItem == nil && !playback.isPlaybackActive)
        precondition(!playback.isLoading && playback.errorMessage == nil)
        var resumedRequest: UUID?
        playback.onNeedsSource = { selected, request in
            precondition(selected == track(2))
            resumedRequest = request
        }
        playback.togglePlayPause()
        precondition(resumedRequest != nil && playback.currentTime == 0.75)
        playback.load(source: source, requestID: resumedRequest!)
        try await until { !playback.isLoading }
        playback.onNeedsSource = nil

        // Explicit clearing still removes the saved metadata.
        let pending = playback.beginLoading(track: track(2))
        playback.resetSession(preservingPlayback: false)
        playback.load(source: source, requestID: pending)
        playback.failLoading(requestID: pending, message: "Late failure")
        precondition(playback.currentTrack == nil && playback.player.currentItem == nil)
        precondition(!playback.isLoading && !playback.isPlaybackActive)
        precondition(playback.savedSession == nil && playback.errorMessage == nil)
        precondition(standbyAtEnd.currentItem == nil)

        // A late background response cannot create a player after sign-out.
        releaseResolution = nil
        playback.prefetch(track(9)) {
            await withCheckedContinuation { releaseResolution = $0 }
            return source
        }
        try await until { releaseResolution != nil }
        let countBeforeSignOut = preparedPlayers.count
        let signingOut = playback.beginLoading(track: track(9))
        let signedOutLoad = Task { await playback.loadPrefetched(requestID: signingOut) }
        await Task.yield()
        playback.resetSession()
        releaseResolution?.resume()
        let ignoredSignOut = await signedOutLoad.value
        precondition(ignoredSignOut && preparedPlayers.count == countBeforeSignOut)
        precondition(playback.currentTrack == track(9) && playback.sessionToRestore != nil)
        // A waveform click before readiness uses the short stream duration,
        // even when metadata describes a much longer full track.
        let previewRequest = playback.beginLoading(
            track: track(10, durationMilliseconds: 180_000), autoplay: false
        )
        playback.seek(toFraction: 0.5)
        playback.load(source: source, requestID: previewRequest)
        try await until { !playback.isLoading && !playback.isBuffering }
        precondition(abs(playback.currentTime - 1) < 0.05)
        precondition(abs(playback.duration - 2) < 0.05)

        // Further clicks and rapid drags use the playable duration too.
        playback.seek(toFraction: 0.25)
        playback.seek(toFraction: 0.75)
        try await until { !playback.isBuffering }
        precondition(abs(playback.currentTime - 1.5) < 0.05)

        // An absolute seek replaces a pending fractional seek during loading.
        let replacementRequest = playback.beginLoading(
            track: track(11, durationMilliseconds: 180_000), autoplay: false
        )
        playback.seek(toFraction: 0.75)
        playback.seek(to: 0.5)
        playback.load(source: source, requestID: replacementRequest)
        try await until { !playback.isLoading && !playback.isBuffering }
        precondition(abs(playback.currentTime - 0.5) < 0.05)
        playback.resetSession(preservingPlayback: false)
        print("Playback tests passed")
    }

    @MainActor
    private static func until(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        fatalError("Timed out waiting for local playback")
    }

    private static func writeSilence(to url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16000)!
        buffer.frameLength = buffer.frameCapacity
        buffer.floatChannelData![0].initialize(repeating: 0, count: Int(buffer.frameLength))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }
}
