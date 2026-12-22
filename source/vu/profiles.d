/// Non-secret KDL profile store and OS theme preference detection for `vhd-unlock`.
module vu.profiles;

import std.file : exists, mkdirRecurse, readText, write;
import std.format : format;
import std.path : buildPath, dirName;
import std.process : environment;
import std.string : indexOf, lineSplitter, strip;

/// Non-secret VHD profile metadata. NEVER stores passwords or recovery keys.
struct VhdProfile
{
    string name;
    string vhdxPath;
    string bitwardenItemId;
    bool autoOpenExplorer = true;
}

struct VuConfig
{
    bool darkMode = true;
    bool autoCheckUpdates = true;
    bool verboseLogging = false;
    VhdProfile[] profiles;
}

bool detectOsDarkMode() @trusted
{
    version (Windows)
    {
        import core.sys.windows.windef : DWORD, HKEY;
        import core.sys.windows.winnt : KEY_READ;
        import core.sys.windows.winreg : HKEY_CURRENT_USER, RegCloseKey, RegOpenKeyExW, RegQueryValueExW;
        import core.sys.windows.winerror : ERROR_SUCCESS;
        enum DWORD REG_DWORD_VAL = 4;

        HKEY hKey;
        wstring subKey = "Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"w;
        if (RegOpenKeyExW(HKEY_CURRENT_USER, subKey.ptr, 0, KEY_READ, &hKey) == ERROR_SUCCESS)
        {
            scope (exit) RegCloseKey(hKey);
            DWORD val = 0;
            DWORD size = DWORD.sizeof;
            DWORD type = 0;
            wstring valueName = "AppsUseLightTheme"w;
            if (RegQueryValueExW(hKey, valueName.ptr, null, &type, cast(ubyte*) &val, &size) == ERROR_SUCCESS
                && type == REG_DWORD_VAL)
            {
                return val == 0;
            }
        }
        return true;
    }
    else
    {
        return true;
    }
}

string profilesFilePath() @trusted
{
    version (Windows)
    {
        auto base = environment.get("APPDATA", environment.get("USERPROFILE", "."));
        return buildPath(base, "Desktop-Tooling", "vhd-unlock", "profiles.kdl");
    }
    else
    {
        auto base = environment.get("XDG_CONFIG_HOME", buildPath(environment.get("HOME", "."), ".config"));
        return buildPath(base, "vhd-unlock", "profiles.kdl");
    }
}

private string kdlEsc(string s) @safe pure nothrow
{
    string o;
    foreach (c; s)
    {
        if (c == '\\') o ~= `\\`;
        else if (c == '"') o ~= `\"`;
        else o ~= c;
    }
    return o;
}

private string kdlUnesc(string s) @safe pure nothrow
{
    string o;
    bool esc = false;
    foreach (c; s)
    {
        if (esc) { o ~= c; esc = false; }
        else if (c == '\\') esc = true;
        else o ~= c;
    }
    return o;
}

private string quotedValue(string line) @safe pure nothrow
{
    const a = line.indexOf('"');
    if (a < 0) return null;
    const b = line.indexOf('"', a + 1);
    if (b <= a) return null;
    return kdlUnesc(line[a + 1 .. b]);
}

string serializeProfilesKdl(in VuConfig cfg) @safe
{
    string o = "// vhd-unlock non-secret configuration (never store passwords here)\n";
    o ~= format("dark-mode %s\n", cfg.darkMode ? "true" : "false");
    o ~= format("auto-check-updates %s\n", cfg.autoCheckUpdates ? "true" : "false");
    o ~= format("verbose-logging %s\n", cfg.verboseLogging ? "true" : "false");
    foreach (ref p; cfg.profiles)
    {
        o ~= format("profile name=\"%s\" {\n", kdlEsc(p.name));
        o ~= format("  vhdx-path \"%s\"\n", kdlEsc(p.vhdxPath));
        if (p.bitwardenItemId.length)
            o ~= format("  bitwarden-item-id \"%s\"\n", kdlEsc(p.bitwardenItemId));
        o ~= format("  auto-open-explorer %s\n", p.autoOpenExplorer ? "true" : "false");
        o ~= "}\n";
    }
    return o;
}

VuConfig parseProfilesKdl(string text) @safe
{
    VuConfig cfg;
    bool inProfile = false;
    VhdProfile cur;

    foreach (raw; text.lineSplitter)
    {
        const line = raw.strip;
        if (!line.length || (line.length >= 2 && line[0] == '/' && line[1] == '/'))
            continue;
        if (!inProfile)
        {
            if (line.indexOf("dark-mode ") == 0)
                cfg.darkMode = line.indexOf("true") > 0;
            else if (line.indexOf("auto-check-updates ") == 0)
                cfg.autoCheckUpdates = line.indexOf("true") > 0;
            else if (line.indexOf("verbose-logging ") == 0)
                cfg.verboseLogging = line.indexOf("true") > 0;
            else if (line.indexOf("profile ") == 0)
            {
                inProfile = true;
                cur = VhdProfile.init;
                cur.name = quotedValue(line);
            }
        }
        else
        {
            if (line == "}")
            {
                if (cur.vhdxPath.length)
                    cfg.profiles ~= cur;
                inProfile = false;
            }
            else if (line.indexOf("vhdx-path ") == 0)
                cur.vhdxPath = quotedValue(line);
            else if (line.indexOf("bitwarden-item-id ") == 0)
                cur.bitwardenItemId = quotedValue(line);
            else if (line.indexOf("auto-open-explorer ") == 0)
                cur.autoOpenExplorer = line.indexOf("true") > 0;
        }
    }
    return cfg;
}

VuConfig loadProfiles() @trusted
{
    VuConfig cfg;
    cfg.darkMode = detectOsDarkMode();
    const path = profilesFilePath();
    if (!exists(path))
    {
        version (Windows)
        {
            if (exists(`A:\Virtual Devices\Private.vhdx`))
            {
                cfg.profiles ~= VhdProfile("Private Vault", `A:\Virtual Devices\Private.vhdx`, "", true);
            }
        }
        return cfg;
    }
    try
    {
        cfg = parseProfilesKdl(readText(path));
    }
    catch (Exception)
    {
    }
    return cfg;
}

bool saveProfiles(in VuConfig cfg) @trusted
{
    try
    {
        const path = profilesFilePath();
        mkdirRecurse(dirName(path));
        write(path, serializeProfilesKdl(cfg));
        return true;
    }
    catch (Exception)
    {
        return false;
    }
}

unittest
{
    VuConfig cfg;
    cfg.darkMode = false;
    cfg.autoCheckUpdates = true;
    cfg.verboseLogging = true;
    cfg.profiles ~= VhdProfile("Private", `A:\Virtual Devices\Private.vhdx`, "bw-1234", true);
    const kdl = serializeProfilesKdl(cfg);
    auto back = parseProfilesKdl(kdl);
    assert(!back.darkMode);
    assert(back.verboseLogging);
    assert(back.profiles.length == 1);
    assert(back.profiles[0].name == "Private");
    assert(back.profiles[0].vhdxPath == `A:\Virtual Devices\Private.vhdx`);
    assert(back.profiles[0].bitwardenItemId == "bw-1234");
}
