<#
  Quota Monitor for Windows
  Shows how much of your Claude Code and Antigravity quotas is left.
  Runs locally: a tray icon, a small local web server on 127.0.0.1 and an Edge app window.
  Usage:  QuotaMonitor.ps1            start (opens the window)
          QuotaMonitor.ps1 -Background start in the tray only (used by "Start with Windows")
          QuotaMonitor.ps1 -Install    copy to %LOCALAPPDATA%, add Start menu + Desktop shortcuts, start
          QuotaMonitor.ps1 -Uninstall  remove shortcuts and the installed copy
#>
param([switch]$Background, [switch]$Install, [switch]$Uninstall)

$ErrorActionPreference = 'Stop'
$AppName  = 'Quota Monitor'
$Port     = 47321
$Url      = "http://localhost:$Port/"
$Root     = Split-Path -Parent $MyInvocation.MyCommand.Path
$DataDir  = Join-Path $env:APPDATA 'QuotaMonitor'
$InstDir  = Join-Path $env:LOCALAPPDATA 'QuotaMonitor'
$StartMenuLnk = Join-Path ([Environment]::GetFolderPath('Programs')) "$AppName.lnk"
$DesktopLnk   = Join-Path ([Environment]::GetFolderPath('Desktop')) "$AppName.lnk"
$StartupLnk   = Join-Path ([Environment]::GetFolderPath('Startup')) "$AppName.lnk"
New-Item -ItemType Directory -Force -Path $DataDir | Out-Null

function New-AppShortcut([string]$Path, [string]$ScriptPath, [string]$ExtraArgs) {
  $sh = New-Object -ComObject WScript.Shell
  $l = $sh.CreateShortcut($Path)
  $l.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
  $l.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$ScriptPath`" $ExtraArgs".Trim()
  $l.WorkingDirectory = Split-Path -Parent $ScriptPath
  $l.IconLocation = (Join-Path (Split-Path -Parent $ScriptPath) 'QuotaMonitor.ico') + ',0'
  $l.WindowStyle = 7
  $l.Description = 'Claude Code and Antigravity quota monitor'
  $l.Save()
}

# ---------------- install / uninstall ----------------
if ($Install) {
  try { Invoke-RestMethod "$($Url)api/quit" -Method Post -Headers @{ 'X-QM' = '1' } -TimeoutSec 2 | Out-Null; Start-Sleep 2 } catch {}
  New-Item -ItemType Directory -Force -Path $InstDir | Out-Null
  foreach ($f in 'QuotaMonitor.ps1', 'index.html', 'QuotaMonitor.ico', 'README.txt') {
    $src = Join-Path $Root $f
    if (Test-Path $src) { Copy-Item $src (Join-Path $InstDir $f) -Force }
  }
  Get-ChildItem $InstDir -File | Unblock-File -ErrorAction SilentlyContinue
  $script = Join-Path $InstDir 'QuotaMonitor.ps1'
  New-AppShortcut $StartMenuLnk $script ''
  New-AppShortcut $DesktopLnk   $script ''
  if (Test-Path $StartupLnk) { New-AppShortcut $StartupLnk $script '-Background' }
  Start-Process (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`"" -WindowStyle Hidden
  exit
}
if ($Uninstall) {
  try { Invoke-RestMethod "$($Url)api/quit" -Method Post -Headers @{ 'X-QM' = '1' } -TimeoutSec 2 | Out-Null; Start-Sleep 2 } catch {}
  foreach ($l in $StartMenuLnk, $DesktopLnk, $StartupLnk) { Remove-Item $l -Force -ErrorAction SilentlyContinue }
  Remove-Item $InstDir -Recurse -Force -ErrorAction SilentlyContinue
  Add-Type -AssemblyName System.Windows.Forms
  [System.Windows.Forms.MessageBox]::Show("Quota Monitor was removed. Your settings remain in $DataDir; delete that folder too if you like.", $AppName) | Out-Null
  exit
}

