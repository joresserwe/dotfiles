using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net.NetworkInformation;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Web.Script.Serialization;

public sealed class TaskWindows {
    private class Meta {
        public long created;
        public string birth, group, path, project;
        public bool sessionZero;
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct MEMORYSTATUSEX {
        public uint dwLength;
        public uint dwMemoryLoad;
        public ulong ullTotalPhys;
        public ulong ullAvailPhys;
        public ulong ullTotalPageFile;
        public ulong ullAvailPageFile;
        public ulong ullTotalVirtual;
        public ulong ullAvailVirtual;
        public ulong ullAvailExtendedVirtual;
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct UNICODE_STRING {
        public ushort Length;
        public ushort MaximumLength;
        public IntPtr Buffer;
    }
    private readonly PerformanceCounterCategory mem = new PerformanceCounterCategory("Memory");
    private readonly PerformanceCounterCategory processor = new PerformanceCounterCategory("Processor");
    private readonly PerformanceCounterCategory disk = new PerformanceCounterCategory("PhysicalDisk");
    private readonly PerformanceCounterCategory gpu = new PerformanceCounterCategory("GPU Engine");
    private readonly HashSet<string> excludedGpu;
    private readonly Dictionary<int, Meta> meta = new Dictionary<int, Meta>();
    private readonly Dictionary<string,string> icons = new Dictionary<string,string>(StringComparer.OrdinalIgnoreCase);
    private Dictionary<string,string> freshIcons = new Dictionary<string,string>();
    private readonly long totalMemory;
    private readonly int cores = Environment.ProcessorCount;
    private readonly Stopwatch clock = Stopwatch.StartNew();
    private class Snapshot {
        public double at;
        public long ticks;
        public Dictionary<string,long> cpu;
        public Dictionary<string,CounterSample> gpu;
    }
    private struct ProcessInfo {
        public int pid, session;
        public long created, cpu, privateBytes;
        public string name;
    }
    private readonly Queue<Snapshot> history = new Queue<Snapshot>();
    private Dictionary<string,CounterSample> lastGpuSamples;
    private double? lastGpuPercent;
    private double lastGpuAt = -10;
    private bool noHardwareGpu;
    private IntPtr processBuffer = IntPtr.Zero;
    private int processBufferSize;
    private readonly Dictionary<string,CounterSample> prev = new Dictionary<string,CounterSample>();
    private readonly JavaScriptSerializer json = new JavaScriptSerializer { MaxJsonLength = 16777216 };
    private Dictionary<int,string> titles = new Dictionary<int,string>();
    private double lastTitles = -30, networkTime, lastNic = -30, lastPorts = -30, lastVolumes = -30;
    private List<object[]> volumes = new List<object[]>();
    private Dictionary<int,SortedSet<int>> listening = new Dictionary<int,SortedSet<int>>();
    private NetworkInterface nic;
    private long rx,tx;
    private const double GiB = 1073741824.0;
    private delegate bool EnumWindow(IntPtr handle, IntPtr data);
    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumWindow cb, IntPtr data);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] private static extern int GetWindowText(IntPtr hwnd,StringBuilder text,int size);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hwnd,out int pid);
    [DllImport("user32.dll")] private static extern int GetSystemMetrics(int index);
    [DllImport("kernel32.dll")] private static extern bool IsProcessCritical(IntPtr handle,out bool critical);
    [DllImport("kernel32.dll")] private static extern IntPtr OpenProcess(uint access,bool inherit,int pid);
    [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr handle);
    [DllImport("kernel32.dll",SetLastError=true)] private static extern bool GlobalMemoryStatusEx(ref MEMORYSTATUSEX buffer);
    [DllImport("iphlpapi.dll")] private static extern uint GetExtendedTcpTable(IntPtr table,ref int size,bool order,int family,int tableClass,uint reserved);
    [DllImport("ntdll.dll")] private static extern int NtQuerySystemInformation(int infoClass,IntPtr buffer,int length,out int needed);
    [DllImport("ntdll.dll")] private static extern int NtQueryInformationProcess(IntPtr handle,int infoClass,IntPtr info,int length,out int needed);
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode)] private static extern bool QueryFullProcessImageName(IntPtr h,int flags,StringBuilder path,ref int size);
    private readonly Dictionary<string,Tuple<int,string>> gpuInstances = new Dictionary<string,Tuple<int,string>>();
    private readonly Regex gpuName = new Regex(@"^pid_(\d+)_((luid_\w+?)_phys_\d+_eng_\d+)_",RegexOptions.Compiled|RegexOptions.IgnoreCase);
    private static long PhysicalMemoryBytes() {
        var status = new MEMORYSTATUSEX { dwLength = (uint)Marshal.SizeOf(typeof(MEMORYSTATUSEX)) };
        return GlobalMemoryStatusEx(ref status) ? (long)status.ullTotalPhys : 0L;
    }
    public static string ScreenSignature() {
        return GetSystemMetrics(80) + ":" + GetSystemMetrics(76) + "," + GetSystemMetrics(77) + "," + GetSystemMetrics(78) + "," + GetSystemMetrics(79);
    }
    public TaskWindows(string[] ignored) : this(0, ignored) {}
    public TaskWindows(long bytes,string[] ignored) {
        totalMemory = bytes > 0 ? bytes : PhysicalMemoryBytes();
        excludedGpu = new HashSet<string>(ignored ?? new string[0], StringComparer.OrdinalIgnoreCase);
    }
    private static double? Delta(CounterSample a,CounterSample b) {
        if(b.TimeStamp100nSec<=a.TimeStamp100nSec)return null;
        return Math.Max(0,CounterSample.Calculate(a,b));
    }
    private double? Rate(string key,CounterSample sample) {
        CounterSample old; double? value=prev.TryGetValue(key,out old)?Delta(old,sample):null;
        prev[key]=sample;return value;
    }
    private static long MemoryValue(InstanceDataCollectionCollection data,string key) {
        foreach(InstanceData inst in data[key].Values)return inst.RawValue;
        return 0;
    }
    private void ReadTitles() {
        titles.Clear();
        EnumWindows(delegate(IntPtr h,IntPtr unused){
            if(IsWindowVisible(h)){
                var title=new StringBuilder(300);
                if(GetWindowText(h,title,title.Capacity)>0){int id;GetWindowThreadProcessId(h,out id);if(!titles.ContainsKey(id))titles[id]=title.ToString();}
            }
            return true;
        },IntPtr.Zero);
    }
    private void ReadPorts() {
        var next=new Dictionary<int,SortedSet<int>>();
        foreach(var f in new[]{new{family=2,row=24,port=8,pid=20},new{family=23,row=56,port=20,pid=52}}){
            for(int attempt=0;attempt<3;attempt++){
                int size=0;GetExtendedTcpTable(IntPtr.Zero,ref size,false,f.family,3,0);
                if(size<=0)break;
                var buffer=Marshal.AllocHGlobal(size);
                try{
                    if(GetExtendedTcpTable(buffer,ref size,false,f.family,3,0)!=0)continue;
                    int count=Marshal.ReadInt32(buffer);
                    for(int i=0;i<count;i++){
                        var row=IntPtr.Add(buffer,4+i*f.row);
                        int raw=Marshal.ReadInt32(row,f.port),pid=Marshal.ReadInt32(row,f.pid);
                        SortedSet<int> set;if(!next.TryGetValue(pid,out set))next[pid]=set=new SortedSet<int>();
                        set.Add(((raw&0xFF)<<8)|((raw>>8)&0xFF));
                    }
                    break;
                }finally{Marshal.FreeHGlobal(buffer);}
            }
        }
        listening=next;
    }
    private static readonly Regex absolutePath=new Regex(@"(?i)(?:[a-z]:|\\\\)[^""\s;]+",RegexOptions.Compiled);
    private static readonly Regex wslHome=new Regex(@"(?i)^\\\\wsl(?:\.localhost|\$)\\[^\\]+\\home\\[^\\]+",RegexOptions.Compiled);
    private static readonly string[] markers={"package.json","pyproject.toml","Cargo.toml","go.mod","pom.xml","build.gradle","build.gradle.kts","settings.gradle","settings.gradle.kts"};
    private static readonly HashSet<string> vendored=new HashSet<string>(new[]{"node_modules","site-packages",".gradle",".m2",".cargo",".cache"},StringComparer.OrdinalIgnoreCase);
    private static readonly Dictionary<string,Tuple<int,string>> projects=new Dictionary<string,Tuple<int,string>>(StringComparer.OrdinalIgnoreCase);
    private static bool IsRepo(string dir){string git=Path.Combine(dir,".git");return Directory.Exists(git)||File.Exists(git);}
    private static string ProjectName(string dir,string home){
        var parts=dir.StartsWith(home+"\\",StringComparison.OrdinalIgnoreCase)?dir.Substring(home.Length+1).Split('\\'):new string[0];
        return parts.Length>=3?parts[parts.Length-2]+" / "+parts[parts.Length-1]:Path.GetFileName(dir);
    }
    private static Tuple<int,string> FindProject(string path){
        var wsl=wslHome.Match(path);
        string home=(wsl.Success?wsl.Value:Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)).TrimEnd('\\'),marked=null;
        for(var dir=path;!String.IsNullOrEmpty(dir);dir=Path.GetDirectoryName(dir)){
            if(String.Equals(dir.TrimEnd('\\'),home,StringComparison.OrdinalIgnoreCase))break;
            if(IsRepo(dir))return Tuple.Create(0,ProjectName(dir,home));
            if(marked==null&&!dir.Split('\\').Any(vendored.Contains)&&markers.Any(m=>File.Exists(Path.Combine(dir,m))))marked=dir;
        }
        return marked==null?null:Tuple.Create(1,ProjectName(marked,home));
    }
    private static string ProjectLabel(string cmd){
        if(projects.Count>4096)projects.Clear();
        Tuple<int,string> best=null;
        foreach(Match match in absolutePath.Matches(cmd??"").Cast<Match>().Take(8)){
            string path=match.Value.Replace('/','\\').TrimEnd('\\');
            Tuple<int,string> found;
            if(!projects.TryGetValue(path,out found)){
                try{found=FindProject(path);}catch{found=null;}
                projects[path]=found;
            }
            if(found!=null&&(best==null||found.Item1<best.Item1))best=found;
            if(best!=null&&best.Item1==0)break;
        }
        return best==null?"":best.Item2;
    }
    private List<ProcessInfo> ReadProcesses() {
        if(IntPtr.Size!=8)throw new PlatformNotSupportedException("64-bit PowerShell required");
        while(true){
            if(processBuffer==IntPtr.Zero){processBufferSize=Math.Max(processBufferSize,1<<20);processBuffer=Marshal.AllocHGlobal(processBufferSize);}
            int needed,status=NtQuerySystemInformation(5,processBuffer,processBufferSize,out needed);
            if(status==unchecked((int)0xC0000004)){
                Marshal.FreeHGlobal(processBuffer);processBuffer=IntPtr.Zero;
                processBufferSize=Math.Max(needed+65536,processBufferSize*2);
                continue;
            }
            if(status!=0)throw new InvalidOperationException("NtQuerySystemInformation 0x"+status.ToString("X8"));
            break;
        }
        var list=new List<ProcessInfo>(512);
        for(int offset=0;;){
            var e=IntPtr.Add(processBuffer,offset);
            int length=Marshal.ReadInt16(e,56)&0xFFFF;var name=Marshal.ReadIntPtr(e,64);
            list.Add(new ProcessInfo{
                privateBytes=Marshal.ReadInt64(e,8),created=Marshal.ReadInt64(e,32),cpu=Marshal.ReadInt64(e,40)+Marshal.ReadInt64(e,48),
                name=name==IntPtr.Zero?"":Marshal.PtrToStringUni(name,length/2),
                pid=(int)Marshal.ReadIntPtr(e,80).ToInt64(),session=Marshal.ReadInt32(e,100)});
            int next=Marshal.ReadInt32(e,0);if(next==0)break;offset+=next;
        }
        return list;
    }
    private static string ReadCommandLine(int pid) {
        var h = OpenProcess(0x1000, false, pid);
        if (h == IntPtr.Zero) return "";
        int cap = 2048;
        var buf = IntPtr.Zero;
        try {
            buf = Marshal.AllocHGlobal(cap);
            int needed;
            int status = NtQueryInformationProcess(h, 60, buf, cap, out needed);
            if ((status == unchecked((int)0xC0000004) || status == unchecked((int)0xC0000023) || status == unchecked((int)0x80000005)) && needed > cap) {
                Marshal.FreeHGlobal(buf);
                cap = needed + 256;
                buf = Marshal.AllocHGlobal(cap);
                status = NtQueryInformationProcess(h, 60, buf, cap, out needed);
            }
            if (status != 0) return "";
            var us = (UNICODE_STRING)Marshal.PtrToStructure(buf, typeof(UNICODE_STRING));
            if (us.Buffer == IntPtr.Zero || us.Length == 0) return "";
            return Marshal.PtrToStringUni(us.Buffer, us.Length / 2) ?? "";
        } catch {
            return "";
        } finally {
            if (buf != IntPtr.Zero) Marshal.FreeHGlobal(buf);
            CloseHandle(h);
        }
    }
    private Meta NewMeta(int id,long created,string name,bool sessionZero,List<int> needProject) {
        var m=new Meta{created=created,birth=created.ToString(CultureInfo.InvariantCulture),group=name+"#"+id,path="",project="",sessionZero=sessionZero};
        var h=OpenProcess(0x1000,false,id);
        if(h!=IntPtr.Zero)try{
            int size=1024;var path=new StringBuilder(size);
            if(QueryFullProcessImageName(h,0,path,ref size))m.path=path.ToString();
        }finally{CloseHandle(h);}
        if(m.path.Length>0&&!Regex.IsMatch(name,@"^(svchost|dllhost|rundll32|msedgewebview2|javaw?|node|codex|claude)$",RegexOptions.IgnoreCase))m.group=m.path;
        if(Regex.IsMatch(name,@"^(javaw?|node|codex|claude)$",RegexOptions.IgnoreCase))needProject.Add(id);
        return m;
    }
    private void ResolveProjects(List<int> pids) {
        foreach (int id in pids) {
            Meta m;
            if (!meta.TryGetValue(id, out m)) continue;
            string cmd = ReadCommandLine(id);
            if (cmd.Length == 0) continue;
            m.project = ProjectLabel(cmd);
            if (m.project.Length == 0) {
                var jar = Regex.Match(cmd, @"(?i)-jar\s+""?([^""]+?\.jar)\b");
                if (jar.Success) m.project = Path.GetFileName(jar.Groups[1].Value);
            }
        }
    }
    private void IconFor(string path){
        if(path.Length==0||icons.ContainsKey(path))return;
        string png=null;
        try {using(var ico=Icon.ExtractAssociatedIcon(path))if(ico!=null)using(var bmp=ico.ToBitmap())using(var stream=new MemoryStream()){
            bmp.Save(stream,ImageFormat.Png);png=Convert.ToBase64String(stream.ToArray());
        }}catch{}
        icons[path]=png;if(png!=null)freshIcons[path]=png;
    }
    public string Control(int pid,string birth,string action){
        Meta m;
        if(pid<=4||!meta.TryGetValue(pid,out m)||String.IsNullOrEmpty(birth)||birth!=m.birth)throw new InvalidOperationException("Process changed");
        Process found;
        try{found=Process.GetProcessById(pid);}catch(ArgumentException){throw new InvalidOperationException("Process changed");}
        using(var p=found){
            var handle=p.Handle;
            if(p.StartTime.ToUniversalTime().ToFileTimeUtc().ToString()!=birth)throw new InvalidOperationException("Process changed");
            if(action=="close"){if(!p.CloseMainWindow())throw new InvalidOperationException("No closable window");}
            else if(action=="kill"){bool critical;if(!IsProcessCritical(handle,out critical)||critical)throw new InvalidOperationException("Protected process");p.Kill();}
            else throw new ArgumentException("Unknown action");
        }return "ok";
    }
    private double? ReadGpu(bool full, Snapshot older, double now, out Dictionary<string,CounterSample> graphics, out Dictionary<int,double> byPid, out bool gpuOk) {
        graphics = new Dictionary<string,CounterSample>();
        byPid = full ? new Dictionary<int,double>() : null;
        gpuOk = false;
        if (noHardwareGpu) return null;
        var prevSamples = lastGpuSamples;
        bool hadBaseline = prevSamples != null;
        bool sawHardware = false;
        var byEngine = new Dictionary<string,double>();
        try {
            var col = gpu.ReadCategory()["Utilization Percentage"];
            if (col != null) {
                if (gpuInstances.Count > 8192) gpuInstances.Clear();
                foreach (InstanceData inst in col.Values) {
                    Tuple<int,string> engine;
                    if (!gpuInstances.TryGetValue(inst.InstanceName, out engine)) {
                        var match = gpuName.Match(inst.InstanceName);
                        engine = match.Success && !excludedGpu.Contains(match.Groups[3].Value)
                            ? Tuple.Create(Int32.Parse(match.Groups[1].Value), match.Groups[2].Value)
                            : null;
                        gpuInstances[inst.InstanceName] = engine;
                    }
                    if (engine == null) continue;
                    sawHardware = true;
                    graphics[inst.InstanceName] = inst.Sample;
                    CounterSample old;
                    if (full) {
                        int id = engine.Item1;
                        if ((older != null && older.gpu != null && older.gpu.TryGetValue(inst.InstanceName, out old))
                            || (prevSamples != null && prevSamples.TryGetValue(inst.InstanceName, out old))) {
                            double v = Delta(old, inst.Sample) ?? 0;
                            double former;
                            byPid.TryGetValue(id, out former);
                            byPid[id] = Math.Max(former, v);
                        }
                    }
                    if (prevSamples != null && prevSamples.TryGetValue(inst.InstanceName, out old)) {
                        double? d = Delta(old, inst.Sample);
                        if (d.HasValue) {
                            var k = engine.Item2;
                            double sum;
                            byEngine.TryGetValue(k, out sum);
                            byEngine[k] = sum + d.Value;
                            gpuOk = true;
                        }
                    }
                }
            }
        } catch {}
        if (!sawHardware) {
            noHardwareGpu = true;
            lastGpuPercent = null;
            return null;
        }
        lastGpuSamples = graphics;
        lastGpuAt = now;
        double? pct = null;
        if (gpuOk) {
            pct = Math.Min(100.0, byEngine.Values.Max());
            lastGpuPercent = pct;
        } else if (hadBaseline) {
            pct = 0.0;
            gpuOk = true;
            lastGpuPercent = pct;
        }
        return pct;
    }
    public string SampleGpuOnly() {
        if (noHardwareGpu) return "{\"kind\":\"gpu\",\"gpu\":null,\"noGpu\":true}";
        var now = clock.Elapsed.TotalSeconds;
        double? pct;
        if (lastGpuSamples != null && now - lastGpuAt < 0.4) {
            pct = lastGpuPercent;
        } else {
            Dictionary<string,CounterSample> graphics;
            Dictionary<int,double> byPid;
            bool gpuOk;
            pct = ReadGpu(false, null, now, out graphics, out byPid, out gpuOk);
            if (noHardwareGpu) return "{\"kind\":\"gpu\",\"gpu\":null,\"noGpu\":true}";
        }
        return "{\"kind\":\"gpu\",\"gpu\":" + (pct.HasValue ? Math.Round(pct.Value, 1).ToString(CultureInfo.InvariantCulture) : "null") + "}";
    }
    private static List<object[]> ReadVolumes() {
        var found = new List<object[]>();
        foreach (var drive in DriveInfo.GetDrives()) {
            try {
                if ((drive.DriveType != DriveType.Fixed && drive.DriveType != DriveType.Removable) || !drive.IsReady || drive.TotalSize <= 0) continue;
                found.Add(new object[]{drive.Name.TrimEnd('\\'), drive.TotalSize, drive.AvailableFreeSpace, drive.VolumeLabel});
            } catch {}
        }
        return found;
    }
    public string Sample(bool full){
        var now=clock.Elapsed.TotalSeconds;
        if(full && now-lastTitles>2){ReadTitles();lastTitles=now;}
        if(full && now-lastPorts>2){try{ReadPorts();}catch{}lastPorts=now;}
        if(full && now-lastVolumes>10){try{volumes=ReadVolumes();}catch{}lastVolumes=now;}
        var processesNow=ReadProcesses();var ticks=clock.Elapsed.Ticks;
        var current=new Dictionary<string,long>(processesNow.Count);
        while(history.Count>1 && now-history.ElementAt(1).at>=5)history.Dequeue();
        var older=history.Count==0?null:history.Peek();
        Dictionary<string,CounterSample> graphics;
        Dictionary<int,double> byPid;
        bool gpuOk;
        double? gpuSystem;
        if (!full && lastGpuSamples != null && now - lastGpuAt < 0.75) {
            graphics = lastGpuSamples;
            byPid = null;
            gpuSystem = lastGpuPercent;
            gpuOk = gpuSystem.HasValue;
        } else {
            gpuSystem = ReadGpu(full, older, now, out graphics, out byPid, out gpuOk);
        }
        List<object[]> rows=full?new List<object[]>(processesNow.Count):null;
        List<int> needProject=full?new List<int>():null;
        var alive=new HashSet<int>();
        foreach(var p in processesNow){
            int id=p.pid;if(id<=0)continue;
            string identity=id+"/"+p.created;current[identity]=p.cpu;alive.Add(id);
            if(!full)continue;
            Meta m;string name=p.name.EndsWith(".exe",StringComparison.OrdinalIgnoreCase)?p.name.Substring(0,p.name.Length-4):p.name;
            if(!meta.TryGetValue(id,out m)||m.created!=p.created)meta[id]=m=NewMeta(id,p.created,name,p.session==0,needProject);
            string title;titles.TryGetValue(id,out title);
            long old;double? cpu=older!=null&&ticks>older.ticks&&older.cpu.TryGetValue(identity,out old)?(double?)Math.Max(0,100.0*(p.cpu-old)/((ticks-older.ticks)*(double)cores)):null;
            double value;double? pg=byPid.TryGetValue(id,out value)?Math.Min(100,value):gpuOk?(double?)0:null;
            string kind=title!=null?"app":m.sessionZero?"system":"background";
            SortedSet<int> ports;listening.TryGetValue(id,out ports);
            rows.Add(new object[]{name,m.group==m.path?null:m.group,id,kind,cpu.HasValue?(double?)Math.Round(cpu.Value,2):null,p.privateBytes/GiB,pg.HasValue?(double?)Math.Round(pg.Value,1):null,m.birth,title,m.project,m.path,ports});
        }
        if(full){
            if(needProject.Count>0){
                ResolveProjects(needProject);
                foreach(var r in rows){Meta m;if(meta.TryGetValue((int)r[2],out m))r[9]=m.project;}
            }
            var missing=rows.Where(r=>!icons.ContainsKey((string)r[10])&&((string)r[10]).Length>0)
                .OrderByDescending(r=>Convert.ToDouble(r[5])+Convert.ToDouble(r[4])+Convert.ToDouble(r[6]))
                .Select(r=>(string)r[10]).Distinct(StringComparer.OrdinalIgnoreCase).Take(5);
            foreach(var path in missing.ToArray())IconFor(path);
        }
        if(meta.Count>0){
            foreach(var id in meta.Keys.Where(k=>!alive.Contains(k)).ToArray())meta.Remove(id);
        }
        history.Enqueue(new Snapshot{at=now,ticks=ticks,cpu=current,gpu=graphics});
        var memory=mem.ReadCategory();
        double standby=MemoryValue(memory,"Standby Cache Core Bytes")+MemoryValue(memory,"Standby Cache Normal Priority Bytes")+MemoryValue(memory,"Standby Cache Reserve Bytes");
        double mod=MemoryValue(memory,"Modified Page List Bytes"), free=MemoryValue(memory,"Free & Zero Page List Bytes");
        var cpuSystem=Rate("cpu",processor.ReadCategory()["% Processor Time"]["_Total"].Sample);
        double? read=null,write=null,received=null,sent=null;
        try{var drives=disk.ReadCategory();read=Rate("read",drives["Disk Read Bytes/sec"]["_Total"].Sample);write=Rate("write",drives["Disk Write Bytes/sec"]["_Total"].Sample);}catch{}
        try{
            if(now-lastNic>10){var next=NetworkInterface.GetAllNetworkInterfaces().FirstOrDefault(n=>n.OperationalStatus==OperationalStatus.Up && n.GetIPProperties().GatewayAddresses.Count>0);
                if(nic==null||next==null||next.Id!=nic.Id)networkTime=0;nic=next;lastNic=now;}
            if(nic!=null){var stats=nic.GetIPStatistics();if(networkTime>0&&now>networkTime){received=Math.Max(0,(stats.BytesReceived-rx)/(now-networkTime));sent=Math.Max(0,(stats.BytesSent-tx)/(now-networkTime));}
                networkTime=now;rx=stats.BytesReceived;tx=stats.BytesSent;}
        }catch{}
        var packet=json.Serialize(new {rows=rows,icons=freshIcons,volumes=full?volumes:null,memory=new[]{Math.Max(0,totalMemory-standby-mod-free)/GiB,mod/GiB,standby/GiB,free/GiB},
            sample=new double?[]{cpuSystem,gpuSystem,received,sent,read,write}});
        freshIcons.Clear();return packet;
    }
}
