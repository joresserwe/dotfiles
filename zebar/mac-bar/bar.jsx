const { React, createRoot, invoke, zebar } = window.barVendor;
const { useState, useEffect, useLayoutEffect, useRef, useCallback, useMemo } = React;

// No hardware GPU (e.g. RDP/Citrix VM) → WebView2 rasterizes on CPU via
// WARP ("Basic Render Driver") or SwiftShader; per-frame animation then
// burns a core. gl.RENDERER is masked ("WebKit WebGL") — the real string
// is only exposed through WEBGL_debug_renderer_info.
const SOFT_RENDER = (() => {
  const profile = window.DOTFILES_PROFILE ?? 'auto';
  if (profile === 'light') return true;
  const cacheKey = `mac-bar.soft-render:${profile}`;
  try {
    const cached = localStorage.getItem(cacheKey);
    if (cached === '1' || cached === '0') return cached === '1';
  } catch {}
  let soft = true;
  try {
    const gl = document.createElement('canvas').getContext('webgl');
    if (gl) {
      const ext = gl.getExtension('WEBGL_debug_renderer_info');
      const renderer = ext && gl.getParameter(ext.UNMASKED_RENDERER_WEBGL);
      gl.getExtension('WEBGL_lose_context')?.loseContext();
      soft = !renderer || /swiftshader|software|llvmpipe|basic render driver|warp/i.test(renderer);
    }
  } catch {}
  try { localStorage.setItem(cacheKey, soft ? '1' : '0'); } catch {}
  return soft;
})();
if (SOFT_RENDER) document.documentElement.classList.add('soft-render');

const statsInterval = 2000;
const AI_BAR_ENABLED = window.DOTFILES_AI_BAR !== false;
const WIDGET_NAME = zebar.currentWidget().name;
const PINNED = WIDGET_NAME === 'market' || WIDGET_NAME === 'ai';
const providers = PINNED ? null : zebar.createProviderGroup({
  glazewm: { type: 'glazewm' },
  network: { type: 'network', refreshInterval: statsInterval },
  cpu: { type: 'cpu', refreshInterval: statsInterval },
  memory: { type: 'memory', refreshInterval: statsInterval },
  battery: { type: 'battery' },
  media: { type: 'media' },
  audio: { type: 'audio' },
  systray: { type: 'systray' },
  date: { type: 'date', formatting: 'yyyy년 M월 d일 (EEE) HH:mm', locale: 'ko', refreshInterval: 15000 },
});

const { MARKET_POLL_MS, QUOTES_POLL_MS, useJson, MarketBoundary, MarketStat, MarketPanel, useBarItems } = window.createMarketKit(React);
const { AiBoundary, AiStat, AiPanel, useAiSettings, useAiUsage } = window.createAiKit(React, { zebar, invoke, softRender: SOFT_RENDER });

createRoot(document.getElementById('root')).render(
  WIDGET_NAME === 'market' ? <PinnedMarket /> : WIDGET_NAME === 'ai' ? <PinnedAi /> : <App />,
);

const framePulse = (() => {
  const waiting = new Set();
  let fallback = 0;
  const run = () => {
    clearTimeout(fallback);
    fallback = 0;
    const due = [...waiting];
    waiting.clear();
    for (const fn of due) fn();
  };
  return {
    run,
    add(fn) {
      waiting.add(fn);
      if (!fallback) fallback = setTimeout(run, 500);
    },
    remove: fn => waiting.delete(fn),
  };
})();

function networkIcon(n) {
  const t = n.defaultInterface?.type;
  if (t === 'ethernet') return 'nf nf-md-ethernet_cable';
  if (t === 'wifi') {
    const s = n.defaultGateway?.signalStrength ?? 0;
    if (s >= 80) return 'nf nf-md-wifi_strength_4';
    if (s >= 65) return 'nf nf-md-wifi_strength_3';
    if (s >= 40) return 'nf nf-md-wifi_strength_2';
    if (s >= 25) return 'nf nf-md-wifi_strength_1';
    return 'nf nf-md-wifi_strength_outline';
  }
  return 'nf nf-md-wifi_strength_off_outline';
}

const BATTERY_BOLT = 'M12.4 1 7.4 6.9h3.2L9.6 11l5-5.9h-3.2Z';
const BatteryIcon = React.memo(function BatteryIcon({ percent, charging }) {
  const level = Math.max(0, Math.min(100, percent)) / 100;
  return (
    <svg className="battery-icon" width="21" height="10" viewBox="0 0 25 12" aria-hidden="true">
      {charging && (
        <mask id="battery-bolt-cut">
          <rect width="25" height="12" fill="#fff" />
          <path d={BATTERY_BOLT} stroke="#000" strokeWidth="2.4" strokeLinejoin="round" />
        </mask>
      )}
      <g mask={charging ? 'url(#battery-bolt-cut)' : undefined}>
        <rect x="0.5" y="0.5" width="21" height="11" rx="3" fill="none" stroke="currentColor" strokeOpacity="0.55" />
        <rect x="23" y="4" width="1.5" height="4" rx="0.75" fill="currentColor" fillOpacity="0.55" />
        <rect x="2" y="2" width={18 * level} height="8" rx="1.5" fill="currentColor" />
      </g>
      {charging && <path className="bolt" d={BATTERY_BOLT} />}
    </svg>
  );
});

function weatherIcon(w) {
  switch (w.status) {
    case 'clear_day':       return 'nf nf-weather-day_sunny';
    case 'clear_night':     return 'nf nf-weather-night_clear';
    case 'cloudy_day':      return 'nf nf-weather-day_cloudy';
    case 'cloudy_night':    return 'nf nf-weather-night_alt_cloudy';
    case 'light_rain_day':  return 'nf nf-weather-day_sprinkle';
    case 'light_rain_night':return 'nf nf-weather-night_alt_sprinkle';
    case 'heavy_rain_day':  return 'nf nf-weather-day_rain';
    case 'heavy_rain_night':return 'nf nf-weather-night_alt_rain';
    case 'snow_day':        return 'nf nf-weather-day_snow';
    case 'snow_night':      return 'nf nf-weather-night_alt_snow';
    case 'thunder_day':     return 'nf nf-weather-day_lightning';
    case 'thunder_night':   return 'nf nf-weather-night_alt_lightning';
    default:                return 'nf nf-weather-na';
  }
}

function weatherTint(status) {
  if (!status) return '';
  if (status.startsWith('thunder'))    return 'thunder';
  if (status.startsWith('snow'))       return 'snow';
  if (status.includes('rain'))         return 'rain';
  if (status.startsWith('clear_day'))  return 'sun';
  if (status.endsWith('_night'))       return 'moon';
  return '';
}

function formatRate(m) {
  if (!m) return '0 B';
  const v = m.siValue;
  const u = m.siUnit;
  return `${v < 10 ? v.toFixed(1) : Math.round(v)} ${u}`;
}

function volumeIcon(d) {
  if (d.isMuted || d.volume === 0) return 'nf nf-md-volume_off';
  if (d.volume < 34) return 'nf nf-md-volume_low';
  if (d.volume < 67) return 'nf nf-md-volume_medium';
  return 'nf nf-md-volume_high';
}

// Must match the ~F13 & <letter> jump combos in winget/winkey.ahk.
// When a letter gets taken by a new f13 binding, remove it from BOTH
// places. The window title below feeds AHK the hwnds in this same order.
const JUMP_HINTS = 'asxcvqweg';
let lastJumpMap = null;

function writeJumpMap(glazewm) {
  const workspace = glazewm?.displayedWorkspace;
  const handles = workspace?.hasFocus
    ? workspaceWindows(workspace).slice(0, JUMP_HINTS.length).map(w => w.handle)
    : [];
  const map = ['zebar-jump', ...handles].join(' ');
  if (map === lastJumpMap) return;
  lastJumpMap = map;
  zebar.currentWidget().window.tauri.setTitle(map).catch(() => { lastJumpMap = null; });
}

function workspaceWindows(ws) {
  const wins = [];
  const walk = c => {
    if (c.type === 'window') wins.push(c);
    (c.children || []).forEach(walk);
  };
  (ws?.children || []).forEach(walk);
  return wins;
}