# ---------------- window ----------------
function Open-AppWindow {
  $edge = @("${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe", "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe", "$env:LOCALAPPDATA\Microsoft\Edge\Application\msedge.exe") |
    Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
  if ($edge) {
    Start-Process $edge -ArgumentList "--app=$Url", '--window-size=1000,820', "--user-data-dir=`"$DataDir\window`"", '--no-first-run', '--no-default-browser-check'
  } else { Start-Process $Url }
}

# ---------------- single instance ----------------
$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add($Url)
try { $listener.Start() } catch {
  $running = $false
  try { Invoke-WebRequest "$($Url)api/state" -UseBasicParsing -TimeoutSec 3 | Out-Null; $running = $true } catch {}
  if ($running) { if (-not $Background) { Open-AppWindow } }
  else {
    Add-Type -AssemblyName System.Windows.Forms
    [System.Windows.Forms.MessageBox]::Show("Quota Monitor could not start its local service on port $Port.`n`n$($_.Exception.Message)", $AppName) | Out-Null
  }
  exit
}

# ---------------- settings & shared state ----------------
$settingsFile = Join-Path $DataDir 'settings.json'
$settings = [hashtable]::Synchronized(@{ interval = 3; ccAlert = 20; agAlert = 20; notify = $true; scan = $true })
if (Test-Path $settingsFile) {
  try { $s = Get-Content $settingsFile -Raw | ConvertFrom-Json; foreach ($p in $s.PSObject.Properties) { $settings[$p.Name] = $p.Value } } catch {}
}
$settings.autostart = Test-Path $StartupLnk

$hist = New-Object System.Collections.ArrayList
$histFile = Join-Path $DataDir 'history.json'
if (Test-Path $histFile) { try { $arr = Get-Content $histFile -Raw | ConvertFrom-Json; foreach ($h in $arr) { if ($h -and $h.t) { [void]$hist.Add($h) } } } catch {} }

$sync = [hashtable]::Synchronized(@{
  state = $null; version = 0; refreshNow = $true; quit = $false; busy = $false; agConn = $null
  settings = $settings; settingsChanged = $false; hist = $hist; histFile = $histFile; settingsFile = $settingsFile
  root = $Root; openWindow = $false
})

# ---------------- collector (background runspace) ----------------
$collector = {
  param($sync)
  $ErrorActionPreference = 'Stop'

  function Iso($v) { if ($null -eq $v) { return $null }; if ($v -is [datetime]) { return $v.ToUniversalTime().ToString('o') }; return [string]$v }

  function Invoke-Native([string]$Exe, [string]$Arguments, [string]$StdIn) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe; $psi.Arguments = $Arguments
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.RedirectStandardInput = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $p = [System.Diagnostics.Process]::Start($psi)
    if ($StdIn) { $p.StandardInput.Write($StdIn) }
    $p.StandardInput.Close()
    $errTask = $p.StandardError.ReadToEndAsync()
    $out = $p.StandardOutput.ReadToEnd()
    if (-not $p.WaitForExit(30000)) { try { $p.Kill() } catch {} }
    return @{ out = $out; err = $errTask.Result; code = $p.ExitCode }
  }

  # ---- Claude Code ----
  function Get-ClaudeUsage {
    $dir = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $env:USERPROFILE '.claude' }
    $f = Join-Path $dir '.credentials.json'
    if (-not (Test-Path $f)) { throw 'No Claude Code login found on this computer. Open a terminal, run "claude" and sign in with your Claude account (API-key logins have no plan limits to show).' }
    $o = (Get-Content $f -Raw | ConvertFrom-Json).claudeAiOauth
    if (-not $o -or -not $o.accessToken) { throw 'No Claude Code login found on this computer. Open a terminal, run "claude" and sign in with your Claude account.' }
    $cfg = "url = `"https://api.anthropic.com/api/oauth/usage`"`nheader = `"Authorization: Bearer $($o.accessToken)`"`nheader = `"anthropic-beta: oauth-2025-04-20`"`nheader = `"Content-Type: application/json`"`nsilent`nmax-time = 20`nwrite-out = `"\n%{http_code}`"`n"
    $r = Invoke-Native 'curl.exe' '-K -' $cfg
    $out = ([string]$r.out).TrimEnd()
    $i = $out.LastIndexOf("`n")
    $codeTxt = if ($i -ge 0) { $out.Substring($i + 1) } else { $out }
    $body = if ($i -ge 0) { $out.Substring(0, $i) } else { '' }
    $code = 0; [void][int]::TryParse($codeTxt.Trim(), [ref]$code)
    if ($code -eq 401 -or $code -eq 403) { throw 'Your Claude Code login has expired. Run any "claude" command once so it refreshes, then press Refresh.' }
    if ($code -eq 429) { throw 'Anthropic asked to slow down (429). Choose a longer refresh interval in Settings.' }
    if ($code -ne 200) { throw ("Usage request failed ({0}). {1}" -f $(if ($code) { $code } else { 'no connection' }), ([string]$r.err).Trim()) }
    $j = $body | ConvertFrom-Json
    $rows = New-Object System.Collections.ArrayList
    foreach ($pair in @(@('five_hour', '5-hour session'), @('seven_day', 'Weekly - all models'), @('seven_day_opus', 'Weekly - Opus'), @('seven_day_sonnet', 'Weekly - Sonnet'))) {
      $w = $j.($pair[0])
      if ($w -and $null -ne $w.utilization) { [void]$rows.Add(@{ key = $pair[0]; name = $pair[1]; left = [math]::Round(100 - [double]$w.utilization, 1); reset = (Iso $w.resets_at) }) }
    }
    $extra = $null
    if ($j.extra_usage -and $j.extra_usage.is_enabled) {
      $extra = @{ utilization = $j.extra_usage.utilization; used = $j.extra_usage.used_credits; limit = $j.extra_usage.monthly_limit }
    }
    return @{ plan = [string]$o.subscriptionType; rows = $rows; extra = $extra }
  }

  # ---- local Claude Code logs ----
  function Get-LocalTokens {
    $dir = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $env:USERPROFILE '.claude' }
    $proj = Join-Path $dir 'projects'
    if (-not (Test-Path $proj)) { return $null }
    $now = [DateTimeOffset]::UtcNow; $c5 = $now.AddHours(-5); $c24 = $now.AddHours(-24)
    $t5 = [long]0; $t24 = [long]0; $m5 = 0; $seen = @{}
    $files = Get-ChildItem $proj -Recurse -Filter *.jsonl -File -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTimeUtc -gt $c24.UtcDateTime }
    foreach ($file in $files) {
      try {
        $fs = New-Object System.IO.FileStream($file.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        $sr = New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8)
        while ($null -ne ($line = $sr.ReadLine())) {
          if ($line.IndexOf('"usage"') -lt 0) { continue }
          $mt = [regex]::Match($line, '"timestamp":"([^"]+)"'); if (-not $mt.Success) { continue }
          $ts = [DateTimeOffset]::MinValue
          if (-not [DateTimeOffset]::TryParse($mt.Groups[1].Value, [ref]$ts) -or $ts -lt $c24) { continue }
          $mi = [regex]::Match($line, '"id":"(msg_[^"]+)"')
          if ($mi.Success) { if ($seen.ContainsKey($mi.Groups[1].Value)) { continue }; $seen[$mi.Groups[1].Value] = 1 }
          $n = [long]0
          foreach ($k in 'input_tokens', 'output_tokens', 'cache_creation_input_tokens', 'cache_read_input_tokens') {
            $mk = [regex]::Match($line, '"' + $k + '":(\d+)'); if ($mk.Success) { $n += [long]$mk.Groups[1].Value }
          }
          $t24 += $n
          if ($ts -gt $c5) { $t5 += $n; $m5++ }
        }
        $sr.Close()
      } catch {}
    }
    return @{ t5 = $t5; t24 = $t24; msgs5 = $m5 }
  }

  # ---- Antigravity ----
  function Invoke-AG($conn, [string]$method) {
    $body = '{"metadata":{"ideName":"antigravity","extensionName":"antigravity","ideVersion":"unknown","locale":"en"}}'
    $a = '-sk -m 4 -X POST "{0}://127.0.0.1:{1}/exa.language_server_pb.LanguageServerService/{2}" -H "Content-Type: application/json" -H "Connect-Protocol-Version: 1" -H "x-codeium-csrf-token: {3}" --data-binary @-' -f $conn.scheme, $conn.port, $method, $conn.token
    $r = Invoke-Native 'curl.exe' $a $body
    if (-not $r.out) { throw 'no answer' }
    return ($r.out | ConvertFrom-Json)
  }
  function Get-ListenPorts([int]$procId) {
    $ports = @()
    try { $ports = @(Get-NetTCPConnection -OwningProcess $procId -State Listen -ErrorAction Stop | Select-Object -ExpandProperty LocalPort) } catch {}
    if (-not $ports.Count) {
      foreach ($l in (netstat -ano -p tcp)) { if ($l -match '^\s*TCP\s+\S+:(\d+)\s+\S+\s+LISTENING\s+(\d+)\s*$' -and [int]$Matches[2] -eq $procId) { $ports += [int]$Matches[1] } }
    }
    return $ports
  }
  function Find-AG {
    $procs = @(Get-CimInstance Win32_Process -Filter "Name LIKE 'language_server%'" | Where-Object { $_.CommandLine -match 'antigravity' })
    if (-not $procs.Count) { throw 'Antigravity is not running. Open Antigravity and its quotas will appear here.' }
    foreach ($p in $procs) {
      $token = ''; if ($p.CommandLine -match '--csrf_token[= ]([A-Za-z0-9_-]+)') { $token = $Matches[1] }
      if (-not $token) { continue }
      $ext = 0;    if ($p.CommandLine -match '--extension_server_port[= ](\d+)') { $ext = [int]$Matches[1] }
      $ports = @(Get-ListenPorts ([int]$p.ProcessId))
      if ($ext) { $ports += ($ext + 1); $ports += $ext }
      foreach ($port in ($ports | Select-Object -Unique)) {
        foreach ($scheme in 'https', 'http') {
          $conn = @{ scheme = $scheme; port = $port; token = $token }
          try { $j = Invoke-AG $conn 'GetUserStatus'; if ($j.userStatus) { return $conn } } catch {}
        }
      }
    }
    throw 'Found Antigravity but could not reach its local quota service (no CSRF token). Make sure you are signed in to Antigravity, then press Refresh.'
  }

  function Get-Sha256Hex([string]$text) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
      $bytes = [System.Text.Encoding]::UTF8.GetBytes($text)
      return ([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant()
    } finally { $sha.Dispose() }
  }

  function Get-CockpitDir {
    foreach ($name in '.antigravity_cockpit', '.cockpit_tools') {
      $dir = Join-Path $env:USERPROFILE $name
      if ((Test-Path (Join-Path $dir 'cache\quota_history')) -or (Test-Path (Join-Path $dir 'accounts.json'))) { return $dir }
    }
    return $null
  }

  function Get-CockpitQuota {
    $dir = Get-CockpitDir
    if (-not $dir) { return @{ missing = $true } }
    $activeEmail = ''
    $curFile = Join-Path $dir 'current_account.json'
    if (Test-Path $curFile) {
      try { $c = Get-Content $curFile -Raw | ConvertFrom-Json; if ($c.email) { $activeEmail = [string]$c.email } } catch {}
    }
    $activeNorm = $activeEmail.Trim().ToLowerInvariant()
    $accList = New-Object System.Collections.ArrayList
    $seenEmails = @{}
    $accFile = Join-Path $dir 'accounts.json'
    if (Test-Path $accFile) {
      try {
        $aj = Get-Content $accFile -Raw | ConvertFrom-Json
        foreach ($a in @($aj.accounts)) {
          if ($a -and $a.email) {
            $norm = ([string]$a.email).Trim().ToLowerInvariant()
            if (-not $seenEmails.ContainsKey($norm)) {
              $seenEmails[$norm] = $true
              [void]$accList.Add(@{ email = [string]$a.email; name = if ($a.name) { [string]$a.name } else { '' } })
            }
          }
        }
      } catch {}
    }
    $histDir = Join-Path $dir 'cache\quota_history'
    if (-not $accList.Count -and (Test-Path $histDir)) {
      foreach ($f in (Get-ChildItem $histDir -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
        try {
          $q = Get-Content $f.FullName -Raw | ConvertFrom-Json
          if ($q.email) {
            $norm = ([string]$q.email).Trim().ToLowerInvariant()
            if (-not $seenEmails.ContainsKey($norm)) {
              $seenEmails[$norm] = $true
              [void]$accList.Add(@{ email = [string]$q.email; name = '' })
            }
          }
        } catch {}
      }
    }
    if (-not $accList.Count) { throw 'No Antigravity Cockpit accounts found.' }

    $outAccounts = New-Object System.Collections.ArrayList
    $latestUpd = [long]0
    foreach ($acc in $accList) {
      $norm = $acc.email.Trim().ToLowerInvariant()
      $qf = Join-Path $histDir ((Get-Sha256Hex $norm) + '.json')
      if (-not (Test-Path $qf)) { continue }
      try {
        $q = Get-Content $qf -Raw | ConvertFrom-Json
        $upd = if ($q.updatedAt) { [long]$q.updatedAt } else { [long]0 }
        if ($upd -gt $latestUpd) { $latestUpd = $upd }
        $rawModels = New-Object System.Collections.ArrayList
        if ($q.models) {
          foreach ($mp in $q.models.PSObject.Properties) {
            $pts = @($mp.Value.points)
            if (-not $pts.Count) { continue }
            $last = $pts[-1]
            if ($null -eq $last.remainingPercentage) { continue }
            $ts = if ($last.timestamp) { [long]$last.timestamp } else { [long]0 }
            $rst = if ($last.resetTime -and [long]$last.resetTime -gt 0) { [DateTimeOffset]::FromUnixTimeMilliseconds([long]$last.resetTime).UtcDateTime.ToString('o') } else { $null }
            $lbl = if ($mp.Value.label) { [string]$mp.Value.label } else { [string]$mp.Name }
            [void]$rawModels.Add(@{ key = [string]$mp.Name; name = $lbl; left = [math]::Round([double]$last.remainingPercentage, 1); reset = $rst; ts = $ts })
          }
        }
        $fresh = if ($upd -gt 0) { @($rawModels | Where-Object { ($upd - $_.ts) -le 86400000 }) } else { @($rawModels) }
        if (-not $fresh.Count) { $fresh = @($rawModels) }
        $models = New-Object System.Collections.ArrayList
        $minLeft = $null
        foreach ($m in ($fresh | Sort-Object { $_.name })) {
          if ($null -eq $minLeft -or $m.left -lt $minLeft) { $minLeft = $m.left }
          [void]$models.Add(@{ key = $m.key; name = $m.name; left = $m.left; reset = $m.reset })
        }
        if (-not $models.Count) { continue }
        $updIso = if ($upd -gt 0) { [DateTimeOffset]::FromUnixTimeMilliseconds($upd).UtcDateTime.ToString('o') } else { $null }
        [void]$outAccounts.Add(@{
          email = $acc.email; name = $acc.name; isCurrent = ($activeNorm -and $norm -eq $activeNorm)
          updatedAt = $updIso; minLeft = $minLeft; models = $models
        })
      } catch {}
    }
    if (-not $outAccounts.Count) { throw 'Antigravity Cockpit has no cached quota snapshots yet.' }
    $sortedAccs = New-Object System.Collections.ArrayList
    foreach ($a in ($outAccounts | Sort-Object @{ Expression = { if ($_.isCurrent) { 0 } else { 1 } } }, @{ Expression = { $_.email } })) {
      [void]$sortedAccs.Add($a)
    }
    $latestIso = if ($latestUpd -gt 0) { [DateTimeOffset]::FromUnixTimeMilliseconds($latestUpd).UtcDateTime.ToString('o') } else { $null }
    return @{ activeEmail = $activeEmail; updatedAt = $latestIso; accounts = $sortedAccs }
  }

  if (-not ('AGStateDb' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public sealed class AGModelRow {
    public string Name;
    public double Left;
    public string Reset;
}

public sealed class AGUserStatusResult {
    public string Email;
    public string Plan;
    public List<AGModelRow> Models = new List<AGModelRow>();
}

public static class AGStateDb {
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_open_v2(byte[] filename, out IntPtr db, int flags, IntPtr zVfs);
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_close(IntPtr db);
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_prepare_v2(IntPtr db, byte[] zSql, int nByte, out IntPtr stmt, IntPtr pzTail);
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_step(IntPtr stmt);
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_finalize(IntPtr stmt);
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_bind_text(IntPtr stmt, int idx, byte[] val, int nBytes, IntPtr freeFn);
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr sqlite3_column_text(IntPtr stmt, int col);

    private static string ReadItem(string dbPath, string key) {
        IntPtr db = IntPtr.Zero, stmt = IntPtr.Zero;
        try {
            if (sqlite3_open_v2(Encoding.UTF8.GetBytes(dbPath + "\0"), out db, 1, IntPtr.Zero) != 0) return null;
            if (sqlite3_prepare_v2(db, Encoding.UTF8.GetBytes("SELECT value FROM ItemTable WHERE key = ?1\0"), -1, out stmt, IntPtr.Zero) != 0) return null;
            byte[] kb = Encoding.UTF8.GetBytes(key);
            sqlite3_bind_text(stmt, 1, kb, kb.Length, new IntPtr(-1));
            if (sqlite3_step(stmt) == 100) {
                IntPtr ptr = sqlite3_column_text(stmt, 0);
                if (ptr != IntPtr.Zero) {
                    int len = 0; while (Marshal.ReadByte(ptr, len) != 0) len++;
                    byte[] buf = new byte[len];
                    Marshal.Copy(ptr, buf, 0, len);
                    return Encoding.UTF8.GetString(buf);
                }
            }
            return null;
        } finally {
            if (stmt != IntPtr.Zero) sqlite3_finalize(stmt);
            if (db != IntPtr.Zero) sqlite3_close(db);
        }
    }

    private struct PbField {
        public int Num;
        public int Wire;
        public long Varint;
        public byte[] Bytes;
    }

    private static long ReadVarint(byte[] buf, ref int i) {
        long v = 0; int shift = 0;
        while (i < buf.Length) {
            byte b = buf[i++];
            v |= (long)(b & 0x7f) << shift;
            if ((b & 0x80) == 0) break;
            shift += 7;
        }
        return v;
    }

    private static List<PbField> ParsePb(byte[] buf) {
        var list = new List<PbField>();
        if (buf == null) return list;
        int i = 0;
        while (i < buf.Length) {
            long tag = ReadVarint(buf, ref i);
            int fn = (int)(tag >> 3);
            int wt = (int)(tag & 7);
            var f = new PbField { Num = fn, Wire = wt };
            if (wt == 0) {
                f.Varint = ReadVarint(buf, ref i);
            } else if (wt == 1) {
                if (i + 8 > buf.Length) break;
                f.Bytes = new byte[8];
                Buffer.BlockCopy(buf, i, f.Bytes, 0, 8);
                i += 8;
            } else if (wt == 2) {
                int l = (int)ReadVarint(buf, ref i);
                if (l < 0 || i + l > buf.Length) break;
                f.Bytes = new byte[l];
                Buffer.BlockCopy(buf, i, f.Bytes, 0, l);
                i += l;
            } else if (wt == 5) {
                if (i + 4 > buf.Length) break;
                f.Bytes = new byte[4];
                Buffer.BlockCopy(buf, i, f.Bytes, 0, 4);
                i += 4;
            } else {
                break;
            }
            list.Add(f);
        }
        return list;
    }

    public static AGUserStatusResult ReadUserStatus(string dbPath) {
        string val = ReadItem(dbPath, "antigravityUnifiedStateSync.userStatus");
        if (string.IsNullOrEmpty(val)) return null;
        byte[] raw = Convert.FromBase64String(val);
        byte[] inner = null;
        foreach (var f in ParsePb(raw)) {
            if (f.Wire != 2) continue;
            string k = null; byte[] wrap = null;
            foreach (var sf in ParsePb(f.Bytes)) {
                if (sf.Num == 1 && sf.Wire == 2) k = Encoding.UTF8.GetString(sf.Bytes);
                else if (sf.Num == 2 && sf.Wire == 2) wrap = sf.Bytes;
            }
            if (k == "userStatusSentinelKey" && wrap != null) {
                foreach (var wf in ParsePb(wrap)) {
                    if (wf.Num == 1 && wf.Wire == 2) {
                        inner = Convert.FromBase64String(Encoding.ASCII.GetString(wf.Bytes));
                        break;
                    }
                }
                break;
            }
        }
        if (inner == null) return null;

        var res = new AGUserStatusResult();
        foreach (var tf in ParsePb(inner)) {
            if (tf.Num == 7 && tf.Wire == 2) {
                res.Email = Encoding.UTF8.GetString(tf.Bytes);
            } else if (tf.Num == 36 && tf.Wire == 2 && string.IsNullOrEmpty(res.Plan)) {
                foreach (var pf in ParsePb(tf.Bytes)) {
                    if (pf.Num == 2 && pf.Wire == 2) {
                        res.Plan = Encoding.UTF8.GetString(pf.Bytes);
                        break;
                    }
                }
            } else if (tf.Num == 33 && tf.Wire == 2) {
                foreach (var mf in ParsePb(tf.Bytes)) {
                    if (mf.Num != 1 || mf.Wire != 2) continue;
                    string name = null;
                    byte[] qiBytes = null;
                    foreach (var f in ParsePb(mf.Bytes)) {
                        if (f.Num == 1 && f.Wire == 2) name = Encoding.UTF8.GetString(f.Bytes);
                        else if (f.Num == 15 && f.Wire == 2) qiBytes = f.Bytes;
                    }
                    if (string.IsNullOrEmpty(name) || qiBytes == null) continue;
                    double frac = 0;
                    string resetIso = null;
                    foreach (var qf in ParsePb(qiBytes)) {
                        if (qf.Num == 1 && qf.Wire == 5 && qf.Bytes != null && qf.Bytes.Length == 4) {
                            frac = BitConverter.ToSingle(qf.Bytes, 0);
                        } else if (qf.Num == 2 && qf.Wire == 2) {
                            foreach (var rf in ParsePb(qf.Bytes)) {
                                if (rf.Num == 1 && rf.Wire == 0 && rf.Varint > 0) {
                                    resetIso = DateTimeOffset.FromUnixTimeSeconds(rf.Varint).UtcDateTime.ToString("o");
                                    break;
                                }
                            }
                        }
                    }
                    res.Models.Add(new AGModelRow {
                        Name = name,
                        Left = Math.Round(frac * 100.0, 1),
                        Reset = resetIso
                    });
                }
            }
        }
        return res;
    }
}
'@
  }

  function Get-AGFromStateDb {
    $candidates = @(
      (Join-Path $env:APPDATA 'Antigravity IDE\User\globalStorage\state.vscdb'),
      (Join-Path $env:APPDATA 'Antigravity\User\globalStorage\state.vscdb')
    ) | Where-Object { Test-Path $_ } | ForEach-Object { Get-Item $_ } | Sort-Object LastWriteTimeUtc -Descending
    foreach ($db in $candidates) {
      try {
        $us = [AGStateDb]::ReadUserStatus($db.FullName)
        if ($us -and $us.Models -and $us.Models.Count -gt 0) {
          $models = New-Object System.Collections.ArrayList
          foreach ($m in ($us.Models | Sort-Object Name)) {
            [void]$models.Add(@{ name = $m.Name; left = $m.Left; reset = $m.Reset })
          }
          $plan = @()
          if ($us.Plan) { $plan += $us.Plan }
          if ($us.Email) { $plan += $us.Email }
          return @{ plan = ($plan -join ' - '); source = 'statedb'; updatedAt = $db.LastWriteTimeUtc.ToString('o'); models = $models }
        }
      } catch {}
    }
    return $null
  }

  function Get-AGQuota($cockpit) {
    $directErr = $null
    try {
      $j = $null
      if ($sync.agConn) { try { $j = Invoke-AG $sync.agConn 'GetUserStatus'; if (-not $j.userStatus) { $j = $null } } catch { $j = $null } }
      if (-not $j) { $sync.agConn = Find-AG; $j = Invoke-AG $sync.agConn 'GetUserStatus' }
      $us = $j.userStatus
      $cfgs = @()
      if ($us.cascadeModelConfigData -and $us.cascadeModelConfigData.clientModelConfigs) { $cfgs = @($us.cascadeModelConfigData.clientModelConfigs) }
      if (-not $cfgs.Count) { try { $cfgs = @((Invoke-AG $sync.agConn 'GetCommandModelConfigs').clientModelConfigs) } catch {} }
      $models = New-Object System.Collections.ArrayList
      foreach ($m in ($cfgs | Where-Object { $_ -and $_.quotaInfo })) {
        $name = if ($m.label) { [string]$m.label } elseif ($m.modelOrAlias -and $m.modelOrAlias.model) { [string]$m.modelOrAlias.model } else { 'Model' }
        $frac = if ($null -ne $m.quotaInfo.remainingFraction) { [double]$m.quotaInfo.remainingFraction } else { 0 }
        [void]$models.Add(@{ name = $name; left = [math]::Round($frac * 100, 1); reset = (Iso $m.quotaInfo.resetTime) })
      }
      if (-not $models.Count) { throw 'Antigravity answered but reported no model quotas. Sign in to Antigravity and try again.' }
      $sorted = New-Object System.Collections.ArrayList
      foreach ($m in ($models | Sort-Object { $_.name })) { [void]$sorted.Add($m) }
      $plan = @()
      if ($us.planStatus -and $us.planStatus.planInfo) {
        $pi = $us.planStatus.planInfo
        if ($pi.planName) { $plan += [string]$pi.planName } elseif ($pi.teamsTier) { $plan += [string]$pi.teamsTier }
      }
      if ($us.email) { $plan += [string]$us.email }
      return @{ plan = ($plan -join ' - '); source = 'local'; models = $sorted }
    } catch { $directErr = $_.Exception.Message; $sync.agConn = $null }

    $fromDb = Get-AGFromStateDb
    if ($fromDb) { return $fromDb }

    if ($cockpit -and $cockpit.accounts -and $cockpit.accounts.Count) {
      $cur = $cockpit.accounts | Where-Object { $_.isCurrent } | Select-Object -First 1
      if (-not $cur) { $cur = $cockpit.accounts[0] }
      return @{ plan = ("Cockpit - {0}" -f $cur.email); source = 'cockpit'; updatedAt = $cur.updatedAt; models = $cur.models }
    }
    throw $directErr
  }

  # ---- loop ----
  $next = [datetime]::MinValue
  while (-not $sync.quit) {
    if ($sync.refreshNow -or (Get-Date) -ge $next) {
      $sync.refreshNow = $false; $sync.busy = $true
      $st = @{ at = (Get-Date).ToUniversalTime().ToString('o') }
      try { $st.cc = Get-ClaudeUsage } catch { $st.ccErr = $_.Exception.Message }
      try {
        $ck = Get-CockpitQuota
        if ($ck -and $ck.missing) { $st.cockpitMissing = $true } else { $st.cockpit = $ck }
      } catch { $st.cockpitErr = $_.Exception.Message }
      try { $st.ag = Get-AGQuota $st.cockpit } catch { $st.agErr = $_.Exception.Message; $sync.agConn = $null }
      if ($sync.settings.scan) { try { $st.local = Get-LocalTokens } catch {} }
      if (-not $st.cc -and $sync.state -and $sync.state.cc) { $st.cc = $sync.state.cc; $st.ccStale = $true }

      $c5 = $null; $cw = $null; $agMin = $null
      if ($st.cc) { foreach ($r in $st.cc.rows) { if ($r.key -eq 'five_hour') { $c5 = $r.left }; if ($r.key -eq 'seven_day') { $cw = $r.left } } }
      if ($st.ag) { foreach ($m in $st.ag.models) { if ($null -eq $agMin -or $m.left -lt $agMin) { $agMin = $m.left } } }
      $nowMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
      [void]$sync.hist.Add(@{ t = $nowMs; c5 = $c5; cw = $cw; ag = $agMin })
      $cut = $nowMs - 7 * 86400000
      while ($sync.hist.Count -gt 0 -and ($sync.hist[0].t -lt $cut -or $sync.hist.Count -gt 4000)) { $sync.hist.RemoveAt(0) }
      try { ConvertTo-Json -InputObject @($sync.hist.ToArray()) -Depth 3 -Compress | Set-Content -Path $sync.histFile -Encoding UTF8 } catch {}

      $sync.state = $st; $sync.version++; $sync.busy = $false
      $mins = 3; try { $mins = [math]::Max(1, [int]$sync.settings.interval) } catch {}
      $next = (Get-Date).AddMinutes($mins)
    }
    Start-Sleep -Milliseconds 400
  }
}

# ---------------- web server (background runspace) ----------------
$server = {
  param($sync, $listener, $port)
  function Send($res, [int]$code, [string]$type, [string]$text) {
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($text)
    $res.StatusCode = $code; $res.ContentType = $type
    $res.Headers.Add('Cache-Control', 'no-store')
    $res.ContentLength64 = $bytes.Length
    $res.OutputStream.Write($bytes, 0, $bytes.Length)
  }
  while ($listener.IsListening -and -not $sync.quit) {
    try { $ctx = $listener.GetContext() } catch { break }
    $req = $ctx.Request; $res = $ctx.Response
    try {
      $okHost = ($req.Headers['Host'] -eq "localhost:$port")
      $path = $req.Url.AbsolutePath
      $isPost = $req.HttpMethod -eq 'POST'
      if (-not $okHost) { Send $res 403 'text/plain' 'Forbidden' }
      elseif ($isPost -and $req.Headers['X-QM'] -ne '1') { Send $res 403 'text/plain' 'Forbidden' }
      elseif ($path -eq '/' -and -not $isPost) {
        Send $res 200 'text/html; charset=utf-8' ([System.IO.File]::ReadAllText((Join-Path $sync.root 'index.html'), [System.Text.Encoding]::UTF8))
      }
      elseif ($path -eq '/api/state') {
        $payload = @{ state = $sync.state; settings = $sync.settings; hist = @($sync.hist.ToArray()); busy = $sync.busy; version = $sync.version }
        Send $res 200 'application/json' (ConvertTo-Json -InputObject $payload -Depth 8 -Compress)
      }
      elseif ($path -eq '/api/refresh' -and $isPost) { $sync.refreshNow = $true; Send $res 200 'application/json' '{"ok":true}' }
      elseif ($path -eq '/api/settings' -and $isPost) {
        $sr = New-Object System.IO.StreamReader($req.InputStream, [System.Text.Encoding]::UTF8)
        $in = $sr.ReadToEnd() | ConvertFrom-Json
        foreach ($k in 'interval', 'ccAlert', 'agAlert') { if ($null -ne $in.$k) { $v = [int]$in.$k; if ($v -ge 1 -and $v -le 99) { $sync.settings[$k] = $v } } }
        foreach ($k in 'notify', 'scan', 'autostart') { if ($null -ne $in.$k) { $sync.settings[$k] = [bool]$in.$k } }
        $save = @{}; foreach ($k in 'interval', 'ccAlert', 'agAlert', 'notify', 'scan') { $save[$k] = $sync.settings[$k] }
        ConvertTo-Json $save | Set-Content -Path $sync.settingsFile -Encoding UTF8
        $sync.settingsChanged = $true
        Send $res 200 'application/json' '{"ok":true}'
      }
      elseif ($path -eq '/api/quit' -and $isPost) { $sync.quit = $true; Send $res 200 'application/json' '{"ok":true}' }
      else { Send $res 404 'text/plain' 'Not found' }
    } catch { try { Send $res 500 'text/plain' $_.Exception.Message } catch {} }
    try { $res.Close() } catch {}
  }
}

function Start-Background($block, [object[]]$arguments) {
  $ps = [PowerShell]::Create()
  [void]$ps.AddScript($block)
  foreach ($a in $arguments) { [void]$ps.AddArgument($a) }
  [void]$ps.BeginInvoke()
  return $ps
}
$psCollector = Start-Background $collector @($sync)
$psServer    = Start-Background $server @($sync, $listener, $Port)

# ---------------- tray (main thread) ----------------
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
$icoPath = Join-Path $Root 'QuotaMonitor.ico'
$tray = New-Object System.Windows.Forms.NotifyIcon
$tray.Icon = if (Test-Path $icoPath) { New-Object System.Drawing.Icon($icoPath, 16, 16) } else { [System.Drawing.SystemIcons]::Information }
$tray.Text = $AppName
$tray.Visible = $true

$firedFile = Join-Path $DataDir 'alerts.json'
$fired = @{}
if (Test-Path $firedFile) { try { $o = Get-Content $firedFile -Raw | ConvertFrom-Json; foreach ($p in $o.PSObject.Properties) { $fired[$p.Name] = [long]$p.Value } } catch {} }

function Format-Left($ms) {
  if ($ms -le 0) { return 'now' }
  $m = [math]::Round($ms / 60000); $d = [math]::Floor($m / 1440); $h = [math]::Floor(($m % 1440) / 60); $mm = $m % 60
  if ($d -gt 0) { return "{0}d {1}h" -f $d, $h }; if ($h -gt 0) { return "{0}h {1}m" -f $h, $mm }; return "{0}m" -f $mm
}
function Until([string]$iso) { if (-not $iso) { return '' }; try { return Format-Left (([DateTimeOffset]::Parse($iso) - [DateTimeOffset]::UtcNow).TotalMilliseconds) } catch { return '' } }

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$miStatus = $menu.Items.Add('Loading...'); $miStatus.Enabled = $false
[void]$menu.Items.Add('-')
$miOpen = $menu.Items.Add('Open Quota Monitor'); $miOpen.Font = New-Object System.Drawing.Font($miOpen.Font, [System.Drawing.FontStyle]::Bold)
$miOpen.add_Click({ Open-AppWindow })
$miRefresh = $menu.Items.Add('Refresh now'); $miRefresh.add_Click({ $sync.refreshNow = $true })
$miAuto = New-Object System.Windows.Forms.ToolStripMenuItem('Start with Windows')
$miAuto.Checked = [bool]$settings.autostart
$miAuto.add_Click({ $sync.settings.autostart = -not $miAuto.Checked; $sync.settingsChanged = $true })
[void]$menu.Items.Add($miAuto)
[void]$menu.Items.Add('-')
$miQuit = $menu.Items.Add('Quit'); $miQuit.add_Click({ $sync.quit = $true })
$tray.ContextMenuStrip = $menu
$tray.add_MouseClick({ param($s, $e) if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) { Open-AppWindow } })

