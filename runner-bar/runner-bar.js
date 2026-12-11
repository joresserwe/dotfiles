(() => {
  const root = document.getElementById('root');
  const post = (msg) => window.webkit?.messageHandlers?.runnerbar?.postMessage(msg);
  const runners = window.barRunners?.list || [];

  let state = { runnerId: 'cat', rainbow: true, invertSpeed: false, cpu: 0, fps: 3, loading: false };
  let mounted = false;

  function esc(str) {
    return String(str ?? '').replace(/[&<>"']/g, (c) => (
      { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]
    ));
  }

  function previewUrl(runner) {
    if (Array.isArray(runner.frames) && runner.frames.length) return runner.frames[0];
    return runner.anim || '';
  }

  function runnerUrls(runner) {
    if (Array.isArray(runner.frames) && runner.frames.length) return runner.frames;
    return runner.anim ? [runner.anim] : [];
  }

  function mount() {
    const tiles = runners.map((r) => {
      const cls = r.tint ? 'cat-tint' : '';
      return `<button type="button" class="tile" data-runner="${esc(r.id)}">
        <span class="thumb"><img class="${cls}" src="${esc(previewUrl(r))}" alt="" loading="lazy" /></span>
        <span class="name">${esc(r.name)}</span>
      </button>`;
    }).join('');

    root.innerHTML = `<main class="panel">
      <header class="head">
        <div class="title">
          <h1>러너</h1>
          <span class="stat" id="runner-stat"></span>
        </div>
      </header>
      <div class="opts">
        <label class="opt-toggle">
          <input type="checkbox" switch id="opt-invert" />
          속도 반전
        </label>
        <label class="opt-toggle" id="rainbow-wrap">
          <input type="checkbox" switch id="opt-rainbow" />
          무지개 색
        </label>
      </div>
      <div class="grid">${tiles}</div>
      <footer class="foot">
        <span>WinOS와 동일한 17종 캐릭터</span>
        <span>우클릭으로 종료</span>
      </footer>
    </main>`;

    root.querySelectorAll('[data-runner]').forEach((btn) => {
      btn.addEventListener('click', () => {
        const chosen = runners.find((r) => r.id === btn.dataset.runner);
        if (!chosen) return;
        state.runnerId = chosen.id;
        post({
          type: 'select',
          id: chosen.id,
          urls: runnerUrls(chosen),
          tint: Boolean(chosen.tint),
        });
        update();
      });
    });

    const rainbowEl = document.getElementById('opt-rainbow');
    rainbowEl?.addEventListener('change', () => {
      state.rainbow = rainbowEl.checked;
      post({ type: 'rainbow', on: state.rainbow });
    });

    const invertEl = document.getElementById('opt-invert');
    invertEl?.addEventListener('change', () => {
      state.invertSpeed = invertEl.checked;
      post({ type: 'invertSpeed', on: state.invertSpeed });
    });

    mounted = true;
    update();

    requestAnimationFrame(() => {
      const panel = root.firstElementChild;
      if (!panel) return;
      const rect = panel.getBoundingClientRect();
      post({ type: 'panelSize', width: Math.ceil(rect.width) + 4, height: Math.ceil(rect.height) + 4 });
    });
  }

  function update() {
    if (!mounted) {
      mount();
      return;
    }
    const statEl = document.getElementById('runner-stat');
    if (statEl) {
      statEl.textContent = state.loading
        ? '불러오는 중…'
        : `CPU ${Math.round(state.cpu)}% · ${Math.round(state.fps)}fps`;
    }
    const activeRunner = runners.find((r) => r.id === state.runnerId);
    const rainbowWrap = document.getElementById('rainbow-wrap');
    const rainbowEl = document.getElementById('opt-rainbow');
    const invertEl = document.getElementById('opt-invert');
    if (rainbowWrap) rainbowWrap.hidden = !activeRunner?.tint;
    if (rainbowEl) rainbowEl.checked = Boolean(state.rainbow);
    if (invertEl) invertEl.checked = Boolean(state.invertSpeed);

    root.querySelectorAll('[data-runner]').forEach((btn) => {
      btn.classList.toggle('active', btn.dataset.runner === state.runnerId);
    });
  }

  window.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') post({ type: 'close' });
  });

  window.runnerRender = (next) => {
    state = next;
    update();
  };

  mount();
  post({ type: 'ready' });
})();
