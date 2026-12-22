import 'dart:convert';
import 'dart:math';

import 'package:anymex/services/browser/browser_privacy_settings.dart';

/// Builds `atDocumentStart` and on-demand JavaScript shields for AnymeX's
/// built-in Privacy Browser:
///
/// 1. **Cloudflare-Safe Max Privacy Anti-Fingerprinting Shield**:
///    - Canvas 2D / WebGL / AudioContext per-session deterministic noise
///    - WebRTC IP leak neutralization
///    - Global Privacy Control (`navigator.globalPrivacyControl = true`) + DNT
///    - Privacy Sandbox / Topics / FLEDGE / Battery API blocking
///    - Privacy-preserving `<meta name="referrer" content="strict-origin-when-cross-origin">`
///      (trims cross-site referrers to origin only without breaking hotlink-protected media)
///    - Automatically steps back on `challenges.cloudflare.com`, Turnstile,
///      hCaptcha, reCAPTCHA, and `/cdn-cgi/challenge-platform` frames so
///      Cloudflare bypass NEVER breaks!
/// 2. **uBlock Origin Runtime Shield & Live Telemetry**:
///    - Intercepts `navigator.sendBeacon`, `fetch`, `XMLHttpRequest`,
///      `window.open` popunders, and dynamically injected ad `<script>` /
///      `<iframe>` nodes against the active uBlock domain list
///    - Injects cosmetic hiding CSS
///    - Reports blocked items live to Flutter via `AnymeXShield.postMessage(...)`
/// 3. **Interactive uBlock Origin Element Zapper**:
///    - Highlights hovered DOM element with crimson overlay; tap zaps it and
///      sends a reusable `host##selector` rule back to Flutter.
class PrivacyShieldScripts {
  static String buildDocumentStartScript({
    required BrowserPrivacySettings settings,
    required List<String> blockedDomains,
    required List<String> pausedHosts,
    required String globalCosmeticCss,
    int? sessionSeed,
  }) {
    final seed = sessionSeed ?? Random.secure().nextInt(1 << 24);
    final configJson = jsonEncode({
      'ublock': settings.ublockEnabled,
      'cosmetic': settings.cosmeticFiltering,
      'antiFp': settings.antiFingerprinting,
      'blockWebRtc': settings.blockWebRtcLeak,
      'blockPopups': settings.blockPopups,
      'strictReferrer': settings.strictReferrer,
      'oledWeb': settings.pureOledBlack && settings.oledDarkenWebPages,
      'oledExcluded': settings.oledExcludedHosts
          .map(BrowserPrivacySettings.normalizeHost)
          .toList(),
      'seed': seed,
      'paused': pausedHosts.map(BrowserPrivacySettings.normalizeHost).toList(),
      'domains': blockedDomains,
      'css': settings.cosmeticFiltering ? globalCosmeticCss : '',
    });

    return '''
(function() {
  if (window.__anymexPrivacyShieldInstalled) return;
  window.__anymexPrivacyShieldInstalled = true;

  var CFG = $configJson;

  function normHost(h) {
    h = (h || '').toLowerCase();
    return h.indexOf('www.') === 0 ? h.slice(4) : h;
  }

  var pageHost = normHost(location.hostname || '');
  var pagePath = (location.pathname || '').toLowerCase();
  var isChallengeFrame =
    pageHost === 'challenges.cloudflare.com' ||
    pageHost.endsWith('.challenges.cloudflare.com') ||
    pageHost === 'hcaptcha.com' ||
    pageHost.endsWith('.hcaptcha.com') ||
    pageHost === 'recaptcha.net' ||
    pageHost.endsWith('.recaptcha.net') ||
    ((pageHost === 'google.com' || pageHost === 'gstatic.com') && pagePath.indexOf('recaptcha') !== -1) ||
    pagePath.indexOf('/cdn-cgi/challenge-platform') !== -1 ||
    pagePath.indexOf('/cdn-cgi/l/chk_') !== -1;

  var pausedSet = Object.create(null);
  for (var i = 0; i < CFG.paused.length; i++) pausedSet[CFG.paused[i]] = true;
  var isPaused = !!pausedSet[pageHost] || isChallengeFrame;

  var domainSet = Object.create(null);
  for (var j = 0; j < CFG.domains.length; j++) domainSet[CFG.domains[j]] = true;

  function reportBlocked(url, category) {
    try {
      if (window.AnymeXShield && typeof window.AnymeXShield.postMessage === 'function') {
        var host = '';
        try { host = new URL(url, location.href).hostname; } catch (_) {}
        window.AnymeXShield.postMessage(JSON.stringify({
          type: 'blocked',
          url: String(url || '').slice(0, 300),
          host: host,
          category: category || 'tracker'
        }));
      }
    } catch (_) {}
  }

  function isBlockedUrl(rawUrl) {
    if (!CFG.ublock || isPaused || !rawUrl) return false;
    var u;
    try {
      u = new URL(String(rawUrl), location.href);
    } catch (_) {
      return false;
    }
    var h = (u.hostname || '').toLowerCase();
    if (!h) return false;
    if (
      h === 'challenges.cloudflare.com' ||
      h.endsWith('.challenges.cloudflare.com') ||
      h === 'hcaptcha.com' ||
      h.endsWith('.hcaptcha.com') ||
      h === 'recaptcha.net' ||
      h.endsWith('.recaptcha.net') ||
      u.pathname.indexOf('/cdn-cgi/challenge-platform') !== -1
    ) {
      return false;
    }
    if (domainSet[h]) return true;
    var idx = h.indexOf('.');
    while (idx !== -1 && idx + 1 < h.length) {
      h = h.slice(idx + 1);
      if (domainSet[h]) return true;
      idx = h.indexOf('.');
    }
    var full = (u.pathname + u.search).toLowerCase();
    if (
      full.indexOf('/pagead/') !== -1 ||
      full.indexOf('popunder') !== -1 ||
      full.indexOf('adsbygoogle') !== -1 ||
      full.indexOf('fuckadblock') !== -1 ||
      full.indexOf('blockadblock') !== -1
    ) {
      return true;
    }
    return false;
  }

  // 1) Global Privacy Control + Do Not Track + Privacy Sandbox neutralization
  try {
    Object.defineProperty(Navigator.prototype, 'globalPrivacyControl', {
      get: function() { return true; },
      configurable: true
    });
  } catch (_) {}
  try {
    Object.defineProperty(Navigator.prototype, 'doNotTrack', {
      get: function() { return '1'; },
      configurable: true
    });
  } catch (_) {}
  try {
    if (document && typeof document.browsingTopics === 'function') {
      document.browsingTopics = function() { return Promise.resolve([]); };
    }
    if (navigator && typeof navigator.runAdAuction === 'function') {
      navigator.runAdAuction = function() { return Promise.resolve(null); };
    }
    if (navigator && typeof navigator.joinAdInterestGroup === 'function') {
      navigator.joinAdInterestGroup = function() { return Promise.resolve(); };
    }
    if (navigator && typeof navigator.getBattery === 'function' && !isChallengeFrame) {
      navigator.getBattery = function() {
        return Promise.reject(new DOMException('Battery status blocked by privacy shield', 'NotAllowedError'));
      };
    }
  } catch (_) {}

  // 2) Privacy-preserving strict referrer policy (origin-only cross-site, no
  //    HTTPS->HTTP downgrade leaks; keeps hotlink-protected image CDNs working)
  if (CFG.strictReferrer && !isPaused && !isChallengeFrame) {
    try {
      var injectReferrer = function() {
        if (!document.head) return;
        if (!document.querySelector('meta[name="referrer"]')) {
          var m = document.createElement('meta');
          m.name = 'referrer';
          m.content = 'strict-origin-when-cross-origin';
          document.head.appendChild(m);
        }
      };
      if (document.head) injectReferrer();
      else document.addEventListener('DOMContentLoaded', injectReferrer, { once: true });
    } catch (_) {}
  }

  // 3) WebRTC IP leak protection
  if (CFG.blockWebRtc && !isChallengeFrame) {
    try {
      var BlockedRTC = function() {
        reportBlocked('webrtc://local-ip', 'webrtc');
        throw new DOMException('WebRTC blocked for IP privacy', 'NotAllowedError');
      };
      ['RTCPeerConnection', 'webkitRTCPeerConnection', 'mozRTCPeerConnection'].forEach(function(k) {
        if (k in window) {
          try {
            Object.defineProperty(window, k, {
              get: function() { return BlockedRTC; },
              set: function() {},
              configurable: true
            });
          } catch (_) {}
        }
      });
    } catch (_) {}
  }

  // 4) Cloudflare-Safe Anti-Fingerprinting (Canvas / WebGL / Audio noise)
  if (CFG.antiFp && !isPaused && !isChallengeFrame) {
    var seed = CFG.seed || 1337;
    function noiseAt(n) {
      var x = Math.sin(seed + n * 12.9898) * 43758.5453;
      return x - Math.floor(x);
    }

    try {
      var origGetImageData = CanvasRenderingContext2D.prototype.getImageData;
      CanvasRenderingContext2D.prototype.getImageData = function(sx, sy, sw, sh) {
        var img = origGetImageData.apply(this, arguments);
        try {
          var d = img.data;
          var step = Math.max(4, Math.floor(d.length / 64));
          for (var i = 0; i < d.length; i += step) {
            if (d[i] > 0 && d[i] < 255) {
              d[i] = d[i] + (noiseAt(i) > 0.5 ? 1 : -1);
            }
          }
        } catch (_) {}
        return img;
      };
    } catch (_) {}

    try {
      var origToDataURL = HTMLCanvasElement.prototype.toDataURL;
      HTMLCanvasElement.prototype.toDataURL = function() {
        try {
          var ctx = this.getContext && this.getContext('2d');
          if (ctx && this.width > 0 && this.height > 0 && this.width <= 512 && this.height <= 512) {
            var px = origGetImageData.call(ctx, 0, 0, 1, 1);
            if (px && px.data && px.data[3] > 0) {
              px.data[0] = (px.data[0] ^ (seed & 1));
              ctx.putImageData(px, 0, 0);
            }
          }
        } catch (_) {}
        return origToDataURL.apply(this, arguments);
      };
    } catch (_) {}

    try {
      if (window.AudioBuffer && AudioBuffer.prototype.getChannelData) {
        var origChannelData = AudioBuffer.prototype.getChannelData;
        AudioBuffer.prototype.getChannelData = function() {
          var arr = origChannelData.apply(this, arguments);
          try {
            for (var i = 0; i < arr.length; i += 257) {
              arr[i] = arr[i] + (noiseAt(i) - 0.5) * 1e-7;
            }
          } catch (_) {}
          return arr;
        };
      }
    } catch (_) {}

    try {
      var patchWebGL = function(proto) {
        if (!proto || !proto.getParameter) return;
        var origGetParam = proto.getParameter;
        proto.getParameter = function(param) {
          // UNMASKED_VENDOR_WEBGL / UNMASKED_RENDERER_WEBGL
          if (param === 37445) return 'Apple Inc.';
          if (param === 37446) return 'Apple GPU';
          return origGetParam.apply(this, arguments);
        };
      };
      if (window.WebGLRenderingContext) patchWebGL(WebGLRenderingContext.prototype);
      if (window.WebGL2RenderingContext) patchWebGL(WebGL2RenderingContext.prototype);
    } catch (_) {}
  }

  // 5) uBlock Origin Runtime Network, Beacon, & Popunder Shield
  if (CFG.ublock && !isPaused) {
    try {
      var origBeacon = navigator.sendBeacon;
      if (typeof origBeacon === 'function') {
        navigator.sendBeacon = function(url) {
          if (isBlockedUrl(url)) {
            reportBlocked(url, 'beacon');
            return true;
          }
          return origBeacon.apply(this, arguments);
        };
      }
    } catch (_) {}

    try {
      var origFetch = window.fetch;
      if (typeof origFetch === 'function') {
        window.fetch = function(input, init) {
          var targetUrl = typeof input === 'string' ? input : (input && input.url ? input.url : '');
          if (isBlockedUrl(targetUrl)) {
            reportBlocked(targetUrl, 'fetch');
            return Promise.resolve(new Response('', { status: 204, statusText: 'Blocked by uBlock Origin' }));
          }
          return origFetch.apply(this, arguments);
        };
      }
    } catch (_) {}

    try {
      var origXhrOpen = XMLHttpRequest.prototype.open;
      var origXhrSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function(method, url) {
        this.__anymexBlocked = isBlockedUrl(url);
        this.__anymexUrl = url;
        return origXhrOpen.apply(this, arguments);
      };
      XMLHttpRequest.prototype.send = function() {
        if (this.__anymexBlocked) {
          reportBlocked(this.__anymexUrl, 'xhr');
          try { this.abort(); } catch (_) {}
          return;
        }
        return origXhrSend.apply(this, arguments);
      };
    } catch (_) {}

    if (CFG.blockPopups) {
      try {
        var origOpen = window.open;
        window.open = function(url, target, features) {
          if (!url || isBlockedUrl(url)) {
            reportBlocked(url || 'about:blank#popup', 'popup');
            return null;
          }
          var hasActivation = navigator.userActivation ? navigator.userActivation.isActive : true;
          if (!hasActivation) {
            reportBlocked(url, 'popup');
            return null;
          }
          return origOpen.apply(this, arguments);
        };
      } catch (_) {}
    }

    // Observe dynamically inserted ad <script> / <iframe> elements
    try {
      var mo = new MutationObserver(function(mutations) {
        for (var i = 0; i < mutations.length; i++) {
          var added = mutations[i].addedNodes;
          for (var j = 0; j < added.length; j++) {
            var el = added[j];
            if (!el || el.nodeType !== 1) continue;
            var tag = el.tagName;
            if (tag === 'SCRIPT' || tag === 'IFRAME' || tag === 'IMG') {
              var src = el.getAttribute && (el.getAttribute('src') || el.getAttribute('data-src'));
              if (src && isBlockedUrl(src)) {
                reportBlocked(src, tag.toLowerCase());
                try { el.remove(); } catch (_) {}
              }
            }
          }
        }
      });
      var startObserve = function() {
        if (document.documentElement) {
          mo.observe(document.documentElement, { childList: true, subtree: true });
        }
      };
      if (document.documentElement) startObserve();
      else document.addEventListener('DOMContentLoaded', startObserve, { once: true });
    } catch (_) {}

    // Inject global cosmetic CSS immediately
    if (CFG.cosmetic && CFG.css) {
      var injectCss = function() {
        if (document.getElementById('__anymex_ubo_css')) return;
        var st = document.createElement('style');
        st.id = '__anymex_ubo_css';
        st.textContent = CFG.css;
        (document.head || document.documentElement).appendChild(st);
      };
      if (document.head || document.documentElement) injectCss();
      else document.addEventListener('DOMContentLoaded', injectCss, { once: true });
    }
  }

  // 6) Pure OLED Black Web Page Engine (smart luminance adaptation, media-safe, Cloudflare-safe)
  var oledExcludedSet = Object.create(null);
  if (CFG.oledExcluded) {
    for (var oe = 0; oe < CFG.oledExcluded.length; oe++) {
      oledExcludedSet[CFG.oledExcluded[oe]] = true;
    }
  }
  $_oledEngineCoreJs
  if (CFG.oledWeb && !isChallengeFrame && !oledExcludedSet[pageHost]) {
    try { window.__anymexOledEngine.enable(); } catch (_) {}
  }
})();
''';
  }