// Systray tooltip substrings to hide. Case-insensitive. Zebar's visibility
// filter is racy (TBSTATE_HIDDEN is read via message events that fire
// sparsely), so we enforce our own stable blocklist.
const SYSTRAY_BLOCKLIST = [
  'microsoft defender',
  'icue',
  'logitech g hub',
  'sonic suite companion',
  'glaze',
  'zebar',
  'tacky-borders',
  'bluetooth 장치',
  '스피커',
  '배터리 상태',
  'microsoft 365 copilot',
  'sharex',
  'rustdesk',
  'telegram',
  '1remote',
];
function isBlockedTrayIcon(tooltip) {
  const t = (tooltip || '').toLowerCase();
  return SYSTRAY_BLOCKLIST.some(b => t.includes(b));
}

// zebar drops a tray icon only on NIM_DELETE, so an app that dies without
// one leaves a ghost and a restart adds a duplicate (glzr-io/zebar#288).
const TRAY_DEAD_ERROR = 'Unable to send event to icon.';
const TRAY_PROBE_MS = 60000;
const TRAY_CLICK_QUIET_MS = 30000;
const TRAY_LOCK = 'dotfiles.mac-bar.dead-tray';
let lastTrayClick = 0;

function useDeadTrayIcons(idsKey) {
  const [dead, setDead] = useState(() => new Set());
  const wakeRef = useRef(null);
  const channelRef = useRef(null);

  useEffect(() => {
    const channel = typeof BroadcastChannel === 'function' ? new BroadcastChannel(TRAY_LOCK) : null;
    channelRef.current = channel;
    const controller = new AbortController();
    const { signal } = controller;
    const stopped = new Promise(resolve => signal.addEventListener('abort', resolve, { once: true }));
    let alive = true;
    let isLeader = false;
    let timer = null;
    let lastIds = [];
    let pendingProbe = true;
    let lastProbedAt = 0;

    function applyIds(next) {
      if (!alive || !Array.isArray(next)) return;
      lastIds = next;
      setDead(prev =>
        next.length === prev.size && next.every(id => prev.has(id)) ? prev : new Set(next),
      );
    }

    async function probeOnce() {
      if (!alive || document.hidden) return;
      const tray = providers.outputMap.systray;
      if (!tray || Date.now() - lastTrayClick < TRAY_CLICK_QUIET_MS) return;
      lastProbedAt = Date.now();
      const found = await Promise.all(
        tray.icons.filter(i => !isBlockedTrayIcon(i.tooltip)).map(i =>
          tray.onHoverLeave(i.id).then(
            () => null,
            e => (String(e?.message ?? e).includes(TRAY_DEAD_ERROR) ? i.id : null),
          ),
        ),
      );
      if (!alive) return;
      const next = found.filter(Boolean);
      applyIds(next);
      channel?.postMessage({ kind: 'dead', ids: next });
    }

    if (channel) {
      channel.onmessage = ({ data: msg }) => {
        if (!msg || !alive) return;
        if (msg.kind === 'dead') applyIds(msg.ids);
        else if (msg.kind === 'hello' && isLeader) channel.postMessage({ kind: 'dead', ids: lastIds });
        else if (msg.kind === 'probe' && isLeader) {
          pendingProbe = true;
          wakeRef.current?.();
        }
      };
    }

    const waitVisible = () => new Promise(resolve => {
      if (!document.hidden || signal.aborted) { resolve(); return; }
      const onVis = () => {
        if (!document.hidden || signal.aborted) {
          document.removeEventListener('visibilitychange', onVis);
          resolve();
        }
      };
      document.addEventListener('visibilitychange', onVis);
      signal.addEventListener('abort', () => {
        document.removeEventListener('visibilitychange', onVis);
        resolve();
      }, { once: true });
    });

    const waitInterval = ms => new Promise(resolve => {
      const finish = () => {
        document.removeEventListener('visibilitychange', onHide);
        clearTimeout(timer);
        wakeRef.current = null;
        resolve();
      };
      const onHide = () => { if (document.hidden) finish(); };
      wakeRef.current = () => { pendingProbe = true; finish(); };
      document.addEventListener('visibilitychange', onHide);
      signal.addEventListener('abort', finish, { once: true });
      timer = setTimeout(finish, ms);
    });

    async function leaderSession() {
      isLeader = true;
      try {
        while (alive && !signal.aborted) {
          if (document.hidden) break;
          const elapsed = Date.now() - lastProbedAt;
          if (!pendingProbe && lastProbedAt > 0 && elapsed < TRAY_PROBE_MS) {
            await Promise.race([stopped, waitInterval(TRAY_PROBE_MS - elapsed)]);
            if (!alive || signal.aborted || document.hidden) break;
          }
          pendingProbe = false;
          await probeOnce();
          if (pendingProbe || !alive || signal.aborted || document.hidden) continue;
          await Promise.race([stopped, waitInterval(TRAY_PROBE_MS)]);
        }
      } finally {
        isLeader = false;
        wakeRef.current = null;
      }
    }

    if (navigator.locks && channel) {
      (async () => {
        while (alive && !signal.aborted) {
          if (document.hidden) {
            await waitVisible();
            if (!alive || signal.aborted) break;
          }
          await navigator.locks.request(TRAY_LOCK, { signal }, leaderSession).catch(() => {});
        }
      })();
      channel.postMessage({ kind: 'hello' });
    } else {
      (async () => {
        while (alive && !signal.aborted) {
          if (document.hidden) {
            await waitVisible();
            if (!alive || signal.aborted) break;
          }
          await leaderSession().catch(() => {});
        }
      })();
    }

    function stop() {
      if (!alive) return;
      alive = false;
      clearTimeout(timer);
      controller.abort();
      channel?.close();
      channelRef.current = null;
    }
    window.addEventListener('pagehide', stop);
    return () => { window.removeEventListener('pagehide', stop); stop(); };
  }, []);

  useEffect(() => {
    if (wakeRef.current) wakeRef.current();
    else channelRef.current?.postMessage({ kind: 'probe' });
  }, [idsKey]);

  return dead;
}

const SPARK_SAMPLES = 30;
const SPARK_W = 44;
const SPARK_H = 14;

function sparkPoint(value, slot) {
  const x = slot / (SPARK_SAMPLES - 1) * SPARK_W;
  const y = SPARK_H - Math.min(100, Math.max(0, value)) / 100 * SPARK_H;
  return `${x.toFixed(1)},${y.toFixed(1)}`;
}

const Sparkline = React.memo(function Sparkline({ reading, color, tick }) {
  const [samples, setSamples] = useState([]);
  useLayoutEffect(() => {
    if (reading.usage == null) return;
    const sampleTick = Math.floor(performance.now() / statsInterval);
    const value = reading.usage;
    const limit = SPARK_SAMPLES * statsInterval / 1000 + 2;
    setSamples(prev => {
      const last = prev[prev.length - 1];
      if (last && last.tick === sampleTick && last.value === value) return prev;
      const next = last && last.tick === sampleTick ? [...prev.slice(0, -1), { tick: sampleTick, value }] : [...prev, { tick: sampleTick, value }];
      return next.length > limit ? next.slice(-limit) : next;
    });
  }, [reading, tick]);

  // Only draw closed sampling intervals, so staggered provider events cannot move an existing point.
  const pathD = useMemo(() => {
    const first = tick - SPARK_SAMPLES;
    const slots = new Map();
    for (const sample of samples) {
      if (sample.tick < tick) slots.set(sample.tick, sample.value);
    }
    const pts = [];
    let previous;
    let lastValue;
    for (const [at, value] of slots) {
      if (at >= first) {
        if (!pts.length && previous && at > first) pts.push(previous);
        pts.push(sparkPoint(value, at - first));
      }
      previous = sparkPoint(value, at - first);
      lastValue = value;
    }
    if (!pts.length && previous) pts.push(sparkPoint(lastValue, 0));
    return pts.length ? `M ${pts.join(' L ')} H ${SPARK_W}` : '';
  }, [samples, tick]);

  if (!pathD) return null;
  return (
    <svg className="usage-history" viewBox={`0 -1 ${SPARK_W} ${SPARK_H + 2}`} preserveAspectRatio="none" aria-hidden="true">
      <path d={pathD} fill="none" stroke={color} strokeWidth="1.2" vectorEffect="non-scaling-stroke" strokeLinejoin="round" />
    </svg>
  );
});

const baseUsageColors = {
  CPU: 'rgb(140, 190, 255)',
  Memory: 'rgb(180, 220, 150)',
  GPU: 'rgb(212, 162, 255)',
};

