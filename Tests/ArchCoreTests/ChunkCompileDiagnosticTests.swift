import Foundation
import Testing
import WebKit
import ArchCore

// TEMPORARY diagnostic round 6 (Issue #1): which separator translation
// does WebKit accept — non-capturing group with |$, or an optional
// separator class group?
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
    @Test("Separator translation battery")
    func battery() async {
        await tryCompile("example\\.com(?:[^a-zA-Z0-9_\\-.%]|$)", "A noncapturing-sep")
        await tryCompile("^https?://([^/]+\\.)?microad\\.jp(?:[^a-zA-Z0-9_\\-.%]|$)", "B noncapturing-full")
        await tryCompile("example\\.com([^a-zA-Z0-9_\\-.%])?", "C optional-sep")
        await tryCompile("^https?://([^/]+\\.)?microad\\.jp([^a-zA-Z0-9_\\-.%])?", "D optional-full")
        await tryCompile("example\\.com[^a-zA-Z0-9_\\-.%]", "E class-only")
        await tryCompile("/openrtb/auction([^a-zA-Z0-9_\\-.%])?", "F optional-path")
    }
}