  static const String _oledEngineCoreJs = r'''
  if (!window.__anymexOledEngine) {
    (function() {
      var STYLE_ID = '__anymex_oled_css';
      var active = false;
      var observer = null;
      var savedStyles = new Map();
      var pending = new Set();
      var rafScheduled = false;

      var BASE_CSS = [
        ':root { color-scheme: dark !important; background-color: #000000 !important; }',
        'html, body { background-color: #000000 !important; color: #e8e8ec !important; }',
        'input:not([type="checkbox"]):not([type="radio"]):not([type="range"]), textarea, select {',
        '  background-color: #0a0a0d !important; color: #f2f2f5 !important;',
        '  border-color: #27272d !important;',
        '}',
        'input::placeholder, textarea::placeholder { color: #7a7a86 !important; }',
        'code, pre, kbd { background-color: #0a0a0d !important; color: #e6e6ec !important; border-color: #1e1e24 !important; }',
        'hr { border-color: #1e1e24 !important; }',
        '::-webkit-scrollbar { background: #000000 !important; width: 10px; height: 10px; }',
        '::-webkit-scrollbar-track { background: #000000 !important; }',
        '::-webkit-scrollbar-thumb { background: #26262c !important; border-radius: 5px; }',
        '::selection { background: #2962ff !important; color: #ffffff !important; }'
      ].join('\n');

      var SKIP_TAGS = {
        IMG: 1, PICTURE: 1, VIDEO: 1, AUDIO: 1, CANVAS: 1, IFRAME: 1,
        OBJECT: 1, EMBED: 1, SOURCE: 1, SCRIPT: 1, STYLE: 1, NOSCRIPT: 1,
        LINK: 1, META: 1, HEAD: 1, TITLE: 1, BR: 1, WBR: 1
      };

      function parseRgba(str) {
        if (!str || str === 'transparent' || str === 'none') return null;
        var m = str.match(/rgba?\(\s*([\d.]+)[,\s]+([\d.]+)[,\s]+([\d.]+)(?:[,/\s]+([\d.]+))?\s*\)/i);
        if (!m) return null;
        var r = parseFloat(m[1]), g = parseFloat(m[2]), b = parseFloat(m[3]);
        var a = m[4] !== undefined ? parseFloat(m[4]) : 1;
        return { r: r, g: g, b: b, a: a };
      }

      function lum(c) {
        return (0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b) / 255;
      }

      function sat(c) {
        return (Math.max(c.r, c.g, c.b) - Math.min(c.r, c.g, c.b)) / 255;
      }

      function remember(el, prop) {
        var rec = savedStyles.get(el);
        if (!rec) {
          rec = Object.create(null);
          savedStyles.set(el, rec);
        }
        if (!(prop in rec)) {
          rec[prop] = [el.style.getPropertyValue(prop), el.style.getPropertyPriority(prop)];
        }
      }

      function setProp(el, prop, val) {
        remember(el, prop);
        el.style.setProperty(prop, val, 'important');
      }

      function isOwnOverlay(el) {
        var id = el.id || '';
        return id.indexOf('__anymex_') === 0;
      }

      function adaptElement(el) {
        if (!active || !el || el.nodeType !== 1) return;
        if (SKIP_TAGS[el.tagName] || isOwnOverlay(el)) return;
        var cs;
        try { cs = window.getComputedStyle(el); } catch (_) { return; }
        if (!cs || cs.display === 'none') return;

        // Preserve elements using decorative/photo background-image
        var bgImg = cs.backgroundImage;
        var hasPhotoBg = bgImg && bgImg !== 'none' && bgImg.indexOf('url(') !== -1;

        var bg = parseRgba(cs.backgroundColor);
        if (bg && bg.a > 0.08 && !hasPhotoBg) {
          var l = lum(bg);
          var s = sat(bg);
          var isSmallAccent = s > 0.32 && el.offsetWidth > 0 && el.offsetWidth < 360 && el.offsetHeight > 0 && el.offsetHeight < 84;
          if (!isSmallAccent) {
            var isElevated = el.tagName === 'DIALOG' || el.tagName === 'BUTTON' ||
              el.tagName === 'INPUT' || el.tagName === 'SELECT' || el.tagName === 'TEXTAREA' ||
              (cs.boxShadow && cs.boxShadow !== 'none') ||
              (el.getAttribute('role') === 'dialog' || el.getAttribute('role') === 'menu');
            if (l > 0.40) {
              setProp(el, 'background-color', isElevated ? '#0c0c0f' : '#000000');
              if (bgImg && bgImg !== 'none' && bgImg.indexOf('gradient') !== -1) {
                setProp(el, 'background-image', 'none');
              }
            } else if (l > 0.018 && s < 0.24) {
              // Deepen existing dark-gray themes (#18181b, #202124, #1f2937) to pure OLED black
              setProp(el, 'background-color', isElevated ? '#09090c' : '#000000');
            }
          }
        }

        // Adapt dark text on light sites so it stays sharp and readable on #000000
        var fg = parseRgba(cs.color);
        if (fg && fg.a > 0.1) {
          var fl = lum(fg);
          var fs = sat(fg);
          if (fl < 0.46) {
            if (el.tagName === 'A' || (fg.b > fg.r + 32 && fg.b > fg.g + 12)) {
              setProp(el, 'color', '#7cb7ff');
            } else if (fs < 0.28) {
              setProp(el, 'color', fl < 0.25 ? '#e8e8ec' : '#a8a8b4');
            } else {
              // Lift dark colored text gently while keeping hue
              var r = Math.min(255, Math.round(fg.r + (255 - fg.r) * 0.55));
              var g = Math.min(255, Math.round(fg.g + (255 - fg.g) * 0.55));
              var b = Math.min(255, Math.round(fg.b + (255 - fg.b) * 0.55));
              setProp(el, 'color', 'rgb(' + r + ',' + g + ',' + b + ')');
            }
          }
        }

        // Soften bright borders
        var bc = parseRgba(cs.borderTopColor);
        if (bc && bc.a > 0.1 && lum(bc) > 0.55 && sat(bc) < 0.25) {
          setProp(el, 'border-color', '#1f1f26');
        }

        // Brighten pure-black small monochrome SVG icons
        if (el.tagName === 'SVG' || el.tagName === 'svg') {
          var w = el.clientWidth || 0, h = el.clientHeight || 0;
          if (w > 0 && w <= 44 && h > 0 && h <= 44) {
            var fill = parseRgba(cs.fill);
            if (fill && fill.a > 0.2 && lum(fill) < 0.22 && sat(fill) < 0.2) {
              setProp(el, 'fill', '#e4e4ea');
            }
          }
        }
      }

      function flushPending() {
        rafScheduled = false;
        if (!active) { pending.clear(); return; }
        var budget = 320;
        var iter = pending.values();
        while (budget > 0) {
          var next = iter.next();
          if (next.done) break;
          var node = next.value;
          pending.delete(node);
          adaptElement(node);
          budget--;
        }
        if (pending.size > 0 && active) {
          rafScheduled = true;
          requestAnimationFrame(flushPending);
        }
      }

      function queueTree(root) {
        if (!active || !root) return;
        if (root.nodeType === 1) pending.add(root);
        if (root.querySelectorAll) {
          var all = root.querySelectorAll('*');
          for (var i = 0; i < all.length; i++) {
            if (!SKIP_TAGS[all[i].tagName]) pending.add(all[i]);
          }
        }
        if (!rafScheduled && pending.size > 0) {
          rafScheduled = true;
          requestAnimationFrame(flushPending);
        }
      }

      function injectBaseStyle() {
        var st = document.getElementById(STYLE_ID);
        if (!st) {
          st = document.createElement('style');
          st.id = STYLE_ID;
          (document.head || document.documentElement).appendChild(st);
        }
        st.textContent = BASE_CSS;
      }

      function startObserver() {
        if (observer || !document.documentElement) return;
        observer = new MutationObserver(function(mutations) {
          if (!active) return;
          for (var i = 0; i < mutations.length; i++) {
            var added = mutations[i].addedNodes;
            for (var j = 0; j < added.length; j++) {
              if (added[j] && added[j].nodeType === 1) {
                queueTree(added[j]);
              }
            }
          }
        });
        observer.observe(document.documentElement, { childList: true, subtree: true });
      }

      window.__anymexOledEngine = {
        enable: function() {
          if (active) return;
          active = true;
          var run = function() {
            if (!active) return;
            injectBaseStyle();
            if (document.body) queueTree(document.body);
            startObserver();
          };
          if (document.head || document.documentElement) injectBaseStyle();
          if (document.readyState === 'loading') {
            document.addEventListener('DOMContentLoaded', run, { once: true });
          } else {
            run();
          }
        },
        disable: function() {
          active = false;
          pending.clear();
          if (observer) {
            try { observer.disconnect(); } catch (_) {}
            observer = null;
          }
          var st = document.getElementById(STYLE_ID);
          if (st) {
            try { st.remove(); } catch (_) {}
          }
          savedStyles.forEach(function(rec, el) {
            try {
              for (var prop in rec) {
                var orig = rec[prop];
                if (orig[0]) el.style.setProperty(prop, orig[0], orig[1]);
                else el.style.removeProperty(prop);
              }
            } catch (_) {}
          });
          savedStyles.clear();
        }
      };
    })();
  }
''';

