<# : ---- batch part: starts PowerShell on the rest of this file ----
@echo off
powershell -NoProfile -ExecutionPolicy Bypass -Command "& ([scriptblock]::Create((Get-Content -LiteralPath '%~f0' -Raw))) %*"
echo.
pause
exit /b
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
$appId = (Get-StartApps | Where-Object { $_.Name -eq 'Claude' } | Select-Object -First 1).AppID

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
Say ""
Say "-- Groups --" Cyan
Add-Type -AssemblyName System.Web.Extensions
$json = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$json.MaxJsonLength = [int]::MaxValue
function Clone($o) { $json.DeserializeObject($json.Serialize($o)) }
function NewDict { New-Object 'System.Collections.Generic.Dictionary[string,object]' }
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
function Get-GroupNames($sectionsEntry, $groupsEntry) {
    $names = New-Object System.Collections.ArrayList
    if ($sectionsEntry) { foreach ($s in $sectionsEntry['sections']) { if ($s['kind'] -eq 'manual' -and -not $names.Contains($s['name'])) { [void]$names.Add($s['name']) } } }
    if ($groupsEntry) { foreach ($g in $groupsEntry['groups']) { if (-not $names.Contains($g['name'])) { [void]$names.Add($g['name']) } } }
    return , $names
}

# which account were you using? (its groups win)
$activeAcct = $null
try { $activeAcct = (Get-Content $appConfig -Raw | ConvertFrom-Json).lastKnownAccountUuid } catch { }
$cfg = $json.DeserializeObject((Get-Content -LiteralPath $ConfigIn -Raw -Encoding UTF8))
$prefs = $null
if ($cfg -and $cfg['preferences']) { $prefs = $cfg['preferences']['epitaxyPrefs'] }
# an account can have several lists (one per organization): use the one used most recently
$srcAcct = $accounts | Where-Object { $_.Parent.Name -eq $activeAcct } |
    Sort-Object { (Get-ChildItem $_.FullName -File | Sort-Object LastWriteTime -Descending | Select-Object -First 1).LastWriteTime } -Descending |
    Select-Object -First 1

# what each list looked like after the last sync (to spot deleted or renamed groups)
$state = @{}
if (Test-Path -LiteralPath $StateFile) {
    try { $s = Get-Content -LiteralPath $StateFile -Raw | ConvertFrom-Json; foreach ($p in $s.groups.psobject.Properties) { $state[$p.Name] = @($p.Value) } } catch { }
}

