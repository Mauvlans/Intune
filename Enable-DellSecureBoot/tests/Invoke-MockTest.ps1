# Mock harness: runs the scripts on any OS with fake Dell WMI / BitLocker cmdlets.
param([Parameter(Mandatory)][string]$Scenario, [string]$Script = 'Enable', [string]$Pwd)

$env:ProgramData = Join-Path ([IO.Path]::GetTempPath()) "dsb-test-$Scenario"
$env:SystemDrive = 'C:'
$global:Calls = [System.Collections.Generic.List[string]]::new()

$S = @{
  Manufacturer = 'Dell Inc.'; Legacy = $false; SBOn = $false; Wmi = $true
  BiosValue = 'Disabled'; PwdSet = 0; BL = 'On'; SetStatus = 0; StickAfterSet = $true; SuspendFails = $false
}
switch ($Scenario) {
  'already-on'     { $S.SBOn = $true }
  'not-dell'       { $S.Manufacturer = 'HP' }
  'legacy'         { $S.Legacy = $true }
  'no-wmi'         { $S.Wmi = $false }
  'pending'        { $S.BiosValue = 'Enabled' }
  'pwd-missing'    { $S.PwdSet = 1 }
  'pwd-given'      { $S.PwdSet = 1 }
  'happy'          { }
  'no-bitlocker'   { $S.BL = 'Off' }
  'set-denied'     { $S.SetStatus = 3 }
  'suspend-fails'  { $S.SuspendFails = $true }
  'no-stick'       { $S.StickAfterSet = $false }
}
$global:S = $S

function global:Confirm-SecureBootUEFI { if ($S.Legacy) { throw 'Cmdlet not supported on this platform.' }; $S.SBOn }
function global:Get-CimInstance {
  param($ClassName, $Namespace, $Filter, $ErrorAction)
  if ($ClassName -eq 'Win32_ComputerSystem') { return [pscustomobject]@{ Manufacturer = $S.Manufacturer; Model = 'Vostro 16 5630' } }
  if (-not $S.Wmi -and $Namespace -like 'root/dcim*') { throw 'Invalid namespace' }
  switch ($ClassName) {
    'EnumerationAttribute' { return @([pscustomobject]@{ AttributeName = 'SecureBoot'; CurrentValue = $S.BiosValue; PossibleValue = @('Disabled','Enabled') },
                                       [pscustomobject]@{ AttributeName = 'SecureBootMode'; CurrentValue = 'DeployedMode' }) }
    'PasswordObject'       { return @([pscustomobject]@{ NameId = 'Admin'; IsPasswordSet = $S.PwdSet }, [pscustomobject]@{ NameId = 'System'; IsPasswordSet = 0 }) }
    'BIOSAttributeInterface' { return [pscustomobject]@{ InstanceName = 'BAI' } }
  }
}
function global:Invoke-CimMethod {
  param($InputObject, $MethodName, $Arguments)
  $global:Calls.Add("SetAttribute SecType=$($Arguments.SecType) Len=$($Arguments.SecHndCount) $($Arguments.AttributeName)=$($Arguments.AttributeValue)")
  if ($S.SetStatus -eq 0 -and $S.StickAfterSet) { $S.BiosValue = $Arguments.AttributeValue }
  [pscustomobject]@{ Status = $S.SetStatus }
}
function global:Get-BitLockerVolume { param($MountPoint, $ErrorAction) [pscustomobject]@{ ProtectionStatus = $S.BL } }
function global:Suspend-BitLocker { param($MountPoint, $RebootCount, $ErrorAction) if ($S.SuspendFails) { throw 'access denied' }; $global:Calls.Add("Suspend RebootCount=$RebootCount") }
function global:Resume-BitLocker { param($MountPoint, $ErrorAction) $global:Calls.Add('Resume') }

$path = Join-Path (Split-Path $PSScriptRoot -Parent) "$Script-DellSecureBoot.ps1"
if ($Pwd) { $out = & $path -BiosPassword $Pwd } else { $out = & $path }
$code = $LASTEXITCODE
[pscustomobject]@{ Scenario = $Scenario; Exit = $code; Calls = ($global:Calls -join '; '); Out = ($out | Select-Object -Last 1) } | ConvertTo-Json -Compress
