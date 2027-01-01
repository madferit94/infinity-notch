import Foundation

public enum SnapPhase: String, Sendable {
    case gather, receive, hold, release, flash, returning, complete, failed, noop, attention, waiting
}

public enum GauntletPose: String, Sendable {
    case rest, receive, closing, hold, flick, release
}

/// 검증된 저장의 마지막 장면. 노치의 실제 스톤 상태에는 영향을 주지 않는다.
public struct StoneDissolve: Sendable {
    public struct Grain: Sendable {
        public let x, y, size, alpha: Double
    }
    public static let duration = 0.56
    public static let count = 12
    public let progress: Double
    public let grains: [Grain]
    public var opacity: Double { 1 - progress * progress * (3 - 2 * progress) }

    init(elapsed: Double, reduced: Bool) {
        let p = min(1, max(0, elapsed / Self.duration))
        progress = p
        guard !reduced, p > 0, p < 1 else { grains = []; return }
        // 같은 시각에는 같은 조각을 그린다. 작은 조각부터 떠오르며 옆으로 흩어진다.
        grains = (0..<Self.count).map { i in
            let angle = Double(i) * 2.39996
            let speed = 0.65 + Double(i % 5) * 0.14
            let radius = 0.10 + p * speed * 0.48
            let x = cos(angle) * radius + p * p * 0.38
            let y = sin(angle) * radius + p * speed * 0.97
            return Grain(x: x, y: y, size: (0.026 + 0.009 * Double(i % 3)) * (1 - 0.6 * p),
                         alpha: min(1, p * 5) * (1 - p * p))
        }
    }
}

public struct SnapFrame: Sendable {
    public internal(set) var dissolve: StoneDissolve? = nil
    public let phase: SnapPhase
    public let progress: Double
    public internal(set) var energyProgress: Double? = nil
    /// Finger travel from an open hand to thumb/middle contact, independent of stone travel.
    public internal(set) var gripProgress: Double = 1

    public var gauntletPose: GauntletPose {
        switch phase {
        case .gather: return .receive
        case .receive: return gripProgress < 0.52 ? .receive : .closing
        case .hold:
            if gripProgress < 0.26 { return .receive }
            return gripProgress < 0.94 ? .closing : .hold
        case .attention, .failed: return .hold
        case .release: return progress < 0.46 ? .flick : .release
        case .flash: return .release
        case .returning: return progress < 0.18 ? .release : .rest
        case .complete, .noop, .waiting: return .rest
        }
    }
}

/// Playback time can advance the choreography only up to the contact pose until a matching ledger receipt arrives.
public struct SnapSequence: Sendable {
    public let started: TimeInterval
    public let participants: [Stone]
    public let session: String
    public let mounted: Set<Stone>
    public let expectedSessions: Set<String>
    public let fillsGauntlet: Bool
    /// A preview saves nothing and waits for no receipt, so it plays through the release on its own clock.
    /// `outcome` stays nil: a preview never reports a save, and its view always carries the preview label.
    public let rehearsal: Bool
    private static let actionPace = 2.2
    private static let seatingTime = 0.45
    private static let surgeTime = 0.50
    public let seatingSoundDuration: TimeInterval
    private var surgeDuration: TimeInterval { max(Self.surgeTime, seatingSoundDuration / Self.actionPace) }
    /// Every snap seats its stones with the hand open, then pinches before the release, whether or not
    /// the gauntlet is full. Only a full gauntlet adds the energy surge and the seating sound.
    private var releaseDelay: Double { Self.seatingTime + surgeDuration }
    public var earliestActionRelease: TimeInterval { started + releaseDelay * Self.actionPace }
    public func seatingSoundTime(reducedMotion: Bool) -> TimeInterval? {
        guard fillsGauntlet, seatingSoundDuration > 0, outcome == nil || outcome == .verified else { return nil }
        return reducedMotion ? started : started + Self.seatingTime * Self.actionPace
    }
    public func snapSoundTime(reducedMotion: Bool) -> TimeInterval? {
        guard outcome == .verified, let finished else { return nil }
        return max(reducedMotion ? started + seatingSoundDuration : earliestActionRelease, finished)
    }
    public private(set) var outcome: SnapStatus?
    public private(set) var finished: TimeInterval?
    public init(started: TimeInterval, session: String, participants: [Stone], mounted: Set<Stone> = [],
                expectedSessions: Set<String>? = nil, seatingSoundDuration: TimeInterval = 0,
                rehearsal: Bool = false) {
        self.rehearsal = rehearsal
        self.started = started; self.session = session; self.participants = participants
        self.mounted = mounted
        self.expectedSessions = expectedSessions ?? [session]
        fillsGauntlet = !participants.isEmpty && mounted.union(participants).count == Stone.allCases.count
        self.seatingSoundDuration = fillsGauntlet && seatingSoundDuration.isFinite ? max(0, seatingSoundDuration) : 0
    }

