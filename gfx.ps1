# Intel 7th-10th Gen graphics fix: turn off Memory Integrity + clean install Intel driver 31.0.101.2145
# Run (Win+R):  powershell "[Net.ServicePointManager]::SecurityProtocol=3072;iex(irm <this file's URL>)"
# The driver is downloaded from Intel's official site and checked (SHA-256 + Intel signature) before install.
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$base = 'https://raw.githubusercontent.com/jjjjjbbang-a11y/intel-gfx-fix/main'
$me = New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'Asking for administrator permission...'
    Start-Process powershell.exe -Verb RunAs -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -Command "[Net.ServicePointManager]::SecurityProtocol=3072;iex(irm ' + $base + '/gfx.ps1)"')
} else {
    $d = 'C:\ProgramData\IntelGfxAS'
    New-Item -ItemType Directory -Force $d | Out-Null
    Write-Host 'Downloading the fix tool ...'
    (New-Object Net.WebClient).DownloadFile("$base/as_setup.ps1", "$d\as_setup.ps1")
    Start-Process powershell.exe -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $d + '\as_setup.ps1" -Web')
    Write-Host 'Started.'
}