if (-not $prefs -or -not $srcAcct) {
    Say "Could not tell which account you were using, so groups were not synced." Yellow
} else {
    if (-not $prefs.ContainsKey('dframe-group-scopes'))  { $prefs['dframe-group-scopes']  = NewDict }
    if (-not $prefs.ContainsKey('dframe-code-sections')) { $prefs['dframe-code-sections'] = NewDict }
    $allGroups = $prefs['dframe-group-scopes']; $allSections = $prefs['dframe-code-sections']
    $srcKey = $srcAcct.Parent.Name + '/' + $srcAcct.Name
    $srcG = $allGroups[$srcKey]; $srcS = $allSections[$srcKey]
    Say ("Copying groups from the list you were using: {0}/{1}" -f (Short $srcAcct.Parent.Name), (Short $srcAcct.Name))

    $srcNames = Get-GroupNames $srcS $srcG
    $srcIdName = @{}
    if ($srcS) { foreach ($s in $srcS['sections']) { if ($s['kind'] -eq 'manual') { $srcIdName[$s['id']] = $s['name'] } } }
    if ($srcG) { foreach ($g in $srcG['groups']) { $srcIdName[$g['id']] = $g['name'] } }
    $srcAssign = @{}
    if ($srcG -and $srcG['assignments']) { foreach ($k in $srcG['assignments'].Keys) { $n = $srcIdName[$srcG['assignments'][$k]]; if ($n) { $srcAssign[$k] = $n } } }
    $srcChats = @{}; Get-ChildItem $srcAcct.FullName -File -Filter 'local_*.json' | ForEach-Object { $srcChats['code:' + $_.BaseName] = $true }

    # groups you deleted or renamed since the last sync: they were in this list then, and are gone now
    $gone = @()
    if ($state.ContainsKey($srcKey)) { $gone = @($state[$srcKey] | Where-Object { -not $srcNames.Contains($_) }) }
    if ($gone.Count) { Say ("Groups deleted or renamed since last sync: " + ($gone -join ', ')) }

    $newState = @{}; $newState[$srcKey] = @($srcNames)
    foreach ($acct in $accounts) {
        $key = $acct.Parent.Name + '/' + $acct.Name
        if ($key -eq $srcKey) { continue }
        $tg = $allGroups[$key]
        if (-not $tg) { $tg = NewDict; $tg['groups'] = @(); $tg['assignments'] = NewDict; $tg['order'] = NewDict; $allGroups[$key] = $tg }
        if (-not $tg['assignments']) { $tg['assignments'] = NewDict }
        $ts = $allSections[$key]
        if (-not $ts -and $srcS) { $ts = Clone $srcS; $ts['sections'] = @($ts['sections'] | Where-Object { $_['kind'] -ne 'manual' }); $allSections[$key] = $ts }

        $sections = New-Object System.Collections.ArrayList; if ($ts) { foreach ($s in $ts['sections']) { [void]$sections.Add($s) } }
        $groups = New-Object System.Collections.ArrayList; foreach ($g in $tg['groups']) { [void]$groups.Add($g) }
        $a = $tg['assignments']

        # 1. remove groups deleted/renamed in the source (and unfile their chats)
        $removedGroups = 0
        foreach ($name in $gone) {
            $ids = @(); foreach ($s in $sections) { if ($s['kind'] -eq 'manual' -and $s['name'] -eq $name) { $ids += $s['id'] } }
            foreach ($g in $groups) { if ($g['name'] -eq $name) { $ids += $g['id'] } }
            if (-not $ids.Count) { continue }
            $removedGroups++
            foreach ($s in @($sections)) { if ($s['kind'] -eq 'manual' -and $ids -contains $s['id']) { $sections.Remove($s) } }
            foreach ($g in @($groups)) { if ($ids -contains $g['id']) { $groups.Remove($g) } }
            foreach ($k in @($a.Keys)) { if ($ids -contains $a[$k]) { [void]$a.Remove($k) } }
        }

        # 2. add the source's groups that are missing here
        $nameId = @{}
        foreach ($s in $sections) { if ($s['kind'] -eq 'manual') { $nameId[$s['name']] = $s['id'] } }
        foreach ($g in $groups) { if (-not $nameId.ContainsKey($g['name'])) { $nameId[$g['name']] = $g['id'] } }
        $newGroups = 0
        foreach ($name in $srcNames) {
            if (-not $nameId.ContainsKey($name)) { $nameId[$name] = 'cg-' + [guid]::NewGuid().ToString(); $newGroups++ }
            $id = $nameId[$name]
            if ($ts -and -not ($sections | Where-Object { $_['id'] -eq $id })) {
                $tmpl = $null; if ($srcS) { $tmpl = $srcS['sections'] | Where-Object { $_['kind'] -eq 'manual' -and $_['name'] -eq $name } | Select-Object -First 1 }
                if ($tmpl) { $sec = Clone $tmpl } else { $sec = NewDict; $sec['kind'] = 'manual'; $sec['v'] = 2; $sec['name'] = $name; $sec['sortBy'] = 'recency'; $sec['ascending'] = $false; $sec['collapsed'] = $false; $sec['shown'] = $true; $sec['members'] = @() }
                $sec['id'] = $id
                $at = $sections.Count; for ($i = 0; $i -lt $sections.Count; $i++) { if ($sections[$i]['kind'] -eq 'sessions') { $at = $i; break } }
                $sections.Insert($at, $sec)
            }
            if (-not ($groups | Where-Object { $_['id'] -eq $id })) { $g = NewDict; $g['id'] = $id; $g['name'] = $name; $g['mode'] = 'code'; [void]$groups.Add($g) }
        }

        # 3. same order as the source (groups only this list has go last)
        if ($ts) {
            $slots = @(); $manual = @()
            for ($i = 0; $i -lt $sections.Count; $i++) { if ($sections[$i]['kind'] -eq 'manual') { $slots += $i; $manual += , $sections[$i] } }
            $sorted = @(for ($i = 0; $i -lt $manual.Count; $i++) {
                $r = $srcNames.IndexOf($manual[$i]['name']); if ($r -lt 0) { $r = 100000 }
                [pscustomobject]@{ S = $manual[$i]; R = $r; I = $i }
            }) | Sort-Object R, I
            for ($i = 0; $i -lt $slots.Count; $i++) { $sections[$slots[$i]] = $sorted[$i].S }
            for ($i = 0; $i -lt $sections.Count; $i++) { $sections[$i]['order'] = $i }
            $ts['sections'] = $sections.ToArray()
        }
        $tg['groups'] = $groups.ToArray()

        # 4. file each chat in the same group as in the source; drop deleted chats
        $moved = 0
        foreach ($chat in $srcChats.Keys) {
            $want = if ($srcAssign.ContainsKey($chat)) { $nameId[$srcAssign[$chat]] } else { $null }
            $have = if ($a.ContainsKey($chat)) { $a[$chat] } else { $null }
            if ($want -eq $have) { continue }
            if ($want) { $a[$chat] = $want } else { [void]$a.Remove($chat) }
            $moved++
        }
        foreach ($id in $deleted.Keys) { [void]$a.Remove("code:local_$id") }

        $newState[$key] = (Get-GroupNames $ts $tg).ToArray()
        Say ("  {0}/{1}: {2} groups added, {3} removed, {4} chats refiled" -f (Short $acct.Parent.Name), (Short $acct.Name), $newGroups, $removedGroups, $moved)
    }

    $sb = New-Object System.Text.StringBuilder; Write-Json $cfg $sb; $out = $sb.ToString()
    [void]$json.DeserializeObject($out)   # never write something that is not valid JSON
    $utf8 = New-Object System.Text.UTF8Encoding $false
    if ($ConfigOut) {
        [IO.File]::WriteAllText($ConfigOut, $out, $utf8); Say "Test output written to $ConfigOut"
    } elseif (-not $DryRun) {
        # write next to the file, then swap it in, so a crash can never leave a half-written file
        $tmp = "$prefsFile.sync-tmp"
        [IO.File]::WriteAllText($tmp, $out, $utf8)
        [IO.File]::Replace($tmp, $prefsFile, $null)
    }
    if (-not $DryRun -or $ConfigOut) {
        New-Item -ItemType Directory -Force (Split-Path $StateFile) | Out-Null
        $stateOut = @{ groups = $newState } | ConvertTo-Json -Depth 5
        [IO.File]::WriteAllText($StateFile, $stateOut, $utf8)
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
