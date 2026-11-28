# Example action: a child PowerShell process that streams numbered lines. Try Cancel half-way.
Register-NwAction -Name count -Label 'Count slowly' `
    -Description 'Prints 1..N, one line every half second (child process; cancellable).' `
    -Parameters @(@{ name = 'to'; label = 'Count to'; type = 'int'; default = 10 }) `
    -Plan {
        param($A)
        if ($A.to -lt 1 -or $A.to -gt 1000) { throw [ArgumentException]"'to' must be 1..1000" }
        @{ Script = "1..$($A.to) | ForEach-Object { `"line `$_ of $($A.to)`"; Start-Sleep -Milliseconds 500 }" }
    }
