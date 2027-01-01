extension PageColorScript {
    static let canvas = #"""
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
    """#
}
