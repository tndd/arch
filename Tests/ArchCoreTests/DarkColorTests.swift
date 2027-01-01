import AppKit
import Testing
import WebKit
@testable import ArchCore

/// 実際の WebKit で、ダーク配色が用途ごとに色を変え、元から暗い部分を明るくしないことを確かめる。
@MainActor
@Suite("DarkColor", .serialized)
struct DarkColorTests: PageColorTesting {
    static let defaultConfig = DarkModeSiteConfig(activation: .on)

    private let paper = "rgb(24, 26, 27)"
    private let ink = "rgb(232, 230, 227)"
    /// 元から明るい文字。暗い文字から変えた色と見分けるため、青だけ 1 段階ずれる。
    private let brightInk = "rgb(232, 230, 228)"

    private func lightness(_ webView: WKWebView, _ selector: String, _ property: String) async throws -> Double {
        let script = """
        (() => { const c = getComputedStyle(document.querySelector('\(selector)')).getPropertyValue('\(property)').match(/[\\d.]+/g).map(Number);
        return (Math.max(c[0], c[1], c[2]) + Math.min(c[0], c[1], c[2])) / 510 })()
        """
        return try #require(try await webView.evaluateJavaScript(script) as? Double)
    }

    @Test func lightPageBecomesDarkWithoutInversion() async throws {
        let webView = try await load("<style>body { background: #fff; color: #000 }</style><body><p>a</p><img></body>")
        try await expect(webView, "body", "background-color", paper)
        try await expect(webView, "body", "color", ink)
        try await expect(webView, "html", "filter", "none")
        try await expect(webView, "img", "filter", "none")
    }

    @Test func darkHeaderOnLightPageStaysDark() async throws {
        let webView = try await load("""
        <style>body { background: #fff; color: #0f1111 } header { background: #131921; color: #fff } .button { background: #ffd814; color: #0f1111 }</style>
        <body><header>a</header><p>b</p><button class="button">c</button></body>
        """)
        try await expect(webView, "body", "background-color", paper)
        #expect(try await lightness(webView, "header", "background-color") < 0.12)
        try await expect(webView, "header", "color", brightInk)
        #expect(try await lightness(webView, ".button", "background-color") <= 0.4)
        #expect(try await lightness(webView, ".button", "color") > 0.8)
    }

    @Test func pageWithoutStylesIsDark() async throws {
        let webView = try await load("<body><p>text <a href='https://example.com/new'>link</a></p><svg><path d='M0 0'/></svg><svg fill='none' id='n'></svg></body>")
        try await expect(webView, "html", "background-color", paper)
        try await expect(webView, "p", "color", ink)
        #expect(try await lightness(webView, "a", "color") > 0.5)
        try await expect(webView, "path", "fill", ink)
        try await expect(webView, "#n", "fill", "none")
    }

    @Test func sameVariableIsConvertedPerRole() async throws {
        let webView = try await load("""
        <style>
        :root { --white: #fff; --black: #000; --alias: var(--white); --parts: 255 255 255; --hsl: 0 0% 100% }
        .a { background: var(--white); color: var(--black) } .b { background: var(--black); color: var(--white) }
        .c { background: var(--alias); color: rgb(var(--parts)) } .d { background: rgb(var(--parts) / 1) } .e { background: hsl(var(--hsl)) }
        .f { --white: #000 } .f p { background: var(--white) } .g { background: var(--missing, #fff) }
        </style>
        <body><p class="a">a</p><p class="b">b</p><p class="c">c</p><p class="d">d</p><p class="e">e</p><div class="f"><p id="f">f</p></div><p class="g">g</p></body>
        """)
        try await expect(webView, ".a", "background-color", paper)
        try await expect(webView, ".a", "color", ink)
        try await expect(webView, ".b", "background-color", "rgb(0, 0, 0)")
        try await expect(webView, ".b", "color", brightInk)
        try await expect(webView, ".c", "background-color", paper)
        try await expect(webView, ".c", "color", brightInk)
        try await expect(webView, ".d", "background-color", paper)
        try await expect(webView, ".e", "background-color", paper)
        try await expect(webView, "#f", "background-color", "rgb(0, 0, 0)")
        try await expect(webView, ".g", "background-color", paper)
        // ページが読む元の変数は変えない。
        try await expect(webView, "html", "--white", "#fff")
    }

