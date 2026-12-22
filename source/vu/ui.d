/// DUI layout for `vhd-unlock`: profile list, live status pill, secret-pipe unlock, and Updates & Diagnostics.
module vu.ui;

import app_essentials;
import dew;
import dui;
import std.format : format;
import vu.bitlocker;
import vu.profiles;
import vu.versioninfo;

struct VuSession
{
    VuConfig cfg;
    AppEssentials essentials;
    VhdStatusReport status;
    bool isAdmin;

    State!size_t activePage; // 0 = Vaults, 1 = Settings
    State!size_t selectedProfile;
    State!bool darkMode;
    State!bool autoCheckUpdates;
    State!bool verboseLogging;
    State!bool recoveryMode;
    State!string passwordInput;
    State!string newProfileName;
    State!string newProfilePath;
    State!string newProfileBwId;
    State!string statusMsg;
    State!ulong rev;

    void bump() @safe { rev = rev.value + 1; }

    VhdProfile* activeProfile() @trusted
    {
        const i = selectedProfile.value;
        if (i >= cfg.profiles.length) return null;
        return &cfg.profiles[i];
    }

    void delegate() @safe onRefresh;
    void delegate() @safe onAddProfile;
    void delegate(size_t) @safe onSelectProfile;
    void delegate() @safe onUnlockBitwarden;
    void delegate() @safe onUnlockPassword;
    void delegate() @safe onLockEject;
    void delegate() @safe onOpenDrive;
    void delegate() @safe onRelaunchAdmin;
    void delegate() @safe onToggleTheme;
    void delegate() @safe onCheckUpdates;
    void delegate() @safe onInstallUpdate;
    void delegate() @safe onCopyDebug;
    void delegate() @safe onExportDebugDump;
    void delegate() @safe onOpenLogFile;
    void delegate() @safe onOpenLogsFolder;
}

void bindVuStates(ref DuiApp app, ref VuSession s) @trusted
{
    app.bind(s.activePage);
    app.bind(s.selectedProfile);
    app.bind(s.darkMode);
    app.bind(s.autoCheckUpdates);
    app.bind(s.verboseLogging);
    app.bind(s.recoveryMode);
    app.bind(s.passwordInput);
    app.bind(s.newProfileName);
    app.bind(s.newProfilePath);
    app.bind(s.newProfileBwId);
    app.bind(s.statusMsg);
    app.bind(s.rev);
}

private string formatBytesHuman(ulong b) @safe pure
{
    if (b >= 1_099_511_627_776UL)
        return format("%.2f TB", cast(double) b / 1_099_511_627_776.0);
    if (b >= 1_073_741_824UL)
        return format("%.2f GB", cast(double) b / 1_073_741_824.0);
    if (b >= 1_048_576UL)
        return format("%.1f MB", cast(double) b / 1_048_576.0);
    return format("%u B", b);
}

private ClickHandler makeProfileSelect(VuSession* sp, size_t idx) @trusted
{
    return () @trusted {
        if (sp.onSelectProfile !is null)
            sp.onSelectProfile(idx);
    };
}

private Widget buildTopBar(ref VuSession s) @trusted
{
    auto sp = &s;
    const isSettings = s.activePage.value == 1;
    Widget[] items;
    items ~= VectorIcon(lucideShield(), 18);
    items ~= Label(APP_NAME, LabelStyle.headline);
    items ~= Container().width(8).height(1);
    items ~= StyledButton("Vaults", isSettings ? ButtonVariant.plain : ButtonVariant.secondary,
        () @trusted { sp.activePage = 0; });
    items ~= StyledButton("Refresh", ButtonVariant.plain, sp.onRefresh);
    items ~= Spacer();
    items ~= Badge(s.isAdmin ? "Admin" : "Standard User", s.isAdmin ? BadgeVariant.accent : BadgeVariant.outline);
    if (!s.isAdmin)
        items ~= StyledButton("Relaunch Elevated", ButtonVariant.bordered, sp.onRelaunchAdmin);
    items ~= ThemeToggleButton(s.darkMode.value, sp.onToggleTheme);
    items ~= StyledButton("Settings", isSettings ? ButtonVariant.secondary : ButtonVariant.plain,
        () @trusted { sp.activePage = 1; });

    return hintSurface(
        HStack(items)
            .spacing(6)
            .paddingXY(12, 6)
            .width(Length.percent(100))
            .height(StandardTopBarHeight)
            .alignItems(AlignItems.Center),
        SurfaceRole.toolbar, true
    );
}

