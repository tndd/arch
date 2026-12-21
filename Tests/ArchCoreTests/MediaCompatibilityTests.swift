import Foundation
import Testing
import ArchCore

// 旧 ArchCheck §5 "DRM Service Detection" からの移行。
// 対応表:
//   "DRM detects Netflix"               -> detectsNetflix()
//   "DRM detects Amazon Prime Video path" -> detectsAmazonPrimeVideo()
//   "DRM ignores normal Amazon shopping"  -> ignoresAmazonShopping()
//   "DRM ignores normal websites"         -> ignoresNormalWebsites()
@Suite("MediaCompatibility")
struct MediaCompatibilityTests {
    @Test("DRM detects Netflix")
    func detectsNetflix() {
        #expect(MediaCompatibility.detectDRMService(for: URL(string: "https://www.netflix.com/watch/123"))?.serviceName == "Netflix")
    }

    @Test("DRM detects Amazon Prime Video path")
    func detectsAmazonPrimeVideo() {
        #expect(MediaCompatibility.detectDRMService(for: URL(string: "https://www.amazon.co.jp/gp/video/detail/B001"))?.serviceName == "Amazon Prime Video")
    }

    @Test("DRM ignores normal Amazon shopping")
    func ignoresAmazonShopping() {
        #expect(MediaCompatibility.detectDRMService(for: URL(string: "https://www.amazon.co.jp/dp/B001")) == nil)
    }

    @Test("DRM ignores normal websites")
    func ignoresNormalWebsites() {
        #expect(MediaCompatibility.detectDRMService(for: URL(string: "https://github.com")) == nil)
    }
}
