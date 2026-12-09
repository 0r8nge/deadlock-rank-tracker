@echo off
rem  CustomLock Music - lets CustomLock show what's playing (Spotify, Apple Music, or any app on Windows' media
rem  controls - the player in the volume popup) and pause / skip it from the game.
rem
rem  Set it up once: double-click this file, wherever you saved it (Downloads is fine). It copies itself to
rem  %LOCALAPPDATA%\CustomLock and runs from there, so you can delete the file you downloaded. It starts now and with
rem  Windows from then on, so it works however you launch Deadlock (Deadlock Mod Manager, Steam, desktop). It sleeps until Deadlock is running; while the game is up
rem  it answers CustomLock on this PC only (127.0.0.1:27493). Nothing is sent anywhere and no login is needed.
rem
rem    CustomLock_Music.cmd             start it and keep it starting with Windows
rem    CustomLock_Music.cmd /nostartup  stop it and stop starting with Windows
rem    CustomLock_Music.cmd /stop       stop it for now
rem    CustomLock_Music.cmd /test       run in this window, game or not (to check it sees your music)
rem  A record: %LOCALAPPDATA%\CustomLock\customlock_music.log
setlocal
set "CL_SELF=%~f0"
set "CL_ARG=%~1"
title CustomLock Music
powershell -NoProfile -ExecutionPolicy Bypass -Command "$t=[IO.File]::ReadAllText($env:CL_SELF); $i=$t.IndexOf('<#CL'+'MUSIC#>'); iex $t.Substring($i)"
exit /b 0

<#CLMUSIC#>
$ErrorActionPreference = 'Stop'
$Port = 27493
$Ver = 3
$WebOrigin = 'https://0r8nge.github.io'                 # where customlock_music.html lives (GitHub Pages)
$AllowedOrigins = @('null', $WebOrigin)
$self = $env:CL_SELF
$mode = ("" + $env:CL_ARG).Trim().ToLower()
# Its home: it copies itself here when you double-click it, so the file you downloaded can go (round 38)
$homeDir = Join-Path $env:LOCALAPPDATA 'CustomLock'
$homeCmd = Join-Path $homeDir 'CustomLock_Music.cmd'
function SamePath($a, $b) { try { return ([IO.Path]::GetFullPath($a).TrimEnd('\') -ieq [IO.Path]::GetFullPath($b).TrimEnd('\')) } catch { return $false } }
$addons = [IO.Path]::GetDirectoryName($self)
$logPath = Join-Path $addons 'customlock_music.log'
$lnkPath = Join-Path ([Environment]::GetFolderPath('Startup')) 'CustomLock Music.lnk'
$mutexName = 'Local\CustomLockMusic'
$stopName = 'Local\CustomLockMusicStop'

function Log($s) {
    try {
        if ((Test-Path $logPath) -and (Get-Item $logPath).Length -gt 65536) { Remove-Item $logPath -Force }
        Add-Content -Path $logPath -Value ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss ') + $s) -Encoding UTF8
    } catch { }
    if ($mode -eq '/test') { Write-Host "  $s" }
}
function IsRunning { $m = $null; if ([Threading.Mutex]::TryOpenExisting($mutexName, [ref]$m)) { $m.Dispose(); return $true }; return $false }
function StopRunning {
    $e = $null
    if ([Threading.EventWaitHandle]::TryOpenExisting($stopName, [ref]$e)) { [void]$e.Set(); $e.Dispose() }
    for ($i = 0; $i -lt 30 -and (IsRunning); $i++) { Start-Sleep -Milliseconds 200 }
}
function StartHidden {
    if (IsRunning) { return $false }
    $q = $self.Replace("'", "''")
    $script = "`$env:CL_SELF='$q'; `$env:CL_ARG='/run'; `$t=[IO.File]::ReadAllText(`$env:CL_SELF); iex `$t.Substring(`$t.IndexOf('<#CL'+'MUSIC#>'))"
    $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($script))
    Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-EncodedCommand', $enc) | Out-Null
    return $true
}

# ---------- Windows media controls (GSMTC) ----------
$MGR = $null
function InitMedia {
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $null = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType = WindowsRuntime]
    $null = [Windows.Storage.Streams.IRandomAccessStreamWithContentType, Windows.Storage.Streams, ContentType = WindowsRuntime]
    $script:AsTaskT = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
    $script:AsStreamT = [System.IO.WindowsRuntimeStreamExtensions].GetMethod('AsStreamForRead', [Type[]]@([Windows.Storage.Streams.IInputStream]))
    $script:MGR = Await ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager]::RequestAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager])
}
function Await($op, [Type]$t) { $task = $script:AsTaskT.MakeGenericMethod($t).Invoke($null, @($op)); if (-not $task.Wait(3000)) { throw "timed out" }; return $task.Result }
function AppName([string]$id) {
    if ($id -match 'spotify') { return 'Spotify' }
    if ($id -match 'AppleMusic|iTunes') { return 'Apple Music' }
    if ($id -match 'chrome') { return 'Chrome' }
    if ($id -match 'msedge') { return 'Edge' }
    if ($id -match 'firefox') { return 'Firefox' }
    if ($id -match 'opera') { return 'Opera' }
    $n = ($id -split '!')[0]; $n = ($n -split '[\\/]')[-1]; $n = ($n -replace '\.exe$', ''); $n = ($n -split '_')[0]; $n = ($n -split '\.')[-1]
    return $n
}
function Props($s) { return Await ($s.TryGetMediaPropertiesAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties]) }