  /// Live-toggles Pure OLED Black web-page adaptation on an already-loaded
  /// page without reloading.
  static String buildOledBlackToggleScript(bool enabled) {
    final call = enabled
        ? 'if (window.__anymexOledEngine) window.__anymexOledEngine.enable();'
        : 'if (window.__anymexOledEngine) window.__anymexOledEngine.disable();';
    return '''
(function() {
  var h = (location.hostname || '').toLowerCase();
  var p = (location.pathname || '').toLowerCase();
  var isChallenge =
    h === 'challenges.cloudflare.com' ||
    h.endsWith('.challenges.cloudflare.com') ||
    h === 'hcaptcha.com' ||
    h.endsWith('.hcaptcha.com') ||
    h === 'recaptcha.net' ||
    h.endsWith('.recaptcha.net') ||
    p.indexOf('/cdn-cgi/challenge-platform') !== -1 ||
    p.indexOf('/cdn-cgi/l/chk_') !== -1;
  if (isChallenge) return;
  $_oledEngineCoreJs
  $call
})();
''';
  }

  /// Injects additional host-specific cosmetic CSS rules after navigation.
  static String buildHostCosmeticScript(String css) {
    final encodedCss = jsonEncode(css);
    return '''
(function() {
  var css = $encodedCss;
  if (!css) return;
  var existing = document.getElementById('__anymex_ubo_host_css');
  if (!existing) {
    existing = document.createElement('style');
    existing.id = '__anymex_ubo_host_css';
    (document.head || document.documentElement).appendChild(existing);
  }
  existing.textContent = css;
})();
''';
  }