    @Test func variablesSetLaterAreConverted() async throws {
        let webView = try await load("<style>.a { background: var(--x) } .b { background: var(--y) }</style><body><p class='a'>a</p><p class='b'>b</p></body>")
        _ = try await webView.evaluateJavaScript("""
        document.documentElement.style.setProperty('--x', '#ffffff');
        document.head.insertAdjacentHTML('beforeend', '<style>:root { --y: #ffffff }</style>'); 0
        """)
        try await expect(webView, ".a", "background-color", paper)
        try await expect(webView, ".b", "background-color", paper)
    }

    @Test func largeThemeWorksAndIsRestoredExactly() async throws {
        let variables = (0..<60).map { "--c\($0): #ffffff" }.joined(separator: "; ")
        let html = """
        <style id="s">:root { \(variables); color-scheme: light; background: #fff }
        .a { background: var(--c59); color: #000; mix-blend-mode: multiply } .b { color: var(--c1, #fff) }</style>
        <body style="--z: #fff"><p class="a">a</p><p class="b">b</p></body>
        """
        let webView = try await load(html, config: .init(activation: .off))
        let snapshot = "[...document.querySelector('#s').sheet.cssRules].map((rule) => rule.cssText).join()"
        let before = try await webView.evaluateJavaScript(snapshot) as? String
        try await apply(.init(activation: .on), to: webView)
        try await expect(webView, ".a", "background-color", paper)
        try await expect(webView, ".a", "mix-blend-mode", "normal")
        try await expect(webView, ".b", "color", brightInk)
        try await apply(.init(activation: .on, brightness: 50), to: webView)
        try await expect(webView, ".a", "background-color", "rgb(12, 13, 13)")
        try await apply(.init(activation: .off), to: webView)
        #expect(try await webView.evaluateJavaScript(snapshot) as? String == before)
        try await wait(webView, until: "!document.querySelector('[data-arch-color]')")
    }

    @Test(arguments: [
        "<style>body { background: #111; color: #eee }</style>",
        "<style>:root { color-scheme: dark }</style>",
        "<meta name=\"color-scheme\" content=\"light dark\">",
    ])
    func nativeDarkPageIsLeftAlone(head: String) async throws {
        let webView = try await load("<head>\(head)</head><body><p style=\"color: #ddd\">a</p></body>", config: .init(activation: .on), appearance: .darkAqua)
        try await expect(webView, "p", "color", "rgb(221, 221, 221)")
        try await wait(webView, until: "!document.querySelector('[data-arch-color=base]')")
    }

    @Test func themeToggleIsJudgedByOriginalColors() async throws {
        let webView = try await load("""
        <style>body { background: #fff; color: #000; transition: all .2s } body.dark { background: #1f2020; color: #eee }</style><body>a</body>
        """)
        try await expect(webView, "body", "background-color", paper)
        // 関係のないクラスが変わっても、変換したまま保つ。
        _ = try await webView.evaluateJavaScript("document.body.classList.add('modal-open'); 0")
        try await Task.sleep(for: .milliseconds(900))
        try await expect(webView, "body", "color", ink)
        _ = try await webView.evaluateJavaScript("document.body.classList.add('dark'); 0")
        try await expect(webView, "body", "background-color", "rgb(31, 32, 32)")
        _ = try await webView.evaluateJavaScript("document.body.classList.remove('dark'); 0")
        try await expect(webView, "body", "background-color", paper)
    }

    @Test func missedSurfacesAndTextAreCorrected() async throws {
        let webView = try await load("""
        <body><div id="box" style="width: 200px; height: 60px"><p id="text">a</p></div><input id="field"></body>
        """)
        // CSS からは見つけられない色（アニメーションで付いた色）を再現する。
        _ = try await webView.evaluateJavaScript("""
        const box = document.querySelector('#box'); box.remove();
        box.animate([{ backgroundColor: '#fff', color: '#000' }, { backgroundColor: '#fff', color: '#000' }], { duration: 1, fill: 'forwards' });
        document.body.append(box); 0
        """)
        try await expect(webView, "#box", "background-color", paper)
        try await expect(webView, "#text", "color", ink)
        #expect(try await lightness(webView, "#field", "background-color") < 0.4)
    }

