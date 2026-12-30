import Foundation

extension PageSupportScripts {
    /// Event-driven zero-polling observer for `<audio>` / `<video>` playback state (#82).
    /// 再生状態の変化を通知し、小窓を追跡中だけ動画の位置と進捗も通知する。
    public static let mediaPlaybackObserverJS: String = """
    (() => {
        if (window.__archMediaObserverInstalled) return;
        window.__archMediaObserverInstalled = true;
        let lastAudible = null, lastVideo = null, lastHiddenPaused = null;
        const activeVideo = () => Array.from(document.querySelectorAll('video')).find(v =>
            !v.paused && !v.ended && !v.muted && v.volume > 0 && v.readyState >= 2 && v.videoWidth > 0);
        let floating, removalObserver;
        let userPaused = false, pausedByHidden = false, pendingVisibilityResume = null;
        let wasPlayingBeforeHidden = false;
        const userPausedVideos = window.__archUserPausedVideos || (window.__archUserPausedVideos = new WeakSet());
        function watchVideo(video) {
            removalObserver?.disconnect();
            floating = video;
            userPaused = video.paused || video.ended;
            pausedByHidden = false;
            wasPlayingBeforeHidden = !video.paused && !video.ended;
            pendingVisibilityResume = null;
            // 動画の祖先だけを監視し、SPAでプレーヤーが取り除かれたら小窓を閉じる。
            removalObserver = new MutationObserver(() => {
                if (floating !== video) return;
                if (!video.isConnected) {
                    report(true);
                } else if (video.parentElement !== parent || !ancestors.every(node => node.contains(video))) {
                    watchVideo(video);
                }
            });
            const parent = video.parentElement, ancestors = [];
            for (let node = parent; node; node = node.parentElement) {
                ancestors.push(node);
                removalObserver.observe(node, {childList:true});
            }
        }
        function tryResumeHiddenPaused() {
            if (document.hidden) return;
            const target = (floating && pausedByHidden && !userPaused) ? floating : pendingVisibilityResume;
            if (!target || !target.isConnected || target.ended) {
                pausedByHidden = false;
                pendingVisibilityResume = null;
                return;
            }
            if (!target.paused) {
                pausedByHidden = false;
                pendingVisibilityResume = null;
                return;
            }
            pausedByHidden = false;
            pendingVisibilityResume = null;
            target.play().catch(() => report());
        }
        document.addEventListener('visibilitychange', () => {
            if (document.hidden) {
                if (floating && floating.isConnected && !floating.paused && !floating.ended && !userPaused) {
                    wasPlayingBeforeHidden = true;
                }
                return;
            }
            tryResumeHiddenPaused();
        });
        // ページのレイアウトは変更せず、表示領域と操作対象を同じ要素から取得する。
        function measure() { sendGeometry(floating, false); }
        function sendGeometry(v, zoomOrigin) {
            if (!v?.isConnected) return;
            let r = v.getBoundingClientRect();
            if (zoomOrigin && (!r.width || !r.height)) r = v.closest('#movie_player')?.getBoundingClientRect() || r;
            // 既定の中央寄せ・contain では、要素内の黒帯を除いた映像を切り抜く。
            let {left, top, width, height} = r;
            const style = getComputedStyle(v);
            if (v.videoWidth && v.videoHeight && style.objectFit === 'contain' && style.objectPosition === '50% 50%') {
                const scale = Math.min(width / v.videoWidth, height / v.videoHeight);
                width = v.videoWidth * scale;
                height = v.videoHeight * scale;
                left += (r.width - width) / 2;
                top += (r.height - height) / 2;
            }
            const blocked = (!zoomOrigin && v.disablePictureInPicture) || !!document.fullscreenElement ||
                (v.webkitPresentationMode && v.webkitPresentationMode !== 'inline');
            const duration = Number.isFinite(v.duration) ? v.duration : 0;
            window.webkit?.messageHandlers?.archMedia?.postMessage({
                bounds: [left, top, width, height, innerWidth, innerHeight],
                zoomOrigin, blocked: !!blocked, progress: duration > 0 ? v.currentTime / duration : -1,
                paused: v.paused || v.ended
            });
        }
        let resizeObserver, listeners;
        window.__archVideoAction = action => {
            if (action === 'inline') {
                // 元タブ復帰直後はまだ非表示のことがあるため、非表示起因の一時停止だけ再表示時に引き継ぐ。
                pendingVisibilityResume = (floating && pausedByHidden && !userPaused) ? floating : null;
                removalObserver?.disconnect();
                resizeObserver?.disconnect();
                listeners?.abort();
                removalObserver = resizeObserver = listeners = floating = null;
                userPaused = false;
                pausedByHidden = false;
                wasPlayingBeforeHidden = false;
                report();
                return;
            }
            const video = floating || activeVideo();
            if (!video?.isConnected) return;
            if (action === 'watch') {
                if (!floating) {
                    watchVideo(video);
                    resizeObserver = new ResizeObserver(measure);
                    resizeObserver.observe(video);
                    listeners = new AbortController();
                    const options = { signal: listeners.signal };
                    for (const ev of ['timeupdate','play','pause','seeked','durationchange','webkitpresentationmodechanged'])
                        video.addEventListener(ev, measure, options);
                    document.addEventListener('fullscreenchange', measure, options);
                    window.addEventListener('scroll', measure, {...options, capture:true});
                }
                measure();
                return 'watching';
            }
            if (action === 'pause') {
                userPaused = true;
                pausedByHidden = false;
                wasPlayingBeforeHidden = false;
                pendingVisibilityResume = null;
                userPausedVideos.add(video);
                video.pause();
                report();
            } else if (action === 'play') {
                userPaused = false;
                pausedByHidden = false;
                pendingVisibilityResume = null;
                userPausedVideos.delete(video);
                video.play().catch(() => report());
            } else if (Number.isFinite(video.duration)) {
                const target = action.startsWith('seek:') ? video.duration * Number(action.slice(5))
                    : video.currentTime + Number(action);
                if (Number.isFinite(target)) video.currentTime = Math.max(0, Math.min(video.duration, target));
            }
        };

        // 全画面化後は要素の矩形が一時的にゼロになる。操作前の位置を画面座標で保存する。
        function rememberBounds(event) {
            if (document.fullscreenElement || window !== window.top) return;
            const player = event.target?.closest?.('#movie_player, video, [data-player]');
            const video = player?.matches('video') ? player : player?.querySelector('video') || activeVideo();
            if (video?.videoWidth) sendGeometry(video, true);
        }
        document.addEventListener('pointerdown', rememberBounds, true);
        document.addEventListener('click', e => {
            if (e.target?.closest?.('.ytp-fullscreen-button')) rememberBounds(e);
        }, true);
        document.addEventListener('keydown', e => {
            if (e.key === 'f' || e.key === 'F' || e.key === 'Enter') rememberBounds(e);
        }, true);

        function computeAudible() {
            const media = document.querySelectorAll('audio, video');
            for (const m of media) {
                if (!m.paused && !m.ended && !m.muted && m.volume > 0 && m.readyState >= 2) {
                    return true;
                }
            }
            return false;
        }
        function report(removed = false) {
            const audible = computeAudible();
            const video = floating ? floating.isConnected && !floating.paused && !floating.ended : audible && !!activeVideo();
            const hiddenPaused = Boolean(floating && floating.isConnected && pausedByHidden && !userPaused && floating.paused && !floating.ended);
            if (!removed && audible === lastAudible && video === lastVideo && hiddenPaused === lastHiddenPaused) return;
            lastVideo = video;
            lastAudible = audible;
            lastHiddenPaused = hiddenPaused;
            try {
                window.webkit?.messageHandlers?.archMedia?.postMessage({ playing: audible, video, hiddenPaused, removed });
            } catch (_) {}
        }
        for (const ev of ['play', 'playing', 'pause', 'ended', 'emptied', 'volumechange']) {
            document.addEventListener(ev, e => {
                if (floating && e.target === floating) {
                    if (ev === 'play' || ev === 'playing') {
                        userPaused = false;
                        pausedByHidden = false;
                        wasPlayingBeforeHidden = true;
                        pendingVisibilityResume = null;
                        userPausedVideos.delete(floating);
                    } else if (ev === 'pause') {
                        if (floating.ended) {
                            pausedByHidden = false;
                            wasPlayingBeforeHidden = false;
                            userPausedVideos.delete(floating);
                        } else if (document.hidden && !userPaused && wasPlayingBeforeHidden) {
                            // 非表示に伴う WebKit の無音動画自動一時停止を記録し、明示停止と区別する (#139)。
                            pausedByHidden = true;
                        } else {
                            userPaused = true;
                            pausedByHidden = false;
                            wasPlayingBeforeHidden = false;
                            pendingVisibilityResume = null;
                            userPausedVideos.add(floating);
                        }
                    } else if (ev === 'ended') {
                        pausedByHidden = false;
                        wasPlayingBeforeHidden = false;
                        pendingVisibilityResume = null;
                        userPausedVideos.delete(floating);
                    }
                } else if (pendingVisibilityResume && e.target === pendingVisibilityResume && (ev === 'play' || ev === 'ended')) {
                    pendingVisibilityResume = null;
                    userPausedVideos.delete(e.target);
                } else if (e.target && e.target.tagName === 'VIDEO' && (ev === 'play' || ev === 'playing' || ev === 'ended')) {
                    userPausedVideos.delete(e.target);
                }
                const removed = ev === 'emptied' && e.target === floating && !floating.currentSrc &&
                    !floating.getAttribute('src') && !floating.srcObject && !floating.querySelector('source[src]');
                report(removed);
            }, true);
        }
    })();
    """
}
