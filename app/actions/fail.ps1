# Example action: a process that writes to stderr and exits non-zero, so the UI shows a failed job.
Register-NwAction -Name fail -Label 'Fail on purpose' -Description 'Writes an error and exits with code 7.' `
    -Plan { param($A) @{ Script = "Write-Output 'about to fail'; [Console]::Error.WriteLine('something went wrong'); exit 7" } }
