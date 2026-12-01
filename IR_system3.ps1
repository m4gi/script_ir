# RaSoat_system3.ps1 - Ra soat, xu ly va chan tai nhiem sau system3_ (Worm:Win32/Tupym, "Yahoo Messengger")
# IOC theo bao cao phan tich NCS + quet tong quat cac diem tu khoi dong va bien the.
#
#   -List     : chi ra soat, KHONG thay doi gi (mac dinh)
#   -CleanUp  : xu ly toan bo dau vet + ap dung cac bien phap chan tai nhiem, roi tu kiem tra lai.
#
# Chay bang PowerShell 64-bit, Run as administrator. Nen de user bi nhiem dang dang nhap; cac user khac
# script tu nap NTUSER.DAT de quet. Cam tat ca USB / ket noi o mang lien quan truoc khi chay.
#   powershell -ExecutionPolicy Bypass -File C:\RaSoat\RaSoat_system3.ps1 -List
#   powershell -ExecutionPolicy Bypass -File C:\RaSoat\RaSoat_system3.ps1 -CleanUp

[CmdletBinding(DefaultParameterSetName = 'List')]
param(
    [Parameter(ParameterSetName = 'List')][switch]$List,
    [Parameter(ParameterSetName = 'CleanUp')][switch]$CleanUp
)
$ErrorActionPreference = 'SilentlyContinue'
$mode   = if ($CleanUp) { 'CleanUp' } else { 'List' }
$stamp  = Get-Date -Format 'yyyyMMdd_HHmmss'
$outDir = 'C:\RaSoat'
New-Item -ItemType Directory -Path $outDir -Force | Out-Null
$report     = Join-Path $outDir ("{0}_{1}_{2}.txt" -f $mode.ToLower(), $env:COMPUTERNAME, $stamp)
$quarantine = Join-Path $outDir "Quarantine\$stamp"
$lines = New-Object System.Collections.Generic.List[string]
function Add($s, $color = 'Gray') { $script:lines.Add($s); Write-Host $s -ForegroundColor $color }

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ($CleanUp -and -not $isAdmin) { Write-Host 'CleanUp can chay PowerShell bang quyen admin (Run as administrator).' -ForegroundColor Red; exit 1 }
if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
    Write-Host 'Dang chay PowerShell 32-bit - hay dung PowerShell 64-bit.' -ForegroundColor Yellow
}

# ------------------------------------------------------------------ IOC
$IOC_SHA256 = '81F741182AD4E100757C566307B71F41FF6B7C5F209CEB63582BAD69109C6F68'
$IOC_SIZE   = 762113
$wormRegex  = 'system3_|New Folder\.exe'
$c2Regex    = 'ripway\.com|0catch\.com|50webs\.com|blogdpot\.com|mydreamworld|advgoogle|balu311916'
$c2Hosts    = @('h1.ripway.com', 'advgoogle.0catch.com', 'www.mydreamworld.50webs.com', 'mydreamworld.50webs.com',
                'www.advgoogle.blogdpot.com', 'advgoogle.blogdpot.com') + (0..24 | ForEach-Object { 'www.balu{0:D3}.0catch.com' -f $_ })
$killFiles  = 'C:\god.txt', 'C:\install.txt', 'C:\disk.txt'
$driveVaccine = 'autorun.inf', 'system3_.exe', 'New Folder.exe'   # thu muc chiem cho tren goc o -> sau khong ghi file duoc
$hostsPath  = "$env:WINDIR\System32\drivers\etc\hosts"
$sysDrive   = $env:SystemDrive
$denyExecKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\RemovableStorageDevices\{53f5630d-b6bf-11d0-94f2-00a0c91efb8b}'
$wsh = New-Object -ComObject WScript.Shell

# ------------------------------------------------------------------ REGISTRY CUA MOI USER (ke ca user khong dang nhap)
$script:mounted = @(); $script:hiveNotes = @()
function Get-UserHives {
    $loaded = (Get-ChildItem Registry::HKEY_USERS).PSChildName
    $list = @()
    foreach ($p in (Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList')) {
        $sid = $p.PSChildName
        if ($sid -notmatch '^S-1-5-21-[\d-]+$') { continue }
        $path = (Get-ItemProperty -LiteralPath $p.PSPath).ProfileImagePath
        $acct = Split-Path $path -Leaf
        try { $acct = (New-Object Security.Principal.SecurityIdentifier $sid).Translate([Security.Principal.NTAccount]).Value } catch {}
        if ($loaded -contains $sid) { $list += [pscustomobject]@{ Root = "Registry::HKEY_USERS\$sid"; Name = $acct } }
        elseif ($isAdmin -and (Test-Path -LiteralPath "$path\NTUSER.DAT")) {
            $m = 'RaSoat_' + ($sid -replace '-', '_')
            & reg.exe load "HKU\$m" "$path\NTUSER.DAT" 2>$null | Out-Null
            if ($LASTEXITCODE -eq 0) { $script:mounted += $m; $list += [pscustomobject]@{ Root = "Registry::HKEY_USERS\$m"; Name = "$acct (offline)" } }
            else { $script:hiveNotes += "Khong nap duoc registry cua $acct ($path\NTUSER.DAT)" }
        }
        elseif (-not $isAdmin) { $script:hiveNotes += "Bo qua user $acct (can admin de nap registry)" }
    }
    if ($isAdmin -and (Test-Path "$sysDrive\Users\Default\NTUSER.DAT")) {
        & reg.exe load 'HKU\RaSoat_Default' "$sysDrive\Users\Default\NTUSER.DAT" 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) { $script:mounted += 'RaSoat_Default'; $list += [pscustomobject]@{ Root = 'Registry::HKEY_USERS\RaSoat_Default'; Name = 'Default profile (offline)' } }
    }
    $list
}
function Dismount-UserHives {
    $script:wsh = $null; [gc]::Collect(); [gc]::WaitForPendingFinalizers()
    foreach ($m in $script:mounted) { & reg.exe unload "HKU\$m" 2>$null | Out-Null; if ($LASTEXITCODE -ne 0) { Add "Canh bao: khong go duoc HKU\$m, khoi dong lai may se tu go." 'Yellow' } }
}