$script:lastVersion = -1
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 1000
$timer.add_Tick({
  if ($sync.quit) {
    $timer.Stop(); $tray.Visible = $false
    try { $listener.Stop() } catch {}
    [System.Windows.Forms.Application]::Exit(); return
  }
  if ($sync.settingsChanged) {
    $sync.settingsChanged = $false
    try {
      if ($sync.settings.autostart) { New-AppShortcut $StartupLnk (Join-Path $Root 'QuotaMonitor.ps1') '-Background' }
      else { Remove-Item $StartupLnk -Force -ErrorAction SilentlyContinue }
    } catch {}
    $sync.settings.autostart = Test-Path $StartupLnk
    $miAuto.Checked = [bool]$sync.settings.autostart
  }
  if ($sync.version -eq $script:lastVersion) { return }
  $script:lastVersion = $sync.version
  $st = $sync.state; if (-not $st) { return }

  $parts = @(); $lines = @(); $alerts = @()
  if ($st.cc) {
    foreach ($r in $st.cc.rows) {
      if ($r.key -eq 'five_hour') { $parts += ('CC {0}%' -f [math]::Round($r.left)) }
      $lines += ('Claude {0}: {1}% left, resets in {2}' -f $r.name, [math]::Round($r.left), (Until $r.reset))
      if (($r.key -eq 'five_hour' -or $r.key -eq 'seven_day') -and $r.left -lt [int]$sync.settings.ccAlert) {
        $k = 'cc|' + $r.key + '|' + $r.reset
        if (-not $fired.ContainsKey($k)) { $fired[$k] = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds(); $alerts += ('Claude Code {0}: {1}% left (resets in {2})' -f $r.name, [math]::Round($r.left), (Until $r.reset)) }
      }
    }
  }
  if ($st.ag) {
    $min = $null
    foreach ($m in $st.ag.models) {
      if ($null -eq $min -or $m.left -lt $min.left) { $min = $m }
      $lines += ('{0}: {1}%' -f $m.name, [math]::Round($m.left))
      if ($m.left -lt [int]$sync.settings.agAlert) {
        $k = 'ag|' + $m.name + '|' + $m.reset
        if (-not $fired.ContainsKey($k)) { $fired[$k] = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds(); $alerts += ('Antigravity {0}: {1}% left (resets in {2})' -f $m.name, [math]::Round($m.left), (Until $m.reset)) }
      }
    }
    if ($min) { $parts += ('AG {0}%' -f [math]::Round($min.left)) }
  }
  $txt = if ($parts.Count) { 'Quota: ' + ($parts -join ' | ') } else { $AppName }
  if ($txt.Length -gt 63) { $txt = $txt.Substring(0, 63) }
  $tray.Text = $txt
  $miStatus.Text = if ($lines.Count) { $lines[0] } else { 'No data yet - open for details' }

  if ($alerts.Count) {
    $cut = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() - 8 * 86400000
    foreach ($k in @($fired.Keys)) { if ($fired[$k] -lt $cut) { $fired.Remove($k) } }
    try { ConvertTo-Json $fired | Set-Content -Path $firedFile -Encoding UTF8 } catch {}
    if ($sync.settings.notify) {
      $body = $alerts -join "`n"; if ($body.Length -gt 250) { $body = $body.Substring(0, 250) }
      $tray.ShowBalloonTip(10000, 'Quota running low', $body, [System.Windows.Forms.ToolTipIcon]::Warning)
    }
  }
})
$tray.add_BalloonTipClicked({ Open-AppWindow })
$timer.Start()

if (-not $Background) { Open-AppWindow }
[System.Windows.Forms.Application]::Run()

# ---------------- shutdown ----------------
$sync.quit = $true
try { $listener.Stop(); $listener.Close() } catch {}
$tray.Dispose()
try { $psCollector.Stop(); $psServer.Stop() } catch {}
