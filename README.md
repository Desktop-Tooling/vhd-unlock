# VHD Unlock

Fast native D + Dew/DUI + `tgc` utility for attaching, unlocking, opening, and cleanly locking/ejecting BitLocker-encrypted `.vhd` and `.vhdx` containers on Windows.

## Features

- Native Win32 `VirtDisk.dll` bindings (`OpenVirtualDisk`, `AttachVirtualDisk`, `DetachVirtualDisk`, `GetVirtualDiskPhysicalPath`).
- **Zero-exposure secret handling**: passwords and recovery keys are never passed on process command lines (`argv`) and never stored in profile files. Supports hidden stdin pipes and Bitwarden CLI `secret-pipe` via `pwsh 7`.
- Non-secret KDL profiles (`%APPDATA%\Desktop-Tooling\vhd-unlock\profiles.kdl`).
- One-click **Lock & Eject** and **Relaunch Elevated** (UAC `runas`) helper.
- OS-synced Light/Dark themes with `ThemeToggleButton` and standardized 3-card **Updates & Diagnostics** backed by `app-essentials`.
- `prohelp` CLI for status probing, automation, and headless smoke checks.

## Build & Test

```powershell
dub test --compiler=ldc2
dub build --compiler=ldc2 --config=application
$env:VELLO_BRIDGE_DIR = "path\to\vello_bridge\target\release"
dub build --compiler=ldc2 --config=windowed
```

## License

MIT — see [LICENSE](LICENSE).
