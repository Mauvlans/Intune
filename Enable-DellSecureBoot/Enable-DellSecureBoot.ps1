<#
.SYNOPSIS
    Turns on UEFI Secure Boot on a Dell commercial PC from Windows, using Dell's built-in BIOS WMI interface.

.DESCRIPTION
    Intended to run as an Intune Win32 app (SYSTEM, 64-bit PowerShell). No Dell agent is required.

    Steps:
      1. Exit 0 if Secure Boot is already on.
      2. Stop if the PC isn't a Dell, isn't booting in UEFI mode, or doesn't expose Dell's BIOS WMI interface.
      3. Stop if a BIOS admin password is set and none was supplied.
      4. Suspend BitLocker for one reboot. Changing Secure Boot changes the TPM measurements
         (PCR 7), and without this step the next boot would ask for the BitLocker recovery key.
      5. Set the BIOS attribute SecureBoot=Enabled and read it back.
      6. Exit 3010 so Intune prompts for a restart. Secure Boot takes effect after the restart.

    Exit codes:
      0     Secure Boot already on (nothing to do)
      3010  Secure Boot set in BIOS, restart required
      10    Not a Dell PC
      11    Windows is not booting in UEFI mode (legacy/CSM). Convert with MBR2GPT and switch the BIOS to UEFI first.
      12    Dell BIOS WMI interface not available on this model or BIOS version (update the BIOS, or use Dell Command | Configure)
      13    BIOS admin password is set and no -BiosPassword was supplied
      14    Could not suspend BitLocker (aborted before changing the BIOS)
      20-26 Dell SetAttribute failed: 20 + Dell status (1 Failed, 2 Invalid Parameter, 3 Access Denied, 4 Not Supported, 5 Memory Error, 6 Protocol Error)
      27    BIOS still reports SecureBoot not Enabled after a successful set
      1     Unexpected error (see log)

    Log: %ProgramData%\Microsoft\IntuneManagementExtension\Logs\Enable-DellSecureBoot.log

.PARAMETER BiosPassword
    BIOS admin (setup) password, only needed if one is set. Anything passed on an Intune install
    command line is written to the IME logs, so use a password-protected fleet only with a
    one-off package and change the BIOS password afterwards.
#>
[CmdletBinding()]
param(
    [string]$BiosPassword
)

$ErrorActionPreference = 'Stop'
$LogDir  = Join-Path $env:ProgramData 'Microsoft\IntuneManagementExtension\Logs'
$LogFile = Join-Path $LogDir 'Enable-DellSecureBoot.log'

function Write-Log {
    param([string]$Message)
    $line = '{0} {1}' -f (Get-Date -Format 's'), $Message
    try {
        if (-not (Test-Path $LogDir)) { New-Item -Path $LogDir -ItemType Directory -Force | Out-Null }
        Add-Content -Path $LogFile -Value $line -Encoding UTF8
    } catch { }
    Write-Output $line
}

function Get-DellSecureBootAttribute {
    Get-CimInstance -Namespace 'root/dcim/sysman/biosattributes' -ClassName 'EnumerationAttribute' |
        Where-Object { $_.AttributeName -eq 'SecureBoot' } |
        Select-Object -First 1
}