const UsageStat = React.memo(function UsageStat({ name, reading, children, tick }) {
  if (!reading) return null;
  const percent = Math.round(reading.usage);
  const color = baseUsageColors[name];
  return (
    <span className="stat compact usage" style={{ color }}>
      <span className="usage-symbol" role="img" aria-label={name === 'Memory' ? 'RAM' : name}>
        {children}
      </span>
      <span className="metric">{percent}%</span>
      <Sparkline tick={tick} reading={reading} color={color} />
    </span>
  );
});

const outerPosTracker = (() => {
  let pos = null;
  let pending = null;
  let started = false;
  const subs = new Set();

  function notify(next, resized) {
    if (!next) return;
    const moved = !pos || pos.x !== next.x || pos.y !== next.y;
    pos = { x: next.x, y: next.y };
    if (moved || resized) {
      for (const fn of subs) fn(pos, resized);
    }
  }

  function refresh(resized = false) {
    if (pending) return pending;
    pending = zebar.currentWidget().window.tauri.outerPosition()
      .then(at => { notify(at, resized); return pos; }, () => pos)
      .finally(() => { pending = null; });
    return pending;
  }

  function ensureStarted() {
    if (started) return;
    started = true;
    refresh(false);
    const onResize = () => refresh(true);
    const onMove = () => refresh(false);
    window.addEventListener('resize', onResize);
    window.addEventListener('move', onMove);
    const tauriWin = zebar.currentWidget().window.tauri;
    let unlisten = null;
    if (typeof tauriWin.onMoved === 'function') {
      tauriWin.onMoved(({ payload }) => {
        if (payload && Number.isFinite(payload.x) && Number.isFinite(payload.y)) notify(payload, false);
        else refresh(false);
      }).then(fn => { unlisten = fn; }, () => {});
    }
    window.addEventListener('pagehide', () => {
      window.removeEventListener('resize', onResize);
      window.removeEventListener('move', onMove);
      if (typeof unlisten === 'function') unlisten();
    }, { once: true });
  }

  return {
    get: () => pos,
    fetch: () => (pos ? Promise.resolve(pos) : refresh(false)),
    subscribe(fn) {
      ensureStarted();
      subs.add(fn);
      if (pos) fn(pos, false);
      return () => subs.delete(fn);
    },
  };
})();

function useGpu(host) {
  const [gpu, setGpu] = useState(null);
  useEffect(() => {
    let usage = null;
    const commit = () => setGpu(prev => (usage === null ? null : prev && prev.usage === usage ? prev : { usage }));
    const unsubscribe = host.subscribeGpu(next => { usage = next; framePulse.add(commit); });
    return () => { unsubscribe(); framePulse.remove(commit); };
  }, [host]);
  return gpu;
}

const PALETTE_TOPIC = 'dotfiles.mac-bar.palette';

function applyPaletteColors(bg, accent) {
  const rootStyle = document.documentElement.style;
  for (const [prop, value] of [['--bg-rgb', bg], ['--accent-rgb', accent]]) {
    if (value) rootStyle.setProperty(prop, value);
    else rootStyle.removeProperty(prop);
  }
}

function applyInitialCachedPalette() {
  try {
    const winRaw = localStorage.getItem(`${PALETTE_TOPIC}.win@${window.screenX},${window.screenY}`);
    if (winRaw) {
      const own = JSON.parse(winRaw);
      if (own && (own.bg || own.accent)) {
        applyPaletteColors(own.bg, own.accent);
        return;
      }
    }
    const saved = localStorage.getItem(PALETTE_TOPIC);
    if (saved) {
      const screens = JSON.parse(saved).screens;
      if (Array.isArray(screens) && screens.length === 1) {
        applyPaletteColors(screens[0].bg, screens[0].accent);
      }
    }
  } catch {}
}

if (!PINNED) applyInitialCachedPalette();

function useWallpaperPalette(host) {
  useEffect(() => {
    let screens = null;
    try {
      const saved = localStorage.getItem(PALETTE_TOPIC);
      if (saved) {
        const parsed = JSON.parse(saved).screens;
        if (Array.isArray(parsed)) screens = parsed;
      }
    } catch {}

    function applyAt(at) {
      if (!at) return;
      if (Array.isArray(screens) && screens.length) {
        const own = screens.find(s => at.x >= s.x && at.x < s.x + s.w && at.y >= s.y && at.y < s.y + s.h);
        if (own) {
          applyPaletteColors(own.bg, own.accent);
          const entry = JSON.stringify({ bg: own.bg ?? null, accent: own.accent ?? null });
          try {
            localStorage.setItem(`${PALETTE_TOPIC}@${at.x},${at.y}`, entry);
            localStorage.setItem(`${PALETTE_TOPIC}.win@${window.screenX},${window.screenY}`, entry);
          } catch {}
          return;
        }
      }
      try {
        const monRaw = localStorage.getItem(`${PALETTE_TOPIC}@${at.x},${at.y}`);
        if (monRaw) {
          const cached = JSON.parse(monRaw);
          applyPaletteColors(cached?.bg, cached?.accent);
        }
      } catch {}
    }

    const unsubPos = outerPosTracker.subscribe((at, resized) => {
      applyAt(at);
      if (resized) host.refreshPalette();
    });

    const unsubPalette = host.subscribePalette(text => {
      let next;
      try { next = JSON.parse(text).screens; } catch { return; }
      if (!Array.isArray(next)) return;
      screens = next;
      try { localStorage.setItem(PALETTE_TOPIC, text); } catch {}
      const at = outerPosTracker.get();
      if (at) applyAt(at);
      else outerPosTracker.fetch().then(applyAt);
    });

    return () => {
      unsubPos();
      unsubPalette();
    };
  }, [host]);
}

const WATCH_FILES = ['ime-state.txt', 'session-state.txt'];

const sharedFileWatcher = (() => {
  const topic = 'dotfiles.mac-bar.watch';
  const listeners = new Map();
  const latestRaw = Object.create(null);
  let activeCount = 0;
  let teardown = null;

  function emit(name, raw) {
    const trimmed = raw.trim();
    if (!trimmed || latestRaw[name] === trimmed) return false;
    latestRaw[name] = trimmed;
    const set = listeners.get(name);
    if (set) for (const fn of set) fn(trimmed);
    return true;
  }

  function start() {
    if (teardown) return;
    const channel = typeof BroadcastChannel === 'function' ? new BroadcastChannel(topic) : null;
    const controller = new AbortController();
    const { signal } = controller;
    const stopped = new Promise(resolve => signal.addEventListener('abort', resolve, { once: true }));
    let closed = false;
    let watcher = null;
    let timer = null;
    let heartbeat = null;
    let polling = false;

    function publish(name, raw) {
      const trimmed = raw.trim();
      if (emit(name, trimmed)) {
        channel?.postMessage({ kind: 'state', name, raw: trimmed });
      }
    }

    if (channel) {
      channel.onmessage = ({ data: msg }) => {
        if (!msg || closed) return;
        if (msg.kind === 'state' && typeof msg.name === 'string' && typeof msg.raw === 'string') {
          emit(msg.name, msg.raw);
        } else if (msg.kind === 'sync' && msg.states && typeof msg.states === 'object') {
          for (const [k, v] of Object.entries(msg.states)) {
            if (typeof v === 'string') emit(k, v);
          }
        } else if (msg.kind === 'hello' && Object.keys(latestRaw).length) {
          channel.postMessage({ kind: 'sync', states: latestRaw });
        }
      };
    }

    async function poll() {
      if (!document.hidden) {
        await Promise.all(WATCH_FILES.map(async name => {
          try {
            const r = await fetch(`./${name}`, { cache: 'no-store' });
            if (r.ok) publish(name, await r.text());
          } catch {}
        }));
      }
      if (!closed) timer = setTimeout(poll, document.hidden ? 2000 : 400);
    }

    function killWatcher() {
      clearTimeout(timer);
      clearInterval(heartbeat);
      if (watcher) invoke('shell_kill', { pid: watcher.processId }).catch(() => {});
      watcher = null;
    }

    function fallback() {
      if (closed || polling) return;
      polling = true;
      killWatcher();
      poll();
    }

    async function connect() {
      const cwd = zebar.currentWidget().htmlPath.replace(/[^\\/]+$/, '');
      const child = await zebar.shellSpawn('C:\\Program Files\\AutoHotkey\\v2\\AutoHotkey64.exe',
        ['/ErrorStdOut', '.\\watch-state.ahk', ...WATCH_FILES], { cwd });
      watcher = child;
      if (closed) { killWatcher(); return; }
      let received = false;
      const pid = child.processId;
      child.onStdout(line => {
        const tab = line.indexOf('\t');
        if (tab <= 0) return;
        const name = line.slice(0, tab).trim();
        const raw = line.slice(tab + 1).trim();
        if (raw) {
          received = true;
          publish(name, raw);
        }
      });
      child.onExit(() => {
        clearInterval(heartbeat);
        watcher = null;
        if (closed || polling) return;
        if (received) timer = setTimeout(startLeader, 4000);
        else fallback();
      });
      await invoke('shell_write', { pid, buffer: '\n' });
      heartbeat = setInterval(() => invoke('shell_write', { pid, buffer: '\n' }).catch(() => {}), 15000);
    }

    function startLeader() {
      connect().catch(fallback);
    }

    if (navigator.locks && channel) {
      navigator.locks.request(topic, { signal }, async () => {
        startLeader();
        await stopped;
        killWatcher();
      }).catch(() => {});
      channel.postMessage({ kind: 'hello' });
    } else {
      startLeader();
    }

    function stop() {
      if (closed) return;
      closed = true;
      teardown = null;
      killWatcher();
      controller.abort();
      channel?.close();
    }
    window.addEventListener('pagehide', stop, { once: true });
    teardown = () => {
      window.removeEventListener('pagehide', stop);
      stop();
    };
  }

  return {
    subscribe(name, fn) {
      let set = listeners.get(name);
      if (!set) {
        set = new Set();
        listeners.set(name, set);
      }
      set.add(fn);
      activeCount++;
      start();
      if (latestRaw[name]) fn(latestRaw[name]);
      return () => {
        set.delete(fn);
        activeCount--;
        if (activeCount <= 0 && teardown) teardown();
      };
    },
  };
})();

