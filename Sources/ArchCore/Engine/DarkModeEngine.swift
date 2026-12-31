import Foundation

public enum DarkModeEngine {
    public static let styleElementID = "arch-dark-reader-style"

    public static func buildCSS(for config: DarkModeSiteConfig) -> String {
        guard config.activation != .off else { return "" }

        let brightness = String(format: "%.2f", max(0.5, min(1.5, config.brightness / 100.0)))
        let contrast = String(format: "%.2f", max(0.5, min(1.5, config.contrast / 100.0)))
        let sepia = String(format: "%.2f", max(0.0, min(1.0, config.sepia / 100.0)))
        let grayscale = String(format: "%.2f", max(0.0, min(1.0, config.grayscale / 100.0)))

        let rootFilter: String
        let rootBackground: String
        let mediaRule: String

        switch config.strategy {
        case .dynamic:
            // Soft dark-reader inspired inversion: avoids harsh pitch-black while keeping hue natural
            let adjustedBrightness = String(format: "%.2f", max(0.45, min(1.45, (config.brightness / 100.0) * 0.94)))
            rootFilter = "invert(0.92) hue-rotate(180deg) brightness(\(adjustedBrightness)) contrast(\(contrast)) sepia(\(sepia)) grayscale(\(grayscale))"
            rootBackground = "#f2f2f4"
            mediaRule = """
            img,
            picture,
            video,
            canvas,
            embed,
            object,
            iframe,
            svg image,
            [style*="background-image"] {
                filter: invert(1) hue-rotate(180deg) brightness(0.95) !important;
            }
            img img,
            [style*="background-image"] img,
            [style*="background-image"] [style*="background-image"] {
                filter: none !important;
            }
            """
        case .filter:
            rootFilter = "invert(1) hue-rotate(180deg) brightness(\(brightness)) contrast(\(contrast)) sepia(\(sepia)) grayscale(\(grayscale))"
            rootBackground = "#ffffff"
            mediaRule = """
            img,
            picture,
            video,
            canvas,
            iframe {
                filter: invert(1) hue-rotate(180deg) !important;
            }
            """
        }

        // color-scheme は指定しない。反転前の文字色やフォームが暗色用になると、反転後に黒文字・白い欄になる (#175)。
        let rawRules = """
        html {
            background-color: \(rootBackground) !important;
            filter: \(rootFilter) !important;
            min-height: 100% !important;
        }
        body {
            background-color: transparent !important;
        }
        \(mediaRule)
        """

        return [wrap(rawRules, for: config.activation), buildCustomCSS(for: config)]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    /// 利用者の追加 CSS。元から暗いページで反転を外しても、こちらは適用し続ける。
    static func buildCustomCSS(for config: DarkModeSiteConfig) -> String {
        let css = config.customCSS.trimmingCharacters(in: .whitespacesAndNewlines)
        return css.isEmpty ? "" : wrap(css, for: config.activation)
    }

    private static func wrap(_ css: String, for activation: DarkModeActivation) -> String {
        switch activation {
        case .off:
            return ""
        case .on:
            return css
        case .auto:
            // Native WebKit CSS media query: zero flicker, and reacts instantaneously
            // whenever macOS switches Light <-> Dark Mode.
            return """
            @media (prefers-color-scheme: dark) {
            \(css)
            }
            """
        }
    }

    /// ページ本来の配色が暗いかを、こちらの指定を外した状態で調べて反転の有無を切り替える JS。
    private static let applyFunction = """
    function archIsDarkPage() {
        const luminance = (value) => {
            const parts = (value.match(/[\\d.]+/g) || []).map(Number);
            if (parts.length < 3 || (parts.length > 3 && parts[3] < 0.5)) return null;
            return (0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]) / 255;
        };
        const background = [document.body, document.documentElement]
            .map((node) => luminance(getComputedStyle(node).backgroundColor))
            .find((value) => value !== null);
        if (background !== undefined) return background < 0.4;
        // 背景の指定がないページは、文字色が明るければ暗色の配色とみなす。
        return luminance(getComputedStyle(document.body).color) > 0.6;
    }
    function archApply(css, custom) {
        const id = '\(styleElementID)';
        let el = document.getElementById(id);
        if (!css) {
            if (el) el.remove();
            return;
        }
        if (!el) {
            el = document.createElement('style');
            el.id = id;
            el.type = 'text/css';
            const target = document.head || document.documentElement;
            if (!target) return;
            target.appendChild(el);
        }
        if (document.body && el.sheet) {
            el.sheet.disabled = true;
            const dark = archIsDarkPage();
            el.sheet.disabled = false;
            if (dark) css = custom;
        }
        if (el.textContent !== css) el.textContent = css;
    }
    """

    /// Generates JS that applies or removes Dark Mode immediately on the current document.
    public static func liveUpdateScript(for config: DarkModeSiteConfig) -> String {
        """
        (function() {
            \(applyFunction)
            archApply(\(encodeJSString(buildCSS(for: config))), \(encodeJSString(buildCustomCSS(for: config))));
        })();
        """
    }

    /// Generates a document-start user script that inspects window.location.hostname
    /// and injects the effective global or per-site dark mode configuration immediately to prevent white flashes.
    public static func documentStartScript(settings: DarkModeSettings) -> String {
        func pair(_ config: DarkModeSiteConfig) -> [String] {
            [buildCSS(for: config), buildCustomCSS(for: config)]
        }
        var overrides: [String: [String]] = [:]
        for (domain, config) in settings.siteOverrides {
            overrides[domain.lowercased()] = pair(config)
        }

        return """
        (function() {
            \(applyFunction)
            const globalPair = \(encodeJSON(pair(settings.global)));
            const overrides = \(encodeJSON(overrides));
            const host = (window.location.hostname || '').toLowerCase().replace(/^www\\./, '');
            const selected = Object.prototype.hasOwnProperty.call(overrides, host) ? overrides[host] : globalPair;
            const apply = () => archApply(selected[0], selected[1]);

            apply();
            // ページの配色は本文とスタイルシートの読み込み後に確定するため、そこで判定し直す。
            document.addEventListener('DOMContentLoaded', apply, { once: true });
            window.addEventListener('load', apply, { once: true });
        })();
        """
    }

    private static func encodeJSString(_ value: String) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let str = String(data: data, encoding: .utf8) else {
            return "\"\""
        }
        return str
    }

    private static func encodeJSON<T: Encodable>(_ value: T) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let str = String(data: data, encoding: .utf8) else {
            return "null"
        }
        return str
    }
}
