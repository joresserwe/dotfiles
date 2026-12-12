function startTaskHost(zebar, invoke, softRender = false) {
  const SUMMARY_MS = 6000;
  const gpuInterval = softRender ? 2000 : 1000;
  const channel = new BroadcastChannel('mac-bar-task-monitor-v1');
  const client = crypto.randomUUID();
  const visible = new Map();
  const remoteWarm = new Map();
  const barVis = new Map();
  const actions = new Map();
  const gpuSubs = new Set();
  const paletteSubs = new Set();
  const icons = Object.create(null);
  let fullChannel = null;
  let codexIcon = '', history = [], latest = null, frame = null, isOpen = false, warmUntil = 0;
  let latestGpu = undefined, latestPalette = null, noGpu = false, wantPalette = false;
  let leader = false, child = null, timer, watchdog, heartbeat, reading = false, generation = 0;
  let lastSummarySent = 0, lastTickSent = 0, lastWasFull = false;

  const report = text => frame?.taskStatus?.(text);
  const remoteActive = () => {
    const now = Date.now();
    for (const [id, t] of visible) {
      if (id !== client && now - t < 7000) return true;
    }
    for (const [id, until] of remoteWarm) {
      if (id !== client && now < until) return true;
    }
    return false;
  };
  const active = () => isOpen || Date.now() < warmUntil || remoteActive();
  const anyBarVisible = () => !document.hidden || [...barVis.values()].some(Boolean);

  function emitGpu(raw) {
    const next = raw == null || !Number.isFinite(raw) ? null : Math.max(0, Math.min(100, Math.round(raw)));
    if (next === latestGpu) return;
    latestGpu = next;
    for (const fn of gpuSubs) fn(next);
  }

  function emitPalette(payload) {
    const text = typeof payload === 'string' ? payload : JSON.stringify(payload);
    if (!text || text === latestPalette) return;
    latestPalette = text;
    for (const fn of paletteSubs) fn(text);
  }

  function ensureFullChannel() {
    if (fullChannel) return fullChannel;
    fullChannel = new BroadcastChannel('mac-bar-task-monitor-full-v1');
    fullChannel.onmessage = ({ data: m }) => {
      if (!m) return;
      if (m.kind === 'sample' && !leader) accept(m.data);
      if (m.kind === 'cache' && m.to === client) {
        Object.assign(icons, m.icons);
        if (m.codexIcon) codexIcon = m.codexIcon;
        if (Array.isArray(m.history) && m.history.length) history = m.history;
        if (m.latest) latest = m.latest;
        deliver(latest);
      }
    };
    return fullChannel;
  }

  function closeFullChannelIfIdle() {
    if (leader || isOpen || Date.now() < warmUntil || !fullChannel) return;
    fullChannel.close();
    fullChannel = null;
  }

  function deliver(data) {
    if (frame && Array.isArray(data?.windows?.rows)) frame.taskUpdate?.(data, history, icons, codexIcon);
  }

  function acceptSummary(time, windows) {
    history = history.filter(p => p.t >= time - 30000);
    history.push({ t: time, values: windows.sample });
    if (windows.sample && windows.sample[1] !== undefined) {
      if (windows.sample[1] !== null || noGpu) emitGpu(windows.sample[1]);
    }
    if (latest) {
      latest = { ...latest, time, windows: { ...latest.windows, memory: windows.memory, sample: windows.sample } };
    }
  }

  function accept(data) {
    if (data.windows.icons) Object.assign(icons, data.windows.icons);
    if (data.wsl?.codexIcon) codexIcon = data.wsl.codexIcon;
    acceptSummary(data.time, data.windows);
    if (Array.isArray(data.windows.rows)) {
      latest = data;
      deliver(data);
    }
  }

  function finish(reply) {
    const pending = actions.get(reply.request);
    if (!pending) return;
    clearTimeout(pending.timeout);
    actions.delete(reply.request);
    if (reply.ok) pending.resolve(reply); else pending.reject(new Error(reply.error || '작업 실패'));
  }

  function schedule(delay) {
    clearTimeout(timer);
    if (leader && !reading) timer = setTimeout(sample, Math.max(0, delay));
  }

  function scheduleNext() {
    if (!leader || reading) return;
    const now = performance.now();
    if (active()) {
      if (!lastWasFull) schedule(0);
      else schedule(1000 - (now - lastTickSent));
      return;
    }
    if (wantPalette) {
      schedule(0);
      return;
    }
    const untilSummary = lastSummarySent ? Math.max(0, SUMMARY_MS - (now - lastSummarySent)) : 0;
    if (!noGpu && anyBarVisible()) {
      const untilGpu = lastTickSent ? Math.max(0, gpuInterval - (now - lastTickSent)) : 0;
      schedule(Math.min(untilSummary, untilGpu));
    } else {
      schedule(untilSummary);
    }
  }

  function restart(message) {
    generation++;
    if (child) invoke('shell_kill', { pid: child.processId }).catch(() => {});
    child = null; reading = false; lastWasFull = false; clearTimeout(watchdog);
    report(message); channel.postMessage({ kind: 'error', message }); schedule(2500);
  }

  async function write(command) {
    if (!child) throw new Error('수집기를 연결하는 중입니다.');
    await invoke('shell_write', { pid: child.processId, buffer: JSON.stringify(command) + '\n' });
  }

  async function sample() {
    if (reading || !leader) return;
    reading = true;
    const start = performance.now(), token = generation;
    try {
      if (!child) {
        const cwd = zebar.currentWidget().htmlPath.replace(/[^\\/]+$/, '');
        child = await zebar.shellSpawn('powershell.exe', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', '.\\task-processes.ps1'], { cwd });
        child.onExit(() => { if (token === generation) restart('수집기를 다시 연결하고 있습니다.'); });
        child.onStdout(line => {
          if (token !== generation || !line.trim()) return;
          let data;
          try { data = JSON.parse(line); } catch { return restart('측정 데이터를 다시 읽는 중입니다.'); }
          if (data.kind === 'palette' && data.data) {
            emitPalette(data.data);
            channel.postMessage({ kind: 'palette', data: data.data });
            return;
          }
          if (data.request) { finish(data); channel.postMessage({ kind: 'result', data }); return; }
          clearTimeout(watchdog); reading = false;
          if (data.error) { restart(data.error); return; }
          if (data.kind === 'ack') { scheduleNext(); return; }
          if (data.kind === 'gpu') {
            if (data.noGpu) {
              noGpu = true;
              emitGpu(null);
              channel.postMessage({ kind: 'gpu', gpu: null, noGpu: true });
            } else if (data.gpu !== null) {
              emitGpu(data.gpu);
              channel.postMessage({ kind: 'gpu', gpu: latestGpu });
            }
            scheduleNext();
            return;
          }
          data.time = Date.now();
          const hasRows = Array.isArray(data.windows?.rows);
          lastWasFull = hasRows;
          accept(data);
          channel.postMessage({
            kind: 'summary',
            data: { time: data.time, windows: { memory: data.windows.memory, sample: data.windows.sample } },
          });
          if (hasRows && remoteActive()) {
            ensureFullChannel().postMessage({ kind: 'sample', data });
          }
          scheduleNext();
        });
      }
      let cmd;
      const isFull = active();
      if (wantPalette) {
        wantPalette = false;
        cmd = { palette: true };
      } else if (isFull) {
        lastSummarySent = lastTickSent = start;
        cmd = { full: true };
      } else if (!lastSummarySent || start - lastSummarySent >= SUMMARY_MS - 150) {
        lastSummarySent = lastTickSent = start;
        cmd = { full: false };
      } else if (!noGpu && anyBarVisible()) {
        lastTickSent = start;
        cmd = { gpu: true };
      } else {
        reading = false;
        scheduleNext();
        return;
      }
      watchdog = setTimeout(() => restart('수집기 응답을 기다리는 중입니다.'), 30000);
      await write(cmd);
    } catch (err) { if (token === generation) restart(String(err)); }
  }

  function action(cmd) {
    if (!isOpen) return Promise.reject(new Error('패널이 닫혔습니다.'));
    const request = crypto.randomUUID();
    return new Promise((resolve, reject) => {
      const timeout = setTimeout(() => { actions.delete(request); reject(new Error('응답을 확인하지 못했습니다.')); }, 6000);
      actions.set(request, { resolve, reject, timeout });
      const data = { ...cmd, request };
      if (leader) write(data).catch(err => finish({ request, error: String(err) }));
      else channel.postMessage({ kind: 'action', client, data });
    });
  }

  channel.onmessage = ({ data: m }) => {
    if (!m) return;
    if (m.kind === 'summary' && !leader) acceptSummary(m.data.time, m.data.windows);
    if (m.kind === 'gpu' && !leader) {
      if (m.noGpu) noGpu = true;
      emitGpu(m.gpu);
    }
    if (m.kind === 'palette' && !leader) emitPalette(m.data);
    if (m.kind === 'want-palette' && leader) { wantPalette = true; scheduleNext(); }
    if (m.kind === 'result') finish(m.data);
    if (m.kind === 'error' && !leader) report(m.message);
    if (m.kind === 'bar-vis' && m.client !== client) {
      barVis.set(m.client, Boolean(m.visible));
      if (leader && m.visible && !reading) scheduleNext();
    }
    if (m.kind === 'bye') {
      visible.delete(m.client);
      remoteWarm.delete(m.client);
      barVis.delete(m.client);
    }
    if (m.kind === 'hello') {
      channel.postMessage({ kind: 'bar-vis', client, visible: !document.hidden });
      if (leader) {
        if (history.length || latestGpu !== undefined || latestPalette) {
          channel.postMessage({ kind: 'init', to: m.client, history, gpu: latestGpu, noGpu, palette: latestPalette });
        }
        if (m.needFull && Array.isArray(latest?.windows?.rows)) {
          ensureFullChannel().postMessage({ kind: 'cache', to: m.client, latest, icons, codexIcon, history });
        }
      }
    }
    if (m.kind === 'init' && m.to === client) {
      if (Array.isArray(m.history) && m.history.length && !history.length) history = m.history;
      if (m.noGpu) noGpu = true;
      if (m.gpu !== undefined) emitGpu(m.gpu);
      if (m.palette) emitPalette(m.palette);
    }
    if (m.kind === 'visible') {
      if (m.open) visible.set(m.client, Date.now()); else visible.delete(m.client);
      if (m.warm) remoteWarm.set(m.client, Date.now() + 2000);
      if (leader) {
        if ((m.open || m.warm) && Array.isArray(latest?.windows?.rows)) {
          ensureFullChannel().postMessage({ kind: 'cache', to: m.client, latest, icons, codexIcon, history });
        }
        if (m.immediate) schedule(0);
      }
    }
    if (m.kind === 'action' && leader) {
      write(m.data).catch(err => channel.postMessage({ kind: 'result', data: { request: m.data.request, error: String(err) } }));
    }
  };

  function onVisibilityChange() {
    channel.postMessage({ kind: 'bar-vis', client, visible: !document.hidden });
    if (leader && !document.hidden && !reading) scheduleNext();
  }
  document.addEventListener('visibilitychange', onVisibilityChange);

  const host = {
    uiState: { sort: 'cpu', descending: true, selected: '', query: '', expanded: [] },
    connect(win) { frame = win; deliver(latest); },
    action,
    subscribeGpu(fn) {
      gpuSubs.add(fn);
      if (latestGpu !== undefined) fn(latestGpu);
      return () => gpuSubs.delete(fn);
    },
    subscribePalette(fn) {
      paletteSubs.add(fn);
      if (latestPalette) fn(latestPalette);
      return () => paletteSubs.delete(fn);
    },
    refreshPalette() {
      if (leader) { wantPalette = true; scheduleNext(); }
      else channel.postMessage({ kind: 'want-palette', client });
    },
    warm() {
      if (isOpen || Date.now() < warmUntil - 1000) return;
      warmUntil = Date.now() + 2000;
      if (leader) schedule(0);
      else {
        ensureFullChannel();
        setTimeout(closeFullChannelIfIdle, 2200);
        channel.postMessage({ kind: 'visible', client, open: false, warm: true, immediate: true });
      }
    },
    visible(open) {
      isOpen = open;
      if (!open) frame = null;
      clearInterval(heartbeat);
      if (open && !leader) ensureFullChannel();
      if (!open) closeFullChannelIfIdle();
      channel.postMessage({ kind: 'visible', client, open, immediate: open });
      if (open) {
        if (leader) schedule(0);
        heartbeat = setInterval(() => channel.postMessage({ kind: 'visible', client, open: true }), 2000);
      }
    },
  };

  const lead = () => {
    leader = true;
    ensureFullChannel();
    schedule(0);
    return new Promise(() => {});
  };
  if (navigator.locks) navigator.locks.request('mac-bar-task-sampler-v1', lead); else lead();
  channel.postMessage({ kind: 'hello', client });

  window.addEventListener('pagehide', () => {
    document.removeEventListener('visibilitychange', onVisibilityChange);
    clearInterval(heartbeat);
    clearTimeout(timer);
    clearTimeout(watchdog);
    leader = false;
    generation++;
    if (child) invoke('shell_kill', { pid: child.processId }).catch(() => {});
    try { channel.postMessage({ kind: 'bye', client }); } catch {}
    channel.close();
    if (fullChannel) { fullChannel.close(); fullChannel = null; }
  }, { once: true });

  return host;
}
