# Example action: a one-shot child process whose output is a table.
Register-NwAction -Name processes -Label 'Top processes' -Description 'The 15 processes using the most memory.' `
    -Plan {
        param($A)
        @{ Script = 'Get-Process | Sort-Object WorkingSet64 -Descending | Select-Object -First 15 Name, Id, @{ n = "MB"; e = { [math]::Round($_.WorkingSet64 / 1MB) } } | Format-Table -AutoSize | Out-String -Width 200' }
    }
