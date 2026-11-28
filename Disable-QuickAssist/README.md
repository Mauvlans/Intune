# Disable-QuickAssist

PowerShell to remove and block **Microsoft Quick Assist** on Windows 10/11, deployable via Intune.

As of this writing there is **no CSP, Settings Catalog or GPO setting** to disable Quick Assist. It ships as a Microsoft Store app (`MicrosoftCorporationII.QuickAssist`), so it has to be removed and blocked like any other app. The legacy `RemoteAssistance/SolicitedRemoteAssistance` policy only controls `msra.exe`, not Quick Assist.

## What it does

`Disable-QuickAssist.ps1` applies three independent layers (each skippable):

| Layer | Action | Skip with |
|---|---|---|
| Uninstall | `Remove-AppxPackage -AllUsers` + de-provision from the image | `-SkipUninstall` |
| AppLocker | Merges a Packaged-app **deny** rule for Quick Assist, plus an allow-all signed packaged apps rule so nothing else is affected; enables/starts AppIDSvc | `-SkipAppLocker` |
| Network | Sinkholes `remoteassistance.support.services.microsoft.com` in the hosts file ([Microsoft's documented block](https://learn.microsoft.com/windows/client-management/client-tools/quick-assist#disable-quick-assist-within-your-organization)) | `-SkipHostsBlock` |

The merge is idempotent (fixed rule IDs) and preserves existing AppLocker rules. Supports `-WhatIf`. Logs to `%ProgramData%\QuickAssistBlock\Disable-QuickAssist.log`.

## Deploy with Intune

**Remediations (recommended)** – Devices > Scripts and remediations > Create
- Detection: `Detect-QuickAssist.ps1`
- Remediation: `Disable-QuickAssist.ps1`
- Run as logged-on user: **No** · Run in 64-bit PowerShell: **Yes**

**Platform script (one-shot)** – Devices > Scripts > Add > Windows 10 and later, upload `Disable-QuickAssist.ps1`, run as system, 64-bit.

If you already manage AppLocker via the AppLocker CSP, the CSP policy will overwrite local merges – use `-SkipAppLocker` and add the deny rule to your CSP policy instead. Organisations with a proxy/firewall should also block the endpoint there; the hosts layer is a device-side backstop.

## Run manually

```powershell
# elevated, 64-bit
.\Disable-QuickAssist.ps1 -WhatIf
.\Disable-QuickAssist.ps1
.\Detect-QuickAssist.ps1      # exit 0 = compliant
```

## Undo

```powershell
.\Restore-QuickAssist.ps1     # removes only this project's AppLocker rules + hosts entry
winget install 9P7BP5VNWKX5 --source msstore   # reinstall Quick Assist
```

## Notes

- AppLocker enforcement requires the Application Identity service (AppIDSvc); the script starts it.
- Users with admin rights can undo device-side blocks. Pair with a network-level block for enforcement.

## Test status

Validated 2026-11-28 on Windows 11 Enterprise 25H2 (26200), Quick Assist 2.0.43, run as SYSTEM via guest agent (same context as Intune):

- Detect before: `NonCompliant: installed, provisioned, applocker-rule-missing, hosts-missing` (exit 1)
- `-WhatIf`: no changes made
- Disable: app removed for all users and de-provisioned, AppLocker deny rule effective, AppIDSvc running, endpoint resolves to `0.0.0.0` (exit 0)
- Detect after: `Compliant` (exit 0)
- Re-run: idempotent (still 2 rules, 1 hosts line, exit 0)
- Restore: both rules and hosts entry removed

Not yet tested: launching a Store-reinstalled Quick Assist as an interactive user to observe the AppLocker block, and coexistence with an AppLocker CSP policy.

## License

MIT
