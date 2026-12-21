import Foundation
import Testing
import WebKit
import ArchCore

// TEMPORARY diagnostic round 3 (Issue #1): order-controlled probes in a
// fresh process. (1) The tiny japan-trackers chunk compiles FIRST, before
// any large compile, to rule out store-state pollution. (2) Ascending
// prefixes of chunk 0 stop at the first failure, discriminating a dense
// poison rule from a size threshold. (3) Bisect the failing prefix.
@Suite("ChunkCompileDiagnostic")
struct ChunkCompileDiagnosticTests {
    @MainActor
    private func tryCompile(_ rules: [[String: Any]], _ label: String) async -> Bool {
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
        print("DIAG \(label): count=\(rules.count) ok=\(ok) \(errorText)")
        return ok
    }

    @MainActor
    @Test("Diagnose chunk compile failure round 3")
    func diagnose() async {
        var settings = AdBlockSettings()
        settings.disabledDomains = ["example.com"]
        settings.customFilters = "||custom-ad.test^\n##.custom-banner\nnews.test##.promo-box"
        let compiled = AdBlockEngine.buildRules(from: settings)
        print("DIAG chunks=\(compiled.contentRuleListJSONChunks.count) totalRules=\(compiled.ruleCount)")

        var chunks: [[[String: Any]]] = []
        for chunkJSON in compiled.contentRuleListJSONChunks {
            if let data = chunkJSON.data(using: .utf8),
               let rules = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
                chunks.append(rules)
            }
        }
        guard chunks.count == compiled.contentRuleListJSONChunks.count else {
            print("DIAG unparseable chunk")
            return
        }

        // Probe 1: the smallest network chunk (japan-trackers is chunk 5,
        // 4 rules; find any chunk with <= 30 rules and network filters).
        if let tiny = chunks.first(where: { $0.count <= 30 }) {
            _ = await tryCompile(tiny, "tiny-chunk-first")
        }

        // Probe 2: ascending prefixes of chunk 0.
        let chunk0 = chunks[0]
        var failingPrefix: [[String: Any]]?
        for size in [100, 250, 500, 1000, 2500, 5000, 10000, 20000, chunk0.count] where size <= chunk0.count {
            let prefix = Array(chunk0[..<size])
            let ok = await tryCompile(prefix, "prefix\(size)")
            if !ok {
                failingPrefix = prefix
                print("DIAG first failing prefix: \(size)")
                break
            }
        }

        // Probe 3: bisect the failing prefix to a single rule.
        if let failingPrefix {
            await bisect(failingPrefix, "prefix")
        } else {
            print("DIAG chunk0 compiles at full size in this process")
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
        if await tryCompile(left, "bisect-\(label)-L") == false {
            await bisect(left, "\(label)-L")
            return
        }
        let right = Array(rules[mid...])
        if await tryCompile(right, "bisect-\(label)-R") == false {
            await bisect(right, "\(label)-R")
            return
        }
        print("DIAG bisect-\(label): both halves compile but whole (\(rules.count)) fails — size/interaction effect")
    }
}
