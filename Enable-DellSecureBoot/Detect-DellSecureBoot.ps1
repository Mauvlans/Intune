<#
.SYNOPSIS
    Intune Win32 app detection script for Enable-DellSecureBoot.

.DESCRIPTION
    Detected (exit 0 with output) when either:
      - Windows reports Secure Boot is on, or
      - the Dell BIOS already has SecureBoot=Enabled (set, waiting for the restart).
    Otherwise nothing is written and the script exits 1 (not detected).
#>
try {
    if (Confirm-SecureBootUEFI) {
        Write-Output 'Secure Boot is on.'
        exit 0
    }
} catch { }

try {
    $attr = Get-CimInstance -Namespace 'root/dcim/sysman/biosattributes' -ClassName 'EnumerationAttribute' -ErrorAction Stop |
        Where-Object { $_.AttributeName -eq 'SecureBoot' } | Select-Object -First 1
    if ($attr -and $attr.CurrentValue -eq 'Enabled') {
        Write-Output 'Secure Boot enabled in BIOS, restart pending.'
        exit 0
    }
} catch { }

exit 1
