/// Zero-exposure BitLocker + Bitwarden `secret-pipe` VHD/VHDX controller.
module vu.bitlocker;

import std.conv : to;
import std.file : exists, getSize;
import std.json : JSONValue, parseJSON;
import std.process : Config, execute, pipeProcess, ProcessPipes, Redirect, wait;
import std.string : strip;
import vu.virtdisk;

enum VhdVolumeState : string
{
    missing = "missing",
    detached = "detached",
    attachedLocked = "attached_locked",
    unlocked = "unlocked",
    unencryptedMounted = "unencrypted_mounted",
    error = "error",
}

struct VhdStatusReport
{
    string path;
    bool fileExists;
    ulong fileSizeBytes;
    bool isAdmin;
    VhdVolumeState state = VhdVolumeState.detached;
    string driveLetter;
    string physicalDrive;
    string protectionStatus;
    string message;

    JSONValue toJson() const @safe
    {
        return JSONValue([
            "path": JSONValue(path),
            "exists": JSONValue(fileExists),
            "fileSizeBytes": JSONValue(fileSizeBytes),
            "isAdmin": JSONValue(isAdmin),
            "state": JSONValue(cast(string) state),
            "driveLetter": JSONValue(driveLetter),
            "physicalDrive": JSONValue(physicalDrive),
            "protectionStatus": JSONValue(protectionStatus),
            "message": JSONValue(message),
        ]);
    }
}

struct VhdActionResult
{
    bool ok;
    string driveLetter;
    VhdVolumeState state = VhdVolumeState.error;
    string message;
}

/// Validates that an argument array never embeds a plaintext password value.
bool verifyNoSecretInArgs(const(string)[] args, const(char)[] secret) @safe pure nothrow
{
    if (!secret.length)
        return true;
    import std.algorithm.searching : canFind;
    foreach (a; args)
    {
        if (a.canFind(secret))
            return false;
    }
    return true;
}

/// Builds the hidden PowerShell command for stdin-piped BitLocker unlock (zero secret in argv).
string[] buildStdinUnlockArgv(string vhdxPath, bool isRecoveryKey) @safe pure nothrow
{
    version (Windows)
    {
        const unlockFlag = isRecoveryKey ? "-RecoveryPassword $secretLine" : "-Password $sec";
        const conv = isRecoveryKey
            ? "$secretLine = [Console]::In.ReadLine()"
            : "$secretLine = [Console]::In.ReadLine(); if ([string]::IsNullOrEmpty($secretLine)) { throw 'Empty secret received on stdin' }; $sec = ConvertTo-SecureString -String $secretLine -AsPlainText -Force";

        const ps =
            "$ErrorActionPreference = 'Stop'; "
            ~ "$p = $env:VU_TARGET_VHD; "
            ~ "$sec = $null; $secretLine = $null; "
            ~ "try { "
            ~ "  " ~ conv ~ "; "
            ~ "  $img = Get-DiskImage -ImagePath $p -ErrorAction SilentlyContinue; "
            ~ "  if (-not $img -or -not $img.Attached) { $img = Mount-DiskImage -ImagePath $p -PassThru }; "
            ~ "  $diskNum = ($img | Get-Disk).Number; "
            ~ "  $part = Get-Partition -DiskNumber $diskNum | Where-Object { $_.Type -ne 'Reserved' -and $_.Size -gt 10MB } | Select-Object -First 1; "
            ~ "  if (-not $part) { throw 'No unlockable partition found on VHD disk.' }; "
            ~ "  $mp = if ($part.DriveLetter) { ($part.DriveLetter + ':') } else { $part.AccessPaths | Where-Object { $_ -like '\\\\?\\Volume*' } | Select-Object -First 1 }; "
            ~ "  Unlock-BitLocker -MountPoint $mp " ~ unlockFlag ~ " | Out-Null; "
            ~ "  $part2 = Get-Partition -DiskNumber $diskNum | Where-Object { $_.DriveLetter } | Select-Object -First 1; "
            ~ "  $dl = if ($part2) { $part2.DriveLetter + ':' } else { '' }; "
            ~ "  @{ ok = $true; driveLetter = $dl; state = 'unlocked'; message = 'Unlocked successfully.' } | ConvertTo-Json -Compress "
            ~ "} catch { "
            ~ "  @{ ok = $false; driveLetter = ''; state = 'error'; message = $_.Exception.Message } | ConvertTo-Json -Compress; exit 1 "
            ~ "} finally { $secretLine = $null; $sec = $null; [GC]::Collect() }";

        return ["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command", ps];
    }
    else
    {
        return [];
    }
}