    @Test func blackTransparentIconsAreBrightened() async throws {
        func image(_ body: String) -> String {
            "data:image/svg+xml," + "<svg xmlns='http://www.w3.org/2000/svg' width='40' height='40'>\(body)</svg>"
                .addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        }
        let black = image("<circle cx='20' cy='20' r='15'/>"), red = image("<circle cx='20' cy='20' r='15' fill='red'/>")
        let photo = image("<rect width='40' height='40'/>")
        let webView = try await load("""
        <style>.i { width: 40px; height: 40px; background-image: url("\(black)") }</style>
        <body><img id="black" src="\(black)"><img id="red" src="\(red)"><img id="photo" src="\(photo)"><div class="i"></div></body>
        """)
        try await wait(webView, until: "['#black', '.i'].every((s) => getComputedStyle(document.querySelector(s)).filter.includes('invert'))")
        try await expect(webView, "#red", "filter", "none")
        try await expect(webView, "#photo", "filter", "none")
    }

    @Test func customCSSIsUsedAsWritten() async throws {
        let webView = try await load("<style>p { color: #000 }</style><body><p>a</p></body>",
                                     config: .init(activation: .on, customCSS: "p { color: rgb(1, 2, 3) !important }"))
        try await expect(webView, "body", "background-color", "rgba(0, 0, 0, 0)")
        try await expect(webView, "html", "background-color", paper)
        // 暗すぎる文字の補正は、利用者が指定した色にも働く場合があるため、ここでは CSS 自体が保たれることを見る。
        try await wait(webView, until: "document.getElementById('\(DarkModeEngine.styleElementID)').sheet.cssRules[0].style.color === 'rgb(1, 2, 3)'")
    }

    @Test func maskedIconsAndTextOnPhotosStayReadable() async throws {
        let mask = "url(data:image/svg+xml,%3Csvg%20xmlns=%22http://www.w3.org/2000/svg%22/%3E)"
        let webView = try await load("""
        <style>.icon { width: 20px; height: 20px; background-color: #222 } .m { mask-image: \(mask) } .same { mask-image: \(mask); background-color: #222 }
        .card { position: relative } .card h2 { position: absolute; top: 20px; color: #0f1111 }</style>
        <body><div class="icon m"></div><div class="same">.</div><div class="card"><img width="300" height="200"><h2>写真の上</h2></div><h2 id="plain">外</h2></body>
        """)
        try await wait(webView, until: "document.querySelector('.icon').hasAttribute('data-arch-color-icon')")
        #expect(try await lightness(webView, ".same", "background-color") > 0.6)
        try await expect(webView, ".card h2", "color", paper)
        #expect(try await lightness(webView, "#plain", "color") > 0.8)
    }

    @Test func rulesAreRebuiltWhenThePageRecreatesItsHead() async throws {
        let webView = try await load("<head><style>p { color: var(--c) }</style></head><body><p style=\"--c: #000\">a</p></body>")
        try await expect(webView, "p", "color", ink)
        _ = try await webView.evaluateJavaScript("""
        const own = document.querySelector('[data-arch-color=inline]'); own.remove(); document.head.append(own);
        document.body.append(document.createElement('hr')); 0
        """)
        try await expect(webView, "p", "color", ink)
    }

    @Test func blackDrawingsAreBrightenedButBlackAndWhiteOnesAreKept() async throws {
        let webView = try await load("""
        <body><svg><path id="icon" fill="#000000" d="M0 0h9v9z"/></svg>
        <svg><rect fill="#ffffff" width="9" height="9"/><path id="code" fill="#000000" d="M0 0h9v9z"/></svg></body>
        """)
        try await expect(webView, "#icon", "fill", ink)
        try await expect(webView, "#code", "fill", "rgb(0, 0, 0)")
        let code = try await load("""
        <body><svg><rect fill="white" width="9" height="9"/><rect id="plain" width="1" height="1"/><path id="current" fill="currentColor" d="M0 0h9v9z"/></svg></body>
        """)
        try await expect(code, "#plain", "fill", "rgb(0, 0, 0)")
        try await expect(code, "#current", "fill", paper)
    }