# ------------------------------------------------------------------ HAM TIEN ICH
function RegProps($key) {
    $p = Get-ItemProperty -LiteralPath $key
    if ($p) { $p.PSObject.Properties | Where-Object { $_.Name -notmatch '^PS(Path|ParentPath|ChildName|Drive|Provider)$' } }
}
function RegT($key, $name, $value = $null, $type = 'String') { [pscustomobject]@{ Key = $key; Name = $name; Value = $value; Type = $type } }
function Hit($muc, $loai, $target, $detail) { $script:f.Add([pscustomobject]@{ Muc = $muc; Loai = $loai; Target = $target; Detail = $detail }) }
function HitFile($muc, $path, $detail) {
    if ($script:seen.ContainsKey($path)) { return }
    $script:seen[$path] = 1; Hit $muc 'File' $path $detail
}
function AddHash($path) { $h = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash; if ($h -and -not $script:wormHashes.ContainsKey($h)) { $script:wormHashes[$h] = $path } }
function IsHidden($path) { (Get-Item -LiteralPath $path -Force).Attributes -match 'Hidden' }

# Nhan dien file sau: trung hash IOC / ban sao da biet, hoac BIEN THE (AutoIt + khong ky so + gia mao Microsoft / ten thu muc)
function Test-WormFile($path, [bool]$candidate) {
    $fi = Get-Item -LiteralPath $path -Force
    if (-not $fi -or $fi.PSIsContainer) { return $null }
    if ($fi.Length -eq $IOC_SIZE -or $script:wormHashes.Count -gt 1) {
        $h = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        if ($script:wormHashes.ContainsKey($h)) { return "trung hash ($($script:wormHashes[$h]))" }
    }
    if ($fi.Length -gt 20MB -or $fi.Length -lt 50KB) { return $null }
    $vi = $fi.VersionInfo
    $fakeMs = ($vi.CompanyName -match 'Microsoft') -or ($vi.OriginalFilename -match 'System32\.exe') -or ($vi.InternalName -match '^System32')
    if (-not ($fakeMs -or $candidate)) { return $null }
    if ((Get-AuthenticodeSignature -LiteralPath $path).Status -eq 'Valid') { return $null }
    $txt = [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($path))
    if ($txt -match 'AU3!EA0[56]|>>>AUTOIT SCRIPT<<<|AutoIt v3') {
        $why = @('AutoIt', 'khong ky so'); if ($fakeMs) { $why += 'gia mao Microsoft' }; if ($candidate) { $why += 'ten giong thu muc/ten sau' }
        return "BIEN THE nghi van: $($why -join ', ')"
    }
    return $null
}
function Get-CmdPath($cmd) {
    if (-not $cmd) { return $null }
    $c = [Environment]::ExpandEnvironmentVariables("$cmd").Trim()
    if ($c.StartsWith('"')) { $p = $c.Substring(1).Split('"')[0] }
    elseif ($c -match '^(.+?\.(exe|scr|com|pif|bat|cmd|vbs|js))(\s|,|$)') { $p = $matches[1] }
    else { $p = $c.Split(' ')[0] }
    if ($p -and -not [IO.Path]::IsPathRooted($p)) {
        foreach ($d in "$env:WINDIR\System32", $env:WINDIR, "$env:WINDIR\SysWOW64") { if (Test-Path -LiteralPath (Join-Path $d $p)) { return (Join-Path $d $p) } }
    }
    $p
}
# Kiem tra 1 diem tu khoi dong: lenh chua ten sau, hoac file duoc chay la sau/bien the
function Test-AutoStart($muc, $source, $cmd, $loai, $target) {
    $p = Get-CmdPath $cmd
    $reason = $null
    if ("$cmd" -match $wormRegex) { $reason = 'chua system3_/New Folder.exe' }
    elseif ("$cmd" -match $c2Regex) { $reason = 'tro toi domain C2' }
    elseif ($p -and (Test-Path -LiteralPath $p -PathType Leaf)) { $reason = Test-WormFile $p $false }
    if ($reason) {
        Hit $muc $loai $target "$source = $cmd ($reason)"
        if ($p -and (Test-Path -LiteralPath $p -PathType Leaf) -and $p -notmatch '\\(explorer|userinit|cmd)\.exe$') {
            HitFile $muc $p "$p (duoc chay boi $source)"; AddHash $p
        }
    }
}

