import AppKit

/// ページの配色（ダーク / ライト）を整える。
/// 「ダイナミック」は `PageColorScript` が色を 1 つずつ変換し、「フィルター」は CSS フィルターを全体にかける。
public enum DarkModeEngine {
    public static let styleElementID = "arch-dark-reader-style"
    /// 背景画像を補正する要素に付ける目印の属性名。
    static let backgroundMarker = "data-arch-dark-background"

    public static func buildCSS(for config: DarkModeSiteConfig) -> String {
        let rules: String
        switch config.activation {
        case .off: return ""
        case .on: rules = darkRules(for: config)
        case .light: rules = lightRules(for: config)
        case .auto:
            // メディアクエリで両方を持たせ、macOS の外観が変わった瞬間に切り替える。
            rules = config.strategy == .dynamic ? "" : media("(prefers-color-scheme: dark)", darkRules(for: config)) + "\n"
                + media("(prefers-color-scheme: light)", lightRules(for: config))
        }
        return [rules, buildCustomCSS(for: config)]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    /// 変換後の白と同じ、ダーク配色の下地 `#181a1b`。
    static let darkBackdrop = NSColor(srgbRed: 24 / 255, green: 26 / 255, blue: 27 / 255, alpha: 1)

    private static func media(_ query: String, _ css: String) -> String {
        "@media \(query) {\n\(css)\n}"
    }

    private static func ratio(_ percent: Double, in bounds: ClosedRange<Double>, scale: Double = 1) -> String {
        String(format: "%.2f", max(bounds.lowerBound, min(bounds.upperBound, percent)) / 100 * scale)
    }

    /// 「フィルター」のライト配色。画像も含めたページ全体の白を和らげる。
    /// 「ダイナミック」では `PageColorScript` が色を 1 つずつ変えるため、CSS は要らない。
    /// 既定では白が #dedbd7 前後の、わずかに温かい灰色になる。
    private static func lightRules(for config: DarkModeSiteConfig) -> String {
        guard config.strategy == .filter else { return "" }
        let filter = [
            "brightness(\(ratio(config.brightness, in: 50...150, scale: 0.86)))",
            "sepia(0.08)",
            "contrast(\(ratio(config.contrast, in: 50...150, scale: 0.96)))",
            "sepia(\(ratio(config.sepia, in: 0...100)))",
            "grayscale(\(ratio(config.grayscale, in: 0...100)))",
        ].joined(separator: " ")
        return media("screen", "html { filter: \(filter) !important; }")
    }

    /// 「フィルター」のダーク配色。ページ全体を反転し、画像だけを元に戻す。
    private static func darkRules(for config: DarkModeSiteConfig) -> String {
        guard config.strategy == .filter else { return "" }
        // 真っ黒を避けた柔らかい反転。
        let rootFilter = [
            "invert(0.92)",
            "hue-rotate(180deg)",
            "brightness(\(ratio(config.brightness, in: 50...150, scale: 0.94)))",
            "contrast(\(ratio(config.contrast, in: 50...150)))",
            "sepia(\(ratio(config.sepia, in: 0...100)))",
            "grayscale(\(ratio(config.grayscale, in: 0...100)))",
        ].joined(separator: " ")
        let rootBackground = "#f2f2f4"
        let mediaFilter = "invert(1) hue-rotate(180deg) brightness(0.95)"
        // picture は自身では何も描かない。含めると中の img と二重に補正され、色が反転したままになる。
        let mediaElements = ":is(img, video, canvas, embed, object, iframe, svg image, [\(backgroundMarker)])"

        // color-scheme は指定しない。反転前の文字色やフォームが暗色用になると、反転後に黒文字・白い欄になる (#175)。
        // 印刷は紙に合わせてページ本来の配色のまま出す。
        return media("screen", """
        html {
            background-color: \(rootBackground) !important;
            filter: \(rootFilter) !important;
            min-height: 100% !important;
        }
        body {
            background-color: transparent !important;
        }
        \(mediaElements) {
            filter: \(mediaFilter) !important;
        }
        \(mediaElements) \(mediaElements) {
            filter: none !important;
        }
        """)
    }

    /// 利用者の追加 CSS。元から暗いページで補正を外しても、こちらは適用し続ける。
    /// 「自動」では、従来どおりダーク表示のときだけ適用する。
    static func buildCustomCSS(for config: DarkModeSiteConfig) -> String {
        let css = config.customCSS.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !css.isEmpty, config.activation != .off else { return "" }
        return config.activation == .auto ? media("(prefers-color-scheme: dark)", css) : css
    }

    /// CSS の色を `[r, g, b, a]`（sRGB の 0...255 と 0...1）に直す。色でなければ null。
    private static let parseColorScript = """
    let archPixel = null;
    const archParseColor = (value) => {
        const read = (text) => {
            const parts = (text.match(/[\\d.]+/g) || []).map(Number);
            return parts.length < 3 ? null : [parts[0], parts[1], parts[2], parts.length > 3 ? parts[3] : 1];
        };
        if (/^rgba?\\([\\d\\s.,/]+\\)$/.test(value)) return read(value);
        if (!archPixel) {
            const canvas = document.createElement('canvas');
            canvas.width = canvas.height = 1;
            archPixel = canvas.getContext('2d', { willReadFrequently: true });
        }
        if (!archPixel) return null;
        const unset = '#010203';
        archPixel.fillStyle = unset;
        archPixel.fillStyle = value;
        const text = archPixel.fillStyle;
        if (text === unset) return null;
        if (text[0] === '#') return [1, 3, 5].map((i) => parseInt(text.slice(i, i + 2), 16)).concat(1);
        if (/^rgba?\\(/.test(text)) return read(text);
        // oklch() や color() などは数値の意味が異なるため、1px 描いて sRGB に直す。
        archPixel.clearRect(0, 0, 1, 1);
        archPixel.fillRect(0, 0, 1, 1);
        const data = archPixel.getImageData(0, 0, 1, 1).data;
        return [data[0], data[1], data[2], data[3] / 255];
    };
    """

    /// ページごとに 1 つだけ常駐し、反転の有無と背景画像の補正を管理する JS。
    /// 配色は読み込み後や外観・テーマの切り替えでも変わるため、そのつど判定し直す。
    private static let controllerScript = """
    const archDark = window.__archDark || (window.__archDark = (() => {
        \(parseColorScript)
        \(PageColorScript.source)
        const marker = '\(backgroundMarker)';
        const themeAttributes = ['class', 'style', 'data-theme', 'data-color-mode', 'data-mode', 'data-bs-theme', 'data-color-scheme', 'theme'];
        const systemDark = window.matchMedia('(prefers-color-scheme: dark)');
        const pending = new Set();
        let css = '', custom = '', mode = 'Off', colors = null;
        let inverted = false, startedScheme = null, judgeTimer = 0, scanTimer = 0, judgedAt = -Infinity;

        const isDarkPage = () => {
            // 変換中のページでは、表示中の色から元の明暗をたどる。
            const isDark = (node, name, role, judge) => {
                const color = archParseColor(getComputedStyle(node).getPropertyValue(name));
                if (!color || color[3] < 0.5) return undefined;
                const known = archColors.wasDark(color, role);
                return known === undefined ? judge(archColors.luminance(color)) : known;
            };
            const background = [document.body, document.documentElement]
                .map((node) => isDark(node, 'background-color', 'bg', (value) => value < 0.4))
                .find((value) => value !== undefined);
            if (background !== undefined) return background;
            // 背景の指定がないページは、文字色が明るければ暗色の配色とみなす。
            return isDark(document.body, 'color', 'text', (value) => value <= 0.6) === false;
        };

        // 背景画像はクラスや background の一括指定でも付くため、計算後の値で見つける。
        const needsCorrection = (node) => {
            const style = getComputedStyle(node);
            if (!style.backgroundImage.includes('url(')) return false;
            const box = node.getBoundingClientRect();
            // 小さいものは単色アイコンが多く、本文と一緒に反転した方が読みやすい。
            if (box.width < 64 || box.height < 64) return false;
            // 本文を載せた下地まで補正すると、そこだけ明るいページに戻ってしまう。
            return !node.textContent.trim()
                || (/cover|contain/.test(style.backgroundSize) && box.height <= window.innerHeight);
        };
        const scan = () => {
            scanTimer = 0;
            if (!inverted) { pending.clear(); return; }
            const changes = [];
            let count = 0;
            for (const node of pending) {
                pending.delete(node);
                if (node.isConnected) {
                    const wanted = needsCorrection(node);
                    if (wanted !== node.hasAttribute(marker)) changes.push([node, wanted]);
                }
                if (++count >= 400) break;
            }
            for (const [node, wanted] of changes) node.toggleAttribute(marker, wanted);
            if (pending.size) scanTimer = setTimeout(scan, 16);
        };
        const enqueue = (node) => {
            if (node.nodeType !== 1 || !document.body || node === document.body || !document.body.contains(node)) return;
            pending.add(node);
        };
        const enqueueTree = (root) => {
            enqueue(root);
            if (root.nodeType === 1) for (const node of root.querySelectorAll('*')) enqueue(node);
        };
        const scheduleScan = () => {
            if (pending.size && !scanTimer) scanTimer = setTimeout(scan, 200);
        };

        // 読み込み中は、ページの配色が決まりしだい描画の前に判定する。
        // 後回しにすると、元から暗いページを一度変換してから戻すことになる。
        let isSettled = false, judgeCost = null;
        const judgeWhileLoading = (isUrgent) => {
            // CSS を何十件も順に読み込むページがある。1 件ごとには判定せず、揃うのを待つ。
            // 本文を読み終えた後に一度決まれば、以降の CSS は部品用とみなす。
            if (isSettled || document.readyState === 'complete' || !document.body || isWaitingForStyles()) return;
            isSettled = document.readyState !== 'loading';
            // 大きなページでは 1 回の判定が重い。最初の 1 回は待たせず、以降は掛かった時間の 10 倍は空ける。
            const wait = judgeCost === null || (isUrgent && judgeCost < 8) ? 0 : Math.max(50, judgeCost * 10) - (performance.now() - judgedAt);
            const run = () => {
                const start = performance.now();
                if (isUnchanged()) { clearTimeout(judgeTimer); judgeTimer = 0; judgedAt = start; }
                else judge(true);
                judgeCost = performance.now() - start;
            };
            if (wait <= 0) run();
            else if (!judgeTimer) judgeTimer = setTimeout(run, wait);
        };
        // 届いていない CSS があるうちは、元から暗いページかどうか決められない。
        const failedLinks = new WeakSet();
        const isWaitingForStyles = () => document.readyState !== 'complete'
            && Array.from(document.querySelectorAll('link[rel~=stylesheet][href]')).some((link) => !link.sheet && !link.disabled
                && !failedLinks.has(link) && !link.relList.contains('alternate') && (!link.media || window.matchMedia(link.media).matches));
        for (const name of ['load', 'error']) {
            document.addEventListener(name, (event) => {
                if (mode === 'Off' || event.target.localName !== 'link') return;
                if (name === 'error') failedLinks.add(event.target);
                judgeWhileLoading(true);
            }, true);
        }
        // load イベントより先に描画されることもある。描画の直前にも、増えていないか確かめる。
        let watchedSheets = 0, isWatching = false;
        const watchSheets = () => {
            if (mode === 'Off' || isSettled || document.readyState === 'complete') { isWatching = false; return; }
            const count = Array.from(document.styleSheets).filter((sheet) => sheet.href).length;
            if (count !== watchedSheets) judgeWhileLoading(true);
            watchedSheets = count;
            requestAnimationFrame(watchSheets);
        };

        const observer = new MutationObserver((records) => {
            if (!isSettled && document.readyState !== 'complete') {
                let isUrgent = false, hasStyle = false;
                for (const { type, target, addedNodes } of records) {
                    if (type === 'attributes') isUrgent ||= target === document.documentElement || target === document.body;
                    else for (const node of addedNodes) {
                        if (node === document.body) isUrgent = true;
                        else if (node.localName === 'style' && !node.hasAttribute('data-arch-color')) hasStyle = true;
                    }
                }
                if (isUrgent || (hasStyle && document.readyState === 'loading')) judgeWhileLoading(isUrgent);
            }
            for (const record of records) {
                if (record.type === 'attributes') {
                    if (record.target === document.documentElement || record.target === document.body) {
                        // body の style を動かし続けるページでも、判定は 0.5 秒に 1 回までに抑える。
                        if (!judgeTimer) judgeTimer = setTimeout(() => judge(), Math.max(50, judgedAt + 500 - performance.now()));
                    } else if (inverted && (record.attributeName === 'class' || record.target.hasAttribute(marker)
                        || (record.target.style && record.target.style.backgroundImage.includes('url(')))) {
                        enqueue(record.target);
                    }
                } else if (inverted) {
                    for (const node of record.addedNodes) enqueueTree(node);
                }
            }
            scheduleScan();
        });

        const write = (element, text) => {
            if (element.textContent !== text) element.textContent = text;
        };
        /// 前回の判定が今も正しいと、軽く確かめられるか。読み込みの節目ごとの判定を省くために使う。
        /// 判定し直すと、ページ全体のスタイルを何度も計算し直すことになる。
        let isNativelyDark = false;
        const isUnchanged = () => {
            if (mode === 'Off' || !colors || !document.body) return false;
            if (startedScheme) return archColors.hasLightBackground();
            return isNativelyDark && !custom && isDarkPage();
        };
        /// keepsSame: 変換を続けるだけなら、変換し直さない。新しい CSS は変換側が自分で見つける。
        const judge = (keepsSame = false) => {
            clearTimeout(judgeTimer);
            judgeTimer = 0;
            judgedAt = performance.now();
            const id = '\(styleElementID)';
            let element = document.getElementById(id);
            if (mode === 'Off') {
                archColors.stop();
                startedScheme = null;
                if (element) element.remove();
                observer.disconnect();
                inverted = false;
                for (const node of document.querySelectorAll('[' + marker + ']')) node.removeAttribute(marker);
                return;
            }
            const parent = document.head || document.documentElement;
            if (!parent) return;
            if (!element) {
                element = document.createElement('style');
                element.id = id;
                // 利用者の追加 CSS は指定どおりの色で使う。
                element.setAttribute('data-arch-color', 'custom');
                parent.appendChild(element);
            }
            observer.observe(document, { subtree: true, childList: true, attributes: true, attributeFilter: themeAttributes });

            const wantsDark = mode === 'On' || (mode === 'Auto' && systemDark.matches);
            let dark = false;
            if (document.body) {
                // 配色の切り替えアニメーションの途中の色を読まないよう、判定の間だけ止める。
                const freeze = document.createElement('style');
                freeze.setAttribute('data-arch-color', 'freeze');
                freeze.textContent = 'html, body { transition: none !important; }';
                parent.appendChild(freeze);
                if (element.sheet) element.sheet.disabled = true;
                archColors.setBaseDisabled(true);
                dark = isDarkPage() && !isWaitingForStyles();
                archColors.setBaseDisabled(false);
                if (element.sheet) element.sheet.disabled = false;
                write(element, dark ? custom : css);
                // 読み込み中は色の変換も後に続くため、ここで全体を計算し直さず、描画の直前にまとめて落ち着かせる。
                if (!colors || document.readyState === 'complete') void getComputedStyle(document.body).backgroundColor;
                else archColors.skipTransitions();
                freeze.remove();
            } else {
                write(element, css);
            }
            const scheme = colors && !dark ? (wantsDark ? 'dark' : 'light') : null;
            if (!scheme) archColors.stop();
            else if (!keepsSame || startedScheme !== scheme) archColors.start({ ...colors, scheme });
            startedScheme = scheme;
            isNativelyDark = !!document.body && dark;
            const wasInverted = inverted;
            inverted = wantsDark && !dark && !colors;
            if (inverted && !wasInverted && document.body) {
                enqueueTree(document.body);
                scheduleScan();
            }
        };
        systemDark.addEventListener('change', () => judge());

        return {
            apply(nextCSS, nextCustom, nextMode, nextColors) {
                // 「フィルター」は埋め込みごとページ本体で変える。追加の CSS もページ本体だけのもの。
                const isEmbedded = window !== window.top;
                colors = nextColors || null;
                css = isEmbedded ? '' : nextCSS;
                custom = isEmbedded ? '' : nextCustom;
                mode = isEmbedded && !colors ? 'Off' : nextMode;
                judge();
                if (!isWatching) { isWatching = true; requestAnimationFrame(watchSheets); }
            },
            // スタイルシートが揃ってから、配色と背景画像を確かめ直す。
            refresh() {
                if (!isUnchanged()) judge();
                else if (startedScheme) archColors.start({ ...colors, scheme: startedScheme });
                if (inverted && document.body) {
                    enqueueTree(document.body);
                    scheduleScan();
                }
            }
        };
    })());
    """

    /// 色を 1 つずつ変換するときの調整値（1 が既定、セピアとグレースケールは 0 が既定）。
    private struct ColorOptions: Encodable {
        let brightness, contrast, sepia, grayscale: Double

        init(_ config: DarkModeSiteConfig) {
            brightness = max(50, min(150, config.brightness)) / 100
            contrast = max(50, min(150, config.contrast)) / 100
            sepia = max(0, min(100, config.sepia)) / 100
            grayscale = max(0, min(100, config.grayscale)) / 100
        }
    }

    /// JS の `apply` へ渡す引数。
    private struct Payload: Encodable {
        let css: String
        let custom: String
        let mode: String
        let colors: ColorOptions?

        init(_ config: DarkModeSiteConfig) {
            css = DarkModeEngine.buildCSS(for: config)
            custom = DarkModeEngine.buildCustomCSS(for: config)
            mode = config.activation.rawValue
            colors = config.strategy == .dynamic ? ColorOptions(config) : nil
        }
    }

    static func payloadJSON(for config: DarkModeSiteConfig) -> String {
        encodeJSON(Payload(config))
    }

    /// Generates JS that applies or removes Dark Mode immediately on the current document.
    public static func liveUpdateScript(for config: DarkModeSiteConfig) -> String {
        """
        (function() {
            const selected = \(payloadJSON(for: config));
            \(controllerScript)
            archDark.apply(selected.css, selected.custom, selected.mode, selected.colors);
        })();
        """
    }

    /// Generates a document-start user script that inspects window.location.hostname
    /// and injects the effective global or per-site dark mode configuration immediately to prevent white flashes.
    public static func documentStartScript(settings: DarkModeSettings) -> String {
        var overrides: [String: Payload] = [:]
        for domain in settings.configuredHosts {
            overrides[domain.lowercased()] = Payload(settings.effectiveConfig(forHost: domain))
        }

        return """
        (function() {
            const start = (latest = null) => {
            \(controllerScript)
            const globalConfig = \(encodeJSON(Payload(settings.global)));
            const overrides = \(encodeJSON(overrides));
            const isEmbedded = window !== window.top;
            // 埋め込みは、それを載せているページの設定に合わせる。
            const origins = window.location.ancestorOrigins;
            const origin = isEmbedded && origins && origins.length ? origins[origins.length - 1] : '';
            const host = (origin ? origin.replace(/^[a-z]+:\\/\\//, '').replace(/:\\d+$/, '') : window.location.hostname || '').toLowerCase().replace(/^www\\./, '');
            // 見えるのを待つ間に設定が変わっていれば、そちらを使う。
            const selected = latest || (Object.prototype.hasOwnProperty.call(overrides, host) ? overrides[host] : globalConfig);

            archDark.apply(selected.css, selected.custom, selected.mode, selected.colors);
            // ページの配色は本文とスタイルシートの読み込み後に確定するため、そこで判定し直す。
            document.addEventListener('DOMContentLoaded', archDark.refresh, { once: true });
            window.addEventListener('load', archDark.refresh, { once: true });
            };
            const notify = async (id) => {
                try { return await window.webkit.messageHandlers.\(PageColorFrames.handlerName).postMessage(id); }
                catch (error) { return null; }
            };
            if (window === window.top) { notify(''); start(); return; }
            // 文書の寿命に合わせて登録する。非表示の広告が増えても、表示中の文書を追い出さない。
            const id = Array.from(crypto.getRandomValues(new Uint32Array(4))).join('.');
            const isVisible = () => window.innerWidth >= 40 && window.innerHeight >= 20;
            let registered = false, revision = 0;
            window.__archApplyFrame = (config) => {
                revision++;
                if (!window.__archDark) start(config);
                else window.__archDark.apply('', '', config.mode, config.colors);
            };
            const register = async () => {
                registered = true;
                const before = revision;
                const latest = await notify(id);
                // 応答を待つ間に届いた設定を古い値で上書きしない。
                if (!registered || before !== revision) return;
                if (latest) window.__archApplyFrame(JSON.parse(latest));
                else if (!window.__archDark) start();
            };
            window.addEventListener('pagehide', () => {
                if (registered) notify('-' + id);
                registered = false;
                revision++;
            });
            window.addEventListener('pageshow', (event) => {
                if (event.persisted && (window.__archDark || isVisible())) register();
            });
            if (isVisible()) { start(); register(); return; }
            const onResize = () => {
                if (!isVisible()) return;
                window.removeEventListener('resize', onResize);
                if (!registered) register();
            };
            window.addEventListener('resize', onResize);
        })();
        """
    }

    private static func encodeJSON<T: Encodable>(_ value: T) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let str = String(data: data, encoding: .utf8) else {
            return "null"
        }
        return str
    }
}
