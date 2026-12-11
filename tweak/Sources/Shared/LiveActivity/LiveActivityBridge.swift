// ActivityKit is Swift only, so LiveActivity.x reaches it through this class.
import ActivityKit
import Foundation
import os
import UIKit

@available(iOS 17.0, *)
@objc(SGLiveActivityBridge)
public final class SGLiveActivityBridge: NSObject {
    private static let log = Logger(subsystem: "spotifyglass", category: "live activity")
    // Under ActivityKit's 4096, with room for its own wrapping.
    private static let maxStateBytes = 3800
    // Default stale window when the caller does not pass a longer quiet-background window: three times
    // LiveActivity.x's kRefresh, so an active card goes stale promptly once Spotify is gone.
    private static let staleAfter: TimeInterval = 60

    private typealias State = SGLyricsAttributes.ContentState

    // Either type's activities: one left from before an update to iOS 18 carries on under its own.
    private static func live<A>(_ activity: Activity<A>) -> Bool {
        let state = activity.activityState
        return state == .active || state == .stale
    }

    private struct Known: Sendable {
        let id: String
        let until: ContinuousClock.Instant
        let live: @Sendable () -> Bool
        let update: @Sendable (ActivityContent<State>) async -> Void
    }
    private static let known = OSAllocatedUnfairLock<Known?>(initialState: nil)

    private static func keep<A>(_ activity: Activity<A>) where A.ContentState == State {
        let entry = Known(id: activity.id, until: .now + .seconds(10), live: { live(activity) },
                          update: { await activity.update($0) })
        known.withLock { $0 = entry }
    }

    // Ended by end() but maybe not yet by ActivityKit, which goes one change at a time: not showing from the call on,
    // so a fresh one can be asked for at once.
    private static let ending = OSAllocatedUnfairLock(initialState: Set<String>())
    private static let observation = OSAllocatedUnfairLock(initialState: (enabled: false, ids: Set<String>()))
    private static let stateDidChangeNotification = Notification.Name("spotifyglass.liveActivity.didChange")

    private static func notifyStateChanged() {
        NotificationCenter.default.post(name: stateDidChangeNotification, object: nil)
    }

    @objc public static func enableStateObservation() {
        observation.withLock { $0.enabled = true }
        watchActive()
    }

    private static func watchState<A: ActivityAttributes>(_ activity: Activity<A>) {
        let id = activity.id
        let shouldWatch = observation.withLock { state -> Bool in
            guard state.enabled else { return false }
            return state.ids.insert(id).inserted
        }
        guard shouldWatch else { return }
        Task.detached {
            for await state in activity.activityStateUpdates {
                if state != .active && state != .stale { break }
            }
            observation.withLock { _ = $0.ids.remove(id) }
            known.withLock { if $0?.id == id { $0 = nil } }
            notifyStateChanged()
        }
    }

    private static func watchActive() {
        guard observation.withLock({ $0.enabled }) else { return }
        for activity in Activity<SGLyricsAttributes>.activities where live(activity) {
            watchState(activity)
        }
        for activity in Activity<SGLyricsWatchAttributes>.activities where live(activity) {
            watchState(activity)
        }
    }

    @objc public static var showingID: String? {
        let gone = ending.withLock { $0 }
        if let entry = known.withLock({ $0 }), .now < entry.until, !gone.contains(entry.id), entry.live() {
            return entry.id
        }
        let old = Activity<SGLyricsAttributes>.activities.filter { !gone.contains($0.id) && live($0) }
        let new = Activity<SGLyricsWatchAttributes>.activities.filter { !gone.contains($0.id) && live($0) }
        old.forEach { watchState($0) }
        new.forEach { watchState($0) }
        if let first = old.first { keep(first); return first.id }
        if let first = new.first { keep(first); return first.id }
        known.withLock { $0 = nil }
        return nil
    }

    @objc public static var isShowing: Bool { showingID != nil }

    // When the one showing was asked for, kept across launches so one kept from a launch in the background is aged
    // too. Nil when unknown.
    private static let startedKey = "spotifyglass.liveActivity.startedAt"
    @objc public static func startedAt(for id: String) -> Date? {
        guard let stored = UserDefaults.standard.dictionary(forKey: startedKey),
              stored["id"] as? String == id else { return nil }
        return stored["at"] as? Date
    }

    @objc public static var canStart: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    // show() and end() are called on main (LiveActivity.x), so the sender never waits for it.
    private static var inBackground: Bool {
        MainActor.assumeIsolated { UIApplication.shared.applicationState == .background }
    }

    // Updates and ends go out one at a time in the order asked for, since ActivityKit applies
    // concurrent ones in whatever order they finish. An update still waiting gives way to a newer one.
    private enum Change: Sendable {
        case update(String, ActivityContent<State>, background: Bool, quiet: Bool)
        case end([String], background: Bool)
    }

