/// Modular client-side script sections for the LIVE overlay frontend.
library;

import 'live_overlay_theme.dart';

/// Localization helper module for the overlay DOM with Traditional Chinese
/// default and priority ordering: English -> Traditional Chinese -> Simplified
/// Chinese -> Spanish.
class LiveOverlayLocalizationScript {
  const LiveOverlayLocalizationScript({this.defaultLocale = 'zh-TW'});

  final String defaultLocale;

  String render() =>
      '''      const fallbackLabels = {
        en: {
          resolving: 'SEARCHING',
          downloading: 'LOADING',
          untitled: 'Untitled'
        },
        'zh-TW': {
          resolving: '搜尋中',
          downloading: '載入中',
          untitled: '無標題'
        },
        'zh-CN': {
          resolving: '搜索中',
          downloading: '加载中',
          untitled: '无标题'
        },
        es: {
          resolving: 'BUSCANDO',
          downloading: 'CARGANDO',
          untitled: 'Sin título'
        }
      };
      let localizedLabels = fallbackLabels['$defaultLocale'] || fallbackLabels['zh-TW'];

      const safeLabel = (value, fallback) => {
        if (typeof value !== 'string') return fallback;
        const normalized = value.trim();
        return normalized || fallback;
      };

      const normalizeOverlayLocale = raw => {
        const value = String(raw || '').trim().toLowerCase().replace(/_/g, '-');
        if (!value) return '$defaultLocale';
        if (value === 'en' || value.startsWith('en-')) return 'en';
        if (value === 'zh-tw' || value === 'zh-hk' || value === 'zh-mo' ||
            value === 'zh-hant' || value.startsWith('zh-hant-')) {
          return 'zh-TW';
        }
        if (value === 'zh' || value === 'zh-cn' || value === 'zh-sg' ||
            value === 'zh-hans' || value.startsWith('zh-hans-')) {
          return 'zh-CN';
        }
        if (value === 'es' || value.startsWith('es-')) return 'es';
        return '$defaultLocale';
      };

      const updateLocalization = state => {
        const locale = normalizeOverlayLocale(state && state.locale);
        const fallbacks = fallbackLabels[locale] || fallbackLabels['$defaultLocale'];
        const supplied = state && state.labels &&
            typeof state.labels === 'object' ? state.labels : {};
        localizedLabels = {
          resolving: safeLabel(supplied.resolving, fallbacks.resolving),
          downloading: safeLabel(supplied.downloading, fallbacks.downloading),
          untitled: safeLabel(supplied.untitled, fallbacks.untitled)
        };
        document.documentElement.lang = locale;
      };''';
}

/// Banner DOM builders: artwork crossfader, playback/waveform component, and
/// track banner cards.
class LiveOverlayBannerDomScript {
  const LiveOverlayBannerDomScript({this.logoPath = '/bstream-icon.png'});

  final String logoPath;