  /// Activates interactive uBlock Origin Element Zapper mode in the current tab.
  static const String elementZapperStartScript = r'''
(function() {
  if (window.__anymexZapperActive) return;
  window.__anymexZapperActive = true;

  var overlay = document.createElement('div');
  overlay.id = '__anymex_zapper_overlay';
  overlay.style.cssText = 'position:fixed;pointer-events:none;z-index:2147483647;border:2px dashed #e53935;background:rgba(229,57,53,0.18);border-radius:4px;transition:all 40ms ease;display:none;';
  document.documentElement.appendChild(overlay);

  var banner = document.createElement('div');
  banner.id = '__anymex_zapper_banner';
  banner.textContent = 'uBlock Element Zapper: Click any element to hide it · Press Esc to exit';
  banner.style.cssText = 'position:fixed;top:10px;left:50%;transform:translateX(-50%);z-index:2147483647;background:#1b1b1f;color:#fff;padding:8px 14px;border-radius:999px;font:600 12px -apple-system,BlinkMacSystemFont,sans-serif;box-shadow:0 6px 20px rgba(0,0,0,0.4);border:1px solid rgba(229,57,53,0.7);pointer-events:none;';
  document.documentElement.appendChild(banner);

  var lastEl = null;

  function cssPath(el) {
    if (!el || el.nodeType !== 1) return '';
    if (el.id && /^[A-Za-z_][A-Za-z0-9_-]*$/.test(el.id)) {
      return '#' + el.id;
    }
    var tag = el.tagName.toLowerCase();
    if (el.classList && el.classList.length > 0) {
      var cls = [];
      for (var i = 0; i < el.classList.length && cls.length < 2; i++) {
        var c = el.classList[i];
        if (/^[A-Za-z_][A-Za-z0-9_-]*$/.test(c)) cls.push('.' + c);
      }
      if (cls.length > 0) return tag + cls.join('');
    }
    return tag;
  }

  function cleanup() {
    window.__anymexZapperActive = false;
    document.removeEventListener('mousemove', onMove, true);
    document.removeEventListener('click', onClick, true);
    document.removeEventListener('keydown', onKey, true);
    try { overlay.remove(); } catch (_) {}
    try { banner.remove(); } catch (_) {}
    try {
      if (window.AnymeXShield) {
        window.AnymeXShield.postMessage(JSON.stringify({ type: 'zapper_ended' }));
      }
    } catch (_) {}
  }

  function onMove(e) {
    var target = e.target;
    if (!target || target === overlay || target === banner || target === document.body || target === document.documentElement) {
      overlay.style.display = 'none';
      lastEl = null;
      return;
    }
    lastEl = target;
    var r = target.getBoundingClientRect();
    overlay.style.display = 'block';
    overlay.style.left = r.left + 'px';
    overlay.style.top = r.top + 'px';
    overlay.style.width = r.width + 'px';
    overlay.style.height = r.height + 'px';
  }

  function onClick(e) {
    e.preventDefault();
    e.stopPropagation();
    e.stopImmediatePropagation();
    var target = lastEl || e.target;
    if (target && target !== document.body && target !== document.documentElement) {
      var sel = cssPath(target);
      target.style.setProperty('display', 'none', 'important');
      try {
        if (window.AnymeXShield) {
          window.AnymeXShield.postMessage(JSON.stringify({
            type: 'zapped',
            host: location.hostname,
            selector: sel
          }));
        }
      } catch (_) {}
    }
    cleanup();
    return false;
  }

  function onKey(e) {
    if (e.key === 'Escape') {
      e.preventDefault();
      cleanup();
    }
  }

  window.__anymexStopZapper = cleanup;
  document.addEventListener('mousemove', onMove, true);
  document.addEventListener('click', onClick, true);
  document.addEventListener('keydown', onKey, true);
})();
''';

  static const String elementZapperStopScript = r'''
(function() {
  if (typeof window.__anymexStopZapper === 'function') {
    window.__anymexStopZapper();
  }
})();
''';
}