/// Probe VHD/VHDX existence, size, attachment, and BitLocker status (read-only, non-elevated safe).
VhdStatusReport probeVhdStatus(string vhdxPath) @trusted
{
    VhdStatusReport rep;
    rep.path = vhdxPath;
    rep.isAdmin = isProcessElevated();
    if (!vhdxPath.length || !exists(vhdxPath))
    {
        rep.fileExists = false;
        rep.state = VhdVolumeState.missing;
        rep.message = "File not found.";
        return rep;
    }
    rep.fileExists = true;
    try
    {
        rep.fileSizeBytes = getSize(vhdxPath);
    }
    catch (Exception)
    {
        rep.fileSizeBytes = 0;
    }

    version (Windows)
    {
        const script =
            "$ErrorActionPreference = 'Stop'; "
            ~ "$p = $env:VU_TARGET_VHD; "
            ~ "try { "
            ~ "  $img = Get-DiskImage -ImagePath $p -ErrorAction Stop; "
            ~ "  if (-not $img.Attached) { "
            ~ "    @{ state = 'detached'; driveLetter = ''; physicalDrive = ''; protection = ''; message = 'Detached and ready to mount.' } | ConvertTo-Json -Compress; exit 0 "
            ~ "  }; "
            ~ "  $disk = $img | Get-Disk; "
            ~ "  $parts = Get-Partition -DiskNumber $disk.Number -ErrorAction SilentlyContinue; "
            ~ "  $pWithLetter = $parts | Where-Object { $_.DriveLetter } | Select-Object -First 1; "
            ~ "  $dl = if ($pWithLetter) { $pWithLetter.DriveLetter + ':' } else { '' }; "
            ~ "  $bv = if ($dl) { Get-BitLockerVolume -MountPoint $dl -ErrorAction SilentlyContinue } else { $null }; "
            ~ "  if ($bv -and $bv.LockStatus -eq 'Locked') { "
            ~ "    @{ state = 'attached_locked'; driveLetter = $dl; physicalDrive = ('PhysicalDrive' + $disk.Number); protection = [string]$bv.ProtectionStatus; message = 'Attached but BitLocker locked.' } | ConvertTo-Json -Compress "
            ~ "  } elseif ($bv -and $bv.LockStatus -eq 'Unlocked') { "
            ~ "    @{ state = 'unlocked'; driveLetter = $dl; physicalDrive = ('PhysicalDrive' + $disk.Number); protection = [string]$bv.ProtectionStatus; message = 'Unlocked and mounted.' } | ConvertTo-Json -Compress "
            ~ "  } else { "
            ~ "    @{ state = 'unencrypted_mounted'; driveLetter = $dl; physicalDrive = ('PhysicalDrive' + $disk.Number); protection = ''; message = 'Attached (status requires elevation for BitLocker details).' } | ConvertTo-Json -Compress "
            ~ "  } "
            ~ "} catch { "
            ~ "  @{ state = 'detached'; driveLetter = ''; physicalDrive = ''; protection = ''; message = ($_.Exception.Message) } | ConvertTo-Json -Compress "
            ~ "}";

        try
        {
            string[string] env = ["VU_TARGET_VHD": vhdxPath];
            auto res = execute(
                ["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command", script],
                env, Config.suppressConsole
            );
            if (res.output.strip.length)
            {
                auto j = parseJSON(res.output.strip);
                const st = "state" in j ? j["state"].str : "detached";
                if (st == "attached_locked") rep.state = VhdVolumeState.attachedLocked;
                else if (st == "unlocked") rep.state = VhdVolumeState.unlocked;
                else if (st == "unencrypted_mounted") rep.state = VhdVolumeState.unencryptedMounted;
                else rep.state = VhdVolumeState.detached;
                if ("driveLetter" in j) rep.driveLetter = j["driveLetter"].str;
                if ("physicalDrive" in j) rep.physicalDrive = j["physicalDrive"].str;
                if ("protection" in j) rep.protectionStatus = j["protection"].str;
                if ("message" in j) rep.message = j["message"].str;
                if (!rep.isAdmin && rep.state == VhdVolumeState.detached)
                    rep.message = "File present. Run elevated (Admin) to attach and unlock BitLocker VHDX.";
                return rep;
            }
        }
        catch (Exception e)
        {
            rep.state = VhdVolumeState.detached;
            rep.message = "Status probe note: " ~ e.msg;
            return rep;
        }
    }

    rep.state = VhdVolumeState.detached;
    rep.message = "VHD status probing requires Windows elevated host.";
    return rep;
}

