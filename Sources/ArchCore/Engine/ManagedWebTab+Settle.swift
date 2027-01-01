import AppKit
import WebKit

/// 画面を小さな濃淡画像に縮めたもの。白紙かどうかと、変化が止まったかの判定だけに使う。
struct PageFingerprint: Equatable {
    static let width = 160
    static let height = 100
    /// この濃さ以内の違いは同じ色とみなす。
    private static let tolerance = 8

    let pixels: [UInt8]

    init(pixels: [UInt8]) {
        self.pixels = pixels
    }

    init?(image: NSImage) {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        var buffer = [UInt8](repeating: 0, count: Self.width * Self.height)
        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress, width: Self.width, height: Self.height,
                bitsPerComponent: 8, bytesPerRow: Self.width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: Self.width, height: Self.height))
            return true
        }
        guard drawn else { return nil }
        pixels = buffer
    }

    /// ほぼ一色（読み込み前の白紙や暗い下地だけ）の画面。
    var isBlank: Bool {
        var histogram = [Int](repeating: 0, count: 256)
        for pixel in pixels { histogram[Int(pixel)] += 1 }
        let dominant = histogram.indices.max { histogram[$0] < histogram[$1] } ?? 0
        let others = pixels.count { abs(Int($0) - dominant) > Self.tolerance }
        return others * 500 < pixels.count // 0.2% 未満
    }

    /// 0.5% を超える画素が変わったか。カーソルの点滅程度は無視する。
    func differs(from other: PageFingerprint) -> Bool {
        guard pixels.count == other.pixels.count else { return true }
        let changed = zip(pixels, other.pixels).count { abs(Int($0) - Int($1)) > Self.tolerance }
        return changed * 200 > pixels.count
    }
}

extension ManagedWebTab {
    /// 通信の監視ができない環境では、画面とスクリプトの状態だけで判定するため true を返す。
    func isNetworkQuiet(for duration: Duration) -> Bool {
        resourceObserver?.isQuiet(for: duration) ?? true
    }

    /// 最初の読み込みを始めてからの時間（ミリ秒）。
    var millisecondsSinceInitialLoadStart: Int? {
        guard let initialLoadStartedAt else { return nil }
        let elapsed = (ContinuousClock.now - initialLoadStartedAt).components
        return Int(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)
    }

    /// 非表示のままでも撮れる。撮れない場合や応答がない場合は nil。
    func capturePageFingerprint(timeout: Duration = .seconds(3)) async -> PageFingerprint? {
        guard !WebKitSPI.isSuspendedOrSuspending(webView), !webView.bounds.isEmpty else { return nil }
        let configuration = WKSnapshotConfiguration()
        configuration.snapshotWidth = NSNumber(value: PageFingerprint.width)
        return await withCheckedContinuation { continuation in
            let reply = SnapshotReply(continuation)
            let dispatched = WebKitSPI.performSafely("capturePageFingerprint") {
                webView.takeSnapshot(with: configuration) { image, _ in
                    reply.finish(image.flatMap(PageFingerprint.init(image:)))
                }
            }
            if !dispatched { reply.finish(nil) }
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                reply.finish(nil)
            }
        }
    }
}

/// 撮影の完了と時間切れのうち、先に来た方だけを返す。
@MainActor
private final class SnapshotReply {
    private var continuation: CheckedContinuation<PageFingerprint?, Never>?

    init(_ continuation: CheckedContinuation<PageFingerprint?, Never>) {
        self.continuation = continuation
    }

    func finish(_ fingerprint: PageFingerprint?) {
        continuation?.resume(returning: fingerprint)
        continuation = nil
    }
}
