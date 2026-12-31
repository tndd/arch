import AppKit
import ArchCore
import SwiftUI

@main @MainActor
struct HistoryMeasurement {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { await run(); exit(0) }
        app.run()
    }

    static func find(in view: NSView, where match: (NSView) -> Bool) -> NSView? {
        if match(view) { return view }
        for child in view.subviews {
            if let found = find(in: child, where: match) { return found }
        }
        return nil
    }

    static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
        let result = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        precondition(result == KERN_SUCCESS)
        return Double(info.phys_footprint) / 1_048_576
    }

    static func historyScroll(in view: NSView) -> NSScrollView? {
        find(in: view) {
            guard let scroll = $0 as? NSScrollView, let doc = scroll.documentView else { return false }
            return scroll.bounds.width > 500 && doc.bounds.height > scroll.bounds.height
        } as? NSScrollView
    }

    static func run() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = BrowserStore(stateFileURL: dir.appendingPathComponent("state.json"), enableWebKitCompilation: false)
        store.isSidebarVisible = true
        let now = Date()
        let count = Int(CommandLine.arguments[1])!
        store.history = (0..<(count - 1)).map { i in
            HistoryEntry(
                title: "履歴ページ \(i)", urlString: "https://site\(i % 80).example/page/\(i)",
                visitedAt: now.addingTimeInterval(Double(-60 * i)), spaceID: store.activeSpaceID
            )
        }
        store.historyRevision += 1
        store.recordHistory(title: "直近ページ", urlString: "https://last.example/page")
        store.isCommandBarPresented = false
        let view = NSHostingView(rootView: MainWindowView(store: store))
        let window = NSWindow(
            contentRect: NSRect(x: 20, y: 50, width: 1280, height: 720),
            styleMask: [.titled, .resizable, .closable, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.contentView = view
        window.acceptsMouseMovedEvents = true
        window.orderFront(nil)
        try? await Task.sleep(for: .milliseconds(Int(CommandLine.arguments[2])!))
        func panel() -> NSView? {
            find(in: view) { String(describing: type(of: $0)) == "LibraryDrawerSwipeHostNSView" }
        }
        let idle = footprint()
        var drawer = panel()
        print("memory initial", idle, "prepared", drawer != nil, view.bounds.size)
        if CommandLine.arguments.contains("pressure") {
            drawer = nil
            store.handleMemoryPressure(level: .warning)
            try? await Task.sleep(for: .milliseconds(900))
            print("memory pressure", footprint(), "prepared", panel() != nil)
            return
        }
        let start = CACurrentMediaTime()
        store.toggleHistoryDrawer()
        var first = -1.0, end = -1.0, last = -1.0
        var backwards = 0
        var listVisible = -1.0
        var list = historyScroll(in: view)
        while CACurrentMediaTime() - start < 2 {
            try? await Task.sleep(for: .milliseconds(2))
            if drawer == nil { drawer = panel() }
            guard let layer = drawer?.layer?.presentation(), let root = view.layer?.presentation() else { continue }
            let x = layer.convert(layer.bounds, to: root).maxX
            let ms = (CACurrentMediaTime() - start) * 1000
            if x > 0 && first < 0 { first = ms }
            if x > 0 && listVisible < 0 {
                if list == nil { list = historyScroll(in: view) }
                if let body = list?.layer?.presentation(), body.convert(body.bounds, to: root).maxX > 0 {
                    listVisible = ms
                }
            }
            if x < last - 0.5 { backwards += 1 }
            last = x
            if x >= 759.5 { end = ms; break }
        }
        precondition(first >= 0 && end >= first, "履歴パネルの表示を検出できません")
        print("trial 0", first, end, "backwards", backwards, "list", listVisible)
        try? await Task.sleep(for: .milliseconds(90))
        print("memory open", footprint())
        if CommandLine.arguments.contains("scroll") { await scroll(view) }
    }

    // 60Hz 相当の入力を送り、メインアクターで次の入力を処理できるまでの間隔を測る。
    static func scroll(_ view: NSView) async {
        guard let scroll = historyScroll(in: view), let doc = scroll.documentView else {
            fatalError("履歴リストがありません")
        }
        let clip = scroll.contentView
        let monitor = FrameMonitor()
        let link = view.displayLink(target: monitor, selector: #selector(FrameMonitor.tick))
        link.add(to: .main, forMode: .common)
        defer { link.invalidate() }
        var times = [Double]()
        var last = CACurrentMediaTime()
        var unchanged = 0
        for _ in 0..<300 {
            let y = clip.bounds.minY
            clip.scroll(to: NSPoint(x: 0, y: min(y + 460, max(0, doc.bounds.height - clip.bounds.height))))
            scroll.reflectScrolledClipView(clip)
            let delay = 1.0 / 60 - (CACurrentMediaTime() - last)
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) } else { await Task.yield() }
            let t = CACurrentMediaTime()
            times.append((t - last) * 1000)
            last = t
            unchanged = abs(clip.bounds.minY - y) < 1 ? unchanged + 1 : 0
            if unchanged > 3 { break }
        }
        monitor.report()
        times.sort()
        print("scroll", times.count, Int(clip.bounds.minY), Int(doc.bounds.height),
              times[times.count / 2], times[times.count * 95 / 100], times.last!)
        print("memory scrolled", footprint())
    }
}

// 物理ディスプレイ上の描画完了ではなく、メインスレッドの表示更新通知を観測する。
@MainActor
private final class FrameMonitor: NSObject {
    private var last: CFTimeInterval?
    private var intervals = [Double]()

    @objc func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        if let last { intervals.append((now - last) * 1000) }
        last = now
    }

    func report() {
        intervals.sort()
        let n = intervals.count
        guard n > 0 else { return }
        print("displayLink", n, intervals[n / 2], intervals[n * 95 / 100], intervals[n - 1])
    }
}