    private struct Pending: Sendable {
        var changes: [Change] = []
        var sender: Task<Void, Never>?
        var generation = 0
        var retiring: Int?
        var inFlightEnd: Change?
        // When the change being sent went out. One ActivityKit never answers would otherwise hold every
        // later change behind it and freeze the card; past kStuckAfter a new sender takes over.
        var sentAt: ContinuousClock.Instant?
        var stallWake: Task<Void, Never>?
        // Changes taken to send so far, so a second try can tell another sender has gone since.
        var taken = 0
        var resend: Task<Bool, Never>?
    }

    private static let kStuckAfter: Duration = .seconds(5)

    private static let pending = OSAllocatedUnfairLock(initialState: Pending())

    private static func startSender(_ state: inout Pending) {
        state.generation += 1
        let generation = state.generation
        state.sentAt = .now
        state.sender = Task { await send(generation) }
    }

    // Only work waiting behind a sender needs a deadline. In particular, disabling
    // the card queues an end and stops its producer: there won't be another tick.
    private static func watchStall(_ state: inout Pending) {
        guard state.stallWake == nil, state.retiring == nil, !state.changes.isEmpty,
              let sentAt = state.sentAt else { return }
        state.stallWake = Task {
            do { try await Task.sleep(until: sentAt + kStuckAfter, clock: .continuous) }
            catch { return }
            let previous = pending.withLock { state -> Task<Void, Never>? in
                // Taking another change cancels this wake under the same lock.
                guard !Task.isCancelled else { return nil }
                state.stallWake = nil
                let previous = state.sender
                state.retiring = state.generation
                // An obsolete update is replaceable, but a dismissal must reach the system.
                if let end = state.inFlightEnd { state.changes.insert(end, at: 0) }
                state.inFlightEnd = nil
                log.notice("[spotifyglass] live activity: stalled send, sending on past it")
                startSender(&state)
                return previous
            }
            previous?.cancel()
        }
    }

    private static func queue(_ change: Change) {
        pending.withLock { pending in
            pending.resend?.cancel()
            pending.resend = nil
            if case .update(let id, _, _, _) = change, case .update(let waiting, _, _, _)? = pending.changes.last, waiting == id {
                pending.changes.removeLast()
            }
            pending.changes.append(change)
            if pending.sender == nil { startSender(&pending) }
            else { watchStall(&pending) }
        }
    }

    // In the background, iOS lets a process update its activity only while it does more than play audio
    // (liveactivitiesd: "Process is only playing background media so is forbidden to update activity"),
    // and ActivityKit drops a refused update without a word. A background task is that something more. Begun and
    // ended off the main thread (UIKit allows both there), so a busy main thread cannot hold a send up; ended once.
    private final class BackgroundTask: @unchecked Sendable {
        private let id = OSAllocatedUnfairLock(initialState: UIBackgroundTaskIdentifier.invalid)

        init() {
            let begun = UIApplication.shared.beginBackgroundTask(withName: "live activity") { [weak self] in self?.end() }
            id.withLock { $0 = begun }
        }

        var valid: Bool { id.withLock { $0 != .invalid } }

        func end() {
            let ending = id.withLock { id -> UIBackgroundTaskIdentifier in
                defer { id = .invalid }
                return id
            }
            if ending != .invalid { UIApplication.shared.endBackgroundTask(ending) }
        }
    }

    private static func update(_ id: String, _ content: ActivityContent<State>) async {
        if let entry = known.withLock({ $0 }), entry.id == id, entry.live() {
            await entry.update(content)
            return
        }
        await Activity<SGLyricsAttributes>.activities.first { $0.id == id }?.update(content)
        await Activity<SGLyricsWatchAttributes>.activities.first { $0.id == id }?.update(content)
    }

