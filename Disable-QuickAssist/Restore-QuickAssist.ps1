<#
.SYNOPSIS
    Reverts Disable-QuickAssist.ps1: removes the AppLocker rules it added and the hosts entry.
.DESCRIPTION
    Only removes rules with this project's fixed IDs; other AppLocker rules are preserved.
    Quick Assist itself is not reinstalled - install it from the Microsoft Store or
    winget install 9P7BP5VNWKX5 --source msstore.
#>
[CmdletBinding(SupportsShouldProcess)]
param()
$ErrorActionPreference = 'Stop'
$ids = @('7c1f0b5e-9a43-4d6e-b0a1-5a2f6c3e9d11', 'a9e3d2c4-1b7f-4f0e-8c55-3d6b2e1f4a70')

$local = [xml](Get-AppLockerPolicy -Local -Xml)
$removed = 0
foreach ($id in $ids) {
    $node = $local.SelectSingleNode("//FilePublisherRule[@Id='$id']")
    if ($node) { [void]$node.ParentNode.RemoveChild($node); $removed++ }
}
# If the Appx collection is now empty, set it NotConfigured so packaged apps aren't affected.
$appx = $local.SelectSingleNode("//RuleCollection[@Type='Appx']")
if ($appx -and -not $appx.HasChildNodes) { $appx.SetAttribute('EnforcementMode', 'NotConfigured') }

if ($removed -and $PSCmdlet.ShouldProcess('Local AppLocker policy', "Remove $removed QuickAssistBlock rule(s)")) {
    $tmp = Join-Path $env:TEMP 'QuickAssistRestore.xml'
    $local.Save($tmp)
    Set-AppLockerPolicy -XmlPolicy $tmp    # replace (not merge) so removals take effect
    Remove-Item $tmp
    Write-Output "Removed $removed AppLocker rule(s)."
} else { Write-Output 'No QuickAssistBlock AppLocker rules found.' }

$hostsPath = "$env:SystemRoot\System32\drivers\etc\hosts"
$lines = @(Get-Content $hostsPath)
$keep  = @($lines | Where-Object { $_ -notmatch '# QuickAssistBlock' })
if ($keep.Count -ne $lines.Count -and $PSCmdlet.ShouldProcess($hostsPath, 'Remove sinkhole')) {
    Set-Content -Path $hostsPath -Value $keep -Encoding ASCII
    & ipconfig.exe /flushdns | Out-Null
    Write-Output 'Removed hosts entry.'
}
Write-Output 'Reinstall Quick Assist from the Microsoft Store if needed.'
