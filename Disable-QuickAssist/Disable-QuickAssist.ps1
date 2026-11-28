<#
.SYNOPSIS
    Removes and blocks Microsoft Quick Assist on a Windows 10/11 device.

.DESCRIPTION
    Quick Assist is a Microsoft Store app (MicrosoftCorporationII.QuickAssist). There is no
    CSP / Settings Catalog / GPO switch for it. This script applies Microsoft's documented
    approach plus an app-control layer:

      1. Uninstall  - removes the app for all users and de-provisions it from the image.
      2. AppLocker  - merges a Packaged-app DENY rule for Quick Assist (plus an allow-all
                      signed packaged apps rule so nothing else is affected) so a Store
                      reinstall cannot run. Starts the AppIDSvc service.
      3. Network    - sinkholes remoteassistance.support.services.microsoft.com in the
                      hosts file so Quick Assist cannot establish a session.

    Each layer can be skipped. Run as SYSTEM or an elevated admin (Intune platform script /
    remediation runs as SYSTEM, 64-bit).

.PARAMETER SkipUninstall
    Do not remove the app.
.PARAMETER SkipAppLocker
    Do not add the AppLocker deny rule.
.PARAMETER SkipHostsBlock
    Do not modify the hosts file.
.PARAMETER LogPath
    Log file. Default: %ProgramData%\QuickAssistBlock\Disable-QuickAssist.log

.EXAMPLE
    .\Disable-QuickAssist.ps1
.EXAMPLE
    .\Disable-QuickAssist.ps1 -SkipHostsBlock -WhatIf
.NOTES
    Exit 0 = success, 1 = one or more layers failed.
    Undo with Restore-QuickAssist.ps1.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [switch]$SkipUninstall,
    [switch]$SkipAppLocker,
    [switch]$SkipHostsBlock,
    [string]$LogPath = "$env:ProgramData\QuickAssistBlock\Disable-QuickAssist.log"
)

$ErrorActionPreference = 'Stop'
$PackageName  = 'MicrosoftCorporationII.QuickAssist'
$Publisher    = 'CN=Microsoft Corporation, O=Microsoft Corporation, L=Redmond, S=Washington, C=US'
$BlockHost    = 'remoteassistance.support.services.microsoft.com'
$HostsMarker  = '# QuickAssistBlock'
$DenyRuleId   = '7c1f0b5e-9a43-4d6e-b0a1-5a2f6c3e9d11'   # fixed IDs = idempotent merges
$AllowRuleId  = 'a9e3d2c4-1b7f-4f0e-8c55-3d6b2e1f4a70'
$failed       = $false

function Write-QALog([string]$Message, [string]$Level = 'INFO') {
    $line = '{0} [{1}] {2}' -f (Get-Date -Format s), $Level, $Message
    Write-Output $line
    try {
        $dir = Split-Path $LogPath
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        Add-Content -Path $LogPath -Value $line
    } catch { Write-Verbose "Log write failed: $_" }
}

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-QALog 'Must run elevated (admin or SYSTEM).' 'ERROR'; exit 1
}
if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
    Write-QALog 'Running as 32-bit on 64-bit OS; run in 64-bit PowerShell (Intune: "Run script in 64-bit host" = Yes).' 'ERROR'; exit 1
}

# 1. Uninstall ---------------------------------------------------------------
if (-not $SkipUninstall) {
    try {
        $installed = @(Get-AppxPackage -AllUsers -Name $PackageName)
        foreach ($p in $installed) {
            if ($PSCmdlet.ShouldProcess($p.PackageFullName, 'Remove-AppxPackage -AllUsers')) {
                Remove-AppxPackage -Package $p.PackageFullName -AllUsers
                Write-QALog "Removed $($p.PackageFullName)"
            }
        }
        if (-not $installed) { Write-QALog 'Quick Assist not installed for any user.' }

        $prov = @(Get-AppxProvisionedPackage -Online | Where-Object DisplayName -eq $PackageName)
        foreach ($p in $prov) {
            if ($PSCmdlet.ShouldProcess($p.PackageName, 'Remove-AppxProvisionedPackage')) {
                Remove-AppxProvisionedPackage -Online -PackageName $p.PackageName | Out-Null
                Write-QALog "De-provisioned $($p.PackageName)"
            }
        }
        if (-not $prov) { Write-QALog 'Quick Assist not provisioned.' }
    } catch { Write-QALog "Uninstall failed: $_" 'ERROR'; $failed = $true }
}

