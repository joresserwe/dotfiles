function startTaskHost(zebar, invoke) {
  const channel = new BroadcastChannel('mac-bar-task-monitor-v1');
  const client = crypto.randomUUID();
  const visible = new Map();
  const actions = new Map();
  const icons = Object.create(null);
  let codexIcon = '', history = [], latest = null, frame = null, isOpen = false, warmUntil = 0;
  let leader = false, child = null, timer, watchdog, heartbeat, reading = false, generation = 0;
  const report = (text) => frame?.taskStatus?.(text);
  const active = () => isOpen || Date.now() < warmUntil || [...visible.values()].some(t => Date.now() - t < 7000);
  function deliver(data) {
    if (frame && Array.isArray(data?.windows?.rows)) frame.taskUpdate?.(data, history, icons, codexIcon);
  }
  function accept(data) {
    if (data.windows.icons) Object.assign(icons, data.windows.icons);
    if (data.wsl.codexIcon) codexIcon = data.wsl.codexIcon;
    history = history.filter(p => p.t >= data.time - 30000);
    history.push({ t: data.time, values: data.windows.sample });
    if (Array.isArray(data.windows.rows)) {
      latest = data;
      deliver(data);
    } else if (latest) {
      latest = { ...latest, time: data.time, windows: { ...latest.windows, memory: data.windows.memory, sample: data.windows.sample } };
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
    if (leader && !reading) timer = setTimeout(sample, delay);
  }
  function restart(message) {
    generation++;
    if (child) invoke('shell_kill', {pid:child.processId}).catch(()=>{});
    child=null; reading=false; clearTimeout(watchdog);
    report(message); channel.postMessage({kind:'error',message}); schedule(2500);
  }
  async function write(command) {
    if (!child) throw new Error('수집기를 연결하는 중입니다.');
    await invoke('shell_write', {pid:child.processId,buffer:JSON.stringify(command)+'\n'});
  }
  async function sample() {
    if (reading || !leader) return;
    reading=true;
    const start=performance.now(), token=generation;
    try {
      if (!child) {
        const cwd=zebar.currentWidget().htmlPath.replace(/[^\\/]+$/, '');
        child=await zebar.shellSpawn('powershell.exe',['-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File','.\\task-processes.ps1'],{cwd});
        child.onExit(()=>{if(token===generation)restart('수집기를 다시 연결하고 있습니다.');});
        child.onStdout(line=>{
          if(token!==generation || !line.trim())return;
          let data;
          try {data=JSON.parse(line);}catch{return restart('측정 데이터를 다시 읽는 중입니다.');}
          if(data.request){finish(data);channel.postMessage({kind:'result',data});return;}
          clearTimeout(watchdog);reading=false;
          if(data.error){restart(data.error);return;}
          data.time=Date.now();
          accept(data);channel.postMessage({kind:'sample',data});
          if(active()&&!Array.isArray(data.windows.rows))schedule(0);
          else schedule(Math.max(0,(active()?1000:6000)-(performance.now()-host.lastSent)));
        });
      }
      host.lastSent=start;
      watchdog=setTimeout(()=>restart('수집기 응답을 기다리는 중입니다.'),30000);
      await write({full:active()});
    } catch(err) {if(token===generation)restart(String(err));}
  }
  function action(cmd){
    if(!isOpen) return Promise.reject(new Error('패널이 닫혔습니다.'));
    const request=crypto.randomUUID();
    return new Promise((resolve,reject)=>{
      const timeout=setTimeout(()=>{actions.delete(request);reject(new Error('응답을 확인하지 못했습니다.'));},6000);
      actions.set(request,{resolve,reject,timeout});
      const data={...cmd,request};
      if(leader)write(data).catch(err=>finish({request,error:String(err)}));
      else channel.postMessage({kind:'action',client,data});
    });
  }
  channel.onmessage=({data:m})=>{
    if(m.kind==='sample'&&!leader)accept(m.data);
    if(m.kind==='result')finish(m.data);
    if(m.kind==='error'&&!leader)report(m.message);
    if(m.kind==='hello'&&leader&&(latest||history.length))channel.postMessage({kind:'cache',to:m.client,latest,icons,codexIcon,history});
    if(m.kind==='cache'&&m.to===client){Object.assign(icons,m.icons);codexIcon=m.codexIcon;history=m.history;if(m.latest)latest=m.latest;deliver(latest);}
    if(m.kind==='visible'){if(m.open)visible.set(m.client,Date.now());else visible.delete(m.client);if(m.warm)warmUntil=Math.max(warmUntil,Date.now()+2000);if(leader&&m.immediate)schedule(0);}
    if(m.kind==='action'&&leader)write(m.data).catch(err=>channel.postMessage({kind:'result',data:{request:m.data.request,error:String(err)}}));
  };
  const host={
    connect(win){frame=win;deliver(latest);},
    action,
    warm(){
      if(isOpen||Date.now()<warmUntil-1000)return;
      warmUntil=Date.now()+2000;
      if(leader)schedule(0);
      else channel.postMessage({kind:'visible',client,open:false,warm:true,immediate:true});
    },
    visible(open){
      isOpen=open;if(!open)frame=null;
      clearInterval(heartbeat);
      channel.postMessage({kind:'visible',client,open,immediate:open});
      if(open){if(leader)schedule(0);heartbeat=setInterval(()=>channel.postMessage({kind:'visible',client,open:true}),2000);}
    }
  };
  const lead=()=>{leader=true;schedule(0);return new Promise(()=>{});};
  if(navigator.locks)navigator.locks.request('mac-bar-task-sampler-v1',lead);else lead();
  channel.postMessage({kind:'hello',client});
  window.addEventListener('pagehide',()=>{clearInterval(heartbeat);clearTimeout(timer);clearTimeout(watchdog);leader=false;generation++;if(child)invoke('shell_kill',{pid:child.processId}).catch(()=>{});channel.close();},{once:true});
  return host;
}
