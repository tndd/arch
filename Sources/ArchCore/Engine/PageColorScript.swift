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
        const paperEnd = darkEnd, inkEnd = toHSL([0xe8, 0xe6, 0xe3]);
        let options = null;
        /// 0...255 の色の明るさ（0...1）。
        const luminance = ([r, g, b]) => (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255;
        const isDarkScheme = () => options.scheme === 'dark';
        const scale = (x, a, b, c, d) => (x - a) * (d - c) / (b - a) + c;
        /// ダークでの背景。元から暗いものは暗いまま、明るいものほど下地の色に近づける。
        const darkBackground = ([h, s, l]) => {
            const isNeutral = s < 0.12 || (l > 0.8 && h > 200 && h < 280);
            if (l < 0.5) return isNeutral ? [paperEnd[0], paperEnd[1], l * 0.8] : [h, s, l * 0.8];
            let lightness = scale(l, 0.5, 1, 0.4, paperEnd[2]);
            if (isNeutral) return [paperEnd[0], paperEnd[1], lightness];
            if (h > 60 && h < 180) h = h > 120 ? scale(h, 120, 180, 135, 180) : scale(h, 60, 120, 60, 105);
            if (h > 40 && h < 80) lightness *= 0.75;
            return [h, s, lightness];
        };
        /// ダークでの文字。暗いものほど明るくする。
        const darkText = ([h, s, l]) => {
            const isNeutral = l < 0.2 || s < 0.24, isBlue = !isNeutral && h > 205 && h < 245;
            const hue = isBlue ? scale(h, 205, 245, 205, 220) : h;
            const lightness = l > 0.5 ? scale(l, 0.5, 1, 0.55, inkEnd[2])
                : scale(l, 0, 0.5, inkEnd[2], isBlue ? 0.6 : 0.55);
            return isNeutral ? [inkEnd[0], inkEnd[1], lightness] : [hue, s, lightness];
        };
        const darkBorder = ([h, s, l]) => {
            const end = l < 0.5 ? inkEnd : paperEnd, isNeutral = l < 0.2 || s < 0.24;
            return [isNeutral ? end[0] : h, isNeutral ? end[1] : s, scale(l, 0, 1, 0.5, 0.2)];
        };
        const lightAny = ([h, s, l]) => {
            const isDark = l < 0.5;
            const isNeutral = isDark ? (l < 0.2 || s < 0.12) : (s < 0.24 || (l > 0.8 && h > 200 && h < 280));
            const end = isDark ? darkEnd : lightEnd;
            const lightness = darkEnd[2] + l * (lightEnd[2] - darkEnd[2]);
            return [isNeutral ? end[0] : h, isNeutral ? end[1] : s, lightness];
        };
        /// 用途は `bg`（背景と影）、`text`、`border`。ライトではどれも同じ変換になる。
        const soften = (rgb, role) => {
            const convert = !isDarkScheme() ? lightAny : role === 'bg' ? darkBackground : role === 'border' ? darkBorder : darkText;
            let [r, g, b] = toRGB(convert(toHSL(rgb)));
            // スライダーの調整。既定値なら何も変わらない。
            const { brightness, contrast, sepia, grayscale } = options;
            [r, g, b] = [r, g, b].map((v) => (v * brightness - 0.5) * contrast + 0.5);
            const gray = 0.2126 * r + 0.7152 * g + 0.0722 * b;
            [r, g, b] = [r, g, b].map((v) => v + (gray - v) * grayscale);
            const tinted = [0.393 * r + 0.769 * g + 0.189 * b, 0.349 * r + 0.686 * g + 0.168 * b, 0.272 * r + 0.534 * g + 0.131 * b];
            const result = [r, g, b].map((v, i) => Math.round(Math.min(1, Math.max(0, v + (tinted[i] - v) * sepia)) * 255));
            if (isDarkScheme() && role !== 'border') noteTone(result, rgb, role);
            return result;
        };
        /// 変換後の色 → 元が暗かったか。変換中のページでも、本来の配色を判定できるようにする。
        /// 明るい色と暗い色が同じ結果になることがあるため、青の奇数・偶数（見た目では分からない差）で分ける。
        let tones = new Map();
        const noteTone = (result, rgb, role) => {
            const isDark = luminance(rgb) < 0.4;
            if ((result[2] % 2 === 1) !== (isDark === (role === 'text'))) result[2] += result[2] < 255 ? 1 : -1;
            tones.set(role + result.join(), isDark);
        };
        const hex = (rgb) => '#' + rgb.map((v) => v.toString(16).padStart(2, '0')).join('');

        const notColors = new Set(['none', 'inherit', 'initial', 'unset', 'revert', 'auto', 'transparent', 'currentcolor']);
        let literals = new Map();
        /// 1 つの色。色でなければ null、変えなくてよければ元の文字列を返す。
        const softenLiteral = (text, role) => {
            if (notColors.has(text.toLowerCase())) return null;
            const key = role + text.toLowerCase();
            if (literals.has(key)) return literals.get(key);
            const color = archParseColor(text);
            let result = null;
            if (color) {
                const rgb = color[3] === 0 ? null : soften(color, role);
                result = !rgb ? text : color[3] < 1 ? `rgba(${rgb.join(', ')}, ${+color[3].toFixed(3)})` : hex(rgb);
            }
            if (literals.size > 5000) literals.clear();
            literals.set(key, result);
            return result;
        };
        /// `255 255 255` や `0 0% 100%` のように、関数の外に置かれた成分だけの値。
        const softenComponents = (text, kind, role) => {
            const parts = text.trim().split(/[\s,]+/);
            if (parts.length !== 3 || !parts.every((part) => /^[\d.]+(%|deg)?$/.test(part))) return null;
            const color = archParseColor(`${kind}(${parts.join(', ')})`);
            if (!color) return null;
            const rgb = soften(color, role), separator = text.includes(',') ? ', ' : ' ';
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
        const softenFunction = (name, inner, role) => {
            if (!inner.includes('var(')) return softenLiteral(`${name}(${inner})`, role);
            if (isDarkScheme() && /^(rgb|hsl)/i.test(name) && /^\s*var\(/.test(inner)) {
                const open = inner.indexOf('('), end = closing(inner, open) + 1;
                const first = roleVariable(inner.slice(open + 1, end - 1), role, name.slice(0, 3).toLowerCase());
                return `${name}(${first}${inner.slice(end)})`;
            }
            // Tailwind の rgb(255 255 255 / var(--opacity)) のように、不透明度だけが変数のもの。
            const match = /^\s*([\d.]+(?:%|deg)?)[\s,]+([\d.]+%?)[\s,]+([\d.]+%?)\s*[,/]\s*(.+)$/s.exec(inner);
            if (!match || !/^(rgb|hsl)/i.test(name)) return null;
            const color = archParseColor(`${name.slice(0, 3)}(${match[1]}, ${match[2]}, ${match[3]})`);
            return color && `rgb(${soften(color, role).join(' ')} / ${match[4]})`;
        };
        const token = /url\(|var\(|["']|#[0-9a-f]{3,8}(?![\w-])|(rgba?|hsla?|hwb|lab|lch|oklab|oklch|color)\(|[\w-]+/gi;
        const softenValue = (value, isVariable, role) => {
            let output = '', from = 0, match;
            token.lastIndex = 0;
            while ((match = token.exec(value))) {
                const start = match.index, text = match[0];
                let end = start + text.length, next = null;
                if (/^url\($/i.test(text)) {
                    end = closing(value, end - 1) + 1;
                } else if (/^var\($/i.test(text)) {
                    if (isDarkScheme()) {
                        const close = closing(value, end - 1);
                        next = roleVariable(value.slice(end, close), role, null);
                        end = close + 1;
                    }
                } else if (text === '"' || text === "'") {
                    while (end < value.length && value[end] !== text) end += value[end] === '\\' ? 2 : 1;
                    end++;
                } else if (match[1]) {
                    const close = closing(value, end - 1);
                    next = softenFunction(match[1], value.slice(end, close), role);
                    // 中の var() に含まれる色は、外側を変えられないときに個別に見る。
                    if (next !== null || !value.slice(end, close).includes('var(')) end = close + 1;
                } else if (text[0] === '#') {
                    next = softenLiteral(text, role);
                } else if (/^[a-z]{3,}$/i.test(text) && value[end] !== '('
                    // 変数には書体名なども入るため、値全体が色名のときだけ変える。
                    && (!isVariable || value.trim() === text)) {
                    next = softenLiteral(text, role);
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
        /// 色を変える余地のない宣言しか持たないルールを、中を読まずに除く。`cssText` で使う。
        /// 何万件ものルールを持つページでは、1 件ずつプロパティを読むだけで表示が遅れる。
        const hasColorDeclaration = new RegExp(String.raw`(?:^|[;\s])(?:--|(?:[\w-]*color|background(?:-image)?|fill|stroke|(?:box|text)-shadow`
            + String.raw`|border(?:-(?:top|right|bottom|left|block|inline|image)(?:-(?:start|end|source))?)?|outline|column-rule|text-decoration|-webkit-text-stroke)\s*:`
            + String.raw`\s*(?!(?:0(?:px)?|none|inherit|initial|unset|transparent|currentcolor)(?: !important)?;))`, 'i');
        const shorthands = (name) => /^background/.test(name) ? ['background']
            : /^border/.test(name) ? [name.replace(/-color$/, ''), name.replace(/-(start|end)-color$/, '-color'), name.replace(/-(start|end)-color$/, ''), 'border-color', 'border']
            : [name.replace(/-color$/, '')];
        const hasMask = (style) => /url\(|var\(/.test(style.getPropertyValue('mask-image') || style.getPropertyValue('-webkit-mask-image') || style.getPropertyValue('mask'));
        const roleOf = (name, style) => {
            if (/^(border|outline|column-rule)/.test(name)) return 'border';
            // 背景を文字の形に切り抜く場合、その背景が文字の色になる。
            // マスク画像で型抜きしたアイコンも、背景色がアイコンの色になる。
            if (/^background/.test(name)) return /text/.test(style.getPropertyValue('-webkit-background-clip')) || hasMask(style) ? 'text' : 'bg';
            return /shadow$|^scrollbar-color$/.test(name) ? 'bg' : 'text';
        };
        // ---- ダークの変数 ----
        // 同じ変数が背景にも文字にも使われるため、元の変数は残し、使われた用途の分だけ複製を定義する。
        let variableUses = new Map(), variableDeclarations = new Map();
        const roleName = (name, role) => `--arch-${role}${name}`;
        /// `var()` の中身を、用途別の複製を先に見る形へ書き換える。
        const roleVariable = (inner, role, kind) => {
            const comma = inner.indexOf(','), name = (comma < 0 ? inner : inner.slice(0, comma)).trim();
            if (!name.startsWith('--') || name.startsWith('--arch-')) return `var(${inner})`;
            useVariable(name, role, kind);
            let fallback = '';
            if (comma >= 0) {
                const value = inner.slice(comma + 1);
                fallback = ', ' + ((kind && softenComponents(value, kind, role)) || softenValue(value, false, role));
            }
            return `var(${roleName(name, role)}, var(${name}${fallback}))`;
        };
        const useVariable = (name, role, kind) => {
            if (!variableUses.has(name)) variableUses.set(name, new Map());
            const roles = variableUses.get(name);
            if (roles.has(role) && (!kind || roles.get(role) === kind)) return;
            roles.set(role, kind);
            for (const declaration of variableDeclarations.get(name) || []) defineVariable(name, declaration, role, kind);
        };
        const defineVariable = (name, { style, value, priority }, role, kind) => {
            const record = records.get(style);
            if (!record) return;
            const alias = aliasOf(value);
            const next = alias ? roleVariable(alias, role, kind)
                : (kind && isComponents(value) && softenComponents(value, kind, role)) || softenValue(value, true, role);
            style.setProperty(roleName(name, role), next, priority);
            record.added.add(roleName(name, role));
        };
        const declareVariable = (style, name, value, priority) => {
            const declaration = { style, value, priority };
            push(variableDeclarations, name, declaration);
            for (const [role, kind] of variableUses.get(name) || []) defineVariable(name, declaration, role, kind);
        };
        const visitDarkStyle = (style, text) => {
            if (!hasColorDeclaration.test(text) && !text.includes('mix-blend-mode')) return;
            records.set(style, { rule: style.parentRule, changes: [], added: new Set() });
            // 乗算で重ねた画像は、暗い下地の上では見えなくなる。
            if (/^(multiply|darken|color-burn)$/.test(style.getPropertyValue('mix-blend-mode'))) {
                replace(style, 'mix-blend-mode', style.getPropertyValue('mix-blend-mode'), 'normal', style.getPropertyPriority('mix-blend-mode'));
            }
            const isTheme = style.length > 40;
            if (isTheme) {
                for (const [start, end] of declarationRanges(text)) {
                    const declaration = text.slice(start, end), colon = declaration.indexOf(':'), name = declaration.slice(0, colon).trim();
                    if (!name.startsWith('--')) continue;
                    const important = /\s*!important\s*$/i.exec(declaration);
                    declareVariable(style, name, declaration.slice(colon + 1, important ? important.index : undefined).trim(), important ? 'important' : '');
                }
            }
            for (const [name, value] of colorDeclarations(style, isTheme)) {
                const priority = style.getPropertyPriority(name);
                if (name.startsWith('--')) declareVariable(style, name, value, priority);
                else {
                    const next = softenValue(value, false, roleOf(name, style));
                    if (next !== value) replace(style, name, value, next, priority);
                }
            }
        };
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
            return (kind && softenComponents(value, kind, 'any')) || softenValue(value, name.startsWith('--'), 'any');
        };
        const change = (style, name, value, priority) => {
            const next = softened(name, value);
            if (next !== value) replace(style, name, value, next, priority);
        };
        const replace = (style, name, value, next, priority) => {
            style.setProperty(name, next, priority);
            if (!records.has(style)) records.set(style, { rule: style.parentRule, changes: [], added: new Set() });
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
            records.set(style, { rule: style.parentRule, changes: [], added: new Set(), text, applied: style.cssText });
        };
        const isComponents = (value) => /^\s*[\d.]+(deg)?[\s,]+[\d.]+%?[\s,]+[\d.]+%?\s*$/.test(value);
        const aliasOf = (value) => (/^\s*var\(\s*(--[^\s,)]+)\s*\)\s*$/.exec(value) || [])[1];
        const noteAlias = (name, other) => {
            push(aliases, name, other);
            if (componentKinds.has(name)) markComponent(other, componentKinds.get(name));
        };
        const colorDeclarations = (style, skipsVariables = false) => {
            const found = new Map();
            for (let i = 0, length = style.length; i < length; i++) {
                const name = style[i];
                if (!colorProperty.test(name) || (skipsVariables && name.startsWith('--'))) continue;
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
            if (isDarkScheme()) { visitDarkStyle(style, text); return; }
            if (!hasColorDeclaration.test(text)) return;
            for (const [, kind, name] of text.matchAll(/\b(rgb|hsl)a?\(\s*var\(\s*(--[^\s,)]+)/gi)) markComponent(name, kind.toLowerCase());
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

        // ---- 下地 ----
        /// 埋め込みの要素と中のページで color-scheme が違うと、WebKit は埋め込みに不透明な下地を敷く。透明な埋め込みは下を隠し、
        /// 読み込み待ちの埋め込みは白く光る。埋め込みの要素には引き継がせず、中では html を避けて body に指定する。
        const frameTags = 'iframe, frame, object, embed';
        const ownStyle = (kind) => {
            const element = document.createElement('style');
            element.setAttribute(ownAttribute, kind);
            return element;
        };
        const mount = () => {
            const parent = document.head || document.documentElement;
            if (!parent) return;
            // ページが head を作り直すと、こちらのルールも失われる。
            if (!base || !base.isConnected || !inline.isConnected || inline.sheet !== inlineSheet) {
                if (base) base.remove();
                base = ownStyle('base');
                const color = (text, role = 'text') => softenLiteral(text, role);
                // 先頭で宣言したレイヤーは最も弱い。@layer を使うページの指定にも勝たないようにする。
                base.textContent = `@layer arch-page-color { :where(html) { color: ${color('#000')}; ${isEmbedded ? '' : `background-color: ${color('#fff', 'bg')}`} }
                    :where(a:any-link) { color: ${color('#0000ee')} }
                    :where(a:visited) { color: ${color('#551a8b')} }
                    :where(a:active) { color: ${color('#f00')} }
                    :where([${whiteAttribute}=field]) { border: 1px solid ${color('#a0a0a0', 'border')}; border-radius: 4px; padding: 2px }
                    ${isDarkScheme() ? `${isEmbedded ? 'body' : 'html'} { color-scheme: dark !important } :where(${frameTags}) { color-scheme: normal }
                        ${isEmbedded ? `:where(html) { scrollbar-color: ${color('#a0a0a0', 'border')} transparent }` : ''}
                        :where(svg:not([fill])) { fill: ${color('#000')} }
                        :where(svg[${keepAttribute}]:not([fill])) { fill: #000 }` : ''} }`;
                parent.prepend(base);
                inlineKeys = new Set();
                if (inline) inline.remove();
                inline = ownStyle('inline');
                parent.append(inline);
                inlineSheet = inline.sheet;
                gradients.clear();
                for (const element of document.querySelectorAll(`[${gradientAttribute}]`)) element.removeAttribute(gradientAttribute);
                for (const rule of whiteRules()) insert(inline.sheet, rule);
                if (document.body) visitTree(document.documentElement);
            }
        };
        /// ページに背景の指定がないときだけ、白い下地を和らげる。
        /// 確かめるにはページ全体のスタイル計算が要り、重いページでは 1 回 0.2 秒かかる。
        /// 敷いた下地の色で見分けられるため、外して確かめることはせず、変わるときだけ書き換える。
        let hasCanvas = false, canvasFrame = 0, canvasTimer = 0;
        const isCanvasColor = (color) => color[3] === 1 && hex(color.slice(0, 3)) === softenLiteral('#fff', 'bg');
        const updateCanvas = () => {
            cancelCanvas();
            if (!options || paused || !base || !base.sheet || !base.sheet.cssRules.length) return;
            hasCanvas = !!document.body;
            // アニメーションの途中の色を読むと、下地が要らないと誤って外してしまう。
            if (skipFrame) finishTransitions();
            const style = base.sheet.cssRules[0].cssRules[0].style;
            const isClear = (element) => {
                const computed = getComputedStyle(element), color = archParseColor(computed.backgroundColor);
                return computed.backgroundImage === 'none' && (!color || color[3] === 0 || isCanvasColor(color));
            };
            const wanted = [document.documentElement, document.body].every((element) => !element || isClear(element));
            if (wanted === (style.getPropertyValue('background-color') !== '')) return;
            if (wanted) style.setProperty('background-color', softenLiteral('#fff', 'bg'));
            else style.removeProperty('background-color');
        };
        const cancelCanvas = () => {
            cancelAnimationFrame(canvasFrame);
            clearTimeout(canvasTimer);
            canvasFrame = canvasTimer = 0;
        };
        /// 描画の直前にまとめて確かめ、描画のためのスタイル計算と 1 回で済ませる。
        /// 画面に出ていないタブでは描画が来ないため、時間でも動かす。
        const scheduleCanvas = () => {
            if (isEmbedded) return;
            if (!canvasFrame) canvasFrame = requestAnimationFrame(updateCanvas);
            if (!canvasTimer) canvasTimer = setTimeout(updateCanvas, 200);
        };

        // ---- 変換し漏れた白 ----
        // OS 標準の入力欄や、中身を取り寄せられなかった CSS の白は、表示された色を見て弱める。文字と画像には触らない。
        const whiteAttribute = 'data-arch-color-white';
        const whiteCandidates = new Set();
        let whiteTimer = 0, loadingCopies = 0, coversBody = false, hasPainted = false;
        const isField = (element) => /^(textarea|select)$/.test(element.localName)
            || (element.localName === 'input' && !/^(button|submit|reset|checkbox|radio|range|color|file|image|hidden)$/.test(element.type));
        const isTooWhite = (element) => {
            if (isEdited(element.parentElement)) return false;
            const color = archParseColor(getComputedStyle(element).backgroundColor);
            if (!color || color[3] < 0.5 || toHSL(color)[2] < (isDarkScheme() ? 0.65 : lightEnd[2] + 0.04)) return false;
            if (isField(element)) return true;
            // つまみや色見本のような小さい部品は、白いことに意味があるので残す。
            const box = element.getBoundingClientRect();
            return box.width >= 40 && box.height >= 20;
        };
        /// 編集中の文書の中か。目印の属性を付けると、文書と一緒に保存されてしまう。
        const isEdited = (element) => {
            while (element && !('isContentEditable' in element)) element = element.parentElement;
            return !!element && element.isContentEditable;
        };
        const hasOwnText = (element) => Array.from(element.childNodes).some((node) => node.nodeType === 3 && node.data.trim());
        /// 変換した文字は必ず明るくなるため、暗い下地に残った暗い文字は変換し漏れ。
        const isLostText = (element) => {
            if (element.isContentEditable || !hasOwnText(element)) return false;
            const color = archParseColor(getComputedStyle(element).color);
            if (!color || color[3] < 0.5 || toHSL(color)[2] > 0.35) return false;
            for (let node = element; node; node = node.parentElement) {
                const style = getComputedStyle(node), back = archParseColor(style.backgroundColor);
                if (style.backgroundImage !== 'none') return false;
                if (back && back[3] >= 0.5) return node.hasAttribute(whiteAttribute) || toHSL(back)[2] < 0.45;
            }
            return true;
        };

        // 黒いロゴやアイコンは暗い下地に沈むため、透明な背景に暗い色だけで描かれた小さな画像を反転する。
        const iconAttribute = 'data-arch-color-icon', textAttribute = 'data-arch-color-text';
        const iconResults = new Map();
        const isDarkIcon = (url) => {
            if (!iconResults.has(url)) {
                if (iconResults.size >= 200) return Promise.resolve(false);
                iconResults.set(url, new Promise((resolve) => {
                    const image = new Image();
                    image.crossOrigin = 'anonymous';
                    image.onerror = () => resolve(false);
                    image.onload = () => {
                        try {
                            const canvas = document.createElement('canvas'), size = canvas.width = canvas.height = 32;
                            const context = canvas.getContext('2d', { willReadFrequently: true });
                            context.drawImage(image, 0, 0, size, size);
                            const data = context.getImageData(0, 0, size, size).data;
                            let opaque = 0, dark = 0;
                            for (let i = 0; i < data.length; i += 4) {
                                if (data[i + 3] < 100) continue;
                                opaque++;
                                if (Math.max(data[i], data[i + 1], data[i + 2]) < 110) dark++;
                            }
                            resolve(opaque > 8 && opaque < size * size * 0.9 && dark > opaque * 0.8);
                        } catch (error) { resolve(false); }
                    };
                    image.src = url;
                }));
            }
            return iconResults.get(url);
        };
        const inspectIcon = (element) => {
            if (isEdited(element)) return;
            let url = null;
            const mask = getComputedStyle(element);
            if (/url\(/.test(mask.maskImage)) {
                const color = archParseColor(mask.backgroundColor);
                if (color && color[3] >= 0.5 && toHSL(color)[2] < 0.45) element.setAttribute(iconAttribute, '');
                return;
            }
            if (element.localName === 'img') url = element.currentSrc || element.src;
            else if (!element.childElementCount && !element.textContent.trim()) {
                const style = getComputedStyle(element), color = archParseColor(style.backgroundColor);
                const match = /^url\("([^"]+)"\)$/.exec(style.backgroundImage);
                if (match && (!color || color[3] === 0)) url = match[1];
            }
            if (!url) return;
            const box = element.getBoundingClientRect();
            if (box.width < 8 || box.height < 8 || box.width > 400 || box.height > 200) return;
            isDarkIcon(url).then((isDark) => { if (isDark && options && isDarkScheme() && !paused) element.setAttribute(iconAttribute, ''); });
        };
        /// 明るい写真に載せた暗い文字は、明るくすると読めなくなる。元の暗さに戻す。
        const isTextOnPhoto = (element, photos) => {
            if (element.isContentEditable || !hasOwnText(element)) return false;
            const color = archParseColor(getComputedStyle(element).color);
            if (!color || tones.get('text' + color.slice(0, 3).join()) !== true) return false;
            const box = element.getBoundingClientRect();
            if (!box.width || !box.height || !element.checkVisibility()) return false;
            const under = photos.filter(({ image, rect }) => rect.left <= box.left + 4 && rect.right >= box.right - 4
                && rect.top <= box.top + 4 && rect.bottom >= box.bottom - 4 && !element.contains(image));
            for (let node = element, depth = 0; node && depth < 8; node = node.parentElement, depth++) {
                if (under.some(({ image }) => node.contains(image))) return true;
                const style = getComputedStyle(node), back = archParseColor(style.backgroundColor);
                if (/url\(/.test(style.backgroundImage) && /cover|contain/.test(style.backgroundSize)) return true;
                if (back && back[3] >= 0.5) return false;
            }
            return false;
        };
        // background の一括指定に変数と個別指定が混ざると、CSSOM からは元の値を読めない。
        // 変換できずに残った明るいグラデーションは、表示された値から変換する。
        const gradientAttribute = 'data-arch-color-gradient';
        const gradients = new Map();
        const softenGradient = (element) => {
            if (isEdited(element)) return;
            const value = getComputedStyle(element).backgroundImage;
            if (!value.includes('gradient(') || value.includes('url(') || !element.textContent.trim()) return;
            const isLight = (value.match(/(?:rgba?|color|oklch|oklab|lab|lch)\([^()]*\)/g) || []).some((text) => {
                const color = archParseColor(text);
                return !!color && color[3] >= 0.5 && toHSL(color)[2] >= 0.65;
            });
            if (!isLight) return;
            if (!gradients.has(value)) {
                if (gradients.size >= 100) return;
                const id = String(gradients.size);
                gradients.set(value, id);
                insert(inline.sheet, `[${gradientAttribute}="${id}"]:not(#arch-none#arch-none) { background-image: ${softenValue(value, false, 'bg')} !important }`);
            }
            element.setAttribute(gradientAttribute, gradients.get(value));
        };
        const scanWhite = () => {
            whiteTimer = 0;
            if (!options || paused) return;
            // 読み込みの途中で決めると、後から届く CSS の色を隠してしまう。
            if (document.readyState !== 'complete' || loadingCopies) { scheduleWhite(); return; }
            const found = [], lost = [], moving = [], filled = [];
            let count = 0;
            for (const element of whiteCandidates) {
                whiteCandidates.delete(element);
                if (isDarkScheme() && element.isConnected) {
                    inspectIcon(element);
                    if (!element.hasAttribute(gradientAttribute)) filled.push(element);
                    if (element.hasAttribute(keepAttribute)) {
                        // 図の中の currentColor も、元の暗い色に合わせる。
                        const color = archParseColor(getComputedStyle(element).color);
                        if (color && tones.get('text' + color.slice(0, 3).join()) === true) element.setAttribute(keepAttribute, 'dark');
                    }
                    if (!element.hasAttribute(textAttribute) && element.childNodes.length) {
                        // 色が切り替わる途中なら、終わってから見る。
                        if (element.getAnimations().some((animation) => animation instanceof CSSTransition)) moving.push(element);
                        else lost.push(element);
                    }
                }
                if (element.isConnected && !element.hasAttribute(whiteAttribute) && isTooWhite(element)) found.push(element);
                if (++count >= 400) break;
            }
            for (const element of found) element.setAttribute(whiteAttribute, isField(element) ? 'field' : '');
            for (const element of filled) softenGradient(element);
            // 下地の補正が決まってから、文字の漏れを見る。
            for (const element of lost.filter(isLostText)) element.setAttribute(textAttribute, '');
            if (lost.length) {
                const photos = Array.from(document.images, (image) => ({ image, rect: image.getBoundingClientRect() }))
                    .filter(({ rect }) => rect.width >= 120 && rect.height >= 80);
                for (const element of lost.filter((element) => isTextOnPhoto(element, photos))) element.setAttribute(textAttribute, 'photo');
            }
            const hasRest = whiteCandidates.size > 0;
            for (const element of moving) whiteCandidates.add(element);
            if (whiteCandidates.size) whiteTimer = setTimeout(scanWhite, hasRest ? 16 : 300);
        };
        const scheduleWhite = () => {
            if (whiteCandidates.size && !whiteTimer) whiteTimer = setTimeout(scanWhite, 300);
        };
        /// 色の調整値に合わせた、白を弱めるルール。
        const whiteRules = () => {
            const white = soften([255, 255, 255, 1], 'bg');
            return [
                // ページ側の !important な指定にも勝てるよう、ID 2 つ分の詳細度を足す。
                `[${whiteAttribute}]:not(#arch-none#arch-none) { background-color: ${hex(white)} !important }`,
                ...(isDarkScheme() ? [
                    `[${textAttribute}]:not(#arch-none#arch-none) { color: ${hex(soften([0, 0, 0], 'text'))} !important }`,
                    `[${textAttribute}=photo]:not(#arch-none#arch-none) { color: #181a1b !important }`,
                    `[${keepAttribute}=dark]:not(#arch-none#arch-none) { color: #181a1b !important }`,
                    `[${iconAttribute}] { filter: invert(1) hue-rotate(180deg) brightness(0.9) !important }`,
                ] : []),
            ];
        };

        // ---- 読み込み中の幕 ----
        // ダークでは、CSS が揃うまでの白い画面がまぶしい。変換が済むまで暗い下地で覆う。
        // 一度見せた後は覆わない。後から足された CSS のたびに、表示済みの部品が消えて見えるため。
        let curtain = null, curtainSince = 0, isRevealed = false;
        /// 埋め込みの読み込み中か、終わった直後か。CSS を読めないと分かるのは、読み込みが終わってからになることがある。
        let completedAt = document.readyState === 'complete' ? performance.now() : Infinity;
        window.addEventListener('load', () => { completedAt = performance.now(); }, { once: true });
        const isFreshFrame = () => isEmbedded && performance.now() < completedAt + 200;
        const updateCurtain = () => {
            const isWaiting = !!options && !paused && !isRevealed && isDarkScheme()
                && ((!isEmbedded && document.readyState === 'loading') || (loadingCopies > 0 && coversBody));
            curtainSince = isWaiting ? curtainSince || performance.now() : 0;
            if (!isWaiting || performance.now() - curtainSince > 4000) {
                // 埋め込みの幕は写しを待つ間だけなので、一度も覆わないうちは済んだことにしない。
                isRevealed = !!options && !paused && (!!curtain || !isFreshFrame());
                if (curtain) curtain.remove();
                curtain = null;
                return;
            }
            if (!curtain) {
                curtain = ownStyle('curtain');
                setTimeout(updateCurtain, 4100);
            }
            const colors = `background-color: ${softenLiteral('#fff', 'bg')} !important`;
            // 透明な埋め込みを塗ると下のページを隠すため、塗らずに暗くする。透明な部分は透明のまま残る。
            const text = isEmbedded ? 'html { filter: brightness(0.1) !important }' : `html, body { ${colors} }` + (loadingCopies && coversBody ? ` body :not(iframe, img, picture, video, canvas, object, embed, svg, svg *) {
                ${colors}; color: ${softenLiteral('#000', 'text')} !important; border-color: ${softenLiteral('#ccc', 'border')} !important }` : '');
            if (curtain.textContent !== text) curtain.textContent = text;
            if (!curtain.isConnected) (document.head || document.documentElement).append(curtain);
        };

        // ---- 読み込み中のアニメーション ----
        // 判定や変換の前後で色が変わると、ページの transition 指定により、元の色からゆっくり変わって見える。
        // 描画の直前に終わらせる。描画のためのスタイル計算と 1 回で済み、変換する側で全体を計算し直さなくてよい。
        let skipFrame = 0;
        const skipTransitions = () => { if (!skipFrame) skipFrame = requestAnimationFrame(finishTransitions); };
        const finishTransitions = () => {
            cancelAnimationFrame(skipFrame);
            skipFrame = 0;
            for (const animation of document.getAnimations()) {
                if (animation instanceof CSSTransition && /color|background|fill|stroke|shadow/.test(animation.transitionProperty)) animation.finish();
            }
        };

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
