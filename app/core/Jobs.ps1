# Jobs: run a registered Action in the background and stream its output to the UI. Demonstrates every long-work pattern:
#   - background runspace per job (Start-NwBackground), so the HTTP request returns at once (202)
#   - optional Approve / Deny: the job's runspace blocks until the UI posts a decision
#   - a child process with stdout/stderr streamed line by line as events, or an in-process Run scriptblock
#   - Cancel at any point: kills the child's whole process tree
#
# Events: job_started {id, action, label, command, confirm} -> [job_confirm {id} -> job_decided {id, decision}]
#         -> job_output {id, line}* -> job_done {id, status, exit_code, message}
# status: pending -> awaiting_confirm -> running -> ok | failed | error | denied | cancelled
#
# Add an action: a file in app\actions\ calling Register-NwAction (see the examples there).

$script:NwActions = [ordered]@{}

function Register-NwAction {
    <# -Plan { param($A) ... } returns ONE of:
         @{ Script = '<PowerShell text>' }          run in a child powershell.exe 5.1 (-File, so stderr stays plain text)
         @{ FilePath = 'x.exe'; ArgumentList = @() } run any program
       -Run { param($Job, $A) ... } instead runs in the job's own runspace; write lines with Write-NwJobOutput, return an exit code.
       -Parameters: @( @{ name; label; type = 'string'|'int'; default } ) - the UI draws a field for each; $A holds the values.
       -Confirm: always ask Approve / Deny first (setting jobs.confirm_all asks for every action). #>
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Label, [string]$Description = '',
        [object[]]$Parameters = @(), [switch]$Confirm, [scriptblock]$Plan, [scriptblock]$Run)
    if (-not $Plan -and -not $Run) { throw "action '$Name' needs -Plan or -Run" }
    $script:NwActions[$Name] = [pscustomobject]@{ Name = $Name; Label = $Label; Description = $Description
        Parameters = $Parameters; Confirm = [bool]$Confirm; Plan = $Plan; Run = $Run }
}

function Get-NwAction([string]$Name) { if ($Name) { $script:NwActions[$Name] } else { @($script:NwActions.Values) } }

function ConvertTo-NwActionArguments($Action, $Given) {
    <# Declared parameters only, defaults filled in, ints coerced. Throws [ArgumentException] on a bad value. #>
    $out = @{}
    foreach ($p in $Action.Parameters) {
        $v = $p.default
        if ($Given -and ($Given.PSObject.Properties.Name -contains $p.name)) { $v = $Given.($p.name) }
        if ($p.type -eq 'int') {
            $n = 0
            if (-not [int]::TryParse([string]$v, [ref]$n)) { throw [ArgumentException]"'$($p.name)' must be a whole number" }
            $v = $n
        } else { $v = [string]$v }
        $out[$p.name] = $v
    }
    $out
}

