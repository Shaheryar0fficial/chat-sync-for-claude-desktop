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
if (-not $DryRun) {
    New-Item -ItemType Directory -Force $backupDir | Out-Null
    $stamp = Get-Date -Format 'yyyy-MM-dd_HHmmss'
    try {
        Compress-Archive -Path $root -DestinationPath (Join-Path $backupDir "sessions_$stamp.zip") -Force
        Copy-Item -LiteralPath $prefsFile -Destination (Join-Path $backupDir "claude_desktop_config_$stamp.json")
        Say "Backup saved in $backupDir"
    } catch {
        throw "Backup failed, nothing was changed: $($_.Exception.Message)"
    }
    Get-ChildItem $backupDir -File | Sort-Object LastWriteTime -Descending | Select-Object -Skip 30 | Remove-Item -Force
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
try { $cfg = $json.DeserializeObject([IO.File]::ReadAllText($ConfigIn)) }
catch { throw "Claude's settings file could not be read, nothing was changed: $($_.Exception.Message)" }
if (-not (IsDict $cfg)) { throw "Claude's settings file has an unexpected format, nothing was changed." }
$prefs = $null
if ((IsDict $cfg['preferences']) -and (IsDict $cfg['preferences']['epitaxyPrefs'])) { $prefs = $cfg['preferences']['epitaxyPrefs'] }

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
} else {
    if (-not (IsDict $prefs['dframe-group-scopes']))  { $prefs['dframe-group-scopes']  = NewDict }
    if (-not (IsDict $prefs['dframe-code-sections'])) { $prefs['dframe-code-sections'] = NewDict }
    $allGroups = $prefs['dframe-group-scopes']; $allSections = $prefs['dframe-code-sections']

    # order of priority: the list you were using first, then the others (most recently used first)
    $activeAcct = $null
    try { $activeAcct = (Get-Content $appConfig -Raw | ConvertFrom-Json).lastKnownAccountUuid } catch { }
    $byRecent = @($accounts | Sort-Object { (Get-ChildItem $_.FullName -File | Sort-Object LastWriteTime -Descending | Select-Object -First 1).LastWriteTime } -Descending)
    $srcAcct = $byRecent | Where-Object { $_.Parent.Name -eq $activeAcct } | Select-Object -First 1
    $keys = NewList
    if ($srcAcct) {
        $keys.Add($srcAcct.Parent.Name + '/' + $srcAcct.Name)
        Say ("The list you were using: {0}/{1} (its choices win if two accounts disagree)" -f (Short $srcAcct.Parent.Name), (Short $srcAcct.Name))
    } else {
        Say "Could not tell which account you were using; merging groups from all accounts." Yellow
    }
    foreach ($a in $byRecent) { $k = $a.Parent.Name + '/' + $a.Name; if (-not $keys.Contains($k)) { $keys.Add($k) } }

    # what each list looks like now, and what it looked like after the last sync
    $view = @{}
    foreach ($k in $keys) { $view[$k] = Read-View $allSections[$k] $allGroups[$k] }
    $base = @{}
    try {
        if (Test-Path -LiteralPath $StateFile) {
            $st = $json.DeserializeObject([IO.File]::ReadAllText($StateFile))
            if ((IsDict $st) -and $st['version'] -eq 2 -and (IsDict $st['lists'])) {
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
    foreach ($k in $keys) {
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
        foreach ($n in $base[$k].Names) { if (-not $view[$k].NameId.ContainsKey($n)) { [void]$removedNames.Add($n) } }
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
        foreach ($k in $keys) {   # a change made since the last sync, in priority order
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
        foreach ($c in @($a.Keys)) { if ($allChats.Contains($c) -or ($c -like 'code:local_*' -and $deleted.ContainsKey($c.Substring(11)))) { [void]$a.Remove($c) } }
        foreach ($c in $final.Keys) { $a[$c] = $ids[$final[$c]] }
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
    }
    if (-not $DryRun -or $ConfigOut) {
        $stateRoot = NewDict; $stateRoot['version'] = 2; $stateRoot['lists'] = $newState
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
Say "Done. Now switch accounts in Claude: your chats and groups will be there." Cyan
