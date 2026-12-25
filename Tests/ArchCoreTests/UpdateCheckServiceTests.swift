import ArchCore
import Foundation
import Testing

@Suite("UpdateCheckService")
struct UpdateCheckServiceTests {
    @Test("Semantic version comparator handles leading v, multi-digit components, and pre-release tags (#86)")
    func semverComparison() {
        #expect(UpdateCheckService.isNewerVersion("0.4.0", than: "0.3.4"))
        #expect(UpdateCheckService.isNewerVersion("v0.10.0", than: "0.9.9"))
        #expect(UpdateCheckService.isNewerVersion("1.0.0", than: "0.99.99"))
        #expect(!UpdateCheckService.isNewerVersion("0.4.0", than: "0.4.0"))
        #expect(!UpdateCheckService.isNewerVersion("v0.3.4", than: "0.4.0"))
        #expect(UpdateCheckService.isNewerVersion("v0.4.1-beta.1", than: "0.4.0"))
    }

    @Test("GitHub Releases JSON parser identifies updates, DMG assets, drafts, and malformed payloads (#86)")
    func githubReleaseJSONParsing() {
        let newerJSON = """
        {
          "tag_name": "v0.5.0",
          "html_url": "https://github.com/tndd/arch/releases/tag/v0.5.0",
          "draft": false,
          "prerelease": false,
          "body": "Release notes",
          "assets": [
            {
              "name": "Arch-0.5.0.dmg",
              "browser_download_url": "https://github.com/tndd/arch/releases/download/v0.5.0/Arch-0.5.0.dmg"
            }
          ]
        }
        """
        let updateResult = UpdateCheckService.parseLatestRelease(from: Data(newerJSON.utf8), currentVersion: "0.4.0")
        if case .updateAvailable(let info) = updateResult {
            #expect(info.version == "0.5.0")
            #expect(info.tagName == "v0.5.0")
            #expect(info.dmgDownloadURL?.lastPathComponent == "Arch-0.5.0.dmg")
        } else {
            Issue.record("Expected .updateAvailable, got \(updateResult)")
        }

        let sameResult = UpdateCheckService.parseLatestRelease(from: Data(newerJSON.utf8), currentVersion: "0.5.0")
        #expect(sameResult == .upToDate(currentVersion: "0.5.0"))

        let draftJSON = """
        {
          "tag_name": "v9.0.0",
          "html_url": "https://github.com/tndd/arch/releases/tag/v9.0.0",
          "draft": true,
          "prerelease": false
        }
        """
        #expect(UpdateCheckService.parseLatestRelease(from: Data(draftJSON.utf8), currentVersion: "0.4.0") == .upToDate(currentVersion: "0.4.0"))

        if case .failed = UpdateCheckService.parseLatestRelease(from: Data("not-json".utf8), currentVersion: "0.4.0") {
            // expected
        } else {
            Issue.record("Expected .failed for malformed JSON")
        }
    }

    @Test("bundle_app.sh restricts ATS to NSAllowsArbitraryLoadsInWebContent only (#86)")
    func bundleScriptATSTightening() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let bundleScriptURL = root.appendingPathComponent("scripts/bundle_app.sh")
        let script = try String(contentsOf: bundleScriptURL, encoding: .utf8)
        #expect(!script.contains("<key>NSAllowsArbitraryLoads</key>"))
        #expect(script.contains("<key>NSAllowsArbitraryLoadsInWebContent</key>"))
        #expect(script.contains("Resources/version.env"))
    }
}
