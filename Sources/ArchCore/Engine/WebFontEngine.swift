import Foundation

/// Injects lightweight web typography styles into WKWebView pages:
/// - Applies grayscale font smoothing (`-webkit-font-smoothing: antialiased`) in `.crisp` mode
///   so macOS WebKit text renders slender and crisp like Zen (Gecko) and Arc (Chromium).
/// - Optionally applies a user-selected web font family without disrupting monospace code blocks or icon fonts.
public enum WebFontEngine {
    public static let styleElementID = "arch-web-font-style"

    public static func sanitizeFontFamily(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let forbidden = CharacterSet(charactersIn: "\"'\\;{}\r\n<>")
        let scalars = trimmed.unicodeScalars.filter { !forbidden.contains($0) }
        return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func cssSource(for config: WebFontConfig) -> String {
        var rules: [String] = []

        if config.rendering == .crisp {
            rules.append("""
            html, body {
                -webkit-font-smoothing: antialiased !important;
                -moz-osx-font-smoothing: grayscale !important;
                text-rendering: optimizeLegibility;
            }
            """)
        }

        let family = config.fontFamily.trimmingCharacters(in: .whitespacesAndNewlines)
        if !family.isEmpty {
            let fontStack: String
            if family == AppearanceSettings.webSystemFontIdentifier {
                fontStack = "-apple-system, BlinkMacSystemFont, \"SF Pro Text\", \"Hiragino Sans\", sans-serif"
            } else if family == AppearanceSettings.roundedSystemFontIdentifier {
                fontStack = "ui-rounded, \"SF Pro Rounded\", -apple-system, BlinkMacSystemFont, \"Hiragino Sans\", sans-serif"
            } else {
                let safe = sanitizeFontFamily(family)
                if safe.isEmpty {
                    fontStack = ""
                } else {
                    fontStack = "\"\(safe)\", -apple-system, BlinkMacSystemFont, \"Hiragino Sans\", sans-serif"
                }
            }

            if !fontStack.isEmpty {
                rules.append("""
                html, body, p, li, dt, dd, blockquote, td, th, h1, h2, h3, h4, h5, h6, input, textarea, button, select {
                    font-family: \(fontStack) !important;
                }
                """)
            }
        }

        return rules.joined(separator: "\n")
    }

    public static func scriptSource(config: WebFontConfig) -> String {
        let css = cssSource(for: config)
        if css.isEmpty {
            return """
            (function() {
                document.getElementById('\(styleElementID)')?.remove();
            })();
            """
        }

        let jsonCSS: String
        if let data = try? JSONSerialization.data(withJSONObject: [css], options: []),
           let encoded = String(data: data, encoding: .utf8),
           encoded.count >= 2 {
            jsonCSS = String(encoded.dropFirst().dropLast())
        } else {
            jsonCSS = "\"\""
        }

        return """
        (function() {
            const STYLE_ID = '\(styleElementID)';
            const CSS_TEXT = \(jsonCSS);

            function applyFontStyle() {
                let style = document.getElementById(STYLE_ID);
                if (!style) {
                    style = document.createElement('style');
                    style.id = STYLE_ID;
                }
                if (style.textContent !== CSS_TEXT) {
                    style.textContent = CSS_TEXT;
                }
                const target = document.head || document.documentElement;
                if (target && style.parentNode !== target) {
                    target.appendChild(style);
                }
            }

            applyFontStyle();
            if (document.readyState === 'loading') {
                document.addEventListener('DOMContentLoaded', applyFontStyle, { once: true });
            }
        })();
        """
    }
}
