import Foundation

/// Decides which jobs may take a place now. Pure, so the rules are tested
/// without audio or network.
///
/// Rules, in order of the candidates (oldest first):
/// - A job on this Mac waits while a recording is in progress.
/// - A job never starts while another job for its session runs, and never
///   passes an older waiting job for its session (a summary waits for its
///   transcript).
/// - A lane runs at most its limit. A job that cannot start does not stop a
///   later job of another lane.
enum LaneScheduler {
    struct Candidate: Equatable {
        let id: UUID
        /// Standardized session path.
        let session: String
        let lane: ProcessingLane
        /// True for a running job that moves to its next stage: it already
        /// owns its session.
        let ownsSession: Bool
    }

    enum BlockReason: Equatable {
        case recording
        case sessionBusy
        case laneFull
    }

    struct Decision: Equatable {
        var granted: [UUID] = []
        var blocked: [UUID: BlockReason] = [:]
    }

    /// - Parameters:
    ///   - candidates: jobs that want a place, oldest first.
    ///   - occupied: places in use per lane.
    ///   - busySessions: sessions of running jobs.
    static func decide(
        candidates: [Candidate],
        occupied: [ProcessingLane: Int],
        busySessions: Set<String>,
        recordingActive: Bool,
        limits: ConcurrencyLimits,
    ) -> Decision {
        var decision = Decision()
        var used = occupied
        var busy = busySessions
        // Sessions with an older job still waiting: later jobs for them wait too.
        var held: Set<String> = []
        for candidate in candidates {
            if !candidate.ownsSession, busy.contains(candidate.session) || held.contains(candidate.session) {
                decision.blocked[candidate.id] = .sessionBusy
                held.insert(candidate.session)
                continue
            }
            if candidate.lane == .local, recordingActive {
                decision.blocked[candidate.id] = .recording
                held.insert(candidate.session)
                continue
            }
            guard used[candidate.lane, default: 0] < limits.limit(for: candidate.lane) else {
                decision.blocked[candidate.id] = .laneFull
                held.insert(candidate.session)
                continue
            }
            used[candidate.lane, default: 0] += 1
            busy.insert(candidate.session)
            decision.granted.append(candidate.id)
        }
        return decision
    }
}
