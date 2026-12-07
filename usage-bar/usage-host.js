(() => {
  const post = message => window.webkit.messageHandlers.usage.postMessage(message);
  const icons = Object.create(null);
  const pending = new Map();
  let history = [], latest = null, frame = null, seq = 0, reportedHeight = 0;
  const deliver = () => { if (frame && latest) frame.taskUpdate?.(latest, history, icons, ''); };

  window.usageSample = data => {
    Object.assign(icons, data.windows.icons);
    data.time = Date.now();
    latest = data;
    history = history.filter(p => p.t >= data.time - 30000);
    history.push({ t: data.time, values: data.windows.sample });
    deliver();
    setTimeout(() => {
      const io = document.getElementById('io'), res = document.querySelector('.res');
      if (!io || !res) return;
      const height = Math.ceil(io.getBoundingClientRect().bottom + parseFloat(getComputedStyle(res).paddingBottom) + 2);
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
    post({ type: 'ready' });
  });
})();
