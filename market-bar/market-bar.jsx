const { React, createRoot } = window.barVendor;
const { useState, useEffect, useRef, useCallback } = React;

const { QUOTES_POLL_MS, MARKET_POLL_MS, useJson, MarketBoundary, MarketStat, MarketPanel, useBarItems } = window.createMarketKit(React);
const VIEW = new URLSearchParams(location.search).get('view');
document.documentElement.classList.add(`view-${VIEW}`);

const send = message => window.webkit?.messageHandlers?.market?.postMessage(message);

const setItem = Storage.prototype.setItem;
Storage.prototype.setItem = function (key, value) {
  setItem.call(this, key, value);
  if (this === window.localStorage) send({ type: 'storage', key, value: String(value) });
};
window.marketStorage = (key, value) => window.dispatchEvent(new StorageEvent('storage', { key, newValue: value }));
window.marketSleep = sleeping => {
  window.__marketSleeping = Boolean(sleeping);
  window.dispatchEvent(new Event('marketvisibility'));
};
let lastBarSig = '';
const barChanged = () => {
  const el = document.querySelector('.mb-bar');
  if (!el) return;
  const width = el.childElementCount ? el.offsetWidth : 0;
  const tone = document.documentElement.classList.contains('light') ? 'light' : 'dark';
  const sig = `${tone}:${width}:${el.innerHTML}`;
  if (sig === lastBarSig) return;
  lastBarSig = sig;
  send({ type: 'barChanged', width });
};
window.marketTone = tone => {
  const isLight = tone === 'light';
  if (document.documentElement.classList.contains('light') === isLight) return;
  document.documentElement.classList.toggle('light', isLight);
  requestAnimationFrame(barChanged);
};

function useMarket() {
  const quotes = useJson('./quotes.json', QUOTES_POLL_MS);
  const market = useJson('./market.json', MARKET_POLL_MS, quotes?.market);
  return [market, quotes];
}

function useReportSize(ref, report) {
  useEffect(() => {
    if (!ref.current) return;
    const observer = new ResizeObserver(() => { if (ref.current) report(ref.current); });
    observer.observe(ref.current, { box: 'border-box' });
    report(ref.current);
    return () => observer.disconnect();
  }, []);
}

function Bar() {
  const [market, quotes] = useMarket();
  const [items] = useBarItems();
  const root = useRef(null);
  useReportSize(root, barChanged);
  useEffect(() => {
    let timer = 0;
    const observer = new MutationObserver(() => {
      clearTimeout(timer);
      timer = setTimeout(barChanged, 30);
    });
    observer.observe(root.current, { subtree: true, childList: true, attributes: true, characterData: true });
    let alive = true;
    document.fonts?.ready?.then(() => {
      if (!alive || !root.current?.childElementCount) return;
      lastBarSig = '';
      requestAnimationFrame(barChanged);
    });
    return () => { alive = false; clearTimeout(timer); observer.disconnect(); };
  }, []);
  return (
    <div ref={root} className="mb-bar">
      {market && <MarketBoundary key={market.generated}><MarketStat market={market} quotes={quotes} items={items} open={false} /></MarketBoundary>}
    </div>
  );
}

function Panel() {
  const [market, quotes] = useMarket();
  const [items, toggleItem] = useBarItems();
  const [visible, setVisible] = useState(true);
  const [pinned, setPinned] = useState(false);
  const root = useRef(null);
  const reported = useRef('');
  useReportSize(root, el => {
    const panel = el.querySelector('.mk-panel');
    const side = el.querySelector('.mk-side');
    const padding = parseFloat(getComputedStyle(el).paddingBottom);
    const height = Math.ceil(Math.max(el.offsetHeight, side ? side.getBoundingClientRect().bottom + padding : 0));
    const size = { type: 'panelSize', width: el.offsetWidth, height, panel: panel?.offsetWidth ?? 820 };
    const key = JSON.stringify(size);
    if (key === reported.current) return;
    reported.current = key;
    send(size);
  });
  useEffect(() => {
    window.marketVisible = setVisible;
    const onKey = e => { if (e.key === 'Escape') send({ type: 'close' }); };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, []);
  const pin = useCallback(() => setPinned(on => {
    send({ type: 'pin', on: !on });
    return !on;
  }), []);
  const drag = useCallback(e => {
    if (e.button !== 0 || e.target.closest('button') || !pinned) return;
    const start = { x: e.screenX, y: e.screenY };
    const target = e.currentTarget;
    target.setPointerCapture(e.pointerId);
    send({ type: 'dragStart' });
    const move = ev => send({ type: 'drag', dx: ev.screenX - start.x, dy: ev.screenY - start.y });
    const end = () => {
      target.removeEventListener('pointermove', move);
      target.removeEventListener('pointerup', end);
      target.removeEventListener('pointercancel', end);
      send({ type: 'dragEnd' });
    };
    target.addEventListener('pointermove', move);
    target.addEventListener('pointerup', end);
    target.addEventListener('pointercancel', end);
  }, [pinned]);
  return (
    <div ref={root} className={`mk-pin ${market ? 'shown' : ''}`}>
      {market ? (
        <MarketBoundary key={market.generated}>
          <MarketPanel market={market} quotes={quotes} items={items} onToggleItem={toggleItem} visible={visible}
            left={10000} pinned={pinned} onPin={pin} onDrag={drag} />
        </MarketBoundary>
      ) : <section className="mk-panel open mb-empty">시장 데이터를 아직 받지 못했습니다.</section>}
    </div>
  );
}

createRoot(document.getElementById('root')).render(VIEW === 'panel' ? <Panel /> : <Bar />);
send({ type: 'ready' });