  String render(LiveOverlayCssEffects effects) =>
      '''      const cssColor = (value, fallback) => {
        if (typeof value !== 'string') return fallback;
        return /^#[0-9a-f]{6}\$/i.test(value) ? value : fallback;
      };

      const statusLabel = value => ({
        resolving: localizedLabels.resolving,
        downloading: localizedLabels.downloading
      })[String(value || '').toLowerCase()] || '';

      const formatTime = value => {
        const milliseconds = Number(value);
        const total = Number.isFinite(milliseconds)
          ? Math.max(0, Math.floor(milliseconds / 1000))
          : 0;
        const hours = Math.floor(total / 3600);
        const minutes = Math.floor((total % 3600) / 60);
        const seconds = String(total % 60).padStart(2, '0');
        return hours > 0
          ? `\${hours}:\${String(minutes).padStart(2, '0')}:\${seconds}`
          : `\${minutes}:\${seconds}`;
      };

      const safeArtworkSource = value => {
        if (typeof value !== 'string') return '';
        return value.startsWith('/') || value.startsWith('data:image/')
          ? value
          : '';
      };

      const updateArtwork = (artwork, item) => {
        const source = safeArtworkSource(item.artwork);
        if (artwork.dataset.source === source) return;
        artwork.dataset.source = source;
        artwork.querySelectorAll('.pending-artwork').forEach(node => node.remove());

        if (!source) {
          artwork.replaceChildren();
          artwork.classList.add('fallback');
          artwork.closest('.track').style.removeProperty('--artwork-image');
          return;
        }

        const image = document.createElement('img');
        image.className = 'pending-artwork';
        image.alt = '';
        image.decoding = 'async';
        image.addEventListener('load', () => {
          if (artwork.dataset.source !== source || !image.isConnected) {
            image.remove();
            return;
          }
          const previous = artwork.querySelector('img:not(.pending-artwork)');
          artwork.classList.remove('fallback');
          const finish = () => {
            if (artwork.dataset.source !== source || !image.isConnected) return;
            artwork.closest('.track').style.setProperty(
              '--artwork-image', `url(\${JSON.stringify(source)})`);
            image.classList.remove('pending-artwork');
            artwork.replaceChildren(image);
          };
          if (reducedMotion.matches || !previous || !image.animate) {
            finish();
            return;
          }
          const incoming = image.animate(
            [{ opacity: 0 }, { opacity: 1 }],
            { duration: ${effects.artworkCrossfadeDurationMs}, easing: 'ease-out', fill: 'both' });
          const outgoing = previous.animate(
            [{ opacity: 1 }, { opacity: 0 }],
            { duration: ${effects.artworkCrossfadeDurationMs}, easing: 'ease-out', fill: 'both' });
          Promise.allSettled([incoming.finished, outgoing.finished]).then(finish);
        }, { once: true });
        image.addEventListener('error', () => {
          image.remove();
          if (!artwork.querySelector('img')) artwork.classList.add('fallback');
        }, { once: true });
        artwork.append(image);
        image.src = source;
      };

      const createPlayback = () => {
        const playback = document.createElement('div');
        playback.className = 'playback';
        const rail = document.createElement('div');
        rail.className = 'progress';
        rail.setAttribute('aria-hidden', 'true');
        rail.append(document.createElement('span'));
        const times = document.createElement('div');
        times.className = 'time-row';
        const elapsed = document.createElement('span');
        elapsed.className = 'elapsed';
        const duration = document.createElement('span');
        duration.className = 'duration';
        const waveform = document.createElement('div');
        waveform.className = 'waveform';
        waveform.setAttribute('aria-hidden', 'true');
        const heights = [.32, .22, .55, .84, .62, .94, .46, .7, .88, .98,
          .4, .7, .8, .36, .5, .62, .3];
        heights.forEach((height, index) => {
          const bar = document.createElement('span');
          bar.className = 'wave-bar';
          bar.style.height = `\${height * 100}%`;
          bar.style.setProperty('--delay', `\${index * -137}ms`);
          waveform.append(bar);
        });
        times.append(elapsed, waveform, duration);
        playback.append(rail, times);
        return playback;
      };

      const createCard = key => {
        const card = document.createElement('article');
        card.className = 'track';
        card.dataset.trackKey = key;
        const artwork = document.createElement('div');
        artwork.className = 'artwork fallback';
        card.append(artwork);
        const details = document.createElement('div');
        details.className = 'details';
        const titleRow = document.createElement('div');
        titleRow.className = 'title-row';
        const titleLogo = document.createElement('img');
        titleLogo.className = 'title-logo';
        titleLogo.src = '$logoPath';
        titleLogo.alt = '';
        titleLogo.draggable = false;
        titleLogo.setAttribute('aria-hidden', 'true');
        const title = document.createElement('div');
        title.className = 'title';
        const artist = document.createElement('div');
        artist.className = 'artist';
        titleRow.append(titleLogo, title);
        details.append(titleRow, artist);
        card.append(details);
        return card;
      };

      const updateCard = (card, item, index) => {
        const current = index === 0;
        const playing = current &&
          String(item.status || '').toLowerCase() === 'playing';
        card.classList.toggle('current', current);
        card.classList.toggle('is-playing', playing);
        card.style.setProperty('--index', index);
        card.dataset.trackId = String(item.id || '');

        const details = card.querySelector('.details');
        const title = details.querySelector('.title');
        const artist = details.querySelector('.artist');
        const nextTitle = String(item.title || localizedLabels.untitled);
        const nextArtist = String(item.artist || '');
        if (title.textContent !== nextTitle) title.textContent = nextTitle;
        if (artist.textContent !== nextArtist) artist.textContent = nextArtist;

        let playback = card.querySelector('.playback');
        if (current && !playback) {
          playback = createPlayback();
        } else if (!current && playback) {
          playback.remove();
        }
        if (current && playback) {
          const parent = overlayStyle === 'wave' ? card : details;
          if (playback.parentElement !== parent) parent.append(playback);
        }

        const label = current ? '' : statusLabel(item.status);
        let status = card.querySelector('.status');
        if (label) {
          card.classList.add('has-status');
          if (!status) {
            status = document.createElement('div');
            status.className = 'status';
            card.append(status);
          }
          if (status.textContent !== label) status.textContent = label;
        } else {
          card.classList.remove('has-status');
          if (status) status.remove();
        }

        updateArtwork(card.querySelector('.artwork'), item);
      };''';
}

