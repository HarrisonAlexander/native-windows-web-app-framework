# The app window: a WinForms form hosting a WebView2 control on the server's tokened URL.
# Started hidden by core\Window.ps1 under Windows PowerShell 5.1 with -STA. The form sends the server's heartbeat itself,
# so a minimized window (whose page timers Chromium throttles) never lets the server time out. If WebView2 cannot start,
# it opens the default browser at the same URL instead and exits.
param(
    [Parameter(Mandatory)][string]$Url,
    [Parameter(Mandatory)][string]$DataDir,
    [string]$Icon,
    [string]$Title = 'NativeApp'
)
$ErrorActionPreference = 'Stop'

function Open-NwBrowserFallback { Start-Process $Url }

try {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    Add-Type -Namespace Nw -Name WindowNative -MemberDefinition @'
[DllImport("kernel32", SetLastError = true, CharSet = CharSet.Unicode)] public static extern IntPtr LoadLibrary(string path);
[DllImport("user32")] public static extern bool SetProcessDpiAwarenessContext(IntPtr value);
[DllImport("shell32", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string id);
[DllImport("dwmapi")] public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);
'@
    # Own taskbar entry and icon (not grouped under Windows PowerShell); crisp on high-DPI screens (per-monitor v2).
    [void][Nw.WindowNative]::SetCurrentProcessExplicitAppUserModelID("$Title.App")
    try { [void][Nw.WindowNative]::SetProcessDpiAwarenessContext([IntPtr]-4) } catch {}

    # The loader for this process's architecture first, so the SDK's DllImport finds it already loaded.
    $lib = Join-Path $PSScriptRoot 'lib'
    $arch = switch ($env:PROCESSOR_ARCHITECTURE) { 'ARM64' { 'arm64' } 'x86' { 'x86' } default { 'x64' } }
    if ([Nw.WindowNative]::LoadLibrary((Join-Path $lib "$arch\WebView2Loader.dll")) -eq [IntPtr]::Zero) { throw "WebView2Loader ($arch) did not load" }
    Add-Type -Path (Join-Path $lib 'Microsoft.Web.WebView2.Core.dll'), (Join-Path $lib 'Microsoft.Web.WebView2.WinForms.dll')
} catch {
    Open-NwBrowserFallback; exit 1
}

[Windows.Forms.Application]::EnableVisualStyles()
$form = New-Object Windows.Forms.Form
$form.Text = $Title
$form.StartPosition = 'CenterScreen'
$form.BackColor = [Drawing.Color]::FromArgb(17, 20, 24)   # = --bg in ui\app.css, so there is no white flash
$scale = $form.DeviceDpi / 96
$form.ClientSize = New-Object Drawing.Size ([int](1200 * $scale)), ([int](780 * $scale))
$form.MinimumSize = New-Object Drawing.Size ([int](640 * $scale)), ([int](420 * $scale))
if ($Icon -and (Test-Path -LiteralPath $Icon)) { $form.Icon = New-Object Drawing.Icon $Icon }
# Dark title bar to match the UI (DWMWA_USE_IMMERSIVE_DARK_MODE; ignored before Windows 10 20H1).
$form.add_HandleCreated({ $on = 1; [void][Nw.WindowNative]::DwmSetWindowAttribute($form.Handle, 20, [ref]$on, 4) })

$view = New-Object Microsoft.Web.WebView2.WinForms.WebView2
$view.Dock = 'Fill'
$view.DefaultBackgroundColor = $form.BackColor
$props = New-Object Microsoft.Web.WebView2.WinForms.CoreWebView2CreationProperties
$props.UserDataFolder = $DataDir
$view.CreationProperties = $props
$form.Controls.Add($view)

$view.add_CoreWebView2InitializationCompleted({
    param($s, $e)
    if (-not $e.IsSuccess) { Open-NwBrowserFallback; $form.Close(); return }
    $core = $view.CoreWebView2
    $core.Settings.IsPasswordAutosaveEnabled = $false   # never offer to save a secret typed into the app
    $core.Settings.IsGeneralAutofillEnabled = $false
    $core.Settings.IsStatusBarEnabled = $false
    $core.Settings.AreDevToolsEnabled = $false          # set $true while developing the UI (F12)
    # Links that open a new window (target=_blank) go to the user's browser, not a second WebView2 window.
    $core.add_NewWindowRequested({ param($s, $e) $e.Handled = $true; Start-Process $e.Uri })
    # The page title becomes the window title.
    $core.add_DocumentTitleChanged({ if ($view.CoreWebView2.DocumentTitle) { $form.Text = $view.CoreWebView2.DocumentTitle } })
    $core.Navigate($Url)
})
$form.add_Shown({ [void]$view.EnsureCoreWebView2Async($null) })

# Heartbeat: polled tasks, no callbacks (a PowerShell scriptblock must not run on a thread-pool thread). If the server
# has been unreachable for ~30 s it is gone, and so is this window.
$token = if ($Url -match '[?&]t=([^&]+)') { [Uri]::UnescapeDataString($Matches[1]) }
$beatUri = New-Object Uri ([Uri]$Url), '/api/heartbeat'
$script:beat = $null; $script:misses = 0
$timer = New-Object Windows.Forms.Timer
$timer.Interval = 3000
$timer.add_Tick({
    if ($script:beat) {
        if ($script:beat.IsCompleted -and -not $script:beat.IsFaulted -and -not $script:beat.IsCanceled) { $script:misses = 0 }
        else { $script:misses++ }
        if (-not $script:beat.IsCompleted) { return }
    }
    if ($script:misses -ge 10) { $form.Close(); return }
    $wc = New-Object Net.WebClient
    $wc.Proxy = $null
    $wc.Headers['X-NW-Token'] = $token
    $script:beat = $wc.DownloadStringTaskAsync($beatUri)
})
$timer.Start()

[Windows.Forms.Application]::Run($form)
$timer.Stop()
$view.Dispose()
