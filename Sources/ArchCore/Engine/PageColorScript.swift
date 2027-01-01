/// ページの CSS にある色を 1 つずつ変換する JS（「ダイナミック」）。
///
/// ライトは明度だけを黒 `#181a1b` から白 `#dcdad7` の範囲へ収める。ダークは明るい背景を暗く、暗い文字を明るくし、
/// 元から暗い背景は暗いまま保つ。変換式は Dark Reader (MIT) に合わせた。写真と動画には触らない。
/// ページのルールをその場で書き換えるため、詳細度・`:hover`・メディアクエリの働きは変わらない。
enum PageColorScript {
    /// 別ドメインの CSS 本文をネイティブ側へ頼むときのハンドラ名。
    static let stylesheetHandlerName = "archStylesheet"

    /// `archParseColor`（CSS の色 → `[r, g, b, a]`）が先に定義されていること。
    static let source = #"""
    const archColors = (() => {
        const ownAttribute = 'data-arch-color';
        /// 埋め込みページの中か。透明な埋め込みは下のページに重ねて使われるため、下地を敷くと下のページを隠してしまう。
        const isEmbedded = window !== window.top;
    \#(declarations)
    \#(stylesheets)
    \#(canvas)
        // ---- 監視 ----
        const watchPaint = () => {
            if (!options || hasPainted) return;
            if (document.body && document.body.childElementCount) hasPainted = true;
            else requestAnimationFrame(watchPaint);
        };
        let timer = 0, sheetsCost = 0;
        const added = new Set();
        // 要素を足した直後に Shadow DOM を作る部品は、描画前の変換では見つからない。flush でもう一度見る。
        // 読み込み中は後続のスクリプトが作ることもあるため、終わるまで候補を残す。重いページでは終わってから見る。
        const possibleHosts = new Set();
        let hostsCost = 0;
        const visitNewShadowRoots = () => {
            const isLoading = document.readyState === 'loading', start = performance.now();
            if (isLoading && hostsCost > 3) return;
            for (const root of possibleHosts) {
                if (!root.isConnected) continue;
                for (const element of [root, ...root.querySelectorAll('*')]) {
                    if (element.shadowRoot && !shadowRoots.has(element.shadowRoot)) visitTree(element);
                }
            }
            if (isLoading) hostsCost = performance.now() - start; else possibleHosts.clear();
        };
        /// 追加された要素を変換する。時間切れの分は残し、次の flush に任せる。
        const visitAdded = (limit) => {
            const end = performance.now() + limit, roots = new Set();
            for (const node of added) {
                // 親も追加されたものは、親と一緒に調べる。
                let parent = node.parentElement;
                while (parent && !added.has(parent)) parent = parent.parentElement;
                if (parent) continue;
                if (node.isConnected) { visitTree(node); possibleHosts.add(node); }
                roots.add(node);
                if (performance.now() > end) break;
            }
            for (const node of added) {
                let parent = node;
                while (parent && !roots.has(parent)) parent = parent.parentElement;
                if (parent) added.delete(node);
            }
        };
        const flush = () => {
            clearTimeout(timer);
            timer = 0;
            if (!options || paused) return;
            updateCurtain();
            mount();
            visitNewShadowRoots();
            visitSheets();
            visitAdded(Infinity);
            added.clear();
            // 下地の確認はページ全体のスタイルを計算し直すため、CSS が変わったときだけ行う。
            if (hasNewRules || !hasCanvas) scheduleCanvas();
            hasNewRules = false;
        };
        const schedule = () => { if (!timer) timer = setTimeout(flush, 100); };
        const observer = new MutationObserver((mutations) => {
            let hasSheet = false;
            for (const { type, target, addedNodes, attributeName } of mutations) {
                if (type === 'attributes') {
                    if (/^(media|disabled|href|rel)$/.test(attributeName)) {
                        if (/^(link|style)$/.test(target.localName)) hasSheet = true;
                    } else if (inline) { visitInline(target); visitAttributes(target); }
                    continue;
                }
                if (target.localName === 'style' && !target.hasAttribute(ownAttribute)) hasSheet = true;
                for (const node of addedNodes) {
                    if (node.nodeType !== 1 || node.hasAttribute(ownAttribute)) continue;
                    if (node.localName === 'style' || node.localName === 'link') hasSheet = true;
                    prefetchCopy(node);
                    added.add(node);
                }
            }
            // 元の色が一瞬見えるのを防ぐため、描画される前に変換する。重いページでは残りを flush に回す。
            if (base && !paused) {
                if (hasSheet || (added.size && sheetsCost < 2)) {
                    const start = performance.now();
                    visitSheets();
                    sheetsCost = performance.now() - start;
                }
                if (base.isConnected && inline.isConnected && inline.sheet === inlineSheet) visitAdded(8);
            }
            schedule();
        });
        const hasImport = (sheet) => {
            try {
                // @import は、@charset と @layer の宣言を除いて先頭にしか置けない。
                for (const rule of sheet.cssRules) {
                    if (rule instanceof CSSImportRule) return true;
                    if (rule.style || rule.cssRules) return false;
                }
                return false;
            } catch (error) { return true; }
        };
        const onLoad = (event) => {
            const sheet = event.target && event.target.sheet;
            if (!options || !sheet) return;
            // 中で @import した CSS が後から届いても、件数は変わらない。それ以外は、変わっていなければ読み直さない。
            if (hasImport(sheet)) sheets.delete(sheet);
            if (base && !paused) visitSheets();
            schedule();
        };
        let paused = false;
        const restore = () => {
            for (const [style, { changes, added: names, text, applied }] of records) {
                for (const name of names) style.removeProperty(name);
                if (text && style.cssText === applied) { style.cssText = text; continue; }
                for (const [name, value, priority, applied] of changes) {
                    // ページ側が後から変えた値は戻さない。
                    if (style.getPropertyValue(name) === applied) style.setProperty(name, value, priority);
                }
            }
            records.clear();
            idleThemes.clear();
            themeTriggers.clear();
            themeObserver.disconnect();
            clearTimeout(themeTimer);
            themeTimer = 0;
            possibleHosts.clear();
            for (const copy of copies.values()) if (copy.element) { copy.element.remove(); copy.element = null; }
            for (const element of [base, inline]) if (element) element.remove();
            base = inline = null;
            clearTimeout(whiteTimer);
            whiteTimer = 0;
            whiteCandidates.clear();
            for (const name of [whiteAttribute, textAttribute, iconAttribute, keepAttribute, gradientAttribute]) {
                for (const element of document.querySelectorAll(`[${name}]`)) element.removeAttribute(name);
            }
            if (curtain) curtain.remove();
            curtain = null;
            curtainSince = 0;
            isRevealed = hasPainted = false;
            hasCanvas = false;
            cancelCanvas();
            sheetCount = 0;
            sheets = new WeakMap();
            componentKinds = new Map(); componentUses = new Map(); aliases = new Map();
            variableUses = new Map(); variableDeclarations = new Map();
            tones = new Map(); literals = new Map();
        };
        const printing = window.matchMedia('print');
        const setPaused = (value) => {
            if (paused === value) return;
            paused = value;
            if (!options) return;
            if (paused) restore(); else flush();
        };
        printing.addEventListener('change', () => setPaused(printing.matches));
        window.addEventListener('beforeprint', () => setPaused(true));
        window.addEventListener('afterprint', () => setPaused(false));

        /// 切り替え中に、ページのアニメーション指定で色がゆっくり変わって見えるのを防ぐ。
        const withoutTransitions = (action) => {
            // 読み込みの途中なら、全体の再計算を避け、描画の直前にまとめて終わらせる。
            if (document.readyState !== 'complete') { action(); skipTransitions(); return; }
            const freeze = ownStyle('freeze');
            freeze.textContent = '*, ::before, ::after { transition: none !important }';
            (document.head || document.documentElement).append(freeze);
            action();
            if (document.body) void getComputedStyle(document.body).color;
            freeze.remove();
        };
        return {
            luminance,
            skipTransitions,
            start(next) {
                // 明暗の判定し直しのたびに呼ばれる。テーマが変わった可能性があるので下地も見直す。
                if (options && JSON.stringify(options) === JSON.stringify(next)) { hasCanvas = false; flush(); return; }
                withoutTransitions(() => {
                    if (options) restore();
                    else {
                        document.addEventListener('load', onLoad, true);
                        observer.observe(document, { childList: true, subtree: true, attributes: true, attributeFilter: ['style', 'bgcolor', 'color', 'media', 'disabled', 'href', 'rel'] });
                        for (const root of shadowRoots) observer.observe(root, { childList: true, subtree: true });
                    }
                    options = next;
                    requestAnimationFrame(watchPaint);
                    literals = new Map();
                    for (const link of document.querySelectorAll('link[rel~=stylesheet]')) prefetchCopy(link);
                    flush();
                });
            },
            stop() {
                if (!options) return;
                document.removeEventListener('load', onLoad, true);
                observer.disconnect();
                clearTimeout(timer);
                timer = 0;
                added.clear();
                withoutTransitions(restore);
                options = null;
            },
            /// 明暗の判定中だけ、こちらが敷いた下地を外す。
            setBaseDisabled(value) {
                for (const element of [base, curtain]) if (element && element.sheet) element.sheet.disabled = value;
            },
            /// 変換後の色が、元は暗かったか。こちらが作った色でなければ undefined。
            wasDark(rgb, role) { return tones.get(role + rgb.slice(0, 3).join()); },
            /// 変換中のページに、元は明るい背景の指定があるか。こちらの色を外さずに確かめるので軽い。
            /// 背景の指定がないなど、言い切れないときは false。
            hasLightBackground() {
                // 読み込み中の幕がある間は、幕の色しか見えない。
                if (!options || paused || curtain || !document.body) return false;
                for (const element of [document.body, document.documentElement]) {
                    const color = archParseColor(getComputedStyle(element).backgroundColor);
                    if (!color || color[3] < 0.5) continue;
                    if (element === document.documentElement && isCanvasColor(color)) continue;
                    if (isDarkScheme()) return tones.get('bg' + color.slice(0, 3).join()) === false;
                    return luminance(color) >= 0.5;
                }
                return false;
            }
        };
    })();
    """#
}