/// Unlocks and attaches a VHD/VHDX delivering the secret exclusively via stdin pipe (never argv).
VhdActionResult unlockBitLockerStdin(string vhdxPath, char[] secret, bool isRecoveryKey = false) @trusted
{
    scope (exit)
    {
        foreach (ref ch; secret)
            ch = '\0';
    }
    VhdActionResult res;
    if (!exists(vhdxPath))
    {
        res.state = VhdVolumeState.missing;
        res.message = "VHD/VHDX file does not exist.";
        return res;
    }
    if (!secret.length)
    {
        res.state = VhdVolumeState.error;
        res.message = "Secret cannot be empty.";
        return res;
    }
    version (Windows)
    {
        if (!isProcessElevated())
        {
            res.state = VhdVolumeState.error;
            res.message = "Administrator elevation is required to attach and unlock BitLocker VHDs.";
            return res;
        }
        auto argv = buildStdinUnlockArgv(vhdxPath, isRecoveryKey);
        assert(verifyNoSecretInArgs(argv, secret));
        string[string] env = ["VU_TARGET_VHD": vhdxPath];
        auto pipes = pipeProcess(argv, Redirect.stdin | Redirect.stdout | Redirect.stderrToStdout, env, Config.suppressConsole);
        pipes.stdin.write(cast(const(char)[]) secret);
        pipes.stdin.writeln();
        pipes.stdin.flush();
        pipes.stdin.close();

        string outText;
        foreach (line; pipes.stdout.byLineCopy())
            outText ~= line ~ "\n";
        const rc = wait(pipes.pid);
        try
        {
            auto j = parseJSON(outText.strip);
            res.ok = "ok" in j ? j["ok"].boolean : (rc == 0);
            if ("driveLetter" in j) res.driveLetter = j["driveLetter"].str;
            if ("message" in j) res.message = j["message"].str;
            res.state = res.ok ? VhdVolumeState.unlocked : VhdVolumeState.error;
        }
        catch (Exception)
        {
            res.ok = rc == 0;
            res.state = res.ok ? VhdVolumeState.unlocked : VhdVolumeState.error;
            res.message = outText.strip.length ? outText.strip : (res.ok ? "Unlocked." : "Unlock failed.");
        }
        return res;
    }
    else
    {
        res.message = "BitLocker VHD unlocking is only supported on Windows.";
        return res;
    }
}

