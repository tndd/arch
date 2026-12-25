import Foundation

/// Injects an Antigravity / macOS-style floating overlay scrollbar into WKWebView pages:
/// - Eliminates the legacy 15px dedicated scrollbar gutter on `html` even when an external mouse is connected.
/// - Renders a clean translucent hover-capable scrollbar thumb inside an isolated Shadow DOM
///   that fades in on scroll or right-edge hover and supports direct drag scrolling.
public enum OverlayScrollbarEngine {
    public static let hostElementID = "arch-overlay-scrollbar-host"
    public static let hideNativeStyleID = "arch-hide-native-scrollbar-style"

    public static func scriptSource(isEnabled: Bool) -> String {
        if !isEnabled {
            return """
            (function() {
                document.getElementById('\(hideNativeStyleID)')?.remove();
                document.getElementById('\(hostElementID)')?.remove();
            })();
            """
        }

        return """
        (function() {
            const STYLE_ID = '\(hideNativeStyleID)';
            const HOST_ID = '\(hostElementID)';

            function ensureHideStyle() {
                if (document.getElementById(STYLE_ID)) return;
                const style = document.createElement('style');
                style.id = STYLE_ID;
                style.textContent = `
                    html {
                        scrollbar-width: none !important;
                        -ms-overflow-style: none !important;
                    }
                    html::-webkit-scrollbar,
                    body::-webkit-scrollbar {
                        display: none !important;
                        width: 0 !important;
                        height: 0 !important;
                    }
                `;
                (document.head || document.documentElement)?.appendChild(style);
            }

            ensureHideStyle();

            function mountOverlay() {
                ensureHideStyle();
                if (document.getElementById(HOST_ID)) return;
                const root = document.documentElement;
                if (!root) return;

                const host = document.createElement('div');
                host.id = HOST_ID;
                host.style.cssText = 'position:fixed;top:0;right:0;width:16px;height:100vh;z-index:2147483647;pointer-events:none;contain:layout style;';

                const shadow = host.attachShadow({ mode: 'open' });
                shadow.innerHTML = `
                    <style>
                        .track {
                            position: absolute;
                            top: 4px;
                            bottom: 4px;
                            right: 2px;
                            width: 12px;
                            pointer-events: none;
                            opacity: 0;
                            transition: opacity 0.22s ease;
                        }
                        .track.visible {
                            opacity: 1;
                        }
                        .thumb {
                            position: absolute;
                            right: 1px;
                            width: 6px;
                            min-height: 28px;
                            border-radius: 999px;
                            background: rgba(138, 138, 148, 0.58);
                            box-shadow: 0 0 0 0.75px rgba(255, 255, 255, 0.16), 0 0 0 1px rgba(0, 0, 0, 0.14);
                            pointer-events: none;
                            cursor: default;
                            transition: width 0.14s ease, background 0.14s ease;
                        }
                        .track.visible .thumb,
                        .track.hovered .thumb,
                        .thumb.dragging {
                            pointer-events: auto;
                            will-change: transform;
                        }
                        .track.hovered .thumb,
                        .thumb.dragging {
                            width: 9px;
                            background: rgba(148, 148, 160, 0.82);
                        }
                    </style>
                    <div class="track"><div class="thumb"></div></div>
                `;

                root.appendChild(host);

                const track = shadow.querySelector('.track');
                const thumb = shadow.querySelector('.thumb');
                let hideTimer = null;
                let isDragging = false;
                let isEdgeHovered = false;
                let isVisible = false;
                let layoutDirty = true;
                let dragStartY = 0;
                let dragStartScrollTop = 0;
                let rafScheduled = false;
                let cachedViewportWidth = window.innerWidth || 0;
                let lastHoverCheckTs = 0;

                function scrollMetrics() {
                    const el = document.scrollingElement || document.documentElement;
                    const scrollHeight = Math.max(el.scrollHeight, document.body ? document.body.scrollHeight : 0);
                    const clientHeight = window.innerHeight || el.clientHeight;
                    const scrollTop = window.scrollY || el.scrollTop || 0;
                    return { el, scrollHeight, clientHeight, scrollTop };
                }

                function updateThumb() {
                    rafScheduled = false;
                    if (document.hidden) {
                        layoutDirty = true;
                        return;
                    }
                    layoutDirty = false;
                    const { scrollHeight, clientHeight, scrollTop } = scrollMetrics();
                    const maxScroll = scrollHeight - clientHeight;
                    if (maxScroll <= 4 || clientHeight <= 40) {
                        isVisible = false;
                        track.classList.remove('visible');
                        thumb.style.display = 'none';
                        return;
                    }
                    thumb.style.display = 'block';
                    const trackHeight = Math.max(40, clientHeight - 8);
                    const ratio = clientHeight / scrollHeight;
                    const thumbHeight = Math.max(30, Math.min(trackHeight * 0.85, trackHeight * ratio));
                    const maxThumbY = trackHeight - thumbHeight;
                    const progress = Math.max(0, Math.min(1, scrollTop / maxScroll));
                    const thumbY = progress * maxThumbY;
                    thumb.style.height = thumbHeight.toFixed(1) + 'px';
                    thumb.style.transform = 'translate3d(0,' + thumbY.toFixed(1) + 'px,0)';
                }

                function scheduleUpdate() {
                    if (document.hidden) {
                        layoutDirty = true;
                        return;
                    }
                    if (rafScheduled) return;
                    rafScheduled = true;
                    requestAnimationFrame(updateThumb);
                }

                function showTemporarily() {
                    if (document.hidden) return;
                    const { scrollHeight, clientHeight } = scrollMetrics();
                    if (scrollHeight - clientHeight <= 4) return;
                    isVisible = true;
                    track.classList.add('visible');
                    if (hideTimer) clearTimeout(hideTimer);
                    if (!isDragging && !isEdgeHovered) {
                        hideTimer = setTimeout(() => {
                            if (!isDragging && !isEdgeHovered) {
                                isVisible = false;
                                track.classList.remove('visible');
                            }
                        }, 900);
                    }
                }

                window.addEventListener('scroll', () => {
                    scheduleUpdate();
                    showTemporarily();
                }, { passive: true });

                window.addEventListener('resize', () => {
                    cachedViewportWidth = window.innerWidth || 0;
                    if (isVisible || isEdgeHovered || isDragging) {
                        scheduleUpdate();
                    } else {
                        layoutDirty = true;
                    }
                }, { passive: true });

                // Full-rate drag handler is attached ONLY while actively dragging the thumb.
                function onDragMove(e) {
                    if (!isDragging || document.hidden) return;
                    const { scrollHeight, clientHeight } = scrollMetrics();
                    const maxScroll = scrollHeight - clientHeight;
                    if (maxScroll <= 0) return;
                    const trackHeight = Math.max(40, clientHeight - 8);
                    const thumbHeight = parseFloat(thumb.style.height) || 36;
                    const maxThumbY = Math.max(1, trackHeight - thumbHeight);
                    const deltaY = e.clientY - dragStartY;
                    const nextScroll = dragStartScrollTop + (deltaY / maxThumbY) * maxScroll;
                    window.scrollTo(window.scrollX, Math.max(0, Math.min(maxScroll, nextScroll)));
                }

                function endThumbDrag() {
                    if (!isDragging) return;
                    isDragging = false;
                    window.removeEventListener('mousemove', onDragMove);
                    window.removeEventListener('mouseup', endThumbDrag);
                    window.removeEventListener('blur', endThumbDrag);
                    thumb.classList.remove('dragging');
                    showTemporarily();
                }

                // Throttled right-edge hover probe using cached viewport width (zero forced layout reads).
                window.addEventListener('mousemove', (e) => {
                    if (isDragging || document.hidden) return;
                    const now = e.timeStamp || 0;
                    if (!isEdgeHovered && now - lastHoverCheckTs < 100) return;
                    lastHoverCheckTs = now;
                    const nearRight = (cachedViewportWidth - e.clientX) <= 18;
                    if (nearRight !== isEdgeHovered) {
                        isEdgeHovered = nearRight;
                        if (nearRight) {
                            scheduleUpdate();
                            track.classList.add('hovered');
                            showTemporarily();
                        } else {
                            track.classList.remove('hovered');
                            showTemporarily();
                        }
                    }
                }, { passive: true });

                // Direct thumb drag scrolling
                thumb.addEventListener('mousedown', (e) => {
                    e.preventDefault();
                    e.stopPropagation();
                    isDragging = true;
                    isVisible = true;
                    thumb.classList.add('dragging');
                    track.classList.add('visible', 'hovered');
                    dragStartY = e.clientY;
                    dragStartScrollTop = scrollMetrics().scrollTop;
                    window.addEventListener('mousemove', onDragMove, { passive: true });
                    window.addEventListener('mouseup', endThumbDrag, { passive: true });
                    window.addEventListener('blur', endThumbDrag, { passive: true });
                });

                // Defer height-change recalculations while the scrollbar is hidden so dynamic SPAs
                // never trigger wasted rAF + layout reads on every content mutation.
                if (typeof ResizeObserver !== 'undefined') {
                    const ro = new ResizeObserver(() => {
                        if (isVisible || isEdgeHovered || isDragging) {
                            scheduleUpdate();
                        } else {
                            layoutDirty = true;
                        }
                    });
                    ro.observe(root);
                }

                document.addEventListener('visibilitychange', () => {
                    if (!document.hidden && layoutDirty && (isVisible || isEdgeHovered)) {
                        scheduleUpdate();
                    }
                }, { passive: true });

                scheduleUpdate();
            }

            if (document.readyState === 'loading') {
                document.addEventListener('DOMContentLoaded', mountOverlay, { once: true });
            } else {
                mountOverlay();
            }
        })();
        """
    }
}
