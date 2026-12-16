# Enable-DellSecureBoot

Turns on UEFI Secure Boot on Dell commercial PCs from Windows, deployed as an Intune Win32 app. It uses Dell's built-in BIOS WMI interface (`root/dcim/sysman/biosattributes`), so no Dell agent or Dell Command | Configure is needed.

## What it does

1. Exits `0` if Secure Boot is already on.
2. Stops without changes if the PC isn't a Dell, isn't booting in UEFI mode, doesn't expose Dell's BIOS WMI interface, or has a BIOS admin password set and none was supplied.
3. **Suspends BitLocker for one reboot.** Turning Secure Boot on changes the TPM measurements (PCR 7). Without this step, the next boot would ask for the BitLocker recovery key.
4. Sets the BIOS attribute `SecureBoot=Enabled` and reads it back.
5. Exits `3010` so Intune prompts the user to restart. Secure Boot takes effect after that restart.

If the BIOS change fails, BitLocker is resumed straight away.

## Files

| File | Use |
|---|---|
| `Enable-DellSecureBoot.ps1` | Install script (package this as the `.intunewin` setup file) |
| `Detect-DellSecureBoot.ps1` | Intune custom detection script |
| `tests/Invoke-MockTest.ps1` | Runs both scripts with mocked Dell WMI and BitLocker cmdlets, on any OS |

## Intune Win32 app settings

- **Install command:** `%SystemRoot%\sysnative\WindowsPowerShell\v1.0\powershell.exe -ExecutionPolicy Bypass -NoProfile -File .\Enable-DellSecureBoot.ps1`
  - `sysnative` forces 64-bit PowerShell. The BitLocker cmdlets aren't available in the 32-bit host that the Intune Management Extension starts by default.
- **Uninstall command:** `cmd.exe /c exit 0` (Secure Boot is not turned off again).
- **Install behavior:** System. **Device restart behavior:** Determine behavior based on return codes.
- **Return codes:** keep the defaults (`0` success, `3010` soft reboot). Every other code below is a failure.
- **Detection rule:** custom script, `Detect-DellSecureBoot.ps1`. Run script as 32-bit process on 64-bit clients: **No**.
- **Requirements:** Windows 10/11 x64.
- **Assignment:** Required, to a device group. Pilot on one device first.

## Exit codes

| Code | Meaning | Fix |
|---|---|---|
| 0 | Secure Boot already on | none |
| 3010 | Enabled in BIOS, restart required | restart |
| 10 | Not a Dell | scope the assignment to Dell devices |
| 11 | Windows boots in legacy/CSM mode | `mbr2gpt /convert /allowFullOS`, then switch the BIOS to UEFI (separate change) |
| 12 | Dell BIOS WMI interface not present | update the BIOS, or use Dell Command \| Configure |
| 13 | BIOS admin password set, none supplied | see "BIOS password" below |
| 14 | BitLocker could not be suspended | no BIOS change was made; check the BitLocker state |
| 20–26 | Dell `SetAttribute` failed (20 + Dell status: 1 Failed, 2 Invalid Parameter, 3 Access Denied, 4 Not Supported, 5 Memory Error, 6 Protocol Error) | `23` usually means a wrong BIOS password |
| 27 | BIOS didn't keep the value | check the BIOS Secure Boot keys and mode on the device |
| 1 | Unexpected error | read the log |

**Log:** `C:\ProgramData\Microsoft\IntuneManagementExtension\Logs\Enable-DellSecureBoot.log`. Intune's "Collect diagnostics" picks this folder up.

## BIOS password

If a BIOS admin password is set, append `-BiosPassword <password>` to the install command. Intune writes install command lines to the IME logs on the device, so only do this in a one-off package and change the BIOS password afterwards.

## Caveats

- Dell documents this WMI interface for commercial client systems released after 2018 (Latitude, OptiPlex, Precision, XPS). Other lines, such as Vostro, usually expose it too. The script checks for it and exits `12` if it isn't there, without changing anything.
- If the BIOS Secure Boot keys were cleared (custom or audit mode), restore the factory keys in BIOS setup first.
- Unsigned boot components will stop booting once Secure Boot is on: old Linux boot loaders, some disk-encryption pre-boot software, unsigned drivers loaded at boot. Check before deploying widely.

## Test

```powershell
pwsh ./tests/Invoke-MockTest.ps1 -Scenario happy          # exit 3010, BitLocker suspended, SecureBoot=Enabled set
pwsh ./tests/Invoke-MockTest.ps1 -Scenario pwd-missing    # exit 13, no changes
pwsh ./tests/Invoke-MockTest.ps1 -Scenario pending -Script Detect   # detected
```

Scenarios: `already-on`, `not-dell`, `legacy`, `no-wmi`, `pending`, `pwd-missing`, `pwd-given` (with `-Pwd`), `happy`, `no-bitlocker`, `set-denied`, `suspend-fails`, `no-stick`.

## Source

Dell Agentless Client Manageability whitepaper (ID 413): https://dl.dell.com/manuals/common/dell-agentless-client-manageability.pdf
