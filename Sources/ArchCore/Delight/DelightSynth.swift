import Foundation

internal enum DelightSound: Hashable, Sendable {
    case close(step: Int)
    case sweep(DelightSweep)
    case sparkle
}

/// 効果音の波形を計算で作る。音声ファイルは持たない。
internal enum DelightSynth {
    static let sampleRate = 44_100.0
    /// 続けて鳴らしても濁らない五音音階。
    private static let scale = [0, 2, 4, 7, 9]

    static func frequency(step: Int) -> Double {
        let semitones = scale[step % scale.count] + 12 * (step / scale.count)
        return 523.25 * pow(2, Double(semitones) / 12)
    }

    static func samples(for sound: DelightSound) -> [Float] {
        switch sound {
        case .close(let step):
            var out = silence(0.24)
            pluck(&out, at: 0, frequency: frequency(step: step), gain: 0.20 + 0.008 * Double(step))
            return out
        case .sweep(let sweep):
            var out = silence(sweep.thudTime + 0.5)
            for index in 0..<sweep.count {
                // 件数が音階より多いときは、全体を使って上がりきるようにならす。
                let step = sweep.count <= 10 ? index : index * 9 / (sweep.count - 1)
                pluck(&out, at: Double(index) * sweep.interval, frequency: frequency(step: step), gain: 0.13)
            }
            thud(&out, at: sweep.thudTime)
            return out
        case .sparkle:
            var out = silence(0.7)
            for (index, step) in [5, 7, 9, 12].enumerated() {
                pluck(&out, at: Double(index) * 0.06, frequency: frequency(step: step), gain: 0.11, decay: 0.12)
            }
            return out
        }
    }

    /// 16 bit モノラルの WAV。
    static func wav(_ samples: [Float]) -> Data {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let byteCount = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8))
        append(36 + byteCount)
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(sampleRate))
        append(UInt32(sampleRate) * 2)
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: Array("data".utf8))
        append(byteCount)
        for sample in samples { append(Int16(max(-1, min(1, sample)) * 32_767)) }
        return data
    }

    private static func silence(_ duration: Double) -> [Float] {
        [Float](repeating: 0, count: Int(duration * sampleRate))
    }

    private static func pluck(
        _ out: inout [Float], at start: Double, frequency: Double, gain: Double, decay: Double = 0.05
    ) {
        mix(&out, at: start, length: decay * 7) { t in
            let phase = 2 * Double.pi * frequency * t
            return gain * exp(-t / decay) * (sin(phase) + 0.25 * sin(phase * 2) * exp(-t / 0.02))
        }
    }

    /// 高い音から低い音へ落ちる「トン」。
    private static func thud(_ out: inout [Float], at start: Double) {
        mix(&out, at: start, length: 0.42) { t in
            let phase = 2 * Double.pi * (72 * t + 90 * 0.03 * (1 - exp(-t / 0.03)))
            return 0.55 * exp(-t / 0.085) * sin(phase)
        }
    }

    private static func mix(_ out: inout [Float], at start: Double, length: Double, _ wave: (Double) -> Double) {
        let first = Int(start * sampleRate)
        let count = min(Int(length * sampleRate), out.count - first)
        guard count > 0 else { return }
        for index in 0..<count {
            let t = Double(index) / sampleRate
            // 立ち上がりと終わりをなだらかにして、プツッという雑音を防ぐ。
            let edge = min(1, t / 0.002, Double(count - index) / sampleRate / 0.004)
            out[first + index] += Float(wave(t) * edge)
        }
    }
}