/// Mount and unlock using Bitwarden CLI `secret-pipe` via `pwsh 7` — ZERO secret printed or persisted.
VhdActionResult mountAndUnlockViaBitwarden(string vhdxPath, string bwItemId) @trusted
{
    VhdActionResult res;
    if (!exists(vhdxPath))
    {
        res.state = VhdVolumeState.missing;
        res.message = "VHD/VHDX file does not exist.";
        return res;
    }
    if (!bwItemId.strip.length)
    {
        res.state = VhdVolumeState.error;
        res.message = "Bitwarden item ID is required.";
        return res;
    }
    version (Windows)
    {
        if (!isProcessElevated())
        {
            res.state = VhdVolumeState.error;
            res.message = "Administrator elevation is required to attach and unlock BitLocker VHDs.";
            return res;
        }
        import std.path : buildPath;
        import std.process : environment;
        const pwshPath = buildPath(environment.get("LOCALAPPDATA", ""), "Microsoft", "WindowsApps", "Microsoft.PowerShell_8wekyb3d8bbwe", "pwsh.exe");
        const exe = exists(pwshPath) ? pwshPath : "pwsh.exe";

        const ps =
            "$ErrorActionPreference = 'Stop'; "
            ~ "$pw = $null; $sec = $null; "
            ~ "try { "
            ~ "  . \"$env:USERPROFILE\\AgentWorkspace\\utilities\\bitwarden\\ensure_bw_unlocked.ps1\" | Out-Null; "
            ~ "  $pw = (& bw get password $env:VU_BW_ITEM_ID).Trim(); "
            ~ "  if ([string]::IsNullOrEmpty($pw)) { throw 'Bitwarden item returned no password.' }; "
            ~ "  $sec = ConvertTo-SecureString -String $pw -AsPlainText -Force; "
            ~ "  $p = $env:VU_TARGET_VHD; "
            ~ "  $img = Get-DiskImage -ImagePath $p -ErrorAction SilentlyContinue; "
            ~ "  if (-not $img -or -not $img.Attached) { $img = Mount-DiskImage -ImagePath $p -PassThru }; "
            ~ "  $diskNum = ($img | Get-Disk).Number; "
            ~ "  $part = Get-Partition -DiskNumber $diskNum | Where-Object { $_.Type -ne 'Reserved' -and $_.Size -gt 10MB } | Select-Object -First 1; "
            ~ "  $mp = if ($part.DriveLetter) { ($part.DriveLetter + ':') } else { $part.AccessPaths | Where-Object { $_ -like '\\\\?\\Volume*' } | Select-Object -First 1 }; "
            ~ "  Unlock-BitLocker -MountPoint $mp -Password $sec | Out-Null; "
            ~ "  $part2 = Get-Partition -DiskNumber $diskNum | Where-Object { $_.DriveLetter } | Select-Object -First 1; "
            ~ "  $dl = if ($part2) { $part2.DriveLetter + ':' } else { '' }; "
            ~ "  @{ ok = $true; driveLetter = $dl; state = 'unlocked'; message = 'Unlocked via Bitwarden secret-pipe.' } | ConvertTo-Json -Compress "
            ~ "} catch { "
            ~ "  @{ ok = $false; driveLetter = ''; state = 'error'; message = $_.Exception.Message } | ConvertTo-Json -Compress; exit 1 "
            ~ "} finally { $pw = $null; $sec = $null; [GC]::Collect() }";

        string[string] env = [
            "VU_TARGET_VHD": vhdxPath,
            "VU_BW_ITEM_ID": bwItemId.strip,
        ];
        auto r = execute([exe, "-NoProfile", "-NonInteractive", "-Command", ps], env, Config.suppressConsole);
        try
        {
            auto j = parseJSON(r.output.strip);
            res.ok = "ok" in j ? j["ok"].boolean : (r.status == 0);
            if ("driveLetter" in j) res.driveLetter = j["driveLetter"].str;
            if ("message" in j) res.message = j["message"].str;
            res.state = res.ok ? VhdVolumeState.unlocked : VhdVolumeState.error;
        }
        catch (Exception)
        {
            res.ok = r.status == 0;
            res.state = res.ok ? VhdVolumeState.unlocked : VhdVolumeState.error;
            res.message = res.ok ? "Unlocked via Bitwarden." : "Bitwarden secret-pipe unlock failed.";
        }
        return res;
    }
    else
    {
        res.message = "Bitwarden VHD unlocking is only supported on Windows.";
        return res;
    }
}

/// Locks BitLocker (if driveLetter given) and detaches the VHD/VHDX container.
VhdActionResult lockAndEjectVhd(string vhdxPath, string driveLetter = "") @trusted
{
    VhdActionResult res;
    version (Windows)
    {
        if (!isProcessElevated())
        {
            res.state = VhdVolumeState.error;
            res.message = "Administrator elevation is required to lock and detach VHD containers.";
            return res;
        }
        if (driveLetter.strip.length)
        {
            string mp = driveLetter.strip;
            if (mp.length == 1) mp ~= ":";
            const lockScript = "Lock-BitLocker -MountPoint $env:VU_MP -ForceDismount -ErrorAction SilentlyContinue | Out-Null";
            execute(["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", lockScript],
                ["VU_MP": mp], Config.suppressConsole);
        }
        uint winErr = 0;
        if (nativeDetachVhd(vhdxPath, winErr))
        {
            res.ok = true;
            res.state = VhdVolumeState.detached;
            res.message = "Locked and detached via VirtDisk.dll.";
            return res;
        }
        const dismountScript = "Dismount-DiskImage -ImagePath $env:VU_TARGET_VHD -ErrorAction Stop | Out-Null";
        auto dr = execute(["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", dismountScript],
            ["VU_TARGET_VHD": vhdxPath], Config.suppressConsole);
        res.ok = dr.status == 0;
        res.state = res.ok ? VhdVolumeState.detached : VhdVolumeState.error;
        res.message = res.ok ? "Locked and dismounted." : ("Detach failed: " ~ dr.output.strip);
        return res;
    }
    else
    {
        res.message = "VHD detach is only supported on Windows.";
        return res;
    }
}

unittest
{
    char[] secret = "SuperSecret!123".dup;
    auto argv = buildStdinUnlockArgv(`A:\Virtual Devices\Private.vhdx`, false);
    assert(verifyNoSecretInArgs(argv, secret));

    VhdStatusReport rep;
    rep.path = `A:\Virtual Devices\Private.vhdx`;
    rep.fileExists = true;
    rep.fileSizeBytes = 1024;
    rep.state = VhdVolumeState.detached;
    auto j = rep.toJson();
    assert(j["exists"].boolean == true);
    assert(j["state"].str == "detached");
}
