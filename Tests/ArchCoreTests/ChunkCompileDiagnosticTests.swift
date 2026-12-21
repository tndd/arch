import Foundation
import Testing
import WebKit
import ArchCore

// TEMPORARY diagnostic round 4 (Issue #1): single-rule isolation battery.
// Each case is one rule compiled on its own, in a fixed order, so the
// pass/fail pattern names the toxic ingredient (url-filter shape,
// load-type, resource-type, unless-domain, or a combination).
@Suite("ChunkCompileDiagnostic")
struct ChunkCompileDiagnosticTests {
    @MainActor
    private func tryCompile(_ rules: [[String: Any]], _ label: String) async {
        guard let data = try? JSONSerialization.data(withJSONObject: rules, options: []),
              let json = String(data: data, encoding: .utf8),
              let store = WKContentRuleListStore.default() else {
            print("DIAG \(label): could not serialize / no store")
            return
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
        print("DIAG \(label): ok=\(ok) \(errorText)")
    }

    private func rule(filter: String, loadType: [String]? = nil, resourceType: [String]? = nil, unless: [String]? = nil) -> [[String: Any]] {
        var trigger: [String: Any] = ["url-filter": filter]
        if let loadType { trigger["load-type"] = loadType }
        if let resourceType { trigger["resource-type"] = resourceType }
        if let unless { trigger["unless-domain"] = unless }
        return [["trigger": trigger, "action": ["type": "block"]]]
    }

    @MainActor
    @Test("Single rule isolation battery")
    func battery() async {
        let hostFilter = "^https?://([^/]+\\.)?microad\\.jp([^a-zA-Z0-9_\\-.%]|$)"
        let pathFilter = "/openrtb2/auction([^a-zA-Z0-9_\\-.%]|$)"
        let unlessEx = ["*example.com"]

        // japan-ads rule, exactly as the app builds it (load-type + layered unless-domain)
        await tryCompile(rule(filter: hostFilter, loadType: ["third-party"], unless: unlessEx), "A host+loadtype+unless")
        await tryCompile(rule(filter: hostFilter, loadType: ["third-party"]), "B host+loadtype")
        await tryCompile(rule(filter: hostFilter, unless: unlessEx), "C host+unless")
        await tryCompile(rule(filter: hostFilter), "D host plain")

        // openrtb rule, exactly as converted (resource-type raw), plus variants
        await tryCompile(rule(filter: pathFilter, resourceType: ["raw"], unless: unlessEx), "E path+raw+unless")
        await tryCompile(rule(filter: pathFilter, resourceType: ["raw"]), "F path+raw")
        await tryCompile(rule(filter: pathFilter, unless: unlessEx), "G path+unless")
        await tryCompile(rule(filter: pathFilter), "H path plain")

        // control: a trivially simple filter with each extra
        await tryCompile(rule(filter: "doubleclick\\.net", loadType: ["third-party"], unless: unlessEx), "I simple+loadtype+unless")
        await tryCompile(rule(filter: "doubleclick\\.net"), "J simple plain")
    }
}
