extension PageColorScript {
    static let declarations = #"""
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
    """#
}