# The session to show: a playing music app, else anything playing, else a paused music app, else Windows' current one.
function PickSession {
    $best = $null; $bestScore = -1
    $cur = $null; try { $cur = $script:MGR.GetCurrentSession() } catch { }
    foreach ($s in $script:MGR.GetSessions()) {
        try {
            $p = Props $s
            if (-not $p.Title) { continue }
            $playing = ("" + $s.GetPlaybackInfo().PlaybackStatus) -eq 'Playing'
            $music = $s.SourceAppUserModelId -match 'spotify|AppleMusic|iTunes'
            if (-not $playing -and -not $music -and -not $p.Artist) { continue }   # e.g. a paused game launcher
            $score = 0
            if ($playing) { $score += 4 }
            if ($music) { $score += 2 }
            if ($cur -and $cur.SourceAppUserModelId -eq $s.SourceAppUserModelId) { $score += 1 }
            if ($score -gt $bestScore) { $bestScore = $score; $best = @{ S = $s; P = $p; Playing = $playing } }
        } catch { }
    }
    return $best
}

$state = @{ ok = $false; v = $Ver }
$stateAt = [DateTime]::MinValue
$session = $null
$trackKey = ''
$artBytes = $null; $artType = 'image/jpeg'; $artNo = 0; $artTries = 0; $artNext = [DateTime]::MinValue

function ReadArt($p) {
    $ref = $p.Thumbnail
    if (-not $ref) { return $false }
    $st = Await ($ref.OpenReadAsync()) ([Windows.Storage.Streams.IRandomAccessStreamWithContentType])
    try {
        # PowerShell sees the stream as a bare COM object, so call the .NET adapter through reflection.
        $ns = $script:AsStreamT.Invoke($null, @($st))
        $ms = New-Object IO.MemoryStream
        $ns.CopyTo($ms)
        if ($ms.Length -lt 64) { return $false }
        $b = $ms.ToArray()
        $script:artBytes = $b
        $script:artType = if ($b[0] -eq 0x89 -and $b[1] -eq 0x50) { 'image/png' } elseif ($b[0] -eq 0x47) { 'image/gif' } else { 'image/jpeg' }
        $script:artNo++
        return $true
    } finally { try { $st.Dispose() } catch { } }
}

