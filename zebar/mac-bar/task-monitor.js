(() => {
  const $ = id => document.getElementById(id);
  const gib = n => (n / 1024 ** 3).toFixed(1) + ' GiB';
  const bytes = n => n >= 1024 ** 3 ? gib(n) : Math.round(n / 1024 ** 2) + ' MiB';
  const capacity = n => n >= 1024 ** 4 ? (n / 1024 ** 4).toFixed(2) + ' TiB' : Math.round(n / 1024 ** 3) + ' GiB';
  const pct = n => n == null ? '—' : n.toFixed(1) + '%';
  const rate = n => n == null ? '—' : n >= 1e6 ? (n / 1e6).toFixed(1) + ' MB/s' : n >= 1000 ? Math.round(n / 1000) + ' KB/s' : Math.round(n) + ' B/s';
  const columns = {4:'cpu',5:'memory',6:'gpu'};
  const kinds = {app:'앱',system:'시스템',background:'백그라운드'};
  const colors = {cpu:'#e66767',gpu:'#9085e9',net:'#199e70',disk:'#9085e9',other:'#8a8a91'};
  const memColors = ['#9085e9','#e66767','#199e70','#55555c'];
  const errors = {'process changed':'프로세스가 이미 바뀌었거나 종료되었습니다.','protected process':'보호된 프로세스입니다.','permission denied':'권한이 없습니다.',
    'no closable window':'닫을 수 있는 창이 없습니다.','wsl task is busy':'WSL 수집기가 바쁩니다. 잠시 후 다시 시도하세요.',
    'wsl task is no longer active':'WSL 수집기가 연결되어 있지 않습니다.','wsl action could not be confirmed':'WSL 작업 결과를 확인하지 못했습니다.'};
  const processHelp = {
    'memory compression': ['메모리 압축',
      '안 쓰는 프로그램 메모리를 디스크로 내보내기 전에 압축해 모아 두는 곳입니다.',
      '크다면 원인이 아니라 결과입니다. 메모리를 많이 쓰는 프로그램을 정리하면 함께 줄어듭니다.'],
    system: ['Windows 커널',
      '커널과 드라이버가 일하는 곳입니다. 디스크·네트워크 입출력이 여기로 잡힙니다.',
      '파일 복사 중 잠깐 오르는 건 정상입니다. 한가할 때도 계속 높다면 드라이버 문제일 수 있습니다.'],
    registry: ['레지스트리',
      'Windows 설정 저장소를 메모리에 올려 두는 곳입니다.',
      '수백 MiB까지는 정상입니다.'],
    'secure system': ['보안 커널',
      '메모리 무결성 같은 가상화 기반 보안(VBS) 기능이 돌아가는 곳입니다.',
      'VBS를 켜 두면 항상 있습니다. 종료할 수 없습니다.'],
    dwm: ['데스크톱 창 관리자',
      '모든 창을 합쳐 화면에 그리는 프로세스입니다.',
      '모니터가 많고 해상도·주사율이 높을수록 GPU를 더 씁니다.'],
    kernel_task: ['macOS 커널',
      '커널과 드라이버가 일하는 곳입니다. 칩이 뜨거우면 CPU 시간을 대신 차지해 열을 낮춥니다.',
      '충전 중이거나 더울 때 높은 건 대개 열 관리 때문입니다.'],
    windowserver: ['창 서버',
      '모든 창과 메뉴 막대, Dock을 화면에 그리는 프로세스입니다.',
      '모니터가 많을수록 더 씁니다. 종료하면 로그아웃됩니다.'],
    mds_stores: ['Spotlight 색인',
      'Spotlight 검색용으로 파일 내용을 색인합니다.',
      '파일을 많이 만든 직후나 업데이트 뒤에 잠시 바쁜 건 정상입니다.'],
    vmmemwsl: ['WSL 가상 머신',
      'WSL 리눅스 전체입니다. 리눅스 프로그램 메모리와 파일 캐시가 합쳐 보입니다.',
      '실사용보다 훨씬 크면 대부분 캐시이고, 한가해지면 알아서 줄어듭니다. 종료하면 WSL 전체가 꺼집니다.'],
    msmpeng: ['Microsoft Defender',
      '파일이 열리거나 만들어질 때마다 실시간 검사하는 백신 엔진입니다.',
      '빌드·압축 해제 중 오르는 건 정상입니다. 자주 그러면 작업 폴더를 검사 제외에 넣으세요.'],
  };
  const explanation = r => !r?.distro&&processHelp[r?.name.toLowerCase()];
  const labels = {pause:'일시정지',resume:'재개',terminate:'종료 요청',kill:'강제 종료',close:'창 닫기 요청'};
  let groups = [], records = new Map(), icons = {}, codexIcon = '';
  const body = document.querySelector('tbody');
  const feedback = document.querySelector('.feedback');
  const host = parent.taskMonitorHost;
  const savedUi = host?.uiState;
  let sort = savedUi?.sort || 'cpu', descending = savedUi ? savedUi.descending : true, selected = savedUi?.selected || '', confirming = null, busy = false;
  const expanded = new Set(savedUi?.expanded || []), nodes = new Map();
  if (savedUi?.query) $('query').value = savedUi.query;
  function syncUiState() {
    if (host) host.uiState = { sort, descending, selected, query: $('query').value, expanded: [...expanded] };
  }
  function maxKnown(values) { const known=values.filter(Number.isFinite);return known.length ? Math.max(...known) : null; }
  function sumKnown(values) { const known=values.filter(Number.isFinite);return known.length ? known.reduce((a,b)=>a+b,0) : null; }
  function role(p) {
    if (/^(codex|claude)$/i.test(p.name)) return 'CLI';
    if (/ app-server$/i.test(p.name) || p.ports?.length) return '서버';
    return '백그라운드';
  }
  const isVm = name => name.toLowerCase()==='vmmemwsl';
  const linuxMemory = data => data.guests.find(g=>g.data.memory?.MemTotal)?.data.memory;
  const isGroup = r => !!r&&!r.distro&&!r.pid&&!!r.members;
  const isTree = r => !!r?.distro&&'run' in r;
  function windowsGroups(rows) {
    const by = new Map();
    for(const [name,group,pid,kind,cpu,memory,gpu,birth,title,project,path,ports] of rows) {
      const row={key:'win:'+pid+':'+birth,pid,birth,name,kind:kinds[kind],cpu,memory:memory*1024**3,gpu,title,project,path,ports:ports||[]};
      const groupKey='exe:'+(group??path).toLowerCase();
      if(!by.has(groupKey))by.set(groupKey,[]);
      by.get(groupKey).push(row);
    }
    return [...by].map(([key,members])=>{
      if(members.length===1)return members[0];
      const representative=members.find(p=>p.title)||members[0];
      return {...representative,key,pid:null,birth:null,title:null, members,ports:[...new Set(members.flatMap(p=>p.ports))].sort((a,b)=>a-b),
        cpu:sumKnown(members.map(p=>p.cpu)),memory:sumKnown(members.map(p=>p.memory)),gpu:maxKnown(members.map(p=>p.gpu))};
    });
  }
  function guestGroups(guests){
    return guests.flatMap(({name:distro,data})=>data.groups.map(g=>{
      const member=p=>({...p,key:[distro,p.pid,p.birth].join(':'),distro,kind:role(p),memory:p.mem*1024**2,gpu:null});
      const root=member(g), all=g.members.map(member);
      return {...root,cpu:sumKnown(all.map(p=>p.cpu)),memory:sumKnown(all.map(p=>p.memory)),
        members:all.filter(p=>p.pid!==g.pid),run:g.run};
    }));
  }
  const SVG_NS = 'http://www.w3.org/2000/svg';
  const timeEl = document.querySelector('.time');
  function setUnitValue(el, numText, unitText) {
    if (numText == null) {
      if (el._num) { el._num = null; el._unit = null; }
      if (el.textContent !== '—') el.textContent = '—';
      return;
    }
    if (!el._num) {
      el.textContent = '';
      el._num = document.createTextNode('');
      el._unit = document.createElement('small');
      el._unit.textContent = unitText;
      el.append(el._num, el._unit);
    }
    if (el._num.nodeValue !== numText) el._num.nodeValue = numText;
  }
  function updateGraph(container, history, indices, tones, ceiling, beforeNode) {
    if (!history.length) {
      if (container._svg) container._svg.style.display = 'none';
      return;
    }
    if (!container._svg) {
      const svg = document.createElementNS(SVG_NS, 'svg');
      svg.setAttribute('class', 'spark');
      svg.setAttribute('viewBox', '0 0 240 39');
      svg.setAttribute('preserveAspectRatio', 'none');
      svg.setAttribute('fill', 'none');
      svg.setAttribute('aria-hidden', 'true');
      const grid = document.createElementNS(SVG_NS, 'path');
      grid.setAttribute('d', 'M0 19h240M0 36h240');
      grid.setAttribute('stroke', '#ffffff12');
      svg.appendChild(grid);
      container._paths = tones.map(tone => {
        const p = document.createElementNS(SVG_NS, 'path');
        p.setAttribute('stroke', tone);
        p.setAttribute('stroke-width', '1.45');
        p.setAttribute('vector-effect', 'non-scaling-stroke');
        svg.appendChild(p);
        return p;
      });
      container._svg = svg;
      container.insertBefore(svg, beforeNode || null);
    } else if (container._svg.style.display) {
      container._svg.style.display = '';
    }
    const start = history[0].t, end = history.at(-1).t, span = Math.max(1, end - start);
    let max = ceiling || 1;
    if (!ceiling) {
      for (const p of history) {
        for (const i of indices) {
          const v = p.values[i] || 0;
          if (v > max) max = v;
        }
      }
    }
    indices.forEach((idx, j) => {
      let reset = true, d = '';
      for (const p of history) {
        const n = p.values[idx];
        if (n == null) { reset = true; continue; }
        const x = 240 * (p.t - start) / span, y = 35 - 32 * Math.max(0, Math.min(1, n / max));
        d += (reset ? 'M' : 'L') + x.toFixed(1) + ',' + y.toFixed(1);
        reset = false;
      }
      const path = container._paths[j];
      if (path._d !== d) {
        path.setAttribute('d', d);
        path._d = d;
      }
    });
  }
  function storage(card,volumes){
    if(!card._volumes){
      card._volumes=document.createElement('ul');card._volumes.className='volumes';
      card._volumes.setAttribute('aria-label','드라이브별 사용량');card.append(card._volumes);
    }
    const list=card._volumes, signature=JSON.stringify(volumes||[]);
    if(list._signature===signature)return;
    list._signature=signature;list.hidden=!volumes?.length;
    list.replaceChildren(...(volumes||[]).map(([name,total,free,detail])=>{
      const li=document.createElement('li'), label=document.createElement('span'), track=document.createElement('span'), fill=document.createElement('i'), amount=document.createElement('strong'), all=document.createElement('span'), percent=document.createElement('span');
      const used=Math.max(0,total-free), share=100*used/total;
      label.className='vname';label.textContent=name;
      track.className='vtrack';fill.style.width=share+'%';track.append(fill);
      amount.textContent=capacity(used);
      all.className='vtotal';all.textContent='/ '+capacity(total);
      percent.className='vpct';percent.textContent=Math.round(share)+'%';
      li.classList.toggle('low',share>=90);
      li.title=[name,detail,capacity(total)+' 중 '+capacity(free)+' 남음',Math.round(share)+'% 사용'].filter(Boolean).join(' · ');
      li.append(label,track,amount,all,percent);
      return li;
    }));
  }
  function resources(data,history){
    const w=data.windows, vals=w.sample, mem=w.memory;
    const seconds=history.length?Math.round((history.at(-1).t-history[0].t)/1000):0;
    timeEl.textContent=seconds?'최근 '+seconds+'초':'현재';
    for(const [i,name] of ['cpu','gpu'].entries()){
      setUnitValue($(name+'Val'), vals[i]==null?null:String(Math.round(vals[i])), '%');
      updateGraph($(name+'chart'), history, [i], [colors[name]], 100);
    }
    setUnitValue($('ramVal'), (mem[2]+mem[3]).toFixed(1), 'GiB 사용 가능');
    const winSeg=$('winSeg');
    if(!winSeg._bars){
      winSeg.textContent='';
      winSeg._bars=memColors.map(tone=>{const bar=document.createElement('i');bar.style.setProperty('--tone',tone);winSeg.appendChild(bar);return bar;});
    }
    mem.forEach((v,i)=>{winSeg._bars[i].style.flex=String(v);});
    const memEl=$('mem'), memLabels=w.memoryLabels||['사용 중','저장 대기','대기 캐시','빈 공간'];
    if(!memEl._items){
      memEl.textContent='';
      memEl._items=memColors.map((tone,i)=>{
        const sp=document.createElement('span'), sw=document.createElement('i'), txt=document.createTextNode(memLabels[i]), b=document.createElement('b');
        sw.className='swatch';sw.style.setProperty('--tone',tone);
        sp.append(sw,txt,b);memEl.appendChild(sp);
        return {txt,b};
      });
    }
    memEl._items.forEach((it,i)=>{
      if(it.txt.nodeValue!==memLabels[i])it.txt.nodeValue=memLabels[i];
      it.b.textContent=mem[i].toFixed(1)+' GiB';
    });
    $('wslMemory').hidden=$('wslRule').hidden=!data.wsl.installed?.length;
    const vm=w.rows.filter(r=>isVm(r[0]));
    $('wHostLine').hidden=!vm.length;
    if(vm.length){
      $('wHost').textContent=gib(sumKnown(vm.map(r=>r[5]))*1024**3);
      $('wCpu').textContent=pct(sumKnown(vm.map(r=>r[4])));
    }
    $('wLimit').textContent=(data.wsl.limit||'자동').replace(/(\d)([KMG]B)/i,'$1 $2');
    const m=linuxMemory(data);
    $('wNumbers').hidden=!m;
    if(m){
      const used=m.MemTotal-m.MemAvailable;
      $('wUsage').textContent=gib(used*1024)+' 사용';$('wFill').style.width=(100*used/m.MemTotal)+'%';
      $('wAvailable').textContent=gib(m.MemAvailable*1024);$('wTotal').textContent=gib(m.MemTotal*1024);
      $('wSwap').textContent=gib((m.SwapTotal-m.SwapFree)*1024)+' / '+gib(m.SwapTotal*1024);
    }else $('wUsage').textContent=data.wsl.running?.length?'측정 대기':'중지됨';
    const ioEl=$('io'), ioSpecs=[['네트워크','받기','보내기',2,colors.net],['디스크','읽기','쓰기',4,colors.disk]];
    if(!ioEl._cards){
      ioEl.textContent='';
      ioEl._cards=ioSpecs.map(([name,a,b,,tone])=>{
        const art=document.createElement('article'), h3=document.createElement('h3');
        h3.textContent=name;art.appendChild(h3);
        const valsEls=[a,b].map((n,j)=>{
          const kv=document.createElement('div'), sp=document.createElement('span'), ch=document.createElement('i'), st=document.createElement('strong');
          kv.className='kv';ch.className='chip';ch.style.setProperty('--tone',j?colors.other:tone);
          sp.append(ch,document.createTextNode(n));kv.append(sp,st);art.appendChild(kv);
          return {kv,st};
        });
        ioEl.appendChild(art);
        return {art,firstKv:valsEls[0].kv,strongs:valsEls.map(x=>x.st)};
      });
    }
    ioSpecs.forEach(([,,,i,tone],idx)=>{
      const card=ioEl._cards[idx];
      updateGraph(card.art,history,[i,i+1],[tone,colors.other],0,card.firstKv);
      card.strongs[0].textContent=rate(vals[i]);
      card.strongs[1].textContent=rate(vals[i+1]);
    });
    storage(ioEl._cards[1].art,w.volumes);
  }
  function compare(a,b){
    if(a[sort]==null||b[sort]==null)return Number(a[sort]==null)-Number(b[sort]==null);
    return (descending?-1:1)*(a[sort]-b[sort])||a.name.localeCompare(b.name)||a.pid-b.pid;
  }
  function searchable(r,q){
    return [r.name,r.kind,r.pid,r.title,r.project,r.pane,r.distro,r.distro?'WSL':'',...(r.ports||[])].some(v=>v!=null && String(v).toLowerCase().includes(q));
  }
  const HOLD_MS=10000, EASE=0.35;
  let trend=new Map();
  const ease=(prev,next)=>next==null?null:prev==null?next:prev+(next-prev)*EASE;
  function settle(rows,now,next){
    for(const r of rows){
      const s=trend.get(r.key)||{cpu:null,gpu:null,shown:-Infinity};
      s.cpu=ease(s.cpu,r.cpu);s.gpu=ease(s.gpu,r.gpu);
      r.cpu=s.cpu;r.gpu=s.gpu;
      if(r.cpu>=1||r.gpu>=1||r.memory>=(r.distro?96:256)*1024**2||r.run)s.shown=now;
      r.held=now-s.shown<HOLD_MS;
      next.set(r.key,s);
      if(r.members)settle(r.members,now,next);
    }
  }
  function eligible(r){return r.held;}
  function renderRow(row,child,open){
    let tr=nodes.get(row.key);
    if(!tr){
      tr=document.createElement('tr');
      tr.innerHTML='<td><div class="entry"><button class="twist" aria-label="하위 프로세스"></button><button class="nameBtn"><span class="programIcon"></span><span class="nm"></span><span></span></button></div></td><td class="ctx"></td><td class="pidCell"></td><td class="ports"></td><td></td><td></td><td></td>';
      tr.dataset.key=row.key;nodes.set(row.key,tr);
      if(explanation(row)){
        const btn=tr.querySelector('.nameBtn'),{onClick,...handlers}=help.trigger(row.key,true);
        for(const [event,handler] of Object.entries(handlers))btn.addEventListener(event.slice(2).toLowerCase(),handler);
        btn.querySelector('.nm').classList.add('explained');
      }
    }
    tr.className=(child?'child ':'')+(row.key===selected?'sel':'');
    const [arrow,name]=tr.querySelectorAll('button'), [icon,label,badge]=name.children;
    const hasChildren=!!row.members?.length;
    const paused=!!(row.paused||row.members?.some(p=>p.paused));
    tr.classList.toggle('paused',paused);
    arrow.style.visibility=hasChildren?'visible':'hidden';arrow.disabled=!hasChildren;
    arrow.setAttribute('aria-expanded',String(open));arrow.textContent=open?'▾':'▸';
    label.textContent=row.name;
    const png=row.distro?(/^codex(?:$|[- ])/i.test(row.name)?codexIcon:''):icons[row.path];
    if(png && icon.dataset.icon!==row.name){icon.className='programIcon';icon.style.background='center / contain no-repeat url(data:image/png;base64,'+png+')';icon.dataset.icon=row.name;}
    else if(!png&&!icon.classList.contains('genericIcon')){icon.className='programIcon genericIcon';icon.innerHTML='<i></i>';icon.style.background='';delete icon.dataset.icon;}
    icon.setAttribute('aria-hidden','true');
    badge.className=row.distro?'badge'+(paused?' paused':''):'qty';badge.textContent=row.distro?(paused?'WSL · 일시정지':'WSL'):hasChildren?'×'+row.members.length:'';badge.title=row.distro||'';
    name.title=[row.name,row.kind,row.pid?'PID '+row.pid:'',row.title,row.pane].filter(Boolean).join(' · ');
    const ctx=[row.project,row.title].filter(Boolean).join(' · ');
    tr.cells[1].textContent=ctx;tr.cells[1].title=ctx;
    tr.cells[2].textContent=row.pid??'';
    const ports=row.ports||[];
    tr.cells[3].textContent=ports.length?ports[0]+(ports.length>1?' +'+(ports.length-1):''):'';
    tr.cells[3].title=ports.join(', ');
    for(const [i,k] of ['cpu','memory','gpu'].entries()){
      const c=tr.cells[i+4],v=row[k];
      c.textContent=k==='memory'?bytes(v):pct(v);c.className=v==null||v===0?'quiet':k===sort?'current':'';
      if(v==null)c.title='미수집';else c.removeAttribute('title');
    }
    return tr;
  }
  function details(){
    const r=records.get(selected);
    $('dname').textContent=r?r.name:'프로세스를 선택하세요';
    $('pid').title=$('pid').textContent=r?[r.kind,r.distro,r.project,r.pid?'PID '+r.pid:'개별 PID를 선택하세요',r.title,r.pane,...(r.ports||[]).map(p=>':'+p),r.paused?'일시정지':''].filter(Boolean).join(' · '):'';
    const group=!!r&&isGroup(r);
    document.querySelector('.actions').hidden=!r||!!r.distro||(!r.pid&&!group);
    document.querySelector('.linuxActions').hidden=!r?.distro;
    $('copy').hidden=group;
    $('close').hidden=group||r?.kind!=='앱';
    $('kill').hidden=!!r&&!r.distro&&isVm(r.name);
    $('kill').textContent=group?'모두 강제 종료':'강제 종료';
    $('pauseLinux').textContent=r?.paused?'재개':'일시정지';
    for(const b of document.querySelectorAll('.actions button,.linuxActions button'))b.disabled=busy||(!r?.birth&&!group&&!b.id.startsWith('copy'));
  }
  function render(){
    const q=$('query').value.toLowerCase().trim(),visible=[];
    for(const g of groups){
      const found=q&&(searchable(g,q)||g.members?.some(p=>searchable(p,q)));
      if(q?!found:!eligible(g)&&selected!==g.key&&!g.members?.some(p=>p.key===selected))continue;
      visible.push(g);
    }
    const desired=[];
    for(const g of visible.sort(compare)){
      const matches=q&&g.members?.filter(r=>searchable(r,q));
      const open=expanded.has(g.key)||!!(matches?.length&&!searchable(g,q));
      desired.push(renderRow(g,false,open));
      if(open&&g.members)for(const r of (q&&matches?.length?matches:g.members).slice().sort(compare))desired.push(renderRow(r,true,false));
    }
    const keep=new Set(desired);
    for(const tr of [...body.children])if(!keep.has(tr)){tr.remove();nodes.delete(tr.dataset.key);}
    desired.forEach((tr,i)=>{const current=body.children[i];if(current!==tr)body.insertBefore(tr,current||null);});
    if(!desired.length){const td=body.insertRow().insertCell();td.colSpan=7;td.className='noresult';td.textContent='표시할 항목이 없습니다.';}
    $('count').textContent=visible.length+'개';
    for(const b of document.querySelectorAll('[data-sort]')){
      const k=columns[b.dataset.sort],on=k===sort;
      b.textContent=(on?(descending?'↓ ':'↑ '):'')+({cpu:'CPU',gpu:'GPU',memory:'메모리'})[k];
      if(on)b.parentNode.setAttribute('aria-sort',descending?'descending':'ascending');else b.parentNode.removeAttribute('aria-sort');
    }
    for(const b of document.querySelectorAll('[data-k]'))b.setAttribute('aria-pressed',String(columns[b.dataset.k]===sort));
    if(!desired.some(tr=>tr.dataset.key===selected))selected='';
    details();
    placeHelp();
    syncUiState();
  }
  function update(data,history,nextIcons,nextCodex){
    icons=nextIcons;codexIcon=nextCodex;groups=windowsGroups(data.windows.rows).concat(guestGroups(data.guests));
    const m=linuxMemory(data);
    if(m)for(const g of groups)if(!g.distro&&isVm(g.name)){g.used=(m.MemTotal-m.MemAvailable)*1024;g.title='리눅스 실사용 '+bytes(g.used);}
    const next=new Map();settle(groups,Date.now(),next);trend=next;
    records=new Map();for(const g of groups){records.set(g.key,g);for(const r of g.members||[])records.set(r.key,r);}
    for(const key of expanded)if(!records.has(key))expanded.delete(key);
    for(const g of groups)if(g.members?.some(p=>p.key===selected))expanded.add(g.key);
    resources(data,history);render();
  }
  async function control(r,action){
    if(!r||busy)return;
    busy=true;details();
    const targets=isGroup(r)?r.members.filter(p=>p.birth).map(p=>({pid:p.pid,birth:p.birth})):null;
    try{
      const reply=await host.action(targets?{targets,action}:{pid:r.pid,birth:r.birth,distro:r.distro||'',action,tree:isTree(r)});
      const n=reply?.count;
      feedback.textContent=r.name+' · '+labels[action]+(targets?' '+n+'/'+targets.length+'개':n>1?' · '+n+'개':'');
    }
    catch(e){feedback.textContent='처리 실패 · '+(errors[e.message.toLowerCase()]||e.message);}
    finally{busy=false;details();}
  }
  function confirm(r,action){
    const group=isGroup(r);
    if(!r||!r.birth&&!group)return;
    confirming={r,action};const dlg=$('linuxDlg');
    dlg.querySelector('h2').textContent=action==='kill'?'프로세스를 강제 종료할까요?':'프로세스를 종료할까요?';
    $('linuxTarget').textContent=[r.name,r.distro||'Windows',group?r.members.length+'개 프로세스':'PID '+r.pid].join(' · ');
    const signal=action==='kill'?'SIGKILL':'SIGTERM';
    $('confirmNote').textContent=group?'같은 실행 파일의 프로세스를 모두 종료합니다. 저장하지 않은 작업은 사라집니다.'
      :isTree(r)?'이 프로세스와 하위 프로세스 전체에 '+signal+'을 보냅니다.'
      :r.distro?'이 PID에만 '+signal+'을 보냅니다.':'저장하지 않은 작업은 사라집니다.';
    dlg.returnValue='';
    dlg.showModal();
  }
  $('linuxDlg').onclose=()=>{const c=confirming;confirming=null;if(c&&$('linuxDlg').returnValue==='ok')control(c.r,c.action);};
  document.addEventListener('click',async e=>{
    const tr=e.target.closest('tr[data-key]'), b=e.target.closest('button');
    if(tr){const r=records.get(tr.dataset.key);if(!r)return;
      if(b?.classList.contains('twist')||(!r.pid&&b)){if(expanded.has(r.key))expanded.delete(r.key);else expanded.add(r.key);}
      selected=r.key;feedback.textContent='';render();return;}
    if(!b)return;
    if(b.dataset.sort||b.dataset.k){const k=columns[b.dataset.sort||b.dataset.k];descending=b.dataset.k||sort!==k?true:!descending;sort=k;if(b.dataset.k)$('query').value='';render();return;}
    const r=records.get(selected);
    if(!r)return;
    if(b.id==='copy'||b.id==='copyLinux'){try{await navigator.clipboard.writeText(String(r.pid));feedback.textContent='PID '+r.pid+' 복사됨';}catch{feedback.textContent='PID '+r.pid;}}
    if(b.id==='pauseLinux')control(r,r.paused?'resume':'pause');
    if(b.id==='close')control(r,'close');
    if(b.id==='kill'||b.dataset.signal)confirm(r,b.dataset.signal==='SIGTERM'?'terminate':'kill');
  });
  const criteria = $('criteria'), trigger = $('criteriaHelp'), card = $('procHelp'), root = document.querySelector('main');
  let shownHelp = null;
  function fillProcessHelp() {
    const r = records.get(shownHelp.id), info = explanation(r);
    if (!info) return false;
    const [title, body, tip] = info;
    $('procHelpTitle').textContent = title;
    $('procHelpBody').textContent = body;
    $('procHelpNow').textContent = ['메모리 ' + bytes(r.memory), r.used != null ? '리눅스 실사용 ' + bytes(r.used) : '', 'CPU ' + pct(r.cpu), r.gpu ? 'GPU ' + pct(r.gpu) : ''].filter(Boolean).join(' · ');
    $('procHelpTip').textContent = tip;
    return true;
  }
  function placeHelp() {
    if (!shownHelp) return;
    const box = shownHelp.id === 'criteria' ? criteria : card, el = shownHelp.el;
    if (!el.isConnected || box === card && !fillProcessHelp()) return help.close();
    const process = el.closest('.process'), stats = root.querySelector('.res');
    const stacked = stats.offsetLeft === process.offsetLeft;
    box.style.maxWidth = Math.max(0, (stacked ? root.clientWidth : stats.offsetWidth) - 24) + 'px';
    const spot = window.panelHelp.position(root, box, el, process);
    if (stacked) {
      const rect = el.getBoundingClientRect();
      spot.top = (rect.top >= box.offsetHeight + 8 ? rect.top - box.offsetHeight - 8 : rect.bottom + 8)
        - root.getBoundingClientRect().top;
    }
    box.style.top = spot.top + 'px';
    box.style.left = spot.left + 'px';
  }
  const help = window.panelHelp.controller(next => {
    shownHelp = next;
    criteria.hidden = next?.id !== 'criteria';
    card.hidden = !next || next.id === 'criteria';
    trigger.setAttribute('aria-expanded', String(next?.id === 'criteria'));
    placeHelp();
  });
  for (const [event, handler] of Object.entries(help.trigger('criteria'))) {
    trigger.addEventListener(event.slice(2).toLowerCase(), handler);
  }
  window.addEventListener('resize', placeHelp);
  document.querySelector('.layout').addEventListener('scroll', placeHelp, {passive:true});
  document.querySelector('.tablewrap').addEventListener('scroll', placeHelp, {passive:true});
  window.addEventListener('keydown', e => {
    if (e.key === 'Escape' && shownHelp) {
      e.stopImmediatePropagation();
      help.close();
    }
  }, true);
  $('query').oninput=render;
  $('query').addEventListener('keydown',e=>{
    if(e.key!=='Escape'||!$('query').value)return;
    e.preventDefault();e.stopPropagation();
    $('query').value='';render();
  });
  window.taskUpdate=update;
  window.taskStatus=s=>{feedback.textContent=s;};
  if(host)host.connect(window);
})();
