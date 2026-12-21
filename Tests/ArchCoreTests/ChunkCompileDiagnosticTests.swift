import Foundation
import Testing
import WebKit
import ArchCore

// TEMPORARY diagnostic (Issue #1 chunk compile investigation): finds why
// WKContentRuleListStore rejects the bundled chunks — size threshold or
// specific poison rules — by probing prefixes and bisecting to the first
// failing rule, printing the real NSError for each attempt.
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
                    continuation.resume(returning: (false, "\(error.domain) code=\(error.code) \(error.localizedDescription) userInfo=\(error.userInfo)"))
                } else {
                    continuation.resume(returning: (list != nil, ""))
                }
            }
        }
        print("DIAG \(label): count=\(rules.count) ok=\(ok) \(errorText)")
        return ok
    }

    @MainActor
    @Test("Diagnose chunk compile failure")
    func diagnose() async {
        var settings = AdBlockSettings()
        settings.disabledDomains = ["example.com"]
        settings.customFilters = "||custom-ad.test^\n##.custom-banner\nnews.test##.promo-box"
        let compiled = AdBlockEngine.buildRules(from: settings)
        print("DIAG chunks=\(compiled.contentRuleListJSONChunks.count) totalRules=\(compiled.ruleCount)")
        guard let firstChunkJSON = compiled.contentRuleListJSONChunks.first,
              let data = firstChunkJSON.data(using: .utf8),
              let chunk = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            print("DIAG: no first chunk")
            return
        }
        print("DIAG chunk0 rules=\(chunk.count)")

        // Probe 1: progressive prefixes — is there a size threshold?
        for size in [10, 50, 100, 250, 500, 1000, 2500, 5000, 10000, 20000] where size < chunk.count {
            let ok = await tryCompile(Array(chunk[..<size]), "prefix\(size)")
            if !ok {
                print("DIAG threshold: first failing prefix size \(size)")
                break
            }
        }

        // Probe 2: bisect to the first failing single rule.
        await bisect(chunk, "chunk0")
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
        let leftOK = await tryCompile(left, "bisect-\(label)-L")
        if !leftOK {
            await bisect(left, "\(label)-L")
            return
        }
        let right = Array(rules[mid...])
        let rightOK = await tryCompile(right, "bisect-\(label)-R")
        if !rightOK {
            await bisect(right, "\(label)-R")
            return
        }
        print("DIAG bisect-\(label): both halves compile but whole (\(rules.count)) fails — size/interaction effect at this level")
    }
}
