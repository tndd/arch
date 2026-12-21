import Foundation
import Testing
import WebKit
import ArchCore

// TEMPORARY diagnostic round 5 (Issue #1): decompose the failing host
// filter feature by feature, and repeat key cases to detect
// non-determinism in the compiler service.
@Suite("ChunkCompileDiagnostic")
struct ChunkCompileDiagnosticTests {
    @MainActor
    private func tryCompile(_ filter: String, _ label: String) async {
        let rules: [[String: Any]] = [["trigger": ["url-filter": filter], "action": ["type": "block"]]]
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

    @MainActor
    @Test("Filter decomposition battery")
    func battery() async {
        let full = "^https?://([^/]+\\.)?microad\\.jp([^a-zA-Z0-9_\\-.%]|$)"
        await tryCompile(full, "01 full-D")
        await tryCompile("^https?://example\\.com/", "02 scheme+host")
        await tryCompile("^https?://([^/]+\\.)?example\\.com/", "03 subdomain-group")
        await tryCompile("^https?://([^/]+\\.)?example\\.com", "04 subdomain-group-noend")
        await tryCompile("example\\.com([^a-zA-Z0-9_\\-.%]|$)", "05 separator-group")
        await tryCompile("example\\.com[^a-zA-Z0-9_\\-.%]", "06 separator-class-only")
        await tryCompile("example\\.com(x|$)", "07 alt-dollar-group")
        await tryCompile("example\\.com$", "08 dollar-end")
        await tryCompile("^https?://([^/]+\\.)?squidlogic\\.com([^a-zA-Z0-9_\\-.%]|$)", "09 real-easylist-rule")
        await tryCompile(full, "10 full-D-repeat")
        await tryCompile("example\\.com(/|$)", "11 slash-or-end")
        await tryCompile("example\\.com([^/]|$)", "12 negclass-or-end")
    }
}
