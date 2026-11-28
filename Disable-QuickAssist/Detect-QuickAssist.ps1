<#
.SYNOPSIS
    Intune Remediations detection script for Quick Assist.
.DESCRIPTION
    Exit 1 (non-compliant -> run Disable-QuickAssist.ps1 as remediation) when Quick Assist is
    installed/provisioned, the AppLocker deny rule is missing, or the hosts sinkhole is missing.
    Exit 0 when compliant. Use the same -Skip* choices you deploy the remediation with by editing
    the $Check* variables below.
#>
$CheckAppLocker = $true
$CheckHosts     = $true

$PackageName = 'MicrosoftCorporationII.QuickAssist'
$DenyRuleId  = '7c1f0b5e-9a43-4d6e-b0a1-5a2f6c3e9d11'
$issues = @()

if (Get-AppxPackage -AllUsers -Name $PackageName) { $issues += 'installed' }
if (Get-AppxProvisionedPackage -Online | Where-Object DisplayName -eq $PackageName) { $issues += 'provisioned' }

if ($CheckAppLocker) {
    try {
        $eff = [xml](Get-AppLockerPolicy -Effective -Xml)
        if (-not $eff.SelectSingleNode("//FilePublisherRule[@Id='$DenyRuleId']")) { $issues += 'applocker-rule-missing' }
        if ((Get-Service AppIDSvc).Status -ne 'Running') { $issues += 'appidsvc-not-running' }
    } catch { $issues += 'applocker-unreadable' }
}
if ($CheckHosts) {
    $hosts = Get-Content "$env:SystemRoot\System32\drivers\etc\hosts" -ErrorAction SilentlyContinue
    if (-not ($hosts -match '# QuickAssistBlock')) { $issues += 'hosts-missing' }
}

if ($issues) { Write-Output "NonCompliant: $($issues -join ', ')"; exit 1 }
Write-Output 'Compliant: Quick Assist removed and blocked'
exit 0