    /// 元から暗いページを一度変換してから戻すと、読み込みのたびに配色がちらつく。
    /// ページ内の script は最初の描画より前に動くため、その時点の色で確かめる。
    @Test func nativeDarkPageIsNotConvertedWhileLoading() async throws {
        let webView = try await load("""
        <head><meta name='color-scheme' content='light dark'><style>body { background: #fff } @media (prefers-color-scheme: dark) { body { background: #202124; color: #eee } }</style></head>
        <body><p>a</p><script>window.seen = getComputedStyle(document.body).backgroundColor</script></body>
        """, config: Self.defaultConfig, appearance: .darkAqua)
        #expect(try await webView.evaluateJavaScript("window.seen") as? String == "rgb(32, 33, 36)")
    }

    @Test func colorsInMarkupAreConvertedBeforePaint() async throws {
        let webView = try await load("""
        <body><p>a</p><table bgcolor='#ffeecc' id='t'><tr><td>a</td></tr></table>
        <script>window.seen = getComputedStyle(document.getElementById('t')).backgroundColor</script></body>
        """)
        let seen = try #require(try await webView.evaluateJavaScript("window.seen") as? String)
        #expect(seen != "rgb(255, 238, 204)")
    }

    @Test func addedElementIsConvertedBeforePaint() async throws {
        let webView = try await load("<body><p>a</p></body>")
        try await expect(webView, "html", "background-color", paper)
        let color = try await webView.callAsyncJavaScript("""
        const box = document.createElement('div'); box.innerHTML = '<b style="background: #fff">b</b>'; document.body.append(box);
        await new Promise((resolve) => setTimeout(resolve, 0)); return getComputedStyle(box.firstChild).backgroundColor;
        """, contentWorld: .page) as? String
        #expect(color == paper)
    }

    /// 一括指定の変数と個別指定が混ざると、CSSOM では元の値を読めない。
    @Test func unreadableLightGradientIsConverted() async throws {
        let webView = try await load("""
        <style>:root { --light: linear-gradient(90deg, #d3e3fd 50%, transparent 50%) } mark { background: var(--light); background-size: 200% 100%; color: #001d35 }</style>
        <body><p><mark>a</mark></p></body>
        """)
        try await wait(webView, until: "!getComputedStyle(document.querySelector('mark')).backgroundImage.includes('211, 227, 253')")
        #expect(try await lightness(webView, "mark", "color") > 0.7)
    }

    @Test func webViewShowsBackdropOnlyUntilItIsCleared() {
        let webView = ArchWebView(frame: NSRect(x: 0, y: 0, width: 100, height: 100), configuration: WKWebViewConfiguration())
        webView.loadingBackdrop = DarkModeEngine.darkBackdrop
        webView.updateLayer()
        #expect(webView.layer?.backgroundColor == DarkModeEngine.darkBackdrop.cgColor)
        #expect(webView.value(forKey: "drawsBackground") as? Bool == false)
        webView.loadingBackdrop = nil
        #expect(webView.value(forKey: "drawsBackground") as? Bool == true)
    }

    private func expectInFrame(_ webView: WKWebView, _ id: String, _ selector: String, _ property: String, _ value: String) async throws {
        try await wait(webView, until: """
        (() => { const page = document.getElementById('\(id)').contentDocument, node = page.querySelector('\(selector)');
        return !!node && page.defaultView.getComputedStyle(node).getPropertyValue('\(property)') === '\(value)' })()
        """)
    }

    @Test func embeddedPagesAreConvertedWithoutCoveringThePage() async throws {
        let webView = try await load("""
        <body><iframe id="white" srcdoc="<body style='background: #fff'><p>a</p>"></iframe>
        <iframe id="clear" srcdoc="<p>a</p>"></iframe>
        <iframe id="dark" srcdoc="<body style='background: #000; color: #fff'><p>a</p>"></iframe></body>
        """)
        try await expectInFrame(webView, "white", "body", "background-color", paper)
        try await expectInFrame(webView, "white", "p", "color", ink)
        // 透明な埋め込みは下のページが見えたまま、文字だけを読める色にする。
        try await expectInFrame(webView, "clear", "p", "color", ink)
        try await expectInFrame(webView, "clear", "html", "background-color", "rgba(0, 0, 0, 0)")
        try await expectInFrame(webView, "dark", "body", "background-color", "rgb(0, 0, 0)")
        try await expectInFrame(webView, "dark", "p", "color", "rgb(255, 255, 255)")
        try await expect(webView, "iframe", "filter", "none")

        try await apply(.init(activation: .off), to: webView)
        try await expectInFrame(webView, "white", "body", "background-color", "rgb(255, 255, 255)")
        try await expectInFrame(webView, "clear", "p", "color", "rgb(0, 0, 0)")
        // 「フィルター」は埋め込みごと本体で反転するため、中では何もしない。
        try await apply(.init(activation: .on, strategy: .filter), to: webView)
        try await expectInFrame(webView, "white", "html", "filter", "none")
    }

