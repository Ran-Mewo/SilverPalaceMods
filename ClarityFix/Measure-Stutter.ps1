# Shows what the PC was doing during the game's stutters. Needs a ClarityFix build with LOGGING on.
# Start it, play, then press Ctrl+C or wait: it records for -Minutes, then lists the stutters.
#   powershell -ExecutionPolicy Bypass -File Measure-Stutter.ps1 [-Minutes 10]
param([double]$Minutes = 10)
$ErrorActionPreference = 'Stop'
$log = "$env:TEMP\ClarityFix_Stutter.txt"
$name = 'SilverPalaceClient-Win64-Shipping'
$game = Get-Process $name -ErrorAction SilentlyContinue
if (-not $game) { throw 'Start the game first.' }
# Switching windows freezes the game too: those stutters are marked and left out of the averages.
Add-Type -Namespace Win -Name Focus -MemberDefinition @'
[DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
public static int Owner() { uint p; GetWindowThreadProcessId(GetForegroundWindow(), out p); return (int)p; }
'@

$counters = [ordered]@{}
function Add-Counter($key, $category, $counter, $instance) {
    $counters[$key] = New-Object Diagnostics.PerformanceCounter $category, $counter, $instance, $true
}
$disk = New-Object Diagnostics.PerformanceCounterCategory 'PhysicalDisk'
foreach ($i in $disk.GetInstanceNames() | Where-Object { $_ -ne '_Total' }) {
    Add-Counter "$i MB/s" 'PhysicalDisk' 'Disk Read Bytes/sec' $i
    Add-Counter "$i ms/read" 'PhysicalDisk' 'Avg. Disk sec/Read' $i
}
Add-Counter 'CPU %' 'Processor' '% Processor Time' '_Total'
# (Windows cuts instance names to 63 characters at most; the game's fits.)
Add-Counter 'game CPU %' 'Process' '% Processor Time' $name
# (Around 100 during a stutter: the game's main thread was working; low: it waited for something.)
Add-Counter 'main thread %' 'Thread' '% Processor Time' "$name/0"
Add-Counter 'pages read/s' 'Memory' 'Page Reads/sec' ''
Add-Counter 'free RAM MB' 'Memory' 'Available MBytes' ''
$scale = @{ 'MB/s' = 1MB; 'ms/read' = 0.001 }

$samples = @{}
$switches = @()
$focused = [Win.Focus]::Owner() -eq $game.Id
$from = Get-Date
$smi = Get-Command nvidia-smi -ErrorAction SilentlyContinue
Write-Host "Recording for $Minutes minutes, go and play (Ctrl+C stops early)..."
try {
    while (((Get-Date) - $from).TotalMinutes -lt $Minutes -and (Get-Process $name -ErrorAction SilentlyContinue)) {
        $s = [ordered]@{}
        foreach ($k in $counters.Keys) {
            try { $v = $counters[$k].NextValue() } catch { $v = 0 }
            $unit = $k.Split(' ')[-1]
            if ($scale.ContainsKey($unit)) { $v /= $scale[$unit] }
            $s[$k] = [math]::Round($v, 1)
        }
        if ($smi) {
            $g = (& $smi '--query-gpu=memory.used,utilization.gpu' '--format=csv,noheader,nounits' | Select-Object -First 1) -split ', *'
            $s['VRAM MB'] = [double]$g[0]; $s['GPU %'] = [double]$g[1]
        }
        $samples[(Get-Date).ToString('HH:mm:ss')] = $s
        foreach ($i in 1..8) {
            Start-Sleep -Milliseconds 100
            $now = [Win.Focus]::Owner() -eq $game.Id
            if ($now -ne $focused) { $switches += Get-Date; $focused = $now }
        }
    }
} finally {
    $lines = @(Get-Content $log -ErrorAction SilentlyContinue | Where-Object {
        $_ -match '^(\d\d:\d\d:\d\d) ' -and [datetime]$Matches[1] -ge $from.AddSeconds(-1) })
    $during = @{}
    foreach ($l in $lines) {
        if ($l -notmatch '^(\d\d:\d\d:\d\d) STUTTER') { Write-Host $l; continue }
        # The sample of that second or the next one: it covers the time since the one before.
        $s = 0..2 | ForEach-Object { $samples[([datetime]$l.Substring(0, 8)).AddSeconds($_).ToString('HH:mm:ss')] } | Where-Object { $_ } | Select-Object -First 1
        $at = [datetime]$l.Substring(0, 8)
        if ($switches | Where-Object { [math]::Abs(($_ - $at).TotalSeconds) -lt 2.5 }) { Write-Host "$l [window switched]"; continue }
        Write-Host $l
        if ($s) {
            Write-Host ('         ' + (($s.Keys | ForEach-Object { "$_ $($s[$_])" }) -join ', '))
            foreach ($k in $s.Keys) { $during[$k] += @($s[$k]) }
        }
    }
    Write-Host "`nAverage during stutters / the whole time:"
    foreach ($k in @($during.Keys | Sort-Object)) {
        $all = ($samples.Values | ForEach-Object { $_[$k] } | Measure-Object -Average).Average
        Write-Host ('  {0,-16} {1,10:N1} / {2,10:N1}' -f $k, ($during[$k] | Measure-Object -Average).Average, $all)
    }
}
