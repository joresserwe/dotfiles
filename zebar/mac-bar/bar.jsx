const { React, createRoot, invoke, zebar } = window.barVendor;
const { useState, useEffect, useRef, useCallback, useMemo } = React;

// No hardware GPU (e.g. RDP/Citrix VM) → WebView2 rasterizes on CPU via
// WARP ("Basic Render Driver") or SwiftShader; per-frame animation then
// burns a core. gl.RENDERER is masked ("WebKit WebGL") — the real string
// is only exposed through WEBGL_debug_renderer_info.
const SOFT_RENDER = (() => {
  if (window.DOTFILES_PROFILE === 'light') return true;
  try {
    const gl = document.createElement('canvas').getContext('webgl');
    if (!gl) return true;
    const ext = gl.getExtension('WEBGL_debug_renderer_info');
    const renderer = ext && gl.getParameter(ext.UNMASKED_RENDERER_WEBGL);
    gl.getExtension('WEBGL_lose_context')?.loseContext();
    return !renderer || /swiftshader|software|llvmpipe|basic render driver|warp/i.test(renderer);
  } catch { return true; }
})();
if (SOFT_RENDER) document.documentElement.classList.add('soft-render');

const statsInterval = SOFT_RENDER ? 2000 : 1000;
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
  date: { type: 'date', formatting: 'yyyy년 M월 d일 (EEE) HH:mm', locale: 'ko' },
});

const { MARKET_POLL_MS, QUOTES_POLL_MS, useJson, MarketBoundary, MarketStat, MarketPanel, useBarItems } = window.createMarketKit(React);
const { AiBoundary, AiStat, AiPanel, useAiSettings, useAiUsage } = window.createAiKit(React, { zebar, invoke, softRender: SOFT_RENDER });

createRoot(document.getElementById('root')).render(
  WIDGET_NAME === 'market' ? <PinnedMarket /> : WIDGET_NAME === 'ai' ? <PinnedAi /> : <App />,
);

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
];
function isBlockedTrayIcon(tooltip) {
  const t = (tooltip || '').toLowerCase();
  return SYSTRAY_BLOCKLIST.some(b => t.includes(b));
}

// zebar drops a tray icon only on NIM_DELETE, so an app that dies without
// one leaves a ghost and a restart adds a duplicate (glzr-io/zebar#288).
const TRAY_DEAD_ERROR = 'Unable to send event to icon.';
const TRAY_PROBE_MS = 15000;
const TRAY_CLICK_QUIET_MS = 30000;
let lastTrayClick = 0;