function useWatchedFile(name, parse) {
  const [value, setValue] = useState(null);
  useEffect(() => sharedFileWatcher.subscribe(name, raw => {
    const v = parse(raw);
    if (v !== undefined) setValue(v);
  }), [name, parse]);
  return value;
}

const parseIme = s => (s === 'KO' || s === 'EN' ? s : undefined);

const ImeBadge = React.memo(function ImeBadge() {
  const ime = useWatchedFile('ime-state.txt', parseIme);
  return ime && <span className={`ime divider-left ime-${ime.toLowerCase()}`}>{ime}</span>;
});

const parseSessions = s => {
  try {
    const v = JSON.parse(s);
    return Array.isArray(v?.items) ? v : undefined;
  } catch {
    return undefined;
  }
};

const SESSION_ICONS = { T: 'nf-md-cloud', R: 'nf-md-monitor_share' };

const SessionStrip = React.memo(function SessionStrip() {
  const state = useWatchedFile('session-state.txt', parseSessions);
  if (!state?.items.length) return null;
  const entries = [
    { key: '␣', icon: 'nf-md-home', name: 'local', cur: state.local, sel: state.localSel },
    ...state.items.map(it => ({ key: it.key, icon: SESSION_ICONS[it.kind], name: it.name, cur: it.cur, sel: it.sel })),
  ];
  return (
    <div className={`sessions ${state.pick ? 'picking' : ''}`}>
      {entries.map(it => (
        <span key={it.key} className={`sess ${it.cur ? 'current' : ''} ${state.pick && it.sel ? 'selected' : ''}`} title={it.name}>
          {state.pick && <span className="hint">{it.key}</span>}
          <i className={`nf ${it.icon}`}></i>
          {(state.pick || (it.cur && it.key !== '␣')) && <span className="sess-name">{it.name}</span>}
        </span>
      ))}
    </div>
  );
});

const CAT_MIN_FPS = 3;
const CAT_MAX_FPS = SOFT_RENDER ? 5 : 10;
const INTERVAL_MIN = 100;
const CAT_HUE_DEG_PER_MS = 0.12;

const RUNNER_KEY = 'mac-bar.runner';

function useRunner() {
  const [ownKey, setOwnKey] = useState(null);
  const read = key => {
    try {
      return window.barRunners.get((key && localStorage.getItem(key)) || localStorage.getItem(RUNNER_KEY)).id;
    } catch { return 'cat'; }
  };
  const [runner, setRunner] = useState(() => read(null));
  useEffect(() => outerPosTracker.subscribe(at => {
    const key = `${RUNNER_KEY}@${at.x},${at.y}`;
    setOwnKey(key);
    setRunner(read(key));
  }), []);
  useEffect(() => {
    const sync = e => { if (e.key === RUNNER_KEY || (ownKey && e.key === ownKey)) setRunner(read(ownKey)); };
    window.addEventListener('storage', sync);
    return () => window.removeEventListener('storage', sync);
  }, [ownKey]);
  const choose = useCallback(id => {
    setRunner(id);
    try { localStorage.setItem(ownKey || RUNNER_KEY, id); } catch {}
  }, [ownKey]);
  return [runner, choose];
}

function useRunnerFrames(id) {
  const [frames, setFrames] = useState(() => window.barRunners.frames(id));
  useEffect(() => {
    let alive = true, retry = null;
    const load = delay => window.barRunners.load(id).then(next => {
      if (!alive) return;
      setFrames(next);
      if (!window.barRunners.get(id).frames) retry = setTimeout(() => load(Math.min(delay * 2, 300000)), delay);
    });
    setFrames(window.barRunners.frames(id));
    load(5000);
    return () => { alive = false; clearTimeout(retry); };
  }, [id]);
  return frames;
}

const runnerHue = () => (Math.floor((performance.now() * CAT_HUE_DEG_PER_MS) / 6) * 6) % 360;

function RunnerSprite({ id, frame }) {
  const runner = window.barRunners.get(id);
  const frames = useRunnerFrames(id);
  const hueStyle = runner.tint && !SOFT_RENDER
    ? { '--cat-hue': `${runnerHue()}deg` }
    : undefined;
  return <img className={runner.tint ? 'runcat' : 'runner-img'} alt=""
    style={hueStyle}
    src={frames[frame % frames.length]} />;
}

const RunnerPanel = React.memo(function RunnerPanel({ panelRef, open, left, runner, onChoose, onEnter, onLeave }) {
  const [frame, setFrame] = useState(0);
  useEffect(() => {
    if (!open) {
      window.barRunners.releaseUnused(runner);
      return;
    }
    const id = setInterval(() => {
      if (!document.hidden) setFrame(f => f + 1);
    }, SOFT_RENDER ? 160 : 90);
    return () => clearInterval(id);
  }, [open, runner]);
  return (
    <section id="runner-panel" ref={panelRef} aria-label="러너" aria-hidden={!open}
      className={`mk-panel runner-panel ${open ? 'open' : ''}`} style={{ left }}
      onPointerEnter={onEnter} onPointerLeave={onLeave}>
      <div className="runner-head"><strong>러너</strong><span>CPU를 많이 쓸수록 빨리 움직여요</span></div>
      <div className="runner-grid" role="radiogroup" aria-label="러너 선택">
        {open && window.barRunners.list.map(r => (
          <button key={r.id} role="radio" aria-checked={r.id === runner} className="runner-option" onClick={() => onChoose(r.id)}>
            <RunnerSprite id={r.id} frame={frame} />
            <span>{r.name}</span>
          </button>
        ))}
      </div>
    </section>
  );
});

async function loadRunnerImages(urls) {
  return Promise.all(urls.map(async url => {
    const image = new Image();
    image.src = url;
    await image.decode();
    return image;
  }));
}

function createRunnerPainter(canvas, { images, tint }) {
  const ctx = canvas.getContext('2d');
  let sheet = null, scale = 0, cellW = 0, cellH = 0, frame = 0;
  function layout() {
    scale = window.devicePixelRatio;
    const { naturalWidth, naturalHeight } = images[0];
    cellH = Math.round(parseFloat(getComputedStyle(canvas).height) * scale);
    cellW = Math.max(1, Math.round(cellH * naturalWidth / naturalHeight));
    sheet = new OffscreenCanvas(cellW * images.length, cellH);
    const sheetCtx = sheet.getContext('2d');
    sheetCtx.imageSmoothingEnabled = !tint;
    sheetCtx.imageSmoothingQuality = 'high';
    images.forEach((image, i) => sheetCtx.drawImage(image, i * cellW, 0, cellW, cellH));
    canvas.width = cellW;
    canvas.height = cellH;
  }
  return () => {
    if (scale !== window.devicePixelRatio) layout();
    frame = (frame + 1) % images.length;
    ctx.clearRect(0, 0, cellW, cellH);
    ctx.drawImage(sheet, frame * cellW, 0, cellW, cellH, 0, 0, cellW, cellH);
    if (tint && !SOFT_RENDER) canvas.style.setProperty('--cat-hue', `${runnerHue()}deg`);
  };
}