/// FLIP queue reconciliation and entry/exit motion module.
class LiveOverlayMotionScript {
  const LiveOverlayMotionScript();

  String render(LiveOverlayCssEffects effects) =>
      '''      const keyedItems = items => {
        const counts = new Map();
        return items.map((item, index) => {
          const base = String(item.id || '').trim() || `position-\${index}`;
          const occurrence = counts.get(base) || 0;
          counts.set(base, occurrence + 1);
          return {
            item,
            key: occurrence === 0 ? base : `\${base}::\${occurrence}`
          };
        });
      };

      const clearExitPlacement = card => {
        card.classList.remove('leaving');
        card.removeAttribute('aria-hidden');
        for (const property of [
          'position', 'left', 'top', 'width', 'height', 'minHeight',
          'margin', 'zIndex', 'pointerEvents'
        ]) card.style[property] = '';
      };

      const cancelCardAnimations = card => {
        if (typeof card.getAnimations !== 'function') return;
        card.getAnimations().forEach(animation => animation.cancel());
      };

      const stageExit = (key, card, rect, queueRect) => {
        cardsByKey.delete(key);
        leavingCards.set(key, card);
        const token = Symbol(key);
        card.exitToken = token;
        card.classList.add('leaving');
        card.setAttribute('aria-hidden', 'true');
        Object.assign(card.style, {
          position: 'absolute',
          left: `\${rect.left - queueRect.left}px`,
          top: `\${rect.top - queueRect.top}px`,
          width: `\${rect.width}px`,
          height: `\${rect.height}px`,
          minHeight: '0',
          margin: '0',
          zIndex: '3',
          pointerEvents: 'none'
        });
        const finish = () => {
          if (card.exitToken !== token) return;
          leavingCards.delete(key);
          card.remove();
        };
        if (reducedMotion.matches || !card.animate) {
          finish();
          return;
        }
        const animation = card.animate([
          { opacity: 1, transform: 'translate3d(0, 0, 0) scale(1)' },
          { opacity: 0, transform: 'translate3d(-18px, -12px, 0) scale(.975)' }
        ], {
          duration: ${effects.exitAnimationDurationMs},
          easing: 'cubic-bezier(.4, 0, 1, 1)',
          fill: 'forwards'
        });
        animation.finished.then(finish, finish);
      };

      const animateMove = (card, first, last) => {
        if (reducedMotion.matches || !card.animate) return;
        const deltaX = first.left - last.left;
        const deltaY = first.top - last.top;
        const scaleX = last.width > 0 ? first.width / last.width : 1;
        const scaleY = last.height > 0 ? first.height / last.height : 1;
        if (Math.abs(deltaX) < .5 && Math.abs(deltaY) < .5 &&
            Math.abs(scaleX - 1) < .005 && Math.abs(scaleY - 1) < .005) {
          return;
        }
        card.animate([
          {
            transformOrigin: 'top left',
            transform: `translate3d(\${deltaX}px, \${deltaY}px, 0) ` +
              `scale(\${scaleX}, \${scaleY})`
          },
          { transformOrigin: 'top left', transform: 'none' }
        ], {
          duration: ${effects.moveAnimationDurationMs},
          easing: 'cubic-bezier(.2, .8, .2, 1)'
        });
      };

      const animateEntry = (card, delay) => {
        if (reducedMotion.matches || !card.animate) return;
        card.animate([
          { opacity: 0, transform: 'translate3d(0, 14px, 0) scale(.988)' },
          { opacity: 1, transform: 'translate3d(0, 0, 0) scale(1)' }
        ], {
          duration: ${effects.entryAnimationDurationMs},
          delay,
          easing: 'cubic-bezier(.2, .8, .2, 1)',
          fill: 'backwards'
        });
      };

      const reconcileCards = items => {
        const entries = keyedItems(items);
        const layoutSignature = overlayStyle + '\\u001e' +
          entries.map(entry => entry.key).join('\\u001f');
        const layoutChanged = layoutSignature !== lastLayoutSignature;

        if (!layoutChanged) {
          entries.forEach((entry, index) => {
            const card = cardsByKey.get(entry.key);
            if (card) updateCard(card, entry.item, index);
          });
          return;
        }

        const initialLayout = cardsByKey.size === 0 && leavingCards.size === 0;
        const firstRects = new Map();
        for (const card of cardsByKey.values()) {
          firstRects.set(card, card.getBoundingClientRect());
        }
        const queueRect = queue.getBoundingClientRect();
        for (const card of cardsByKey.values()) {
          cancelCardAnimations(card);
        }

        const nextKeys = new Set(entries.map(entry => entry.key));
        for (const [key, card] of [...cardsByKey]) {
          if (!nextKeys.has(key)) {
            stageExit(key, card, firstRects.get(card), queueRect);
          }
        }

        const newCards = [];
        entries.forEach((entry, index) => {
          let card = cardsByKey.get(entry.key);
          if (!card) {
            card = leavingCards.get(entry.key);
            if (card) {
              const visualRect = card.getBoundingClientRect();
              card.exitToken = null;
              cancelCardAnimations(card);
              leavingCards.delete(entry.key);
              clearExitPlacement(card);
              firstRects.set(card, visualRect);
            } else {
              card = createCard(entry.key);
              newCards.push({ card, index });
            }
            cardsByKey.set(entry.key, card);
          }
          updateCard(card, entry.item, index);
          queue.append(card);
        });

        for (const card of cardsByKey.values()) {
          const first = firstRects.get(card);
          if (first) animateMove(card, first, card.getBoundingClientRect());
        }
        for (const entry of newCards) {
          animateEntry(entry.card, initialLayout ? entry.index * 35 : 70);
        }
        lastLayoutSignature = layoutSignature;
      };''';
}