function useDeadTrayIcons(idsKey) {
  const [dead, setDead] = useState(() => new Set());
  useEffect(() => {
    let alive = true;
    const probe = async () => {
      const tray = providers.outputMap.systray;
      if (!tray || Date.now() - lastTrayClick < TRAY_CLICK_QUIET_MS) return;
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
      setDead(prev =>
        next.length === prev.size && next.every(id => prev.has(id)) ? prev : new Set(next),
      );
    };
    probe();
    const id = setInterval(probe, TRAY_PROBE_MS);
    return () => { alive = false; clearInterval(id); };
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
  useEffect(() => {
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

function useGpu() {
  const [gpu, setGpu] = useState(null);
  useEffect(() => {
    const topic = 'dotfiles.mac-bar.gpu';
    const channel = new BroadcastChannel(topic);
    const controller = new AbortController();
    const { signal } = controller;
    const stopped = new Promise(resolve => signal.addEventListener('abort', resolve, { once: true }));

    function display(usage) {
      if (usage === null || (Number.isFinite(usage) && usage >= 0 && usage <= 100)) {
        setGpu(prev => (usage === null ? (prev === null ? prev : null) : (prev && prev.usage === usage ? prev : { usage })));
      }
    }
    channel.onmessage = event => display(event.data);
    function publish(usage) {
      if (signal.aborted) return;
      display(usage);
      channel.postMessage(usage);
    }

    async function collect() {
      const cwd = zebar.currentWidget().htmlPath.replace(/[^\\/]+$/, '');
      let sampler;
      let sampled = false;
      let paceTimer = null;
      const extraDelay = Math.max(0, statsInterval - 1000);
      try {
        sampler = await zebar.shellSpawn('powershell.exe',
          ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', '.\\gpu-usage.ps1'], { cwd });
        if (signal.aborted) return false;
        // Zebar 3.0.3 sends "processId" for write/kill; the 3.3.1 desktop commands require "pid".
        const pid = sampler.processId;
        const ended = new Promise(resolve => {
          const next = () => invoke('shell_write', { pid, buffer: '\n' }).catch(resolve);
          const scheduleNext = () => {
            if (extraDelay > 0) paceTimer = setTimeout(next, extraDelay);
            else next();
          };
          sampler.onExit(() => { sampler = null; resolve(); });
          sampler.onStdout(line => {
            if (signal.aborted || !line.trim()) return;
            const usage = Number(line);
            if (Number.isFinite(usage) && usage >= 0 && usage <= 100) {
              sampled = true;
              publish(usage);
            }
            scheduleNext();
          });
          next();
        });
        await Promise.race([ended, stopped]);
      } finally {
        clearTimeout(paceTimer);
        if (sampler) await invoke('shell_kill', { pid: sampler.processId }).catch(() => {});
      }
      return sampled;
    }

    async function ownSampler() {
      publish(null);
      let sampled;
      do {
        sampled = await collect().catch(() => false);
        publish(null);
      } while (sampled && !signal.aborted);
      // Hold the lock on GPU-less PCs so other monitors don't repeat the probe.
      await stopped;
    }
    navigator.locks.request(topic, { signal }, ownSampler).catch(() => {});
    function stop() {
      controller.abort();
      channel.close();
    }
    window.addEventListener('pagehide', stop);
    return () => { window.removeEventListener('pagehide', stop); stop(); };
  }, []);
  return gpu;
}

function useWallpaperPalette() {
  useEffect(() => {
    const topic = 'dotfiles.mac-bar.palette';
    const channel = new BroadcastChannel(topic);
    const controller = new AbortController();
    const { signal } = controller;
    const stopped = new Promise(resolve => signal.addEventListener('abort', resolve, { once: true }));
    const rootStyle = document.documentElement.style;

    async function apply(text) {
      let screens;
      try { screens = JSON.parse(text).screens; } catch { return; }
      if (!Array.isArray(screens)) return;
      const at = await zebar.currentWidget().window.tauri.outerPosition().catch(() => null);
      if (signal.aborted || !at) return;
      const own = screens.find(s => at.x >= s.x && at.x < s.x + s.w && at.y >= s.y && at.y < s.y + s.h);
      for (const [prop, value] of [['--bg-rgb', own?.bg], ['--accent-rgb', own?.accent]]) {
        if (value) rootStyle.setProperty(prop, value);
        else rootStyle.removeProperty(prop);
      }
    }
    channel.onmessage = event => apply(event.data);
    try {
      const saved = localStorage.getItem(topic);
      if (saved) apply(saved);
    } catch {}

    function publish(text) {
      if (signal.aborted) return;
      try { localStorage.setItem(topic, text); } catch {}
      channel.postMessage(text);
      apply(text);
    }

    async function sample() {
      const cwd = zebar.currentWidget().htmlPath.replace(/[^\\/]+$/, '');
      let sampler;
      let heartbeat;
      try {
        sampler = await zebar.shellSpawn('powershell.exe',
          ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', '.\\wallpaper-palette.ps1'], { cwd });
        if (signal.aborted) return;
        const pid = sampler.processId;
        const ended = new Promise(resolve => {
          sampler.onExit(() => { sampler = null; resolve(); });
          heartbeat = setInterval(() => invoke('shell_write', { pid, buffer: '\n' }).catch(resolve), 5000);
        });
        sampler.onStdout(line => { if (line.trim()) publish(line.trim()); });
        await Promise.race([ended, stopped]);
      } finally {
        clearInterval(heartbeat);
        if (sampler) await invoke('shell_kill', { pid: sampler.processId }).catch(() => {});
      }
    }

    async function ownSampler() {
      while (!signal.aborted) {
        const started = Date.now();
        await sample().catch(() => {});
        const backoff = Date.now() - started < 30000 ? 60000 : 5000;
        await Promise.race([stopped, new Promise(resolve => setTimeout(resolve, backoff))]);
      }
    }
    navigator.locks.request(topic, { signal }, ownSampler).catch(() => {});
    function stop() {
      controller.abort();
      channel.close();
    }
    window.addEventListener('pagehide', stop);
    return () => { window.removeEventListener('pagehide', stop); stop(); };
  }, []);
}

function useWatchedFile(name, parse) {
  const [value, setValue] = useState(null);
  useEffect(() => {
    const topic = `dotfiles.mac-bar.watch:${name}`;
    const channel = typeof BroadcastChannel === 'function' ? new BroadcastChannel(topic) : null;
    const controller = new AbortController();
    const { signal } = controller;
    const stopped = new Promise(resolve => signal.addEventListener('abort', resolve, { once: true }));
    let closed = false;
    let watcher = null;
    let timer = null;
    let heartbeat = null;
    let polling = false;
    let latestRaw = '';

    function applyRaw(raw) {
      const trimmed = raw.trim();
      if (!trimmed) return false;
      const v = parse(trimmed);
      if (!closed && v !== undefined) {
        if (trimmed !== latestRaw) {
          latestRaw = trimmed;
          setValue(v);
        }
        return true;
      }
      return false;
    }

    function publishRaw(raw) {
      const trimmed = raw.trim();
      const prevRaw = latestRaw;
      if (applyRaw(trimmed) && trimmed !== prevRaw) {
        channel?.postMessage({ kind: 'state', raw: trimmed });
      }
      return parse(trimmed) !== undefined;
    }

    if (channel) {
      channel.onmessage = ({ data: msg }) => {
        if (!msg || closed) return;
        if (msg.kind === 'state' && typeof msg.raw === 'string') applyRaw(msg.raw);
        else if (msg.kind === 'hello' && latestRaw) channel.postMessage({ kind: 'state', raw: latestRaw });
      };
    }

    async function poll() {
      try {
        const r = await fetch(`./${name}`, { cache: 'no-store' });
        if (r.ok) publishRaw(await r.text());
      } catch { /* AHK may still be starting. */ }
      if (!closed) timer = setTimeout(poll, 400);
    }
    function fallback() {
      if (closed || polling) return;
      polling = true;
      clearTimeout(timer);
      clearInterval(heartbeat);
      if (watcher) invoke('shell_kill', { pid: watcher.processId }).catch(() => {});
      watcher = null;
      poll();
    }
    function killWatcher() {
      clearTimeout(timer);
      clearInterval(heartbeat);
      if (watcher) invoke('shell_kill', { pid: watcher.processId }).catch(() => {});
      watcher = null;
    }
    async function connect() {
      const cwd = zebar.currentWidget().htmlPath.replace(/[^\\/]+$/, '');
      const child = await zebar.shellSpawn('C:\\Program Files\\AutoHotkey\\v2\\AutoHotkey64.exe',
        ['/ErrorStdOut', '.\\watch-state.ahk', name], { cwd });
      watcher = child;
      if (closed) { killWatcher(); return; }
      let received = false;
      const pid = child.processId;
      child.onStdout(line => {
        if (publishRaw(line)) received = true;
      });
      child.onExit(() => {
        clearInterval(heartbeat);
        watcher = null;
        if (closed || polling) return;
        if (received) timer = setTimeout(startLeader, 4000);
        else fallback();
      });
      await invoke('shell_write', { pid, buffer: '\n' });
      heartbeat = setInterval(() => invoke('shell_write', { pid, buffer: '\n' }).catch(() => {}), 10000);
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
      killWatcher();
      controller.abort();
      channel?.close();
    }
    window.addEventListener('pagehide', stop);
    return () => { window.removeEventListener('pagehide', stop); stop(); };
  }, [name, parse]);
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

const CAT_MIN_FPS = 4;
const CAT_MAX_FPS = SOFT_RENDER ? 6 : 30;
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
  useEffect(() => {
    let live = true;
    zebar.currentWidget().window.tauri.outerPosition().then(at => {
      if (!live) return;
      const key = `${RUNNER_KEY}@${at.x},${at.y}`;
      setOwnKey(key);
      setRunner(read(key));
    }, () => {});
    return () => { live = false; };
  }, []);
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

function RunnerSprite({ id, frame }) {
  const runner = window.barRunners.get(id);
  const frames = useRunnerFrames(id);
  const hueStyle = runner.tint && !SOFT_RENDER
    ? { '--cat-hue': `${(Math.floor((performance.now() * CAT_HUE_DEG_PER_MS) / 6) * 6) % 360}deg` }
    : undefined;
  return <img className={runner.tint ? 'runcat' : 'runner-img'} alt=""
    style={hueStyle}
    src={frames[frame % frames.length]} />;
}

const RunnerPanel = React.memo(function RunnerPanel({ panelRef, open, left, runner, onChoose, onEnter, onLeave }) {
  const [frame, setFrame] = useState(0);
  useEffect(() => {
    if (!open) return;
    const id = setInterval(() => setFrame(f => f + 1), SOFT_RENDER ? 160 : 90);
    return () => clearInterval(id);
  }, [open]);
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

const RunCat = React.memo(function RunCat({ cpuUsage, runner, triggerRef, open, onEnter, onLeave, onClick }) {
  const [tick, setTick] = useState(0);
  const frameMs = useRef(0);
  const load = Math.min(100, Math.max(0, cpuUsage ?? 0)) / 100;
  frameMs.current = 1000 / (CAT_MIN_FPS + (CAT_MAX_FPS - CAT_MIN_FPS) * load);
  useEffect(() => {
    let id;
    const step = () => {
      if (!document.hidden) setTick(t => t + 1);
      id = setTimeout(step, frameMs.current);
    };
    id = setTimeout(step, frameMs.current);
    return () => clearTimeout(id);
  }, []);
  return (
    <button ref={triggerRef} className="runner-trigger" aria-label="러너 바꾸기" aria-expanded={open}
      aria-controls="runner-panel" onPointerEnter={onEnter} onPointerLeave={onLeave} onClick={onClick}>
      <RunnerSprite id={runner} frame={tick} />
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

function useHoverPanel() {
  const [active, setActive] = useState(null);
  const [left, setLeft] = useState(0);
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
    const at = await zebar.currentWidget().window.tauri.outerPosition();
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
  if (spot.current === undefined) spot.current = readSpot(spec);

  useEffect(() => {
    navigator.locks.request(spec.warm, () => new Promise(() => {})).catch(() => {});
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
    win.hide().then(() => setHidden(true), () => win.close());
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

const BAR_LEVELS = [0.4, 0.8, 0.55, 1];

function PlaybackBars() {
  const [phase, setPhase] = useState(0);
  useEffect(() => {
    if (SOFT_RENDER) return;
    const id = setInterval(() => setPhase(p => (p + 1) % BAR_LEVELS.length), 250);
    return () => clearInterval(id);
  }, []);
  return (
    <span className="viz" aria-hidden="true">
      {[0, 1, 2].map(i => (
        <span key={i} style={{ transform: `scaleY(${BAR_LEVELS[(phase + i) % BAR_LEVELS.length]})` }} />
      ))}
    </span>
  );
}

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

function App() {
  const [out, setOut] = useState(providers.outputMap);
  useEffect(() => {
    if (!SOFT_RENDER) {
      let raf = 0;
      const unsub = providers.onOutput(() => {
        if (raf) return;
        raf = requestAnimationFrame(() => { raf = 0; setOut(providers.outputMap); });
      });
      return () => { if (raf) cancelAnimationFrame(raf); if (typeof unsub === 'function') unsub(); };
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
  const gpu = useGpu();
  const usageTick = Math.floor(performance.now() / statsInterval);
  useWallpaperPalette();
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
  const hover = useHoverPanel();
  const [marketWarm, setMarketWarm] = useState(false);
  const [aiWarm, setAiWarm] = useState(false);
  const enterMarket = useCallback(() => { setMarketWarm(true); hover.enterMarket(); }, [hover.enterMarket]);
  const showMarket = useCallback(() => { setMarketWarm(true); hover.showMarket(); }, [hover.showMarket]);
  const enterAi = useCallback(() => { setAiWarm(true); aiRefreshIfStale(); hover.enterAi(); }, [aiRefreshIfStale, hover.enterAi]);
  const showAi = useCallback(() => { setAiWarm(true); aiRefreshIfStale(); hover.showAi(); }, [aiRefreshIfStale, hover.showAi]);
  const host = useMemo(() => window.taskMonitorHost ||= startTaskHost(zebar, invoke), []);
  const enterTasks = useCallback(() => { host.warm(); hover.enterTasks(); }, [host, hover.enterTasks]);
  const showTasks = useCallback(() => { host.warm(); hover.showTasks(); }, [host, hover.showTasks]);
  const [runner, chooseRunner] = useRunner();
  const tasksMounted = useRef(false);
  if (hover.tasksVisible) tasksMounted.current = true;
  const held = useRef(null);
  if (hover.visible || !held.current) held.current = quotes;
  const [items, toggleItem] = useBarItems();
  const displayedWorkspace = out.glazewm?.displayedWorkspace;
  const displayedWindows = useMemo(() => workspaceWindows(displayedWorkspace), [displayedWorkspace]);
  useEffect(() => writeJumpMap(out.glazewm), [out.glazewm]);
  const deadTray = useDeadTrayIcons((out.systray?.icons || []).map(i => i.id).join(','));

  return (
    <>
    <div className="app">
      <div className="left">
        <i className="logo nf nf-fa-windows"></i>
        {out.glazewm && (
          <div className="workspaces">
            {out.glazewm.currentWorkspaces.map(ws => (
              <button
                key={ws.name}
                className={`ws ${ws.hasFocus ? 'focused' : ''} ${ws.isDisplayed ? 'displayed' : ''}`}
                onClick={() => out.glazewm.runCommand(`focus --workspace ${ws.name}`)}
              >
                {ws.displayName ?? ws.name}
              </button>
            ))}
          </div>
        )}
        <SessionStrip />
        {out.glazewm?.isPaused && (
          <button className="pill paused" onClick={() => out.glazewm.runCommand('wm-toggle-pause')}>
            PAUSED
          </button>
        )}
        {out.glazewm?.bindingModes.map(m => (
          <button
            key={m.name}
            className="pill mode"
            onClick={() => out.glazewm.runCommand(`wm-disable-binding-mode --name ${m.name}`)}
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
                    await out.glazewm.runCommand('toggle-minimized', win.id);
                  out.glazewm.runCommand(`focus --container-id ${win.id}`);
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

      <div className="right">
        {out.media?.currentSession?.title && (
          <button
            className={`stat media ${out.media.currentSession.isPlaying ? 'playing' : 'paused'}`}
            onClick={() => out.media.togglePlayPause()}
            title={`${out.media.currentSession.title}${out.media.currentSession.artist ? ' — ' + out.media.currentSession.artist : ''}`}
          >
            {out.media.currentSession.isPlaying ? (
              <PlaybackBars />
            ) : (
              <i className="nf nf-md-pause"></i>
            )}
            <span className="media-title">{out.media.currentSession.title}</span>
          </button>
        )}
        {out.cpu && <RunCat cpuUsage={out.cpu.usage} runner={runner} triggerRef={hover.runnerTrigger} open={hover.runnerVisible}
          onEnter={hover.enterRunner} onLeave={hover.leave} onClick={hover.showRunner} />}
        {AI_BAR_ENABLED && (
          <AiBoundary>
            <AiStat
              providers={aiProviders}
              settings={aiSettings}
              triggerRef={hover.aiTrigger}
              open={hover.aiVisible}
              onEnter={enterAi}
              onLeave={hover.leave}
              onClick={showAi}
            />
          </AiBoundary>
        )}
        {market && <MarketBoundary key={market.generated}><MarketStat market={market} quotes={quotes} items={items} triggerRef={hover.trigger} open={hover.visible} onEnter={enterMarket} onLeave={hover.leave} onClick={showMarket} /></MarketBoundary>}
        <ImeBadge />
        {(out.cpu || out.memory || gpu) && (
          <button ref={hover.taskTrigger} className="usage-group divider-left" aria-label="작업 관리자"
            aria-expanded={hover.tasksVisible} aria-controls="task-panel" onPointerEnter={enterTasks}
            onPointerLeave={hover.leave} onClick={showTasks}>
            <UsageStat tick={usageTick} name="CPU" reading={out.cpu}>{CPU_ICON}</UsageStat>
            <UsageStat tick={usageTick} name="Memory" reading={out.memory}>{MEM_ICON}</UsageStat>
            <UsageStat tick={usageTick} name="GPU" reading={gpu}>{GPU_ICON}</UsageStat>
          </button>
        )}
        {out.network && (
          <span className="stat network">
            <i className={networkIcon(out.network)}></i>
            {out.network.traffic && (
              <span className="traffic">
                <span className="traffic-row up">
                  <span className="traffic-label">U</span>{formatRate(out.network.traffic.transmitted)}
                </span>
                <span className="traffic-row down">
                  <span className="traffic-label">D</span>{formatRate(out.network.traffic.received)}
                </span>
              </span>
            )}
          </span>
        )}
        {out.audio?.defaultPlaybackDevice && (
          <span className={`stat compact audio divider-left ${out.audio.defaultPlaybackDevice.isMuted ? 'muted' : ''}`}>
            <i className={volumeIcon(out.audio.defaultPlaybackDevice)}></i>
            <span className="metric">{Math.round(out.audio.defaultPlaybackDevice.volume)}%</span>
          </span>
        )}
        {out.battery && (
          <span className={`stat compact battery ${out.battery.isCharging ? 'charging' : ''}`}>
            <BatteryIcon percent={out.battery.chargePercent} charging={out.battery.isCharging} />
            <span className="metric">{Math.round(out.battery.chargePercent)}%</span>
          </span>
        )}
        {(() => {
          const visibleIcons = (out.systray?.icons || []).filter(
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
                  onClick={() => { lastTrayClick = Date.now(); out.systray.onLeftClick(icon.id); }}
                  onContextMenu={e => {
                    e.preventDefault();
                    lastTrayClick = Date.now();
                    out.systray.onRightClick(icon.id);
                  }}
                >
                  <img src={icon.iconUrl} alt="" />
                </button>
              ))}
            </span>
          );
        })()}
        {out.date && <span className="clock">{out.date.formatted}</span>}
      </div>
    </div>
    <RunnerPanel panelRef={hover.runnerPanel} open={hover.runnerVisible} left={hover.left} runner={runner}
      onChoose={chooseRunner} onEnter={hover.showRunner} onLeave={hover.leave} />
    <section id="task-panel" ref={hover.taskPanel} aria-label="작업 관리자" aria-hidden={!hover.tasksVisible}
      className={`mk-panel task-panel ${hover.tasksVisible ? 'open' : ''}`} style={{ left: hover.left }}
      onPointerEnter={hover.enterTasks} onPointerLeave={hover.leave}>
      {tasksMounted.current && <TaskView host={host} open={hover.tasksVisible} close={hover.close} enter={hover.showTasks} leave={hover.leave} />}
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
