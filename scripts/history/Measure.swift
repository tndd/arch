import AppKit
import ArchCore
import SwiftUI
import WebKit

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
        if CommandLine.arguments.contains("titles") {
            // about:blank は履歴の対象外。WebKitからのタイトル変更だけを連続させる。
            window.makeKeyAndOrderFront(nil)
            store.openTab(url: URL(string: "about:blank")!)
            try? await Task.sleep(for: .milliseconds(600))
            guard let web = store.displayedManagedTab?.webView else { fatalError("ページがありません") }
            web.loadHTMLString("""
                <title>Local</title><script>setInterval(()=>document.title='tick'+Date.now(),100)</script>
                """ + String(repeating: "<div style='padding:12px;background:linear-gradient(90deg,cyan,white)'>Test</div>", count: 300),
                baseURL: nil)
            try? await Task.sleep(for: .milliseconds(1800))
            let revision = store.historyRevision
            let initialTitle = web.title
            precondition(web.window != nil && initialTitle?.hasPrefix("tick") == true)
            await measureMotion(store: store, view: view, panel: panel, rounds: Int(CommandLine.arguments[4])!, modes: ["titles"])
            precondition(store.historyRevision == revision && web.title != initialTitle)
            return
        }
        if CommandLine.arguments.contains("motion") {
            await measureMotion(store: store, view: view, panel: panel, rounds: Int(CommandLine.arguments[4])!)
            return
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

    // 各回の閉じ後にパネルの再準備を待ち、更新のタイミングだけを変える。
    // 座標は presentation layer のサンプル。描画完了を直接測るものではない。
    static func measureMotion(store: BrowserStore, view: NSView, panel: () -> NSView?, rounds: Int,
                              modes: [String] = ["idle", "insert", "title", "during", "closing"]) async {
        for i in 0..<rounds {
            for mode in modes {
                if mode == "titles", let web = store.displayedManagedTab?.webView {
                    view.window?.makeFirstResponder(web)
                }
                if mode == "insert" {
                    store.recordHistory(title: "新規", urlString: "https://added.example/\(i)")
                } else if mode == "title" {
                    store.recordHistory(title: "変更", urlString: store.history[0].urlString)
                }
                try? await Task.sleep(for: .milliseconds(100))
                let ready = panel() != nil
                for opening in [true, false] {
                    let start = CACurrentMediaTime()
                    let monitor = FrameMonitor()
                    let link = view.displayLink(target: monitor, selector: #selector(FrameMonitor.tick))
                    link.add(to: .main, forMode: .common)
                    store.toggleHistoryDrawer()
                    var first = -1, end = -1, gap = 0, last = 0, change = -1
                    var previous = opening ? 0 : 760
                    var largestStep = 0
                    var host = panel()
                    while CACurrentMediaTime() - start < 0.6 {
                        try? await Task.sleep(for: .milliseconds(2))
                        let ms = Int((CACurrentMediaTime() - start) * 1000)
                        if change < 0, ms >= 90, mode == (opening ? "during" : "closing") {
                            store.recordHistory(title: "\(mode) \(i)", urlString: store.history[0].urlString)
                            change = Int((CACurrentMediaTime() - start) * 1000) - ms
                        }
                        if host == nil { host = panel() }
                        guard let layer = host?.layer?.presentation(), host?.window != nil,
                              let root = view.layer?.presentation() else {
                            if first >= 0 && !opening { end = ms; break }
                            continue
                        }
                        let x = Int(layer.convert(layer.bounds, to: root).maxX.rounded())
                        if x != previous {
                            if first < 0 { first = ms } else { gap = max(gap, ms - last) }
                            last = ms
                            largestStep = max(largestStep, abs(x - previous))
                            previous = x
                        }
                        // 閉じる終端は、全幅から移動距離40ptを引いた位置 (#172)。
                        if opening ? x >= 759 : x <= 721 { end = ms; break }
                    }
                    link.invalidate()
                    precondition(first >= 0 && end >= first, "開閉を検出できません: \(mode)")
                    print(mode, opening ? "open" : "close", ready, first, end, gap, monitor.maximum, change, largestStep, previous)
                    try? await Task.sleep(for: .milliseconds(opening ? 120 : 650))
                }
            }
        }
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

    var maximum: Int { Int(intervals.max() ?? 0) }
    func report() {
        intervals.sort()
        let n = intervals.count
        guard n > 0 else { return }
        print("displayLink", n, intervals[n / 2], intervals[n * 95 / 100], intervals[n - 1])
    }
}