function Refresh {
    if (([DateTime]::UtcNow - $script:stateAt).TotalMilliseconds -lt 250) { return }
    $script:stateAt = [DateTime]::UtcNow
    $pick = $null
    try { $pick = PickSession } catch { Log "media read failed: $_" }
    if (-not $pick) {
        $script:session = $null
        if ($script:state.ok) { Log "nothing playing" }
        $script:state = @{ ok = $false; v = $Ver }
        return
    }
    $s = $pick.S; $p = $pick.P
    $script:session = $s
    $artist = "" + $p.Artist; $album = "" + $p.AlbumTitle
    if (-not $album -and $artist.Contains([string][char]0x2014)) {            # Apple Music: "Artist <em dash> Album"
        $i = $artist.IndexOf([char]0x2014); $album = $artist.Substring($i + 1).Trim(); $artist = $artist.Substring(0, $i).Trim()
    }
    $tl = $s.GetTimelineProperties()
    $dur = ($tl.EndTime - $tl.StartTime).TotalSeconds
    $pos = ($tl.Position - $tl.StartTime).TotalSeconds
    if ($pick.Playing -and $tl.LastUpdatedTime.Year -gt 2000) { $pos += ([DateTimeOffset]::UtcNow - $tl.LastUpdatedTime).TotalSeconds }
    if ($dur -gt 0) { $pos = [Math]::Max(0, [Math]::Min($pos, $dur)) } else { $pos = 0; $dur = 0 }
    $c = $s.GetPlaybackInfo().Controls
    $key = $s.SourceAppUserModelId + '|' + $p.Title + '|' + $artist + '|' + $album
    if ($key -ne $script:trackKey) {
        $script:trackKey = $key; $script:artBytes = $null; $script:artTries = 0; $script:artNext = [DateTime]::MinValue
        Log ("track: " + (AppName $s.SourceAppUserModelId) + " - " + $artist + " - " + $p.Title)
    }
    # Some players set the cover a moment after the title: keep trying for ~10 s.
    if (-not $script:artBytes -and $script:artTries -lt 10 -and [DateTime]::UtcNow -ge $script:artNext) {
        $script:artTries++; $script:artNext = [DateTime]::UtcNow.AddSeconds(1)
        try { [void](ReadArt $p) } catch { if ($script:artTries -eq 1) { Log "cover read failed: $_" } }
    }
    $script:state = @{
        ok = $true; v = $Ver; app = (AppName $s.SourceAppUserModelId); title = "" + $p.Title; artist = $artist; album = $album
        playing = [bool]$pick.Playing; pos = [Math]::Round($pos, 1); dur = [Math]::Round($dur, 1)
        canPrev = [bool]$c.IsPreviousEnabled; canNext = [bool]$c.IsNextEnabled; canPlay = [bool]$c.IsPlayPauseToggleEnabled
        art = $(if ($script:artBytes) { $script:artNo } else { 0 })
    }
}

function Act($what) {
    Refresh
    $s = $script:session
    if (-not $s) { return $false }
    $op = switch ($what) { 'playpause' { $s.TryTogglePlayPauseAsync() } 'next' { $s.TrySkipNextAsync() } 'prev' { $s.TrySkipPreviousAsync() } default { $null } }
    if (-not $op) { return $false }
    $r = Await $op ([bool])
    $script:stateAt = [DateTime]::MinValue
    return $r
}

