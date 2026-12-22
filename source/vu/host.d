/// Headless smoke + GPU windowed (GLFW + Vello) host for `vhd-unlock`.
module vu.host;

import app_essentials;
import dew;
import dui;
import std.stdio : stderr, writeln;
import vu.bitlocker;
import vu.profiles;
import vu.ui;
import vu.versioninfo;
import vu.virtdisk;

void initSession(ref VuSession s) @trusted
{
    s.cfg = loadProfiles();
    s.isAdmin = isProcessElevated();
    s.darkMode = State!bool(s.cfg.darkMode);
    s.autoCheckUpdates = State!bool(s.cfg.autoCheckUpdates);
    s.verboseLogging = State!bool(s.cfg.verboseLogging);

    BuildInfo bi;
    bi.appId = APP_ID;
    bi.appName = APP_NAME;
    bi.appVersion = APP_VERSION;
    bi.toolkit = "D + dui / dew / tgc + VirtDisk.dll";
    bi.repoSlug = APP_REPO;
    bi.issuesUrl = "https://github.com/" ~ APP_REPO ~ "/issues";
    s.essentials = new AppEssentials(bi, s.cfg.verboseLogging);
}

void wireActions(ref VuSession s) @trusted
{
    auto sp = &s;

    sp.onRefresh = () @trusted {
        sp.isAdmin = isProcessElevated();
        if (auto p = sp.activeProfile())
            sp.status = probeVhdStatus(p.vhdxPath);
        sp.bump();
    };

    sp.onSelectProfile = (size_t idx) @trusted {
        if (idx >= sp.cfg.profiles.length) return;
        sp.selectedProfile = idx;
        sp.status = probeVhdStatus(sp.cfg.profiles[idx].vhdxPath);
        sp.bump();
    };

    sp.onAddProfile = () @trusted {
        if (!sp.newProfilePath.value.length) return;
        VhdProfile p;
        p.name = sp.newProfileName.value.length ? sp.newProfileName.value : "VHD Container";
        p.vhdxPath = sp.newProfilePath.value;
        p.bitwardenItemId = sp.newProfileBwId.value;
        sp.cfg.profiles ~= p;
        saveProfiles(sp.cfg);
        sp.selectedProfile = sp.cfg.profiles.length - 1;
        sp.newProfileName = "";
        sp.newProfilePath = "";
        sp.newProfileBwId = "";
        sp.status = probeVhdStatus(p.vhdxPath);
        sp.statusMsg = "Saved non-secret profile: " ~ p.name;
        sp.bump();
    };

    sp.onUnlockBitwarden = () @trusted {
        auto p = sp.activeProfile();
        if (p is null) return;
        auto r = mountAndUnlockViaBitwarden(p.vhdxPath, p.bitwardenItemId);
        sp.statusMsg = r.message;
        sp.status = probeVhdStatus(p.vhdxPath);
        sp.bump();
    };

    sp.onUnlockPassword = () @trusted {
        auto p = sp.activeProfile();
        if (p is null) return;
        char[] buf = sp.passwordInput.value.dup;
        sp.passwordInput = "";
        auto r = unlockBitLockerStdin(p.vhdxPath, buf, sp.recoveryMode.value);
        sp.statusMsg = r.message;
        sp.status = probeVhdStatus(p.vhdxPath);
        sp.bump();
    };

    sp.onLockEject = () @trusted {
        auto p = sp.activeProfile();
        if (p is null) return;
        auto r = lockAndEjectVhd(p.vhdxPath, sp.status.driveLetter);
        sp.statusMsg = r.message;
        sp.status = probeVhdStatus(p.vhdxPath);
        sp.bump();
    };

    sp.onOpenDrive = () @trusted {
        if (!sp.status.driveLetter.length) return;
        version (Windows)
        {
            import std.process : Config, spawnProcess;
            try { spawnProcess(["explorer.exe", sp.status.driveLetter ~ `\`], null, Config.suppressConsole); } catch (Exception) {}
        }
    };

    sp.onRelaunchAdmin = () @trusted {
        if (relaunchElevated())
            sp.statusMsg = "Launched elevated UAC prompt.";
        else
            sp.statusMsg = "Elevation request cancelled or unavailable.";
        sp.bump();
    };

    sp.onCheckUpdates = () @trusted {
        if (sp.essentials !is null) sp.essentials.checkForUpdates();
        sp.bump();
    };
    sp.onInstallUpdate = () @trusted {
        if (sp.essentials !is null) sp.essentials.installUpdate();
        sp.bump();
    };
    sp.onCopyDebug = () @trusted {
        if (sp.essentials !is null) sp.essentials.copyDebugInfo();
        sp.bump();
    };
    sp.onExportDebugDump = () @trusted {
        if (sp.essentials !is null)
            sp.statusMsg = "Exported debug dump: " ~ sp.essentials.exportDebugDumpFile();
        sp.bump();
    };
    sp.onOpenLogFile = () @trusted {
        if (sp.essentials !is null) sp.essentials.openLogFile();
    };
    sp.onOpenLogsFolder = () @trusted {
        if (sp.essentials !is null) sp.essentials.openLogsFolder();
    };
}

int runHeadlessSmoke() @trusted
{
    writeln(appVersionLine());
    VuSession s;
    initSession(s);
    wireActions(s);
    if (!s.cfg.profiles.length)
        s.cfg.profiles ~= VhdProfile("Demo Vault", `A:\Virtual Devices\Demo.vhdx`, "", true);
    s.status.fileExists = true;
    s.status.state = VhdVolumeState.detached;
    s.status.message = "Smoke check container.";

    DuiApp app;
    bindVuStates(app, s);
    s.onToggleTheme = () @trusted {
        s.darkMode = !s.darkMode.value;
        app.theme.setMode(s.darkMode.value ? ThemeMode.dark : ThemeMode.light);
        s.bump();
    };

    app.init((ref UiBuilder ui) { return buildVuRoot(s); }, new SoftwareBackend(1060, 680));
    app.theme.reset(ThemeMode.dark);
    app.dew.resize(1060, 680);
    app.frame();
    const darkCmds = app.dew.list.cmds.length;

    app.theme.reset(ThemeMode.light);
    s.darkMode = false;
    app.frame();
    const lightCmds = app.dew.list.cmds.length;

    s.activePage = 1;
    app.frame();
    const settingsCmds = app.dew.list.cmds.length;

    writeln("smoke OK: dark=", darkCmds, " light=", lightCmds, " settings=", settingsCmds, " admin=", s.isAdmin);
    return (darkCmds > 10 && lightCmds > 10 && settingsCmds > 10) ? 0 : 1;
}

version (VuWindowed)
{
    import glfw3.api;
    import std.utf : encode;

    version (Windows)
    {
        import core.sys.windows.windows : GetModuleHandleA, HWND;
        extern (C) HWND glfwGetWin32Window(GLFWwindow* window);
    }

    private struct VuQueuedKey { int key; int act; int mods; }
    private struct VuCbCtx
    {
        double scrollOx = 0, scrollOy = 0;
        bool hasScroll = false;
        uint[64] chars;
        size_t charCount = 0;
        VuQueuedKey[64] keys;
        size_t keyCount = 0;
    }

    private extern (C) void vuScrollCb(GLFWwindow* w, double ox, double oy) nothrow @nogc
    {
        auto ctx = cast(VuCbCtx*) glfwGetWindowUserPointer(w);
        if (ctx is null) return;
        ctx.scrollOx += ox; ctx.scrollOy += oy; ctx.hasScroll = true;
    }

    private extern (C) void vuCharCb(GLFWwindow* w, uint codepoint) nothrow @nogc
    {
        auto ctx = cast(VuCbCtx*) glfwGetWindowUserPointer(w);
        if (ctx is null || ctx.charCount >= ctx.chars.length) return;
        ctx.chars[ctx.charCount++] = codepoint;
    }

    private extern (C) void vuKeyCb(GLFWwindow* w, int key, int scancode, int act, int mods) nothrow @nogc
    {
        auto ctx = cast(VuCbCtx*) glfwGetWindowUserPointer(w);
        if (ctx is null || ctx.keyCount >= ctx.keys.length) return;
        ctx.keys[ctx.keyCount++] = VuQueuedKey(key, act, mods);
    }

    int runWindowedApp() @trusted
    {
        if (!glfwInit()) { stderr.writeln("glfwInit failed"); return 1; }
        scope (exit) glfwTerminate();

        glfwWindowHint(GLFW_CLIENT_API, GLFW_NO_API);
        enum int winW = 1080;
        enum int winH = 700;
        auto window = glfwCreateWindow(winW, winH, "VHD Unlock", null, null);
        if (window is null) return 1;
        scope (exit) glfwDestroyWindow(window);

        auto gpu = new VelloRenderBackend();
        version (Windows)
        {
            gpu.attach(cast(void*) glfwGetWin32Window(window), cast(void*) GetModuleHandleA(null), winW, winH);
        }
        if (!gpu.attached) return 1;
        scope (exit) gpu.shutdown();

        VuSession s;
        initSession(s);
        wireActions(s);
        s.essentials.onRequestQuit = () @trusted { glfwSetWindowShouldClose(window, 1); };
        if (auto p = s.activeProfile())
            s.status = probeVhdStatus(p.vhdxPath);

        DuiApp app;
        bindVuStates(app, s);
        s.onToggleTheme = () @trusted {
            s.darkMode = !s.darkMode.value;
            s.cfg.darkMode = s.darkMode.value;
            saveProfiles(s.cfg);
            app.theme.setMode(s.darkMode.value ? ThemeMode.dark : ThemeMode.light);
            s.bump();
        };

        app.init((ref UiBuilder ui) { return buildVuRoot(s); }, gpu);
        app.theme.reset(s.cfg.darkMode ? ThemeMode.dark : ThemeMode.light);

        VuCbCtx ctx;
        glfwSetWindowUserPointer(window, &ctx);
        glfwSetScrollCallback(window, &vuScrollCb);
        glfwSetCharCallback(window, &vuCharCb);
        glfwSetKeyCallback(window, &vuKeyCb);

        bool mouseWasDown = false;
        double lastMx = -1, lastMy = -1;
        while (!glfwWindowShouldClose(window))
        {
            glfwWaitEventsTimeout(0.033);
            int fw, fh;
            glfwGetFramebufferSize(window, &fw, &fh);
            if (fw <= 0 || fh <= 0) continue;
            float sx = 1f, sy = 1f;
            glfwGetWindowContentScale(window, &sx, &sy);
            app.dew.syncFromFramebuffer(fw, fh, ScaleFactor(sx, sy));

            double mx = 0, my = 0;
            glfwGetCursorPos(window, &mx, &my);
            if (ctx.hasScroll)
            {
                WheelEvent wev;
                wev.x = cast(float) mx; wev.y = cast(float) my;
                wev.dx = cast(float)(ctx.scrollOx * 48.0);
                wev.dy = cast(float)(-ctx.scrollOy * 108.0);
                ctx.scrollOx = 0; ctx.scrollOy = 0; ctx.hasScroll = false;
                app.wheel(wev);
            }
            if (ctx.charCount > 0)
            {
                foreach (ci; 0 .. ctx.charCount)
                {
                    char[4] cbuf;
                    const n = encode(cbuf, cast(dchar) ctx.chars[ci]);
                    TextInputEvent tev;
                    tev.text = cbuf[0 .. n].idup;
                    app.textInput(tev);
                }
                ctx.charCount = 0;
            }
            if (ctx.keyCount > 0)
            {
                foreach (ki; 0 .. ctx.keyCount)
                {
                    const qk = ctx.keys[ki];
                    if (qk.act != GLFW_PRESS && qk.act != GLFW_REPEAT && qk.act != GLFW_RELEASE) continue;
                    string kname;
                    switch (qk.key)
                    {
                        case GLFW_KEY_ENTER: case GLFW_KEY_KP_ENTER: kname = "Enter"; break;
                        case GLFW_KEY_BACKSPACE: kname = "Backspace"; break;
                        case GLFW_KEY_ESCAPE: kname = "Escape"; break;
                        case GLFW_KEY_TAB: kname = "Tab"; break;
                        case GLFW_KEY_LEFT: kname = "ArrowLeft"; break;
                        case GLFW_KEY_RIGHT: kname = "ArrowRight"; break;
                        case GLFW_KEY_DELETE: kname = "Delete"; break;
                        case GLFW_KEY_SPACE: kname = "Space"; break;
                        default: continue;
                    }
                    KeyEvent kev;
                    kev.key = kname;
                    kev.phase = qk.act == GLFW_RELEASE ? KeyPhase.Up : KeyPhase.Down;
                    kev.shift = (qk.mods & GLFW_MOD_SHIFT) != 0;
                    kev.ctrl = (qk.mods & GLFW_MOD_CONTROL) != 0;
                    kev.alt = (qk.mods & GLFW_MOD_ALT) != 0;
                    kev.meta = (qk.mods & GLFW_MOD_SUPER) != 0;
                    app.key(kev);
                }
                ctx.keyCount = 0;
            }
            const down = glfwGetMouseButton(window, GLFW_MOUSE_BUTTON_LEFT) == GLFW_PRESS;
            if (down != mouseWasDown || mx != lastMx || my != lastMy)
            {
                PointerEvent ev;
                ev.x = cast(float) mx; ev.y = cast(float) my;
                ev.kind = PointerKind.Mouse;
                ev.phase = (down != mouseWasDown)
                    ? (down ? PointerPhase.Down : PointerPhase.Up)
                    : PointerPhase.Move;
                ev.button = PointerButton.Left;
                ev.pressed = down;
                ev.primary = true;
                app.pointer(ev);
                if (down != mouseWasDown) app.requestRebuild();
            }
            mouseWasDown = down;
            lastMx = mx;
            lastMy = my;
            app.frame();
        }
        return 0;
    }
}