const RunCat = React.memo(function RunCat({ cpuUsage, runner, triggerRef, open, onEnter, onLeave, onClick }) {
  const frames = useRunnerFrames(runner);
  const [sprite, setSprite] = useState(null);
  const canvasRef = useRef(null);
  const frameMs = useRef(0);
  const load = Math.min(100, Math.max(0, cpuUsage ?? 0)) / 100;
  frameMs.current = Math.max(INTERVAL_MIN, 1000 / (CAT_MIN_FPS + (CAT_MAX_FPS - CAT_MIN_FPS) * load));
  useEffect(() => {
    if (frames.length < 2) { setSprite(null); return; }
    let alive = true;
    const { tint } = window.barRunners.get(runner);
    loadRunnerImages(frames).then(
      images => { if (alive) setSprite({ images, tint }); },
      () => { if (alive) setSprite(null); },
    );
    return () => { alive = false; };
  }, [frames]);
  useLayoutEffect(() => {
    const paint = sprite && createRunnerPainter(canvasRef.current, sprite);
    let id = 0;
    const stop = () => { if (id) { clearTimeout(id); id = 0; } };
    const step = () => {
      id = 0;
      if (document.hidden) return;
      paint?.();
      framePulse.run();
      id = setTimeout(step, frameMs.current);
    };
    const sync = () => {
      if (document.hidden) stop();
      else if (!id) id = setTimeout(step, frameMs.current);
    };
    paint?.();
    sync();
    document.addEventListener('visibilitychange', sync);
    return () => { stop(); document.removeEventListener('visibilitychange', sync); };
  }, [sprite]);
  return (
    <button ref={triggerRef} className="runner-trigger" aria-label="러너 바꾸기" aria-expanded={open}
      aria-controls="runner-panel" onPointerEnter={onEnter} onPointerLeave={onLeave} onClick={onClick}>
      {sprite
        ? <canvas ref={canvasRef} className={sprite.tint ? 'runcat' : 'runner-img'} />
        : <RunnerSprite id={runner} frame={0} />}
    </button>
  );
});

const HOVER_OPEN_MS = 150;
const HOVER_CLOSE_MS = 200;
const PIN_READY_MS = 8000;

function pinSpec(kind) {
  return {
    widget: kind,
    lock: `dotfiles.mac-bar.${kind}-pin`,
    warm: `dotfiles.mac-bar.${kind}-pin-warm`,
    show: `dotfiles.mac-bar.${kind}-pin-show`,
    spot: `mac-bar.${kind}.pin-spot`,
  };
}

async function isHeld(name) {
  const { held } = await navigator.locks.query();
  return held.some(lock => lock.name === name);
}

function post(name, message) {
  const channel = new BroadcastChannel(name);
  channel.postMessage(message);
  channel.close();
}

function readSpot(spec) {
  try { return JSON.parse(localStorage.getItem(spec.spot)); } catch { return null; }
}

function saveSpot(spec, spot) {
  try { localStorage.setItem(spec.spot, JSON.stringify(spot)); } catch {}
}

function useHoverPanel(onConfirmOpen) {
  const [active, setActive] = useState(null);
  const [left, setLeft] = useState(0);
  const confirmRef = useRef(onConfirmOpen);
  confirmRef.current = onConfirmOpen;
  const trigger = useRef(null);
  const panel = useRef(null);
  const aiTrigger = useRef(null);
  const aiPanel = useRef(null);
  const taskTrigger = useRef(null);
  const taskPanel = useRef(null);
  const runnerTrigger = useRef(null);
  const runnerPanel = useRef(null);
  const targets = {
    market: [trigger, panel],
    ai: [aiTrigger, aiPanel],
    tasks: [taskTrigger, taskPanel],
    runner: [runnerTrigger, runnerPanel],
  };
  const shown = useRef(null);
  const wanted = useRef(null);
  const base = useRef(null);
  const queue = useRef(Promise.resolve());
  const timer = useRef(null);

  const apply = useCallback(async () => {
    const win = zebar.currentWidget().window;
    let target = wanted.current;
    if (target === shown.current) return;
    if ((target === 'market' || target === 'ai') && await isHeld(pinSpec(target).lock)) target = null;
    if (target) {
      const box = targets[target][0].current?.getBoundingClientRect();
      const el = targets[target][1].current;
      if (!el || !box) return;
      if (!base.current) {
        const size = await win.tauri.innerSize();
        base.current = { type: 'Physical', width: size.width, height: size.height };
      }
      if (target === 'tasks') el.style.maxHeight = Math.max(1, window.screen.availHeight - el.offsetTop - 16) + 'px';
      setLeft(Math.max(8, Math.min(box.left + box.width / 2 - el.offsetWidth / 2, window.innerWidth - el.offsetWidth - 8)));
      await win.tauri.setSize({ ...base.current, height: Math.ceil((el.offsetTop + el.offsetHeight + 8) * window.devicePixelRatio) });
      await win.setZOrder('top_most');
    } else if (base.current) {
      setActive(null);
      await win.setZOrder('normal').catch(() => {});
      await win.tauri.setSize(base.current);
      base.current = null;
    }
    shown.current = target;
    setActive(target);
  }, []);

  useEffect(() => {
    const el = active && targets[active][1].current;
    if (!el) return;
    const observer = new ResizeObserver(() => {
      queue.current = queue.current.then(async () => {
        if (shown.current !== active || !base.current) return;
        await zebar.currentWidget().window.tauri.setSize({ ...base.current, height: Math.ceil((el.offsetTop + el.offsetHeight + 8) * window.devicePixelRatio) });
      }).catch(() => {});
    });
    observer.observe(el);
    return () => observer.disconnect();
  }, [active]);

  const holding = useRef(false);
  const request = useCallback((open, delay) => {
    if (holding.current) return;
    clearTimeout(timer.current);
    timer.current = setTimeout(() => {
      if (open) confirmRef.current?.(open);
      wanted.current = open;
      queue.current = queue.current.then(apply).catch(() => {
        wanted.current = null;
        if (!base.current) return;
        shown.current = null;
        setActive(null);
        return zebar.currentWidget().window.tauri.setSize(base.current)
          .then(() => { base.current = null; }).catch(() => {});
      });
    }, delay);
  }, [apply]);

  const enterMarket = useCallback(() => request('market', HOVER_OPEN_MS), [request]);
  const showMarket = useCallback(() => request('market', 0), [request]);
  const enterAi = useCallback(() => request('ai', HOVER_OPEN_MS), [request]);
  const showAi = useCallback(() => request('ai', 0), [request]);
  const leave = useCallback(() => request(null, HOVER_CLOSE_MS), [request]);
  const enterTasks = useCallback(() => request('tasks', HOVER_OPEN_MS), [request]);
  const showTasks = useCallback(() => request('tasks', 0), [request]);
  const enterRunner = useCallback(() => request('runner', HOVER_OPEN_MS), [request]);
  const showRunner = useCallback(() => request('runner', 0), [request]);
  const close = useCallback(() => request(null, 0), [request]);
  const pinKind = useCallback(async kind => {
    const spec = pinSpec(kind);
    const el = targets[kind][1].current;
    if (!el) return;
    const box = el.getBoundingClientRect();
    const at = outerPosTracker.get() || await outerPosTracker.fetch() || await zebar.currentWidget().window.tauri.outerPosition();
    const scale = window.devicePixelRatio;
    saveSpot(spec, { right: Math.round(at.x + box.right * scale), y: Math.round(at.y + box.top * scale) });
    const channel = new BroadcastChannel(spec.lock);
    const ready = new Promise(resolve => {
      channel.onmessage = resolve;
      setTimeout(resolve, PIN_READY_MS);
    });
    clearTimeout(timer.current);
    holding.current = true;
    try {
      if (await isHeld(spec.warm)) post(spec.show, 'show');
      else await zebar.startWidgetPreset(spec.widget, 'pinned');
      await ready;
    } finally {
      channel.close();
      holding.current = false;
      request(null, 60);
    }
  }, [request]);
  const pinMarket = useCallback(() => pinKind('market'), [pinKind]);
  const pinAi = useCallback(() => pinKind('ai'), [pinKind]);
  useEffect(() => {
    const onKey = e => { if (e.key === 'Escape') close(); };
    window.addEventListener('keydown', onKey);
    document.documentElement.addEventListener('pointerleave', leave);
    return () => {
      clearTimeout(timer.current);
      window.removeEventListener('keydown', onKey);
      document.documentElement.removeEventListener('pointerleave', leave);
    };
  }, [close, leave]);
  return {
    visible: active === 'market',
    aiVisible: active === 'ai',
    tasksVisible: active === 'tasks',
    runnerVisible: active === 'runner',
    left,
    trigger,
    panel,
    aiTrigger,
    aiPanel,
    taskTrigger,
    taskPanel,
    runnerTrigger,
    runnerPanel,
    enterMarket,
    showMarket,
    pinMarket,
    enterAi,
    showAi,
    pinAi,
    leave,
    enterTasks,
    showTasks,
    enterRunner,
    showRunner,
    close,
  };
}