/// Top-level state renderer and auto-reconnecting WebSocket client.
class LiveOverlaySocketScript {
  const LiveOverlaySocketScript();

  String render({
    required LiveOverlayThemeTokens theme,
    required LiveOverlayBannerLayout layout,
  }) =>
      '''      const render = (state) => {
        updateLocalization(state);
        overlayStyle = state && state.style === 'wave' ? 'wave' : 'classic';
        overlay.dataset.style = overlayStyle;
        const accent = state && state.accent ? state.accent : {};
        document.documentElement.style.setProperty(
          '--accent', cssColor(accent.seed, '${theme.accentColor}'));
        document.documentElement.style.setProperty(
          '--accent-dark', cssColor(accent.dark, '${theme.accentDarkColor}'));

        const items = Array.isArray(state && state.items)
          ? state.items.slice(0, ${layout.maxVisibleItems})
          : [];
        const progress = Math.max(0, Math.min(1, Number(state && state.progress) || 0));
        const durationMs = Math.max(0, Number(state && state.durationMs) || 0);
        const positionMs = Math.max(0, Math.min(
          Number(state && state.positionMs) || 0,
          durationMs > 0 ? durationMs : Number.MAX_SAFE_INTEGER
        ));

        reconcileCards(items);

        const fill = queue.querySelector(
          '.track.current:not(.leaving) .progress > span');
        if (fill) fill.style.width = `\${(progress * 100).toFixed(2)}%`;
        const elapsed = queue.querySelector(
          '.track.current:not(.leaving) .elapsed');
        if (elapsed) elapsed.textContent = formatTime(positionMs);
        const duration = queue.querySelector(
          '.track.current:not(.leaving) .duration');
        if (duration) {
          duration.textContent = durationMs > 0 ? formatTime(durationMs) : '--:--';
        }
      };

      const connect = () => {
        clearTimeout(reconnectTimer);
        const generation = ++socketGeneration;
        const nextSocket = new WebSocket(`\${location.protocol === 'https:' ? 'wss' : 'ws'}://\${location.host}/ws`);
        socket = nextSocket;
        nextSocket.addEventListener('open', () => {
          if (generation === socketGeneration) retry = 0;
        });
        nextSocket.addEventListener('message', event => {
          if (generation !== socketGeneration) return;
          try { render(JSON.parse(event.data)); } catch (_) {}
        });
        nextSocket.addEventListener('close', () => {
          if (generation !== socketGeneration) return;
          const delay = Math.min(5000, 350 * (2 ** Math.min(retry++, 4)));
          reconnectTimer = setTimeout(connect, delay);
        });
        nextSocket.addEventListener('error', () => nextSocket.close());
      };

      connect();''';
}
