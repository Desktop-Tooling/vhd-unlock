/// CLI & GUI entry point for `vhd-unlock`.
module app;

import prohelp.config : InterceptConfig;
import prohelp.intercept : interceptHelp;
import std.json : JSONValue;
import std.stdio : stdin, stderr, writeln;
import std.string : strip, toLower;
import tgc.gcobj;
import vu.bitlocker;
import vu.host;
import vu.profiles;
import vu.versioninfo;

private immutable string embeddedHelpKdl = import("help.kdl");

version (Windows)
{
    import core.sys.windows.windows : AttachConsole, ATTACH_PARENT_PROCESS,
        GetStdHandle, GetFileType, STD_INPUT_HANDLE, STD_OUTPUT_HANDLE,
        STD_ERROR_HANDLE, FILE_TYPE_UNKNOWN;
    import core.stdc.stdio : freopen, stdout, stderrC = stderr, stdinC = stdin;

    private void attachParentConsoleIfPresent() @trusted nothrow
    {
        if (AttachConsole(ATTACH_PARENT_PROCESS))
        {
            if (GetFileType(GetStdHandle(STD_OUTPUT_HANDLE)) == FILE_TYPE_UNKNOWN)
                freopen("CONOUT$", "w", stdout);
            if (GetFileType(GetStdHandle(STD_ERROR_HANDLE)) == FILE_TYPE_UNKNOWN)
                freopen("CONOUT$", "w", stderrC);
            if (GetFileType(GetStdHandle(STD_INPUT_HANDLE)) == FILE_TYPE_UNKNOWN)
                freopen("CONIN$", "r", stdinC);
        }
    }
}

int main(string[] args)
{
    version (VuWindowed)
    {
        if (args.length <= 1 || args[1] == "gui" || args[1] == "--gui")
            return runWindowedApp();
        version (Windows)
            attachParentConsoleIfPresent();
    }
    else
    {
        if (args.length <= 1 || args[1] == "gui" || args[1] == "--gui")
            return runHeadlessSmoke();
    }

    auto helpCfg = InterceptConfig.fromContent(embeddedHelpKdl, "help.kdl");
    auto helpResult = interceptHelp(args, helpCfg);
    if (helpResult.consumed)
        return helpResult.exitCode;

    const cmd = args[1].strip().toLower();
    if (cmd == "version" || cmd == "--version")
    {
        writeln(appVersionLine());
        return 0;
    }
    if (cmd == "smoke")
        return runHeadlessSmoke();

    if (cmd == "profiles")
    {
        bool asJson = false;
        foreach (a; args[2 .. $])
            if (a == "--json") asJson = true;
        auto cfg = loadProfiles();
        if (asJson)
        {
            JSONValue[] arr;
            foreach (ref p; cfg.profiles)
            {
                arr ~= JSONValue([
                    "name": JSONValue(p.name),
                    "vhdxPath": JSONValue(p.vhdxPath),
                    "bitwardenItemId": JSONValue(p.bitwardenItemId),
                    "autoOpenExplorer": JSONValue(p.autoOpenExplorer),
                ]);
            }
            writeln(JSONValue(arr).toPrettyString());
        }
        else
        {
            foreach (ref p; cfg.profiles)
                writeln(p.name, "\t", p.vhdxPath);
        }
        return 0;
    }

    if (cmd == "status" && args.length >= 3)
    {
        bool asJson = false;
        foreach (a; args[3 .. $])
            if (a == "--json") asJson = true;
        auto rep = probeVhdStatus(args[2]);
        if (asJson)
            writeln(rep.toJson().toPrettyString());
        else
            writeln(rep.state, "\t", rep.driveLetter, "\t", rep.message);
        return 0;
    }

    if (cmd == "mount" && args.length >= 3)
    {
        const path = args[2];
        string bwId;
        bool pwStdin = false;
        bool recStdin = false;
        for (size_t i = 3; i < args.length; i++)
        {
            if (args[i] == "--bw-id" && i + 1 < args.length) bwId = args[++i];
            else if (args[i] == "--password-stdin") pwStdin = true;
            else if (args[i] == "--recovery-stdin") recStdin = true;
        }
        VhdActionResult r;
        if (bwId.length)
            r = mountAndUnlockViaBitwarden(path, bwId);
        else if (pwStdin || recStdin)
        {
            auto line = stdin.readln().strip().dup;
            r = unlockBitLockerStdin(path, line, recStdin);
        }
        else
        {
            stderr.writeln("Provide --bw-id <id>, --password-stdin, or --recovery-stdin.");
            return 2;
        }
        writeln(JSONValue([
            "ok": JSONValue(r.ok),
            "driveLetter": JSONValue(r.driveLetter),
            "state": JSONValue(cast(string) r.state),
            "message": JSONValue(r.message),
        ]).toPrettyString());
        return r.ok ? 0 : 1;
    }

    if (cmd == "eject" && args.length >= 3)
    {
        string drive;
        for (size_t i = 3; i < args.length; i++)
            if (args[i] == "--drive" && i + 1 < args.length) drive = args[++i];
        auto r = lockAndEjectVhd(args[2], drive);
        writeln(JSONValue([
            "ok": JSONValue(r.ok),
            "state": JSONValue(cast(string) r.state),
            "message": JSONValue(r.message),
        ]).toPrettyString());
        return r.ok ? 0 : 1;
    }

    stderr.writeln("unknown command: ", cmd);
    return 1;
}