private Widget statusBadge(VhdVolumeState st, string dl) @safe
{
    final switch (st)
    {
        case VhdVolumeState.unlocked:
            return Badge(dl.length ? ("Unlocked (" ~ dl ~ "\\)") : "Unlocked", BadgeVariant.accent);
        case VhdVolumeState.attachedLocked:
            return Badge("Attached · Locked", BadgeVariant.secondary);
        case VhdVolumeState.unencryptedMounted:
            return Badge(dl.length ? ("Mounted (" ~ dl ~ "\\)") : "Mounted", BadgeVariant.secondary);
        case VhdVolumeState.detached:
            return Badge("Detached", BadgeVariant.outline);
        case VhdVolumeState.missing:
            return Badge("Missing", BadgeVariant.destructive);
        case VhdVolumeState.error:
            return Badge("Error", BadgeVariant.destructive);
    }
}

private Widget buildSidebar(ref VuSession s) @trusted
{
    auto sp = &s;
    Widget[] rows;
    foreach (idx, ref p; s.cfg.profiles)
    {
        const sel = idx == s.selectedProfile.value;
        rows ~= StyledButton(
            p.name.length ? p.name : p.vhdxPath,
            sel ? ButtonVariant.secondary : ButtonVariant.plain,
            makeProfileSelect(sp, idx)
        );
    }
    if (!rows.length)
        rows ~= Label("No profiles saved yet.", LabelStyle.tertiary);

    auto addCard = Card(
        Label("Add Profile (non-secret)", LabelStyle.headline),
        boundTextField(s.newProfileName, "Display name..."),
        boundTextField(s.newProfilePath, "Path to .vhd / .vhdx..."),
        boundTextField(s.newProfileBwId, "Bitwarden Item ID (optional)"),
        StyledButton("Save Profile", ButtonVariant.bordered, sp.onAddProfile)
    );

    return hintSurface(
        VStack(
            Label("Saved Containers", LabelStyle.headline),
            VStack(rows).spacing(4).width(Length.percent(100)).alignItems(AlignItems.Stretch),
            Spacer(),
            addCard
        ).spacing(10).padding(12).width(Length.px(300f)).height(Length.percent(100)).alignItems(AlignItems.Stretch),
        SurfaceRole.sidebar, false
    );
}

private Widget buildVaultDetail(ref VuSession s) @trusted
{
    auto sp = &s;
    auto prof = s.activeProfile();
    if (prof is null)
    {
        return VStack(
            Card(
                Label("No VHD container selected", LabelStyle.title3),
                Label("Add a non-secret profile on the left to inspect, unlock via Bitwarden secret-pipe, or mount using a stdin-piped password.", LabelStyle.secondary).wrap(true)
            )
        ).padding(20).flexGrow(1).width(Length.percent(100));
    }

    auto summaryCard = Card(
        HStack(
            Label(prof.name.length ? prof.name : "VHD Container", LabelStyle.title2),
            Spacer(),
            statusBadge(s.status.state, s.status.driveLetter)
        ).width(Length.percent(100)).alignItems(AlignItems.Center),
        Label(prof.vhdxPath, LabelStyle.secondary),
        HStack(
            Label(s.status.fileExists ? formatBytesHuman(s.status.fileSizeBytes) : "File not found", LabelStyle.tertiary),
            Label(s.status.physicalDrive.length ? ("· " ~ s.status.physicalDrive) : "", LabelStyle.tertiary)
        ).spacing(6),
        Label(s.status.message, LabelStyle.secondary).wrap(true)
    );

    Widget[] unlockRows;
    if (prof.bitwardenItemId.length)
    {
        unlockRows ~= HStack(
            StyledButton("Unlock via Bitwarden", ButtonVariant.accent, sp.onUnlockBitwarden, !s.isAdmin),
            Label("Item ID: " ~ prof.bitwardenItemId, LabelStyle.tertiary)
        ).spacing(10).alignItems(AlignItems.Center);
    }
    unlockRows ~= HStack(
        boundTextField(s.passwordInput, s.recoveryMode.value ? "BitLocker recovery key (stdin pipe)..." : "BitLocker password (stdin pipe)...").flexGrow(1),
        StyledButton(s.recoveryMode.value ? "Mode: Recovery" : "Mode: Password", ButtonVariant.plain,
            () @trusted { sp.recoveryMode = !sp.recoveryMode.value; }),
        StyledButton("Unlock", ButtonVariant.secondary, sp.onUnlockPassword, !s.isAdmin)
    ).spacing(8).width(Length.percent(100)).alignItems(AlignItems.Center);
    unlockRows ~= Label("Secrets are delivered strictly via stdin pipe in memory — never on argv or written to disk.", LabelStyle.caption);

    auto actionsCard = Card(
        Label("Unlock & Mount", LabelStyle.headline),
        VStack(unlockRows).spacing(10).width(Length.percent(100)).alignItems(AlignItems.Stretch),
        Separator(false),
        HStack(
            StyledButton("Open Drive", ButtonVariant.bordered, sp.onOpenDrive, s.status.driveLetter.length == 0),
            StyledButton("Lock & Eject", ButtonVariant.destructive, sp.onLockEject, !s.isAdmin),
            Spacer()
        ).spacing(8).width(Length.percent(100)).alignItems(AlignItems.Center)
    );

    Widget footer = s.statusMsg.value.length
        ? Alert("Status", s.statusMsg.value)
        : Container().height(1);

    return VStack(
        summaryCard,
        actionsCard,
        footer
    ).spacing(14).padding(20).flexGrow(1).width(Length.percent(100)).alignItems(AlignItems.Stretch);
}

