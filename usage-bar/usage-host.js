(() => {
  const post = message => window.webkit.messageHandlers.usage.postMessage(message);
  const icons = Object.create(null);
  const pending = new Map();
  let history = [], latest = null, frame = null, seq = 0, reportedHeight = 0;
  const minHeight = 520;
  const deliver = () => {
    if (!frame || !latest) return;
    frame.taskUpdate?.(latest, history, icons, '');
    drawRing();
    fillSparks();
  };
  const fillSparks = () => {
    for (const svg of document.querySelectorAll('.stack .spark')) {
      let area = svg.querySelector('.area');
      const [, main, ...others] = svg.querySelectorAll('path:not(.area)');
      if (!main) continue;
      main.classList.add('main');
      for (const path of others) path.classList.add('other');
      const points = [...main.getAttribute('d').matchAll(/[ML]([\d.]+),[\d.]+/g)].map(m => m[1]);
      if (points.length < 2) {
        area?.remove();
        continue;
      }
      if (!area) {
        area = document.createElementNS('http://www.w3.org/2000/svg', 'path');
        area.setAttribute('class', 'area');
        main.before(area);
      }
      area.setAttribute('d', `${main.getAttribute('d')}L${points.at(-1)},36L${points[0]},36Z`);
    }
  };
  const drawRing = () => {
    const ring = document.getElementById('memRing');
    const parts = latest.windows.memory;
    const total = parts.reduce((sum, part) => sum + part, 0);
    if (!ring || !total) return;
    const tones = [...document.querySelectorAll('#winSeg i')].map(i => i.style.getPropertyValue('--tone'));
    const radius = 32, length = 2 * Math.PI * radius, gap = 1.5;
    let offset = 0;
    const arcs = parts.map((part, i) => {
      const size = part / total * length;
      const arc = size > gap ? `<circle r="${radius}" cx="38" cy="38" fill="none" stroke="${tones[i]}" stroke-width="8"
        stroke-dasharray="${(size - gap).toFixed(2)} ${length.toFixed(2)}" stroke-dashoffset="${(-offset).toFixed(2)}"/>` : '';
      offset += size;
      return arc;
    }).join('');
    const used = Math.round((parts[0] + parts[1]) / total * 100);
    ring.innerHTML = `<svg viewBox="0 0 76 76" aria-hidden="true"><g transform="rotate(-90 38 38)">${arcs}</g></svg>`;
    const value = document.getElementById('memPct');
    if (value) value.innerHTML = `${used}<small>%</small>`;
  };
  const arrange = () => {
    const engines = document.querySelector('.engines'), memory = document.querySelector('.memory');
    const cpu = document.querySelector('.engine[data-k="4"]'), gpu = document.querySelector('.engine[data-k="6"]');
    const io = document.getElementById('io'), volumes = document.getElementById('volumes');
    if (!engines || !memory || !cpu || !gpu || !io || !volumes) return;
    const stack = document.createElement('div');
    stack.className = 'stack';
    engines.replaceWith(stack);
    stack.append(cpu, memory, gpu, io, volumes);
    const body = document.createElement('span'), ring = document.createElement('span'), value = document.createElement('span');
    body.className = 'membody';
    ring.id = 'memRing';
    value.className = 'value';
    value.id = 'memPct';
    body.append(ring, document.getElementById('mem'));
    memory.append(value, body);
  };


  window.usageSample = data => {
    Object.assign(icons, data.windows.icons);
    data.time = Date.now();
    latest = data;
    history = data.trail;
    deliver();
    setTimeout(() => {
      const last = document.querySelector('.stack'), res = document.querySelector('.res');
      if (!last || !res) return;
      const height = Math.max(minHeight, Math.ceil(last.getBoundingClientRect().bottom + parseFloat(getComputedStyle(res).paddingBottom) + 2));
      if (height !== reportedHeight) post({ type: 'height', value: reportedHeight = height });
    }, 0);
  };
  window.usageReply = reply => {
    const waiting = pending.get(reply.request);
    if (!waiting) return;
    clearTimeout(waiting.timeout);
    pending.delete(reply.request);
    if (reply.ok) waiting.resolve(reply); else waiting.reject(new Error(reply.error || '작업 실패'));
  };
  window.taskMonitorHost = {
    connect(win) { frame = win; deliver(); },
    action(command) {
      const request = String(++seq);
      return new Promise((resolve, reject) => {
        const timeout = setTimeout(() => { pending.delete(request); reject(new Error('응답을 확인하지 못했습니다.')); }, 6000);
        pending.set(request, { resolve, reject, timeout });
        post({ ...command, type: 'action', request });
      });
    },
  };
  addEventListener('keydown', e => {
    if (e.key === 'Escape' && !document.querySelector('dialog[open]')) post({ type: 'close' });
  });
  addEventListener('DOMContentLoaded', () => {
    const style = document.createElement('link');
    style.rel = 'stylesheet';
    style.href = './usage-panel.css';
    document.head.append(style);
    arrange();
    post({ type: 'ready' });
  });
})();
