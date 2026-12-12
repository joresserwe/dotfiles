(() => {
  const params = new URLSearchParams(location.search);
  const view = params.get('view') === 'panel' ? 'panel' : 'bar';
  document.documentElement.classList.add(`view-${view}`);

  const root = document.getElementById('root');
  const post = (msg) => window.webkit?.messageHandlers?.aibar?.postMessage(msg);

  const BRAND = {
    antigravity: 'var(--agy)',
    claude: 'var(--cld)',
    codex: 'var(--cdx)',
    kiro: 'var(--kro)',
  };

  const BRAND_HEX = {
    antigravity: '#60a5fa',
    claude: '#f59e6b',
    codex: '#4ade80',
    kiro: '#c084fc',
  };

  function brandIconSvg(id) {
    if (id === 'antigravity') {
      return `<svg viewBox="0 0 16 16" fill="currentColor" aria-hidden="true">
        <path d="M8 1.4C10.5 4.2 12.8 8.7 14 14.3c-1.8-.8-3.2-2-4.4-3.5-.9-1.1-2.3-1.1-3.2 0-1.2 1.5-2.6 2.7-4.4 3.5C3.2 8.7 5.5 4.2 8 1.4Z"/>
      </svg>`;
    }
    if (id === 'claude') {
      return `<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true">
        <path d="m4.7144 15.9555 4.7174-2.6471.079-.2307-.079-.1275h-.2307l-.7893-.0486-2.6956-.0729-2.3375-.0971-2.2646-.1214-.5707-.1215-.5343-.7042.0546-.3522.4797-.3218.686.0608 1.5179.1032 2.2767.1578 1.6514.0972 2.4468.255h.3886l.0546-.1579-.1336-.0971-.1032-.0972L6.973 9.8356l-2.55-1.6879-1.3356-.9714-.7225-.4918-.3643-.4614-.1578-1.0078.6557-.7225.8803.0607.2246.0607.8925.686 1.9064 1.4754 2.4893 1.8336.3643.3035.1457-.1032.0182-.0728-.164-.2733-1.3539-2.4467-1.445-2.4893-.6435-1.032-.17-.6194c-.0607-.255-.1032-.4674-.1032-.7285L6.287.1335 6.6997 0l.9957.1336.419.3642.6192 1.4147 1.0018 2.2282 1.5543 3.0296.4553.8985.2429.8318.091.255h.1579v-.1457l.1275-1.706.2368-2.0947.2307-2.6957.0789-.7589.3764-.9107.7468-.4918.5828.2793.4797.686-.0668.4433-.2853 1.8517-.5586 2.9021-.3643 1.9429h.2125l.2429-.2429.9835-1.3053 1.6514-2.0643.7286-.8196.85-.9046.5464-.4311h1.0321l.759 1.1293-.34 1.1657-1.0625 1.3478-.8804 1.1414-1.2628 1.7-.7893 1.36.0729.1093.1882-.0183 2.8535-.607 1.5421-.2794 1.8396-.3157.8318.3886.091.3946-.3278.8075-1.967.4857-2.3072.4614-3.4364.8136-.0425.0304.0486.0607 1.5482.1457.6618.0364h1.621l3.0175.2247.7892.522.4736.6376-.079.4857-1.2142.6193-1.6393-.3886-3.825-.9107-1.3113-.3279h-.1822v.1093l1.0929 1.0686 2.0035 1.8092 2.5075 2.3314.1275.5768-.3218.4554-.34-.0486-2.2039-1.6575-.85-.7468-1.9246-1.621h-.1275v.17l.4432.6496 2.3436 3.5214.1214 1.0807-.17.3521-.6071.2125-.6679-.1214-1.3721-1.9246L14.38 17.959l-1.1414-1.9428-.1397.079-.674 7.2552-.3156.3703-.7286.2793-.6071-.4614-.3218-.7468.3218-1.4753.3886-1.9246.3157-1.53.2853-1.9004.17-.6314-.0121-.0425-.1397.0182-1.4328 1.9672-2.1796 2.9446-1.7243 1.8456-.4128.164-.7164-.3704.0667-.6618.4008-.5889 2.386-3.0357 1.4389-1.882.929-1.0868-.0062-.1579h-.0546l-6.3385 4.1164-1.1293.1457-.4857-.4554.0608-.7467.2307-.2429 1.9064-1.3114Z"/>
      </svg>`;
    }
    if (id === 'kiro') {
      return `<svg viewBox="0 0 24 24" aria-hidden="true">
        <path fill="currentColor" d="M6.23 18.27C3.87 23.49 8.9 24.81 12.6 21.75C13.69 25.18 17.77 22.62 19.24 19.96C22.47 14.1 21.16 8.13 20.83 6.9C18.54 -1.5 7.06 -1.51 5.09 6.94C4.63 8.42 4.62 10.11 4.36 11.85C4.24 12.74 4.14 13.3 3.8 14.22C3.6 14.76 3.34 15.23 2.91 16.03C2.25 17.27 2.53 19.65 5.92 18.41L6.24 18.27H6.23Z"/>
        <ellipse cx="13.08" cy="8.74" rx="1.44" ry="2.3" fill="#14111a"/>
        <ellipse cx="16.96" cy="8.74" rx="1.44" ry="2.3" fill="#14111a"/>
      </svg>`;
    }
    return `<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true">
      <path d="M22.2819 9.8211a5.9847 5.9847 0 0 0-.5157-4.9108 6.0462 6.0462 0 0 0-6.5098-2.9A6.0651 6.0651 0 0 0 4.9807 4.1818a5.9847 5.9847 0 0 0-3.9977 2.9 6.0462 6.0462 0 0 0 .7427 7.0966 5.98 5.98 0 0 0 .511 4.9107 6.051 6.051 0 0 0 6.5146 2.9001A5.9847 5.9847 0 0 0 13.2599 24a6.0557 6.0557 0 0 0 5.7718-4.2058 5.9894 5.9894 0 0 0 3.9977-2.9001 6.0557 6.0557 0 0 0-.7475-7.0729zm-9.022 12.6081a4.4755 4.4755 0 0 1-2.8764-1.0408l.1419-.0804 4.7783-2.7582a.7948.7948 0 0 0 .3927-.6813v-6.7369l2.02 1.1686a.071.071 0 0 1 .038.052v5.5826a4.504 4.504 0 0 1-4.4945 4.4944zm-9.6607-4.1254a4.4708 4.4708 0 0 1-.5346-3.0137l.142.0852 4.783 2.7582a.7712.7712 0 0 0 .7806 0l5.8428-3.3685v2.3324a.0804.0804 0 0 1-.0332.0615L9.74 19.9502a4.4992 4.4992 0 0 1-6.1408-1.6464zM2.3408 7.8956a4.485 4.485 0 0 1 2.3655-1.9728V11.6a.7664.7664 0 0 0 .3879.6765l5.8144 3.3543-2.0201 1.1685a.0757.0757 0 0 1-.071 0l-4.8303-2.7865A4.504 4.504 0 0 1 2.3408 7.872zm16.5963 3.8558L13.1038 8.364 15.1192 7.2a.0757.0757 0 0 1 .071 0l4.8303 2.7913a4.4944 4.4944 0 0 1-.6765 8.1042v-5.6772a.79.79 0 0 0-.407-.667zm2.0107-3.0231l-.142-.0852-4.7735-2.7818a.7759.7759 0 0 0-.7854 0L9.409 9.2297V6.8974a.0662.0662 0 0 1 .0284-.0615l4.8303-2.7866a4.4992 4.4992 0 0 1 6.6802 4.66zM8.3065 12.863l-2.02-1.1638a.0804.0804 0 0 1-.038-.0567V6.0742a4.4992 4.4992 0 0 1 7.3757-3.4537l-.142.0805L8.704 5.459a.7948.7948 0 0 0-.3927.6813zm1.0976-2.3654l2.602-1.4998 2.6069 1.4998v2.9994l-2.5974 1.4997-2.6067-1.4997Z"/>
    </svg>`;
  }

  const STYLES = [
    { id: 'bars', label: '미니 바' },
    { id: 'rings', label: '도넛 링' },
    { id: 'dual', label: '5h·7d' },
    { id: 'mini', label: '초미니' },
  ];

  let currentState = null;
  let lastBarHtml = null;
  let reportTimer = 0;
  let pinned = false;
  let dragging = null;

  function esc(str) {
    return String(str ?? '').replace(/[&<>"']/g, (c) => (
      { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]
    ));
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

  function gaugeColor(win, providerId) {
    return BRAND_HEX[providerId] || '#60a5fa';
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

  function primaryWindow(p) {
    if (p.h5 && p.d7) {
      return p.d7.usedPercent >= p.h5.usedPercent ? p.d7 : p.h5;
    }
    return p.h5 || p.d7;
  }

  function d7Labels(p) {
    const mins = p?.d7?.windowMinutes;
    const monthly = p?.id === 'kiro' || (Number.isFinite(mins) && mins >= 28 * 1440);
    return monthly ? { short: '1M', long: '월간' } : { short: '1w', long: '주간' };
  }

  function isProviderEnabled(settings, id) {
    const val = settings?.enabled?.[id];
    return typeof val === 'boolean' ? val : id !== 'kiro';
  }

  function renderRingSvg(p) {
    const h5 = p.h5;
    const d7 = p.d7;
    const trackColor = document.documentElement.classList.contains('light')
      ? 'rgba(0,0,0,0.16)'
      : 'rgba(255,255,255,0.18)';

    if (h5 && d7) {
      const rOut = 8.1;
      const cOut = 2 * Math.PI * rOut;
      const fOut = cOut * (1 - Math.max(0, Math.min(100, h5.usedPercent)) / 100);
      const rIn = 5.9;
      const cIn = 2 * Math.PI * rIn;
      const fIn = cIn * (1 - Math.max(0, Math.min(100, d7.usedPercent)) / 100);
      return `<svg viewBox="0 0 20 20" aria-hidden="true">
        <circle cx="10" cy="10" r="${rOut}" fill="none" stroke="${trackColor}" stroke-width="1.8"/>
        <circle cx="10" cy="10" r="${rOut}" fill="none" stroke="${gaugeColor(h5, p.id)}" stroke-width="1.8"
          stroke-linecap="round" stroke-dasharray="${cOut.toFixed(2)}" stroke-dashoffset="${fOut.toFixed(2)}"
          transform="rotate(-90 10 10)"/>
        <circle cx="10" cy="10" r="${rIn}" fill="none" stroke="${trackColor}" stroke-width="1.5"/>
        <circle cx="10" cy="10" r="${rIn}" fill="none" stroke="${gaugeColor(d7, p.id)}" stroke-width="1.5"
          stroke-opacity="0.68"
          stroke-linecap="round" stroke-dasharray="${cIn.toFixed(2)}" stroke-dashoffset="${fIn.toFixed(2)}"
          transform="rotate(-90 10 10)"/>
      </svg>`;
    }

    const win = h5 || d7;
    const pct = win ? Math.max(0, Math.min(100, win.usedPercent)) : 0;
    const r = 7.6;
    const c = 2 * Math.PI * r;
    const f = c * (1 - pct / 100);
    return `<svg viewBox="0 0 20 20" aria-hidden="true">
      <circle cx="10" cy="10" r="${r}" fill="none" stroke="${trackColor}" stroke-width="2.2"/>
      <circle cx="10" cy="10" r="${r}" fill="none" stroke="${gaugeColor(win, p.id)}" stroke-width="2.2"
        stroke-linecap="round" stroke-dasharray="${c.toFixed(2)}" stroke-dashoffset="${f.toFixed(2)}"
        transform="rotate(-90 10 10)"/>
    </svg>`;
  }

  function renderBarItem(p, settings) {
    const brand = BRAND[p.id] || 'var(--agy)';
    const icon = brandIconSvg(p.id);
    const main = primaryWindow(p);
    const pct = displayPct(main, settings.showUsed);
    const pctTxt = pct === null ? (p.loading ? '…' : '–') : `${pct}%`;
    const sev = severityClass(main);
    const rstTxt = settings.showReset && main ? formatShortReset(main.resetsAt) : '';
    const noRst = settings.showReset ? '' : 'no-reset';

    if (settings.style === 'rings') {
      return `<div class="item-rings ${noRst}" style="--brand:${brand}">
        <span class="ring-box">
          ${renderRingSvg(p)}
          <span class="ring-ico">${icon}</span>
        </span>
        <div class="meta">
          <span class="pct ${sev}">${esc(pctTxt)}</span>
          ${settings.showReset ? `<span class="rst">${esc(rstTxt)}</span>` : ''}
        </div>
      </div>`;
    }

    if (settings.style === 'dual') {
      const makeDualRow = (cls, tag, win) => {
        if (!win) return '';
        const val = displayPct(win, settings.showUsed);
        const rTxt = settings.showReset ? formatShortReset(win.resetsAt) : '';
        return `<div class="r ${cls}">
          <span class="wtag">${tag}</span>
          <span class="val ${severityClass(win)}">${val}%</span>
          ${settings.showReset ? `<span class="rst">${esc(rTxt)}</span>` : ''}
        </div>`;
      };
      const rows = [makeDualRow('h5', '5h', p.h5), makeDualRow('d7', d7Labels(p).short, p.d7)].filter(Boolean);
      if (!rows.length) {
        rows.push(`<div class="r"><span class="wtag">–</span><span class="val dim">${p.loading ? '…' : '–'}</span>${settings.showReset ? '<span class="rst"></span>' : ''}</div>`);
      }
      return `<div class="item-dual ${noRst}" style="--brand:${brand}">
        <span class="brand-ico">${icon}</span>
        <div class="rows">${rows.join('')}</div>
      </div>`;
    }

    if (settings.style === 'mini') {
      return `<div class="item-mini ${noRst}" style="--brand:${brand}">
        <span class="brand-ico">${icon}</span>
        <span class="pct ${sev}">${esc(pctTxt)}</span>
        ${settings.showReset ? `<span class="rst">${esc(rstTxt)}</span>` : ''}
      </div>`;
    }

    const makePillRow = (cls, tag, win) => {
      if (!win) return '';
      const val = displayPct(win, settings.showUsed);
      const w = Math.max(win.usedPercent > 0 ? 4 : 0, Math.min(100, win.usedPercent));
      const rTxt = settings.showReset ? formatShortReset(win.resetsAt) : '';
      const sevCls = severityClass(win);
      return `<div class="row">
        <span class="wtag">${tag}</span>
        <div class="pill ${cls} ${sevCls}">
          <span class="fill" style="width:${w.toFixed(1)}%;--tone:${gaugeColor(win, p.id)}"></span>
          <span class="pct">${val}%</span>
          ${settings.showReset ? `<span class="rst">${esc(rTxt)}</span>` : ''}
        </div>
      </div>`;
    };

    const pills = [makePillRow('h5', '5h', p.h5), makePillRow('d7', d7Labels(p).short, p.d7)].filter(Boolean);
    if (!pills.length) {
      pills.push(`<div class="row"><div class="pill"><span class="pct">${p.loading ? '…' : '–'}</span></div></div>`);
    }
    const singleCls = pills.length === 1 ? 'single' : '';

    return `<div class="item-bars ${noRst} ${singleCls}" style="--brand:${brand}">
      <span class="brand-ico">${icon}</span>
      <div class="rows">${pills.join('')}</div>
    </div>`;
  }

  function reportBarWidth() {
    const strip = root.firstElementChild;
    const w = strip ? Math.ceil(strip.getBoundingClientRect().width) : 36;
    post({ type: 'barChanged', width: w });
  }

  function scheduleReportBarWidth() {
    clearTimeout(reportTimer);
    reportTimer = setTimeout(reportBarWidth, 30);
  }

  function renderBar(state, forceSnapshot = false) {
    const active = state.providers.filter((p) => isProviderEnabled(state.settings, p.id));
    const nextHtml = !active.length
      ? '<div class="bar-strip"><span class="bar-empty"><span class="dot"></span>AI</span></div>'
      : `<div class="bar-strip">${active.map((p) => renderBarItem(p, state.settings)).join('')}</div>`;
    if (nextHtml === lastBarHtml) {
      if (forceSnapshot) scheduleReportBarWidth();
      return;
    }
    lastBarHtml = nextHtml;
    root.innerHTML = nextHtml;
    scheduleReportBarWidth();
  }

  function renderWindowRow(label, win, providerId, showUsed) {
    if (!win) return '';
    const pct = displayPct(win, showUsed);
    const fillW = Math.max(win.usedPercent > 0 ? 2 : 0, Math.min(100, win.usedPercent));
    const reset = formatLongReset(win.resetsAt);
    const suffix = showUsed ? '사용' : '남음';
    return `<div class="win-row">
      <div class="win-top">
        <span class="win-left">
          <span class="win-label">${esc(label)}</span>
          <span class="win-pct ${severityClass(win)}">${pct}% <small style="font-weight:500;color:var(--fg-dim);font-size:10px">${suffix}</small></span>
        </span>
        <span class="win-reset">${esc(reset.rel)}${reset.abs ? `<small>${esc(reset.abs)}</small>` : ''}</span>
      </div>
      <div class="win-track">
        <span class="win-fill" style="width:${fillW.toFixed(1)}%;--tone:${gaugeColor(win, providerId)}"></span>
      </div>
    </div>`;
  }

  function renderPanel(state) {
    const { settings } = state;
    const styleBtns = STYLES.map((s) => (
      `<button type="button" data-style="${s.id}" class="${settings.style === s.id ? 'active' : ''}">${s.label}</button>`
    )).join('');

    const cards = state.providers.map((p) => {
      const on = isProviderEnabled(settings, p.id);
      const brand = BRAND[p.id] || 'var(--agy)';
      const rows = [
        renderWindowRow('5시간', p.h5, p.id, settings.showUsed),
        renderWindowRow(d7Labels(p).long, p.d7, p.id, settings.showUsed),
      ].filter(Boolean).join('');

      const body = !on ? '' : (rows
        ? `<div class="windows">${rows}</div>`
        : `<div class="card-empty">${p.loading || state.refreshing ? '사용량 불러오는 중…' : '표시할 사용량 창이 없습니다.'}</div>`);

      return `<section class="card ${on ? '' : 'off'}" style="--brand:${brand}">
        <div class="card-head">
          <div class="card-id">
            <span class="card-ico">${brandIconSvg(p.id)}</span>
            <span class="card-name">${esc(p.name)}</span>
            ${p.plan ? `<span class="plan-badge">${esc(p.plan)}</span>` : ''}
          </div>
          <input class="card-switch" type="checkbox" switch data-provider="${esc(p.id)}" aria-label="${esc(p.name)} 메뉴바 표시" ${on ? 'checked' : ''} />
        </div>
        ${body}
        ${on && p.error ? `<div class="card-err">${esc(p.error)}</div>` : ''}
      </section>`;
    }).join('');

    const updatedLabel = state.refreshing ? '갱신 중…' : formatAgo(state.lastRefreshAt);

    root.innerHTML = `<main class="panel">
      <header class="phead" id="drag-handle">
        <div class="ptitle">
          <h1>AI 사용량</h1>
          <span class="updated">${esc(updatedLabel)}</span>
        </div>
        <div class="pactions">
          <button type="button" class="icon-btn ${state.refreshing ? 'spin' : ''}" id="btn-refresh" title="지금 새로고침" aria-label="새로고침">
            <svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round">
              <path d="M13.5 8a5.5 5.5 0 1 1-1.35-3.6M13.5 2.5v2.8h-2.8"/>
            </svg>
          </button>
          <button type="button" class="icon-btn ${pinned ? 'active' : ''}" id="btn-pin" title="창 고정" aria-label="창 고정">
            <svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round">
              <path d="M9.8 2.5l3.7 3.7-1.4 1.4-1-.4-2.5 2.5.4 2.1-1.2 1.2-2.4-2.4-2.9 2.9-.7-.7 2.9-2.9-2.4-2.4 1.2-1.2 2.1.4 2.5-2.5-.4-1z"/>
            </svg>
          </button>
        </div>
      </header>

      <div class="seg-wrap">
        <div class="seg" role="group" aria-label="메뉴바 스타일">${styleBtns}</div>
        <div class="opt-row">
          <label class="opt-toggle">
            <input type="checkbox" switch id="opt-reset" ${settings.showReset ? 'checked' : ''} />
            메뉴바 리셋 시간
          </label>
          <label class="opt-toggle">
            <input type="checkbox" switch id="opt-used" ${settings.showUsed ? 'checked' : ''} />
            사용 비율(%)
          </label>
        </div>
      </div>

      <div class="cards">${cards}</div>

      <footer class="pfoot">
        <span>5분마다 자동 갱신</span>
        <span>스위치로 메뉴바 ON/OFF</span>
      </footer>
    </main>`;

    bindPanelEvents();
    requestAnimationFrame(() => {
      const panel = root.firstElementChild;
      if (!panel) return;
      const rect = panel.getBoundingClientRect();
      post({ type: 'panelSize', width: Math.ceil(rect.width) + 4, height: Math.ceil(rect.height) + 4 });
    });
  }

  function bindPanelEvents() {
    root.querySelectorAll('[data-style]').forEach((btn) => {
      btn.addEventListener('click', () => {
        post({ type: 'updateSettings', style: btn.dataset.style });
      });
    });

    const optReset = document.getElementById('opt-reset');
    optReset?.addEventListener('change', () => {
      post({ type: 'updateSettings', showReset: optReset.checked });
    });

    const optUsed = document.getElementById('opt-used');
    optUsed?.addEventListener('change', () => {
      post({ type: 'updateSettings', showUsed: optUsed.checked });
    });

    root.querySelectorAll('[data-provider]').forEach((el) => {
      el.addEventListener('change', () => {
        post({ type: 'updateSettings', toggleProvider: el.dataset.provider, on: el.checked });
      });
    });

    document.getElementById('btn-refresh')?.addEventListener('click', () => {
      post({ type: 'refresh' });
    });

    document.getElementById('btn-pin')?.addEventListener('click', () => {
      pinned = !pinned;
      post({ type: 'pin', on: pinned });
      if (currentState) renderPanel(currentState);
    });

    const drag = document.getElementById('drag-handle');
    drag?.addEventListener('mousedown', (e) => {
      if (e.target.closest('button')) return;
      dragging = { x: e.screenX, y: e.screenY };
      post({ type: 'dragStart' });
    });
  }

  window.addEventListener('mousemove', (e) => {
    if (!dragging) return;
    post({ type: 'drag', dx: e.screenX - dragging.x, dy: e.screenY - dragging.y });
  });

  window.addEventListener('mouseup', () => {
    if (!dragging) return;
    dragging = null;
    post({ type: 'dragEnd' });
  });

  window.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') post({ type: 'close' });
  });

  window.aiTone = (tone) => {
    const isLight = tone === 'light';
    const changed = document.documentElement.classList.contains('light') !== isLight;
    document.documentElement.classList.toggle('light', isLight);
    if (view === 'bar' && changed) {
      if (currentState) renderBar(currentState, true);
      else scheduleReportBarWidth();
    }
  };

  window.aiRender = (state) => {
    currentState = state;
    if (view === 'panel') renderPanel(state);
    else renderBar(state);
  };

  document.fonts?.ready?.then(() => {
    if (view === 'bar' && currentState) renderBar(currentState, true);
  });

  post({ type: 'ready' });
})();
