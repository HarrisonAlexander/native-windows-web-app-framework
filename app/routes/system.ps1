# Example read-only data route: facts about this machine for the side panel (GET /api/system).

function Test-NwElevated {
    ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

Register-NwRoute GET '^/api/system$' {
    param($Http)
    $os = Get-CimInstance Win32_OperatingSystem -Property Caption, BuildNumber, LastBootUpTime -ErrorAction SilentlyContinue
    $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue
    $uptime = $null
    if ($os) { $uptime = [math]::Round(((Get-Date) - $os.LastBootUpTime).TotalDays, 1) }
    Send-NwJson $Http 200 @{
        computer        = $env:COMPUTERNAME
        user            = $env:USERNAME
        os              = $os.Caption
        display_version = $cv.DisplayVersion
        build           = $os.BuildNumber
        uptime_days     = $uptime
        elevated        = [bool](Test-NwElevated)
        powershell      = "$($PSVersionTable.PSVersion)"
        webview2        = Get-NwWebView2Version
        data_dir        = $NwState.DataDir
        version         = $NwState.Version
    }
}
