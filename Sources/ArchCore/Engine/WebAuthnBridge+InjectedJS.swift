import Foundation

extension WebAuthnBridge {
    // MARK: - Injected WebAuthn + Password Autofill / Save Bridge JS (Isolated Content World)

    /// Legacy combined entry point (retained for compatibility with existing checks).
    public static func userScriptSource(passkeyEnabled: Bool, promptSavePasswords: Bool) -> String {
        let token = "compat"
        let pageJS = passkeyEnabled ? pageWorldPasskeyShimSource(channelToken: token) : ""
        let clientJS = clientWorldVaultScriptSource(
            passkeyEnabled: passkeyEnabled,
            promptSavePasswords: promptSavePasswords,
            channelToken: token
        )
        return pageJS + "\n" + clientJS
    }

    /// Minimal `.page`-world WebAuthn shim:
    /// - Leaves ZERO `window.__arch*` globals on `window`
    /// - NEVER accesses `window.webkit`
    /// - Masks `navigator.credentials.create/get` `toString()` as `[native code]`
    /// - Communicates with `WKContentWorld.defaultClient` via a private per-tab `CustomEvent` pair
    public static func pageWorldPasskeyShimSource(channelToken: String) -> String {
        let reqEvent = "__wa_req_\(channelToken)"
        let resEvent = "__wa_res_\(channelToken)"

        return """
        (function() {
            if (!window.isSecureContext || !navigator.credentials) return;

            const reqEventName = "\(reqEvent)";
            const resEventName = "\(resEvent)";
            const pending = new Map();
            let reqSeq = 1;

            function toB64Url(buf) {
                if (!buf) return '';
                const bytes = buf instanceof Uint8Array ? buf : new Uint8Array(buf.buffer ? buf.buffer.slice(buf.byteOffset, buf.byteOffset + buf.byteLength) : buf);
                let bin = '';
                for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
                return btoa(bin).replace(/\\+/g, '-').replace(/\\//g, '_').replace(/=+$/, '');
            }

            function fromB64Url(str) {
                if (!str) return new ArrayBuffer(0);
                let b64 = String(str).replace(/-/g, '+').replace(/_/g, '/');
                while (b64.length % 4) b64 += '=';
                const bin = atob(b64);
                const out = new Uint8Array(bin.length);
                for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
                return out.buffer;
            }

            const origGet = navigator.credentials.get.bind(navigator.credentials);
            const origCreate = navigator.credentials.create.bind(navigator.credentials);

            document.addEventListener(resEventName, function(e) {
                let parsed;
                try {
                    parsed = typeof e.detail === 'string' ? JSON.parse(e.detail) : null;
                } catch (_) { return; }
                if (!parsed || !parsed.reqId) return;

                const entry = pending.get(parsed.reqId);
                if (!entry) return;
                pending.delete(parsed.reqId);

                const result = parsed.result || {};
                if (result.fallback) {
                    const fn = entry.kind === 'create' ? origCreate : origGet;
                    fn(entry.rawOptions).then(entry.resolve, entry.reject);
                    return;
                }
                if (result.error) {
                    entry.reject(new DOMException(result.error, result.errorName || 'NotAllowedError'));
                    return;
                }
                try {
                    const p = result.payload;
                    const rawId = fromB64Url(p.rawId);
                    const resp = p.response || {};
                    const clientDataJSON = fromB64Url(resp.clientDataJSON);

                    if (entry.kind === 'create') {
                        const attestationObject = fromB64Url(resp.attestationObject);
                        const authenticatorData = fromB64Url(resp.authenticatorData);
                        const publicKey = fromB64Url(resp.publicKey);
                        const transports = resp.transports || ['internal', 'hybrid'];
                        const cred = {
                            id: p.id,
                            rawId,
                            type: 'public-key',
                            authenticatorAttachment: p.authenticatorAttachment || 'platform',
                            response: {
                                clientDataJSON,
                                attestationObject,
                                getTransports: () => transports,
                                getAuthenticatorData: () => authenticatorData,
                                getPublicKey: () => publicKey,
                                getPublicKeyAlgorithm: () => resp.publicKeyAlgorithm ?? -7
                            },
                            getClientExtensionResults: () => ({}),
                            toJSON: () => p
                        };
                        entry.resolve(cred);
                    } else {
                        const authenticatorData = fromB64Url(resp.authenticatorData);
                        const signature = fromB64Url(resp.signature);
                        const userHandle = resp.userHandle ? fromB64Url(resp.userHandle) : null;
                        const cred = {
                            id: p.id,
                            rawId,
                            type: 'public-key',
                            authenticatorAttachment: p.authenticatorAttachment || 'platform',
                            response: {
                                clientDataJSON,
                                authenticatorData,
                                signature,
                                userHandle
                            },
                            getClientExtensionResults: () => ({}),
                            toJSON: () => p
                        };
                        entry.resolve(cred);
                    }
                } catch (err) {
                    entry.reject(new DOMException(String(err), 'OperationError'));
                }
            });

            const wrappedCreate = function create(options) {
                if (!options || !options.publicKey) {
                    return origCreate(options);
                }
                const pk = options.publicKey;
                const reqId = 'wa-' + (reqSeq++) + '-' + Date.now();
                return new Promise((resolve, reject) => {
                    pending.set(reqId, { kind: 'create', rawOptions: options, resolve, reject });
                    try {
                        document.dispatchEvent(new CustomEvent(reqEventName, {
                            detail: JSON.stringify({
                                action: 'create',
                                requestId: reqId,
                                origin: window.location.origin,
                                rpId: (pk.rp && pk.rp.id) || window.location.hostname,
                                rpName: (pk.rp && pk.rp.name) || document.title || window.location.hostname,
                                challenge: toB64Url(pk.challenge),
                                userId: pk.user ? toB64Url(pk.user.id) : '',
                                userName: (pk.user && pk.user.name) || '',
                                userDisplayName: (pk.user && pk.user.displayName) || ''
                            })
                        }));
                    } catch (err) {
                        pending.delete(reqId);
                        origCreate(options).then(resolve, reject);
                    }
                });
            };

            const wrappedGet = function get(options) {
                if (!options || !options.publicKey) {
                    return origGet(options);
                }
                if (options.mediation === 'conditional') {
                    return origGet(options);
                }
                const pk = options.publicKey;
                const reqId = 'wa-' + (reqSeq++) + '-' + Date.now();
                const allowIds = Array.isArray(pk.allowCredentials)
                    ? pk.allowCredentials.map(c => toB64Url(c.id)).filter(Boolean)
                    : [];
                return new Promise((resolve, reject) => {
                    pending.set(reqId, { kind: 'get', rawOptions: options, resolve, reject });
                    try {
                        document.dispatchEvent(new CustomEvent(reqEventName, {
                            detail: JSON.stringify({
                                action: 'get',
                                requestId: reqId,
                                origin: window.location.origin,
                                rpId: pk.rpId || window.location.hostname,
                                challenge: toB64Url(pk.challenge),
                                allowCredentials: allowIds
                            })
                        }));
                    } catch (err) {
                        pending.delete(reqId);
                        origGet(options).then(resolve, reject);
                    }
                });
            };

            try {
                Object.defineProperty(wrappedCreate, 'toString', { value: () => 'function create() { [native code] }' });
                Object.defineProperty(wrappedGet, 'toString', { value: () => 'function get() { [native code] }' });
            } catch (_) {}

            navigator.credentials.create = wrappedCreate;
            navigator.credentials.get = wrappedGet;

            if (window.PublicKeyCredential) {
                try {
                    const uvpa = () => Promise.resolve(true);
                    const cma = () => Promise.resolve(false);
                    Object.defineProperty(uvpa, 'toString', { value: () => 'function isUserVerifyingPlatformAuthenticatorAvailable() { [native code] }' });
                    Object.defineProperty(cma, 'toString', { value: () => 'function isConditionalMediationAvailable() { [native code] }' });
                    window.PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable = uvpa;
                    window.PublicKeyCredential.isConditionalMediationAvailable = cma;
                } catch (_) {}
            }
        })();
        """
    }

