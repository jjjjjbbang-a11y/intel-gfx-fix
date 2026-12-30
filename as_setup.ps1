param([switch]$Test, [string]$Screenshot, [string]$Server, [switch]$AfterReboot, [switch]$Web, [switch]$Offline)
# AS 조치: 코어 격리(메모리 무결성) 끄기 + 인텔 7~10세대 그래픽 드라이버 새로 설치(클린)
# 실행은 같은 폴더의 AS실행.exe 더블클릭. -Test 는 아무것도 바꾸지 않고 화면만 시험.
# 웹(-Web): 인텔 공식 사이트에서 설치 파일을 받아 지문(SHA-256)·인텔 서명 확인 후 설치 → 30초 뒤 자동 재부팅 → 결과 창
# 케이블(-Web -Offline): KEY2가 USB로 넣어 준 인텔 원본 exe 를 씀. 인터넷에서 받지 않는 것만 빼고 -Web 과 같음
#   시작: Win+R → powershell "[Net.ServicePointManager]::SecurityProtocol=3072;iex(irm <gfx.ps1 주소>)"
# 원격(-Server 주소:포트): 원격서버에서 드라이버를 받아 바로 시작 → 끝나면 30초 뒤 자동 재부팅
#   → 재부팅 후 로그인하면 결과 확인 창(-AfterReboot, 예약 작업 1회) + 기록을 서버로 보냄
$ErrorActionPreference = 'Stop'
$Here   = Split-Path -Parent $MyInvocation.MyCommand.Path
$Zip    = Join-Path $Here 'driver_101.2145.zip'
$DrvVer = '31.0.101.2145'
$ZipHash = 'FF8C6B8624EB9FBA0DACADEB5CB7C025D48EF28714EC49E1683C841068CDACB9'   # 위 zip의 SHA-256. 드라이버를 새 버전으로 바꾸면 같이 바꿀 것
$Temp   = Join-Path $env:TEMP 'IntelGfx_AS'
$HvciKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity'
$Remote = [bool]$Server -or $Web
if ($Server) { $Zip = Join-Path $Here 'driver.zip' }
$WebUrl  = 'https://downloadmirror.intel.com/929187/gfx_win_101.2145.exe'
$WebHash = '304743EB2508CCB23A57F1AEC28A7A2D72E9F9FC19452390EA6A7A836FB141AA'
if ($Web) { $Zip = Join-Path $Here 'gfx_win_101.2145.exe' }
$DlUrl = $(if ($Web) { $WebUrl } else { "http://$Server/f/driver.zip" })
$TaskName  = 'IntelGfxAS_Done'
$StateFile = Join-Path $Here 'state.json'
# 퍼센트 구간: 코어 격리 0~hv, 받기 hv~dl, 압축 풀기 dl~ex, 설치 ex~95
if ($Web) { $P = @{ hv = 3; dl = 30; ex = 30 } } elseif ($Remote) { $P = @{ hv = 3; dl = 20; ex = 35 } } else { $P = @{ hv = 5; dl = 5; ex = 30 } }

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()