# 2. AppLocker -----------------------------------------------------------------
if (-not $SkipAppLocker) {
    try {
        $xml = @"
<AppLockerPolicy Version="1">
  <RuleCollection Type="Appx" EnforcementMode="Enabled">
    <FilePublisherRule Id="$AllowRuleId" Name="QuickAssistBlock: allow all signed packaged apps" Description="Keeps other packaged apps working once the Appx collection has rules." UserOrGroupSid="S-1-1-0" Action="Allow">
      <Conditions><FilePublisherCondition PublisherName="*" ProductName="*" BinaryName="*"><BinaryVersionRange LowSection="0.0.0.0" HighSection="*" /></FilePublisherCondition></Conditions>
    </FilePublisherRule>
    <FilePublisherRule Id="$DenyRuleId" Name="QuickAssistBlock: deny Quick Assist" Description="Blocks Microsoft Quick Assist." UserOrGroupSid="S-1-1-0" Action="Deny">
      <Conditions><FilePublisherCondition PublisherName="$Publisher" ProductName="$PackageName" BinaryName="*"><BinaryVersionRange LowSection="0.0.0.0" HighSection="*" /></FilePublisherCondition></Conditions>
    </FilePublisherRule>
  </RuleCollection>
</AppLockerPolicy>
"@
        $tmp = Join-Path $env:TEMP 'QuickAssistBlock-AppLocker.xml'
        Set-Content -Path $tmp -Value $xml -Encoding UTF8
        if ($PSCmdlet.ShouldProcess('Local AppLocker policy', 'Merge Appx deny rule')) {
            Set-AppLockerPolicy -XmlPolicy $tmp -Merge
            Set-Service -Name AppIDSvc -StartupType Automatic -ErrorAction SilentlyContinue
            & sc.exe config AppIDSvc start= auto | Out-Null   # Set-Service can be denied on AppIDSvc
            Start-Service -Name AppIDSvc -ErrorAction SilentlyContinue
            # Effective policy lags the merge by a few seconds - poll before declaring failure.
            $found = $false
            for ($i = 0; $i -lt 12 -and -not $found; $i++) {
                $eff = [xml](Get-AppLockerPolicy -Effective -Xml)
                if ($eff.SelectSingleNode("//FilePublisherRule[@Id='$DenyRuleId']")) { $found = $true }
                else { Start-Sleep -Seconds 5 }
            }
            if ($found) {
                Write-QALog 'AppLocker deny rule present in effective policy.'
            } else {
                $loc = [xml](Get-AppLockerPolicy -Local -Xml)
                if ($loc.SelectSingleNode("//FilePublisherRule[@Id='$DenyRuleId']")) {
                    throw 'Deny rule is in local policy but not effective after 60s (domain/MDM AppLocker policy may be overriding).'
                }
                throw 'Deny rule not found in local policy after merge.'
            }
            $svc = Get-Service AppIDSvc
            Write-QALog "AppIDSvc status: $($svc.Status)"
        }
        Remove-Item $tmp -ErrorAction SilentlyContinue
    } catch { Write-QALog "AppLocker failed: $_" 'ERROR'; $failed = $true }
}

# 3. Hosts sinkhole --------------------------------------------------------------
if (-not $SkipHostsBlock) {
    try {
        $hosts = "$env:SystemRoot\System32\drivers\etc\hosts"
        $content = @(Get-Content -Path $hosts -ErrorAction SilentlyContinue)
        if ($content -match [regex]::Escape($HostsMarker)) {
            Write-QALog 'Hosts entry already present.'
        } elseif ($PSCmdlet.ShouldProcess($hosts, "Sinkhole $BlockHost")) {
            Add-Content -Path $hosts -Value "`r`n0.0.0.0 $BlockHost $HostsMarker" -Encoding ASCII
            & ipconfig.exe /flushdns | Out-Null
            Write-QALog "Sinkholed $BlockHost in hosts file."
        }
    } catch { Write-QALog "Hosts block failed: $_" 'ERROR'; $failed = $true }
}

if ($failed) { Write-QALog 'Completed with errors.' 'ERROR'; exit 1 }
Write-QALog 'Quick Assist removed/blocked.'
exit 0