private Widget buildSettingsPage(ref VuSession s) @trusted
{
    UpdatesDiagnosticsModel dm;
    dm.appName = APP_NAME;
    dm.currentVersion = APP_VERSION;
    dm.buildId = APP_VERSION;
    dm.toolkit = "dui / dew + VirtDisk.dll";
    dm.daemonStatus = "standalone";
    if (s.essentials !is null)
    {
        auto snap = s.essentials.snapshot();
        dm.installChannel = snap.installChannel;
        dm.updatePolicy = snap.updatePolicy;
        dm.updateStatus = snap.updateStatus;
        dm.statusMessage = snap.statusMessage;
        dm.latestVersion = snap.latestVersion;
        dm.managedCommand = snap.managedCommand;
        dm.releaseNotesUrl = snap.releaseNotesUrl;
        dm.canApply = snap.canApply;
        dm.busy = snap.busy;
        dm.osVersion = snap.osVersion;
        dm.configDir = snap.configDir;
        dm.dataDir = snap.dataDir;
        dm.executablePath = snap.executablePath;
        dm.logFilePath = snap.logFilePath;
        dm.logsDir = snap.logsDir;
        dm.debugPreview = snap.debugReportMarkdown;
    }
    UpdatesDiagnosticsActions acts;
    acts.onCheckForUpdates = s.onCheckUpdates;
    acts.onInstallUpdate = s.onInstallUpdate;
    acts.onCopyDebugInfo = s.onCopyDebug;
    acts.onExportDebugDump = s.onExportDebugDump;
    acts.onOpenLogFile = s.onOpenLogFile;
    acts.onOpenLogsFolder = s.onOpenLogsFolder;

    return ScrollView(
        VStack(
            PageHeader("Updates & Diagnostics", "Version checks, redacted debug summary, and rotating application logs."),
            UpdatesDiagnosticsSection(dm, acts, s.autoCheckUpdates, s.verboseLogging)
        ).spacing(14).padding(20).width(Length.percent(100)).alignItems(AlignItems.Stretch)
    ).flexGrow(1).width(Length.percent(100));
}

Widget buildVuRoot(ref VuSession s) @trusted
{
    Widget body = s.activePage.value == 1
        ? buildSettingsPage(s)
        : HStack(buildSidebar(s), buildVaultDetail(s))
            .spacing(0).flexGrow(1).width(Length.percent(100)).height(Length.percent(100)).alignItems(AlignItems.Stretch);

    return hintSurface(
        VStack(
            buildTopBar(s),
            body
        ).spacing(0).width(Length.percent(100)).height(Length.percent(100)).alignItems(AlignItems.Stretch),
        SurfaceRole.window
    );
}