# ---------- 관리자 권한으로 다시 실행 ----------
$me = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
$isAdmin = $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin -and -not $Test) {
    $more = ''; if ($Server) { $more += " -Server $Server" }; if ($Web) { $more += ' -Web' }; if ($AfterReboot) { $more += ' -AfterReboot' }
    try { Start-Process powershell.exe -Verb RunAs -WindowStyle Hidden -ArgumentList "-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`"$more" }
    catch { [void][Windows.Forms.MessageBox]::Show("관리자 권한이 필요해요.`r`n다시 실행하고 '예'를 눌러 주세요.", 'AS 조치', 'OK', 'Warning') }
    exit
}

# ---------- 상태 확인 ----------
function Get-Hvci {
    $en = $null; $locked = $null; $pol = $null; $run = $false
    try { $p = Get-ItemProperty $HvciKey -ErrorAction Stop; $en = $p.Enabled; $locked = $p.Locked } catch {}
    try { $pol = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeviceGuard' -ErrorAction Stop).HypervisorEnforcedCodeIntegrity } catch {}
    try {
        $dg = Get-CimInstance -Namespace 'root\Microsoft\Windows\DeviceGuard' -ClassName Win32_DeviceGuard -ErrorAction Stop
        $run = @($dg.SecurityServicesRunning) -contains 2
    } catch {}
    [pscustomobject]@{ Enabled = ($en -eq 1); Running = $run; Locked = ($locked -eq 1); Policy = $pol }
}
function Get-HvciText($h) {
    if ($h.Running -and -not $h.Enabled) { return '꺼짐으로 설정됨 (재부팅하면 꺼져요)' }
    if ($h.Running) { return '켜짐' }
    if ($h.Enabled) { return '켜짐으로 설정됨 (재부팅 후 켜짐)' }
    return '꺼짐'
}
function Get-Gpus { @(Get-CimInstance Win32_VideoController | ForEach-Object { [pscustomobject]@{ Name = $_.Name; Ver = $_.DriverVersion } }) }

# ---------- 기록 ----------
$Stamp = Get-Date -Format 'yyyyMMdd_HHmm'
$LogDir = Join-Path $Here '기록'
if ($Test) { $LogDir = Join-Path $env:TEMP 'AS조치_시험기록' }
# 깃허브 웹 버전(-Web, 케이블 아님)은 업체 기기에 기록 파일을 남기지 않음 (2026-12-30 사용자 결정). 케이블은 기록서버.txt 가 같이 옴
$NoLog = $Web -and -not $Offline -and -not (Test-Path -LiteralPath (Join-Path $Here '기록서버.txt'))
if (-not $NoLog) { try { New-Item -ItemType Directory -Force $LogDir | Out-Null; [IO.File]::WriteAllText((Join-Path $LogDir '.w'), 'x'); Remove-Item (Join-Path $LogDir '.w') -Force }
catch { $LogDir = Join-Path ([Environment]::GetFolderPath('Desktop')) 'AS조치_기록'; New-Item -ItemType Directory -Force $LogDir | Out-Null } }
$ResultFile = Join-Path $LogDir "결과_$($env:COMPUTERNAME)_$Stamp.txt"
$IntelLog   = Join-Path $LogDir "IntelGFX_$($env:COMPUTERNAME)_$Stamp.log"
$script:Lines = New-Object Collections.Generic.List[string]

# 케이블(KEY2)로 왔을 때: 폰 폴더의 기록서버.txt 에 적힌 곳으로도 기록을 보냄 (없으면 안 보냄)
$LogServer = $Server
if (-not $LogServer) { try { $LogServer = ([IO.File]::ReadAllText((Join-Path $Here '기록서버.txt'))).Trim() } catch { } }
if ($LogServer -notmatch '^[\w.\-]+(:\d+)?$') { $LogServer = '' }

# 기록을 서버(원격서버 POST /log)로 보냄. 첫 줄은 머리(JSON)
function Send-NetLog([string]$Suffix, [string]$Text) {
    if (-not $LogServer) { return $false }
    $hdr = @{ app = 'IntelGfxAS'; pc = $env:COMPUTERNAME; suffix = $Suffix; demo = [bool]$Test } | ConvertTo-Json -Compress
    $body = [Text.Encoding]::UTF8.GetBytes($hdr + "`n" + $Text)
    for ($i = 0; $i -lt $(if ($Server) { 3 } else { 1 }); $i++) {
        try { Invoke-WebRequest "http://$LogServer/log" -Method Post -Body $body -ContentType 'text/plain; charset=utf-8' -UseBasicParsing -TimeoutSec $(if ($Server) { 20 } else { 6 }) | Out-Null; return $true }
        catch { Start-Sleep -Seconds 2 }
    }
    return $false
}

# ── 드라이버 설치 문제 진단 (2026-12-30, 업데이트도구 QuickUpdate.ps1 과 인텔그래픽AS as_setup.ps1 이 같은 코드) ──
# 인터넷(또는 사무실 서버) 시각과 이 기기 시계의 차이(분). 확인 못 하면 $null
function Get-ClockGap([string[]]$Urls) {
    foreach ($u in $Urls) {
        $res = $null
        try {
            $req = [Net.HttpWebRequest]::Create($u); $req.Timeout = 5000; $req.Proxy = $null
            $res = $req.GetResponse()
            $real = [DateTime]::Parse($res.Headers['Date'], [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]'AdjustToUniversal, AssumeUniversal')
            return [Math]::Round(($real - [DateTime]::UtcNow).TotalMinutes, 1)
        } catch { } finally { if ($res) { $res.Close() } }
    }
    return $null
}
# 드라이버 묶음의 서명(.cat)이 이 기기에서 확인되는지. 안 되는 것만 돌려줌
function Get-BadCatalog([string]$Dir) {
    @(Get-ChildItem -LiteralPath $Dir -Recurse -Filter *.cat -ErrorAction SilentlyContinue | ForEach-Object {
        $s = Get-AuthenticodeSignature -LiteralPath $_.FullName
        if ($s.Status -ne 'Valid') { "$($_.Name) ($($s.Status))" }
    })
}
# 윈도우 드라이버 설치 기록(setupapi.dev.log)에서 $From 뒤에 생긴 실패만 뽑음. $All 이 아니면 서명 관련 실패만
$DevLog = "$env:SystemRoot\INF\setupapi.dev.log"
function Get-DevLogPos { try { [long](Get-Item -LiteralPath $DevLog -ErrorAction Stop).Length } catch { [long]0 } }
function Get-DriverError([long]$From, [bool]$All) {
    $out = New-Object Collections.Generic.List[string]
    $fs = $null
    try {
        $fs = New-Object IO.FileStream $DevLog, 'Open', 'Read', 'ReadWrite, Delete'
        if ($From -gt $fs.Length) { $From = 0 }                                   # 기록 파일이 새로 바뀐 경우
        $From = [Math]::Max($From, $fs.Length - 20MB)
        [void]$fs.Seek($From, 'Begin')
        $rd = New-Object IO.StreamReader $fs
        $sec = New-Object Collections.Generic.List[string]; $fail = $false
        while ($true) {
            $line = $rd.ReadLine()
            if ($null -eq $line -or $line -match '^>>>\s+\[') {
                if ($fail -and ($All -or ($sec -join "`n") -match '0x800b|0x80096|0xe000024|\bsig:')) { $out.AddRange($sec) }
                if ($null -eq $line -or $out.Count -gt 150) { break }
                $sec.Clear(); $sec.Add($line); $fail = $false
            }
            elseif ($line -match '^!') { if ($sec.Count -lt 40) { $sec.Add($line) }; if ($line -match '^!!!') { $fail = $true } }
            elseif ($line -match '^>>>\s+Section start') { $sec.Add($line) }
            elseif ($line -match '^<<<\s+\[Exit status: FAILURE') { $sec.Add($line); $fail = $true }
        }
    } catch { $out.Add("(드라이버 설치 기록을 못 읽음: $($_.Exception.Message))") } finally { if ($fs) { $fs.Dispose() } }
    return , @($out | Select-Object -First 150)
}
# ---------- 아이워크 버튼 설정 (2026-12-30, 업데이트도구 QuickUpdate.ps1 과 같은 값) ----------
# 설정 > 전원 및 배터리 > 덮개, 전원, 절전 단추 컨트롤: 전원·절전 단추 = 디스플레이 끄기(4), 덮개 = 아무 것도 하지 않음(0)
# 아이워크만. 케이블(-Offline)은 폰의 iWork20 폴더로 온 것이라 모델 이름이 비어 있어도 아이워크로 봄
function Test-Iwork {
    if ($Offline) { return $true }
    try {
        $cs = Get-CimInstance Win32_ComputerSystem
        $m = @($cs.Manufacturer, $cs.Model, $cs.SystemFamily, $cs.SystemSKUNumber, (Get-CimInstance Win32_BaseBoard).Product) -join ' / '
        return ($m -match '(?<![A-Za-z0-9])IWORK')
    } catch { return $false }
}
# 바꾼 뒤 다시 읽어서 확인하고, 안 바뀐 항목 이름을 돌려줌 (빈 목록이면 성공)
function Set-ButtonAction([string]$Scheme = 'SCHEME_CURRENT') {
    $ErrorActionPreference = 'Continue'
    $bad = @()
    foreach ($b in @(@('전원 단추', 'PBUTTONACTION', 4), @('절전 단추', 'SBUTTONACTION', 4), @('덮개', 'LIDACTION', 0))) {
        & powercfg.exe /setacvalueindex $Scheme SUB_BUTTONS $b[1] $b[2] 2>$null | Out-Null
        & powercfg.exe /setdcvalueindex $Scheme SUB_BUTTONS $b[1] $b[2] 2>$null | Out-Null
        $hex = @([regex]::Matches(((& powercfg.exe /qh $Scheme SUB_BUTTONS $b[1] 2>$null) -join "`n"), '0x([0-9a-fA-F]{8})') | ForEach-Object { [Convert]::ToInt32($_.Groups[1].Value, 16) })
        if ($hex.Count -lt 2 -or $hex[-2] -ne $b[2] -or $hex[-1] -ne $b[2]) { $bad += $b[0] }
    }
    if ($Scheme -eq 'SCHEME_CURRENT') { & powercfg.exe /setactive SCHEME_CURRENT 2>$null | Out-Null }
    return , $bad
}

# ---------- 재부팅 후 결과 확인 창 (예약 작업이 로그인 때 1번 실행) ----------
# ---------- 그래픽 드라이버 직접 지정 (재부팅 후) ----------
# 장치 관리자 > 드라이버 업데이트 > '목록에서 직접 선택'과 같은 효과: 저장소에 있는 2145 inf를 인텔 그래픽 장치에 강제로 지정
function Set-IntelDriverForce {
    $r = [pscustomobject]@{ Done = $false; Reboot = $false; Msg = '' }
    try {
        $dev = @(Get-CimInstance Win32_PnPEntity -Filter "PNPClass='Display'" | Where-Object { $_.PNPDeviceID -match 'VEN_8086' }) | Select-Object -First 1
        if (-not $dev) { $r.Msg = '인텔 그래픽 장치를 못 찾음'; return $r }
        $devId = [regex]::Match([string]$dev.PNPDeviceID, 'DEV_[0-9A-Fa-f]{4}').Value
        $inf = @(Get-ChildItem "$env:SystemRoot\INF\oem*.inf" -ErrorAction SilentlyContinue | Where-Object {
            $c = ''; try { $c = [IO.File]::ReadAllText($_.FullName) } catch {}
            $c -match '(?im)^\s*Class\s*=\s*Display\b' -and $c -match ('(?im)^\s*DriverVer\s*=.*' + [regex]::Escape($DrvVer)) -and (-not $devId -or $c -match $devId)
        } | Sort-Object LastWriteTime -Descending) | Select-Object -First 1
        if (-not $inf) { $r.Msg = "드라이버 저장소에 $DrvVer 없음"; return $r }
        if (-not ('ASFix.NewDev' -as [type])) {
            Add-Type -Namespace ASFix -Name NewDev -MemberDefinition '[DllImport("newdev.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern bool UpdateDriverForPlugAndPlayDevicesW(IntPtr hwnd, string hardwareId, string fullInfPath, uint flags, out bool rebootRequired);'
        }
        $ids = @(@($dev.HardwareID) | Where-Object { $_ } | Sort-Object Length)
        $err = 0
        foreach ($hw in $ids) {
            $rb = $false
            if ([ASFix.NewDev]::UpdateDriverForPlugAndPlayDevicesW([IntPtr]::Zero, $hw, $inf.FullName, 1, [ref]$rb)) {
                $r.Done = $true; $r.Reboot = $rb; $r.Msg = "$($inf.Name) 지정 완료"; return $r
            }
            $err = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
        }
        $r.Msg = "지정 실패 (오류 $err, $($inf.Name))"
    } catch { $r.Msg = "지정 실패: $($_.Exception.Message)" }
    return $r
}

if ($AfterReboot) {
    if (-not $Test) {
        try { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop } catch {}
        Start-Sleep -Seconds 5
    }
    # 그래픽 드라이버를 장치 관리자에서 직접 고른 것처럼 다시 지정 (화면이 잠깐 깜박일 수 있음)
    $fx = $null
    if (-not $Test) {
        $wf = New-Object Windows.Forms.Form
        $wf.Text = 'AS 조치'; $wf.ClientSize = New-Object Drawing.Size(460, 110); $wf.FormBorderStyle = 'FixedSingle'; $wf.ControlBox = $false
        $wf.StartPosition = 'CenterScreen'; $wf.TopMost = $true; $wf.BackColor = [Drawing.Color]::White
        $wl = New-Object Windows.Forms.Label; $wl.Dock = 'Fill'; $wl.TextAlign = 'MiddleCenter'; $wl.Font = New-Object Drawing.Font('맑은 고딕', 12)
        $wl.Text = "그래픽 드라이버 지정 중... (1~2분)`r`n화면이 잠깐 깜박일 수 있어요"; $wf.Controls.Add($wl)
        $wf.Show(); $wf.Refresh(); [Windows.Forms.Application]::DoEvents()
        $devPos = Get-DevLogPos
        $fx = Set-IntelDriverForce
        $fxErr = $(if (-not $fx.Done) { Get-DriverError $devPos $true })
        $wf.Close(); $wf.Dispose()
        Start-Sleep -Seconds 3
    }
    $st = $null; try { $st = Get-Content $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json } catch {}
    if ($st -and $st.Server -and -not $Server) { $Server = [string]$st.Server }
    $h = Get-Hvci
    $gpus = Get-Gpus
    $drvOk = [bool](@($gpus) | Where-Object { $_.Name -match 'Intel' -and $_.Ver -eq $DrvVer })
    $hvOk = -not $h.Running
    # 아이워크: 재부팅 전에 넣은 버튼 설정을 다시 넣고 확인
    $btn = $null
    if ((Test-Iwork) -or ($st -and $st.Iwork)) { $btn = @(); if (-not $Test) { $btn = Set-ButtonAction } }
    $ok = $drvOk -and $hvOk -and ($null -eq $btn -or -not $btn.Count)
    $gtxt = (@($gpus) | ForEach-Object { "$($_.Name) ($($_.Ver))" }) -join ', '
    $l1 = if ($hvOk) { '코어 격리(메모리 무결성): 꺼짐  ✔' } else { "코어 격리(메모리 무결성): $(Get-HvciText $h)  ✘ (안 꺼짐)" }
    $l2 = if ($drvOk) { "인텔 그래픽 드라이버: $DrvVer  ✔" } else { "인텔 그래픽 드라이버: $DrvVer 아님  ✘" }
    $body = "$l1`r`n$l2"
    if ($null -ne $btn) { $body += $(if ($btn.Count) { "`r`n버튼 설정: 안 바뀜 ($($btn -join ', '))  ✘" } else { "`r`n버튼 설정: 전원·절전 = 디스플레이 끄기, 덮개 = 안 함  ✔" }) }
    $body += "`r`n`r`n그래픽: $gtxt"
    if ($fx) { $body += "`r`n드라이버 직접 지정: $($fx.Msg)"; if ($fx.Reboot) { $body += " (재부팅하면 마무리)" } }
    if ($h.Locked -and -not $hvOk) { $body += "`r`n(UEFI 잠금이 걸려 있어 BIOS에서 끄거나 업체 확인 필요)" }
    $txt = "AS 조치 재부팅 후 확인 ($((Get-Date).ToString('yyyy-MM-dd HH:mm'))) PC: $($env:COMPUTERNAME)`r`n$body"
    if ($fxErr) { $txt += "`r`n`r`n--- 윈도우 드라이버 설치 기록 (직접 지정 실패) ---`r`n" + ($fxErr -join "`r`n") }
    if ($st -and $st.Log) { $txt += "`r`n`r`n--- 재부팅 전 작업 기록 ---`r`n" + [string]$st.Log }
    if (-not $NoLog) { try { [IO.File]::WriteAllText((Join-Path $LogDir "확인_$($env:COMPUTERNAME)_$Stamp.txt"), $txt, (New-Object Text.UTF8Encoding($true))) } catch {} }
    $sent = Send-NetLog $(if ($ok) { '_완료' } else { '_확인필요' }) $txt
    $inPD = $Here -like (Join-Path $env:ProgramData '*')

    $f = New-Object Windows.Forms.Form
    $f.Text = 'AS 조치 결과'; $f.ClientSize = New-Object Drawing.Size(560, 356); $f.FormBorderStyle = 'FixedSingle'; $f.MaximizeBox = $false
    $f.StartPosition = 'CenterScreen'; $f.TopMost = $true; $f.BackColor = [Drawing.Color]::White
    $t = New-Object Windows.Forms.Label; $t.Location = New-Object Drawing.Point(24, 20); $t.Size = New-Object Drawing.Size(510, 44)
    $t.Font = New-Object Drawing.Font('맑은 고딕', 20, [Drawing.FontStyle]::Bold)
    if ($ok) { $t.Text = 'AS 조치 완료'; $t.ForeColor = [Drawing.Color]::FromArgb(22, 128, 61) }
    else { $t.Text = '확인이 필요해요'; $t.ForeColor = [Drawing.Color]::FromArgb(200, 110, 0) }
    $f.Controls.Add($t)
    $d = New-Object Windows.Forms.Label; $d.Location = New-Object Drawing.Point(26, 76); $d.Size = New-Object Drawing.Size(510, 206)
    $d.Font = New-Object Drawing.Font('맑은 고딕', 11); $d.Text = $body
    $f.Controls.Add($d)
    $s2 = New-Object Windows.Forms.Label; $s2.Location = New-Object Drawing.Point(26, 288); $s2.Size = New-Object Drawing.Size(360, 40)
    $s2.Font = New-Object Drawing.Font('맑은 고딕', 9); $s2.ForeColor = [Drawing.Color]::Gray
    $s2.Text = $(if ($sent -and $Server) { "기록을 서버($Server)로 보냈어요" } elseif ($Server) { '서버로 기록을 못 보냈어요 (기록은 이 PC에 저장)' } else { '[확인]을 누르면 이 태블릿에서 조치 도구가 흔적 없이 삭제돼요.' })
    $f.Controls.Add($s2)
    $b = New-Object Windows.Forms.Button; $b.Text = '확인'; $b.Location = New-Object Drawing.Point(420, 292); $b.Size = New-Object Drawing.Size(116, 40)
    $b.Font = New-Object Drawing.Font('맑은 고딕', 11, [Drawing.FontStyle]::Bold); $b.Add_Click({ $f.Close() }); $f.Controls.Add($b); $f.AcceptButton = $b
    if ($Screenshot) {
        $f.Add_Shown({
            $f.Refresh()
            $bmp = New-Object Drawing.Bitmap($f.Width, $f.Height)
            $f.DrawToBitmap($bmp, (New-Object Drawing.Rectangle(0, 0, $f.Width, $f.Height))); $bmp.Save($Screenshot); $f.Close()
        })
    }
    # 자동 닫힘(기술자가 자리를 떠도 지워지도록): 90초 뒤 창 닫힘
    $auto = New-Object Windows.Forms.Timer; $auto.Interval = 90000
    $auto.Add_Tick({ $auto.Stop(); $f.Close() }); $f.Add_Shown({ $auto.Start() })
    [void]$f.ShowDialog()
    # 흔적 없이: 조치 도구 폴더(스크립트·드라이버·기록) 통째로 지연 삭제. 자기 자신을 지우므로 분리된 cmd가 처리
    if (-not $Test -and $inPD) {
        $self = $Here
        $logd = $LogDir
        Start-Process cmd.exe -WindowStyle Hidden -ArgumentList ('/c cd /d %SystemRoot% & timeout /t 2 >nul & rmdir /s /q "' + $self + '" & rmdir /s /q "' + $logd + '"')
    }
    exit
}

# ---------- 화면 ----------
$font = New-Object Drawing.Font('맑은 고딕', 10)
$bold = New-Object Drawing.Font('맑은 고딕', 10, [Drawing.FontStyle]::Bold)
$big  = New-Object Drawing.Font('맑은 고딕', 13, [Drawing.FontStyle]::Bold)
$blue = [Drawing.Color]::FromArgb(37, 99, 235)
$green = [Drawing.Color]::FromArgb(22, 128, 61)
$red  = [Drawing.Color]::FromArgb(200, 30, 30)
$gray = [Drawing.Color]::FromArgb(120, 120, 120)
$orange = [Drawing.Color]::FromArgb(200, 110, 0)

$form = New-Object Windows.Forms.Form
$form.Text = 'AS 조치 - 코어 격리 끄기 + 인텔 그래픽 드라이버 새로 설치'
if ($Test) { $form.Text += ' [시험 모드: 실제로 바꾸지 않음]' }
$form.ClientSize = New-Object Drawing.Size(720, 636)
$form.FormBorderStyle = 'FixedSingle'; $form.MaximizeBox = $false
$form.StartPosition = 'CenterScreen'; $form.Font = $font; $form.BackColor = [Drawing.Color]::White

function New-Label($text, $x, $y, $w, $h, $f) {
    $l = New-Object Windows.Forms.Label
    $l.Text = $text; $l.Location = New-Object Drawing.Point($x, $y); $l.Size = New-Object Drawing.Size($w, $h)
    if ($f) { $l.Font = $f }
    $form.Controls.Add($l); $l
}

[void](New-Label '코어 격리 끄기 + 인텔 그래픽 드라이버 새로 설치' 20 16 680 30 $big)
$info = New-Label '' 20 52 680 92 $null
$info.BackColor = [Drawing.Color]::FromArgb(245, 246, 248); $info.Padding = New-Object Windows.Forms.Padding(10, 8, 10, 8)

$stepNames = @(
    '1. 코어 격리(메모리 무결성) 끄기',
    $(if ($Offline) { '2. 드라이버 파일 확인 (케이블로 받은 인텔 원본)' } elseif ($Web) { '2. 드라이버 받기 (인텔 공식 사이트, 약 280MB) + 정품 확인' } elseif ($Remote) { "2. 드라이버 파일 받기 ($Server) + 압축 풀기" } else { '2. 드라이버 파일 준비 (압축 풀기, 1~3분)' }),
    "3. 인텔 그래픽 드라이버 새로 설치 ($DrvVer, 5~15분)",
    $(if ($NoLog) { '4. 마무리 (임시 파일 정리)' } else { '4. 마무리 (임시 파일 정리, 기록 저장)' })
)
$script:StepLbl = @()
for ($i = 0; $i -lt 4; $i++) {
    $y = 160 + $i * 34
    [void](New-Label $stepNames[$i] 30 $y 470 26 $font)
    $st = New-Label '대기' 510 $y 180 26 $bold
    $st.ForeColor = $gray; $st.TextAlign = 'MiddleRight'
    $script:StepLbl += $st
}

# 전체 진행률 (막대 + 큰 퍼센트)
$pctLbl = New-Label '0%' 20 298 110 40 (New-Object Drawing.Font('맑은 고딕', 20, [Drawing.FontStyle]::Bold))
$pctLbl.ForeColor = $blue
$bar = New-Object Windows.Forms.ProgressBar
$bar.Location = New-Object Drawing.Point(130, 306); $bar.Size = New-Object Drawing.Size(570, 26)
$bar.Minimum = 0; $bar.Maximum = 100; $bar.Style = 'Continuous'
$form.Controls.Add($bar)
$pctSub = New-Label '' 130 336 570 22 $font
$pctSub.ForeColor = $gray

$status = New-Label '[시작]을 누르면 순서대로 진행해요. 설치 중에는 화면이 몇 번 깜빡일 수 있어요.' 20 364 680 48 $bold
$status.ForeColor = $blue

$btnStart = New-Object Windows.Forms.Button
$btnStart.Text = '시작'; $btnStart.Font = $big; $btnStart.Location = New-Object Drawing.Point(20, 416); $btnStart.Size = New-Object Drawing.Size(200, 48)
$btnStart.FlatStyle = 'Flat'; $btnStart.FlatAppearance.BorderSize = 0; $btnStart.BackColor = $blue; $btnStart.ForeColor = [Drawing.Color]::White
$form.Controls.Add($btnStart)

$btnReboot = New-Object Windows.Forms.Button
$btnReboot.Text = '지금 재부팅'; $btnReboot.Font = $big; $btnReboot.Location = New-Object Drawing.Point(230, 416); $btnReboot.Size = New-Object Drawing.Size(200, 48)
$btnReboot.FlatStyle = 'Flat'; $btnReboot.FlatAppearance.BorderSize = 0; $btnReboot.BackColor = $green; $btnReboot.ForeColor = [Drawing.Color]::White
$btnReboot.Visible = $false
$form.Controls.Add($btnReboot)

$btnClose = New-Object Windows.Forms.Button
$btnClose.Text = '닫기'; $btnClose.Location = New-Object Drawing.Point(600, 426); $btnClose.Size = New-Object Drawing.Size(100, 34)
$btnClose.FlatStyle = 'Flat'
$form.Controls.Add($btnClose)

$logBox = New-Object Windows.Forms.TextBox
$logBox.Multiline = $true; $logBox.ReadOnly = $true; $logBox.ScrollBars = 'Vertical'
$logBox.Location = New-Object Drawing.Point(20, 480); $logBox.Size = New-Object Drawing.Size(680, 140)
$logBox.Font = New-Object Drawing.Font('맑은 고딕', 9); $logBox.BackColor = [Drawing.Color]::FromArgb(250, 250, 250)
$form.Controls.Add($logBox)

function Add-Log($t) {
    $line = "[$(Get-Date -Format 'HH:mm:ss')] $t"
    $script:Lines.Add($line); $logBox.AppendText($line + "`r`n")
}
# 화면에는 한 줄만, 기록에는 전부 남김
function Add-DriverError([bool]$All) {
    if ($NoLog) { return }
    $e = Get-DriverError ([long]$script:DevPos) $All
    if ($e.Count) {
        Add-Log "윈도우 드라이버 설치 기록에서 실패 $(@($e | Where-Object { $_ -match '^>>>\s+\[' }).Count)건 발견 (기록 파일에 남김)"
        $script:Lines.Add('----- 윈도우 드라이버 설치 기록 (실패한 부분) -----'); foreach ($x in $e) { $script:Lines.Add($x) }; $script:Lines.Add('----- 끝 -----')
    } elseif ($All) { Add-Log '윈도우 드라이버 설치 기록에는 실패가 없음' }
    if ($All -and (Test-Path $IntelLog)) {
        $script:Lines.Add('----- 인텔 설치 기록 (마지막 60줄) -----'); foreach ($x in @(Get-Content $IntelLog -Tail 60)) { $script:Lines.Add([string]$x) }; $script:Lines.Add('----- 끝 -----')
    }
}
function Set-Step($i, $text, $color) { $script:StepLbl[$i].Text = $text; $script:StepLbl[$i].ForeColor = $color; $form.Refresh() }
function Set-Status($t, $color) { $status.Text = $t; $status.ForeColor = $color; $form.Refresh() }

# 전체 퍼센트: 코어 격리 0~5, 압축 풀기 5~30(실제), 설치 30~95(시간 기준 예상), 마무리 95~100
$script:Pct = 0; $script:Start = $null
function Set-Pct([double]$p, [string]$what) {
    $p = [Math]::Max([Math]::Min($p, 100), $script:Pct)   # 뒤로 가지 않게
    $script:Pct = $p
    $bar.Value = [int][Math]::Floor($p); $pctLbl.Text = "$([int][Math]::Floor($p))%"
    $el = ''; if ($script:Start) { $t = (Get-Date) - $script:Start; $el = ' · 전체 {0}분 {1}초 경과' -f [int][Math]::Floor($t.TotalMinutes), $t.Seconds }
    $pctSub.Text = "$what$el"
}

function Show-Info {
    $cpu = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim()
    $os = Get-CimInstance Win32_OperatingSystem
    $build = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').DisplayVersion
    $g = (Get-Gpus | ForEach-Object { "$($_.Name) ($($_.Ver))" }) -join ', '
    $h = Get-Hvci
    $info.Text = "PC: $($env:COMPUTERNAME)   ·   $($os.Caption) $build`r`nCPU: $cpu`r`n그래픽: $g`r`n메모리 무결성: $(Get-HvciText $h)"
    return $info.Text
}

function Get-ResultText { "AS 조치 결과 ($((Get-Date).ToString('yyyy-MM-dd HH:mm')))`r`n" + $info.Text + "`r`n`r`n" + ($script:Lines -join "`r`n") }
function Save-Result {
    if ($NoLog) { return }
    try { [IO.File]::WriteAllText($ResultFile, (Get-ResultText), (New-Object Text.UTF8Encoding($true))) } catch {}
}

function Stop-WithError($i, $msg) {
    $script:Stage = 'done'; $timer.Stop()
    if ($script:Job) { try { Stop-Job $script:Job; Remove-Job $script:Job -Force } catch {} }
    if ($i -ge 0) { Set-Step $i '실패' $red }
    $pctLbl.ForeColor = $red; $pctSub.Text = "$([int]$script:Pct)%에서 중단됨"
    Add-Log "실패: $msg"
    Set-Status "문제가 생겨서 멈췄어요: $msg" $red
    try { if (Test-Path $Temp) { Remove-Item $Temp -Recurse -Force -ErrorAction SilentlyContinue } } catch {}
    Save-Result
    if (-not $NoLog) { Add-Log "기록 저장: $ResultFile" }
    if ($Remote) { if (Send-NetLog '_오류' (Get-ResultText)) { Add-Log "기록을 서버($LogServer)로 보냄" } }
    $btnClose.Enabled = $true
}

# 인텔 설치 프로그램 결과 코드 (installation_readme.txt VIII)
$ExitMsg = @{
    0 = '설치 완료'; 2 = '설치 완료 (재부팅 진행)'; 14 = '설치 완료 (재부팅 필요)'
    17 = '설치 완료 (전원 끄는 중)'; 18 = '설치 완료 (완전히 껐다 켜야 함)'
    1 = $(if ($NoLog) { '알 수 없는 오류' } else { '알 수 없는 오류 (기록 폴더의 IntelGFX 로그 확인)' }); 5 = '지원하지 않는 윈도우 버전'
    6 = '설치가 중간에 닫힘'; 7 = '설치 옵션 오류'; 8 = '이 PC에 맞는 인텔 그래픽 장치가 없음 (7~10세대 인텔 그래픽이 아님)'
    9 = '드라이버 서명 확인 실패'; 10 = '추가 구성 요소 서명 확인 실패'; 11 = 'C 드라이브 공간 부족'
    13 = '설치 전에 재부팅이 필요함 (재부팅 후 다시 실행해 주세요)'; 15 = '실행 중인 프로그램 때문에 설치 못 함'
    16 = '다른 설치가 진행 중 (끝난 뒤 다시 실행해 주세요)'
}
$OkCodes = @(0, 2, 14, 17, 18)

# ---------- 진행 (타이머로 단계별 실행, 화면이 멈추지 않게) ----------
$script:Stage = 'idle'
$script:T0 = $null
$timer = New-Object Windows.Forms.Timer
$timer.Interval = 500

function Invoke-Stage {
    switch ($script:Stage) {
        'hvci' {
            Set-Step 0 '진행 중' $blue
            Set-Pct 1 '코어 격리 끄는 중'
            $h = Get-Hvci
            Add-Log "메모리 무결성 현재: $(Get-HvciText $h)"
            if ($h.Locked) { Add-Log '주의: UEFI 잠금(Locked=1)이 걸려 있어 끄기가 적용되지 않을 수 있어요' }
            if ($h.Policy -eq 1 -or $h.Policy -eq 2) { Add-Log '주의: 그룹 정책으로 메모리 무결성이 켜지도록 설정돼 있어 재부팅 후 다시 켜질 수 있어요' }
            if (-not $Test) {
                if (-not (Test-Path $HvciKey)) { New-Item $HvciKey -Force | Out-Null }
                Set-ItemProperty $HvciKey -Name Enabled -Value 0 -Type DWord
            }
            $after = (Get-ItemProperty $HvciKey -ErrorAction SilentlyContinue).Enabled
            if (-not $Test -and $after -ne 0) { Stop-WithError 0 '메모리 무결성 설정을 바꾸지 못했어요'; return }
            Add-Log '메모리 무결성 끄기 설정 완료 (재부팅하면 적용)'
            if ($h.Locked -or $h.Policy -eq 1 -or $h.Policy -eq 2) { Set-Step 0 '완료 (주의 확인)' $orange } else { Set-Step 0 '완료' $green }
            if (Test-Iwork) {
                if ($Test) { Add-Log '[시험] 아이워크 버튼 설정 (실제로는 안 바꿈)' }
                else {
                    $bad = Set-ButtonAction
                    Add-Log $(if ($bad.Count) { "아이워크 버튼 설정 안 바뀜: $($bad -join ', ') (재부팅 후 다시 시도)" } else { '아이워크 버튼 설정: 전원·절전 단추 = 디스플레이 끄기, 덮개 = 아무 것도 하지 않음' })
                }
            }
            Set-Pct $P.hv '코어 격리 끄기 완료'
            $script:Stage = $(if ($Remote) { 'download-start' } else { 'extract-start' })
        }
        'download-start' {
            Set-Step 1 '받는 중' $blue
            Set-Status $(if ($Web) { '인텔 공식 사이트에서 드라이버(약 280MB)를 받는 중이에요...' } else { "드라이버 파일(약 500MB)을 받는 중이에요... ($Server)" }) $blue
            $free = (Get-PSDrive C).Free
            if ($free -lt 5GB) { Stop-WithError 1 ("C 드라이브 남은 공간이 부족해요 ({0:N1}GB, 5GB 이상 필요)" -f ($free / 1GB)); return }
            $script:T0 = Get-Date
            if ($Offline) {
                Set-Status '케이블로 받은 드라이버 파일을 확인하는 중이에요...' $blue
                $script:ProgFile = "$Zip.progress"; [IO.File]::WriteAllText($script:ProgFile, '100|0|0|cached')
                $script:Job = Start-Job { }
                $script:Stage = 'download-wait'; return
            }
            Add-Log "드라이버 받기: $DlUrl"
            if ($Test) { $script:Stage = 'download-wait'; return }
            $script:ProgFile = "$Zip.progress"
            if (Test-Path $script:ProgFile) { Remove-Item $script:ProgFile -Force }
            # 받으면서 진행률을 ProgFile 에 기록 (퍼센트|받은MB|전체MB). 이미 같은 크기가 있으면 건너뜀. 3번까지 다시 시도
            $script:Job = Start-Job -ArgumentList $DlUrl, $Zip, $script:ProgFile, $(if ($Web) { $WebHash } else { $ZipHash }) -ScriptBlock {
                param($url, $out, $prog, $want)
                try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072 } catch {}   # 예전 윈도우10은 TLS1.2가 꺼져 있음
                $last = ''
                for ($try = 1; $try -le 3; $try++) {
                    $res = $null; $in = $null; $fs = $null
                    try {
                        $req = [Net.HttpWebRequest]::Create($url); $req.Timeout = 30000; $req.ReadWriteTimeout = 60000; $req.UserAgent = "WindowsPowerShell/$($PSVersionTable.PSVersion)"   # 표시 없으면 인텔 서버가 403
                        $res = $req.GetResponse()
                        $total = [long]$res.ContentLength
                        if ($total -le 0) { throw '파일 크기를 모름' }
                        if ((Test-Path $out) -and (Get-Item $out).Length -eq $total) {
                            if ((Get-FileHash $out -Algorithm SHA256).Hash -eq $want) { [IO.File]::WriteAllText($prog, "100|0|0|cached"); return }
                            Remove-Item $out -Force   # 크기만 같고 내용이 깨진 파일
                        }
                        $in = $res.GetResponseStream(); $fs = [IO.File]::Create("$out.part")
                        $buf = New-Object byte[] 1048576; $done = [long]0; $lastPc = -1
                        while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
                            $fs.Write($buf, 0, $n); $done += $n
                            $pc = [int][Math]::Floor(100 * $done / $total)
                            if ($pc -ne $lastPc) { [IO.File]::WriteAllText($prog, "$pc|$([int]($done / 1MB))|$([int]($total / 1MB))"); $lastPc = $pc }
                        }
                        $fs.Close(); $fs = $null
                        if ($done -ne $total) { throw "중간에 끊김 ($done / $total)" }
                        if ((Get-FileHash "$out.part" -Algorithm SHA256).Hash -ne $want) { throw '받은 파일이 원본과 달라요 (깨짐)' }
                        Move-Item "$out.part" $out -Force
                        return
                    } catch { $last = $_.Exception.Message; Start-Sleep -Seconds 3 }
                    finally { if ($fs) { $fs.Dispose() }; if ($in) { $in.Dispose() }; if ($res) { $res.Dispose() } }
                }
                throw "3번 시도했지만 못 받았어요: $last"
            }
            $script:Stage = 'download-wait'
        }
        'download-wait' {
            $sec = [int]((Get-Date) - $script:T0).TotalSeconds
            if ($Test) {
                $p = [Math]::Min(100, $sec * 50)
                Set-Step 1 "받는 중 ($p%)" $blue; Set-Pct ($P.hv + ($P.dl - $P.hv) * $p / 100) "드라이버 받는 중 ($p%)"
                if ($sec -ge 2) { if ($Web) { Set-Step 1 '완료' $green; $script:Stage = 'install-start' } else { $script:Stage = 'extract-start' } }
                return
            }
            $p = 0; $mb = ''
            try { $a = [IO.File]::ReadAllText($script:ProgFile).Split('|'); $p = [int]$a[0]; if ([int]$a[2] -gt 0) { $mb = " · $($a[1]) / $($a[2])MB" } } catch {}
            Set-Step 1 "받는 중 ($p%)" $blue
            Set-Pct ($P.hv + ($P.dl - $P.hv) * $p / 100) "드라이버 받는 중 ($p%$mb)"
            if ($script:Job.State -eq 'Running' -or $script:Job.State -eq 'NotStarted') { return }
            $cached = $false; try { $cached = ([IO.File]::ReadAllText($script:ProgFile)) -match 'cached' } catch {}
            Remove-Item $script:ProgFile -Force -ErrorAction SilentlyContinue
            $err = $null
            try { Receive-Job $script:Job -ErrorAction Stop | Out-Null } catch { $err = $_.Exception.Message }
            $state = $script:Job.State; Remove-Job $script:Job -Force; $script:Job = $null
            if ($state -ne 'Completed' -or $err -or -not (Test-Path $Zip)) { Stop-WithError 1 "드라이버 파일을 받지 못했어요. $err"; return }
            Add-Log $(if ($cached) { '이미 받아 둔 드라이버 파일 사용' } else { "드라이버 받기 완료 ($sec초)" })
            Set-Pct $P.dl '드라이버 받기 완료'
            if ($Web) {
                $hash = (Get-FileHash $Zip -Algorithm SHA256).Hash
                if ($hash -ne $WebHash) { Remove-Item $Zip -Force -ErrorAction SilentlyContinue; Stop-WithError 1 "받은 파일이 인텔 원본과 달라요 (지문 불일치). 다시 실행해 주세요."; return }
                $sig = Get-AuthenticodeSignature $Zip
                $sigOk = $sig.Status -eq 'Valid' -and $sig.SignerCertificate.Subject -match 'Intel Corporation'
                if (-not $sigOk -and -not $Offline) { Stop-WithError 1 "설치 파일 서명이 인텔 정품이 아니에요 ($($sig.Status))"; return }
                # 인터넷 없는 기기는 인증서 목록이 낡아 서명 확인만 실패할 수 있음. 지문이 같으면 원본이 맞음
                if (-not $sigOk) { Add-Log "인텔 원본 지문(SHA-256) 확인됨 (서명은 이 기기에서 확인 못 함: $($sig.Status))" }
                else { Add-Log '인텔 원본 지문(SHA-256)·인텔 서명 확인됨' }
                Set-Step 1 '완료' $green
                $script:Stage = 'install-start'; return
            }
            $script:Stage = 'extract-start'
        }
        'extract-start' {
            Set-Step 1 '진행 중' $blue
            Set-Status '드라이버 파일을 푸는 중이에요... (1~3분)' $blue
            if (-not ($Test -and $Remote) -and -not (Test-Path $Zip)) { Stop-WithError 1 "드라이버 파일이 없어요: $Zip"; return }
            $free = (Get-PSDrive C).Free
            if ($free -lt 4GB) { Stop-WithError 1 ("C 드라이브 남은 공간이 부족해요 ({0:N1}GB, 4GB 이상 필요)" -f ($free / 1GB)); return }
            Add-Log "드라이버 압축 풀기: $Temp"
            $script:T0 = Get-Date
            if ($Test) { $script:Stage = 'extract-wait'; return }
            $script:ProgFile = "$Temp.progress"
            if (Test-Path $script:ProgFile) { Remove-Item $script:ProgFile -Force }
            # 파일 단위로 풀면서 진행률(0~100)을 ProgFile 에 기록
            $script:Job = Start-Job -ArgumentList $Zip, $Temp, $script:ProgFile, $(if ($Remote) { '' } else { $ZipHash }) -ScriptBlock {
                param($zip, $dest, $prog, $want)
                if ($want -and (Get-FileHash $zip -Algorithm SHA256).Hash -ne $want) { throw '드라이버 파일이 원본과 달라요 (복사 중에 깨졌을 수 있어요). 다시 복사해 주세요.' }
                Add-Type -AssemblyName System.IO.Compression.FileSystem
                if (Test-Path $dest) { Remove-Item $dest -Recurse -Force }
                $root = [IO.Path]::GetFullPath($dest).TrimEnd('\') + '\'
                $z = [IO.Compression.ZipFile]::OpenRead($zip)
                try {
                    $total = [long]0; foreach ($e in $z.Entries) { $total += $e.Length }
                    if ($total -le 0) { $total = 1 }
                    $done = [long]0; $last = -1
                    foreach ($e in $z.Entries) {
                        $target = [IO.Path]::GetFullPath((Join-Path $dest $e.FullName))
                        if (-not $target.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { throw "잘못된 경로: $($e.FullName)" }
                        if ($e.FullName.EndsWith('/')) { [void][IO.Directory]::CreateDirectory($target); continue }
                        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
                        [IO.Compression.ZipFileExtensions]::ExtractToFile($e, $target, $true)
                        $done += $e.Length
                        $pc = [int][Math]::Floor(100 * $done / $total)
                        if ($pc -ne $last) { [IO.File]::WriteAllText($prog, "$pc"); $last = $pc }
                    }
                } finally { $z.Dispose() }
            }
            $script:Stage = 'extract-wait'
        }
        'extract-wait' {
            $sec = [int]((Get-Date) - $script:T0).TotalSeconds
            if ($Test) {
                $p = [Math]::Min(100, $sec * 50)
                Set-Step 1 "진행 중 ($p%)" $blue; Set-Pct ($P.dl + ($P.ex - $P.dl) * $p / 100) "드라이버 파일 준비 중 ($p%)"
                if ($sec -ge 2) { Set-Step 1 '완료' $green; $script:Stage = 'install-start' }
                return
            }
            $p = 0; try { $p = [int]([IO.File]::ReadAllText($script:ProgFile)) } catch {}
            Set-Step 1 "진행 중 ($p%)" $blue
            Set-Pct ($P.dl + ($P.ex - $P.dl) * $p / 100) "드라이버 파일 준비 중 ($p%)"
            if ($script:Job.State -eq 'Running' -or $script:Job.State -eq 'NotStarted') { return }
            Remove-Item $script:ProgFile -Force -ErrorAction SilentlyContinue
            $err = $null
            try { Receive-Job $script:Job -ErrorAction Stop | Out-Null } catch { $err = $_.Exception.Message }
            $state = $script:Job.State; Remove-Job $script:Job -Force
            $inst = Join-Path $Temp 'Installer.exe'
            if ($state -ne 'Completed' -or $err -or -not (Test-Path $inst)) { Stop-WithError 1 "압축을 풀지 못했어요. $err"; return }
            $sig = Get-AuthenticodeSignature $inst
            if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'Intel Corporation') { Stop-WithError 1 "설치 파일 서명이 인텔 정품이 아니에요 ($($sig.Status))"; return }
            Add-Log "압축 풀기 완료 ($sec초), 인텔 서명 확인됨"
            Set-Step 1 '완료' $green
            Set-Pct $P.ex '드라이버 파일 준비 완료'
            $script:Stage = 'install-start'
        }
        'install-start' {
            Set-Step 2 '진행 중' $blue
            Set-Status '인텔 그래픽 드라이버를 새로 설치하는 중이에요. 화면이 깜빡이거나 잠깐 꺼질 수 있어요. 끝날 때까지 끄지 마세요.' $blue
            # 시계가 틀리거나 서명 확인이 안 되면 설치 중에 '게시자를 확인할 수 없습니다' 창이 뜰 수 있어 미리 확인하고 기록
            if (-not $Test) {
                $urls = @($(if ($LogServer) { "http://$LogServer/" }), 'http://www.msftconnecttest.com/connecttest.txt' | Where-Object { $_ })
                $gap = Get-ClockGap $urls
                if ($null -ne $gap -and [Math]::Abs($gap) -gt 10) {
                    Add-Log "시계가 $([Math]::Abs($gap))분 틀림 (이 기기: $(Get-Date -Format 'yyyy-MM-dd HH:mm')) - 인터넷 시간으로 맞추는 중"
                    $was = $gap
                    try { Start-Service w32time -ErrorAction Stop; & w32tm.exe /resync /force 2>&1 | Out-Null } catch { }
                    Start-Sleep 2; $gap = Get-ClockGap $urls
                    if ($null -ne $gap -and $script:Start) { $script:Start = $script:Start.AddMinutes($was - $gap) }
                }
                Add-Log $(if ($null -eq $gap) { "시계 확인 못 함 (이 기기: $(Get-Date -Format 'yyyy-MM-dd HH:mm'))" } elseif ([Math]::Abs($gap) -gt 10) { "주의: 시계가 아직 $([Math]::Abs($gap))분 틀림. 날짜와 시간을 직접 맞춰 주세요" } else { "시계 확인: 맞음 ($(Get-Date -Format 'yyyy-MM-dd HH:mm'))" })
                if (-not $Web) {
                    $badCat = @(Get-BadCatalog $Temp)
                    Add-Log $(if ($badCat.Count) { "주의: 드라이버 서명 확인 안 됨: $($badCat -join ', ')" } else { '드라이버 서명 확인: 모두 정상' })
                }
                $script:DevPos = Get-DevLogPos
            }
            $script:T0 = Get-Date
            $args2 = @('-s', '-f', '-o', '--terminateProcesses', '--report', "`"$IntelLog`"")
            if ($NoLog) { $args2 = @($args2 | Select-Object -First 4) }   # 인텔 설치 기록 파일도 안 만듦
            Add-Log "설치 시작: Installer.exe $($args2 -join ' ')"
            if ($Test) { $script:Stage = 'install-wait'; return }
            # 웹: 인텔 원본 exe(자동 압축 풀림)에 같은 옵션을 넘김 → 안에서 Installer.exe 실행
            if ($Web) { $script:Proc = Start-Process $Zip -ArgumentList $args2 -WorkingDirectory $Here -PassThru -WindowStyle Hidden }
            else { $script:Proc = Start-Process (Join-Path $Temp 'Installer.exe') -ArgumentList $args2 -WorkingDirectory $Temp -PassThru -WindowStyle Hidden }
            $null = $script:Proc.Handle   # 종료 코드를 받으려면 필요
            $script:Stage = 'install-wait'
        }
        'install-wait' {
            $el = (Get-Date) - $script:T0
            Set-Step 2 ("진행 중 ({0}분 {1}초)" -f [int][Math]::Floor($el.TotalMinutes), $el.Seconds) $blue
            # 진행률을 알 수 없어 시간 기준 예상: 5분 ≈ 71%, 10분 ≈ 88%, 끝나기 전엔 95% 미만
            $tau = 300; if ($Test) { $tau = 2 }
            Set-Pct ($P.ex + (95 - $P.ex) * (1 -[Math]::Exp(-$el.TotalSeconds / $tau))) '드라이버 새로 설치 중 (예상 진행률)'
            if ($Test) { if ($el.TotalSeconds -ge 3) { $script:Code = 0; $script:Stage = 'finish' }; return }
            if (-not $script:Proc.HasExited) { return }
            $script:Proc.WaitForExit()
            $script:Code = $script:Proc.ExitCode
            $script:Stage = 'finish'
        }
        'finish' {
            $code = [int]$script:Code
            $msg = $ExitMsg[$code]; if (-not $msg) { $msg = "알 수 없는 결과 코드" }
            # 웹: 압축 풀림 exe가 낯선 코드를 줄 수 있어 재부팅 후 확인 창에서 최종 판단
            if ($Web -and -not $ExitMsg.ContainsKey($code)) { Add-Log "설치 결과 코드 $code (재부팅 후 결과 창에서 적용 여부 확인)"; $code = 0; $msg = '설치 끝남 (재부팅 후 확인)' }
            Add-Log "설치 결과: 코드 $code - $msg"
            if (-not $Test) { Add-DriverError ($OkCodes -notcontains $code) }
            Set-Step 3 '진행 중' $blue
            if (-not $Test -and (Test-Path $Temp)) { try { Remove-Item $Temp -Recurse -Force -ErrorAction Stop; Add-Log '임시 파일 정리 완료' } catch { Add-Log "임시 파일 일부 남음: $Temp" } }
            if ($OkCodes -notcontains $code) {
                Set-Step 2 '실패' $red
                Stop-WithError 3 "드라이버 설치 실패 (코드 ${code}: $msg)"
                return
            }
            Set-Step 2 '완료' $green
            Set-Step 3 '완료' $green
            Set-Pct 100 '모두 완료'
            [void](Show-Info)
            Save-Result
            if (-not $NoLog) { Add-Log "기록 저장: $ResultFile" }
            $script:Stage = 'done'; $timer.Stop()
            if ($code -eq 17 -or $code -eq 18) {
                $btnReboot.Text = '지금 전원 끄기'; $script:Shutdown = $true
                Set-Status '모두 끝났어요! 펌웨어 업데이트가 포함돼서, 전원을 완전히 끈 뒤 다시 켜야 적용돼요.' $green
            } else {
                Set-Status '모두 끝났어요! 재부팅하면 코어 격리 끄기와 새 드라이버가 적용돼요.' $green
            }
            $btnReboot.Visible = $true; $btnClose.Enabled = $true
            if ($Remote) { Start-AutoReboot } else { Register-VendorAfterReboot }
        }
    }
}

$timer.Add_Tick({
    $timer.Stop()
    try { Invoke-Stage } catch { Stop-WithError -1 $_.Exception.Message; return }
    if ($script:Stage -ne 'done') { $timer.Start() }
})

# ---------- USB(업체) 모드: 재부팅 후 드라이버 지정 + 결과 창 예약 (자동 재부팅은 안 함) ----------
# USB 안의 파일은 건드리지 않도록 조치 파일만 C:\ProgramData\IntelGfxAS 에 복사해서 그쪽을 예약
function Register-VendorAfterReboot {
    $dst = Join-Path $env:ProgramData 'IntelGfxAS'
    try {
        if ($Test) { Add-Log '[시험] 재부팅 후 드라이버 지정·결과 창 예약 (실제로는 안 함)'; return }
        New-Item -ItemType Directory -Force $dst | Out-Null
        $me2 = Join-Path $dst 'as_setup.ps1'
        if ($PSCommandPath -ne $me2) { Copy-Item -LiteralPath $PSCommandPath -Destination $me2 -Force }
        $st = @{ Server = ''; Iwork = (Test-Iwork); Log = ($script:Lines -join "`r`n"); At = (Get-Date).ToString('s') }
        [IO.File]::WriteAllText((Join-Path $dst 'state.json'), ($st | ConvertTo-Json), (New-Object Text.UTF8Encoding($true)))
        $act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$me2`" -AfterReboot"
        $trg = New-ScheduledTaskTrigger -AtLogOn; $trg.Delay = 'PT15S'
        $prn = New-ScheduledTaskPrincipal -GroupId 'S-1-5-32-545' -RunLevel Highest
        $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 1)
        Register-ScheduledTask -TaskName $TaskName -Action $act -Trigger $trg -Principal $prn -Settings $set -Force | Out-Null
        Add-Log '재부팅 후 드라이버 지정·결과 창 예약함'
        if (-not $script:Shutdown) { Set-Status '모두 끝났어요! [지금 재부팅]을 누르세요. 재부팅 후 그래픽 드라이버 지정과 결과 창이 자동으로 떠요.' $green }
    } catch { Add-Log "재부팅 후 예약 실패: $($_.Exception.Message)" }
}

# ---------- 원격: 재부팅 후 결과 창 예약 + 30초 뒤 자동 재부팅 ----------$script:Counting = $false
$rbTimer = New-Object Windows.Forms.Timer
$rbTimer.Interval = 1000
function Start-AutoReboot {
    $st = @{ Server = $Server; Iwork = (Test-Iwork); Log = $(if ($NoLog) { '' } else { $script:Lines -join "`r`n" }); At = (Get-Date).ToString('s') }
    try { [IO.File]::WriteAllText($StateFile, ($st | ConvertTo-Json), (New-Object Text.UTF8Encoding($true))) } catch {}
    $taskOk = $true
    if (-not $Test) {
        try {
            $act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`" -AfterReboot $(if ($Web) { '-Web' } else { "-Server $Server" })"
            $trg = New-ScheduledTaskTrigger -AtLogOn; $trg.Delay = 'PT15S'
            $prn = New-ScheduledTaskPrincipal -GroupId 'S-1-5-32-545' -RunLevel Highest
            $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 1)
            Register-ScheduledTask -TaskName $TaskName -Action $act -Trigger $trg -Principal $prn -Settings $set -Force | Out-Null
            Add-Log '재부팅 후 결과 확인 창 예약함'
        } catch { $taskOk = $false; Add-Log "재부팅 후 확인 창 예약 실패: $($_.Exception.Message)" }
    }
    Save-Result
    if (Send-NetLog '_재부팅전' (Get-ResultText)) { Add-Log "기록을 서버($LogServer)로 보냄" }
    $script:Left = 30; $script:Counting = $true
    $btnClose.Text = '재부팅 취소'
    Show-Countdown
    $rbTimer.Start()
}
function Show-Countdown {
    $what = $(if ($script:Shutdown) { '전원을 꺼요 (다시 켜면 결과 창이 떠요)' } else { '재부팅해요 (로그인하면 결과 창이 떠요)' })
    Set-Status "모두 끝났어요! $($script:Left)초 뒤 자동으로 $what" $green
}
$rbTimer.Add_Tick({
    $script:Left--
    if ($script:Left -gt 0) { Show-Countdown; return }
    $rbTimer.Stop(); $script:Counting = $false
    if ($Test) { Set-Status '[시험 모드] 여기서 자동 재부팅됨 (실제로는 안 함)' $orange; $btnClose.Text = '닫기'; return }
    Set-Status '재부팅하는 중...' $green
    if ($script:Shutdown) { Stop-Computer -Force } else { Restart-Computer -Force }
})

function Start-Run {
    $btnStart.Enabled = $false; $btnClose.Enabled = $false
    Add-Log "시작 (PC: $($env:COMPUTERNAME))"
    $script:Start = Get-Date
    $script:Stage = 'hvci'; $timer.Start()
}

$btnStart.Add_Click({
    $gpus = Get-Gpus
    if (-not ($gpus | Where-Object { $_.Name -match 'Intel' })) {
        $r = [Windows.Forms.MessageBox]::Show($form, "이 PC에서 인텔 그래픽이 보이지 않아요.`r`n그래도 진행할까요? (인텔 그래픽이 없으면 드라이버 설치는 실패해요)", 'AS 조치', 'YesNo', 'Warning', 'Button2')
        if ($r -ne 'Yes') { return }
    }
    $r = [Windows.Forms.MessageBox]::Show($form, "진행하면 아래 작업을 해요.`r`n`r`n1. 코어 격리(메모리 무결성) 끄기`r`n2. 인텔 그래픽 드라이버 새로 설치 (기존 드라이버를 지우고 설치)`r`n`r`n열려 있는 작업은 저장해 두세요. 시작할까요?", 'AS 조치', 'YesNo', 'Question')
    if ($r -ne 'Yes') { return }
    Start-Run
})
$btnReboot.Add_Click({
    if ($Test) { Set-Status '[시험 모드] 실제로 재부팅하지 않아요.' $orange; return }
    if ($script:Shutdown) { Stop-Computer -Force } else { Restart-Computer -Force }
})
$btnClose.Add_Click({
    if ($script:Counting) {
        $rbTimer.Stop(); $script:Counting = $false; $btnClose.Text = '닫기'
        Add-Log '자동 재부팅 취소함'
        Set-Status "자동 재부팅을 취소했어요. [$($btnReboot.Text)]를 누르거나 나중에 직접 재부팅하세요." $orange
        return
    }
    $form.Close()
})
$form.Add_FormClosing({ param($s, $e) if (-not $btnClose.Enabled) { $e.Cancel = $true; [void][Windows.Forms.MessageBox]::Show($form, '진행 중에는 닫을 수 없어요. 끝날 때까지 기다려 주세요.', 'AS 조치') } })

$form.Add_Shown({
    [void](Show-Info)
    if (-not $isAdmin) { Add-Log '(시험 모드: 관리자 권한 없이 화면만 확인)' }
    if ($Remote -and -not $Screenshot) { $btnStart.Text = '자동 진행 중'; Start-Run }   # 원격은 바로 시작
    if ($Screenshot) {
        if ($Test) {
            Add-Log '시작 (시험)'; $script:Stage = 'hvci'; $script:Start = Get-Date; $mid = $false
            while ($script:Stage -ne 'done') {
                try { Invoke-Stage } catch { Stop-WithError -1 $_.Exception.Message }
                [Windows.Forms.Application]::DoEvents()
                if (-not $mid -and $script:Stage -eq 'install-wait' -and $script:Pct -gt 40) {
                    $mid = $true
                    try {
                        $b2 = New-Object Drawing.Bitmap($form.Width, $form.Height)
                        $form.DrawToBitmap($b2, (New-Object Drawing.Rectangle(0, 0, $form.Width, $form.Height)))
                        $b2.Save(($Screenshot -replace '\.png$', '_mid.png'))
                    } catch {}
                }
                Start-Sleep -Milliseconds 500
            }
        }
        $bmp = New-Object Drawing.Bitmap($form.Width, $form.Height)
        $form.DrawToBitmap($bmp, (New-Object Drawing.Rectangle(0, 0, $form.Width, $form.Height)))
        $bmp.Save($Screenshot); $btnClose.Enabled = $true; $form.Close()
    }
})
[void]$form.ShowDialog()