    private static func end(_ ids: [String]) async {
        for activity in Activity<SGLyricsAttributes>.activities where ids.contains(activity.id) {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        for activity in Activity<SGLyricsWatchAttributes>.activities where ids.contains(activity.id) {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    // iOS grants the background task asynchronously, so a change sent just after it begins can still be refused
    // without a word (4 of 53 updates on the phone, each fine a second later). True once a second has gone by with
    // nothing newer queued and no other sender at work. A new change cancels the one sleep immediately.
    private static func quietForASecond(since taken: Int) async -> Bool {
        let resend = pending.withLock { pending -> Task<Bool, Never>? in
            guard pending.changes.isEmpty, pending.taken == taken else { return nil }
            let task = Task {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                catch { return false }
                return !Task.isCancelled
            }
            pending.resend = task
            return task
        }
        guard let resend, await resend.value else { return false }
        return pending.withLock { pending in
            guard pending.changes.isEmpty, pending.taken == taken else { return false }
            pending.resend = nil
            pending.sentAt = .now
            return true
        }
    }

    // The last state and stale policy sent, to tell which updates need the bounded second copy.
    private static let lastSent = OSAllocatedUnfairLock<(state: State, quiet: Bool)?>(initialState: nil)

    // A dropped active lyric line is replaced by the next line or kRefresh's resend within seconds.
    // Track/control/timer changes and any update adopting a quiet stale policy (which has no 20 s
    // heartbeat behind it) keep the bounded 1-second reliability copy in background.
    private static func needsSecondCopy(_ state: State, quiet: Bool) -> Bool {
        lastSent.withLock { last in
            defer { last = (state, quiet) }
            guard var before = last?.state else { return true }
            if quiet && last?.quiet != true { return true }
            before.line = state.line
            before.nextLine = state.nextLine
            before.translation = state.translation
            if before != state { return true }
            return quiet && last?.state != state
        }
    }

    // Both senders share an assertion if ActivityKit hasn't returned from the
    // cancelled call. The current generation releases it when it drains the queue.
    private actor BackgroundTime {
        private var generation = 0
        private var task: BackgroundTask?
        func begin(_ generation: Int) {
            guard generation >= self.generation else { return }
            self.generation = generation
            if task?.valid != true { task = BackgroundTask() }
        }
        func finish(_ generation: Int) {
            guard generation == self.generation else { return }
            task?.end()
            task = nil
        }
    }
    private static let backgroundTime = BackgroundTime()

    private static func send(_ generation: Int) async {
        await backgroundTime.begin(generation)
        while let (change, taken) = pending.withLock({ pending -> (Change, Int)? in
            guard generation == pending.generation else {
                if pending.retiring == generation {
                    pending.retiring = nil
                    watchStall(&pending)
                }
                return nil
            }
            pending.stallWake?.cancel()
            pending.stallWake = nil
            pending.inFlightEnd = nil
            if pending.changes.isEmpty {
                pending.sender = nil
                pending.sentAt = nil
                return nil
            }
            pending.sentAt = .now
            pending.taken += 1
            let change = pending.changes.removeFirst()
            if case .end = change { pending.inFlightEnd = change }
            watchStall(&pending)
            return (change, pending.taken)
        }) {
            switch change {
            case .update(let id, let content, let background, let quiet):
                let retry = needsSecondCopy(content.state, quiet: quiet)
                let again = background && retry
                await update(id, content)
                if again, !Task.isCancelled, await quietForASecond(since: taken), !Task.isCancelled { await update(id, content) }
            case .end(let ids, let background):
                lastSent.withLock { $0 = nil }
                await end(ids)
                // Rare, and ending one already ended does nothing: a second later it goes again whatever came since.
                if background && !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    if !Task.isCancelled { await end(ids) }
                }
                pending.withLock { state in
                    if generation == state.generation {
                        ending.withLock { $0.subtract(ids) }
                        state.inFlightEnd = nil
                    }
                }
            }
        }
        await backgroundTime.finish(generation)
    }

    // Single execution owner (MainActor, matching show()'s caller) reuses one JSONEncoder.
    @MainActor private static let stateEncoder = JSONEncoder()

    // Budget the actual encoded state, including UTF-8 and JSON escaping. URIs are identities:
    // never truncate one into a different action; drop queue entries if text alone is insufficient.
    @MainActor private static func fittedState(_ initial: State) -> State? {
        var state = initial
        do {
            while try stateEncoder.encode(state).count > maxStateBytes {
                if state.cover != nil { state.cover = nil; continue }
                let texts = [state.line, state.nextLine, state.translation ?? "", state.title, state.artist]
                    + state.tracks.flatMap { [$0.title, $0.artist] }
                guard let index = texts.indices.max(by: { texts[$0].utf8.count < texts[$1].utf8.count }),
                      !texts[index].isEmpty else {
                    if !state.tracks.isEmpty { state.tracks.removeLast(); continue }
                    log.error("[spotifyglass] live activity: state exceeds the payload budget without display text")
                    return nil
                }
                // Character boundaries preserve composed glyphs. Even one enormous grapheme shrinks to empty.
                let shortened = String(texts[index].prefix(texts[index].count / 2))
                switch index {
                case 0: state.line = shortened
                case 1: state.nextLine = shortened
                case 2: state.translation = shortened
                case 3: state.title = shortened
                case 4: state.artist = shortened
                default:
                    let track = (index - 5) / 2
                    if (index - 5) % 2 == 0 { state.tracks[track].title = shortened }
                    else { state.tracks[track].artist = shortened }
                }
            }
        } catch {
            log.error("[spotifyglass] live activity: state cannot be encoded: \(String(describing: error), privacy: .public)")
            return nil
        }
        return state
    }

    // A new activity can only be requested while the app is in the foreground; an update works from the background.
    // One call per new state. View and tab are SGLiveActivityView's and SGLiveActivityTab's values;
    // titles, artists and URIs pair up by index, the tracks up next; timerEnd is nil without a timer.
    @objc public static func show(view: Int, paused: Bool, line: String, nextLine: String,
                                  titles: [String], artists: [String], uris: [String],
                                  tab: Int, title: String, artist: String, shuffle: Bool, repeatMode: Int,
                                  timerEnd: Date?, timerEndOfTrack: Bool, timerEndOfAlbum: Bool,
                                  tint: String?, trackStart: Date?, trackEnd: Date?, pausedAt: NSNumber?, translation: String?,
                                  cover: Data?, textSize: Int, alignment: Int, noLyrics: Bool, withoutLyrics: Int,
                                  colors: Int, accent: String?, progressBar: Bool, explicitBadge: Bool,
                                  staleAfter: TimeInterval, showing id: String?) -> Bool {
        let tracks = titles.indices.map {
            SGLyricsAttributes.Track(title: titles[$0], artist: artists[$0], uri: uris[$0])
        }
        let initialState = SGLyricsAttributes.ContentState(
            view: SGLyricsAttributes.View(rawValue: view) ?? .lyrics, paused: paused,
            line: line, nextLine: nextLine, tracks: tracks,
            tab: SGLyricsAttributes.Tab(rawValue: tab) ?? .controls, title: title, artist: artist,
            shuffle: shuffle, repeatMode: repeatMode, timerEnd: timerEnd, timerEndOfTrack: timerEndOfTrack,
            tint: tint, trackStart: trackStart, trackEnd: trackEnd, pausedAt: pausedAt?.doubleValue,
            translation: translation, cover: cover, textSize: textSize, timerEndOfAlbum: timerEndOfAlbum,
            alignment: alignment, noLyrics: noLyrics, withoutLyrics: withoutLyrics, colors: colors, accent: accent,
            progressBar: progressBar, explicitBadge: explicitBadge ? true : nil)
        guard let state = MainActor.assumeIsolated({ fittedState(initialState) }) else { return false }
        let effectiveStaleAfter = staleAfter > 0 ? staleAfter : Self.staleAfter
        let content = ActivityContent(state: state, staleDate: Date(timeIntervalSinceNow: effectiveStaleAfter))
        if let id {
            queue(.update(id, content, background: inBackground, quiet: effectiveStaleAfter > Self.staleAfter))
            return true
        }
        guard canStart else {
            log.notice("[spotifyglass] live activity: activities are off for this app")
            return false
        }
        do {
            let id: String
            if #available(iOS 18.0, *) {
                let activity = try Activity.request(attributes: SGLyricsWatchAttributes(), content: content, pushType: nil)
                id = activity.id
                keep(activity)
                watchState(activity)
            } else {
                let activity = try Activity.request(attributes: SGLyricsAttributes(), content: content, pushType: nil)
                id = activity.id
                keep(activity)
                watchState(activity)
            }
            lastSent.withLock { $0 = (state, effectiveStaleAfter > Self.staleAfter) }
            UserDefaults.standard.set(["id": id, "at": Date()], forKey: startedKey)
            notifyStateChanged()
            log.notice("[spotifyglass] live activity: started \(id, privacy: .public)")
            return true
        } catch {
            log.error("[spotifyglass] live activity: request failed: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    // Named now, so an activity requested after this call is not ended with them.
    @objc public static func end() {
        let candidates = Activity<SGLyricsAttributes>.activities.map(\.id) + Activity<SGLyricsWatchAttributes>.activities.map(\.id)
        let ids = ending.withLock { ending in
            let ids = candidates.filter { !ending.contains($0) }
            ending.formUnion(ids)
            return ids
        }
        guard !ids.isEmpty else { return }
        known.withLock { if let entry = $0, ids.contains(entry.id) { $0 = nil } }
        notifyStateChanged()
        queue(.end(ids, background: inBackground))
    }

    // At termination: ends them all, past the queue, and holds the calling thread until they are ended,
    // two seconds at most, since the process is gone once the notification returns and an end still in
    // flight goes with it. The cap also keeps an ActivityKit that waits on the main thread from hanging it.
    @objc public static func endBeforeExit() {
        // Not showingID: one end() has named may not be ended yet.
        if !Activity<SGLyricsAttributes>.activities.contains(where: live) &&
           !Activity<SGLyricsWatchAttributes>.activities.contains(where: live) { return }
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            for activity in Activity<SGLyricsAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            for activity in Activity<SGLyricsWatchAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            done.signal()
        }
        if done.wait(timeout: .now() + 2) == .timedOut {
            log.notice("[spotifyglass] live activity: not ended in time at exit")
        }
    }
}
