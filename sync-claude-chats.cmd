<# : ---- batch part: starts PowerShell on the rest of this file ----
@echo off
set "CHATSYNC_SELF=%~f0"
powershell -NoProfile -ExecutionPolicy Bypass -Command "& ([scriptblock]::Create((Get-Content -LiteralPath $env:CHATSYNC_SELF -Raw))) %*"
set "CHATSYNC_RC=%ERRORLEVEL%"
echo.
pause
exit /b %CHATSYNC_RC%
---- PowerShell part ---- #>

# chat-sync-for-claude-desktop
# Keeps Claude Code chats and their sidebar groups the same across every account
# signed in to the Claude desktop app on this Windows PC.
#
# Run it right before you switch accounts. It closes Claude, syncs, and opens Claude again.
#   double-click                         sync
#   sync-claude-chats.cmd -DryRun        only show what would change (Claude stays open)
#   sync-claude-chats.cmd -Yes           do not ask before closing Claude
#
# Not affiliated with or endorsed by Anthropic. Uses undocumented app files that can
# change with any app update. A backup is made before every change.

[CmdletBinding(PositionalBinding = $false)]   # a stray word on the command line is an error, never an option
param(
    [switch]$DryRun,
    [switch]$Yes,
    # testing only: read/write the settings from/to other files instead of the app's
    [string]$ConfigIn, [string]$ConfigOut, [string]$StateFile
)
$ErrorActionPreference = 'Stop'
function Say($text, $color = 'Gray') { Write-Host $text -ForegroundColor $color }
function Short($id) { if ($id.Length -gt 8) { $id.Substring(0, 8) } else { $id } }

Say "=== Claude chat sync ===" Cyan
if ($DryRun) { Say "(dry run: nothing will be changed)" Yellow }