    @Test func hiddenEmbeddedPageIsConvertedWhenItAppears() async throws {
        let webView = try await load("<body><iframe id='a' width='1' height='1' srcdoc=\"<body style='background: #fff'>a\"></iframe></body>")
        try await Task.sleep(for: .milliseconds(200))
        try await expectInFrame(webView, "a", "body", "background-color", "rgb(255, 255, 255)")
        _ = try await webView.evaluateJavaScript("const f = document.getElementById('a'); f.width = 300; f.height = 200; 0")
        try await expectInFrame(webView, "a", "body", "background-color", paper)
    }

    @Test func logicalBorderWithVariablesIsConverted() async throws {
        let webView = try await load("""
        <style>:root { --w: 1px; --line: #e4ebe6 } p { border-inline: var(--w) solid var(--line) } div { border-block: var(--w) solid var(--line) }</style>
        <body><p>a</p><div>b</div></body>
        """)
        try await expect(webView, "p", "border-left-width", "1px")
        #expect(try await lightness(webView, "p", "border-left-color") < 0.4)
        #expect(try await lightness(webView, "div", "border-top-color") < 0.4)
    }

    /// 経過時間はマシンに依存するので、WebKit が変換器に渡した宣言の数を数える。
    @Test func largeStylesheetIsScannedOnceAndOnlyActiveThemesAreConverted() async throws {
        let count = 10_000
        let rules = (0..<count).map { ".item\($0) { width: 1px }" }.joined()
        let fill = (0..<50).map { "--x\($0): #fff;" }.joined()
        let themes = (0..<50).map { "[data-theme=t\($0)] { --paper: white; \(fill) }" }.joined()
        let webView = try await load("""
        <html data-theme=t0><head><style id="bulk">\(rules)</style>
        <style id="themes">\(themes)</style><style>p { background: var(--paper) }</style>
        </head><body><p>a</p></body></html>
        """, config: Self.defaultConfig, beforeConversion: """
        window.reads = { bulk: 0, themes: 0 };
        const proto = CSSStyleDeclaration.prototype;
        const original = Object.getOwnPropertyDescriptor(proto, 'cssText');
        Object.defineProperty(proto, 'cssText', { ...original, get() {
            const id = this.parentRule?.parentStyleSheet?.ownerNode?.id;
            if (id === 'bulk' || id === 'themes') window.reads[id]++;
            return original.get.call(this);
        } });
        """)
        try await expect(webView, "p", "background-color", paper)
        _ = try await webView.evaluateJavaScript("document.documentElement.dataset.theme = 't1'; 0")
        try await wait(webView, until: "document.getElementById('themes').sheet.cssRules[1].cssText.includes('--arch-bg--paper')")
        let reads = try await webView.evaluateJavaScript("window.reads", in: nil, contentWorld: .defaultClient) as? [String: Int]
        #expect(reads?["bulk"] == count)
        #expect(reads?["themes"] == 2)
    }

    @Test func unicodeCustomPropertyIsConverted() async throws {
        let webView = try await load("<style>:root { --背景: #fff } p { background: var(--背景) }</style><body><p>a</p>")
        try await expect(webView, "p", "background-color", paper)
    }

    @Test(arguments: ["+", "~"])
    func siblingThemeIsReadyBeforeInsertion(combinator: String) async throws {
        let fill = (0..<50).map { "--x\($0): #fff;" }.joined()
        let webView = try await load("""
        <style>body { background: white } .flag \(combinator) p { background: white; \(fill) }</style><body><p>a</p>
        """)
        try await expect(webView, "body", "background-color", paper)
        _ = try await webView.evaluateJavaScript("document.querySelector('p').insertAdjacentHTML('beforebegin','<i class=flag></i>');0")
        try await expect(webView, "p", "background-color", paper)
    }

