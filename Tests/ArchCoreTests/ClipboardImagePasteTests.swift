import AppKit
import Foundation
import Testing
import WebKit
import ArchCore

@Suite("ClipboardImagePaste", .serialized)
struct ClipboardImagePasteTests {
    private func makeTestImageData() -> (png: Data, tiff: Data) {
        let img = NSImage(size: NSSize(width: 24, height: 24))
        img.lockFocus()
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: 24, height: 24).fill()
        img.unlockFocus()
        let tiff = img.tiffRepresentation!
        let png = NSBitmapImageRep(data: tiff)!.representation(using: .png, properties: [:])!
        return (png, tiff)
    }

    @MainActor
    @Test("ClipboardImagePasteStager stages raw TIFF/PNG images as file URLs and ignores text or existing file URLs")
    func stagerSelectivelyStagesRawImagesAndRestores() {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-paste-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let (png, tiff) = makeTestImageData()

        // Plain text must never be staged
        pb.clearContents()
        pb.setString("hello world", forType: .string)
        #expect(!ClipboardImagePasteStager.shouldStageImageFile(on: pb))
        #expect(ClipboardImagePasteStager.stageImageFileIfNeeded(on: pb, stagingRoot: tempRoot) == nil)

        // Text + image combined must not overwrite text clipboard
        pb.clearContents()
        pb.setString("caption", forType: .string)
        pb.setData(png, forType: .png)
        #expect(!ClipboardImagePasteStager.shouldStageImageFile(on: pb))

        // Browser "Copy Image" (PNG + image-only HTML wrapper) MUST be staged (#65)
        pb.clearContents()
        pb.setData(png, forType: .png)
        pb.setString("<meta charset='utf-8'><img src=\"https://example.com/pic.png\" alt=\"pic\">", forType: .html)
        #expect(ClipboardImagePasteStager.shouldStageImageFile(on: pb))

        // Rich HTML containing text + image must NOT overwrite copied text
        pb.clearContents()
        pb.setData(png, forType: .png)
        pb.setString("<p>Hello world</p><img src=\"https://example.com/pic.png\">", forType: .html)
        #expect(!ClipboardImagePasteStager.shouldStageImageFile(on: pb))

        // Raw TIFF-only image (typical macOS screenshot / copy-image) is staged to image.png
        pb.clearContents()
        pb.setData(tiff, forType: .tiff)
        #expect(ClipboardImagePasteStager.shouldStageImageFile(on: pb))

        guard let token = ClipboardImagePasteStager.stageImageFileIfNeeded(on: pb, stagingRoot: tempRoot) else {
            Issue.record("Expected TIFF clipboard to be staged as PNG file URL")
            return
        }
        #expect(token.fileURL.lastPathComponent == "image.png")
        #expect(FileManager.default.fileExists(atPath: token.fileURL.path))
        let urls = pb.readObjects(forClasses: [NSURL.self]) as? [URL]
        #expect(urls?.first == token.fileURL)

        // Restore brings back the original TIFF payload when unchanged
        let restored = ClipboardImagePasteStager.restoreIfUnchanged(token, on: pb)
        #expect(restored == true)
        #expect(pb.data(forType: .tiff) == tiff)

        // If clipboard changed externally before restore, restore must NOT clobber the new value
        pb.clearContents()
        pb.setData(png, forType: .png)
        guard let token2 = ClipboardImagePasteStager.stageImageFileIfNeeded(on: pb, stagingRoot: tempRoot) else {
            Issue.record("Expected PNG clipboard to be staged")
            return
        }
        pb.clearContents()
        pb.setString("newer user copy", forType: .string)
        #expect(ClipboardImagePasteStager.restoreIfUnchanged(token2, on: pb) == false)
        #expect(pb.string(forType: .string) == "newer user copy")
    }

    @MainActor
    @Test("ArchWebView paste makes webkitGetAsEntry().file() succeed for raw screenshot images (#6)")
    func archWebViewPasteResolvesFileEntryWithoutNotFoundError() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-paste-wv-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        let tab = BrowserTab(title: "Paste Test", urlString: "")
        store.spaces[store.activeSpaceIndex].tabs.append(tab)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        guard let archWebView = managed.webView as? ArchWebView else {
            Issue.record("Expected ManagedWebTab.webView to be ArchWebView")
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 480, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = archWebView
        window.makeFirstResponder(archWebView)
        defer { window.contentView = nil }

        var didFinish = false
        managed.onDidFinishLoad = { _, _ in didFinish = true }
        let html = """
        <!doctype html><html><body>
        <textarea id="ta" autofocus></textarea>
        <script>
        window.__pasteResult = "waiting";
        document.getElementById("ta").addEventListener("paste", async (e) => {
            const items = Array.from(e.clipboardData?.items || []);
            const syncFile = e.clipboardData?.files?.[0];
            const entry = items[0]?.webkitGetAsEntry ? items[0].webkitGetAsEntry() : null;
            let entryOutcome = "no-entry";
            if (entry && entry.file) {
                entryOutcome = await new Promise((resolve) => {
                    entry.file(
                        (f) => resolve("OK:" + f.name + ":" + f.size),
                        (err) => resolve("ERR:" + err.name)
                    );
                });
            }
            window.__pasteResult = JSON.stringify({
                syncName: syncFile ? syncFile.name : null,
                syncSize: syncFile ? syncFile.size : 0,
                entryOutcome
            });
        });
        </script>
        </body></html>
        """
        archWebView.loadHTMLString(html, baseURL: URL(string: "https://github.com/tndd/arch/issues/6"))
        let loadDeadline = Date().addingTimeInterval(10.0)
        while !didFinish && Date() < loadDeadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(didFinish)

        let result = await GeneralPasteboardTestLock.withLock {
            let pb = NSPasteboard.general
            let saved = GeneralPasteboardTestLock.snapshotItems(from: pb)
            defer { GeneralPasteboardTestLock.restoreItems(saved, to: pb) }

            let (png, tiff) = makeTestImageData()
            pb.clearContents()
            pb.setData(png, forType: .png)
            pb.setData(tiff, forType: .tiff)

            _ = try? await managed.evaluateJSInPageWorld("document.getElementById('ta').focus(); document.activeElement?.id;")
            archWebView.paste(nil)

            var out = "waiting"
            let pasteDeadline = Date().addingTimeInterval(8.0)
            while out == "waiting" && Date() < pasteDeadline {
                out = (try? await managed.evaluateJSInPageWorld("window.__pasteResult")) ?? "waiting"
                if out != "waiting" { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return out
        }

        #expect(result.contains(#""syncName":"image.png""#))
        #expect(result.contains(#""entryOutcome":"OK:image.png:"#))
        #expect(!result.contains("NotFoundError"))
    }

    @MainActor
    @Test("ManagedWebTab disables smart dashes/quotes so GitHub execCommand upload placeholder and img tag stay intact (#6, #65)")
    func githubReactCommentBoxUploadPlaceholderIsNotCorruptedBySmartSubstitutions() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch-github-upload-\(UUID().uuidString)", isDirectory: true)
        let stateURL = tempDir.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = BrowserStore(stateFileURL: stateURL, enableWebKitCompilation: false)
        // Must work even when experimental SPIs are disabled.
        store.experimentalSettings.masterSPIEnabled = false
        let tab = BrowserTab(title: "GitHub Upload Test", urlString: "")
        store.spaces[store.activeSpaceIndex].tabs.append(tab)
        let managed = store.ensureManagedTab(for: tab, in: store.activeSpace)
        guard let archWebView = managed.webView as? ArchWebView else {
            Issue.record("Expected ManagedWebTab.webView to be ArchWebView")
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 480, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = archWebView
        window.makeFirstResponder(archWebView)
        defer { window.contentView = nil }

        var didFinish = false
        managed.onDidFinishLoad = { _, _ in didFinish = true }
        let html = """
        <!doctype html><html><body>
        <textarea id="ta" autofocus></textarea>
        <script>
        window.__uploadOutcome = "waiting";
        document.getElementById("ta").addEventListener("paste", async (e) => {
            const ta = document.getElementById("ta");
            const file = e.clipboardData?.files?.[0];
            if (!file) { window.__uploadOutcome = "ERR:no-file"; return; }
            e.preventDefault();

            const placeholder = '<!-- Uploading "' + file.name + '"... -->';
            ta.focus();
            document.execCommand("insertText", false, placeholder);
            const afterInsert = ta.value;

            // Simulate GitHub reading PNG dimensions via FileReader after storage upload completes.
            const byteLen = await new Promise((resolve, reject) => {
                const reader = new FileReader();
                reader.onload = () => resolve(reader.result.byteLength);
                reader.onerror = () => reject(reader.error);
                reader.readAsArrayBuffer(file);
            });

            const idx = ta.value.indexOf(placeholder);
            const finalTag = '<img width="24" height="24" alt="Image" src="https://github.com/user-attachments/assets/test-asset-id" />';
            if (idx !== -1) {
                ta.focus();
                ta.setSelectionRange(idx, idx + placeholder.length);
                document.execCommand("insertText", false, finalTag);
            }
            window.__uploadOutcome = JSON.stringify({
                byteLen,
                afterInsertExact: afterInsert === placeholder,
                afterInsert,
                placeholderIndex: idx,
                finalExact: ta.value === finalTag,
                finalValue: ta.value
            });
        });
        </script>
        </body></html>
        """
        archWebView.loadHTMLString(html, baseURL: URL(string: "https://github.com/tndd/arch/issues/65"))
        let loadDeadline = Date().addingTimeInterval(10.0)
        while !didFinish && Date() < loadDeadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(didFinish)

        let result = await GeneralPasteboardTestLock.withLock {
            let pb = NSPasteboard.general
            let saved = GeneralPasteboardTestLock.snapshotItems(from: pb)
            defer { GeneralPasteboardTestLock.restoreItems(saved, to: pb) }

            let (png, tiff) = makeTestImageData()
            pb.clearContents()
            pb.setData(png, forType: .png)
            pb.setData(tiff, forType: .tiff)

            _ = try? await managed.evaluateJSInPageWorld("document.getElementById('ta').focus(); document.activeElement?.id;")
            archWebView.paste(nil)

            var out = "waiting"
            let deadline = Date().addingTimeInterval(8.0)
            while out == "waiting" && Date() < deadline {
                out = (try? await managed.evaluateJSInPageWorld("window.__uploadOutcome")) ?? "waiting"
                if out != "waiting" { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return out
        }

        #expect(result.contains(#""afterInsertExact":true"#))
        #expect(result.contains(#""placeholderIndex":0"#))
        #expect(result.contains(#""finalExact":true"#))
        #expect(!result.contains("\u{2014}"))
        #expect(!result.contains("\u{201D}"))
    }
}
