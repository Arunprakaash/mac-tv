/// Directional navigation for desktop sites playing in the built-in TV browser.
enum SpatialNav {
    static let script = #"""
    (() => {
      if (window.__couchNav) return;

      const ACTION = 'a[href], button, input:not([type="hidden"]), select, textarea, summary, '
        + '[contenteditable]:not([contenteditable="false"]), '
        + '[role="button"], [role="link"], [role="tab"], [role^="menuitem"], [role="option"], [role="switch"], [role="checkbox"], [role="radio"], [role="slider"]';
      const EXTRA = '[tabindex], [onclick], [aria-label], [title], svg, img';
      const CANDIDATE = ACTION + ', ' + EXTRA;
      const BLOCKED = ':disabled, [aria-disabled="true"], [inert], [hidden], [aria-hidden="true"]';
      const TEXT = 'textarea, input:not([type]), input:is([type=text],[type=search],[type=url],[type=email],[type=tel],[type=password],[type=number])';
      const DIRS = { ArrowUp: 'up', ArrowDown: 'down', ArrowLeft: 'left', ArrowRight: 'right' };
      const OVERFLOW = /^(auto|scroll|overlay)$/;
      const CLIPS = /^(auto|scroll|overlay|hidden|clip)$/;
      const reduceMotion = matchMedia('(prefers-reduced-motion: reduce)');
      let current = null;
      let lastPointerTarget = null;
      let lastPageFocus = null;
      let lastRect = null;
      let ring = null;
      let frame = 0;

      const box = (left, top, right, bottom) => ({ left, top, right, bottom,
        width: right - left, height: bottom - top, x: (left + right) / 2, y: (top + bottom) / 2 });
      const viewport = () => box(0, 0, innerWidth, innerHeight);
      const isEditor = el => el?.isContentEditable || el?.matches(TEXT);
      const fullscreen = () => document.fullscreenElement || document.webkitFullscreenElement;
      // A watch page whose video fills the window without the full-screen API: the arrows belong to
      // the player (Netflix and Prime seek with them).
      const videoFillsScreen = () => [...document.querySelectorAll('video')].some(v => {
        const r = v.getBoundingClientRect();
        return r.width * r.height > innerWidth * innerHeight * 0.85;
      });

      function visibleBox(el, style) {
        const r = el.getBoundingClientRect();
        let left = Math.max(r.left, 0), top = Math.max(r.top, 0);
        let right = Math.min(r.right, innerWidth), bottom = Math.min(r.bottom, innerHeight);
        for (let item = el; item; item = item.parentElement) {
          if (right - left < 4 || bottom - top < 4) return null;
          const css = style(item);
          if (css.visibility !== 'visible' || Number(css.opacity) <= 0.05) return null;
          if (item === el || item === document.body || item === document.documentElement) continue;
          if (!CLIPS.test(css.overflowX) && !CLIPS.test(css.overflowY)) continue;
          const b = item.getBoundingClientRect();
          if (CLIPS.test(css.overflowX)) {
            left = Math.max(left, b.left + item.clientLeft);
            right = Math.min(right, b.left + item.clientLeft + item.clientWidth);
          }
          if (CLIPS.test(css.overflowY)) {
            top = Math.max(top, b.top + item.clientTop);
            bottom = Math.min(bottom, b.top + item.clientTop + item.clientHeight);
          }
        }
        return box(left, top, right, bottom);
      }

      function hit(el, r) {
        // A partially covered control still works when one of its visible points can be hit.
        return [[0.5, 0.5], [0.2, 0.5], [0.8, 0.5], [0.5, 0.2], [0.5, 0.8]].some(([x, y]) => {
          const top = document.elementFromPoint(r.left + r.width * x, r.top + r.height * y);
          return top && el.contains(top);
        });
      }

      function modalScope() {
        const dialogs = document.querySelectorAll('dialog:modal, [role="dialog"][aria-modal="true"], [role="alertdialog"][aria-modal="true"]');
        return Array.from(dialogs).findLast(el => {
          const r = visibleBox(el, getComputedStyle);
          return r && hit(el, r);
        }) || document;
      }

      function actionFor(el, style) {
        // Desktop sites often render custom icon controls with a delegated click handler.
        for (let item = el; item && item !== document.body; item = item.parentElement) {
          if (item.matches(ACTION)) return item;
          if (typeof item.onclick === 'function' || item.hasAttribute('onclick')) return item;
          if (item.tabIndex >= 0 && item.hasAttribute('tabindex')) return item;
          if (style(item).cursor !== 'pointer') break;
          if (!item.parentElement || style(item.parentElement).cursor !== 'pointer') return item;
        }
        return null;
      }

      function candidates(scope) {
        const styles = new Map();
        const style = el => {
          if (!styles.has(el)) styles.set(el, getComputedStyle(el));
          return styles.get(el);
        };
        const seen = new Set();
        const items = [];
        for (const node of scope.querySelectorAll(CANDIDATE)) {
          const el = actionFor(node, style);
          if (!el || seen.has(el) || !scope.contains(el)) continue;
          seen.add(el);
          if (el.closest(BLOCKED) || style(el).pointerEvents === 'none') continue;
          const strong = el.matches(ACTION);
          if (!strong && el.querySelector(ACTION)) continue;
          const raw = el.getBoundingClientRect();
          if (raw.width * raw.height > innerWidth * innerHeight * (strong ? 0.65 : 0.25)) continue;
          if (!strong && raw.width > innerWidth * 0.85 && raw.height > innerHeight * 0.2) continue;
          const r = visibleBox(el, style);
          if (!r || r.width < 8 || r.height < 8 || !hit(el, r)) continue;
          items.push({ el, r, strong });
        }
        return items;
      }

      function draw() {
        frame = 0;
        if (!current || !current.isConnected || document.hidden || fullscreen()) {
          if (ring) ring.style.opacity = '0';
          return;
        }
        const r = visibleBox(current, getComputedStyle);
        if (r && hit(current, r)) {
          lastRect = r;
          if (!ring) {
            ring = document.createElement('div');
            ring.setAttribute('aria-hidden', 'true');
            ring.style.cssText = 'position:fixed;left:0;top:0;z-index:2147483647;pointer-events:none;box-sizing:border-box;'
              + 'border:3px solid #0A84FF;box-shadow:0 0 0 3px rgba(10,132,255,.28);opacity:0';
          }
          const parent = current.closest('dialog:modal') || document.body;
          if (parent && ring.parentElement !== parent) parent.append(ring);
          const transform = `translate(${r.left - 4}px, ${r.top - 4}px)`;
          if (ring.style.transform !== transform) ring.style.transform = transform;
          const width = `${r.width + 8}px`, height = `${r.height + 8}px`;
          if (ring.style.width !== width) ring.style.width = width;
          if (ring.style.height !== height) ring.style.height = height;
          const radius = `${Math.min(16, Math.max(7, (parseFloat(getComputedStyle(current).borderTopLeftRadius) || 0) + 4))}px`;
          if (ring.style.borderRadius !== radius) ring.style.borderRadius = radius;
          ring.style.opacity = '1';
        } else if (ring) {
          ring.style.opacity = '0';
        }
        frame = requestAnimationFrame(draw);
      }

      function focusOn(item, restore = false) {
        current = item.el;
        lastRect = item.r;
        // Text fields start editing on OK; moving past the search bar should leave the arrows free.
        if (!isEditor(current)) {
          current.focus?.({ preventScroll: true, focusVisible: false });
          if (document.activeElement !== current && !current.contains(document.activeElement)) {
            document.activeElement?.blur?.();
          }
        }
        if (ring) ring.style.transition = !restore && !reduceMotion.matches
          ? 'transform .16s ease-out, width .16s ease-out, height .16s ease-out, border-radius .16s ease-out' : 'none';
        if (!frame) draw();
      }

      function scrollContainer(el, horizontal, scope) {
        for (let item = el; item && item !== document.body && item !== document.documentElement; item = item.parentElement) {
          const css = getComputedStyle(item);
          if (horizontal ? OVERFLOW.test(css.overflowX) && item.scrollWidth > item.clientWidth + 1
                         : OVERFLOW.test(css.overflowY) && item.scrollHeight > item.clientHeight + 1) return item;
          if (item === scope) break;
        }
        return scope === document ? document.scrollingElement : null;
      }

      function scroll(container, horizontal, sign) {
        if (!container) return false;
        const offset = horizontal ? container.scrollLeft : container.scrollTop;
        const length = horizontal ? container.clientWidth : container.clientHeight;
        const max = (horizontal ? container.scrollWidth : container.scrollHeight) - length;
        const rtl = horizontal && getComputedStyle(container).direction === 'rtl';
        const remaining = sign > 0 ? (rtl ? -offset : max - offset) : (rtl ? max + offset : offset);
        if (remaining <= 1) return false;
        const distance = sign * length * 0.70;
        if (ring) ring.style.transition = 'none';
        container.scrollBy({ left: horizontal ? distance : 0, top: horizontal ? 0 : distance,
          behavior: reduceMotion.matches ? 'instant' : 'smooth' });
        return true;
      }

      function closest(items, origin, horizontal, sign) {
        const a = origin.r;
        let best = null, bestScore = Infinity;
        for (const item of items) {
          if (item === origin || item.el.contains(origin.el) || origin.el.contains(item.el)) continue;
          const b = item.r;
          const progress = sign * (horizontal ? b.x - a.x : b.y - a.y);
          const edge = horizontal
            ? (sign > 0 ? b.left - a.right : a.left - b.right)
            : (sign > 0 ? b.top - a.bottom : a.top - b.bottom);
          const cross = horizontal ? Math.abs(b.y - a.y) : Math.abs(b.x - a.x);
          const crossGap = horizontal ? Math.max(b.top - a.bottom, a.top - b.bottom, 0)
                                      : Math.max(b.left - a.right, a.left - b.right, 0);
          if (progress < 5 || (edge < -5 && progress < cross / 2)) continue;
          // Keep small text links reachable, but prefer a nearby full-size destination
          // when both lie along the same edge of a wide card.
          const smallTarget = Math.max(0, 28 - Math.min(b.width, b.height)) * 2;
          const score = Math.max(0, edge) + progress * 0.14 + cross * 0.45 + crossGap * 2
            + smallTarget + (crossGap ? 24 : 0) + (item.strong ? 0 : 12);
          if (score < bestScore) { bestScore = score; best = item; }
        }
        return best;
      }

      function move(dir) {
        const scope = modalScope();
        const items = candidates(scope);
        const horizontal = dir === 'left' || dir === 'right';
        const sign = dir === 'right' || dir === 'down' ? 1 : -1;
        const origin = items.find(item => item.el === current)
          || items.find(item => item.el === document.activeElement);
        if (origin) {
          const panel = scrollContainer(origin.el, horizontal, scope);
          if (panel && panel !== document.scrollingElement) {
            const neighbor = closest(items.filter(item => panel.contains(item.el)), origin, horizontal, sign);
            if (neighbor) { focusOn(neighbor); return true; }
            if (scroll(panel, horizontal, sign)) return true;
          }
          const neighbor = closest(items, origin, horizontal, sign);
          if (neighbor) { focusOn(neighbor); return true; }
          return scroll(panel || scrollContainer(origin.el, horizontal, scope), horizontal, sign);
        }
        if (items.length) {
          const content = items.filter(item => item.el.closest('main, [role="main"]'));
          const pool = content.length ? content : items;
          const anchor = lastRect;
          const distance = ({ r }) => anchor ? Math.hypot(r.x - anchor.x, r.y - anchor.y) : r.top + r.left * 0.05;
          focusOn(pool.reduce((a, b) => distance(a) <= distance(b) ? a : b));
          return true;
        }
        const center = viewport();
        const under = scope === document ? document.elementFromPoint(center.x, center.y) : scope;
        return scroll(scrollContainer(under, horizontal, scope), horizontal, sign);
      }

      window.__couchNav = {
        restore() {
          const target = current || lastPointerTarget || lastPageFocus;
          if (!target?.isConnected) return;
          const item = candidates(modalScope()).find(item => item.el === target);
          if (item) focusOn(item, true);
        }
      };

      window.addEventListener('keydown', e => {
        if (e.defaultPrevented || e.isComposing || e.metaKey || e.ctrlKey || e.altKey) return;
        const dir = DIRS[e.key];
        if ((!dir && e.key !== 'Enter') || fullscreen() || videoFillsScreen()) return;
        // In a text field, Left/Right/Enter are the field's; Up/Down move out of it (to search results).
        if (isEditor(document.activeElement) && dir !== 'up' && dir !== 'down') return;
        if (dir) {
          if (move(dir)) {
            e.preventDefault();
            e.stopImmediatePropagation();
          }
          return;
        }
        if (!current || !modalScope().contains(current) || current.closest(BLOCKED)) return;
        const r = visibleBox(current, getComputedStyle);
        if (!r || !hit(current, r)) return;
        if (document.activeElement === current && current.matches('a[href], button, input, select, summary')) return;
        e.preventDefault();
        if (e.repeat) return;
        e.stopImmediatePropagation();
        if (isEditor(current)) current.focus();
        else if (typeof current.click === 'function') current.click();
        else current.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, composed: true }));
      });
      document.addEventListener('focusin', e => {
        if (e.target instanceof Element && e.target !== document.body) lastPageFocus = e.target;
      });
      window.addEventListener('pointerdown', e => {
        if (e.target instanceof Element) {
          lastPointerTarget = e.target.closest(ACTION) || actionFor(e.target, getComputedStyle);
        }
        current = null;
        lastRect = null;
        if (ring) ring.style.opacity = '0';
      }, true);
      document.addEventListener('visibilitychange', () => { if (!document.hidden && current && !frame) draw(); });
      document.addEventListener('fullscreenchange', () => { if (!fullscreen() && current && !frame) draw(); });
    })();
    """#
}