    /// 使っていないテーマは変換を後回しにし、使われ始めたら描画の前に変換する。
    @Test(arguments: [
        "document.documentElement.dataset.theme = 'b'",
        "document.body.insertAdjacentHTML('beforeend', '<section data-theme=b><p>b</p></section>')",
        "document.querySelector('div').dataset.theme = 'b'",
        // テーマの切り替えと同時に、別の使われていないテーマが増えても見逃さない。
        "document.documentElement.dataset.theme = 'b'; document.head.insertAdjacentHTML('beforeend', '<style>[data-theme=c] {' + Array.from({ length: 50 }, (_, i) => '--y' + i + ': #fff;').join('') + '}</style>')",
    ])
    func idleThemeIsConvertedWhenItIsUsed(change: String) async throws {
        let fill = (0..<50).map { "--x\($0): #ffffff;" }.joined()
        let webView = try await load("""
        <html data-theme="a"><head><style>[data-theme=a] { --paper: #fff; \(fill) } [data-theme=b] { --paper: #ffeecc; \(fill) }
        p, div { background: var(--paper) }</style></head><body><div><p>a</p></div></body></html>
        """)
        try await expect(webView, "p", "background-color", paper)
        let copies = "Array.from(document.styleSheets).flatMap((sheet) => Array.from(sheet.cssRules)).filter((rule) => rule.cssText.includes('--arch-bg--paper:')).length"
        #expect(try await webView.evaluateJavaScript(copies) as? Int == 1)
        let color = try await webView.callAsyncJavaScript("""
        \(change); await new Promise((resolve) => setTimeout(resolve, 0));
        const all = document.querySelectorAll('p'); return getComputedStyle(all[all.length - 1]).backgroundColor;
        """, contentWorld: .page) as? String
        let parts = try #require(color).split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        #expect(color != paper && parts.max()! < 100)
        #expect(try await webView.evaluateJavaScript(copies) as? Int == 2)

        try await apply(.init(activation: .off), to: webView)
        #expect(try await webView.evaluateJavaScript("document.styleSheets[0].cssRules[1].cssText.includes('--arch')") as? Bool == false)
        #expect(try await webView.evaluateJavaScript("(() => { const all = document.querySelectorAll('p'); return getComputedStyle(all[all.length - 1]).backgroundColor })()") as? String == "rgb(255, 238, 204)")
    }

    /// 判定や変換で色が変わっても、ページの transition 指定で元の色からゆっくり変わって見えないようにする。
    @Test func transitionsDoNotShowOriginalColorsWhileLoading() async throws {
        let webView = try await load("""
        <head><style>html, body, p { transition: background-color 2s, color 2s }</style><script>
        window.seen = [];
        document.addEventListener('DOMContentLoaded', () => {
            let count = 0;
            // 描画の直前の処理がすべて済んだ後、つまり画面に出る色を記録する。
            const channel = new MessageChannel();
            const record = () => requestAnimationFrame(() => channel.port2.postMessage(0));
            channel.port1.onmessage = () => {
                seen.push(getComputedStyle(document.documentElement).backgroundColor + ' ' + getComputedStyle(document.querySelector('p')).color);
                if (++count < 30) record();
            };
            record();
        });
        </script></head><body><p>a</p></body>
        """, inWindow: true)
        defer { webView.window?.close() }
        try await wait(webView, until: "window.seen.length >= 30")
        let seen = try #require(try await webView.evaluateJavaScript("Array.from(new Set(window.seen))") as? [String])
        #expect(seen == ["\(paper) \(ink)"])
    }

    @Test func canvasFollowsThePageBackground() async throws {
        let webView = try await load("<body><p>a</p></body>")
        try await expect(webView, "html", "background-color", paper)
        // 本文が自分の背景を持ったら、余白までその色が広がるよう下地を外す。
        _ = try await webView.evaluateJavaScript("document.head.insertAdjacentHTML('beforeend', '<style id=\"s\">body { background: #036 }</style>'); 0")
        try await expect(webView, "html", "background-color", "rgba(0, 0, 0, 0)")
        _ = try await webView.evaluateJavaScript("document.getElementById('s').textContent = ''; 0")
        try await expect(webView, "html", "background-color", paper)
    }
}