function usePinnedWindow(kind, initialReady = true) {
  const spec = useMemo(() => pinSpec(kind), [kind]);
  const [hidden, setHidden] = useState(false);
  const [ready, setReady] = useState(initialReady);
  const [shown, setShown] = useState(false);
  const root = useRef(null);
  const spot = useRef(undefined);
  const releaseWarm = useRef(null);
  const closeTimer = useRef(null);
  const closing = useRef(false);
  if (spot.current === undefined) spot.current = readSpot(spec);

  useEffect(() => {
    let active = true;
    navigator.locks.request(spec.warm, () => new Promise(resolve => {
      if (!active) resolve();
      else releaseWarm.current = resolve;
    })).catch(() => {});
    return () => {
      active = false;
      clearTimeout(closeTimer.current);
      releaseWarm.current?.();
      releaseWarm.current = null;
    };
  }, [spec]);
  useEffect(() => {
    if (hidden) return;
    let release;
    navigator.locks.request(spec.lock, () => new Promise(resolve => { release = resolve; })).catch(() => {});
    return () => release?.();
  }, [hidden, spec]);

  const place = useCallback(async () => {
    if (!root.current) return;
    const win = zebar.currentWidget().window.tauri;
    const scale = window.devicePixelRatio;
    const width = Math.ceil(root.current.offsetWidth * scale);
    const height = Math.ceil(root.current.offsetHeight * scale);
    if (!width || !height) return;
    if (!spot.current) {
      const [at, size] = [await win.outerPosition(), await win.innerSize()];
      spot.current = { right: at.x + size.width, y: at.y };
    }
    await win.setSize({ type: 'Physical', width, height });
    await win.setPosition({ type: 'Physical', x: spot.current.right - width, y: spot.current.y });
  }, []);

  useEffect(() => {
    if (!ready) return;
    let alive = true;
    (async () => {
      await place().catch(() => {});
      if (!alive) return;
      setShown(true);
      setTimeout(() => post(spec.lock, 'ready'), 80);
    })();
    return () => { alive = false; };
  }, [ready, place, spec]);

  useEffect(() => {
    const observer = new ResizeObserver(() => { place().catch(() => {}); });
    observer.observe(root.current, { box: 'border-box' });
    return () => observer.disconnect();
  }, [place]);

  const drag = useCallback(e => {
    if (e.button !== 0 || e.target.closest('button, input, label') || !spot.current) return;
    const start = { screenX: e.screenX, screenY: e.screenY, ...spot.current };
    const target = e.currentTarget;
    target.setPointerCapture(e.pointerId);
    const win = zebar.currentWidget().window.tauri;
    let busy = false;
    const move = ev => {
      const scale = window.devicePixelRatio;
      spot.current = {
        right: Math.round(start.right + (ev.screenX - start.screenX) * scale),
        y: Math.round(start.y + (ev.screenY - start.screenY) * scale),
      };
      if (busy) return;
      busy = true;
      const width = Math.ceil(root.current.offsetWidth * scale);
      win.setPosition({ type: 'Physical', x: spot.current.right - width, y: spot.current.y })
        .catch(() => {}).finally(() => { busy = false; });
    };
    const end = () => {
      target.removeEventListener('pointermove', move);
      target.removeEventListener('pointerup', end);
      target.removeEventListener('pointercancel', end);
      saveSpot(spec, spot.current);
      place().catch(() => {});
    };
    target.addEventListener('pointermove', move);
    target.addEventListener('pointerup', end);
    target.addEventListener('pointercancel', end);
  }, [place, spec]);

  useEffect(() => {
    const channel = new BroadcastChannel(spec.show);
    channel.onmessage = async () => {
      if (closing.current) return;
      clearTimeout(closeTimer.current);
      spot.current = readSpot(spec);
      setHidden(false);
      await place().catch(() => {});
      await zebar.currentWidget().window.tauri.show().catch(() => {});
      setTimeout(() => post(spec.lock, 'ready'), 80);
    };
    return () => channel.close();
  }, [place, spec]);

  const unpin = useCallback(() => {
    const win = zebar.currentWidget().window.tauri;
    clearTimeout(closeTimer.current);
    const closeNow = () => {
      closing.current = true;
      releaseWarm.current?.();
      releaseWarm.current = null;
      win.close().catch(() => {});
    };
    win.hide().then(() => {
      setHidden(true);
      closeTimer.current = setTimeout(closeNow, 15000);
    }, closeNow);
  }, []);

  return { hidden, shown, setReady, root, drag, unpin };
}

function PinnedMarket() {
  const [settled, setSettled] = useState(false);
  const { hidden, shown, setReady, root, drag, unpin } = usePinnedWindow('market', false);
  const quotes = useJson(hidden ? null : './quotes.json', QUOTES_POLL_MS);
  const market = useJson(hidden ? null : './market.json', MARKET_POLL_MS, quotes?.market);
  const [items, toggleItem] = useBarItems();
  useEffect(() => {
    if (market && settled) setReady(true);
  }, [!!market, settled, setReady]);
  return (
    <div ref={root} className={`mk-pin ${shown ? 'shown' : ''}`}>
      {market && (
        <MarketBoundary key={market.generated}>
          <MarketPanel market={market} quotes={quotes} items={items} onToggleItem={toggleItem} visible left={0} pinned onPin={unpin} onDrag={drag} onSettled={setSettled} />
        </MarketBoundary>
      )}
    </div>
  );
}

function PinnedAi() {
  const { hidden, shown, root, drag, unpin } = usePinnedWindow('ai', true);
  const [settings, updateSettings] = useAiSettings();
  const { providers: aiProviders, lastRefreshAt, refreshing, refresh, refreshIfStale } = useAiUsage({ leader: false });
  useEffect(() => {
    if (!hidden) refreshIfStale();
  }, [hidden, refreshIfStale]);
  return (
    <div ref={root} className={`mk-pin ai-pin ${shown ? 'shown' : ''}`}>
      <AiBoundary>
        <AiPanel
          providers={aiProviders}
          lastRefreshAt={lastRefreshAt}
          refreshing={refreshing}
          settings={settings}
          onUpdateSettings={updateSettings}
          onRefresh={refresh}
          visible={!hidden}
          left={0}
          pinned
          onPin={unpin}
          onDrag={drag}
        />
      </AiBoundary>
    </div>
  );
}

const PlaybackBars = React.memo(function PlaybackBars() {
  return (
    <span className="viz" aria-hidden="true">
      <span />
      <span />
      <span />
    </span>
  );
});

function TaskView({ host, open, close, enter, leave }) {
  const iframe = useRef(null);
  const inner = useRef(null);
  const shown = useRef(open);
  shown.current = open;
  useEffect(() => {
    const win = iframe.current;
    const key = e => { if (e.key === 'Escape' && !win.contentDocument?.querySelector('dialog[open]')) close(); };
    const ready = () => {
      const next = win.contentWindow;
      if (!next?.taskUpdate || inner.current === next) return;
      inner.current = next;
      if (shown.current) host.connect(next);
      next.addEventListener('keydown', key);
      next.document.documentElement.addEventListener('pointerenter', enter);
      next.document.documentElement.addEventListener('pointerleave', leave);
    };
    win.addEventListener('load', ready);
    ready();
    return () => { win.removeEventListener('load', ready); host.visible(false); };
  }, [host, close, enter, leave]);
  useEffect(() => {
    host.visible(open);
    if (open && inner.current) host.connect(inner.current);
    if (!open) inner.current?.document.activeElement?.blur();
  }, [host, open]);
  return <iframe title="시스템 활동 및 프로세스" ref={iframe} src="./task-monitor.html" />;
}