    public mutating func finish(_ result: SnapResult, ledger: SnapCoordinator, at time: TimeInterval) {
        guard outcome == nil, !rehearsal else { return }
        finished = max(started, time)
        if result.status == .verified {
            guard let id = result.snapId, (try? ledger.verifiedSnapshot(id, includesAll: expectedSessions)) == true else {
                outcome = .needsAttention
                return
            }
        }
        outcome = result.status
    }

    public mutating func fail(at time: TimeInterval) {
        guard outcome == nil, !rehearsal else { return }
        finished = max(started, time); outcome = .failed
    }

    /// 손이 돌아오고 완료 문구를 먼저 보여 준다. 미리보기에는 검증 결과가 없다.
    public func dissolveStart(reduced: Bool) -> TimeInterval? {
        guard !rehearsal, let release = snapSoundTime(reducedMotion: reduced) else { return nil }
        return release + (reduced ? 0 : 0.60 * Self.actionPace) + 0.20
    }

    /// Give the out-of-panel gesture more screen time. Map the receipt onto the
    /// same clock so a slow write can hold indefinitely and a failure interrupts immediately.
    public func actionFrame(at time: TimeInterval, reduced: Bool) -> SnapFrame {
        let pace = Self.actionPace
        var playback = self
        playback.finished = finished.map { started + ($0-started)/pace }
        var frame = playback.frame(at: started+(time-started)/pace, reduced: reduced)
        if frame.phase == .complete, let start = dissolveStart(reduced: reduced), time >= start {
            frame.dissolve = StoneDissolve(elapsed: time - start, reduced: reduced)
        }
        return frame
    }

    public func frame(at time: TimeInterval, reduced: Bool) -> SnapFrame {
        let elapsed = max(0, time - started)
        let finished = rehearsal ? started : self.finished
        let outcome = rehearsal ? .verified : self.outcome
        if let finished, time >= finished, let outcome {
            switch outcome {
            case .failed: return SnapFrame(phase: .failed, progress: 1)
            case .needsAttention: return SnapFrame(phase: .attention, progress: 1)
            case .waiting: return SnapFrame(phase: .waiting, progress: 1)
            case .noop: return SnapFrame(phase: .noop, progress: reduced ? 1 : min(1, (time - finished) / 0.24))
            case .verified:
                if reduced {
                    return SnapFrame(phase: elapsed < seatingSoundDuration / Self.actionPace ? .hold : .complete,
                                     progress: 1, gripProgress: fillsGauntlet ? 0 : 1)
                }
                let sinceRelease = time - max(finished, started + releaseDelay)
                if sinceRelease >= 0 {
                    if sinceRelease < 0.09 { return SnapFrame(phase: .release, progress: sinceRelease / 0.09) }
                    if sinceRelease < 0.23 { return SnapFrame(phase: .flash, progress: (sinceRelease - 0.09) / 0.14) }
                    if sinceRelease < 0.60 { return SnapFrame(phase: .returning, progress: (sinceRelease - 0.23) / 0.37) }
                    return SnapFrame(phase: .complete, progress: 1)
                }
            }
        }
        if !reduced && elapsed < 0.22 { return SnapFrame(phase: .gather, progress: elapsed / 0.22) }
        if !reduced && elapsed < Self.seatingTime {
            let p = (elapsed - 0.22) / (Self.seatingTime - 0.22)
            return SnapFrame(phase: .receive, progress: p, gripProgress: 0)
        }
        var hold = SnapFrame(phase: .hold, progress: 1, gripProgress: reduced && fillsGauntlet ? 0 : 1)
        if !reduced && elapsed < releaseDelay {
            let surge = (elapsed - Self.seatingTime) / surgeDuration
            if fillsGauntlet { hold.energyProgress = surge }
            // The thumb stays open while its light crosses the dorsal plate, then meets the middle finger.
            hold.gripProgress = min(1, max(0, (surge - 0.60) / 0.40))
        }
        return hold
    }
}

/// Nil means an empty setting. Zero is a waiting stone at the rail, one is seated.
public func gauntletTravel(state: StoneState, participates: Bool, frame: SnapFrame?,
                           stagger: Double = 0) -> Double? {
    guard participates, let frame else {
        switch state {
        case .synced: return 1
        case .dormant: return nil
        default: return 0
        }
    }
    switch frame.phase {
    case .gather: return 0.35 * frame.progress
    case .receive:
        let delay = min(0.45, max(0, stagger))
        let t = min(1, max(0, (frame.progress - delay) / (1 - delay)))
        return 0.35 + 0.65 * t*t*(3 - 2*t)
    case .hold, .release, .flash, .returning, .complete: return 1
    case .failed, .attention, .noop, .waiting: return state == .synced ? 1 : 0
    }
}
