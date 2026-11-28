# Example action needing Approve / Deny first (-Confirm), running in-process (-Run) instead of in a child process.
Register-NwAction -Name clean-scratch -Label 'Clean scratch folder' -Confirm `
    -Description 'Deletes leftover files in data\t\tmp. Asks first.' `
    -Run {
        param($Job, $A)
        $dir = Join-Path $NwState.DataDir 't\tmp'
        $files = @(Get-ChildItem -LiteralPath $dir -Recurse -File -Force -ErrorAction SilentlyContinue)
        foreach ($f in $files) {
            if ($Job.cancel_requested) { return 1 }
            Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
            Write-NwJobOutput $Job "deleted $($f.Name)"
        }
        Write-NwJobOutput $Job "$($files.Count) file(s) removed."
        0
    }