# ---------- tiny HTTP server on 127.0.0.1 ----------
$script:cors = ''
function Send($ns, [int]$code, [string]$type, [byte[]]$body) {
    $reason = @{ 200 = 'OK'; 403 = 'Forbidden'; 404 = 'Not Found'; 500 = 'Error' }[$code]
    $h = "HTTP/1.0 $code $reason`r`nContent-Type: $type`r`nContent-Length: $($body.Length)`r`nCache-Control: no-store`r`n$($script:cors)Connection: close`r`n`r`n"
    $hb = [Text.Encoding]::ASCII.GetBytes($h)
    $ns.Write($hb, 0, $hb.Length); if ($body.Length) { $ns.Write($body, 0, $body.Length) }
}
function Json($o) { return [Text.Encoding]::UTF8.GetBytes(($o | ConvertTo-Json -Compress)) }
$denied = 0; $seen = 0
# Bridge pages for testing in a desktop browser (http://127.0.0.1:27493/bridge). In game, CustomLock uses its own
# built-in data: page or customlock_music.html on GitHub Pages instead: Deadlock's browser panel only opens those
# (anything else loads as about:blank). Same handshake as CustomLock's settings storage: CustomLock changes the
# #hash ("#p.N" = send the state, "#c=next.N" = run a command), the page answers through its title ("CLM:{...}").
$BridgeHtml = @'
<!doctype html><html><head><title>CLM</title><script>
var B = location.protocol === 'file:' ? 'http://127.0.0.1:27493' : '', n = 0, last = '';
function get(u, cb) { var x = new XMLHttpRequest(); x.open('GET', B + u, true); x.timeout = 2000;
  x.onload = function () { cb(x.status === 200 ? x.responseText : null); }; x.onerror = x.ontimeout = function () { cb(null); }; x.send(); }
