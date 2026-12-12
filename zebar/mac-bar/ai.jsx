window.createAiKit = function createAiKit(React, { zebar, invoke } = {}) {
  const { useState, useEffect, useRef, useCallback } = React;

  const PROVIDERS = [
    { id: 'antigravity', name: 'Antigravity', short: 'AGY', color: '#60a5fa', defaultEnabled: true },
    { id: 'claude', name: 'Claude', short: 'CLD', color: '#f59e6b', defaultEnabled: true },
    { id: 'codex', name: 'Codex', short: 'CDX', color: '#4ade80', defaultEnabled: true },
    { id: 'kiro', name: 'Kiro', short: 'KRO', color: '#c084fc', defaultEnabled: false },
  ];
  const BRAND_COLOR = Object.fromEntries(PROVIDERS.map(p => [p.id, p.color]));

  const STYLES = [
    { id: 'bars', label: '미니 바' },
    { id: 'rings', label: '도넛 링' },
    { id: 'dual', label: '5h·7d' },
    { id: 'mini', label: '초미니' },
  ];
  const STYLE_IDS = STYLES.map(s => s.id);

  const SETTINGS_KEY = 'mac-bar.ai.settings';
  const CACHE_KEY = 'mac-bar.ai.cache';
  const AI_CHANNEL = 'dotfiles.mac-bar.ai';
  const AI_LOCK = 'dotfiles.mac-bar.ai-collector';
  const AI_POLL_MS = 300_000;
  const AI_STALE_MS = 180_000;
  const AI_TIMEOUT_MS = 35_000;

  const DEFAULT_SETTINGS = {
    style: 'bars',
    showReset: false,
    showUsed: true,
    enabled: { antigravity: true, claude: true, codex: true, kiro: false },
  };

  const BRAND_ICONS = {
    antigravity: (
      <svg viewBox="0 0 16 16" fill="currentColor" aria-hidden="true">
        <path d="M8 1.4C10.5 4.2 12.8 8.7 14 14.3c-1.8-.8-3.2-2-4.4-3.5-.9-1.1-2.3-1.1-3.2 0-1.2 1.5-2.6 2.7-4.4 3.5C3.2 8.7 5.5 4.2 8 1.4Z" />
      </svg>
    ),
    claude: (
      <svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true">
        <path d="m4.7144 15.9555 4.7174-2.6471.079-.2307-.079-.1275h-.2307l-.7893-.0486-2.6956-.0729-2.3375-.0971-2.2646-.1214-.5707-.1215-.5343-.7042.0546-.3522.4797-.3218.686.0608 1.5179.1032 2.2767.1578 1.6514.0972 2.4468.255h.3886l.0546-.1579-.1336-.0971-.1032-.0972L6.973 9.8356l-2.55-1.6879-1.3356-.9714-.7225-.4918-.3643-.4614-.1578-1.0078.6557-.7225.8803.0607.2246.0607.8925.686 1.9064 1.4754 2.4893 1.8336.3643.3035.1457-.1032.0182-.0728-.164-.2733-1.3539-2.4467-1.445-2.4893-.6435-1.032-.17-.6194c-.0607-.255-.1032-.4674-.1032-.7285L6.287.1335 6.6997 0l.9957.1336.419.3642.6192 1.4147 1.0018 2.2282 1.5543 3.0296.4553.8985.2429.8318.091.255h.1579v-.1457l.1275-1.706.2368-2.0947.2307-2.6957.0789-.7589.3764-.9107.7468-.4918.5828.2793.4797.686-.0668.4433-.2853 1.8517-.5586 2.9021-.3643 1.9429h.2125l.2429-.2429.9835-1.3053 1.6514-2.0643.7286-.8196.85-.9046.5464-.4311h1.0321l.759 1.1293-.34 1.1657-1.0625 1.3478-.8804 1.1414-1.2628 1.7-.7893 1.36.0729.1093.1882-.0183 2.8535-.607 1.5421-.2794 1.8396-.3157.8318.3886.091.3946-.3278.8075-1.967.4857-2.3072.4614-3.4364.8136-.0425.0304.0486.0607 1.5482.1457.6618.0364h1.621l3.0175.2247.7892.522.4736.6376-.079.4857-1.2142.6193-1.6393-.3886-3.825-.9107-1.3113-.3279h-.1822v.1093l1.0929 1.0686 2.0035 1.8092 2.5075 2.3314.1275.5768-.3218.4554-.34-.0486-2.2039-1.6575-.85-.7468-1.9246-1.621h-.1275v.17l.4432.6496 2.3436 3.5214.1214 1.0807-.17.3521-.6071.2125-.6679-.1214-1.3721-1.9246L14.38 17.959l-1.1414-1.9428-.1397.079-.674 7.2552-.3156.3703-.7286.2793-.6071-.4614-.3218-.7468.3218-1.4753.3886-1.9246.3157-1.53.2853-1.9004.17-.6314-.0121-.0425-.1397.0182-1.4328 1.9672-2.1796 2.9446-1.7243 1.8456-.4128.164-.7164-.3704.0667-.6618.4008-.5889 2.386-3.0357 1.4389-1.882.929-1.0868-.0062-.1579h-.0546l-6.3385 4.1164-1.1293.1457-.4857-.4554.0608-.7467.2307-.2429 1.9064-1.3114Z" />
      </svg>
    ),
    codex: (
      <svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true">
        <path d="M22.2819 9.8211a5.9847 5.9847 0 0 0-.5157-4.9108 6.0462 6.0462 0 0 0-6.5098-2.9A6.0651 6.0651 0 0 0 4.9807 4.1818a5.9847 5.9847 0 0 0-3.9977 2.9 6.0462 6.0462 0 0 0 .7427 7.0966 5.98 5.98 0 0 0 .511 4.9107 6.051 6.051 0 0 0 6.5146 2.9001A5.9847 5.9847 0 0 0 13.2599 24a6.0557 6.0557 0 0 0 5.7718-4.2058 5.9894 5.9894 0 0 0 3.9977-2.9001 6.0557 6.0557 0 0 0-.7475-7.0729zm-9.022 12.6081a4.4755 4.4755 0 0 1-2.8764-1.0408l.1419-.0804 4.7783-2.7582a.7948.7948 0 0 0 .3927-.6813v-6.7369l2.02 1.1686a.071.071 0 0 1 .038.052v5.5826a4.504 4.504 0 0 1-4.4945 4.4944zm-9.6607-4.1254a4.4708 4.4708 0 0 1-.5346-3.0137l.142.0852 4.783 2.7582a.7712.7712 0 0 0 .7806 0l5.8428-3.3685v2.3324a.0804.0804 0 0 1-.0332.0615L9.74 19.9502a4.4992 4.4992 0 0 1-6.1408-1.6464zM2.3408 7.8956a4.485 4.485 0 0 1 2.3655-1.9728V11.6a.7664.7664 0 0 0 .3879.6765l5.8144 3.3543-2.0201 1.1685a.0757.0757 0 0 1-.071 0l-4.8303-2.7865A4.504 4.504 0 0 1 2.3408 7.872zm16.5963 3.8558L13.1038 8.364 15.1192 7.2a.0757.0757 0 0 1 .071 0l4.8303 2.7913a4.4944 4.4944 0 0 1-.6765 8.1042v-5.6772a.79.79 0 0 0-.407-.667zm2.0107-3.0231l-.142-.0852-4.7735-2.7818a.7759.7759 0 0 0-.7854 0L9.409 9.2297V6.8974a.0662.0662 0 0 1 .0284-.0615l4.8303-2.7866a4.4992 4.4992 0 0 1 6.6802 4.66zM8.3065 12.863l-2.02-1.1638a.0804.0804 0 0 1-.038-.0567V6.0742a4.4992 4.4992 0 0 1 7.3757-3.4537l-.142.0805L8.704 5.459a.7948.7948 0 0 0-.3927.6813zm1.0976-2.3654l2.602-1.4998 2.6069 1.4998v2.9994l-2.5974 1.4997-2.6067-1.4997Z" />
      </svg>
    ),
    kiro: (
      <svg viewBox="0 0 24 24" aria-hidden="true">
        <path fill="currentColor" d="M6.23 18.27C3.87 23.49 8.9 24.81 12.6 21.75C13.69 25.18 17.77 22.62 19.24 19.96C22.47 14.1 21.16 8.13 20.83 6.9C18.54 -1.5 7.06 -1.51 5.09 6.94C4.63 8.42 4.62 10.11 4.36 11.85C4.24 12.74 4.14 13.3 3.8 14.22C3.6 14.76 3.34 15.23 2.91 16.03C2.25 17.27 2.53 19.65 5.92 18.41L6.24 18.27H6.23Z" />
        <ellipse cx="13.08" cy="8.74" rx="1.44" ry="2.3" fill="#14111a" />
        <ellipse cx="16.96" cy="8.74" rx="1.44" ry="2.3" fill="#14111a" />
      </svg>
    ),
  };

  function BrandIcon({ id }) {
    return BRAND_ICONS[id] || BRAND_ICONS.codex;
  }

  class AiBoundary extends React.Component {
    state = { failed: false };
    static getDerivedStateFromError() { return { failed: true }; }
    render() { return this.state.failed ? null : this.props.children; }
  }

  function normalizeSettings(raw) {
    const src = raw && typeof raw === 'object' ? raw : {};
    const enabledSrc = src.enabled && typeof src.enabled === 'object' ? src.enabled : {};
    const enabled = {};
    for (const p of PROVIDERS) {
      enabled[p.id] = typeof enabledSrc[p.id] === 'boolean' ? enabledSrc[p.id] : p.defaultEnabled !== false;
    }
    return {
      style: STYLE_IDS.includes(src.style) ? src.style : DEFAULT_SETTINGS.style,
      showReset: typeof src.showReset === 'boolean' ? src.showReset : DEFAULT_SETTINGS.showReset,
      showUsed: typeof src.showUsed === 'boolean' ? src.showUsed : DEFAULT_SETTINGS.showUsed,
      enabled,
    };
  }

  function readSettings() {
    try {
      const raw = localStorage.getItem(SETTINGS_KEY);
      return raw ? normalizeSettings(JSON.parse(raw)) : DEFAULT_SETTINGS;
    } catch {
      return DEFAULT_SETTINGS;
    }
  }

  function useAiSettings() {
    const [settings, setSettings] = useState(readSettings);
    useEffect(() => {
      const sync = e => {
        if (e.key !== SETTINGS_KEY) return;
        try {
          setSettings(e.newValue ? normalizeSettings(JSON.parse(e.newValue)) : readSettings());
        } catch {
          setSettings(readSettings());
        }
      };
      window.addEventListener('storage', sync);
      return () => window.removeEventListener('storage', sync);
    }, []);
    const updateSettings = useCallback(patch => {
      const base = readSettings();
      const next = normalizeSettings({
        ...base,
        ...patch,
        enabled: patch.enabled ? { ...base.enabled, ...patch.enabled } : base.enabled,
      });
      const serialized = JSON.stringify(next);
      setSettings(next);
      try { localStorage.setItem(SETTINGS_KEY, serialized); } catch {}
      window.dispatchEvent(new StorageEvent('storage', { key: SETTINGS_KEY, newValue: serialized }));
    }, []);
    return [settings, updateSettings];
  }

  function emptyProvider(spec) {
    return {
      id: spec.id,
      name: spec.name,
      short: spec.short,
      plan: null,
      h5: null,
      d7: null,
      updatedAt: null,
      error: null,
      loading: true,
    };
  }

  function normalizeWindow(win) {
    if (!win || typeof win !== 'object') return null;
    const pct = Number(win.usedPercent);
    if (!Number.isFinite(pct)) return null;
    const mins = Number(win.windowMinutes);
    return {
      usedPercent: pct,
      resetsAt: typeof win.resetsAt === 'string' && win.resetsAt ? win.resetsAt : null,
      windowMinutes: Number.isFinite(mins) ? mins : null,
    };
  }

  function readCache() {
    try {
      const raw = JSON.parse(localStorage.getItem(CACHE_KEY));
      if (raw && Array.isArray(raw.providers)) {
        const byId = new Map(raw.providers.filter(p => p && p.id).map(p => [p.id, p]));
        const providers = PROVIDERS.map(spec => {
          const item = byId.get(spec.id);
          if (!item) return emptyProvider(spec);
          return {
            id: spec.id,
            name: spec.name,
            short: spec.short,
            plan: typeof item.plan === 'string' && item.plan ? item.plan : null,
            h5: normalizeWindow(item.h5),
            d7: normalizeWindow(item.d7),
            updatedAt: typeof item.updatedAt === 'string' && item.updatedAt ? item.updatedAt : null,
            error: typeof item.error === 'string' && item.error ? item.error : null,
            loading: false,
          };
        });
        const lastRefreshAt = typeof raw.lastRefreshAt === 'string' && raw.lastRefreshAt ? raw.lastRefreshAt : null;
        return { providers, lastRefreshAt };
      }
    } catch {}
    return { providers: PROVIDERS.map(emptyProvider), lastRefreshAt: null };
  }

  function parsePayload(rawText, prevProviders) {
    const trimmed = (rawText || '').trim();
    if (!trimmed) return null;
    let payload = null;
    try {
      payload = JSON.parse(trimmed);
    } catch {
      const lines = trimmed.split(/\r?\n/);
      for (let i = lines.length - 1; i >= 0; i--) {
        const line = lines[i].trim();
        if (line.startsWith('{') || line.startsWith('[')) {
          try { payload = JSON.parse(line); break; } catch {}
        }
      }
    }
    if (!payload || typeof payload !== 'object') return null;

    let entries = null;
    if (Array.isArray(payload)) entries = payload;
    else if (Array.isArray(payload.providers)) entries = payload.providers;
    else entries = PROVIDERS.map(s => (payload[s.id] ? { id: s.id, ...payload[s.id] } : null)).filter(Boolean);
    if (!entries.length) return null;

    const byId = new Map(entries.filter(p => p && p.id).map(p => [p.id, p]));
    const prevById = new Map((prevProviders || []).map(p => [p.id, p]));
    const providers = PROVIDERS.map(spec => {
      const item = byId.get(spec.id);
      const prev = prevById.get(spec.id);
      if (!item) {
        return prev ? { ...prev, loading: false } : { ...emptyProvider(spec), loading: false };
      }
      const h5 = normalizeWindow(item.h5);
      const d7 = normalizeWindow(item.d7);
      const err = typeof item.error === 'string' && item.error ? item.error : null;
      const keepPrev = Boolean(err && !h5 && !d7 && prev);
      return {
        id: spec.id,
        name: spec.name,
        short: spec.short,
        plan: typeof item.plan === 'string' && item.plan ? item.plan : (keepPrev ? prev.plan : null),
        h5: h5 ?? (keepPrev ? prev.h5 : null),
        d7: d7 ?? (keepPrev ? prev.d7 : null),
        updatedAt: typeof item.updatedAt === 'string' && item.updatedAt ? item.updatedAt : (keepPrev ? prev.updatedAt : null),
        error: err,
        loading: false,
      };
    });
    const lastRefreshAt = (typeof payload.lastRefreshAt === 'string' && payload.lastRefreshAt)
      || (typeof payload.updatedAt === 'string' && payload.updatedAt)
      || new Date().toISOString();
    return { providers, lastRefreshAt };
  }

  function isStaleTimestamp(iso) {
    if (!iso) return true;
    const ts = Date.parse(iso);
    return !Number.isFinite(ts) || Date.now() - ts > AI_STALE_MS;
  }

  function useAiUsage({ leader = true, enabled = true } = {}) {
    const [state, setState] = useState(() => ({ ...readCache(), refreshing: false }));
    const stateRef = useRef(state);
    stateRef.current = state;
    const actionsRef = useRef({ refresh: () => {}, refreshIfStale: () => {} });

    useEffect(() => {
      if (!enabled) return;
      const channel = typeof BroadcastChannel === 'function' ? new BroadcastChannel(AI_CHANNEL) : null;
      const controller = new AbortController();
      const { signal } = controller;
      const stopped = new Promise(resolve => signal.addEventListener('abort', resolve, { once: true }));
      let alive = true;
      let isLeader = false;
      let collecting = false;
      let wakeLeader = null;
      let wakeHidden = null;
      let pendingWake = false;
      let pendingForce = false;
      let didInitial = false;
      let gotLiveBroadcast = false;
      let timer = null;

      function applyState(next) {
        if (!alive) return;
        stateRef.current = next;
        setState(next);
      }

      function applyRefreshing(refreshing) {
        if (!alive || stateRef.current.refreshing === refreshing) return;
        applyState({ ...stateRef.current, refreshing });
      }

      function triggerWake(onlyIfStale) {
        if (onlyIfStale && !isStaleTimestamp(stateRef.current.lastRefreshAt)) return;
        if (!onlyIfStale) pendingForce = true;
        else pendingWake = true;
        if (collecting) return;
        if (wakeLeader) wakeLeader();
        if (!onlyIfStale && wakeHidden) wakeHidden();
      }

      actionsRef.current = {
        refresh: () => {
          if (isLeader) triggerWake(false);
          else {
            if (leader) triggerWake(false);
            channel?.postMessage({ kind: 'refresh' });
          }
        },
        refreshIfStale: () => {
          if (!isStaleTimestamp(stateRef.current.lastRefreshAt)) return;
          if (isLeader) triggerWake(true);
          else {
            if (leader) triggerWake(true);
            channel?.postMessage({ kind: 'refresh-if-stale' });
          }
        },
      };

      if (channel) {
        channel.onmessage = ({ data: msg }) => {
          if (!msg || !alive) return;
          if (msg.kind === 'state' && Array.isArray(msg.providers)) {
            gotLiveBroadcast = true;
            applyState({
              providers: msg.providers,
              lastRefreshAt: msg.lastRefreshAt ?? null,
              refreshing: Boolean(msg.refreshing),
            });
          } else if (msg.kind === 'status') {
            applyRefreshing(Boolean(msg.refreshing));
          } else if (msg.kind === 'hello' && isLeader) {
            const cur = stateRef.current;
            channel.postMessage({
              kind: 'state',
              providers: cur.providers,
              lastRefreshAt: cur.lastRefreshAt,
              refreshing: cur.refreshing,
            });
          } else if (msg.kind === 'refresh' && (isLeader || (leader && document.hidden))) {
            triggerWake(false);
          } else if (msg.kind === 'refresh-if-stale' && isLeader) {
            triggerWake(true);
          }
        };
      }

      async function collectOnce() {
        if (signal.aborted || !zebar) return;
        const enabledIds = PROVIDERS
          .filter(p => readSettings().enabled[p.id] !== false)
          .map(p => p.id);
        if (!enabledIds.length) {
          const providers = stateRef.current.providers.map(p => ({ ...p, error: null, loading: false }));
          const next = { providers, lastRefreshAt: stateRef.current.lastRefreshAt, refreshing: false };
          applyState(next);
          channel?.postMessage({ kind: 'state', ...next });
          return;
        }
        collecting = true;
        applyRefreshing(true);
        channel?.postMessage({ kind: 'status', refreshing: true });

        const cwd = zebar.currentWidget().htmlPath.replace(/[^\\/]+$/, '');
        let sampler = null;
        let timedOut = false;
        let timeoutId = null;
        const outLines = [];
        const errLines = [];
        try {
          sampler = await zebar.shellSpawn(
            'powershell.exe',
            [
              '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
              '-File', '.\\ai-usage.ps1', '-Providers', enabledIds.join(','),
            ],
            { cwd },
          );
          if (signal.aborted) return;
          const pid = sampler.processId;
          const ended = new Promise(resolve => {
            sampler.onStdout(line => { outLines.push(line); });
            sampler.onStderr?.(line => { errLines.push(line); });
            sampler.onExit(() => { sampler = null; resolve(); });
          });
          const timeout = new Promise(resolve => {
            timeoutId = setTimeout(() => {
              timedOut = true;
              if (sampler && invoke) {
                const killPid = sampler.processId ?? pid;
                sampler = null;
                invoke('shell_kill', { pid: killPid }).catch(() => {});
              }
              resolve();
            }, AI_TIMEOUT_MS);
          });
          await Promise.race([ended, stopped, timeout]);
        } catch (err) {
          errLines.push(String(err?.message ?? err));
        } finally {
          clearTimeout(timeoutId);
          if (sampler && invoke) {
            await invoke('shell_kill', { pid: sampler.processId }).catch(() => {});
            sampler = null;
          }
          collecting = false;
        }
        if (signal.aborted) return;

        const parsed = !timedOut ? parsePayload(outLines.join('\n'), stateRef.current.providers) : null;
        if (parsed) {
          const next = { providers: parsed.providers, lastRefreshAt: parsed.lastRefreshAt, refreshing: false };
          try {
            localStorage.setItem(CACHE_KEY, JSON.stringify({ providers: parsed.providers, lastRefreshAt: parsed.lastRefreshAt }));
          } catch {}
          applyState(next);
          channel?.postMessage({ kind: 'state', ...next });
        } else {
          const fallbackErr = timedOut
            ? '조회 시간 초과'
            : (errLines.join(' ').trim().slice(0, 80) || '응답 파싱 실패');
          const enabledSet = new Set(enabledIds);
          const providers = stateRef.current.providers.map(p => ({
            ...p,
            error: enabledSet.has(p.id) ? (p.error || fallbackErr) : null,
            loading: false,
          }));
          const next = { providers, lastRefreshAt: stateRef.current.lastRefreshAt, refreshing: false };
          applyState(next);
          channel?.postMessage({ kind: 'state', ...next });
        }
      }

      const waitVisible = () => new Promise(resolve => {
        if (!document.hidden || pendingForce || signal.aborted) { resolve(); return; }
        const onVis = () => {
          if (!document.hidden || pendingForce || signal.aborted) done();
        };
        const done = () => {
          document.removeEventListener('visibilitychange', onVis);
          signal.removeEventListener('abort', done);
          wakeHidden = null;
          resolve();
        };
        wakeHidden = done;
        document.addEventListener('visibilitychange', onVis);
        signal.addEventListener('abort', done, { once: true });
      });

      const waitInterval = waitMs => new Promise(resolve => {
        const onHide = () => {
          if (document.hidden && !pendingForce) finish();
        };
        const finish = () => {
          document.removeEventListener('visibilitychange', onHide);
          signal.removeEventListener('abort', finish);
          clearTimeout(timer);
          resolve();
        };
        wakeLeader = finish;
        document.addEventListener('visibilitychange', onHide);
        signal.addEventListener('abort', finish, { once: true });
        timer = setTimeout(finish, waitMs);
      });

      async function runLeaderSession() {
        isLeader = true;
        const cur = stateRef.current;
        if (cur.lastRefreshAt) {
          channel?.postMessage({
            kind: 'state',
            providers: cur.providers,
            lastRefreshAt: cur.lastRefreshAt,
            refreshing: false,
          });
        }
        try {
          while (!signal.aborted) {
            if (document.hidden && !pendingForce) break;
            if ((didInitial || gotLiveBroadcast) && !pendingWake && !pendingForce) {
              const ts = Date.parse(stateRef.current.lastRefreshAt || '');
              const elapsed = Number.isFinite(ts) ? Date.now() - ts : Infinity;
              if (elapsed >= 0 && elapsed < AI_POLL_MS - 1000) {
                await Promise.race([stopped, waitInterval(AI_POLL_MS - elapsed)]);
                wakeLeader = null;
                if (signal.aborted) break;
                if (document.hidden && !pendingForce) break;
              }
            }
            pendingWake = false;
            pendingForce = false;
            didInitial = true;
            await collectOnce();
            if (pendingWake || pendingForce || signal.aborted) continue;
            if (document.hidden) break;
            await Promise.race([stopped, waitInterval(AI_POLL_MS)]);
            wakeLeader = null;
          }
        } finally {
          isLeader = false;
        }
      }

      if (leader && navigator.locks) {
        (async () => {
          while (!signal.aborted) {
            if (document.hidden && !pendingForce) {
              await waitVisible();
              if (signal.aborted) break;
            }
            await navigator.locks.request(AI_LOCK, { signal }, runLeaderSession).catch(() => {});
          }
        })();
      } else if (leader) {
        (async () => {
          while (!signal.aborted) {
            if (document.hidden && !pendingForce) {
              await waitVisible();
              if (signal.aborted) break;
            }
            await runLeaderSession().catch(() => {});
          }
        })();
      }
      channel?.postMessage({ kind: 'hello' });

      function stop() {
        if (!alive) return;
        alive = false;
        clearTimeout(timer);
        if (isLeader && stateRef.current.refreshing) {
          channel?.postMessage({ kind: 'status', refreshing: false });
        }
        controller.abort();
        channel?.close();
      }
      window.addEventListener('pagehide', stop);
      return () => { window.removeEventListener('pagehide', stop); stop(); };
    }, [leader, enabled]);

    const refresh = useCallback(() => actionsRef.current.refresh(), []);
    const refreshIfStale = useCallback(() => actionsRef.current.refreshIfStale(), []);

    return {
      providers: state.providers,
      lastRefreshAt: state.lastRefreshAt,
      refreshing: state.refreshing,
      refresh,
      refreshIfStale,
    };
  }

  function useMinuteTick(active) {
    const [, setTick] = useState(0);
    useEffect(() => {
      if (!active) return;
      const bump = () => { if (!document.hidden) setTick(t => t + 1); };
      const id = setInterval(bump, 60_000);
      document.addEventListener('visibilitychange', bump);
      return () => {
        clearInterval(id);
        document.removeEventListener('visibilitychange', bump);
      };
    }, [active]);
  }

  function displayPct(win, showUsed) {
    if (!win) return null;
    const used = Math.max(0, Math.min(100, Math.round(win.usedPercent)));
    return showUsed ? used : 100 - used;
  }

  function severityClass(win) {
    if (!win) return '';
    if (win.usedPercent >= 85) return 'hot';
    if (win.usedPercent >= 60) return 'warm';
    return '';
  }

  function primaryWindow(p) {
    if (p.h5 && p.d7) return p.d7.usedPercent >= p.h5.usedPercent ? p.d7 : p.h5;
    return p.h5 || p.d7;
  }

  function d7Labels(p) {
    const mins = p?.d7?.windowMinutes;
    const monthly = p?.id === 'kiro' || (Number.isFinite(mins) && mins >= 28 * 1440);
    return monthly ? { short: '1M', long: '월간' } : { short: '1w', long: '주간' };
  }

  function formatShortReset(iso) {
    if (!iso) return '';
    const diffSec = Math.floor((new Date(iso).getTime() - Date.now()) / 1000);
    if (!Number.isFinite(diffSec) || diffSec <= 0) return '곧';
    const mins = Math.ceil(diffSec / 60);
    if (mins < 60) return `${mins}m`;
    const hours = Math.floor(mins / 60);
    if (hours < 24) return `${hours}h`;
    const days = Math.floor(hours / 24);
    const remH = hours % 24;
    return remH > 0 ? `${days}d${remH}h` : `${days}d`;
  }

  function formatLongReset(iso) {
    if (!iso) return { rel: '-', abs: '' };
    const date = new Date(iso);
    const diffSec = Math.floor((date.getTime() - Date.now()) / 1000);
    if (!Number.isFinite(diffSec)) return { rel: '-', abs: '' };

    let rel;
    if (diffSec <= 0) {
      rel = '곧 초기화';
    } else {
      const totalMin = Math.ceil(diffSec / 60);
      if (totalMin < 60) {
        rel = `${totalMin}분 후`;
      } else {
        const totalH = Math.floor(totalMin / 60);
        const remM = totalMin % 60;
        if (totalH < 24) {
          rel = remM > 0 ? `${totalH}시간 ${remM}분 후` : `${totalH}시간 후`;
        } else {
          const days = Math.floor(totalH / 24);
          const remH = totalH % 24;
          rel = remH > 0 ? `${days}일 ${remH}시간 후` : `${days}일 후`;
        }
      }
    }

    const now = new Date();
    const sameDay = date.getFullYear() === now.getFullYear()
      && date.getMonth() === now.getMonth()
      && date.getDate() === now.getDate();
    const hh = String(date.getHours()).padStart(2, '0');
    const mm = String(date.getMinutes()).padStart(2, '0');
    const abs = sameDay
      ? `${hh}:${mm}`
      : `${date.getMonth() + 1}/${date.getDate()} ${hh}:${mm}`;
    return { rel, abs };
  }

  function formatAgo(iso) {
    if (!iso) return '갱신 중…';
    const diffSec = Math.floor((Date.now() - new Date(iso).getTime()) / 1000);
    if (!Number.isFinite(diffSec) || diffSec < 45) return '방금 전';
    const mins = Math.floor(diffSec / 60);
    if (mins < 60) return `${mins}분 전`;
    return `${Math.floor(mins / 60)}시간 전`;
  }

  function RingSvg({ provider, color }) {
    const { h5, d7 } = provider;
    const trackColor = 'rgba(255,255,255,0.18)';
    if (h5 && d7) {
      const rOut = 8.1;
      const cOut = 2 * Math.PI * rOut;
      const fOut = cOut * (1 - Math.max(0, Math.min(100, h5.usedPercent)) / 100);
      const rIn = 5.9;
      const cIn = 2 * Math.PI * rIn;
      const fIn = cIn * (1 - Math.max(0, Math.min(100, d7.usedPercent)) / 100);
      return (
        <svg viewBox="0 0 20 20" aria-hidden="true">
          <circle cx="10" cy="10" r={rOut} fill="none" stroke={trackColor} strokeWidth="1.8" />
          <circle
            cx="10"
            cy="10"
            r={rOut}
            fill="none"
            stroke={color}
            strokeWidth="1.8"
            strokeLinecap="round"
            strokeDasharray={cOut.toFixed(2)}
            strokeDashoffset={fOut.toFixed(2)}
            transform="rotate(-90 10 10)"
          />
          <circle cx="10" cy="10" r={rIn} fill="none" stroke={trackColor} strokeWidth="1.5" />
          <circle
            cx="10"
            cy="10"
            r={rIn}
            fill="none"
            stroke={color}
            strokeWidth="1.5"
            strokeOpacity="0.68"
            strokeLinecap="round"
            strokeDasharray={cIn.toFixed(2)}
            strokeDashoffset={fIn.toFixed(2)}
            transform="rotate(-90 10 10)"
          />
        </svg>
      );
    }
    const win = h5 || d7;
    const pct = win ? Math.max(0, Math.min(100, win.usedPercent)) : 0;
    const r = 7.6;
    const c = 2 * Math.PI * r;
    const f = c * (1 - pct / 100);
    return (
      <svg viewBox="0 0 20 20" aria-hidden="true">
        <circle cx="10" cy="10" r={r} fill="none" stroke={trackColor} strokeWidth="2.2" />
        <circle
          cx="10"
          cy="10"
          r={r}
          fill="none"
          stroke={color}
          strokeWidth="2.2"
          strokeLinecap="round"
          strokeDasharray={c.toFixed(2)}
          strokeDashoffset={f.toFixed(2)}
          transform="rotate(-90 10 10)"
        />
      </svg>
    );
  }

  function BarItem({ provider: p, settings }) {
    const color = BRAND_COLOR[p.id] || '#60a5fa';
    const main = primaryWindow(p);
    const pct = displayPct(main, settings.showUsed);
    const pctTxt = pct === null ? (p.loading ? '…' : '–') : `${pct}%`;
    const sev = severityClass(main);
    const rstTxt = settings.showReset && main ? formatShortReset(main.resetsAt) : '';
    const noRst = settings.showReset ? '' : 'no-reset';

    if (settings.style === 'rings') {
      return (
        <span className={`ai-item-rings ${noRst}`} style={{ '--ai-brand': color }} aria-hidden="true">
          <span className="ai-ring-box">
            <RingSvg provider={p} color={color} />
            <span className="ai-ring-ico"><BrandIcon id={p.id} /></span>
          </span>
          <span className="ai-meta">
            <span className={`ai-pct ${sev}`}>{pctTxt}</span>
            {settings.showReset && <span className="ai-rst">{rstTxt}</span>}
          </span>
        </span>
      );
    }

    if (settings.style === 'dual') {
      const pairs = [['h5', '5h', p.h5], ['d7', d7Labels(p).short, p.d7]].filter(([, , win]) => Boolean(win));
      return (
        <span className={`ai-item-dual ${noRst}`} style={{ '--ai-brand': color }} aria-hidden="true">
          <span className="ai-brand-ico"><BrandIcon id={p.id} /></span>
          <span className="ai-rows">
            {pairs.length > 0 ? pairs.map(([cls, tag, win]) => (
              <span key={cls} className={`ai-r ${cls}`}>
                <span className="ai-wtag">{tag}</span>
                <span className={`ai-val ${severityClass(win)}`}>{displayPct(win, settings.showUsed)}%</span>
                {settings.showReset && <span className="ai-rst">{formatShortReset(win.resetsAt)}</span>}
              </span>
            )) : (
              <span className="ai-r">
                <span className="ai-wtag">–</span>
                <span className="ai-val dim">{p.loading ? '…' : '–'}</span>
                {settings.showReset && <span className="ai-rst" />}
              </span>
            )}
          </span>
        </span>
      );
    }

    if (settings.style === 'mini') {
      return (
        <span className={`ai-item-mini ${noRst}`} style={{ '--ai-brand': color }} aria-hidden="true">
          <span className="ai-brand-ico"><BrandIcon id={p.id} /></span>
          <span className={`ai-pct ${sev}`}>{pctTxt}</span>
          {settings.showReset && <span className="ai-rst">{rstTxt}</span>}
        </span>
      );
    }

    const pairs = [['h5', '5h', p.h5], ['d7', d7Labels(p).short, p.d7]].filter(([, , win]) => Boolean(win));
    return (
      <span className={`ai-item-bars ${noRst} ${pairs.length <= 1 ? 'single' : ''}`} style={{ '--ai-brand': color }} aria-hidden="true">
        <span className="ai-brand-ico"><BrandIcon id={p.id} /></span>
        <span className="ai-rows">
          {pairs.length > 0 ? pairs.map(([cls, tag, win]) => {
            const w = Math.max(win.usedPercent > 0 ? 4 : 0, Math.min(100, win.usedPercent));
            return (
              <span key={cls} className="ai-row">
                <span className="ai-wtag">{tag}</span>
                <span className={`ai-pill ${cls} ${severityClass(win)}`}>
                  <span className="ai-fill" style={{ width: `${w.toFixed(1)}%`, '--ai-tone': color }} />
                  <span className="ai-pct">{displayPct(win, settings.showUsed)}%</span>
                  {settings.showReset && <span className="ai-rst">{formatShortReset(win.resetsAt)}</span>}
                </span>
              </span>
            );
          }) : (
            <span className="ai-row">
              <span className="ai-pill">
                <span className="ai-pct">{p.loading ? '…' : '–'}</span>
              </span>
            </span>
          )}
        </span>
      </span>
    );
  }

  const AiStat = React.memo(function AiStat({ providers, settings, triggerRef, open, onEnter, onLeave, onClick }) {
    const active = providers.filter(p => settings.enabled[p.id] !== false);
    useMinuteTick(Boolean(settings.showReset && active.length > 0));
    const label = active.length
      ? active.map(p => {
        const main = primaryWindow(p);
        const pct = displayPct(main, settings.showUsed);
        return pct === null ? p.name : `${p.name} ${pct}% ${settings.showUsed ? '사용' : '남음'}`;
      }).join(', ')
      : 'AI 사용량';
    return (
      <button
        ref={triggerRef}
        className="stat ai-stat divider-left"
        aria-label={label}
        aria-expanded={open}
        aria-controls="ai-panel"
        onPointerEnter={onEnter}
        onPointerLeave={onLeave}
        onClick={onClick}
      >
        {active.length === 0 ? (
          <span className="ai-bar-empty" aria-hidden="true">
            <span className="ai-dot" />
            AI
          </span>
        ) : (
          active.map(p => <BarItem key={p.id} provider={p} settings={settings} />)
        )}
      </button>
    );
  });

  function WindowRow({ label, win, color, showUsed }) {
    const pct = displayPct(win, showUsed);
    const fillW = Math.max(win.usedPercent > 0 ? 2 : 0, Math.min(100, win.usedPercent));
    const reset = formatLongReset(win.resetsAt);
    const suffix = showUsed ? '사용' : '남음';
    return (
      <div className="ai-win-row">
        <div className="ai-win-top">
          <span className="ai-win-left">
            <span className="ai-win-label">{label}</span>
            <span className={`ai-win-pct ${severityClass(win)}`}>
              {pct}% <small className="ai-win-suffix">{suffix}</small>
            </span>
          </span>
          <span className="ai-win-reset">
            {reset.rel}
            {reset.abs && <small>{reset.abs}</small>}
          </span>
        </div>
        <div className="ai-win-track">
          <span className="ai-win-fill" style={{ width: `${fillW.toFixed(1)}%`, '--ai-tone': color }} />
        </div>
      </div>
    );
  }

  const AiPanel = React.memo(function AiPanel({
    providers,
    lastRefreshAt,
    refreshing,
    settings,
    onUpdateSettings,
    onRefresh,
    visible,
    warm,
    left,
    panelRef,
    onEnter,
    onLeave,
    pinned,
    onPin,
    onDrag,
  }) {
    const [mounted, setMounted] = useState(() => Boolean(visible || pinned || warm));
    const ready = mounted || Boolean(visible || pinned || warm);
    useEffect(() => {
      if (visible || pinned || warm) {
        setMounted(true);
        return;
      }
      if (!mounted) return;
      const id = setTimeout(() => setMounted(false), 20000);
      return () => clearTimeout(id);
    }, [visible, pinned, warm, mounted]);
    useMinuteTick(Boolean(visible || (pinned && visible !== false)));

    return (
      <section
        id="ai-panel"
        ref={panelRef}
        aria-label="AI 사용량"
        className={`mk-panel ai-panel ${visible ? 'open' : ''}`}
        style={pinned ? undefined : { left }}
        aria-hidden={!visible}
        onPointerEnter={onEnter}
        onPointerLeave={onLeave}
      >
        {ready && (
          <>
            <header className={`ai-phead ${pinned ? 'mk-drag' : ''}`} onPointerDown={onDrag}>
              <div className="ai-ptitle">
                <h1>AI 사용량</h1>
                <span className="ai-updated">{refreshing ? '갱신 중…' : formatAgo(lastRefreshAt)}</span>
              </div>
              <div className="ai-pactions">
                <button
                  type="button"
                  className={`ai-icon-btn ${refreshing ? 'spin' : ''}`}
                  title="지금 새로고침"
                  aria-label="새로고침"
                  onClick={onRefresh}
                >
                  <svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
                    <path d="M13.5 8a5.5 5.5 0 1 1-1.35-3.6M13.5 2.5v2.8h-2.8" />
                  </svg>
                </button>
                <button
                  type="button"
                  className={`ai-icon-btn ${pinned ? 'active' : ''}`}
                  aria-pressed={!!pinned}
                  title={pinned ? '고정 해제' : '화면에 고정'}
                  aria-label={pinned ? '고정 해제' : '화면에 고정'}
                  onClick={onPin}
                >
                  <svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
                    <path d="M9.8 2.5l3.7 3.7-1.4 1.4-1-.4-2.5 2.5.4 2.1-1.2 1.2-2.4-2.4-2.9 2.9-.7-.7 2.9-2.9-2.4-2.4 1.2-1.2 2.1.4 2.5-2.5-.4-1z" />
                  </svg>
                </button>
              </div>
            </header>

            <div className="ai-seg-wrap">
              <div className="ai-seg" role="group" aria-label="메뉴바 스타일">
                {STYLES.map(s => (
                  <button
                    key={s.id}
                    type="button"
                    className={settings.style === s.id ? 'active' : ''}
                    aria-pressed={settings.style === s.id}
                    onClick={() => onUpdateSettings({ style: s.id })}
                  >
                    {s.label}
                  </button>
                ))}
              </div>
              <div className="ai-opt-row">
                <label className="ai-opt-toggle">
                  <input
                    type="checkbox"
                    role="switch"
                    className="ai-switch"
                    checked={settings.showReset}
                    onChange={e => onUpdateSettings({ showReset: e.target.checked })}
                  />
                  <span>메뉴바 리셋 시간</span>
                </label>
                <label className="ai-opt-toggle">
                  <input
                    type="checkbox"
                    role="switch"
                    className="ai-switch"
                    checked={settings.showUsed}
                    onChange={e => onUpdateSettings({ showUsed: e.target.checked })}
                  />
                  <span>사용 비율(%)</span>
                </label>
              </div>
            </div>

            <div className="ai-cards">
              {providers.map(p => {
                const on = settings.enabled[p.id] !== false;
                const color = BRAND_COLOR[p.id] || '#60a5fa';
                const hasWindows = Boolean(p.h5 || p.d7);
                return (
                  <section key={p.id} className={`ai-card ${on ? '' : 'off'}`} style={{ '--ai-brand': color }}>
                    <div className="ai-card-head">
                      <div className="ai-card-id">
                        <span className="ai-card-ico"><BrandIcon id={p.id} /></span>
                        <span className="ai-card-name">{p.name}</span>
                        {p.plan && <span className="ai-plan-badge">{p.plan}</span>}
                      </div>
                      <label className="ai-switch-label">
                        <span className="ai-sr-only">{`${p.name} 메뉴바 표시`}</span>
                        <input
                          type="checkbox"
                          role="switch"
                          className="ai-switch ai-card-switch"
                          checked={on}
                          onChange={e => {
                            const nextOn = e.target.checked;
                            onUpdateSettings({ enabled: { [p.id]: nextOn } });
                            if (nextOn) onRefresh();
                          }}
                        />
                      </label>
                    </div>
                    {on && (hasWindows ? (
                      <div className="ai-windows">
                        {p.h5 && <WindowRow label="5시간" win={p.h5} color={color} showUsed={settings.showUsed} />}
                        {p.d7 && <WindowRow label={d7Labels(p).long} win={p.d7} color={color} showUsed={settings.showUsed} />}
                      </div>
                    ) : (
                      <div className="ai-card-empty">
                        {p.loading || refreshing ? '사용량 불러오는 중…' : '표시할 사용량 창이 없습니다.'}
                      </div>
                    ))}
                    {on && p.error && <div className="ai-card-err">{p.error}</div>}
                  </section>
                );
              })}
            </div>

            <footer className="ai-pfoot">
              <span>5분마다 자동 갱신</span>
              <span>스위치로 메뉴바 ON/OFF</span>
            </footer>
          </>
        )}
      </section>
    );
  });

  return { AiBoundary, AiStat, AiPanel, useAiSettings, useAiUsage };
};