try {
    Write-Log '--- Enable-DellSecureBoot start ---'

    # 1. Dell only
    $cs = Get-CimInstance -ClassName Win32_ComputerSystem
    Write-Log ("Device: {0} {1}" -f $cs.Manufacturer, $cs.Model)
    if ($cs.Manufacturer -notmatch 'Dell') {
        Write-Log 'Not a Dell PC. Exiting.'
        exit 10
    }

    # 2. Already on? Confirm-SecureBootUEFI throws on legacy-BIOS boots.
    try {
        $secureBootOn = Confirm-SecureBootUEFI
    } catch {
        Write-Log "Confirm-SecureBootUEFI failed: $($_.Exception.Message). Windows is not booting in UEFI mode."
        exit 11
    }
    if ($secureBootOn) {
        Write-Log 'Secure Boot is already on. Nothing to do.'
        exit 0
    }
    Write-Log 'Secure Boot is off. UEFI boot confirmed.'

    # 3. Dell BIOS WMI interface
    try {
        $attr = Get-DellSecureBootAttribute
    } catch {
        $attr = $null
        Write-Log "Dell BIOS WMI query failed: $($_.Exception.Message)"
    }
    if (-not $attr) {
        Write-Log 'Dell BIOS WMI interface (root/dcim/sysman/biosattributes) or the SecureBoot attribute is not available.'
        exit 12
    }
    Write-Log ("BIOS SecureBoot current value: {0} (possible: {1})" -f $attr.CurrentValue, ($attr.PossibleValue -join ', '))

    if ($attr.CurrentValue -eq 'Enabled') {
        Write-Log 'BIOS already set to Enabled but Windows still reports it off: restart pending.'
        exit 3010
    }

    $mode = Get-CimInstance -Namespace 'root/dcim/sysman/biosattributes' -ClassName 'EnumerationAttribute' -ErrorAction SilentlyContinue |
        Where-Object { $_.AttributeName -eq 'SecureBootMode' } | Select-Object -First 1
    if ($mode) { Write-Log "BIOS SecureBootMode: $($mode.CurrentValue)" }

    # 4. BIOS admin password
    $adminPwd = Get-CimInstance -Namespace 'root/dcim/sysman/wmisecurity' -ClassName 'PasswordObject' -ErrorAction SilentlyContinue |
        Where-Object { $_.NameId -eq 'Admin' } | Select-Object -First 1
    $pwdSet = ($adminPwd -and [int]$adminPwd.IsPasswordSet -eq 1)
    Write-Log "BIOS admin password set: $pwdSet"
    if ($pwdSet -and [string]::IsNullOrEmpty($BiosPassword)) {
        Write-Log 'A BIOS admin password is set and no -BiosPassword was supplied. Aborting without changes.'
        exit 13
    }

    # 5. Suspend BitLocker for one reboot (before touching the BIOS)
    $suspended = $false
    $bl = $null
    try { $bl = Get-BitLockerVolume -MountPoint $env:SystemDrive -ErrorAction Stop } catch { Write-Log "Get-BitLockerVolume: $($_.Exception.Message)" }
    if ($bl -and "$($bl.ProtectionStatus)" -eq 'On') {
        try {
            Suspend-BitLocker -MountPoint $env:SystemDrive -RebootCount 1 -ErrorAction Stop | Out-Null
            $suspended = $true
            Write-Log 'BitLocker suspended for 1 reboot.'
        } catch {
            Write-Log "Could not suspend BitLocker: $($_.Exception.Message). Aborting without changes."
            exit 14
        }
    } else {
        Write-Log 'BitLocker protection is not on for the OS drive. No suspend needed.'
    }

    # 6. Set SecureBoot=Enabled
    $bai = Get-CimInstance -Namespace 'root/dcim/sysman/biosattributes' -ClassName 'BIOSAttributeInterface' | Select-Object -First 1
    if ($pwdSet) {
        $bytes = (New-Object System.Text.UTF8Encoding).GetBytes($BiosPassword)
        $methodArgs = @{ SecType = [uint32]1; SecHndCount = [uint32]$bytes.Length; SecHandle = [byte[]]$bytes; AttributeName = 'SecureBoot'; AttributeValue = 'Enabled' }
    } else {
        $methodArgs = @{ SecType = [uint32]0; SecHndCount = [uint32]0; SecHandle = [byte[]]@(); AttributeName = 'SecureBoot'; AttributeValue = 'Enabled' }
    }
    $result = Invoke-CimMethod -InputObject $bai -MethodName 'SetAttribute' -Arguments $methodArgs
    $status = [int]$result.Status
    Write-Log "SetAttribute SecureBoot=Enabled returned status $status"

    if ($status -ne 0) {
        if ($suspended) {
            try { Resume-BitLocker -MountPoint $env:SystemDrive -ErrorAction Stop | Out-Null; Write-Log 'BitLocker resumed.' } catch { Write-Log "Resume-BitLocker failed: $($_.Exception.Message)" }
        }
        exit (20 + $status)
    }

    # 7. Read back from the BIOS
    $after = Get-DellSecureBootAttribute
    Write-Log "BIOS SecureBoot value after set: $($after.CurrentValue)"
    if ($after.CurrentValue -ne 'Enabled') {
        if ($suspended) {
            try { Resume-BitLocker -MountPoint $env:SystemDrive -ErrorAction Stop | Out-Null; Write-Log 'BitLocker resumed.' } catch { Write-Log "Resume-BitLocker failed: $($_.Exception.Message)" }
        }
        exit 27
    }

    Write-Log 'Secure Boot enabled in BIOS. Restart required.'
    exit 3010
}
catch {
    Write-Log "Unexpected error: $($_.Exception.Message)"
    exit 1
}
