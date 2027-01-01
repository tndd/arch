extension PageColorScript {
    static let stylesheets = #"""
        // ---- 使われていないテーマ ----
        // 何十ものテーマを並べるページ（GitHub など）では、変数の複製を書き込むだけで表示が 0.5 秒ほど遅れる。
        // いま当てはまる要素のないテーマは飛ばし、使われ始めたときに描画の前に変換する。
        // 空き時間に進めることはしない。CSS を書き換えるたびに、ページ全体のスタイルが計算し直しになる。
        const idleThemes = new Map(), themeTriggers = new Set();
        let idleSelector = '', themeTimer = 0;
        /// 当てはまるかどうかが、要素の追加と属性の変化だけで決まるルールに限って飛ばす。
        const skipsIdleTheme = (rule, style) => {
            if (style.length <= 40 || !isDarkScheme() || records.has(style)) return false;
            const selectorText = rule.selectorText;
            if (!selectorText) return false;
            // 兄弟の追加・削除で、変更された部分木の外にある要素も一致し得る。
            if (/[+~&]|:(?!root\b|is\(|where\(|not\()/.test(selectorText)) return false;
            for (let parent = rule.parentRule; parent; parent = parent.parentRule) if (parent instanceof CSSStyleRule) return false;
            let sheet = rule.parentStyleSheet;
            while (sheet && sheet.ownerRule) sheet = sheet.ownerRule.parentStyleSheet;
            if (!sheet || !sheet.ownerNode || sheet.ownerNode.getRootNode() !== document) return false;
            try { if (document.querySelector(selectorText)) return false; } catch (error) { return false; }
            idleThemes.set(style, selectorText);
            for (const [, name] of selectorText.matchAll(/\[\s*([\w-]+)/g)) themeTriggers.add(name);
            if (selectorText.includes('.')) themeTriggers.add('class');
            if (selectorText.includes('#')) themeTriggers.add('id');
            return true;
        };
        const watchIdleThemes = () => {
            idleSelector = Array.from(new Set(idleThemes.values())).join(',');
            if (!idleThemes.size) { themeObserver.disconnect(); return; }
            // 監視したまま条件だけを差し替える。外すと、まだ届いていない変化の記録が失われる。
            themeObserver.observe(document, { childList: true, subtree: true, ...(themeTriggers.size ? { attributes: true, attributeFilter: [...themeTriggers] } : {}) });
        };
        const wakeThemes = () => {
            clearTimeout(themeTimer);
            themeTimer = 0;
            if (!options || paused || !idleThemes.size || !document.querySelector(idleSelector)) return;
            for (const [style, selector] of idleThemes) {
                if (!document.querySelector(selector)) continue;
                idleThemes.delete(style);
                visitStyle(style);
            }
            watchIdleThemes();
            hasNewRules = true;
            schedule();
        };
        const themeObserver = new MutationObserver((mutations) => {
            const nodes = new Set();
            let isRoot = false, hasChange = false;
            for (const { type, target, addedNodes } of mutations) {
                if (type === 'attributes') {
                    hasChange = true;
                    if (target === document.documentElement || target === document.body) isRoot = true;
                    else if (target.matches(idleSelector)) isRoot = true;
                } else for (const node of addedNodes) if (node.nodeType === 1) nodes.add(node);
            }
            const isWoken = isRoot || Array.from(nodes).some((node) => node.isConnected && !nodes.has(node.parentElement)
                && (node.matches(idleSelector) || !!node.querySelector(idleSelector)));
            if (isWoken) wakeThemes();
            // 変わった要素の子孫に当てはまることもある。頻繁に変わるページで重くならないよう、まとめて確かめる。
            else if (hasChange && !themeTimer) themeTimer = setTimeout(wakeThemes, 200);
        });

        const isPrint = (media) => !!media && media.mediaText.trim().toLowerCase() === 'print';
        const visitRules = (rules, owner) => {
            for (const rule of rules) {
                if (isPrint(rule.media)) continue;
                const style = rule.style;
                if (style && !skipsIdleTheme(rule, style)) visitStyle(style);
                if (rule.styleSheet) visitSheet(rule.styleSheet, owner);
                if (rule.cssRules && rule.cssRules.length) visitRules(rule.cssRules, owner);
            }
        };

        // ---- スタイルシート ----
        let sheets = new WeakMap(), hasNewRules = false, sheetCount = 0;
        const copies = new Map();
        const visitSheet = (sheet, owner) => {
            if (sheet.disabled || isPrint(sheet.media)) return;
            let rules;
            try { rules = sheet.cssRules; } catch (error) { requestCopy(sheet.href, owner); return; }
            if (!rules) return;
            const last = rules[rules.length - 1], known = sheets.get(sheet);
            if (known && known.count === rules.length && known.last === last) return;
            sheets.set(sheet, { count: rules.length, last });
            hasNewRules = true;
            const idleCount = idleThemes.size;
            visitRules(rules, owner);
            if (idleThemes.size !== idleCount) watchIdleThemes();
        };
        /// 別ドメインの CSS は中身を読めないため、本文を取り寄せ、直後に写しを置いて変換する。
        const fetchCopy = (href) => {
            const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.archStylesheet;
            if (!handler || !href || !/^https?:/.test(href)) return null;
            let copy = copies.get(href);
            if (!copy) {
                copy = { text: null, element: null, isFetched: false };
                copies.set(href, copy);
                copy.fetching = handler.postMessage(href).then((text) => { copy.text = text; }, () => {})
                    .then(() => { copy.isFetched = true; });
            }
            return copy;
        };
        /// 取り寄せはアプリの通信なので、広告ブロックが効かない。WebKit が CSS を読み込めた配信元だけを相手にする。
        const readableOrigins = new Set(), waitingLinks = new Map();
        const allowOrigin = (href) => {
            try {
                const origin = new URL(href).origin;
                readableOrigins.add(origin);
                for (const waiting of waitingLinks.get(origin) || []) fetchCopy(waiting);
                waitingLinks.delete(origin);
            } catch (error) { /* 不正な URL */ }
        };
        /// 読めると分かっている配信元なら、読み込みの完了を待たず、link が見つかった時点で取り寄せ始める。
        const prefetchCopy = (link) => {
            if (link.localName !== 'link' || !link.relList.contains('stylesheet') || link.relList.contains('alternate')) return;
            if (link.disabled || link.crossOrigin !== null || !link.href || (link.media && !window.matchMedia(link.media).matches)) return;
            try {
                const origin = new URL(link.href).origin;
                if (origin === location.origin) return;
                if (readableOrigins.has(origin)) fetchCopy(link.href); else push(waitingLinks, origin, link.href);
            } catch (error) { /* 不正な URL */ }
        };
        const requestCopy = async (href, owner) => {
            if (owner && href) allowOrigin(href);
            const copy = owner && fetchCopy(href);
            if (!copy || copy.loading || (copy.isFetched && !copy.text) || (copy.element && copy.element.isConnected)) return;
            if (!copy.isFetched) {
                copy.loading = true;
                // 本文が見え始めた後なら覆わない。表示済みの部品が一瞬消えて見えるため。
                if (loadingCopies === 0) coversBody = isEmbedded ? isFreshFrame() : !hasPainted;
                loadingCopies++;
                updateCurtain();
                await copy.fetching;
                copy.loading = false;
                loadingCopies--;
                if (loadingCopies === 0) setTimeout(updateCurtain, 0);
            }
            if (!copy.text || !options || !owner.isConnected) return;
            const element = document.createElement('style');
            element.setAttribute(ownAttribute, 'copy');
            if (owner.media) element.media = owner.media;
            element.textContent = copy.text.replace(/url\(\s*(["']?)([^"')]+)\1\s*\)/gi, (whole, quote, path) => {
                if (/^(data:|blob:|#)/i.test(path)) return whole;
                try { return `url("${new URL(path, href).href}")`; } catch (error) { return whole; }
            });
            owner.after(element);
            copy.element = element;
            copy.owner = owner;
            if (!element.sheet) return;
            for (let i = element.sheet.cssRules.length - 1; i >= 0; i--) {
                const rule = element.sheet.cssRules[i];
                if (rule instanceof CSSImportRule || rule instanceof CSSFontFaceRule) element.sheet.deleteRule(i);
            }
            visitSheet(element.sheet, element);
            schedule();
        };
        const shadowRoots = new Set();
        const visitSheets = () => {
            let count = 0;
            for (const root of [document, ...shadowRoots]) {
                if (root.host && !root.host.isConnected) { shadowRoots.delete(root); continue; }
                for (const sheet of [...root.styleSheets, ...(root.adoptedStyleSheets || [])]) {
                    if (sheet.ownerNode && sheet.ownerNode.hasAttribute && sheet.ownerNode.hasAttribute(ownAttribute)) continue;
                    visitSheet(sheet, sheet.ownerNode);
                    count++;
                }
            }
            if (count >= sheetCount && !hasNewRules) return;
            sheetCount = count;
            for (const copy of copies.values()) {
                // 元の link が外れたら写しも片付ける。
                if (copy.element && !(copy.owner.isConnected && copy.owner.sheet)) copy.element.remove();
            }
            for (const style of idleThemes.keys()) if (!style.parentRule || !style.parentRule.parentStyleSheet) idleThemes.delete(style);
            // 消えたスタイルシートの記録は捨てる。
            for (const [style, { rule }] of records) {
                const sheet = rule && rule.parentStyleSheet;
                if (!sheet || (!sheet.ownerNode && !sheet.ownerRule && !isAdopted(sheet))) records.delete(style);
            }
        };
        const constructed = new WeakSet();
        const isAdopted = (sheet) => {
            if (constructed.has(sheet)) return true;
            for (const root of [document, ...shadowRoots]) {
                if ((root.adoptedStyleSheets || []).includes(sheet)) { constructed.add(sheet); return true; }
            }
            return false;
        };

        // ---- 要素に直接書かれた色 ----
        // style 属性は書き換えない。編集中の文書に変換後の色が保存されるのを避け、属性の一致で上書きする。
        let base = null, inline = null, inlineSheet = null, inlineKeys = new Set();
        const quoted = (text) => '"' + text.replace(/["\\]/g, '\\$&').replace(/\n/g, '\\a ') + '"';
        // ページの要素を使うと、書き込むたびにページ側の属性セレクタの照合が走って遅い。
        const scratch = document.implementation.createHTMLDocument('').createElement('i').style;
        const visitInline = (element) => {
            const text = element.getAttribute('style');
            if (!text || text.length > 4000 || !mayHaveColor.test(text)) return;
            for (const [start, end] of declarationRanges(text)) {
                if (inlineKeys.size >= 2000) return;
                const declaration = text.slice(start, end);
                const isFirst = start === 0, isLast = end >= text.length;
                if (mayHaveColor.test(declaration)) {
                    const fragment = (isFirst ? '' : ';') + declaration + (isLast ? '' : ';');
                    const operator = isFirst && isLast ? '=' : isFirst ? '^=' : isLast ? '$=' : '*=';
                    const key = operator + fragment;
                    if (!inlineKeys.has(key)) {
                        inlineKeys.add(key);
                        scratch.cssText = declaration;
                        let body = '';
                        const variables = [];
                        for (const [name, value] of colorDeclarations(scratch)) {
                            if (name.startsWith('--') && isDarkScheme()) { variables.push([name, value]); continue; }
                            const next = softenValue(value, name.startsWith('--'), roleOf(name, scratch));
                            if (next !== value) body += `${name}: ${next} !important;`;
                        }
                        if (!body && !variables.length) continue;
                        const rule = insert(inline.sheet, `[style${operator}${quoted(fragment)}] { ${body} }`);
                        if (!rule || !variables.length) continue;
                        records.set(rule.style, { rule, changes: [], added: new Set() });
                        for (const [name, value] of variables) declareVariable(rule.style, name, value, '');
                    }
                }
            }
        };
        const attributes = [
            ['bgcolor', '', 'background-color'], ['color', 'font', 'color'], ['text', 'body', 'color'], ['link', 'body', 'color', ' a:any-link'],
            ['fill', '', 'fill'], ['stroke', '', 'stroke'],
        ];
        const isDarkColor = (value) => {
            const color = notColors.has(value.toLowerCase()) ? null : archParseColor(value);
            return !!color && color[3] > 0 && toHSL(color)[2] < 0.4;
        };
        /// 白と黒の組み合わせで描かれた図（QR コードなど）は、片方だけ変えると読めなくなるため、そのまま残す。
        const keepAttribute = 'data-arch-color-keep';
        const keepsOwnColors = (element) => {
            const svg = element.ownerSVGElement || element;
            if (svg.hasAttribute(keepAttribute)) return true;
            const isMixed = Array.from(svg.querySelectorAll('[fill]')).slice(0, 50).some((shape) => {
                const value = shape.getAttribute('fill').toLowerCase(), color = notColors.has(value) ? null : archParseColor(value);
                return !!color && color[3] > 0.5 && toHSL(color)[2] > 0.9;
            });
            if (isMixed && !isEdited(svg)) svg.setAttribute(keepAttribute, '');
            return isMixed;
        };
        const visitAttributes = (element) => {
            for (const [name, tag, property, inner = ''] of attributes) {
                if (tag && element.localName !== tag) continue;
                const value = element.getAttribute(name);
                // 図の色はダークで見えなくなる暗いものだけを明るくする。
                if (/^(fill|stroke)$/.test(name) && !(isDarkScheme() && value && isDarkColor(value) && !keepsOwnColors(element))) continue;
                const key = `${tag}[${name}]${value}`;
                if (!value || inlineKeys.has(key)) continue;
                inlineKeys.add(key);
                const next = softenLiteral(/^[0-9a-f]{6}$/i.test(value) ? '#' + value : value, name === 'bgcolor' ? 'bg' : 'text');
                // 詳細度 0 で先頭に置き、ページの CSS があればそちらを優先する。
                const scope = /^(fill|stroke)$/.test(name) ? `:not([${keepAttribute}] *)` : '';
                if (next) insert(base.sheet.cssRules[0], `:where(${tag}[${name}=${quoted(value)}]${scope}${inner}) { ${property}: ${next} }`);
            }
        };
        const insert = (parent, rule) => {
            // 解釈できない値は元のままにする。
            try { return parent.cssRules[parent.insertRule(rule, parent.cssRules.length)]; } catch (error) { return null; }
        };
        const visitTree = (root) => {
            const visit = (element) => {
                if (element.shadowRoot && !shadowRoots.has(element.shadowRoot)) {
                    shadowRoots.add(element.shadowRoot);
                    observer.observe(element.shadowRoot, { childList: true, subtree: true });
                    visitTree(element.shadowRoot);
                }
                if (element.getRootNode() === document) whiteCandidates.add(element);
                if (element.hasAttribute('style')) visitInline(element);
                if (element.localName === 'svg' && isDarkScheme()) keepsOwnColors(element);
                if (element.hasAttribute('bgcolor') || element.hasAttribute('fill') || element.hasAttribute('stroke')
                    || element.localName === 'font' || element.localName === 'body') visitAttributes(element);
            };
            if (root.nodeType === 1) visit(root);
            if (root.querySelectorAll) for (const element of root.querySelectorAll('*')) visit(element);
            scheduleWhite();
        };
    """#
}
