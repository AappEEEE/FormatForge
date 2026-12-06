# Desk.ps1 鈥?妗岄潰灏忓伐鍏凤紙涓嶄緷璧?Windows-MCP锛?# 鐢ㄦ硶锛?#   pwsh -File tools\desk.ps1 -Action shot   -Out tmp\a.png -X 0 -Y 0 -W 2560 -H 1600
#   pwsh -File tools\desk.ps1 -Action focus  -Title "*Gemini*"
#   pwsh -File tools\desk.ps1 -Action click  -X 1400 -Y 857
#   pwsh -File tools\desk.ps1 -Action paste  -Title "path\to\text.txt"
#   pwsh -File tools\desk.ps1 -Action keys   -Keys "^+o"
#   pwsh -File tools\desk.ps1 -Action copyall

param(
    [Parameter(Mandatory = $true)][string]$Action,
    [int]$X = 0,
    [int]$Y = 0,
    [int]$W = 2560,
    [int]$H = 1600,
    [string]$Out = "",
    [string]$Title = "",
    [string]$Keys = "",
    [string]$Text = ""
)

Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public class Desk {
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, uint data, UIntPtr extra);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern int GetWindowTextW(IntPtr hWnd, System.Text.StringBuilder text, int max);
}
'@ -ErrorAction SilentlyContinue

[Desk]::SetProcessDPIAware() | Out-Null

function Get-TargetWindow([string]$pattern) {
    $list = Get-Process | Where-Object { $_.MainWindowTitle }
    if ([string]::IsNullOrWhiteSpace($pattern)) { return $null }
    return $list | Where-Object { $_.MainWindowTitle -like $pattern } | Select-Object -First 1
}

function Focus-Window($proc) {
    if (-not $proc) { throw "window not found: $Title" }
    [Desk]::ShowWindow($proc.MainWindowHandle, 3) | Out-Null
    [Desk]::BringWindowToTop($proc.MainWindowHandle) | Out-Null
    [Desk]::SetForegroundWindow($proc.MainWindowHandle) | Out-Null
    Start-Sleep -Milliseconds 400
}

function Take-Shot([string]$path, [int]$x, [int]$y, [int]$w, [int]$h) {
    $dir = Split-Path -Parent $path
    if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $bmp = New-Object System.Drawing.Bitmap($w, $h)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($x, $y, 0, 0, (New-Object System.Drawing.Size($w, $h)))
    $g.Dispose()
    $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    "saved $path ($w x $h)"
}

switch ($Action.ToLower()) {
    "shot" { Take-Shot $Out $X $Y $W $H }
    "focus" {
        $p = Get-TargetWindow $Title
        Focus-Window $p
        "focused: $($p.Id) $($p.MainWindowTitle)"
    }
    "click" {
        [Desk]::SetCursorPos($X, $Y) | Out-Null
        Start-Sleep -Milliseconds 120
        [Desk]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)
        Start-Sleep -Milliseconds 60
        [Desk]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
        "clicked $X,$Y"
    }
    "clicktype" {
        [Desk]::SetCursorPos($X, $Y) | Out-Null
        Start-Sleep -Milliseconds 120
        [Desk]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)
        Start-Sleep -Milliseconds 60
        [Desk]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
        Start-Sleep -Milliseconds 250
        Set-Clipboard -Value ([IO.File]::ReadAllText((Resolve-Path -LiteralPath $Text), [Text.Encoding]::UTF8))
        Start-Sleep -Milliseconds 200
        [System.Windows.Forms.SendKeys]::SendWait("^v")
        "pasted into $X,$Y"
    }
    "paste" {
        # -Title 浣滀负鏂囨湰鏂囦欢璺緞锛?Text 閲屽彲鍐欒婵€娲荤殑绐楀彛鏍囬
        if ($Text) { Focus-Window (Get-TargetWindow $Text) }
        Set-Clipboard -Value ([IO.File]::ReadAllText((Resolve-Path -LiteralPath $Title), [Text.Encoding]::UTF8))
        Start-Sleep -Milliseconds 250
        [System.Windows.Forms.SendKeys]::SendWait("^v")
        "pasted from $Title"
    }
    "keys" {
        [System.Windows.Forms.SendKeys]::SendWait($Keys)
        "sent $Keys"
    }
    "copyall" {
        [System.Windows.Forms.SendKeys]::SendWait("^a")
        Start-Sleep -Milliseconds 300
        [System.Windows.Forms.SendKeys]::SendWait("^c")
        Start-Sleep -Milliseconds 400
        $clip = Get-Clipboard -Raw
        "clipboard chars: $($clip.Length)"
        $clip
    }
    "windows" {
        Get-Process | Where-Object { $_.MainWindowTitle } |
            Select-Object Id, ProcessName, MainWindowTitle | Format-Table -AutoSize | Out-String
    }
    default { "unknown action: $Action" }
}