const CPU_ICON = <i className="nf nf-oct-cpu"></i>;
const MEM_ICON = <i className="nf nf-fae-chip"></i>;
const GPU_ICON = (
  <svg width="17" height="13" viewBox="0 0 24 18" fill="currentColor" aria-hidden="true">
    <path d="M1 1h3v2h17a2 2 0 0 1 2 2v7a2 2 0 0 1-2 2H4v2H2V3H1Z
             M12 8.5a3.5 3.5 0 1 0-7 0 3.5 3.5 0 0 0 7 0
             M21 8.5a3.5 3.5 0 1 0-7 0 3.5 3.5 0 0 0 7 0" fillRule="evenodd" />
    <path id="gpu-fan" d="M8.5 8.5Q6 8 7 6q2-1 1.5 2.5Q10 6.5 11 8.5q0 2-2.5 0Q9.5 11 7.5 11q-1.5-1 1-2.5Z" />
    <use href="#gpu-fan" x="9" />
    <path d="M6 15h3v2H6zm4 0h7v2h-7z" />
  </svg>
);

function glazeStructureKey(g) {
  if (!g) return '';
  let s = g.isPaused ? '1|' : '0|';
  for (const m of g.bindingModes || []) s += (m.displayName ?? m.name) + ',';
  s += '|';
  for (const ws of g.currentWorkspaces || []) {
    s += ws.name + ':' + (ws.displayName ?? '') + (ws.hasFocus ? 'F' : '') + (ws.isDisplayed ? 'D' : '') + ',';
  }
  const dw = g.displayedWorkspace;
  s += '|' + (dw ? dw.name + (dw.hasFocus ? 'F' : '') : '') + '|';
  if (dw) {
    const walk = c => {
      if (c.type === 'window') {
        s += c.id + ':' + c.handle + ':' + c.processName + (c.hasFocus ? 'F' : '') + ':' + (c.state?.type ?? '') + ',';
      }
      for (const ch of c.children || []) walk(ch);
    };
    for (const ch of dw.children || []) walk(ch);
  }
  return s;
}

const LeftStrip = React.memo(function LeftStrip({ glazewm }) {
  const displayedWorkspace = glazewm?.displayedWorkspace;
  const displayedWindows = useMemo(() => workspaceWindows(displayedWorkspace), [displayedWorkspace]);
  useEffect(() => writeJumpMap(glazewm), [glazewm]);
  return (
    <div className="left">
      <i className="logo nf nf-fa-windows"></i>
      {glazewm && (
        <div className="workspaces">
          {glazewm.currentWorkspaces.map(ws => (
            <button
              key={ws.name}
              className={`ws ${ws.hasFocus ? 'focused' : ''} ${ws.isDisplayed ? 'displayed' : ''}`}
              onClick={() => glazewm.runCommand(`focus --workspace ${ws.name}`)}
            >
              {ws.displayName ?? ws.name}
            </button>
          ))}
        </div>
      )}
      <SessionStrip />
      {glazewm?.isPaused && (
        <button className="pill paused" onClick={() => glazewm.runCommand('wm-toggle-pause')}>
          PAUSED
        </button>
      )}
      {glazewm?.bindingModes.map(m => (
        <button
          key={m.name}
          className="pill mode"
          onClick={() => glazewm.runCommand(`wm-disable-binding-mode --name ${m.name}`)}
        >
          {m.displayName ?? m.name}
        </button>
      ))}
      {displayedWorkspace && displayedWindows.length > 0 && (
        <div className="windows">
          {displayedWindows.map((win, i) => (
            <button
              key={win.id}
              className={`win ${win.hasFocus ? 'focused' : ''} ${win.state?.type === 'minimized' ? 'minimized' : ''}`}
              title={win.title || win.processName}
              onClick={async () => {
                if (win.state?.type === 'minimized')
                  await glazewm.runCommand('toggle-minimized', win.id);
                glazewm.runCommand(`focus --container-id ${win.id}`);
              }}
            >
              {displayedWorkspace.hasFocus && i < JUMP_HINTS.length && (
                <span className="hint">{JUMP_HINTS[i]}</span>
              )}
              {win.processName.replace(/\.exe$/i, '')}
            </button>
          ))}
        </div>
      )}
    </div>
  );
});

const MediaStat = React.memo(function MediaStat({ media }) {
  if (!media?.currentSession?.title) return null;
  const session = media.currentSession;
  return (
    <button
      className={`stat media ${session.isPlaying ? 'playing' : 'paused'}`}
      onClick={() => media.togglePlayPause()}
      title={`${session.title}${session.artist ? ' — ' + session.artist : ''}`}
    >
      {session.isPlaying ? (
        <PlaybackBars />
      ) : (
        <i className="nf nf-md-pause"></i>
      )}
      <span className="media-title">{session.title}</span>
    </button>
  );
});

const NetworkStat = React.memo(function NetworkStat({ network }) {
  if (!network) return null;
  return (
    <span className="stat network">
      <i className={networkIcon(network)}></i>
      {network.traffic && (
        <span className="traffic">
          <span className="traffic-row up">
            <span className="traffic-label">U</span>{formatRate(network.traffic.transmitted)}
          </span>
          <span className="traffic-row down">
            <span className="traffic-label">D</span>{formatRate(network.traffic.received)}
          </span>
        </span>
      )}
    </span>
  );
});

const SystrayStrip = React.memo(function SystrayStrip({ systray }) {
  const idsKey = (systray?.icons || []).map(i => i.id).join(',');
  const deadTray = useDeadTrayIcons(idsKey);
  const visibleIcons = (systray?.icons || []).filter(
    i => !isBlockedTrayIcon(i.tooltip) && !deadTray.has(i.id),
  );
  if (!visibleIcons.length) return null;
  return (
    <span className="systray">
      {visibleIcons.map(icon => (
        <button
          key={icon.id}
          className="tray-icon"
          title={icon.tooltip}
          onClick={() => { lastTrayClick = Date.now(); systray.onLeftClick(icon.id); }}
          onContextMenu={e => {
            e.preventDefault();
            lastTrayClick = Date.now();
            systray.onRightClick(icon.id);
          }}
        >
          <img src={icon.iconUrl} alt="" />
        </button>
      ))}
    </span>
  );
});

const RightStrip = React.memo(function RightStrip({
  media, cpu, memory, gpu, usageTick, network, audio, battery, systray, dateFormatted,
  runner, runnerTrigger, runnerVisible, enterRunner, showRunner,
  aiProviders, aiSettings, aiTrigger, aiVisible, enterAi, showAi,
  market, quotes, items, marketTrigger, marketVisible, enterMarket, showMarket,
  taskTrigger, tasksVisible, enterTasks, showTasks, leave,
}) {
  const playback = audio?.defaultPlaybackDevice;
  return (
    <div className="right">
      <MediaStat media={media} />
      {cpu && <RunCat cpuUsage={cpu.usage} runner={runner} triggerRef={runnerTrigger} open={runnerVisible}
        onEnter={enterRunner} onLeave={leave} onClick={showRunner} />}
      {AI_BAR_ENABLED && (
        <AiBoundary>
          <AiStat
            providers={aiProviders}
            settings={aiSettings}
            triggerRef={aiTrigger}
            open={aiVisible}
            onEnter={enterAi}
            onLeave={leave}
            onClick={showAi}
          />
        </AiBoundary>
      )}
      {market && <MarketBoundary key={market.generated}><MarketStat market={market} quotes={quotes} items={items} triggerRef={marketTrigger} open={marketVisible} onEnter={enterMarket} onLeave={leave} onClick={showMarket} /></MarketBoundary>}
      <ImeBadge />
      {(cpu || memory || gpu) && (
        <button ref={taskTrigger} className="usage-group divider-left" aria-label="작업 관리자"
          aria-expanded={tasksVisible} aria-controls="task-panel" onPointerEnter={enterTasks}
          onPointerLeave={leave} onClick={showTasks}>
          <UsageStat tick={usageTick} name="CPU" reading={cpu}>{CPU_ICON}</UsageStat>
          <UsageStat tick={usageTick} name="Memory" reading={memory}>{MEM_ICON}</UsageStat>
          <UsageStat tick={usageTick} name="GPU" reading={gpu}>{GPU_ICON}</UsageStat>
        </button>
      )}
      <NetworkStat network={network} />
      {playback && (
        <span className={`stat compact audio divider-left ${playback.isMuted ? 'muted' : ''}`}>
          <i className={volumeIcon(playback)}></i>
          <span className="metric">{Math.round(playback.volume)}%</span>
        </span>
      )}
      {battery && (
        <span className={`stat compact battery ${battery.isCharging ? 'charging' : ''}`}>
          <BatteryIcon percent={battery.chargePercent} charging={battery.isCharging} />
          <span className="metric">{Math.round(battery.chargePercent)}%</span>
        </span>
      )}
      <SystrayStrip systray={systray} />
      {dateFormatted && <span className="clock">{dateFormatted}</span>}
    </div>
  );
});

