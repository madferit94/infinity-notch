import AVFAudio
import Foundation
import InfinityCore

/// Each stone has its own voice so an arrival can sound while another stone is ringing.
final class LocalCuePlayer: NSObject, AVAudioPlayerDelegate {
    enum Cue: Hashable {
        case activation(Stone), seated, snap

        var name: String {
            switch self {
            case .activation(let stone): return "activation." + stone.rawValue
            case .seated: return "seated"
            case .snap: return "snap"
            }
        }
    }
    private var players: [Cue: AVAudioPlayer] = [:]
    struct Playback {
        let endsAt: TimeInterval
        let cancel: () -> Void
    }
    var playbackAccepted: ((Cue, TimeInterval) -> Void)?
    var didFinish: ((Cue, Bool) -> Void)?

    @discardableResult
    func prepare(_ cue: Cue) -> AVAudioPlayer? {
        if let player = players[cue] { return player }
        let name = cue == .snap ? "snap" : "stone"
        let custom = RuntimePaths().support.appendingPathComponent("Sounds/\(name).wav")
        let bundled = Bundle.main.url(forResource: name, withExtension: "wav", subdirectory: "Sounds")
        for url in [custom, bundled].compactMap({ $0 }) {
            guard let player = try? AVAudioPlayer(contentsOf: url) else { continue }
            if case .activation = cue { player.volume = 0.26 }
            guard player.prepareToPlay() else { continue }
            player.delegate = self
            players[cue] = player
            return player
        }
        return nil
    }

    func activate(_ stones: [Stone]) {
        let cues = stones.map(Cue.activation)
        for cue in cues { prepare(cue) }
        let now = ProcessInfo.processInfo.systemUptime
        for (i, cue) in cues.enumerated() {
            schedule(cue, at: now + Double(i) * 0.13)
        }
    }

    @discardableResult
    func schedule(_ cue: Cue, at time: TimeInterval) -> Playback? {
        guard let player = prepare(cue) else { return nil }
        if player.isPlaying { player.stop() }
        player.currentTime = 0
        let now = ProcessInfo.processInfo.systemUptime
        guard player.play(atTime: player.deviceCurrentTime + max(0, time - now)) else { return nil }
        playbackAccepted?(cue, max(now, time))
        return Playback(endsAt: max(now, time) + player.duration) { [weak player] in
            if cue != .snap || ProcessInfo.processInfo.systemUptime < time { player?.stop() }
        }
    }

    func elapsedPlayback(of cue: Cue) -> TimeInterval? {
        guard let player = players[cue], player.isPlaying else { return nil }
        return player.currentTime
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        if let cue = players.first(where: { $0.value === player })?.key { didFinish?(cue, flag) }
    }
}