# ------------------------------------------------------------------ RA SOAT
# Loai: *-Review = CAN XEM (khong tu dong xu ly) | Harden-* = KHUYEN NGHI (CleanUp ap dung) | con lai = NGHI NGO (CleanUp xu ly)
function Invoke-Scan([switch]$SkipWalk) {
    $script:f = New-Object System.Collections.Generic.List[object]
    $script:seen = @{}
    $script:wormHashes = @{ $IOC_SHA256 = 'IOC NCS' }
    $script:fileCount = 0
    $sw = [Diagnostics.Stopwatch]::StartNew()

    $script:drives = @(Get-CimInstance Win32_LogicalDisk | Where-Object { $_.DriveType -in 2, 3 })
    # O mang: o dang map trong phien nay + o map cua tung user + thu muc chia se tung truy cap (MountPoints2)
    $unc = @(Get-CimInstance Win32_LogicalDisk | Where-Object { $_.DriveType -eq 4 } | ForEach-Object { $_.ProviderName })
    foreach ($h in $userHives) {
        Get-ChildItem -LiteralPath "$($h.Root)\Network" | ForEach-Object { $unc += (Get-ItemProperty -LiteralPath $_.PSPath).RemotePath }
        Get-ChildItem -LiteralPath "$($h.Root)\Software\Microsoft\Windows\CurrentVersion\Explorer\MountPoints2" |
            Where-Object { $_.PSChildName -like '##*' } | ForEach-Object { $unc += ($_.PSChildName -replace '#', '\') }
    }
    $script:uncAll = @($unc | Where-Object { $_ } | Sort-Object -Unique)
    $script:uncOk  = @($script:uncAll | Where-Object { Test-Path -LiteralPath $_ })
    $roots = @($script:drives | ForEach-Object { "$($_.DeviceID)\" }) + $script:uncOk

    # 1. Tien trinh
    foreach ($pr in (Get-CimInstance Win32_Process)) {
        $reason = $null
        if ($pr.Name -match 'system3_|^New Folder\.exe$' -or $pr.CommandLine -match 'system3_') { $reason = 'ten/lenh chua system3_' }
        elseif ($pr.ExecutablePath -and $pr.ExecutablePath -notlike "$env:WINDIR\*") { $reason = Test-WormFile $pr.ExecutablePath $false }
        if ($reason) {
            $parent = Get-CimInstance Win32_Process -Filter "ProcessId=$($pr.ParentProcessId)"
            Hit 1 'Process' $pr.ProcessId "PID=$($pr.ProcessId) | $($pr.ExecutablePath) | Cmd=$($pr.CommandLine) | Cha=PID $($pr.ParentProcessId) ($($parent.Name)) | $reason"
            if ($pr.ExecutablePath) { AddHash $pr.ExecutablePath; HitFile 1 $pr.ExecutablePath "$($pr.ExecutablePath) (file cua tien trinh)" }
        }
    }

    # 2. Moi diem tu khoi dong: Run/RunOnce/Policies Run (moi user + HKLM), Winlogon, Startup, service, scheduled task
    $hklmRoots = 'HKLM:\SOFTWARE', 'HKLM:\SOFTWARE\WOW6432Node'
    $runSub = 'Microsoft\Windows\CurrentVersion\Run', 'Microsoft\Windows\CurrentVersion\RunOnce', 'Microsoft\Windows\CurrentVersion\Policies\Explorer\Run'
    $runKeys = @(); foreach ($r in $hklmRoots) { foreach ($s in $runSub) { $runKeys += "$r\$s" } }
    foreach ($h in $userHives) { foreach ($s in $runSub) { $runKeys += "$($h.Root)\Software\$s" } }
    foreach ($k in $runKeys) {
        RegProps $k | ForEach-Object {
            if ($_.Name -match 'Yahoo Messengger') { Hit 2 'RegValue' (RegT $k $_.Name) "$k : $($_.Name) = $($_.Value) (ten gia danh cua sau)" }
            else { Test-AutoStart 2 "$k : $($_.Name)" $_.Value 'RegValue' (RegT $k $_.Name) }
        }
    }
    foreach ($r in $hklmRoots) {
        $k = "$r\Microsoft\Windows NT\CurrentVersion\Winlogon"
        $shell = (Get-ItemProperty -LiteralPath $k).Shell
        if ($shell -and $shell.Trim().ToLower() -ne 'explorer.exe') {
            if ($shell -match $wormRegex) { Hit 2 'RegSet' (RegT $k 'Shell' 'explorer.exe') "$k : Shell = '$shell'" }
            else { Hit 2 'Autostart-Review' $null "$k : Shell = '$shell' (khong phai explorer.exe)" }
        }
        $ui = (Get-ItemProperty -LiteralPath $k).Userinit
        if ($ui -and ($ui.Trim().TrimEnd(',') -notmatch '^[A-Za-z]:\\Windows\\system32\\userinit\.exe$')) {
            if ($ui -match $wormRegex) { Hit 2 'RegSet' (RegT $k 'Userinit' "$env:WINDIR\system32\userinit.exe,") "$k : Userinit = '$ui'" }
            else { Hit 2 'Autostart-Review' $null "$k : Userinit = '$ui' (co them chuong trinh)" }
        }
    }
    foreach ($h in $userHives) {
        $k = "$($h.Root)\Software\Microsoft\Windows NT\CurrentVersion\Winlogon"
        $shell = (Get-ItemProperty -LiteralPath $k).Shell
        if ($shell) {
            if ($shell -match $wormRegex) { Hit 2 'RegValue' (RegT $k 'Shell') "[$($h.Name)] Winlogon Shell = '$shell'" }
            else { Hit 2 'Autostart-Review' $null "[$($h.Name)] Winlogon Shell = '$shell' (thuong khong ton tai)" }
        }
    }
    $startup = @(Get-Item "$sysDrive\Users\*\AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Startup" -Force) +
               @(Get-Item "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\StartUp" -Force)
    foreach ($sf in $startup) {
        Get-ChildItem -LiteralPath $sf.FullName -File -Force | Where-Object { $_.Name -ne 'desktop.ini' } | ForEach-Object {
            if ($_.Extension -eq '.lnk') {
                $sc = $wsh.CreateShortcut($_.FullName)
                $before = $script:f.Count
                Test-AutoStart 2 "Startup $($_.FullName)" "`"$($sc.TargetPath)`" $($sc.Arguments)" 'File' $_.FullName
                if ($script:f.Count -gt $before) { $script:seen[$_.FullName] = 1 }
            } else {
                $r = Test-WormFile $_.FullName $false
                if ($r -or $_.Name -match $wormRegex) { HitFile 2 $_.FullName "Startup: $($_.FullName) ($r)"; AddHash $_.FullName }
            }
        }
    }
    Get-CimInstance Win32_Service | ForEach-Object { Test-AutoStart 2 "Service $($_.Name)" $_.PathName 'Service-Review' $null }
    Get-ScheduledTask | ForEach-Object {
        $t = $_
        foreach ($a in $t.Actions) {
            if ($a.Execute) { Test-AutoStart 2 "Task $($t.TaskPath)$($t.TaskName)" "`"$($a.Execute)`" $($a.Arguments)" 'Task' ([pscustomobject]@{ Path = $t.TaskPath; Name = $t.TaskName }) }
        }
    }

    # 3. Lich AT kieu cu + AtTaskMaxHours
    Get-ScheduledTask | Where-Object { $_.TaskName -match '^At\d+$' } | ForEach-Object {
        Hit 3 'Task-Review' $null "$($_.TaskPath)$($_.TaskName) -> $(($_.Actions | ForEach-Object { $_.Execute }) -join ', ') (lich AT kieu cu)"
    }
    Get-ChildItem "$env:WINDIR\Tasks\*.job" -Force | ForEach-Object {
        $txt = [Text.Encoding]::Unicode.GetString([IO.File]::ReadAllBytes($_.FullName))
        if ($txt -match 'system3_') { HitFile 3 $_.FullName "$($_.FullName) (chay system3_.exe)" }
        else { Hit 3 'Job-Review' $null "$($_.FullName)" }
    }
    $schedKey = 'HKLM:\SYSTEM\CurrentControlSet\Services\Schedule'
    $atm = (Get-ItemProperty -LiteralPath $schedKey).AtTaskMaxHours
    if ($null -ne $atm -and $atm -eq 0) { Hit 3 'RegValue' (RegT $schedKey 'AtTaskMaxHours') "$schedKey : AtTaskMaxHours = 0 (mac dinh 72)" }

    # 4. Thu muc cai dat: he thong + Desktop cua moi user (ke ca Desktop chuyen o / OneDrive)
    $desk = @([Environment]::GetFolderPath('Desktop'))
    $desk += Get-Item "$sysDrive\Users\*\Desktop", "$sysDrive\Users\*\OneDrive*\Desktop" -Force | ForEach-Object { $_.FullName }
    foreach ($h in $userHives) { $v = (Get-ItemProperty -LiteralPath "$($h.Root)\Software\Microsoft\Windows\CurrentVersion\Explorer\Shell Folders").Desktop; if ($v) { $desk += $v } }
    foreach ($d in $script:drives) { if (Test-Path -LiteralPath "$($d.DeviceID)\DESKTOP") { $desk += "$($d.DeviceID)\DESKTOP" } }
    $script:desktops = @($desk | Where-Object { $_ } | Sort-Object -Unique)
    foreach ($dir in (@("$env:WINDIR", "$env:WINDIR\System32", "$env:WINDIR\SysWOW64") + $script:desktops)) {
        foreach ($n in 'system3_.exe', 'privateCam.exe') {
            $p = Join-Path $dir $n
            if (Test-Path -LiteralPath $p -PathType Leaf) { HitFile 4 $p $p; if ($n -eq 'system3_.exe') { AddHash $p } }
        }
        foreach ($n in 'autorun.ini', 'setting.ini', '_setting.ini') {
            $p = Join-Path $dir $n
            if (Test-Path -LiteralPath $p -PathType Leaf) {
                $c = (Get-Content -LiteralPath $p -Raw)
                if ((IsHidden $p) -or $c -match "system3_|$c2Regex") { HitFile 4 $p "$p (an / noi dung cua sau)" } else { Hit 4 'File-Review' $null "$p (khong an)" }
            }
        }
    }

    # 5. Goc moi o dia, USB, o mang
    foreach ($r in $roots) {
        foreach ($n in 'system3_.exe', 'New Folder.exe') {
            $p = Join-Path $r $n
            if (Test-Path -LiteralPath $p -PathType Leaf) { HitFile 5 $p $p; AddHash $p }
        }
        $inf = Join-Path $r 'autorun.inf'
        if (Test-Path -LiteralPath $inf -PathType Leaf) {
            $c = (Get-Content -LiteralPath $inf -Raw) -replace '\s+', ' '
            if ($c -match 'system3_|open|shellexecute') { HitFile 5 $inf "$inf : $c" } else { Hit 5 'Autorun-Review' $null "$inf : $c" }
        }
    }
    $script:uncAll | Where-Object { $_ -notin $script:uncOk } | ForEach-Object { Hit 5 'Share-Review' $null "Khong truy cap duoc $_ - can ra soat truc tiep tren may chu" }

    # 6. Quet toan bo o dia + o mang: ban sao theo hash, <ten thu muc>.exe, bien the AutoIt
    if (-not $SkipWalk) {
        foreach ($root in $roots) {
            $stack = New-Object System.Collections.Generic.Stack[string]; $stack.Push($root)
            while ($stack.Count -gt 0) {
                $dir = $stack.Pop()
                if ($dir -like "$outDir*") { continue }
                $dirName = [IO.Path]::GetFileName($dir.TrimEnd('\'))
                try {
                    foreach ($e in ([IO.DirectoryInfo]$dir).EnumerateFileSystemInfos()) {
                        if ($e.Attributes -band [IO.FileAttributes]::Directory) {
                            if (-not ($e.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $stack.Push($e.FullName) }
                            continue
                        }
                        $script:fileCount++
                        $n = $e.Name
                        $cand = ($dirName -and $n -ieq "$dirName.exe") -or ($n -in 'system3_.exe', 'New Folder.exe', 'privateCam.exe', 'love.scr')
                        if ($e.Length -eq $IOC_SIZE -or $cand) {
                            $r = Test-WormFile $e.FullName $cand
                            if ($r) { HitFile 6 $e.FullName "$($e.FullName) ($r)" }
                            elseif ($e.Length -eq $IOC_SIZE) { Hit 6 'Copy-Review' $null "$($e.FullName) (dung $IOC_SIZE bytes nhung khac hash)" }
                        }
                    }
                } catch { }
            }
        }
    }

    # 7. Thu muc chia se cua may nay cho phep ghi rong rai (duong lay lan)
    Get-SmbShare | Where-Object { -not $_.Special -and $_.Path } | ForEach-Object {
        $s = $_
        $wide = Get-SmbShareAccess -Name $s.Name | Where-Object { $_.AccessControlType -eq 'Allow' -and $_.AccessRight -in 'Full', 'Change' -and $_.AccountName -match 'Everyone|Authenticated Users|\\Users$|Domain Users' }
        if ($wide) { Hit 7 'Share-Review' $null "Chia se \\$env:COMPUTERNAME\$($s.Name) ($($s.Path)) cho phep ghi: $(($wide.AccountName) -join ', ') - nen han che quyen ghi" }
    }
    if ($script:uncAll.Count) { Hit 7 'Share-Review' $null "O mang/thu muc chia se lien quan (da quet neu truy cap duoc): $($script:uncAll -join '; ') - can ra soat ca may chu" }

    # 8. USB: file/thu muc bi an, shortcut nghi van
    foreach ($d in ($script:drives | Where-Object { $_.DriveType -eq 2 })) {
        Get-ChildItem "$($d.DeviceID)\" -Force | Where-Object {
            $_.Attributes -match 'Hidden' -and $_.Attributes -match 'System' -and $_.Name -notin (@('System Volume Information', '$RECYCLE.BIN') + $driveVaccine)
        } | ForEach-Object { Hit 8 'Hidden' $_.FullName "$($_.FullName) [$($_.Attributes)]" }
        Get-ChildItem "$($d.DeviceID)\*.lnk" -Force | ForEach-Object {
            $sc = $wsh.CreateShortcut($_.FullName)
            if ("$($sc.TargetPath) $($sc.Arguments)" -match 'cmd\.exe|wscript|cscript|rundll32|powershell|\.vbs|\.js') { Hit 8 'Lnk-Review' $null "$($_.FullName) -> $($sc.TargetPath) $($sc.Arguments)" }
        }
    }

    # 9. Khoa cong cu quan tri + IFEO
    foreach ($h in $userHives) {
        foreach ($pair in @(@('Policies\System', 'DisableTaskMgr'), @('Policies\System', 'DisableRegistryTools'), @('Policies\Explorer', 'NoFolderOptions'))) {
            $k = "$($h.Root)\Software\Microsoft\Windows\CurrentVersion\$($pair[0])"
            if ((Get-ItemProperty -LiteralPath $k).($pair[1]) -eq 1) { Hit 9 'RegValue' (RegT $k $pair[1]) "[$($h.Name)] $($pair[0])\$($pair[1]) = 1 (neu do GPO dat, GPO se ap lai)" }
        }
    }
    Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options' | ForEach-Object {
        $dbg = (Get-ItemProperty -LiteralPath $_.PSPath).Debugger
        if ($dbg) { Hit 9 'Ifeo-Review' $null "IFEO $($_.PSChildName) Debugger = $dbg" }
    }

    # 10. WorkgroupCrawler\Shares
    foreach ($h in $userHives) {
        $k = "$($h.Root)\Software\Microsoft\Windows\CurrentVersion\Explorer\WorkgroupCrawler\Shares"
        RegProps $k | Where-Object { "$($_.Value)" -match 'New Folder\.exe|system3_' } |
            ForEach-Object { Hit 10 'RegValue' (RegT $k $_.Name) "[$($h.Name)] Shares\$($_.Name) = $($_.Value)" }
    }

    # 11. Trang chu / tim kiem IE
    $ieKeys = @($userHives | ForEach-Object { "$($_.Root)\Software\Microsoft\Internet Explorer\Main" }) +
              'HKLM:\SOFTWARE\Microsoft\Internet Explorer\Main', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Internet Explorer\Main'
    foreach ($k in $ieKeys) {
        foreach ($n in 'Start Page', 'Search Page', 'Default_Page_URL', 'Default_Search_URL') {
            $v = (Get-ItemProperty -LiteralPath $k).$n
            if ("$v" -match $c2Regex) { Hit 11 'RegSet' (RegT $k $n 'about:blank') "$k : $n = $v" }
        }
    }

    # 12. Dau vet C2
    Get-DnsClientCache | Where-Object { $_.Entry -match $c2Regex } | Select-Object -ExpandProperty Entry -Unique |
        ForEach-Object { Hit 12 'Dns-Review' $null "May da truy van $_ - kiem tra log firewall/proxy" }

    # 13. System Restore
    $acl = Get-Acl -LiteralPath "$sysDrive\System Volume Information"
    if ($acl) {
        $extra = @($acl.Access | Where-Object { "$($_.IdentityReference)" -notmatch 'SYSTEM|Administrators|TrustedInstaller|CREATOR OWNER' })
        if ($extra.Count) { Hit 13 'Svi' @($extra | ForEach-Object { "$($_.IdentityReference)" }) "ACL System Volume Information bi them: $(($extra | ForEach-Object { "$($_.IdentityReference):$($_.FileSystemRights)" }) -join ', ')" }
    }
    if ($isAdmin -and @(Get-ComputerRestorePoint).Count -eq 0) { Hit 13 'Restore-Review' $null 'Khong co diem khoi phuc nao (bi xoa hoac System Restore dang tat)' }

    # 14. Phan mem bao ve bi go khoi dong
    if (Get-Item "$env:ProgramFiles\Bkav*", "${env:ProgramFiles(x86)}\Bkav*") {
        $bk = @(RegProps 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run') + @(RegProps 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run') | Where-Object { $_.Name -match 'Bkav' }
        if (-not $bk) { Hit 14 'Av-Review' $null 'May co Bkav nhung khong thay muc tu khoi dong cua Bkav (sau co the da xoa BkavFw) - cai lai/sua Bkav' }
    }

    # 15. Chan tai nhiem (KHUYEN NGHI - CleanUp se ap dung)
    $missing = @($killFiles | Where-Object { -not (Test-Path -LiteralPath $_) })
    if ($missing.Count) { Hit 15 'Harden-Vaccine' $missing "Chua co file cong tac tat: $($missing -join ', ')" }
    foreach ($d in ($script:drives | Where-Object { $_.DeviceID -ne $sysDrive })) {
        $need = @($driveVaccine | Where-Object { -not (Test-Path -LiteralPath "$($d.DeviceID)\$_" -PathType Container) })
        if ($need.Count) { Hit 15 'Harden-DriveVaccine' "$($d.DeviceID)\" "O $($d.DeviceID) chua co thu muc chiem cho: $($need -join ', ')" }
    }
    $hostsTxt = Get-Content -LiteralPath $hostsPath -Raw
    $unblocked = @($c2Hosts | Where-Object { $hostsTxt -notmatch ('(?m)^\s*0\.0\.0\.0\s+' + [regex]::Escape($_) + '\s*$') })
    if ($unblocked.Count) { Hit 15 'Harden-Hosts' $unblocked "Chua chan $($unblocked.Count) domain C2 trong hosts" }
    $pe = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer'
    if ((Get-ItemProperty $pe).NoDriveTypeAutoRun -ne 255) { Hit 15 'Harden-Reg' (RegT $pe 'NoDriveTypeAutoRun' 255 'DWord') 'AutoPlay chua tat cho moi o' }
    if ((Get-ItemProperty $pe).NoAutorun -ne 1) { Hit 15 'Harden-Reg' (RegT $pe 'NoAutorun' 1 'DWord') 'Chua tat autorun.inf (NoAutorun)' }
    if ((Get-ItemProperty $denyExecKey).Deny_Execute -ne 1) { Hit 15 'Harden-Reg' (RegT $denyExecKey 'Deny_Execute' 1 'DWord') 'USB van cho phep chay file .exe' }
    foreach ($h in $userHives) {
        $k = "$($h.Root)\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"
        if ((Get-ItemProperty -LiteralPath $k).HideFileExt -ne 0) { Hit 15 'Harden-Reg' (RegT $k 'HideFileExt' 0 'DWord') "[$($h.Name)] Dang an duoi file (sau gia dang thu muc nho dieu nay)" }
    }

    # 16. Defender
    $mp = Get-MpComputerStatus
    if ($mp) {
        if (-not $mp.RealTimeProtectionEnabled) { Hit 16 'Defender-Review' $null 'Real-time protection dang TAT (hoac dang dung antivirus khac)' }
        if ($mp.AntivirusSignatureAge -gt 3) { Hit 16 'Harden-Defender' $null "Mau nhan dien cu $($mp.AntivirusSignatureAge) ngay" }
    }

    $sw.Stop(); $script:scanTime = $sw.Elapsed
    return $script:f
}

function Show-Scan($f, $title) {
    Add ''
    Add "=== $title ===" 'Cyan'
    Add "Registry user: $(($userHives.Name) -join ', ')"
    $script:hiveNotes | ForEach-Object { Add "  ! $_" 'Yellow' }
    Add "O dia: $(($script:drives.DeviceID) -join ' ') | O mang: $(if ($script:uncOk) { $script:uncOk -join ' ' } else { '(khong)' })"
    Add "Desktop: $($script:desktops -join '; ')"
    Add "So file da duyet: $($script:fileCount) | Thoi gian: $([math]::Floor($script:scanTime.TotalMinutes)) phut $($script:scanTime.Seconds) giay"
    $titles = @{
        1 = 'Tien trinh sau dang chay'; 2 = 'Diem tu khoi dong (Run, RunOnce, Winlogon, Startup, service, scheduled task)'
        3 = 'Lich AT 9h00 / At*.job / AtTaskMaxHours'; 4 = 'File cai dat trong thu muc he thong va Desktop'
        5 = 'Goc o dia, USB, o mang: system3_.exe / New Folder.exe / autorun.inf'; 6 = 'Ban sao & bien the tren toan bo o dia (hash, <ten thu muc>.exe, AutoIt)'
        7 = 'Thu muc chia se / o mang (duong lay lan)'; 8 = 'USB: file bi an, shortcut nghi van'
        9 = 'Khoa Task Manager / Regedit / Folder Options, IFEO'; 10 = 'WorkgroupCrawler\Shares'
        11 = 'Trang chu / tim kiem IE'; 12 = 'Dau vet ket noi may chu C2'; 13 = 'System Restore'
        14 = 'Phan mem bao ve bi go khoi dong (Bkav)'; 15 = 'Chan tai nhiem'; 16 = 'Windows Defender'
    }
    $bad = 0; $review = 0; $harden = 0
    foreach ($m in 1..16) {
        $hits = @($f | Where-Object { $_.Muc -eq $m })
        $act  = @($hits | Where-Object { $_.Loai -notlike '*-Review' -and $_.Loai -notlike 'Harden-*' })
        $rev  = @($hits | Where-Object { $_.Loai -like '*-Review' })
        if ($act.Count)      { $bad++;    Add ("[NGHI NGO]    {0,2}. {1}" -f $m, $titles[$m]) 'Red' }
        elseif ($rev.Count)  { $review++; Add ("[CAN XEM]     {0,2}. {1}" -f $m, $titles[$m]) 'Yellow' }
        elseif ($hits.Count) { $harden++; Add ("[KHUYEN NGHI] {0,2}. {1}" -f $m, $titles[$m]) 'DarkYellow' }
        else                 {            Add ("[OK]          {0,2}. {1}" -f $m, $titles[$m]) 'Green' }
        $hits | ForEach-Object { Add "                -> $($_.Detail)" }
    }
    $mp = Get-MpComputerStatus
    if ($mp) {
        Add ''
        Add "--- Defender: RealTime=$($mp.RealTimeProtectionEnabled) | Signature=$($mp.AntivirusSignatureLastUpdated) | FullScan cuoi=$($mp.FullScanEndTime)"
        Get-MpThreatDetection | Sort-Object InitialDetectionTime -Descending | Select-Object -First 10 | ForEach-Object {
            Add "    $($_.InitialDetectionTime) | $((Get-MpThreat -ThreatID $_.ThreatID).ThreatName) | Action=$($_.ActionSuccess) | $($_.Resources -join '; ')"
        }
    }
    Add ''
    Add "KET LUAN: $bad muc NGHI NGO, $review muc CAN XEM, $harden muc KHUYEN NGHI." $(if ($bad) { 'Red' } elseif ($review) { 'Yellow' } else { 'Green' })
}

# ------------------------------------------------------------------ XU LY
function Move-ToQuarantine($path) {
    $item = Get-Item -LiteralPath $path -Force
    if (-not $item) { return $true }
    $item.Attributes = 'Normal'
    New-Item -ItemType Directory -Path $quarantine -Force | Out-Null
    $dest = Join-Path $quarantine (($path -replace '[:\\ $]', '_').TrimStart('_') + '.vir')
    Move-Item -LiteralPath $path -Destination $dest -Force
    return -not (Test-Path -LiteralPath $path)
}
function Set-Reg($t) {
    if (-not (Test-Path -LiteralPath $t.Key)) { New-Item -Path $t.Key -Force | Out-Null }
    New-ItemProperty -LiteralPath $t.Key -Name $t.Name -Value $t.Value -PropertyType $t.Type -Force | Out-Null
    return ("$((Get-ItemProperty -LiteralPath $t.Key).($t.Name))" -eq "$($t.Value)")
}
function Result($ok, $msg) { if ($ok) { Add "  [DA XU LY] $msg" 'Green' } else { Add "  [LOI]      $msg" 'Red' } }

function Invoke-CleanUp($f) {
    Add ''
    Add '=== XU LY ===' 'Cyan'
    $todo = @($f | Where-Object { $_.Loai -notlike '*-Review' })

    # 0. Cong tac tat truoc: ban sao nao con khoi dong se tu thoat, khong cai dat/lay lan
    foreach ($p in $killFiles) {
        if (-not (Test-Path -LiteralPath $p)) {
            Set-Content -LiteralPath $p -Value 'RaSoat system3_ - KHONG XOA FILE NAY (chan sau tai nhiem)'
            Set-ItemProperty -LiteralPath $p -Name IsReadOnly -Value $true
            Result (Test-Path -LiteralPath $p) "Tao cong tac tat $p"
        }
    }
    # 1. Dung tien trinh
    foreach ($h in ($todo | Where-Object Loai -eq 'Process')) {
        Stop-Process -Id $h.Target -Force; Start-Sleep -Milliseconds 500
        Result (-not (Get-Process -Id $h.Target)) "Terminate PID $($h.Target)"
    }
    Start-Sleep -Seconds 3
    $respawn = Get-CimInstance Win32_Process | Where-Object { $_.Name -match 'system3_|^New Folder\.exe$' }
    if ($respawn) { Add "  [CANH BAO] Tien trinh tu khoi dong lai (PID $(($respawn.ProcessId) -join ', ')) - xu ly trong Safe Mode" 'Red' }
    # 2. Registry
    foreach ($h in ($todo | Where-Object Loai -eq 'RegValue')) {
        Remove-ItemProperty -LiteralPath $h.Target.Key -Name $h.Target.Name -Force
        Result ($null -eq (Get-ItemProperty -LiteralPath $h.Target.Key).($h.Target.Name)) "Xoa $($h.Target.Key) : $($h.Target.Name)"
    }
    foreach ($h in ($todo | Where-Object Loai -eq 'RegSet')) { Result (Set-Reg $h.Target) "Dat $($h.Target.Key) : $($h.Target.Name) = $($h.Target.Value)" }
    # 3. Scheduled task
    foreach ($h in ($todo | Where-Object Loai -eq 'Task') | Sort-Object { "$($_.Target.Path)$($_.Target.Name)" } -Unique) {
        Unregister-ScheduledTask -TaskName $h.Target.Name -TaskPath $h.Target.Path -Confirm:$false
        Result (-not (Get-ScheduledTask -TaskName $h.Target.Name -TaskPath $h.Target.Path)) "Xoa scheduled task $($h.Target.Path)$($h.Target.Name)"
    }
    # 4. Cach ly file
    foreach ($h in ($todo | Where-Object Loai -eq 'File')) { Result (Move-ToQuarantine $h.Target) "Cach ly $($h.Target)" }
    # 5. Hien lai file tren USB
    foreach ($h in ($todo | Where-Object Loai -eq 'Hidden')) {
        $i = Get-Item -LiteralPath $h.Target -Force
        $i.Attributes = $i.Attributes -band -bnot ([IO.FileAttributes]::Hidden -bor [IO.FileAttributes]::System)
        Result (-not ((Get-Item -LiteralPath $h.Target -Force).Attributes -match 'Hidden')) "Hien lai $($h.Target)"
    }
    # 6. Go quyen sau cap tren System Volume Information
    foreach ($h in ($todo | Where-Object Loai -eq 'Svi')) {
        foreach ($id in $h.Target) { & icacls.exe "$sysDrive\System Volume Information" /remove:g "$id" 2>$null | Out-Null; Result ($LASTEXITCODE -eq 0) "Go quyen $id tren System Volume Information" }
    }
    # 7. Chan tai nhiem
    foreach ($h in ($todo | Where-Object Loai -eq 'Harden-DriveVaccine')) {
        foreach ($n in $driveVaccine) {
            $p = Join-Path $h.Target $n
            if (Test-Path -LiteralPath $p -PathType Leaf) { Move-ToQuarantine $p | Out-Null }
            if (-not (Test-Path -LiteralPath $p)) { New-Item -ItemType Directory -Path $p -Force | Out-Null; & attrib.exe +r +s +h "$p" 2>$null }
        }
        Result (@($driveVaccine | Where-Object { Test-Path -LiteralPath (Join-Path $h.Target $_) -PathType Container }).Count -eq $driveVaccine.Count) "Tao thu muc chiem cho autorun.inf / system3_.exe / New Folder.exe tren $($h.Target)"
    }
    $hb = $todo | Where-Object Loai -eq 'Harden-Hosts'
    if ($hb) {
        $add = @('', "# RaSoat $stamp - chan may chu C2 sau system3_") + @($hb.Target | ForEach-Object { "0.0.0.0 $_" })
        Add-Content -LiteralPath $hostsPath -Value $add -Encoding ASCII
        Clear-DnsClientCache
        Result ((Get-Content -LiteralPath $hostsPath -Raw) -match 'h1\.ripway\.com') "Chan $(@($hb.Target).Count) domain C2 trong hosts"
    }
    foreach ($h in ($todo | Where-Object Loai -eq 'Harden-Reg')) { Result (Set-Reg $h.Target) "Dat $($h.Target.Key) : $($h.Target.Name) = $($h.Target.Value)" }
    # 8. Defender: cap nhat mau + quet nhanh
    if (Get-MpComputerStatus) {
        Update-MpSignature; Result ((Get-MpComputerStatus).AntivirusSignatureAge -le 1) 'Cap nhat mau nhan dien Defender'
        Add '  Dang quet nhanh bang Defender (vai phut)...'
        Start-MpScan -ScanType QuickScan; Result $true 'Quet nhanh Defender xong (xem lich su phat hien o phan kiem tra lai)'
    }
    if (Test-Path $quarantine) { Add "  File cach ly (doi duoi .vir, khong chay duoc): $quarantine" }
    $script:cleaned = @($todo | Where-Object Loai -eq 'File' | ForEach-Object { $_.Target })
}

# ------------------------------------------------------------------ MAIN
try {
    Add "=== RA SOAT SAU system3_ (Worm:Win32/Tupym) | Che do: $mode | May: $env:COMPUTERNAME | User: $env:USERNAME | Admin: $isAdmin | $(Get-Date) ===" 'Cyan'
    Add 'Dang quet toan bo o dia va o mang (co the mat 10-30 phut tuy dung luong)...'
    $userHives = @(Get-UserHives)
    $findings = Invoke-Scan
    Show-Scan $findings 'KET QUA RA SOAT'

    if ($CleanUp) {
        Invoke-CleanUp $findings
        $after = Invoke-Scan -SkipWalk
        Show-Scan $after 'KIEM TRA LAI SAU XU LY (khong quet lai toan o; xem danh sach file ben duoi)'
        $left = @($script:cleaned | Where-Object { Test-Path -LiteralPath $_ })
        if ($left.Count) { Add "File chua xu ly duoc: $($left -join '; ')" 'Red' } else { Add "Tat ca $($script:cleaned.Count) file da duoc cach ly." 'Green' }
        Add ''
        Add 'Buoc tiep theo: (1) khoi dong lai may; (2) chay lai -List (quet toan o) - ket luan phai la 0 NGHI NGO;' 'Cyan'
        Add '(3) chay -List / -CleanUp tren MOI may dung chung USB, o mang; (4) cam tung USB vao may sach da CleanUp de don; (5) quet Defender Offline.' 'Cyan'
        Add "Bo chan chay .exe tu USB neu can: reg delete `"HKLM\SOFTWARE\Policies\Microsoft\Windows\RemovableStorageDevices\{53f5630d-b6bf-11d0-94f2-00a0c91efb8b}`" /v Deny_Execute /f" 'DarkGray'
    }
}
finally {
    Dismount-UserHives
    $lines | Out-File -FilePath $report -Encoding utf8
    Write-Host "`nDa luu bao cao: $report" -ForegroundColor Green
}