# ------------------------------------------------------------------ find the app's data
$candidates = @()
$candidates += @(Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Claude-Data') -Directory -Filter 'claude_*' -ErrorAction SilentlyContinue)
$candidates += @(Get-Item (Join-Path $env:APPDATA 'Claude') -ErrorAction SilentlyContinue)
$appDir = $candidates | Where-Object { $_ -and (Test-Path (Join-Path $_.FullName 'claude-code-sessions')) } |
    Sort-Object { (Get-Item (Join-Path $_.FullName 'claude-code-sessions')).LastWriteTime } -Descending | Select-Object -First 1
if (-not $appDir) {
    Say "Could not find the Claude desktop app's chat data on this PC." Red
    Say "This tool works with the Windows Claude desktop app, after you have used Claude Code in it." Red
    exit 1
}
$root      = Join-Path $appDir.FullName 'claude-code-sessions'
$prefsFile = Join-Path $appDir.FullName 'claude_desktop_config.json'
$storeDir  = Join-Path $appDir.FullName 'Local Storage\leveldb'   # the app's own copy of the groups
$appConfig = Join-Path $appDir.FullName 'config.json'
$homeDir   = Join-Path $env:USERPROFILE 'ClaudeChatSync'
$backupDir = Join-Path $homeDir 'backups'
if (-not $StateFile) { $StateFile = Join-Path $homeDir 'state.json' }
if (-not $ConfigIn) { $ConfigIn = $prefsFile }

# one chat list per account (and per organization inside an account)
$accounts = @(Get-ChildItem $root -Directory | ForEach-Object { Get-ChildItem $_.FullName -Directory })
if ($accounts.Count -lt 2) {
    Say "Only one account found. Sign in to your other account once in the Claude app, then run this again." Yellow
    exit 0
}
Say ("Chat lists found: " + $accounts.Count)
# most recently used list first (worked out now, before syncing chats changes the files)
$lastUsed = @{}
foreach ($a in $accounts) { $f = Get-ChildItem -LiteralPath $a.FullName -File | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1; $lastUsed[$a.FullName] = $(if ($f) { $f.LastWriteTimeUtc.Ticks } else { 0 }) }
$byRecent = @($accounts | Sort-Object { $lastUsed[$_.FullName] } -Descending)

# ------------------------------------------------------------------ close Claude
# Claude keeps groups in memory and would overwrite our changes, so it has to be closed.
$appProcs = @(Get-Process -Name 'claude' -ErrorAction SilentlyContinue | Where-Object {
    $_.Path -and $_.Path -notlike '*\claude-code\*' -and ($_.Path -like '*\WindowsApps\Claude_*' -or $_.Path -like '*\AnthropicClaude\*' -or $_.Path -like '*\Programs\Claude\*')
})
$wasRunning = $appProcs.Count -gt 0
$exePath = if ($wasRunning) { $appProcs[0].Path } else { $null }
$appId = $null
try { $appId = (Get-StartApps -ErrorAction Stop | Where-Object { $_.Name -eq 'Claude' } | Select-Object -First 1).AppID } catch { }

function Open-Claude {
    if (-not $wasRunning) { return }
    Say "Opening Claude again..."
    try {
        if ($appId) { Start-Process "shell:AppsFolder\$appId" } elseif ($exePath) { Start-Process $exePath } else { throw 'not found' }
    } catch { Say "Could not reopen Claude. Please open it yourself." Yellow }
}

if ($wasRunning -and -not $DryRun) {
    Say ""
    Say "Claude has to close for a moment. Any chat that is still working will stop." Yellow
    if (-not $Yes) {
        $ans = Read-Host "Close Claude now and sync? (Y/N)"
        if ($ans -notmatch '^[Yy]') { Say "Cancelled. Nothing was changed."; exit 0 }
    }
    $appProcs | ForEach-Object { try { [void]$_.CloseMainWindow() } catch { } }
    for ($i = 0; $i -lt 20 -and (Get-Process -Id $appProcs.Id -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 500 }
    Get-Process -Id $appProcs.Id -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
    Say "Claude closed."
}

# From here on Claude is closed: whatever happens, open it again at the end.
$failed = $false
try {

# ------------------------------------------------------------------ backup (last 15 runs kept)
# LevelDB keeps its LOCK file open while the app uses the database: wait until Claude has let go of it
function StoreInUse {
    $lock = Join-Path $storeDir 'LOCK'
    if (-not (Test-Path -LiteralPath $lock)) { return $false }
    try { $fs = [IO.File]::Open($lock, 'Open', 'ReadWrite', 'None'); $fs.Close(); return $false } catch { return $true }
}
$storeBusy = $false
if (-not $DryRun -and (Test-Path -LiteralPath (Join-Path $storeDir 'CURRENT'))) {
    for ($i = 0; $i -lt 20 -and (StoreInUse); $i++) { Start-Sleep -Milliseconds 500 }
    $storeBusy = StoreInUse
}
if (-not $DryRun) {
    New-Item -ItemType Directory -Force $backupDir | Out-Null
    $stamp = Get-Date -Format 'yyyy-MM-dd_HHmmss'
    $made = @((Join-Path $backupDir "sessions_$stamp.zip"), (Join-Path $backupDir "claude_desktop_config_$stamp.json"), (Join-Path $backupDir "local_storage_$stamp.zip"))
    try {
        Compress-Archive -Path $root -DestinationPath $made[0] -Force
        Copy-Item -LiteralPath $prefsFile -Destination $made[1]
        if ((Test-Path -LiteralPath $storeDir) -and -not $storeBusy) {
            Get-ChildItem -LiteralPath $storeDir -File | Where-Object { $_.Name -ne 'LOCK' } | Compress-Archive -DestinationPath $made[2] -Force
        }
        Say "Backup saved in $backupDir"
    } catch {
        $made | ForEach-Object { Remove-Item -LiteralPath $_ -Force -ErrorAction SilentlyContinue }
        throw "Backup failed, nothing was changed: $($_.Exception.Message)"
    }
    Get-ChildItem $backupDir -File | Sort-Object LastWriteTime -Descending | Select-Object -Skip 45 | Remove-Item -Force
}

# ------------------------------------------------------------------ read settings first
# (if they can't be read, stop before anything is changed)
Add-Type -AssemblyName System.Web.Extensions
$json = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$json.MaxJsonLength = [int]::MaxValue
# (the leading comma stops PowerShell from unrolling an empty list into $null)
function NewDict { , ([System.Collections.Generic.Dictionary[string,object]]::new()) }
function NewList { , ([System.Collections.Generic.List[string]]::new()) }
function IsDict($o) { $o -is [System.Collections.IDictionary] }
# key of a localStorage item of claude.ai inside the app's LevelDB database
function StoreKey($name) { [ChatSyncLdb]::Latin1('_https://claude.ai' + [char]0 + [char]1 + 'LSS-persisted.' + $name) }
function SidebarKey { [ChatSyncLdb]::Latin1('_https://claude.ai' + [char]0 + [char]1 + 'dframe-store') }
# Minimal LevelDB reader/writer: reads the database, appends one batch to its log (the normal way
# LevelDB records a change), and can undo that append. Compiled once by PowerShell itself.
$ldbCode = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

public static class ChatSyncLdb
{
    public class Entry { public ulong Seq; public bool Deleted; public byte[] Value; }

    // ---------------------------------------------------------------- small helpers
    static ulong Varint(byte[] b, ref int p)
    {
        ulong r = 0; int s = 0;
        while (true)
        {
            if (p >= b.Length) throw new InvalidDataException("varint past end");
            byte c = b[p++]; r |= (ulong)(c & 0x7f) << s; s += 7;
            if (c < 0x80) return r;
            if (s > 63) throw new InvalidDataException("bad varint");
        }
    }
    static void PutVarint(List<byte> o, ulong v) { while (v >= 0x80) { o.Add((byte)(v | 0x80)); v >>= 7; } o.Add((byte)v); }
    static byte[] Slice(byte[] b, int off, int len)
    {
        if (off < 0 || len < 0 || off + len > b.Length) throw new InvalidDataException("slice out of range");
        byte[] r = new byte[len]; Buffer.BlockCopy(b, off, r, 0, len); return r;
    }
    static byte[] ReadShared(string path)
    {
        using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
        using (var ms = new MemoryStream()) { fs.CopyTo(ms); return ms.ToArray(); }
    }

    static readonly uint[] CrcTable = MakeCrcTable();
    static uint[] MakeCrcTable()
    {
        var t = new uint[256];
        for (uint i = 0; i < 256; i++) { uint c = i; for (int k = 0; k < 8; k++) c = (c & 1) != 0 ? 0x82F63B78u ^ (c >> 1) : c >> 1; t[i] = c; }
        return t;
    }
    static uint Crc32c(byte[] b, int off, int len, uint crc = 0)
    {
        crc = ~crc;
        for (int i = off; i < off + len; i++) crc = CrcTable[(crc ^ b[i]) & 0xff] ^ (crc >> 8);
        return ~crc;
    }
    static uint Mask(uint crc) { return ((crc >> 15) | (crc << 17)) + 0xa282ead8u; }

    static byte[] Snappy(byte[] b)
    {
        int p = 0; ulong n = Varint(b, ref p);
        if (n > 512UL * 1024 * 1024) throw new InvalidDataException("snappy block too big");
        byte[] o = new byte[n]; int op = 0;
        while (p < b.Length)
        {
            int t = b[p++]; int kind = t & 3;
            if (kind == 0)
            {
                int len = t >> 2;
                if (len >= 60) { int nb = len - 59; len = 0; for (int i = 0; i < nb; i++) len |= b[p++] << (8 * i); }
                len += 1;
                Buffer.BlockCopy(b, p, o, op, len); p += len; op += len;
            }
            else
            {
                int len, off;
                if (kind == 1) { len = ((t >> 2) & 7) + 4; off = ((t >> 5) << 8) | b[p++]; }
                else if (kind == 2) { len = (t >> 2) + 1; off = b[p] | (b[p + 1] << 8); p += 2; }
                else { len = (t >> 2) + 1; off = b[p] | (b[p + 1] << 8) | (b[p + 2] << 16) | (b[p + 3] << 24); p += 4; }
                if (off <= 0 || off > op) throw new InvalidDataException("bad snappy offset");
                for (int i = 0; i < len; i++) { o[op] = o[op - off]; op++; }
            }
        }
        if ((ulong)op != n) throw new InvalidDataException("snappy length mismatch");
        return o;
    }

    // ---------------------------------------------------------------- log files (write-ahead log and MANIFEST)
    const int BlockSize = 32768;
    // Returns the complete records; stops quietly at the first damaged or unfinished record (like LevelDB itself).
    public static List<byte[]> ReadLogRecords(byte[] b)
    {
        var recs = new List<byte[]>(); var cur = new List<byte>(); bool inFrag = false;
        int p = 0;
        while (p < b.Length)
        {
            int left = BlockSize - (p % BlockSize);
            if (left < 7) { p += left; continue; }
            if (p + 7 > b.Length) break;
            uint crc = BitConverter.ToUInt32(b, p); int len = b[p + 4] | (b[p + 5] << 8); int type = b[p + 6];
            if (type == 0 && len == 0) { p += left; continue; }       // zero padding
            if (p + 7 + len > b.Length || 7 + len > left) break;       // unfinished record at the end
            if (Mask(Crc32c(b, p + 6, 1 + len)) != crc) break;          // damaged: stop here
            var data = Slice(b, p + 7, len); p += 7 + len;
            if (type == 1) { recs.Add(data); cur.Clear(); inFrag = false; }
            else if (type == 2) { cur.Clear(); cur.AddRange(data); inFrag = true; }
            else if (type == 3) { if (inFrag) cur.AddRange(data); }
            else if (type == 4) { if (inFrag) { cur.AddRange(data); recs.Add(cur.ToArray()); } cur.Clear(); inFrag = false; }
            else break;
        }
        return recs;
    }

    static void ApplyBatch(byte[] r, Dictionary<string, Entry> map, ref ulong maxSeq)
    {
        if (r.Length < 12) return;
        ulong seq = BitConverter.ToUInt64(r, 0); uint count = BitConverter.ToUInt32(r, 8); int p = 12;
        for (uint i = 0; i < count; i++)
        {
            byte tag = r[p++];
            int kl = (int)Varint(r, ref p); var key = Slice(r, p, kl); p += kl;
            byte[] val = null;
            if (tag == 1) { int vl = (int)Varint(r, ref p); val = Slice(r, p, vl); p += vl; }
            else if (tag != 0) throw new InvalidDataException("bad batch record");
            Put(map, key, seq + i, tag == 0, val);
        }
        if (count > 0 && seq + count - 1 > maxSeq) maxSeq = seq + count - 1;
    }
    static string K(byte[] key) { return Encoding.GetEncoding(28591).GetString(key); }
    static void Put(Dictionary<string, Entry> map, byte[] key, ulong seq, bool del, byte[] val)
    {
        string k = K(key); Entry e;
        if (!map.TryGetValue(k, out e) || seq >= e.Seq) map[k] = new Entry { Seq = seq, Deleted = del, Value = val };
    }

    // ---------------------------------------------------------------- table files
    static byte[] ReadBlock(byte[] b, ulong off, ulong size)
    {
        var raw = Slice(b, (int)off, (int)size); byte type = b[(int)(off + size)];
        if (type == 0) return raw;
        if (type == 1) return Snappy(raw);
        throw new InvalidDataException("unknown block compression " + type);
    }
    static IEnumerable<KeyValuePair<byte[], byte[]>> BlockEntries(byte[] blk)
    {
        int nr = (int)BitConverter.ToUInt32(blk, blk.Length - 4); int end = blk.Length - 4 - 4 * nr; int p = 0; byte[] key = new byte[0];
        while (p < end)
        {
            int sh = (int)Varint(blk, ref p), ns = (int)Varint(blk, ref p), vl = (int)Varint(blk, ref p);
            var nk = new byte[sh + ns]; Buffer.BlockCopy(key, 0, nk, 0, sh); Buffer.BlockCopy(blk, p, nk, sh, ns); p += ns; key = nk;
            var v = Slice(blk, p, vl); p += vl;
            yield return new KeyValuePair<byte[], byte[]>(key, v);
        }
    }
    static void ReadTable(string path, Dictionary<string, Entry> map, ref ulong maxSeq)
    {
        var b = ReadShared(path);
        if (b.Length < 48 || BitConverter.ToUInt64(b, b.Length - 8) != 0xdb4775248b80fb57UL) throw new InvalidDataException("not a table file: " + path);
        int p = b.Length - 48; Varint(b, ref p); Varint(b, ref p); ulong io = Varint(b, ref p), isz = Varint(b, ref p);
        foreach (var ie in BlockEntries(ReadBlock(b, io, isz)))
        {
            int q = 0; ulong ho = Varint(ie.Value, ref q), hs = Varint(ie.Value, ref q);
            foreach (var e in BlockEntries(ReadBlock(b, ho, hs)))
            {
                var ik = e.Key; if (ik.Length < 8) continue;
                ulong tail = BitConverter.ToUInt64(ik, ik.Length - 8); ulong seq = tail >> 8; int type = (int)(tail & 0xff);
                Put(map, Slice(ik, 0, ik.Length - 8), seq, type == 0, type == 0 ? null : e.Value);
                if (seq > maxSeq) maxSeq = seq;
            }
        }
    }

    // ---------------------------------------------------------------- whole database
    public class Db { public Dictionary<string, Entry> Map; public ulong MaxSeq; public string LogPath; }

    public static Db Read(string dir)
    {
        var current = File.ReadAllText(Path.Combine(dir, "CURRENT")).Trim();
        if (!current.StartsWith("MANIFEST-")) throw new InvalidDataException("unexpected CURRENT file");
        ulong logNumber = 0, prevLog = 0, maxSeq = 0;
        var live = new Dictionary<ulong, bool>();
        foreach (var r in ReadLogRecords(ReadShared(Path.Combine(dir, current))))
        {
            int p = 0;
            while (p < r.Length)
            {
                ulong tag = Varint(r, ref p);
                switch (tag)
                {
                    case 1: { int l = (int)Varint(r, ref p); p += l; break; }
                    case 2: logNumber = Varint(r, ref p); break;
                    case 3: Varint(r, ref p); break;
                    case 4: { ulong s = Varint(r, ref p); if (s > maxSeq) maxSeq = s; break; }
                    case 5: { Varint(r, ref p); int l = (int)Varint(r, ref p); p += l; break; }
                    case 6: { Varint(r, ref p); live.Remove(Varint(r, ref p)); break; }
                    case 7: { Varint(r, ref p); ulong num = Varint(r, ref p); Varint(r, ref p); int l1 = (int)Varint(r, ref p); p += l1; int l2 = (int)Varint(r, ref p); p += l2; live[num] = true; break; }
                    case 9: prevLog = Varint(r, ref p); break;
                    default: throw new InvalidDataException("unknown MANIFEST field " + tag);
                }
            }
        }
        var map = new Dictionary<string, Entry>();
        foreach (var num in live.Keys)
        {
            string f = Path.Combine(dir, num.ToString("D6") + ".ldb");
            if (!File.Exists(f)) f = Path.Combine(dir, num.ToString("D6") + ".sst");
            if (!File.Exists(f)) throw new InvalidDataException("missing table file " + num);
            ReadTable(f, map, ref maxSeq);
        }
        var logs = new List<KeyValuePair<ulong, string>>();
        foreach (var f in Directory.GetFiles(dir, "*.log"))
        {
            ulong n; if (!ulong.TryParse(Path.GetFileNameWithoutExtension(f), out n)) continue;
            if (n >= logNumber || (prevLog != 0 && n == prevLog)) logs.Add(new KeyValuePair<ulong, string>(n, f));
        }
        logs.Sort((a, c) => a.Key.CompareTo(c.Key));
        foreach (var l in logs) foreach (var r in ReadLogRecords(ReadShared(l.Value))) ApplyBatch(r, map, ref maxSeq);
        return new Db { Map = map, MaxSeq = maxSeq, LogPath = logs.Count > 0 ? logs[logs.Count - 1].Value : null };
    }

    public static byte[] Get(Db db, byte[] key)
    {
        Entry e; return db.Map.TryGetValue(K(key), out e) && !e.Deleted ? e.Value : null;
    }

    // Appends one batch of puts to the newest log file. Returns the log's length before the write (for rollback).
    public static long AppendPuts(Db db, List<byte[]> keys, List<byte[]> values)
    {
        if (db.LogPath == null) throw new InvalidOperationException("no log file to write to");
        var batch = new List<byte>();
        ulong seq = db.MaxSeq + 1;
        batch.AddRange(BitConverter.GetBytes(seq)); batch.AddRange(BitConverter.GetBytes((uint)keys.Count));
        for (int i = 0; i < keys.Count; i++)
        {
            batch.Add(1); PutVarint(batch, (ulong)keys[i].Length); batch.AddRange(keys[i]);
            PutVarint(batch, (ulong)values[i].Length); batch.AddRange(values[i]);
        }
        byte[] data = batch.ToArray();
        long start;
        using (var fs = new FileStream(db.LogPath, FileMode.Open, FileAccess.ReadWrite, FileShare.Read))
        {
            start = fs.Length; fs.Seek(0, SeekOrigin.End);
            int blockOff = (int)(start % BlockSize); int p = 0; bool first = true;
            do
            {
                int left = BlockSize - blockOff;
                if (left < 7) { fs.Write(new byte[left], 0, left); blockOff = 0; left = BlockSize; }
                int avail = left - 7; int frag = Math.Min(avail, data.Length - p); bool last = p + frag == data.Length;
                byte type = (byte)(first && last ? 1 : first ? 2 : last ? 4 : 3);
                var rec = new byte[7 + frag];
                rec[4] = (byte)(frag & 0xff); rec[5] = (byte)(frag >> 8); rec[6] = type;
                Buffer.BlockCopy(data, p, rec, 7, frag);
                uint crc = Mask(Crc32c(rec, 6, 1 + frag));
                Buffer.BlockCopy(BitConverter.GetBytes(crc), 0, rec, 0, 4);
                fs.Write(rec, 0, rec.Length);
                p += frag; blockOff = (blockOff + 7 + frag) % BlockSize; first = false;
            } while (p < data.Length);
            fs.Flush(true);
        }
        return start;
    }

    public static void Truncate(string path, long length)
    {
        using (var fs = new FileStream(path, FileMode.Open, FileAccess.ReadWrite, FileShare.Read)) { fs.SetLength(length); fs.Flush(true); }
    }

    // Chromium stores a localStorage value as one format byte plus the text: 0 = UTF-16LE, 1 = Latin-1
    public static string DecodeValue(byte[] v)
    {
        if (v == null || v.Length == 0) return null;
        if (v[0] == 0) return Encoding.Unicode.GetString(v, 1, v.Length - 1);
        if (v[0] == 1) return Encoding.GetEncoding(28591).GetString(v, 1, v.Length - 1);
        throw new InvalidDataException("unknown value format");
    }
    public static byte[] EncodeValue(string s)
    {
        bool latin1 = true; foreach (char ch in s) if (ch > 0xff) { latin1 = false; break; }
        var t = latin1 ? Encoding.GetEncoding(28591).GetBytes(s) : Encoding.Unicode.GetBytes(s);
        var r = new byte[t.Length + 1]; r[0] = (byte)(latin1 ? 1 : 0); Buffer.BlockCopy(t, 0, r, 1, t.Length); return r;
    }
    public static byte[] Latin1(string s) { return Encoding.GetEncoding(28591).GetBytes(s); }
}
'@
try { $cfg = $json.DeserializeObject([IO.File]::ReadAllText($ConfigIn)) }
catch { throw "Claude's settings file could not be read, nothing was changed: $($_.Exception.Message)" }
if (-not (IsDict $cfg)) { throw "Claude's settings file has an unexpected format, nothing was changed." }
$prefs = $null
if ((IsDict $cfg['preferences']) -and (IsDict $cfg['preferences']['epitaxyPrefs'])) { $prefs = $cfg['preferences']['epitaxyPrefs'] }

# The app keeps the groups in three places: the settings file, a copy of it in its local
# storage (a LevelDB database), and its sidebar's own memory ("dframe-store", also in that
# database). When the app starts it reads the settings file first (the local-storage copy
# only fills in what the file lacks), and for every list its sidebar memory already knows,
# the sidebar memory wins. So all three are read here, in that order, to see what you see
# in the sidebar, and all three are written back below.
$storeKeys = @('dframe-group-scopes', 'dframe-code-sections')
$store = $null; $storeVals = @{}; $storeOld = @{}; $groupsSkipped = $null
$sidebar = $null; $sidebarOld = $null
if ($prefs -and (Test-Path -LiteralPath (Join-Path $storeDir 'CURRENT'))) {
    try {
        if (-not ('ChatSyncLdb' -as [type])) { Add-Type -TypeDefinition $ldbCode -Language CSharp }
        if ($storeBusy -or (-not $DryRun -and (StoreInUse))) { throw "Claude still has it open" }
        $store = [ChatSyncLdb]::Read($storeDir)
        foreach ($n in $storeKeys) {
            $raw = [ChatSyncLdb]::Get($store, (StoreKey $n))
            if ($null -eq $raw) { continue }
            $w = $json.DeserializeObject([ChatSyncLdb]::DecodeValue($raw))
            if (-not ((IsDict $w) -and (IsDict $w['value']))) { throw "unexpected format of $n" }
            $storeVals[$n] = $w; $storeOld[$n] = $json.Serialize($w['value'])
            if (-not (IsDict $prefs[$n])) { $prefs[$n] = NewDict }
            foreach ($scope in @($w['value'].Keys)) { if (-not $prefs[$n].ContainsKey($scope)) { $prefs[$n][$scope] = $w['value'][$scope] } }
        }
        $raw = [ChatSyncLdb]::Get($store, (SidebarKey))
        if ($null -ne $raw) {
            $sidebar = $json.DeserializeObject([ChatSyncLdb]::DecodeValue($raw))
            if (-not ((IsDict $sidebar) -and (IsDict $sidebar['state']))) { throw "unexpected format of the sidebar memory" }
            $sidebarOld = $json.Serialize($sidebar)
        }
    } catch {
        $store = $null; $storeVals = @{}; $sidebar = $null
        $groupsSkipped = "Claude's own copy of the groups could not be read ($($_.Exception.Message))"
    }
}

# ------------------------------------------------------------------ chats
Say ""
Say "-- Chats --" Cyan
# a chat deleted in any account is deleted in all of them
$deleted = @{}
foreach ($acct in $accounts) {
    Get-ChildItem $acct.FullName -File -Filter 'deleted_*' | ForEach-Object { $deleted[$_.Name.Substring(8)] = $_ }
}
$newest = @{}
foreach ($acct in $accounts) {
    foreach ($f in Get-ChildItem $acct.FullName -File -Filter 'local_*.json') {
        if ($deleted.ContainsKey($f.BaseName.Substring(6))) { continue }
        $cur = $newest[$f.Name]
        if (-not $cur -or $f.LastWriteTimeUtc -gt $cur.LastWriteTimeUtc) { $newest[$f.Name] = $f }
    }
}
Say ("Chats in total: " + $newest.Count)
foreach ($acct in $accounts) {
    $added = 0; $updated = 0; $removed = 0
    foreach ($name in $newest.Keys) {
        $src = $newest[$name]
        $dst = Join-Path $acct.FullName $name
        if ($src.DirectoryName -eq $acct.FullName) { continue }
        $exists = Test-Path -LiteralPath $dst
        if ($exists) {
            $d = Get-Item -LiteralPath $dst
            if ($d.LastWriteTimeUtc -ge $src.LastWriteTimeUtc) { continue }
            if ((Get-FileHash -LiteralPath $d.FullName).Hash -eq (Get-FileHash -LiteralPath $src.FullName).Hash) { continue }
        }
        if (-not $DryRun) {
            Copy-Item -LiteralPath $src.FullName -Destination $dst -Force
            (Get-Item -LiteralPath $dst).LastWriteTimeUtc = $src.LastWriteTimeUtc
        }
        if ($exists) { $updated++ } else { $added++ }
    }
    foreach ($id in $deleted.Keys) {
        $chat = Join-Path $acct.FullName "local_$id.json"
        $marker = Join-Path $acct.FullName "deleted_$id"
        if (Test-Path -LiteralPath $chat) {
            $removed++
            if (-not $DryRun) { Remove-Item -LiteralPath $chat -Force }
        }
        if (-not $DryRun -and -not (Test-Path -LiteralPath $marker)) { Copy-Item -LiteralPath $deleted[$id].FullName -Destination $marker }
    }
    Say ("  {0}/{1}: {2} added, {3} updated, {4} removed" -f (Short $acct.Parent.Name), (Short $acct.Name), $added, $updated, $removed)
}

# ------------------------------------------------------------------ groups
# Groups are merged from every account: what changed in each account since the last
# sync (new, deleted and renamed groups, chats moved) is combined. If two accounts
# changed the same chat differently, the account you were using wins.
Say ""
Say "-- Groups --" Cyan

# Small JSON writer (PowerShell's wrapped values confuse .NET's own serializer)
function Write-Json($o, [System.Text.StringBuilder]$sb) {
    if ($null -eq $o) { [void]$sb.Append('null'); return }
    $o = $o.psobject.BaseObject
    if ($o -is [string]) {
        [void]$sb.Append('"')
        foreach ($ch in $o.ToCharArray()) {
            switch ($ch) {
                '"' { [void]$sb.Append('\"') } '\' { [void]$sb.Append('\\') }
                "`n" { [void]$sb.Append('\n') } "`r" { [void]$sb.Append('\r') } "`t" { [void]$sb.Append('\t') }
                default { if ([int]$ch -lt 32) { [void]$sb.AppendFormat('\u{0:x4}', [int]$ch) } else { [void]$sb.Append($ch) } }
            }
        }
        [void]$sb.Append('"'); return
    }
    if ($o -is [bool]) { [void]$sb.Append($(if ($o) { 'true' } else { 'false' })); return }
    if ($o -is [double] -or $o -is [single]) { [void]$sb.Append($o.ToString('R', [Globalization.CultureInfo]::InvariantCulture)); return }
    if ($o -is [ValueType]) { [void]$sb.Append([Convert]::ToString($o, [Globalization.CultureInfo]::InvariantCulture)); return }
    if ($o -is [System.Collections.IDictionary]) {
        [void]$sb.Append('{'); $first = $true
        foreach ($k in @($o.Keys)) {
            if (-not $first) { [void]$sb.Append(',') }; $first = $false
            Write-Json ([string]$k) $sb; [void]$sb.Append(':'); Write-Json $o[$k] $sb
        }
        [void]$sb.Append('}'); return
    }
    if ($o -is [System.Collections.IEnumerable]) {
        [void]$sb.Append('['); $first = $true
        foreach ($x in $o) { if (-not $first) { [void]$sb.Append(',') }; $first = $false; Write-Json $x $sb }
        [void]$sb.Append(']'); return
    }
    Write-Json ([string]$o) $sb
}
function Clone($o) { $sb = New-Object System.Text.StringBuilder; Write-Json $o $sb; $json.DeserializeObject($sb.ToString()) }

# One list's groups as plain data: ordered names, name -> id, chat -> group name
function Read-View($secEntry, $grpEntry) {
    $names = NewList; $nameId = NewDict; $idName = NewDict
    if ((IsDict $secEntry) -and $secEntry['sections']) {
        foreach ($s in $secEntry['sections']) {
            if ((IsDict $s) -and $s['kind'] -eq 'manual' -and $s['name'] -is [string] -and $s['id']) {
                $id = [string]$s['id']
                if (-not $nameId.ContainsKey($s['name'])) { $names.Add($s['name']); $nameId[$s['name']] = $id }
                $idName[$id] = $s['name']
            }
        }
    }
    if ((IsDict $grpEntry) -and $grpEntry['groups']) {
        foreach ($g in $grpEntry['groups']) {
            if ((IsDict $g) -and $g['name'] -is [string] -and $g['id'] -and (-not $g['mode'] -or $g['mode'] -eq 'code')) {
                $id = [string]$g['id']
                if (-not $nameId.ContainsKey($g['name'])) { $names.Add($g['name']); $nameId[$g['name']] = $id }
                if (-not $idName.ContainsKey($id)) { $idName[$id] = $g['name'] }
            }
        }
    }
    $assign = NewDict
    if ((IsDict $grpEntry) -and (IsDict $grpEntry['assignments'])) {
        foreach ($c in $grpEntry['assignments'].Keys) {
            $n = $idName[[string]$grpEntry['assignments'][$c]]
            if ($n) { $assign[$c] = $n }
        }
    }
    return @{ Names = $names; NameId = $nameId; Assign = $assign }
}
function Rename-In($v, $old, $new) {
    $i = $v.Names.IndexOf($old)
    if ($i -lt 0 -or $v.NameId.ContainsKey($new)) { return }
    $v.Names[$i] = $new; $v.NameId[$new] = $v.NameId[$old]; [void]$v.NameId.Remove($old)
    foreach ($c in @($v.Assign.Keys)) { if ($v.Assign[$c] -ceq $old) { $v.Assign[$c] = $new } }
}

if (-not $prefs) {
    Say "Claude's settings have no group data, so only chats were synced." Yellow
} elseif ($groupsSkipped) {
    Say "$groupsSkipped. Groups were not synced (chats were). Nothing in the groups was changed." Yellow
} else {
    if (-not (IsDict $prefs['dframe-group-scopes']))  { $prefs['dframe-group-scopes']  = NewDict }
    if (-not (IsDict $prefs['dframe-code-sections'])) { $prefs['dframe-code-sections'] = NewDict }
    $allGroups = $prefs['dframe-group-scopes']; $allSections = $prefs['dframe-code-sections']

    # the sidebar's own memory wins for every list it already knows (that is what the app shows)
    $sbGroups = $null; $sbSections = $null
    if ($sidebar) { $sbGroups = $sidebar['state']['customGroupsByScope']; $sbSections = $sidebar['state']['codeSidebarByScope'] }
    if (IsDict $sbGroups) {
        foreach ($scope in @($sbGroups.Keys)) {
            $mem = $sbGroups[$scope]; if (-not (IsDict $mem)) { continue }
            # as the app merges them: the sidebar's groups; the file's filing, then the sidebar's on top
            $e = Clone $mem; $asg = NewDict; $fileE = $allGroups[$scope]
            if ((IsDict $fileE) -and (IsDict $fileE['assignments'])) { foreach ($c in $fileE['assignments'].Keys) { $asg[$c] = $fileE['assignments'][$c] } }
            if (IsDict $mem['assignments']) { foreach ($c in $mem['assignments'].Keys) { $asg[$c] = $mem['assignments'][$c] } }
            $e['assignments'] = $asg
            $allGroups[$scope] = $e
        }
    }
    if (IsDict $sbSections) {
        foreach ($scope in @($sbSections.Keys)) {
            $mem = $sbSections[$scope]
            if ((IsDict $mem) -and $mem['prefsSeeded'] -eq $true -and $mem['sections']) {
                $e = Clone $mem
                foreach ($s in $e['sections']) { if ((IsDict $s) -and $s['kind'] -eq 'manual') { $s['members'] = @() } }
                $allSections[$scope] = $e
            }
        }
    }

    # order of priority: the list you were using first, then the others (most recently used first)
    $activeAcct = $null
    try { $activeAcct = (Get-Content $appConfig -Raw | ConvertFrom-Json).lastKnownAccountUuid } catch { }
    # An account can have more than one list (one per organization). The sidebar's memory says
    # which one it showed last; otherwise the list with the newest chat activity, if one stands out.
    $cands = @($byRecent | Where-Object { $_.Parent.Name -eq $activeAcct })
    $srcAcct = $null
    $lastScope = $null; if ($sidebar) { $lastScope = [string]$sidebar['state']['lastSidebarScopeKey'] }
    if ($lastScope) { $srcAcct = $cands | Where-Object { ($_.Parent.Name + '/' + $_.Name) -eq $lastScope } | Select-Object -First 1 }
    if (-not $srcAcct -and $cands.Count -eq 1) { $srcAcct = $cands[0] }
    if (-not $srcAcct -and $cands.Count -gt 1 -and $lastUsed[$cands[0].FullName] -gt $lastUsed[$cands[1].FullName]) { $srcAcct = $cands[0] }
    $keys = NewList
    if ($srcAcct) {
        $keys.Add($srcAcct.Parent.Name + '/' + $srcAcct.Name)
        Say ("The list you were using: {0}/{1} (its choices win if two accounts disagree)" -f (Short $srcAcct.Parent.Name), (Short $srcAcct.Name))
    } else {
        Say "Could not tell which account you were using: groups from all accounts are added, but nothing is deleted, renamed or moved." Yellow
    }
    foreach ($a in $byRecent) { $k = $a.Parent.Name + '/' + $a.Name; if (-not $keys.Contains($k)) { $keys.Add($k) } }
    # Deleting, renaming and moving are taken only from the list you were using: the app can
    # put an old version of the groups back in a list you were not using, and that must not
    # count as you deleting groups there. New groups are taken from every list.
    $editKeys = @(); if ($srcAcct) { $editKeys = @($keys[0]) }

    # what each list looks like now, and what it looked like after the last sync
    $view = @{}
    foreach ($k in $keys) { $view[$k] = Read-View $allSections[$k] $allGroups[$k] }
    $base = @{}
    try {
        if (Test-Path -LiteralPath $StateFile) {
            $st = $json.DeserializeObject([IO.File]::ReadAllText($StateFile))
            if ((IsDict $st) -and $st['version'] -eq 3 -and (IsDict $st['lists'])) {
                foreach ($k in $st['lists'].Keys) {
                    $e = $st['lists'][$k]; $b = @{ Names = (NewList); NameId = (NewDict); Assign = (NewDict) }
                    foreach ($n in $e['names']) { $b.Names.Add([string]$n) }
                    foreach ($n in $e['ids'].Keys) { $b.NameId[$n] = [string]$e['ids'][$n] }
                    foreach ($c in $e['assign'].Keys) { $b.Assign[$c] = [string]$e['assign'][$c] }
                    $base[$k] = $b
                }
            }
        }
    } catch { $base = @{} }

    # 1. renames: a group that kept its id but changed its name
    $renames = New-Object System.Collections.ArrayList
    foreach ($k in $editKeys) {
        if (-not $base.ContainsKey($k)) { continue }
        $b = $base[$k]; $v = $view[$k]
        $nameNow = NewDict; foreach ($n in $v.Names) { $nameNow[[string]$v.NameId[$n]] = $n }
        foreach ($old in $b.Names) {
            $id = [string]$b.NameId[$old]
            if (-not $id -or -not $nameNow.ContainsKey($id)) { continue }
            $new = $nameNow[$id]
            if ($new -cne $old -and -not $v.NameId.ContainsKey($old) -and -not $b.NameId.ContainsKey($new) -and -not ($renames | Where-Object { $_.Old -ceq $old })) {
                [void]$renames.Add(@{ Old = $old; New = $new })
            }
        }
    }
    foreach ($r in $renames) {
        Say ("Renamed: '{0}' -> '{1}'" -f $r.Old, $r.New)
        foreach ($k in $keys) { Rename-In $view[$k] $r.Old $r.New; if ($base.ContainsKey($k)) { Rename-In $base[$k] $r.Old $r.New } }
    }

    # 2. groups deleted since the last sync, and groups really created since then
    $removedNames = New-Object 'System.Collections.Generic.HashSet[string]'
    $createdNames = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($k in $keys) {
        if (-not $base.ContainsKey($k)) { continue }
        if ($editKeys -contains $k) { foreach ($n in $base[$k].Names) { if (-not $view[$k].NameId.ContainsKey($n)) { [void]$removedNames.Add($n) } } }
        foreach ($n in $view[$k].Names) { if (-not $base[$k].NameId.ContainsKey($n)) { [void]$createdNames.Add($n) } }
    }
    $merged = NewList
    foreach ($k in $keys) {
        foreach ($n in $view[$k].Names) {
            if (-not $merged.Contains($n) -and (-not $removedNames.Contains($n) -or $createdNames.Contains($n))) { $merged.Add($n) }
        }
    }
    $gone = @($removedNames | Where-Object { -not $merged.Contains($_) })
    if ($gone.Count) { Say ("Deleted since last sync: " + ($gone -join ', ')) }

    # 3. which group each chat goes in
    $allChats = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($n in $newest.Keys) { [void]$allChats.Add('code:' + [IO.Path]::GetFileNameWithoutExtension($n)) }
    $final = NewDict
    foreach ($c in $allChats) {
        $set = $false; $val = $null
        foreach ($k in $editKeys) {   # a change made since the last sync, in the list you were using
            if (-not $base.ContainsKey($k)) { continue }
            $was = $base[$k].Assign[$c]; $now = $view[$k].Assign[$c]
            if ($was -cne $now) { $val = $now; $set = $true; break }
        }
        if (-not $set) { foreach ($k in $keys) { if ($base.ContainsKey($k) -and $base[$k].Assign.ContainsKey($c)) { $val = $base[$k].Assign[$c]; $set = $true; break } } }
        if (-not $set) { foreach ($k in $keys) { if (-not $base.ContainsKey($k) -and $view[$k].Assign.ContainsKey($c)) { $val = $view[$k].Assign[$c]; break } } }
        if ($val -and $merged.Contains($val)) { $final[$c] = $val }
    }

    # 4. write the merged groups into every list
    $template = $null
    foreach ($k in $keys) { if ((IsDict $allSections[$k]) -and $allSections[$k]['sections']) { $template = $allSections[$k]; break } }
    $newState = NewDict
    foreach ($k in $keys) {
        $v = $view[$k]
        $tg = $allGroups[$k]
        if (-not (IsDict $tg)) { $tg = NewDict; $tg['groups'] = @(); $tg['assignments'] = NewDict; $tg['order'] = NewDict; $allGroups[$k] = $tg }
        if (-not (IsDict $tg['assignments'])) { $tg['assignments'] = NewDict }
        $ts = $allSections[$k]
        if (-not ((IsDict $ts) -and $ts['sections']) -and $template) {
            $ts = Clone $template; $ts['sections'] = @($ts['sections'] | Where-Object { $_['kind'] -ne 'manual' }); $allSections[$k] = $ts
        }

        # sections: reuse this list's own section for each group (keeps its view settings)
        $byId = NewDict
        if ($ts) { foreach ($s in $ts['sections']) { if ((IsDict $s) -and $s['kind'] -eq 'manual' -and $s['id']) { $byId[[string]$s['id']] = $s } } }
        $ids = NewDict; $manual = New-Object System.Collections.ArrayList; $used = NewDict
        foreach ($n in $merged) {
            $sec = $null; $id = $null
            if ($v.NameId.ContainsKey($n)) { $id = [string]$v.NameId[$n]; if ($byId.ContainsKey($id) -and -not $used.ContainsKey($id)) { $sec = $byId[$id] } }
            if (-not $sec) {
                $tmpl = $null
                foreach ($k2 in $keys) {
                    $v2 = $view[$k2]
                    if ($v2.NameId.ContainsKey($n) -and (IsDict $allSections[$k2])) {
                        foreach ($s in $allSections[$k2]['sections']) { if ((IsDict $s) -and [string]$s['id'] -eq [string]$v2.NameId[$n]) { $tmpl = $s; break } }
                    }
                    if ($tmpl) { break }
                }
                if ($tmpl) { $sec = Clone $tmpl } else { $sec = NewDict; $sec['kind'] = 'manual'; $sec['v'] = 2; $sec['sortBy'] = 'recency'; $sec['ascending'] = $false; $sec['collapsed'] = $false; $sec['shown'] = $true; $sec['members'] = @() }
                if (-not $id -or $used.ContainsKey($id)) { $id = 'cg-' + [guid]::NewGuid().ToString() }
                $sec['id'] = $id
            }
            $sec['name'] = $n
            $used[$id] = $true; $ids[$n] = $id; [void]$manual.Add($sec)
        }
        if ($ts) {
            $out = New-Object System.Collections.ArrayList; $placed = $false
            foreach ($s in $ts['sections']) {
                if ((IsDict $s) -and $s['kind'] -eq 'manual') {
                    if (-not $placed) { foreach ($m in $manual) { [void]$out.Add($m) }; $placed = $true }
                    continue
                }
                if (-not $placed -and (IsDict $s) -and $s['kind'] -eq 'sessions') { foreach ($m in $manual) { [void]$out.Add($m) }; $placed = $true }
                [void]$out.Add($s)
            }
            if (-not $placed) { foreach ($m in $manual) { [void]$out.Add($m) } }
            for ($i = 0; $i -lt $out.Count; $i++) { if (IsDict $out[$i]) { $out[$i]['order'] = $i } }
            $ts['sections'] = $out.ToArray()
        }

        # groups list: one entry per group (other kinds of groups are left alone)
        $gl = New-Object System.Collections.ArrayList
        foreach ($g in @($tg['groups'])) { if ((IsDict $g) -and $g['mode'] -and $g['mode'] -ne 'code') { [void]$gl.Add($g) } }
        foreach ($n in $merged) {
            $g = $null
            foreach ($x in @($tg['groups'])) { if ((IsDict $x) -and [string]$x['id'] -eq $ids[$n]) { $g = $x; break } }
            if (-not $g) { $g = NewDict; $g['mode'] = 'code' }
            $g['id'] = $ids[$n]; $g['name'] = $n
            [void]$gl.Add($g)
        }
        $tg['groups'] = $gl.ToArray()

        # chat filing: only chats this tool knows about are touched
        $a = $tg['assignments']; $refiled = 0
        # (entries that stay the same keep their place, so a run with no changes rewrites nothing)
        foreach ($c in @($a.Keys)) {
            $known = $allChats.Contains($c) -or ($c -like 'code:local_*' -and $deleted.ContainsKey($c.Substring(11)))
            if ($known -and -not ($final.ContainsKey($c) -and [string]$a[$c] -ceq [string]$ids[$final[$c]])) { [void]$a.Remove($c) }
        }
        foreach ($c in $final.Keys) { if (-not $a.ContainsKey($c)) { $a[$c] = $ids[$final[$c]] } }
        foreach ($c in $allChats) { if ($v.Assign[$c] -cne $final[$c]) { $refiled++ } }

        $addedG = @($merged | Where-Object { -not $v.NameId.ContainsKey($_) }).Count
        $removedG = @($v.Names | Where-Object { -not $merged.Contains($_) }).Count
        Say ("  {0}/{1}: {2} groups added, {3} removed, {4} chats refiled" -f (Short $k.Split('/')[0]), (Short $k.Split('/')[1]), $addedG, $removedG, $refiled)

        $st = NewDict; $st['names'] = $merged.ToArray(); $st['ids'] = $ids; $st['assign'] = $final
        $newState[$k] = $st
    }

    $sb = New-Object System.Text.StringBuilder; Write-Json $cfg $sb; $out = $sb.ToString()
    [void]$json.DeserializeObject($out)   # never write something that is not valid JSON
    $utf8 = New-Object System.Text.UTF8Encoding $false
    if ($ConfigOut) {
        [IO.File]::WriteAllText($ConfigOut, $out, $utf8); Say "Test output written to $ConfigOut"
    } elseif (-not $DryRun) {
        # write next to the file, then swap it in, so a crash can never leave a half-written file
        $tmp = "$prefsFile.sync-tmp"
        try {
            [IO.File]::WriteAllText($tmp, $out, $utf8)
            [IO.File]::Replace($tmp, $prefsFile, [NullString]::Value)
        } catch {
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
            throw "Could not save Claude's settings: $($_.Exception.Message)"
        }

        # the app's own copy: same groups, newest time stamp, so the app keeps them
        if ($store) {
            $keys = New-Object 'System.Collections.Generic.List[byte[]]'; $vals = New-Object 'System.Collections.Generic.List[byte[]]'
            foreach ($n in $storeKeys) {
                if (-not $storeVals.ContainsKey($n)) { continue }   # the app has no copy of this one: it reads the settings file
                $w = $storeVals[$n]
                $sbNew = New-Object System.Text.StringBuilder; Write-Json $prefs[$n] $sbNew
                if ($json.Serialize($json.DeserializeObject($sbNew.ToString())) -ceq $storeOld[$n]) { continue }   # unchanged: nothing to write
                $w['value'] = $prefs[$n]; $w['timestamp'] = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
                $sbW = New-Object System.Text.StringBuilder; Write-Json $w $sbW
                [void]$json.DeserializeObject($sbW.ToString())
                $keys.Add((StoreKey $n)); $vals.Add([ChatSyncLdb]::EncodeValue($sbW.ToString()))
            }
            # the sidebar's memory: every list it already knows gets the synced groups
            # (lists it does not know yet are read from the settings file by the app)
            if ($sidebar) {
                foreach ($k in $newState.Keys) {
                    if ((IsDict $sbGroups) -and $sbGroups.ContainsKey($k)) { $sbGroups[$k] = Clone $allGroups[$k] }
                    if ((IsDict $sbSections) -and $sbSections.ContainsKey($k) -and (IsDict $allSections[$k])) {
                        $old = $sbSections[$k]; $members = @{}
                        if ((IsDict $old) -and $old['sections']) { foreach ($s in $old['sections']) { if ((IsDict $s) -and $s['id']) { $members[[string]$s['id']] = $s['members'] } } }
                        $e = Clone $allSections[$k]
                        foreach ($s in $e['sections']) {
                            if ((IsDict $s) -and $s['kind'] -eq 'manual') { if ($members.ContainsKey([string]$s['id']) -and $null -ne $members[[string]$s['id']]) { $s['members'] = $members[[string]$s['id']] } else { $s['members'] = @() } }
                        }
                        if ((IsDict $old) -and $old.ContainsKey('migratedFrom')) { $e['migratedFrom'] = $old['migratedFrom'] }
                        $e['prefsSeeded'] = $true
                        $sbSections[$k] = $e
                    }
                }
                $sbW = New-Object System.Text.StringBuilder; Write-Json $sidebar $sbW
                if ($json.Serialize($json.DeserializeObject($sbW.ToString())) -cne $sidebarOld) {
                    $keys.Add((SidebarKey)); $vals.Add([ChatSyncLdb]::EncodeValue($sbW.ToString()))
                }
            }
            if ($keys.Count -gt 0) {
                $logLen = [ChatSyncLdb]::AppendPuts($store, $keys, $vals)
                $ok = $false
                try {
                    $check = [ChatSyncLdb]::Read($storeDir)
                    $ok = $check.Map.Count -eq $store.Map.Count
                    for ($i = 0; $i -lt $keys.Count -and $ok; $i++) {
                        $got = [ChatSyncLdb]::Get($check, $keys[$i])
                        $ok = ($null -ne $got) -and ([Convert]::ToBase64String($got) -ceq [Convert]::ToBase64String($vals[$i]))
                    }
                } catch { $ok = $false }
                if (-not $ok) {
                    [ChatSyncLdb]::Truncate($store.LogPath, $logLen)
                    throw "Could not save the groups in Claude's own storage (the change was undone). Your chats were synced."
                }
            }
        }
    }
    if (-not $DryRun -or $ConfigOut) {
        $stateRoot = NewDict; $stateRoot['version'] = 3; $stateRoot['lists'] = $newState
        $sb2 = New-Object System.Text.StringBuilder; Write-Json $stateRoot $sb2
        New-Item -ItemType Directory -Force (Split-Path $StateFile) | Out-Null
        [IO.File]::WriteAllText($StateFile, $sb2.ToString(), $utf8)
    }
}

} catch {
    $failed = $true
    Say ""
    Say ("Something went wrong: " + $_.Exception.Message) Red
    Say "Your backups are in $backupDir" Yellow
} finally {
    if (-not $DryRun) { Open-Claude }
}

Say ""
if ($failed) { exit 1 }
if ($DryRun) { Say "Dry run finished. Nothing was changed." Cyan; exit 0 }
if ($groupsSkipped) { Say "Chats were synced, but groups were not (see above)." Yellow; exit 1 }
Say "Done. Now switch accounts in Claude: your chats and groups will be there." Cyan