    /// Runs 100% inside `WKContentWorld.defaultClient` (completely invisible to page JS):
    /// - Relays WebAuthn requests/responses between `.page` CustomEvents and `archWebAuthn`
    /// - Provides `__archFillCredentials` for Bitwarden autofill
    /// - Observes form `submit` events to offer saving new passwords via `archAutofill`
    public static func clientWorldVaultScriptSource(
        passkeyEnabled: Bool,
        promptSavePasswords: Bool,
        channelToken: String
    ) -> String {
        let passkeyFlag = passkeyEnabled ? "true" : "false"
        let saveFlag = promptSavePasswords ? "true" : "false"
        let reqEvent = "__wa_req_\(channelToken)"
        let resEvent = "__wa_res_\(channelToken)"

        return """
        (function() {
            if (window.__archVaultClientInstalled) return;
            window.__archVaultClientInstalled = true;

            const reqEventName = "\(reqEvent)";
            const resEventName = "\(resEvent)";

            if (\(passkeyFlag)) {
                document.addEventListener(reqEventName, (e) => {
                    try {
                        const msg = typeof e.detail === 'string' ? JSON.parse(e.detail) : null;
                        if (msg && msg.requestId) {
                            window.webkit?.messageHandlers?.archWebAuthn?.postMessage(msg);
                        }
                    } catch (_) {}
                });

                window.__archWebAuthnResolve = function(reqId, result) {
                    try {
                        document.dispatchEvent(new CustomEvent(resEventName, {
                            detail: JSON.stringify({ reqId, result })
                        }));
                    } catch (_) {}
                };
            }

            // Password Autofill (operates directly on shared DOM from isolated client world)
            function setNativeInputValue(el, value) {
                if (!el) return;
                const proto = el instanceof HTMLInputElement ? HTMLInputElement.prototype : Object.getPrototypeOf(el);
                const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set;
                if (setter) setter.call(el, value);
                else el.value = value;
                el.dispatchEvent(new Event('input', { bubbles: true }));
                el.dispatchEvent(new Event('change', { bubbles: true }));
            }

            window.__archFillCredentials = function(username, password) {
                const isVisible = (el) => {
                    if (!el || el.disabled || el.readOnly) return false;
                    const r = el.getBoundingClientRect();
                    return r.width > 0 && r.height > 0;
                };
                const inputs = Array.from(document.querySelectorAll('input')).filter(isVisible);
                const passField = inputs.find(i => i.type === 'password');
                let userField = null;
                if (passField && passField.form) {
                    const formInputs = Array.from(passField.form.querySelectorAll('input')).filter(isVisible);
                    userField = formInputs.find(i => ['email', 'text', 'tel'].includes(i.type) && i !== passField);
                }
                if (!userField) {
                    userField = inputs.find(i =>
                        i.type === 'email'
                        || (i.type === 'text' && /user|mail|login|id|account/i.test((i.name || '') + ' ' + (i.id || '') + ' ' + (i.autocomplete || '')))
                    ) || inputs.find(i => i.type === 'text');
                }
                let filled = false;
                if (userField && username) {
                    setNativeInputValue(userField, username);
                    filled = true;
                }
                if (passField && password) {
                    setNativeInputValue(passField, password);
                    filled = true;
                }
                return filled;
            };

            if (\(saveFlag)) {
                function captureFormCredentials(root) {
                    try {
                        const scope = root || document;
                        const passInput = scope.querySelector('input[type="password"]');
                        if (!passInput || !passInput.value || passInput.value.length < 3) return;
                        const form = passInput.form || scope;
                        const candidates = Array.from(form.querySelectorAll('input[type="email"], input[type="text"], input[type="tel"], input:not([type])'));
                        const userInput = candidates.find(i => i !== passInput && i.value && i.value.trim().length > 0);
                        const username = userInput ? userInput.value.trim() : '';
                        window.webkit?.messageHandlers?.archAutofill?.postMessage({
                            action: 'credentialsSubmitted',
                            url: window.location.href,
                            host: window.location.hostname,
                            title: document.title || window.location.hostname,
                            username,
                            password: passInput.value
                        });
                    } catch (_) {}
                }

                document.addEventListener('submit', (e) => {
                    captureFormCredentials(e.target);
                }, true);
            }

            // Detect visible login / password / passkey input fields so Arch can show the contextual
            // Key icon in the URL bar ONLY on pages where credentials can actually be entered.
            const LOGIN_SELECTORS = [
                'input[type="password"]',
                'input[autocomplete~="current-password"]',
                'input[autocomplete~="new-password"]',
                'input[autocomplete~="username"]',
                'input[autocomplete~="webauthn"]',
                'input[autocomplete="one-time-code"]'
            ].join(', ');

            let lastLoginPresence = null;
            let pendingWhileHidden = false;
            function checkLoginFormPresence(allowWhenHidden) {
                if (!allowWhenHidden && document.hidden) {
                    pendingWhileHidden = true;
                    return;
                }
                pendingWhileHidden = false;
                try {
                    const candidates = document.querySelectorAll(LOGIN_SELECTORS);
                    let found = false;
                    for (const el of candidates) {
                        if (el.disabled || el.readOnly) continue;
                        const style = window.getComputedStyle(el);
                        if (style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity || '1') === 0) continue;
                        const rect = el.getBoundingClientRect();
                        if (rect.width >= 24 && rect.height >= 12) {
                            found = true;
                            break;
                        }
                    }
                    if (found !== lastLoginPresence) {
                        lastLoginPresence = found;
                        window.webkit?.messageHandlers?.archAutofill?.postMessage({
                            action: 'loginFormPresence',
                            hasLoginForm: found
                        });
                    }
                } catch (_) {}
            }

            let loginDetectTimer = null;
            function scheduleLoginDetect() {
                if (document.hidden) {
                    pendingWhileHidden = true;
                    return;
                }
                if (loginDetectTimer) return;
                loginDetectTimer = setTimeout(() => {
                    loginDetectTimer = null;
                    checkLoginFormPresence(false);
                }, 260);
            }

            function nodeMayContainInput(node) {
                if (!node || node.nodeType !== 1) return false;
                const tag = node.tagName;
                if (tag === 'INPUT' || tag === 'FORM') return true;
                return Boolean(node.firstElementChild && node.querySelector('input'));
            }

            if (document.readyState === 'loading') {
                document.addEventListener('DOMContentLoaded', () => checkLoginFormPresence(true), { once: true });
            } else {
                checkLoginFormPresence(true);
            }
            setTimeout(() => checkLoginFormPresence(true), 750);

            document.addEventListener('focusin', (e) => {
                if (e.target && e.target.tagName === 'INPUT') {
                    scheduleLoginDetect();
                }
            }, true);

            document.addEventListener('visibilitychange', () => {
                if (!document.hidden && pendingWhileHidden) {
                    scheduleLoginDetect();
                }
            }, { passive: true });

            // Avoid observing noisy `class` / `style` attributes across the whole DOM tree;
            // only react when `<input>` / `<form>` nodes are added/removed or input attributes change.
            const loginObserver = new MutationObserver((records) => {
                if (document.hidden) {
                    pendingWhileHidden = true;
                    return;
                }
                for (let i = 0; i < records.length; i++) {
                    const r = records[i];
                    if (r.type === 'attributes') {
                        if (r.target && r.target.tagName === 'INPUT') {
                            scheduleLoginDetect();
                            return;
                        }
                        continue;
                    }
                    for (let j = 0; j < r.addedNodes.length; j++) {
                        if (nodeMayContainInput(r.addedNodes[j])) {
                            scheduleLoginDetect();
                            return;
                        }
                    }
                    for (let j = 0; j < r.removedNodes.length; j++) {
                        if (nodeMayContainInput(r.removedNodes[j])) {
                            scheduleLoginDetect();
                            return;
                        }
                    }
                }
            });
            if (document.documentElement) {
                loginObserver.observe(document.documentElement, {
                    childList: true,
                    subtree: true,
                    attributes: true,
                    attributeFilter: ['type', 'hidden', 'autocomplete']
                });
            }
        })();
        """
    }
}
