$ErrorActionPreference = 'Stop'
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Text.RegularExpressions;

public sealed class GpuUsageSampler {
    private readonly PerformanceCounterCategory category = new PerformanceCounterCategory("GPU Engine");
    private readonly HashSet<string> excluded;
    private readonly Dictionary<string, string> engineOf = new Dictionary<string, string>(StringComparer.Ordinal);
    private readonly Regex pattern = new Regex(@"^pid_\d+_((luid_\w+?)_phys_\d+_eng_\d+)_", RegexOptions.Compiled | RegexOptions.IgnoreCase);
    private Dictionary<string, CounterSample> prev = new Dictionary<string, CounterSample>(StringComparer.Ordinal);
    private Dictionary<string, CounterSample> curr = new Dictionary<string, CounterSample>(StringComparer.Ordinal);

    public GpuUsageSampler(string[] ignoredLuids) {
        excluded = new HashSet<string>(ignoredLuids ?? new string[0], StringComparer.OrdinalIgnoreCase);
        var col = category.ReadCategory()["Utilization Percentage"];
        if (col != null) {
            foreach (InstanceData inst in col.Values) {
                string name = inst.InstanceName;
                if (ResolveEngine(name) != null) prev[name] = inst.Sample;
            }
        }
    }

    public bool HasCounters { get { return prev.Count > 0; } }

    private string ResolveEngine(string name) {
        string engine;
        if (!engineOf.TryGetValue(name, out engine)) {
            var m = pattern.Match(name);
            engine = (m.Success && !excluded.Contains(m.Groups[2].Value)) ? m.Groups[1].Value : null;
            engineOf[name] = engine;
        }
        return engine;
    }

    public int Sample() {
        var col = category.ReadCategory()["Utilization Percentage"];
        if (col == null) return -1;
        if (engineOf.Count > 8192) engineOf.Clear();
        curr.Clear();
        var engines = new Dictionary<string, double>(StringComparer.Ordinal);
        bool sawHardwareEngine = false;
        foreach (InstanceData inst in col.Values) {
            string name = inst.InstanceName;
            string engine = ResolveEngine(name);
            if (engine == null) continue;
            sawHardwareEngine = true;
            curr[name] = inst.Sample;
            CounterSample prevSample;
            if (!prev.TryGetValue(name, out prevSample)) continue;
            if (inst.Sample.TimeStamp100nSec <= prevSample.TimeStamp100nSec) continue;
            double usage = Math.Max(0, CounterSample.Calculate(prevSample, inst.Sample));
            double sum;
            engines.TryGetValue(engine, out sum);
            engines[engine] = sum + usage;
        }
        var tmp = prev;
        prev = curr;
        curr = tmp;
        curr.Clear();
        if (!sawHardwareEngine) return -1;
        if (engines.Count == 0) return 0;
        double busiest = 0;
        foreach (double v in engines.Values) {
            if (v > busiest) busiest = v;
        }
        return (int)Math.Min(100, Math.Round(busiest));
    }
}
'@

$excluded = @(Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\DirectX' -ErrorAction SilentlyContinue | Get-ItemProperty |
    Where-Object { $_.VendorId -eq 0x1414 -and $_.DeviceId -eq 0x8C } |
    ForEach-Object {
        'luid_0x{0:X8}_0x{1:X8}' -f ($_.AdapterLuid -shr 32), ($_.AdapterLuid -band 0xFFFFFFFFL)
    })

$sampler = [GpuUsageSampler]::new([string[]]$excluded)
$stdin = [Console]::OpenStandardInput()
$request = [byte[]]::new(1)

while ($sampler.HasCounters) {
    # A crashed widget can leave Zebar holding the write end of its stdin pipe.
    $read = $stdin.ReadAsync($request, 0, 1)
    if (!$read.Wait(10000) -or $read.Result -eq 0) { break }
    Start-Sleep -Seconds 1
    $busiest = $sampler.Sample()
    if ($busiest -lt 0) { break }
    [Console]::WriteLine($busiest)
}
