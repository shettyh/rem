(() => {
  const liveStatus = document.querySelector('[data-live-status]');

  function announce(message) {
    if (!liveStatus) return;
    liveStatus.textContent = '';
    requestAnimationFrame(() => {
      liveStatus.textContent = message;
    });
  }

  function bindTablistKeyboard(tabs, onSelect) {
    if (!tabs.length) return;
    tabs.forEach((tab, idx) => {
      tab.addEventListener('keydown', (event) => {
        let next = null;
        if (event.key === 'ArrowRight') next = (idx + 1) % tabs.length;
        else if (event.key === 'ArrowLeft') next = (idx - 1 + tabs.length) % tabs.length;
        else if (event.key === 'Home') next = 0;
        else if (event.key === 'End') next = tabs.length - 1;
        if (next === null) return;
        event.preventDefault();
        onSelect(next, true);
      });
    });
  }

  // Interactive Agent Skill + CLI scenario tabs
  const agentRoot = document.querySelector('[data-agent-tabs]');
  if (agentRoot) {
    const agentTabs = Array.from(agentRoot.querySelectorAll('[data-agent-tab]'));
    const agentPanels = Array.from(agentRoot.querySelectorAll('[data-agent-panel]'));

    function activateAgentTab(index, moveFocus = false) {
      agentTabs.forEach((tab, idx) => {
        const active = idx === index;
        tab.classList.toggle('is-active', active);
        tab.setAttribute('aria-selected', String(active));
        tab.setAttribute('tabindex', active ? '0' : '-1');
      });
      agentPanels.forEach((panel, idx) => {
        const active = idx === index;
        panel.classList.toggle('is-active', active);
        panel.hidden = !active;
      });
      if (moveFocus && agentTabs[index]) {
        agentTabs[index].focus();
      }
    }

    agentTabs.forEach((tab, idx) => {
      tab.addEventListener('click', () => activateAgentTab(idx));
    });
    bindTablistKeyboard(agentTabs, activateAgentTab);
  }

  // Platform Download Hub (auto-detect OS + resolve latest GitHub release binaries)
  const downloadHub = document.querySelector('[data-download-hub]');
  if (downloadHub) {
    const platformTabs = Array.from(downloadHub.querySelectorAll('[data-platform-tab]'));
    const platformPanels = Array.from(downloadHub.querySelectorAll('[data-platform-panel]'));
    const versionBadge = document.querySelector('[data-release-version]');

    function activatePlatform(platform, moveFocus = false) {
      let activeTab = null;
      platformTabs.forEach((tab) => {
        const active = tab.dataset.platformTab === platform;
        if (active) activeTab = tab;
        tab.classList.toggle('is-active', active);
        tab.setAttribute('aria-selected', String(active));
        tab.setAttribute('tabindex', active ? '0' : '-1');
      });
      if (!activeTab) return;
      platformPanels.forEach((panel) => {
        const active = panel.dataset.platformPanel === platform;
        panel.classList.toggle('is-active', active);
        panel.hidden = !active;
      });
      if (moveFocus) {
        activeTab.focus();
      }
    }

    platformTabs.forEach((tab) => {
      tab.addEventListener('click', () => {
        const platform = tab.dataset.platformTab;
        if (platform) activatePlatform(platform);
      });
    });

    bindTablistKeyboard(platformTabs, (idx, moveFocus) => {
      const platform = platformTabs[idx] && platformTabs[idx].dataset.platformTab;
      if (platform) activatePlatform(platform, moveFocus);
    });

    function detectPlatform() {
      const ua = navigator.userAgent || '';
      const uaPlatform = (navigator.userAgentData && navigator.userAgentData.platform) || navigator.platform || '';
      if (/Android/i.test(uaPlatform) || /Android/i.test(ua)) {
        return 'android';
      }
      if (/iPhone|iPad|iPod/i.test(ua) || (uaPlatform === 'MacIntel' && navigator.maxTouchPoints > 1)) {
        return 'ios';
      }
      if (/Win/i.test(uaPlatform) || /Windows/i.test(ua)) {
        return 'windows';
      }
      if (/Linux/i.test(uaPlatform) || /Linux/i.test(ua)) {
        return 'linux';
      }
      return 'macos';
    }

    activatePlatform(detectPlatform());

    function isSafeReleaseAssetUrl(raw) {
      if (typeof raw !== 'string') return false;
      try {
        const parsed = new URL(raw);
        return (
          parsed.protocol === 'https:' &&
          parsed.hostname === 'github.com' &&
          parsed.pathname.startsWith('/shettyh/rem/releases/download/')
        );
      } catch {
        return false;
      }
    }

    function formatBytes(bytes) {
      if (typeof bytes !== 'number' || !Number.isFinite(bytes) || bytes <= 0) return '';
      const mb = bytes / (1024 * 1024);
      return mb >= 10 ? `${mb.toFixed(0)} MB` : `${mb.toFixed(1)} MB`;
    }

    const ASSET_MATCHERS = [
      { key: 'macos-arm', pattern: /_aarch64\.dmg$/i, label: 'Apple Silicon · .dmg' },
      { key: 'macos-intel', pattern: /_x64\.dmg$/i, label: 'Intel · .dmg' },
      { key: 'win-exe', pattern: /_x64-setup\.exe$/i, label: '64-bit · .exe' },
      { key: 'win-msi', pattern: /_x64_.*\.msi$/i, label: '64-bit · .msi' },
      { key: 'linux-appimage', pattern: /\.AppImage$/i, label: '64-bit · .AppImage' },
      { key: 'linux-deb', pattern: /\.deb$/i, label: '64-bit · .deb' },
      { key: 'linux-rpm', pattern: /\.rpm$/i, label: '64-bit · .rpm' },
    ];

    const SAFE_TAG_RE = /^v?\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?$/;

    function applyReleaseData(release) {
      if (!release || !Array.isArray(release.assets)) return;
      const tag = typeof release.tag_name === 'string' && SAFE_TAG_RE.test(release.tag_name) ? release.tag_name : '';
      if (versionBadge && tag) {
        versionBadge.textContent = `Latest release · ${tag}`;
      }

      ASSET_MATCHERS.forEach(({ key, pattern, label }) => {
        const asset = release.assets.find(
          (item) => item && typeof item.name === 'string' && pattern.test(item.name) && !item.name.endsWith('.sig'),
        );
        if (!asset || !isSafeReleaseAssetUrl(asset.browser_download_url)) return;
        const link = downloadHub.querySelector(`[data-asset-key="${key}"]`);
        if (link) {
          link.setAttribute('href', asset.browser_download_url);
        }
        const meta = downloadHub.querySelector(`[data-asset-meta="${key}"]`);
        if (meta) {
          const size = formatBytes(asset.size);
          meta.textContent = size ? `${label} · ${size}` : label;
        }
      });
    }

    const CACHE_KEY = 'rem_latest_release_v1';
    const CACHE_TTL_MS = 15 * 60 * 1000;

    async function loadLatestRelease() {
      try {
        const cachedRaw = sessionStorage.getItem(CACHE_KEY);
        if (cachedRaw) {
          const cached = JSON.parse(cachedRaw);
          const age = cached && typeof cached.savedAt === 'number' ? Date.now() - cached.savedAt : -1;
          if (age >= 0 && age < CACHE_TTL_MS && cached.data) {
            applyReleaseData(cached.data);
            return;
          }
        }
      } catch {
        // Ignore storage errors (private browsing / disabled storage)
      }

      try {
        const response = await fetch('https://api.github.com/repos/shettyh/rem/releases/latest', {
          headers: { Accept: 'application/vnd.github+json' },
        });
        if (!response.ok) return;
        const data = await response.json();
        applyReleaseData(data);
        try {
          sessionStorage.setItem(CACHE_KEY, JSON.stringify({ savedAt: Date.now(), data }));
        } catch {
          // Ignore storage quota errors
        }
      } catch {
        // Fall back silently to GitHub Releases link already in the HTML
      }
    }

    loadLatestRelease();
  }

  // Copy-to-clipboard buttons for CLI & skill commands
  document.querySelectorAll('[data-copy]').forEach((btn) => {
    let resetTimer;
    btn.addEventListener('click', async () => {
      const text = btn.getAttribute('data-copy');
      if (!text) return;
      try {
        await navigator.clipboard.writeText(text);
        btn.textContent = 'Copied';
        btn.classList.add('is-copied');
        announce('Command copied to clipboard.');
      } catch {
        btn.textContent = 'Failed';
        announce('Could not copy command to clipboard.');
      }
      clearTimeout(resetTimer);
      resetTimer = setTimeout(() => {
        btn.textContent = 'Copy';
        btn.classList.remove('is-copied');
      }, 1800);
    });
  });

  // Interactive Desktop + iPhone Slide Showcase
  const deck = document.querySelector('[data-showcase]');
  if (!deck) return;

  const slides = Array.from(deck.querySelectorAll('[data-slide-panel]'));
  const tabs = Array.from(document.querySelectorAll('.slide-tab[data-slide]'));
  const dots = Array.from(deck.querySelectorAll('.slide-dot[data-slide]'));
  const prevBtn = document.querySelector('[data-slide-prev]');
  const nextBtn = document.querySelector('[data-slide-next]');
  const counterEl = document.querySelector('[data-slide-current]');
  const surfaceBtns = Array.from(deck.querySelectorAll('[data-surface]'));
  const phoneButtons = Array.from(deck.querySelectorAll('[data-phone-spotlight]'));
  const spotlightHintEl = deck.querySelector('[data-spotlight-hint]');

  let current = 0;
  const total = slides.length;

  deck.setAttribute('data-mobile-surface', 'desktop');

  function syncSlideLabels(slideEl) {
    if (!slideEl) return;
    const primaryLabel = slideEl.dataset.primaryLabel || 'Desktop';
    const secondaryLabel = slideEl.dataset.secondaryLabel || 'iPhone';
    surfaceBtns.forEach((btn) => {
      if (btn.dataset.surface === 'desktop') btn.textContent = primaryLabel;
      else if (btn.dataset.surface === 'phone') btn.textContent = secondaryLabel;
    });
    if (spotlightHintEl) {
      spotlightHintEl.textContent = `Click the ${secondaryLabel} to spotlight`;
    }
  }

  syncSlideLabels(slides[0]);

  function clearSpotlights() {
    deck.querySelectorAll('.slide-stage.is-phone-spotlight').forEach((stage) => {
      stage.classList.remove('is-phone-spotlight');
    });
    phoneButtons.forEach((btn) => btn.setAttribute('aria-pressed', 'false'));
  }

  function goTo(nextIndex, direction, moveFocus = false) {
    const target = ((nextIndex % total) + total) % total;
    if (target === current) {
      if (moveFocus && tabs[target]) tabs[target].focus();
      return;
    }

    const dir = direction ?? (target > current ? 1 : -1);
    const prevSlide = slides[current];
    const nextSlide = slides[target];

    clearSpotlights();

    // Position outgoing slide opposite to travel direction and incoming from travel direction
    prevSlide.style.setProperty('--dir', String(-dir));
    prevSlide.classList.remove('is-active');
    prevSlide.setAttribute('aria-hidden', 'true');
    prevSlide.setAttribute('inert', '');

    nextSlide.style.setProperty('--dir', String(dir));
    // Force layout so the incoming slide animates from the new direction
    void nextSlide.offsetWidth;
    nextSlide.classList.add('is-active');
    nextSlide.setAttribute('aria-hidden', 'false');
    nextSlide.removeAttribute('inert');

    tabs.forEach((tab, idx) => {
      const active = idx === target;
      tab.classList.toggle('is-active', active);
      tab.setAttribute('aria-selected', String(active));
      tab.setAttribute('tabindex', active ? '0' : '-1');
    });

    dots.forEach((dot, idx) => {
      dot.classList.toggle('is-active', idx === target);
    });

    if (counterEl) {
      counterEl.textContent = String(target + 1).padStart(2, '0');
    }

    syncSlideLabels(nextSlide);

    current = target;
    if (moveFocus && tabs[target]) {
      tabs[target].focus();
    }
  }

  tabs.forEach((tab) => {
    tab.addEventListener('click', () => {
      const idx = Number(tab.dataset.slide);
      if (!Number.isNaN(idx)) goTo(idx);
    });
  });

  bindTablistKeyboard(tabs, (idx, moveFocus) => goTo(idx, undefined, moveFocus));

  dots.forEach((dot) => {
    dot.addEventListener('click', () => {
      const idx = Number(dot.dataset.slide);
      if (!Number.isNaN(idx)) goTo(idx);
    });
  });

  prevBtn?.addEventListener('click', () => goTo(current - 1, -1));
  nextBtn?.addEventListener('click', () => goTo(current + 1, 1));

  // Keyboard left/right navigation on deck region
  deck.addEventListener('keydown', (event) => {
    if (event.key === 'ArrowRight') {
      event.preventDefault();
      goTo(current + 1, 1);
    } else if (event.key === 'ArrowLeft') {
      event.preventDefault();
      goTo(current - 1, -1);
    } else if (event.key === 'Escape') {
      clearSpotlights();
    }
  });

  // Click iPhone frame to toggle spotlight zoom; clicking outside clears it
  phoneButtons.forEach((btn) => {
    btn.addEventListener('click', (event) => {
      event.stopPropagation();
      const stage = btn.closest('.slide-stage');
      if (!stage) return;
      const expanded = stage.classList.toggle('is-phone-spotlight');
      btn.setAttribute('aria-pressed', String(expanded));
    });
  });

  document.addEventListener('click', (event) => {
    if (!(event.target instanceof Element) || !event.target.closest('[data-phone-spotlight]')) {
      clearSpotlights();
    }
  });

  // Mobile Desktop/iPhone toggle
  surfaceBtns.forEach((btn) => {
    btn.addEventListener('click', () => {
      const surface = btn.dataset.surface;
      if (!surface) return;
      deck.setAttribute('data-mobile-surface', surface);
      surfaceBtns.forEach((b) => {
        const active = b === btn;
        b.classList.toggle('is-active', active);
        b.setAttribute('aria-pressed', String(active));
      });
    });
  });

  // Touch swipe support on the slide viewport
  let touchStartX = 0;
  let touchStartY = 0;

  deck.addEventListener(
    'touchstart',
    (event) => {
      if (event.touches.length !== 1) return;
      touchStartX = event.touches[0].clientX;
      touchStartY = event.touches[0].clientY;
    },
    { passive: true },
  );

  deck.addEventListener(
    'touchend',
    (event) => {
      if (event.changedTouches.length !== 1) return;
      const dx = event.changedTouches[0].clientX - touchStartX;
      const dy = event.changedTouches[0].clientY - touchStartY;
      if (Math.abs(dx) > 48 && Math.abs(dx) > Math.abs(dy) * 1.4) {
        goTo(dx < 0 ? current + 1 : current - 1, dx < 0 ? 1 : -1);
      }
    },
    { passive: true },
  );
})();
