import Foundation
import Testing
import WebKit
import ArchCore

// TEMPORARY diagnostic round 2 (Issue #1): per-chunk compile results,
// window scan of the first failing chunk, and bisection to a poison rule.
@Suite("ChunkCompileDiagnostic")
struct ChunkCompileDiagnosticTests {
    @MainActor
    private func tryCompile(_ rules: [[String: Any]], _ label: String, verbose: Bool = true) async -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: rules, options: []),
              let json = String(data: data, encoding: .utf8),
              let store = WKContentRuleListStore.default() else {
            print("DIAG \(label): could not serialize / no store")
            return false
        }
        let identifier = "diag.\(UUID().uuidString)"
        let (ok, errorText): (Bool, String) = await withCheckedContinuation { continuation in
            store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json) { list, error in
                if let error = error as NSError? {
                    continuation.resume(returning: (false, "\(error.domain) code=\(error.code) \(error.userInfo)"))
                } else {
                    continuation.resume(returning: (list != nil, ""))
                }
            }
        }
        if verbose {
            print("DIAG \(label): count=\(rules.count) ok=\(ok) \(errorText)")
        }
        return ok
    }

    @MainActor
    @Test("Diagnose chunk compile failure round 2")
    func diagnose() async {
        var settings = AdBlockSettings()
        settings.disabledDomains = ["example.com"]
        settings.customFilters = "||custom-ad.test^\n##.custom-banner\nnews.test##.promo-box"
        let compiled = AdBlockEngine.buildRules(from: settings)
        print("DIAG chunks=\(compiled.contentRuleListJSONChunks.count) totalRules=\(compiled.ruleCount)")

        var firstFailing: (index: Int, rules: [[String: Any]])?
        for (index, chunkJSON) in compiled.contentRuleListJSONChunks.enumerated() {
            guard let data = chunkJSON.data(using: .utf8),
                  let rules = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
                print("DIAG chunk\(index): unparseable")
                continue
            }
            let first = rules.first?["trigger"] as? [String: Any]
            let firstFilter = (first?["url-filter"] as? String) ?? "?"
            let ok = await tryCompile(rules, "chunk\(index)")
            print("DIAG chunk\(index) firstFilter=\(firstFilter.prefix(80))")
            if !ok && firstFailing == nil {
                firstFailing = (index, rules)
            }
        }

        guard let (failIndex, failRules) = firstFailing else {
            print("DIAG all chunks compile")
            return
        }

        // Window scan: how dense is the poison in this chunk?
        let windowSize = 500
        var failWindows: [Int] = []
        var start = 0
        var windowIndex = 0
        while start < failRules.count {
            let window = Array(failRules[start..<min(start + windowSize, failRules.count)])
            let ok = await tryCompile(window, "win", verbose: false)
            if !ok { failWindows.append(windowIndex) }
            start += windowSize
            windowIndex += 1
        }
        print("DIAG chunk\(failIndex) windows=\(windowIndex) failingWindows=\(failWindows.count) firstFailing=\(failWindows.prefix(10))")

        // Bisect the first failing window to a single poison rule.
        if let w = failWindows.first {
            let window = Array(failRules[(w * windowSize)..<min((w + 1) * windowSize, failRules.count)])
            await bisect(window, "chunk\(failIndex)-win\(w)")
        }
    }

    @MainActor
    private func bisect(_ rules: [[String: Any]], _ label: String) async {
        let ok = await tryCompile(rules, "bisect-\(label)")
        if ok { return }
        if rules.count == 1 {
            let json = (try? JSONSerialization.data(withJSONObject: rules[0], options: [.sortedKeys]))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "?"
            print("DIAG POISON RULE: \(json)")
            return
        }
        let mid = rules.count / 2
        let left = Array(rules[..<mid])
        if await tryCompile(left, "bisect-\(label)-L", verbose: false) == false {
            await bisect(left, "\(label)-L")
            return
        }
        let right = Array(rules[mid...])
        if await tryCompile(right, "bisect-\(label)-R", verbose: false) == false {
            await bisect(right, "\(label)-R")
            return
        }
        print("DIAG bisect-\(label): both halves compile but whole (\(rules.count)) fails — size/interaction effect")
    }
}