function App() {
  const [out, setOut] = useState(providers.outputMap);
  useEffect(() => {
    setOut(providers.outputMap);
    if (!SOFT_RENDER) {
      let raf = 0;
      let committed = providers.outputMap;
      let committedKey = glazeStructureKey(committed.glazewm);
      const flush = () => {
        if (raf) { cancelAnimationFrame(raf); raf = 0; }
        framePulse.remove(flush);
        committed = providers.outputMap;
        committedKey = glazeStructureKey(committed.glazewm);
        setOut(committed);
      };
      const unsub = providers.onOutput(() => {
        const next = providers.outputMap;
        const immediate = !committed
          || next.battery !== committed.battery
          || next.media !== committed.media
          || next.audio !== committed.audio
          || next.systray !== committed.systray
          || next.date !== committed.date
          || glazeStructureKey(next.glazewm) !== committedKey;
        if (!immediate) framePulse.add(flush);
        else if (!raf) raf = requestAnimationFrame(flush);
      });
      return () => {
        if (raf) cancelAnimationFrame(raf);
        framePulse.remove(flush);
        if (typeof unsub === 'function') unsub();
      };
    }
    // glazewm emits an event per window-title change — a busy terminal
    // fires several per second, and every repaint is a CPU rasterize on
    // WARP. Trailing 250ms debounce caps renders at 4/s worst-case.
    let id = null;
    const unsub = providers.onOutput(() => {
      if (id) return;
      id = setTimeout(() => { id = null; setOut(providers.outputMap); }, 250);
    });
    return () => { clearTimeout(id); if (typeof unsub === 'function') unsub(); };
  }, []);
  const host = useMemo(() => window.taskMonitorHost ||= startTaskHost(zebar, invoke), []);
  const gpu = useGpu(host);
  const usageTick = Math.floor(performance.now() / statsInterval);
  useWallpaperPalette(host);
  const quotes = useJson('./quotes.json', QUOTES_POLL_MS);
  const market = useJson('./market.json', MARKET_POLL_MS, quotes?.market);
  const [aiSettings, updateAiSettings] = useAiSettings();
  const {
    providers: aiProviders,
    lastRefreshAt: aiLastRefreshAt,
    refreshing: aiRefreshing,
    refresh: aiRefresh,
    refreshIfStale: aiRefreshIfStale,
  } = useAiUsage({ leader: AI_BAR_ENABLED, enabled: AI_BAR_ENABLED });
  const [tasksMounted, setTasksMounted] = useState(false);
  const onConfirmOpen = useCallback(target => {
    if (target === 'tasks') {
      setTasksMounted(true);
      host.warm();
    } else if (target === 'ai') {
      aiRefreshIfStale();
    }
  }, [host, aiRefreshIfStale]);
  const hover = useHoverPanel(onConfirmOpen);
  const [marketWarm, setMarketWarm] = useState(false);
  const [aiWarm, setAiWarm] = useState(false);
  useEffect(() => {
    if (!marketWarm) return;
    if (hover.visible) { setMarketWarm(false); return; }
    const id = setTimeout(() => setMarketWarm(false), HOVER_OPEN_MS + 350);
    return () => clearTimeout(id);
  }, [hover.visible, marketWarm]);
  useEffect(() => {
    if (!aiWarm) return;
    if (hover.aiVisible) { setAiWarm(false); return; }
    const id = setTimeout(() => setAiWarm(false), HOVER_OPEN_MS + 350);
    return () => clearTimeout(id);
  }, [hover.aiVisible, aiWarm]);
  useEffect(() => {
    if (hover.tasksVisible) {
      setTasksMounted(true);
      return;
    }
    if (!tasksMounted) return;
    const id = setTimeout(() => setTasksMounted(false), 20000);
    return () => clearTimeout(id);
  }, [hover.tasksVisible, tasksMounted]);
  const enterMarket = useCallback(() => { setMarketWarm(true); hover.enterMarket(); }, [hover.enterMarket]);
  const showMarket = useCallback(() => { setMarketWarm(true); hover.showMarket(); }, [hover.showMarket]);
  const enterAi = useCallback(() => { setAiWarm(true); hover.enterAi(); }, [hover.enterAi]);
  const showAi = useCallback(() => { setAiWarm(true); aiRefreshIfStale(); hover.showAi(); }, [aiRefreshIfStale, hover.showAi]);
  const [runner, chooseRunner] = useRunner();
  const held = useRef(null);
  if (hover.visible || !held.current) held.current = quotes;
  const [items, toggleItem] = useBarItems();

  return (
    <>
    <div className="app">
      <LeftStrip glazewm={out.glazewm} />
      <RightStrip
        media={out.media}
        cpu={out.cpu}
        memory={out.memory}
        gpu={gpu}
        usageTick={usageTick}
        network={out.network}
        audio={out.audio}
        battery={out.battery}
        systray={out.systray}
        dateFormatted={out.date?.formatted}
        runner={runner}
        runnerTrigger={hover.runnerTrigger}
        runnerVisible={hover.runnerVisible}
        enterRunner={hover.enterRunner}
        showRunner={hover.showRunner}
        aiProviders={aiProviders}
        aiSettings={aiSettings}
        aiTrigger={hover.aiTrigger}
        aiVisible={hover.aiVisible}
        enterAi={enterAi}
        showAi={showAi}
        market={market}
        quotes={quotes}
        items={items}
        marketTrigger={hover.trigger}
        marketVisible={hover.visible}
        enterMarket={enterMarket}
        showMarket={showMarket}
        taskTrigger={hover.taskTrigger}
        tasksVisible={hover.tasksVisible}
        enterTasks={hover.enterTasks}
        showTasks={hover.showTasks}
        leave={hover.leave}
      />
    </div>
    <RunnerPanel panelRef={hover.runnerPanel} open={hover.runnerVisible} left={hover.left} runner={runner}
      onChoose={chooseRunner} onEnter={hover.showRunner} onLeave={hover.leave} />
    <section id="task-panel" ref={hover.taskPanel} aria-label="작업 관리자" aria-hidden={!hover.tasksVisible}
      className={`mk-panel task-panel ${hover.tasksVisible ? 'open' : ''}`} style={{ left: hover.left }}
      onPointerEnter={hover.enterTasks} onPointerLeave={hover.leave}>
      {tasksMounted && <TaskView host={host} open={hover.tasksVisible} close={hover.close} enter={hover.showTasks} leave={hover.leave} />}
    </section>
    {AI_BAR_ENABLED && (
      <AiBoundary>
        <AiPanel
          providers={aiProviders}
          lastRefreshAt={aiLastRefreshAt}
          refreshing={aiRefreshing}
          settings={aiSettings}
          onUpdateSettings={updateAiSettings}
          onRefresh={aiRefresh}
          visible={hover.aiVisible}
          warm={aiWarm}
          left={hover.left}
          panelRef={hover.aiPanel}
          onEnter={hover.enterAi}
          onLeave={hover.leave}
          onPin={hover.pinAi}
        />
      </AiBoundary>
    )}
    {market && (
      <MarketBoundary key={market.generated}>
        <MarketPanel
          market={market}
          quotes={held.current}
          items={items}
          onToggleItem={toggleItem}
          visible={hover.visible}
          warm={marketWarm}
          left={hover.left}
          panelRef={hover.panel}
          onEnter={hover.enterMarket}
          onLeave={hover.leave}
          onPin={hover.pinMarket}
        />
      </MarketBoundary>
    )}
    </>
  );
}
