// ResizeCoalescer — live resize reports a size many times a second; the guest should
// get the last one, once the window has settled, and never two at the same time.
//
// One worker task does all the waiting and applying. Requests only replace the pending
// size (and restart its settle wait): during a drag that is a handful of field writes
// and wakes nobody, instead of a fresh sleeping task per resize event.
//
// A guest can refuse a mode it will accept a moment later: a freshly booted guest's
// agent answers before its desktop session exists. A refused mode is tried again, with a
// growing wait, until it is taken, a newer size arrives, or the waits run out.
import Foundation
import OpenVMCore

actor ResizeCoalescer {
    typealias Mode = DisplayFit.Mode

    private let delay: Duration
    private let retryDelays: [Duration]
    private let sleep: @Sendable (Duration) async -> Void
    private let apply: @Sendable (Mode) async -> Bool
    private var pending: Mode?
    private var applied: Mode?
    /// How many retries the current size has used.
    private var retries = 0
    /// Bumped by every request. The worker compares it around its settle wait, so a
    /// size that arrived mid-wait restarts the wait instead of firing the old one.
    private var generation = 0
    /// How long the worker waits before its next attempt (settle delay or a retry backoff).
    private var nextWait: Duration
    /// The one worker. Nil while idle; the next request starts it again.
    private var worker: Task<Void, Never>?

    /// `delay` is how long to wait after the last change. `sleep` waits for a duration; a
    /// test supplies its own. `apply` says whether the guest took the mode.
    init(
        delay: Duration = .milliseconds(250),
        sleep: (@Sendable (Duration) async -> Void)? = nil,
        retryDelays: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15), .seconds(30)],
        apply: @escaping @Sendable (Mode) async -> Bool
    ) {
        self.delay = delay
        self.retryDelays = retryDelays
        self.sleep = sleep ?? { try? await Task.sleep(for: $0) }
        self.apply = apply
        self.nextWait = delay
    }

    func request(_ mode: Mode) {
        pending = mode
        retries = 0  // a new size starts afresh
        generation += 1
        nextWait = delay
        startWorkerIfNeeded()
    }

    /// The guest may have lost its mode (a resume, a restart): the next request is sent
    /// even if it equals the last one.
    func forget() { applied = nil }

    private func startWorkerIfNeeded() {
        guard worker == nil else { return }
        worker = Task { [self] in await run() }
    }

    /// Waits out each settle/backoff, applies at most one mode at a time, and exits
    /// when nothing is pending. Runs entirely on this actor between awaits, so
    /// `pending` can only change at the sleep/apply points — exactly where the loop
    /// re-reads it.
    private func run() async {
        while let mode = pending {
            let token = generation
            await sleep(nextWait)
            guard token == generation, pending == mode else { continue }  // superseded mid-wait: loop waits again
            pending = nil
            guard mode != applied else { continue }
            let taken = await apply(mode)
            if taken {
                applied = mode
                retries = 0
            }
            if pending != nil {
                // A size arrived while the guest was busy: it goes next, after the settle wait.
                nextWait = delay
            } else if !taken, retries < retryDelays.count {
                // Refused, and nothing newer is waiting: try this one again, later.
                pending = mode
                nextWait = retryDelays[retries]
                retries += 1
            }
        }
        worker = nil
    }
}
