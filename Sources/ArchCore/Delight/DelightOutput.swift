import AppKit
import AVFoundation

internal enum DelightHaptic: Equatable, Sendable {
    case tick
    case thud
}

/// 音と触覚の出口。テストでは差し替える。
@MainActor
internal protocol DelightOutput: AnyObject {
    func play(_ sound: DelightSound)
    func stopSounds()
    func tap(_ haptic: DelightHaptic)
}

@MainActor
internal final class SystemDelightOutput: DelightOutput {
    private let audio = DelightAudioPlayer()

    func play(_ sound: DelightSound) { audio.play(sound) }
    func stopSounds() { audio.stop() }

    func tap(_ haptic: DelightHaptic) {
        NSHapticFeedbackManager.defaultPerformer.perform(
            haptic == .tick ? .alignment : .levelChange, performanceTime: .now
        )
    }
}

/// 音の用意と再生は専用のキューで行い、操作を待たせない。中の状態はこのキューだけが触る。
private final class DelightAudioPlayer: @unchecked Sendable {
    private static let maxVoices = 8

    private let queue = DispatchQueue(label: "dev.arch.delight-audio", qos: .userInteractive)
    private var cache: [DelightSound: Data] = [:]
    private var voices: [AVAudioPlayer] = []

    func play(_ sound: DelightSound) {
        queue.async { [self] in
            let data = cache[sound] ?? DelightSynth.wav(DelightSynth.samples(for: sound))
            cache[sound] = data
            guard let player = try? AVAudioPlayer(data: data, fileTypeHint: AVFileType.wav.rawValue) else { return }
            voices.removeAll { !$0.isPlaying }
            if voices.count >= Self.maxVoices { voices.removeFirst().stop() }
            voices.append(player)
            player.play()
        }
    }

    func stop() {
        queue.async { [self] in
            voices.forEach { $0.stop() }
            voices.removeAll()
        }
    }
}