function ConvertTo-NwArgumentString([string[]]$ArgumentList) {
    <# Quotes arguments for ProcessStartInfo.Arguments (MSVCRT rules). #>
    ($ArgumentList | ForEach-Object {
        if ($_ -eq '') { '""' }
        elseif ($_ -notmatch '[\s"]') { $_ }
        else { '"' + (($_ -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"' }
    }) -join ' '
}

function New-NwJob {
    <# Creates the job record and starts its runspace. Returns the record. Throws [ArgumentException] on bad input. #>
    param([Parameter(Mandatory)][string]$ActionName, $Arguments)
    $action = Get-NwAction $ActionName
    if (-not $action) { throw [ArgumentException]"unknown action '$ActionName'" }
    $a = ConvertTo-NwActionArguments $action $Arguments
    $id = 'j' + [guid]::NewGuid().ToString('N').Substring(0, 8)
    $confirm = $action.Confirm -or [bool](Get-NwSetting jobs confirm_all)
    $plan = if ($action.Plan) { & $action.Plan $a } else { $null }
    $display = if (-not $plan) { "$($action.Label) (in-process)" }
        elseif ($plan.Script) { $plan.Script.Trim() }
        else { "$($plan.FilePath) $(ConvertTo-NwArgumentString $plan.ArgumentList)" }
    $rec = [hashtable]::Synchronized(@{ id = $id; action = $ActionName; label = $action.Label; command = $display; confirm = $confirm
        arguments = $a; plan = $plan; status = 'pending'; decision = $null; process_id = $null; cancel_requested = $false
        exit_code = $null; started = [DateTime]::UtcNow.ToString('o'); ended = $null })
    $NwState.Jobs[$id] = $rec
    Remove-NwOldJobs
    Add-NwEvent 'job_started' @{ id = $id; action = $ActionName; label = $action.Label; command = $display; confirm = $confirm }
    [void](Start-NwBackground -Command 'Invoke-NwJob' -Parameters @{ Id = $id } -Key $id)
    $rec
}

function Invoke-NwJob {
    <# Runs in the job's own runspace. Never throws: every outcome ends in job_done. #>
    param([Parameter(Mandatory)][string]$Id)
    $rec = $NwState.Jobs[$Id]
    $status = 'error'; $code = $null; $message = $null
    try {
        if ($rec.confirm) {
            $rec.status = 'awaiting_confirm'
            Add-NwEvent 'job_confirm' @{ id = $Id }
            while (-not $rec.decision) {
                if ($NwState.Stop) { $rec.decision = 'denied'; break }
                Start-Sleep -Milliseconds 100
            }
            Add-NwEvent 'job_decided' @{ id = $Id; decision = $rec.decision }
            if ($rec.decision -ne 'approved') { $status = $rec.decision; return }
        }
        if ($rec.cancel_requested) { $status = 'cancelled'; return }
        $rec.status = 'running'
        $action = Get-NwAction $rec.action
        $code = if ($action.Run) { [int](& $action.Run $rec $rec.arguments | Select-Object -Last 1) } else { Invoke-NwJobProcess $rec }
        $status = if ($rec.cancel_requested) { 'cancelled' } elseif ($code -eq 0) { 'ok' } else { 'failed' }
    } catch {
        $status = if ($rec.cancel_requested) { 'cancelled' } else { 'error' }
        $message = $_.Exception.Message
        Write-NwLog "job $Id ($($rec.action)) failed: $message"
    } finally {
        $rec.status = $status; $rec.exit_code = $code; $rec.ended = [DateTime]::UtcNow.ToString('o')
        $scratch = Get-NwScratchDir $Id
        if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
        Add-NwEvent 'job_done' @{ id = $Id; status = $status; exit_code = $code; message = $message }
    }
}

function Write-NwJobOutput($Job, [AllowEmptyString()][string]$Line) { Add-NwEvent 'job_output' @{ id = $Job.id; line = $Line } }

function Invoke-NwJobProcess($Job) {
    <# Runs the job's plan hidden, streams stdout+stderr lines as job_output, returns the exit code. #>
    $plan = $Job.plan
    if ($plan.Script) {
        $dir = (New-Item -ItemType Directory -Force (Get-NwScratchDir $Job.id)).FullName
        $file = Join-Path $dir 'job.ps1'
        # UTF-8 output so non-ASCII text survives the pipe; the BOM makes 5.1 read the script itself as UTF-8.
        [IO.File]::WriteAllText($file, "[Console]::OutputEncoding = [Text.Encoding]::UTF8`r`n$($plan.Script)", [Text.UTF8Encoding]::new($true))
        $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $argList = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'RemoteSigned', '-File', $file)
    } else { $exe = $plan.FilePath; $argList = @($plan.ArgumentList) }
    $psi = [Diagnostics.ProcessStartInfo]::new($exe, (ConvertTo-NwArgumentString $argList))
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.RedirectStandardInput = $true
    if ($plan.Script) { $psi.StandardOutputEncoding = $psi.StandardErrorEncoding = [Text.Encoding]::UTF8 }
    $psi.WorkingDirectory = if ($plan.WorkingDirectory) { $plan.WorkingDirectory } else { $NwState.DataDir }
    $p = [Diagnostics.Process]::Start($psi)
    $p.StandardInput.Close()
    $Job.process_id = $p.Id
    if ($Job.cancel_requested) { Stop-NwProcessTree $p.Id }   # a Cancel that arrived before the process existed
    $errTask = $p.StandardError.ReadToEndAsync()   # drained concurrently so a chatty stderr can't deadlock stdout
    while ($null -ne ($line = $p.StandardOutput.ReadLine())) { Write-NwJobOutput $Job $line }
    $p.WaitForExit()
    foreach ($l in ($errTask.Result -split "`r?`n")) { if ($l) { Write-NwJobOutput $Job $l } }
    $p.ExitCode
}

function Set-NwJobDecision {
    <# A UI action on a job. Returns @{ Status (HTTP); Body }. approve | deny while awaiting; cancel while awaiting or running. #>
    param([Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][ValidateSet('approve', 'deny', 'cancel')][string]$Action)
    $rec = $NwState.Jobs[$Id]
    if (-not $rec) { return @{ Status = 404; Body = @{ error = "no job '$Id'" } } }
    [Threading.Monitor]::Enter($NwState.Lock)
    try {
        if ($rec.status -eq 'awaiting_confirm' -and -not $rec.decision) {
            $rec.decision = @{ approve = 'approved'; deny = 'denied'; cancel = 'cancelled' }[$Action]
            return @{ Status = 200; Body = @{ id = $Id; decision = $rec.decision } }
        }
        if ($Action -ne 'cancel' -or $rec.status -notin 'pending', 'running') {
            return @{ Status = 409; Body = @{ id = $Id; status = $rec.status; error = "job is $($rec.status)" } }
        }
        $rec.cancel_requested = $true
    } finally { [Threading.Monitor]::Exit($NwState.Lock) }
    Stop-NwJob $Id
    @{ Status = 200; Body = @{ id = $Id; cancelled = $true } }
}

function Stop-NwJob([string]$Id) {
    $rec = $NwState.Jobs[$Id]
    if (-not $rec) { return }
    $rec.cancel_requested = $true
    if ($rec.process_id) { Stop-NwProcessTree ([int]$rec.process_id) }
}

function Stop-NwProcessTree([int]$Id) {
    <# Kills a process we started and every descendant. Root first so it can't start anything new; repeated because a
       child may be mid-spawn; descendants must be newer than the root (guards against PID reuse). #>
    $since = [DateTime]::Now.AddDays(-1)
    try { $since = (Get-Process -Id $Id -ErrorAction Stop).StartTime } catch {}
    try { Stop-Process -Id $Id -Force -ErrorAction Stop } catch {}
    for ($round = 0; $round -lt 5; $round++) {
        $all = @(Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, CreationDate -ErrorAction SilentlyContinue)
        $tree = [Collections.Generic.HashSet[int]]::new(); [void]$tree.Add($Id)
        do {
            $added = $false
            foreach ($p in $all) {
                if ($tree.Contains([int]$p.ParentProcessId) -and -not $tree.Contains([int]$p.ProcessId) -and $p.CreationDate -ge $since) {
                    [void]$tree.Add([int]$p.ProcessId); $added = $true
                }
            }
        } while ($added)
        [void]$tree.Remove($Id)
        if (-not $tree.Count) { break }
        foreach ($procId in $tree) { try { Stop-Process -Id $procId -Force -ErrorAction Stop } catch {} }
        Start-Sleep -Milliseconds 100
    }
}

function Get-NwJobView($Rec) {
    @{ id = $Rec.id; action = $Rec.action; label = $Rec.label; command = $Rec.command; confirm = $Rec.confirm; status = $Rec.status
        decision = $Rec.decision; exit_code = $Rec.exit_code; started = $Rec.started; ended = $Rec.ended }
}

function Remove-NwOldJobs {
    $keep = [int](Get-NwSetting jobs keep_last)
    $done = @($NwState.Jobs.Values | Where-Object { $_.ended } | Sort-Object { $_.ended } -Descending)
    foreach ($r in ($done | Select-Object -Skip $keep)) { $NwState.Jobs.Remove($r.id) }
}
