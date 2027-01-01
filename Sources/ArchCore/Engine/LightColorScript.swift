/// ライト配色で、ページの CSS にある色を 1 つずつ和らげる JS。
///
/// 明度だけを黒 `#181a1b` から白 `#dcdad7` の範囲へ直線的に収め、彩度と色相は保つ。
/// 変換式は Dark Reader (MIT) のライトモードに合わせた。画像と動画には触らない。
/// ページのルールをその場で書き換えるため、詳細度・`:hover`・CSS 変数の働きは変わらない。
enum LightColorScript {
    /// 別ドメインの CSS 本文をネイティブ側へ頼むときのハンドラ名。
    static let stylesheetHandlerName = "archStylesheet"

    /// `archParseColor`（CSS の色 → `[r, g, b, a]`）が先に定義されていること。
    static let source = #"""
    const archLight = (() => {
        const ownAttribute = 'data-arch-light';
        // ---- 色の変換 ----
        const toHSL = ([r, g, b]) => {
            r /= 255; g /= 255; b /= 255;
            const max = Math.max(r, g, b), min = Math.min(r, g, b), d = max - min, l = (max + min) / 2;
            if (!d) return [0, 0, l];
            const h = max === r ? ((g - b) / d + 6) % 6 : max === g ? (b - r) / d + 2 : (r - g) / d + 4;
            return [h * 60, d / (1 - Math.abs(2 * l - 1)), l];
        };
        const toRGB = ([h, s, l]) => {
            const c = (1 - Math.abs(2 * l - 1)) * s, x = c * (1 - Math.abs((h / 60) % 2 - 1)), m = l - c / 2;
            const [r, g, b] = h < 60 ? [c, x, 0] : h < 120 ? [x, c, 0] : h < 180 ? [0, c, x]
                : h < 240 ? [0, x, c] : h < 300 ? [x, 0, c] : [c, 0, x];
            return [r + m, g + m, b + m];
        };
        const darkEnd = toHSL([0x18, 0x1a, 0x1b]), lightEnd = toHSL([0xdc, 0xda, 0xd7]);
        let options = null;
        const soften = (rgb) => {
            const [h, s, l] = toHSL(rgb);
            const isDark = l < 0.5;
            const isNeutral = isDark ? (l < 0.2 || s < 0.12) : (s < 0.24 || (l > 0.8 && h > 200 && h < 280));
            const end = isDark ? darkEnd : lightEnd;
            const lightness = darkEnd[2] + l * (lightEnd[2] - darkEnd[2]);
            let [r, g, b] = toRGB([isNeutral ? end[0] : h, isNeutral ? end[1] : s, lightness]);
            // スライダーの調整。既定値なら何も変わらない。
            const { brightness, contrast, sepia, grayscale } = options;
            [r, g, b] = [r, g, b].map((v) => (v * brightness - 0.5) * contrast + 0.5);
            const gray = 0.2126 * r + 0.7152 * g + 0.0722 * b;
            [r, g, b] = [r, g, b].map((v) => v + (gray - v) * grayscale);
            const tone = [0.393 * r + 0.769 * g + 0.189 * b, 0.349 * r + 0.686 * g + 0.168 * b, 0.272 * r + 0.534 * g + 0.131 * b];
            return [r, g, b].map((v, i) => Math.round(Math.min(1, Math.max(0, v + (tone[i] - v) * sepia)) * 255));
        };
        const hex = (rgb) => '#' + rgb.map((v) => v.toString(16).padStart(2, '0')).join('');

        const notColors = new Set(['none', 'inherit', 'initial', 'unset', 'revert', 'auto', 'transparent', 'currentcolor']);
        let literals = new Map();
        /// 1 つの色。色でなければ null、変えなくてよければ元の文字列を返す。
        const softenLiteral = (text) => {
            const key = text.toLowerCase();
            if (notColors.has(key)) return null;
            if (literals.has(key)) return literals.get(key);
            const color = archParseColor(text);
            let result = null;
            if (color) {
                const rgb = color[3] === 0 ? null : soften(color);
                result = !rgb ? text : color[3] < 1 ? `rgba(${rgb.join(', ')}, ${+color[3].toFixed(3)})` : hex(rgb);
            }
            if (literals.size > 5000) literals.clear();
            literals.set(key, result);
            return result;
        };
        /// `255 255 255` や `0 0% 100%` のように、関数の外に置かれた成分だけの値。
        const softenComponents = (text, kind) => {
            const parts = text.trim().split(/[\s,]+/);
            if (parts.length !== 3 || !parts.every((part) => /^[\d.]+(%|deg)?$/.test(part))) return null;
            const color = archParseColor(`${kind}(${parts.join(', ')})`);
            if (!color) return null;
            const rgb = soften(color), separator = text.includes(',') ? ', ' : ' ';
            if (kind === 'rgb') return rgb.join(separator);
            const [h, s, l] = toHSL(rgb);
            return [h.toFixed(1), (s * 100).toFixed(1) + '%', (l * 100).toFixed(1) + '%'].join(separator);
        };
        const closing = (text, open) => {
            for (let i = open, depth = 0, quote = ''; i < text.length; i++) {
                const c = text[i];
                if (c === '\\') i++;
                else if (quote) { if (c === quote) quote = ''; }
                else if (c === '"' || c === "'") quote = c;
                else if (c === '(') depth++;
                else if (c === ')' && --depth === 0) return i;
            }
            return text.length - 1;
        };
        const softenFunction = (name, inner) => {
            if (!inner.includes('var(')) return softenLiteral(`${name}(${inner})`);
            // Tailwind の rgb(255 255 255 / var(--opacity)) のように、不透明度だけが変数のもの。
            const match = /^\s*([\d.]+(?:%|deg)?)[\s,]+([\d.]+%?)[\s,]+([\d.]+%?)\s*[,/]\s*(.+)$/s.exec(inner);
            if (!match || !/^(rgb|hsl)/i.test(name)) return null;
            const color = archParseColor(`${name.slice(0, 3)}(${match[1]}, ${match[2]}, ${match[3]})`);
            return color && `rgb(${soften(color).join(' ')} / ${match[4]})`;
        };
        const token = /url\(|["']|#[0-9a-f]{3,8}(?![\w-])|(rgba?|hsla?|hwb|lab|lch|oklab|oklch|color)\(|[\w-]+/gi;
        const softenValue = (value, isVariable) => {
            let output = '', from = 0, match;
            token.lastIndex = 0;
            while ((match = token.exec(value))) {
                const start = match.index, text = match[0];
                let end = start + text.length, next = null;
                if (/^url\($/i.test(text)) {
                    end = closing(value, end - 1) + 1;
                } else if (text === '"' || text === "'") {
                    while (end < value.length && value[end] !== text) end += value[end] === '\\' ? 2 : 1;
                    end++;
                } else if (match[1]) {
                    const close = closing(value, end - 1);
                    next = softenFunction(match[1], value.slice(end, close));
                    // 中の var() に含まれる色は、外側を変えられないときに個別に見る。
                    if (next !== null || !value.slice(end, close).includes('var(')) end = close + 1;
                } else if (text[0] === '#') {
                    next = softenLiteral(text);
                } else if (/^[a-z]{3,}$/i.test(text) && value[end] !== '('
                    // 変数には書体名なども入るため、値全体が色名のときだけ変える。
                    && (!isVariable || value.trim() === text)) {
                    next = softenLiteral(text);
                }
                if (next !== null && next !== text) {
                    output += value.slice(from, start) + next;
                    from = end;
                }
                token.lastIndex = end;
            }
            return from ? output + value.slice(from) : value;
        };

        // ---- スタイル宣言 ----
        const colorProperty = /^--|color$|^(background-image|fill|stroke|box-shadow|text-shadow|border-image-source)$/;
        const colorShorthand = /^(background|border(-(top|right|bottom|left|block|inline|image)(-(start|end))?)?|outline|column-rule|text-decoration|-webkit-text-stroke)$/;
        const mayHaveColor = /--|color|background|border|shadow|fill|stroke|outline|column-rule|text-decoration/;
        const shorthands = (name) => /^background/.test(name) ? ['background']
            : /^border/.test(name) ? [name.replace(/-color$/, ''), 'border-color', 'border']
            : [name.replace(/-color$/, '')];
        /// 宣言ごとの範囲。引用符と括弧の中にある `;` では区切らない。
        const declarationRanges = function* (text) {
            for (let start = 0; start < text.length;) {
                let end = start, depth = 0, quote = '';
                for (; end < text.length; end++) {
                    const c = text[end];
                    if (c === '\\') end++;
                    else if (quote) { if (c === quote) quote = ''; }
                    else if (c === '"' || c === "'") quote = c;
                    else if (c === '(') depth++;
                    else if (c === ')') depth--;
                    else if (c === ';' && depth <= 0) break;
                }
                end = Math.min(end, text.length);
                yield [start, end];
                start = end + 1;
            }
        };
        // 変数が rgb(var(--x)) のように使われると分かるまで、成分だけの値は保留する。
        let componentKinds = new Map(), componentUses = new Map(), aliases = new Map();
        const markComponent = (name, kind) => {
            if (componentKinds.has(name)) return;
            componentKinds.set(name, kind);
            for (const use of componentUses.get(name) || []) change(...use);
            for (const other of aliases.get(name) || []) markComponent(other, kind);
        };
        const push = (map, key, value) => map.has(key) ? map.get(key).push(value) : map.set(key, [value]);

        /// ページの宣言 → 変更の記録。同じ宣言を二重に変換しないための目印も兼ねる。
        const records = new Map();
        const softened = (name, value) => {
            const kind = componentKinds.get(name);
            return (kind && softenComponents(value, kind)) || softenValue(value, name.startsWith('--'));
        };
        const change = (style, name, value, priority) => {
            const next = softened(name, value);
            if (next === value) return;
            style.setProperty(name, next, priority);
            if (!records.has(style)) records.set(style, { rule: style.parentRule, changes: [] });
            const record = records.get(style);
            if (record.text) record.applied = style.cssText;
            else record.changes.push([name, value, priority, style.getPropertyValue(name)]);
        };
        /// 変数を大量に並べたルール（テーマ定義）は、1 つずつ書き換えると個数の 2 乗で遅くなるため、まとめて置き換える。
        const changeTogether = (style, text) => {
            const entries = [];
            let hasChange = false;
            for (const [start, end] of declarationRanges(text)) {
                const declaration = text.slice(start, end), colon = declaration.indexOf(':');
                const name = declaration.slice(0, colon).trim();
                if (colon < 0 || !(colorProperty.test(name) || colorShorthand.test(name))) { entries.push(declaration); continue; }
                const important = /\s*!important\s*$/i.exec(declaration);
                const value = declaration.slice(colon + 1, important ? important.index : undefined).trim();
                let next = value;
                if (name.startsWith('--') && isComponents(value) && !componentKinds.has(name)) {
                    push(componentUses, name, [style, name, value, important ? 'important' : '']);
                } else if (name.startsWith('--') && aliasOf(value)) noteAlias(name, aliasOf(value));
                else next = softened(name, value);
                hasChange = hasChange || next !== value;
                entries.push(next === value ? declaration : `${name}: ${next}${important ? ' !important' : ''}`);
            }
            if (!hasChange) return;
            style.cssText = entries.join(';');
            records.set(style, { rule: style.parentRule, changes: [], text, applied: style.cssText });
        };
        const isComponents = (value) => /^\s*[\d.]+(deg)?[\s,]+[\d.]+%?[\s,]+[\d.]+%?\s*$/.test(value);
        const aliasOf = (value) => (/^\s*var\(\s*(--[\w-]+)\s*\)\s*$/.exec(value) || [])[1];
        const noteAlias = (name, other) => {
            push(aliases, name, other);
            if (componentKinds.has(name)) markComponent(other, componentKinds.get(name));
        };
        const colorDeclarations = (style) => {
            const found = new Map();
            for (const name of Array.from(style)) {
                if (!colorProperty.test(name)) continue;
                let target = name, value = style.getPropertyValue(name);
                // var() を含む一括指定は、個別のプロパティでは空になる。
                if (!value) target = shorthands(name).find((candidate) => (value = style.getPropertyValue(candidate)));
                if (target && value && !found.has(target)) found.set(target, value);
            }
            return found;
        };
        const visitStyle = (style) => {
            if (records.has(style)) return;
            const text = style.cssText;
            if (!mayHaveColor.test(text)) return;
            for (const [, kind, name] of text.matchAll(/\b(rgb|hsl)a?\(\s*var\(\s*(--[\w-]+)/gi)) markComponent(name, kind.toLowerCase());
            if (style.length > 40 && Array.from(style).filter((name) => name.startsWith('--')).length > 40) { changeTogether(style, text); return; }
            for (const [name, value] of colorDeclarations(style)) {
                const priority = style.getPropertyPriority(name);
                if (name.startsWith('--')) {
                    const alias = aliasOf(value);
                    if (alias) { noteAlias(name, alias); continue; }
                    if (!componentKinds.has(name) && isComponents(value)) {
                        push(componentUses, name, [style, name, value, priority]);
                        continue;
                    }
                }
                change(style, name, value, priority);
            }
        };
        const isPrint = (media) => !!media && media.mediaText.trim().toLowerCase() === 'print';
        const visitRules = (rules, owner) => {
            for (const rule of rules) {
                if (isPrint(rule.media)) continue;
                if (rule.style) visitStyle(rule.style);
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
            visitRules(rules, owner);
        };
        /// 別ドメインの CSS は中身を読めないため、本文を取り寄せ、直後に写しを置いて変換する。
        const requestCopy = async (href, owner) => {
            const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.archStylesheet;
            if (!handler || !href || !owner || !/^https?:/.test(href)) return;
            const known = copies.get(href);
            if (known && (known.loading || !known.text || (known.element && known.element.isConnected))) return;
            const copy = known || { text: null, element: null };
            copies.set(href, copy);
            if (!copy.text) {
                copy.loading = true;
                loadingCopies++;
                try { copy.text = await handler.postMessage(href); } catch (error) { copy.text = null; }
                copy.loading = false;
                loadingCopies--;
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
        let base = null, inline = null, inlineKeys = new Set();
        const quoted = (text) => '"' + text.replace(/["\\]/g, '\\$&').replace(/\n/g, '\\a ') + '"';
        const scratch = document.createElement('i').style;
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
                        for (const [name, value] of colorDeclarations(scratch)) {
                            const next = softenValue(value, name.startsWith('--'));
                            if (next !== value) body += `${name}: ${next} !important;`;
                        }
                        if (body) insert(inline.sheet, `[style${operator}${quoted(fragment)}] { ${body} }`);
                    }
                }
            }
        };
        const attributes = [
            ['bgcolor', '', 'background-color'], ['color', 'font', 'color'], ['text', 'body', 'color'], ['link', 'body', 'color', ' a:any-link'],
        ];
        const visitAttributes = (element) => {
            for (const [name, tag, property, inner = ''] of attributes) {
                if (tag && element.localName !== tag) continue;
                const value = element.getAttribute(name);
                const key = `${tag}[${name}]${value}`;
                if (!value || inlineKeys.has(key)) continue;
                inlineKeys.add(key);
                const next = softenLiteral(/^[0-9a-f]{6}$/i.test(value) ? '#' + value : value);
                // 詳細度 0 で先頭に置き、ページの CSS があればそちらを優先する。
                if (next) insert(base.sheet.cssRules[0], `:where(${tag}[${name}=${quoted(value)}]${inner}) { ${property}: ${next} }`);
            }
        };
        const insert = (parent, rule) => {
            try { parent.insertRule(rule, parent.cssRules.length); } catch (error) { /* 解釈できない値は元のまま */ }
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
                if (element.hasAttribute('bgcolor') || element.localName === 'font' || element.localName === 'body') visitAttributes(element);
            };
            if (root.nodeType === 1) visit(root);
            if (root.querySelectorAll) for (const element of root.querySelectorAll('*')) visit(element);
            scheduleWhite();
        };

        // ---- 下地 ----
        const ownStyle = (kind) => {
            const element = document.createElement('style');
            element.setAttribute(ownAttribute, kind);
            return element;
        };
        const mount = () => {
            const parent = document.head || document.documentElement;
            if (!parent) return;
            if (!base || !base.isConnected) {
                base = ownStyle('base');
                const color = (text) => softenLiteral(text);
                // 先頭で宣言したレイヤーは最も弱い。@layer を使うページの指定にも勝たないようにする。
                base.textContent = `@layer arch-light-base { :where(html) { color: ${color('#000')} }
                    :where(a:any-link) { color: ${color('#0000ee')} }
                    :where(a:visited) { color: ${color('#551a8b')} }
                    :where(a:active) { color: ${color('#f00')} }
                    :where([${whiteAttribute}=field]) { border: 1px solid ${color('#a0a0a0')}; border-radius: 4px; padding: 2px } }`;
                parent.prepend(base);
                inlineKeys = new Set();
                if (inline) inline.remove();
                inline = ownStyle('inline');
                parent.append(inline);
                for (const rule of whiteRules()) insert(inline.sheet, rule);
                if (document.body) visitTree(document.documentElement);
            }
        };
        /// ページに背景の指定がないときだけ、白い下地を和らげる。
        let hasCanvas = false;
        const updateCanvas = () => {
            if (!base || !base.sheet || !base.sheet.cssRules.length) return;
            hasCanvas = !!document.body;
            const style = base.sheet.cssRules[0].cssRules[0].style;
            style.removeProperty('background-color');
            const isClear = (element) => {
                const computed = getComputedStyle(element), color = archParseColor(computed.backgroundColor);
                return computed.backgroundImage === 'none' && (!color || color[3] === 0);
            };
            if ([document.documentElement, document.body].every((element) => !element || isClear(element))) {
                style.setProperty('background-color', softenLiteral('#fff'));
            }
        };

        // ---- 変換し漏れた白 ----
        // OS 標準の入力欄や、中身を取り寄せられなかった CSS の白は、表示された色を見て弱める。文字と画像には触らない。
        const whiteAttribute = 'data-arch-light-white';
        const whiteCandidates = new Set();
        let whiteTimer = 0, loadingCopies = 0;
        const isField = (element) => /^(textarea|select)$/.test(element.localName)
            || (element.localName === 'input' && !/^(button|submit|reset|checkbox|radio|range|color|file|image|hidden)$/.test(element.type));
        const isTooWhite = (element) => {
            const color = archParseColor(getComputedStyle(element).backgroundColor);
            if (!color || color[3] < 0.5 || toHSL(color)[2] < lightEnd[2] + 0.04) return false;
            if (isField(element)) return true;
            // つまみや色見本のような小さい部品は、白いことに意味があるので残す。
            const box = element.getBoundingClientRect();
            return box.width >= 40 && box.height >= 20 && !(element.parentElement && element.parentElement.isContentEditable);
        };
        const scanWhite = () => {
            whiteTimer = 0;
            if (!options || paused) return;
            // 読み込みの途中で決めると、後から届く CSS の色を隠してしまう。
            if (document.readyState !== 'complete' || loadingCopies) { scheduleWhite(); return; }
            const found = [];
            let count = 0;
            for (const element of whiteCandidates) {
                whiteCandidates.delete(element);
                if (element.isConnected && !element.hasAttribute(whiteAttribute) && isTooWhite(element)) found.push(element);
                if (++count >= 400) break;
            }
            for (const element of found) element.setAttribute(whiteAttribute, isField(element) ? 'field' : '');
            if (whiteCandidates.size) whiteTimer = setTimeout(scanWhite, 16);
        };
        const scheduleWhite = () => {
            if (whiteCandidates.size && !whiteTimer) whiteTimer = setTimeout(scanWhite, 300);
        };
        /// 色の調整値に合わせた、白を弱めるルール。
        const whiteRules = () => {
            const white = soften([255, 255, 255, 1]);
            const level = (0.2126 * white[0] + 0.7152 * white[1] + 0.0722 * white[2]) / 255;
            return [
                // ページ側の !important な指定にも勝てるよう、ID 2 つ分の詳細度を足す。
                `[${whiteAttribute}]:not(#arch-none#arch-none) { background-color: ${hex(white)} !important }`,
                // 埋め込みページの中は読めないため、まとめて明るさを下げる。動画プレーヤーは除く。
                `iframe:not([allowfullscreen], [webkitallowfullscreen], [allow*="fullscreen"], [allow*="encrypted-media"]) { filter: brightness(${level.toFixed(3)}) }`,
            ];
        };

        // ---- 監視 ----
        let timer = 0;
        const added = new Set();
        const flush = () => {
            clearTimeout(timer);
            timer = 0;
            if (!options || paused) return;
            mount();
            visitSheets();
            for (const node of added) if (node.isConnected) visitTree(node);
            added.clear();
            // 下地の確認はページ全体のスタイルを計算し直すため、CSS が変わったときだけ行う。
            if (hasNewRules || !hasCanvas) updateCanvas();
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
                    added.add(node);
                }
            }
            // 新しいスタイルは描画される前に、それ以外はまとめて処理する。
            if (hasSheet && base && !paused) visitSheets();
            schedule();
        });
        const onLoad = (event) => {
            const sheet = event.target && event.target.sheet;
            if (!options || !sheet) return;
            sheets.delete(sheet);
            if (base && !paused) visitSheets();
            schedule();
        };
        let paused = false;
        const restore = () => {
            for (const [style, { changes, text, applied }] of records) {
                if (text && style.cssText === applied) { style.cssText = text; continue; }
                for (const [name, value, priority, applied] of changes) {
                    // ページ側が後から変えた値は戻さない。
                    if (style.getPropertyValue(name) === applied) style.setProperty(name, value, priority);
                }
            }
            records.clear();
            for (const copy of copies.values()) if (copy.element) { copy.element.remove(); copy.element = null; }
            for (const element of [base, inline]) if (element) element.remove();
            base = inline = null;
            clearTimeout(whiteTimer);
            whiteTimer = 0;
            whiteCandidates.clear();
            for (const element of document.querySelectorAll(`[${whiteAttribute}]`)) element.removeAttribute(whiteAttribute);
            hasCanvas = false;
            sheetCount = 0;
            sheets = new WeakMap();
            componentKinds = new Map(); componentUses = new Map(); aliases = new Map();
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

        return {
            start(next) {
                // 明暗の判定し直しのたびに呼ばれる。テーマが変わった可能性があるので下地も見直す。
                if (options && JSON.stringify(options) === JSON.stringify(next)) { hasCanvas = false; flush(); return; }
                if (options) restore();
                else {
                    document.addEventListener('load', onLoad, true);
                    observer.observe(document, { childList: true, subtree: true, attributes: true, attributeFilter: ['style', 'bgcolor', 'color', 'media', 'disabled', 'href', 'rel'] });
                    for (const root of shadowRoots) observer.observe(root, { childList: true, subtree: true });
                }
                options = next;
                literals = new Map();
                flush();
            },
            stop() {
                if (!options) return;
                document.removeEventListener('load', onLoad, true);
                observer.disconnect();
                clearTimeout(timer);
                timer = 0;
                added.clear();
                restore();
                options = null;
            },
            /// 明暗の判定中だけ、こちらが敷いた下地を外す。
            setBaseDisabled(value) { if (base && base.sheet) base.sheet.disabled = value; }
        };
    })();
    """#
}
