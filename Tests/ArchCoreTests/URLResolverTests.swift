import Foundation
import Testing
import ArchCore

// 旧 ArchCheck §1 "URL Resolution" からの移行。
// 対応表:
//   "Explicit https URL"                    -> explicitHTTPSURL()
//   "Domain auto-https"                     -> domainAutoHTTPS()
//   "Localhost auto-http"                   -> localhostAutoHTTP()
//   "IPv4 auto-http"                        -> ipv4AutoHTTP()
//   "Search query fallback"                 -> searchQueryFallback()
//   "Host normalization strips www"         -> hostNormalizationStripsWWW()
@Suite("URLResolver")
struct URLResolverTests {
    @Test("Explicit https URL")
    func explicitHTTPSURL() {
        #expect(URLResolver.resolve("https://apple.com")?.absoluteString == "https://apple.com")
    }

    @Test("Domain auto-https")
    func domainAutoHTTPS() {
        #expect(URLResolver.resolve("github.com/apple/swift")?.absoluteString == "https://github.com/apple/swift")
    }

    @Test("Localhost auto-http")
    func localhostAutoHTTP() {
        #expect(URLResolver.resolve("localhost:3000")?.absoluteString == "http://localhost:3000")
    }

    @Test("IPv4 auto-http")
    func ipv4AutoHTTP() {
        #expect(URLResolver.resolve("127.0.0.1:8080/api")?.absoluteString == "http://127.0.0.1:8080/api")
    }

    @Test("Search query fallback")
    func searchQueryFallback() {
        let searchURL = URLResolver.resolve("swift webkit browser")
        #expect(searchURL?.host == "www.google.com" && searchURL?.path == "/search")
    }

    @Test("Host normalization strips www")
    func hostNormalizationStripsWWW() {
        #expect(URLResolver.host(for: URL(string: "https://www.example.com/path")) == "example.com")
    }
}
