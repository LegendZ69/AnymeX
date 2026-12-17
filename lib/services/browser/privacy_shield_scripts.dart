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
///    - Strict `<meta name="referrer" content="no-referrer">`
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

  // 2) Strict no-referrer meta injection
  if (CFG.strictReferrer && !isChallengeFrame) {
    try {
      var injectReferrer = function() {
        if (!document.head) return;
        if (!document.querySelector('meta[name="referrer"]')) {
          var m = document.createElement('meta');
          m.name = 'referrer';
          m.content = 'no-referrer';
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