function poll() { get('/np?t=' + new Date().getTime(), function (t) { n++; document.title = 'CLM:' + (t ? t.replace(/^\{/, '{"n":' + n + ',') : '{"down":1,"n":' + n + '}'); }); }
function onHash() { var h = location.hash; if (h === last) return; last = h;
  var m = /c=(playpause|next|prev|folder)/.exec(h); if (m) get('/cmd/' + m[1], function () { setTimeout(poll, 300); }); else poll(); }
window.onhashchange = onHash; onHash(); setInterval(poll, 3000);
</script></head><body style="background:#000"></body></html>
'@
$CoverHtml = @'
<!doctype html><html><body style="margin:0;background:#000;overflow:hidden"><img id="i" style="width:100vw;height:100vh;object-fit:cover;display:block"><script>
var B = location.protocol === 'file:' ? 'http://127.0.0.1:27493' : '', v = /v=(\d+)/.exec(location.search);
document.getElementById('i').src = B + '/art?v=' + (v ? v[1] : 0);
</script></body></html>
'@
function Handle($client) {
    $client.ReceiveTimeout = 1000; $client.SendTimeout = 2000
    $ns = $client.GetStream(); $what = ''
    $script:cors = ''
    try {
        $buf = New-Object byte[] 8192; $n = 0
        while ($n -lt $buf.Length) {
            $r = $ns.Read($buf, $n, $buf.Length - $n); if ($r -le 0) { break }; $n += $r
            if ([Text.Encoding]::ASCII.GetString($buf, 0, $n).Contains("`r`n`r`n")) { break }
        }
        $req = [Text.Encoding]::ASCII.GetString($buf, 0, $n) -split "`r`n"
        $parts = $req[0] -split ' '
        $what = $req[0]
        if ($parts.Count -lt 2 -or $parts[0] -notin @('GET', 'OPTIONS')) { Send $ns 404 'text/plain' @(); return }
        $hdr = @{}
        foreach ($l in $req[1..($req.Count - 1)]) { $k = $l.IndexOf(':'); if ($k -gt 0) { $hdr[$l.Substring(0, $k).Trim().ToLower()] = $l.Substring($k + 1).Trim() } }
        $path = ($parts[1] -split '\?')[0].ToLower()
        $origin = "" + $hdr['origin']; $referer = "" + $hdr['referer']; $site = "" + $hdr['sec-fetch-site']
        $script:seen++
        if ($script:seen -le 40) { Log ("request: " + $parts[0] + " " + $parts[1].Substring(0, [Math]::Min(60, $parts[1].Length)) + $(if ($origin) { " origin=$origin" }) + $(if ($referer) { " referer=$referer" }) + $(if ($site) { " site=$site" })) }
        # Only CustomLock on this PC. CustomLock's bridge pages run in the game's browser panel: its built-in data: page
        # (Origin "null") and customlock_music.html on GitHub Pages. Anything else from the web is refused, and so are
        # DNS-rebinding hosts. A cover picture (an <img>, no Origin) may be shown cross-site.
        $mine = $origin -in $AllowedOrigins
        $local = { param($u) -not $u -or $u -notmatch '^https?://' -or $u -match '^https?://(127\.0\.0\.1|localhost)(:\d+)?(/|$)' -or $u.StartsWith($WebOrigin + '/') }
        $bad = ($origin -and -not $mine -and -not (& $local $origin)) -or -not (& $local $referer) -or ($hdr['host'] -and $hdr['host'] -notmatch '^(127\.0\.0\.1|localhost)(:\d+)?$')
        if (-not $bad -and $site -and $site -notin @('none', 'same-origin')) { $bad = -not ($mine -or ($path -eq '/art' -and -not $origin)) }
        if ($bad) { $script:denied++; if ($script:denied -le 5) { Log "refused a request from $origin $referer $($hdr['host'])" }; Send $ns 403 'text/plain' @(); return }
        if ($mine) { $script:cors = "Access-Control-Allow-Origin: $origin`r`nVary: Origin`r`n" }
        if ($parts[0] -eq 'OPTIONS') {
            # the browser's permission check before a page calls this PC (CORS + Private Network Access)
            $script:cors += "Access-Control-Allow-Methods: GET`r`nAccess-Control-Allow-Headers: *`r`nAccess-Control-Allow-Private-Network: true`r`nAccess-Control-Max-Age: 600`r`n"
            Send $ns 200 'text/plain' @(); return
        }
        if (-not $script:seenClient -and $path -eq '/np') { $script:seenClient = $true; Log "CustomLock connected" }
        switch -regex ($path) {
            '^/np$' { Refresh; Send $ns 200 'application/json; charset=utf-8' (Json $script:state) }
            '^/art$' {
                Refresh
                if ($script:artBytes) { Send $ns 200 $script:artType $script:artBytes } else { Send $ns 404 'text/plain' @() }
            }
            '^/bridge$' { Send $ns 200 'text/html; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes($BridgeHtml)) }
            '^/cover$' { Send $ns 200 'text/html; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes($CoverHtml)) }
            '^/cmd/folder$' {                   # CustomLock's "Open folder" button: Deadlock's addons folder (found through Steam)
                $ok = $false
                try {
                    $dl = $null
                    try { $dl = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Steam App 1422450').InstallLocation } catch { }
                    $ad = if ($dl) { Join-Path $dl 'game\citadel\addons' } else { $null }
                    if ($ad -and (Test-Path $ad)) { Start-Process explorer.exe -ArgumentList ('"' + $ad + '"') }
                    else { Start-Process explorer.exe -ArgumentList ('/select,"' + $self + '"') }
                    $ok = $true; Log "opened the addons folder"
                } catch { Log "open folder failed: $_" }
                Send $ns 200 'application/json' (Json @{ ok = $ok })
            }
            '^/cmd/(playpause|next|prev)$' { $ok = $false; try { $ok = Act $Matches[1] } catch { Log "$($Matches[1]) failed: $_" }; Send $ns 200 'application/json' (Json @{ ok = [bool]$ok }) }
            default { Send $ns 404 'text/plain' @() }
        }
    } catch {
        if ($script:seen -le 40) { Log ("request error (" + $what + "): " + $_.Exception.Message) }
        try { Send $ns 500 'text/plain' @() } catch { }
    } finally { try { $ns.Dispose() } catch { }; try { $client.Close() } catch { } }
}

function Serve([bool]$always) {
    $created = $false
    $mutex = New-Object Threading.Mutex($true, $mutexName, [ref]$created)
    if (-not $created) { Log "already running"; if ($mode -eq '/test') { Write-Host "  Already running in the background. Run with /stop first." }; return }
    $stop = New-Object Threading.EventWaitHandle($false, [Threading.EventResetMode]::AutoReset, $stopName)
    Log "started (v$Ver, port $Port)"
    try { InitMedia } catch { Log "can't read Windows media controls: $_"; return }
    $lis = $null; $ar = $null
    try {
        while ($true) {
            $game = $always -or [bool](Get-Process -Name project8, deadlock -ErrorAction SilentlyContinue)
            if (-not $game) {
                if ($lis) { $lis.Stop(); $lis = $null; $ar = $null; Log "Deadlock closed - sleeping" }
                if ($stop.WaitOne(5000)) { break }
                continue
            }
            if (-not $lis) {
                try {
                    $lis = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, $Port)
                    $lis.Start(); Log "Deadlock running - listening on 127.0.0.1:$Port"
                } catch { Log "port $Port busy: $_"; $lis = $null; if ($stop.WaitOne(10000)) { break }; continue }
            }
            if (-not $ar) { $ar = $lis.BeginAcceptTcpClient($null, $null) }
            $i = [Threading.WaitHandle]::WaitAny(@($ar.AsyncWaitHandle, $stop), 5000)
            if ($i -eq 1) { break }
            if ($i -eq 0) {
                $cl = $null
                try { $cl = $lis.EndAcceptTcpClient($ar) } catch { }
                $ar = $null
                if ($cl) { Handle $cl }
            }
        }
    } finally {
        if ($lis) { try { $lis.Stop() } catch { } }
        Log "stopped"
        $mutex.ReleaseMutex(); $mutex.Dispose(); $stop.Dispose()
    }
}

switch ($mode) {
    '/run' { Serve $false }
    '/test' {
        Write-Host ""
        Write-Host "  CustomLock Music - test mode (Ctrl+C to quit). Try: http://127.0.0.1:$Port/np"
        Serve $true
    }
    '/start' { [void](StartHidden) }
    '/stop' { StopRunning; Write-Host "  CustomLock Music stopped."; Start-Sleep 2 }
    '/nostartup' {
        StopRunning
        if (Test-Path $lnkPath) { Remove-Item $lnkPath -Force }
        Write-Host ""
        Write-Host "  CustomLock Music is off and won't start with Windows any more."
        Write-Host "  (Double-click CustomLock_Music.cmd to turn it back on.)"
        Start-Sleep 4
    }
    default {
        # install: copy this file to its home (unless it already runs from there), unblock it so Windows doesn't ask
        # again at every start-up, and restart the helper from the new copy
        $moved = $false
        if (-not (SamePath $self $homeCmd)) {
            StopRunning
            [void](New-Item -ItemType Directory -Force -Path $homeDir)
            Copy-Item -LiteralPath $self -Destination $homeCmd -Force
            $self = $homeCmd; $addons = $homeDir; $logPath = Join-Path $homeDir 'customlock_music.log'; $moved = $true
        }
        try { Unblock-File -LiteralPath $homeCmd } catch { }
        Log ("set up" + $(if ($moved) { " - copied to " + $homeCmd } else { "" }))
        $sh = New-Object -ComObject WScript.Shell
        $l = $sh.CreateShortcut($lnkPath)
        $l.TargetPath = $self; $l.Arguments = '/start'; $l.WorkingDirectory = $addons; $l.WindowStyle = 7
        $l.Description = 'CustomLock Music - now playing in Deadlock'
        $l.Save()
        $started = StartHidden
        Write-Host ""
        Write-Host "  CustomLock Music is on$(if (-not $started) { ' (it was already running)' })."
        Write-Host "  It starts with Windows from now on and sleeps until Deadlock is running."
        if ($moved) { Write-Host "  It lives in $homeDir now - you can delete the file you downloaded." }
        try {
            InitMedia; $pk = PickSession
            if ($pk) { Write-Host ("  Right now it sees: " + (AppName $pk.S.SourceAppUserModelId) + " - " + $pk.P.Title) }
            else { Write-Host "  Nothing is playing right now - start Spotify or Apple Music and it'll show up in game." }
        } catch { }
        Write-Host ""
        Write-Host "  In game: Esc > CustomLock > Music. It links by itself in a few seconds."
        Write-Host "  To turn it off: press Win+R and run:  `"$homeCmd`" /nostartup"
        Start-Sleep 6
    }
}
