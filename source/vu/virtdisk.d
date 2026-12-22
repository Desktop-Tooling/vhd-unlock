/// Native Win32 `VirtDisk.dll` bindings and UAC elevation helpers.
module vu.virtdisk;

version (Windows)
{
    import core.sys.windows.basetyps : GUID;
    import core.sys.windows.windef : BOOL, DWORD, HANDLE, LPWSTR, PCWSTR, ULONG;
    import core.sys.windows.winnt : ACCESS_MASK, TOKEN_QUERY;
    import core.sys.windows.winbase : CloseHandle, GetCurrentProcess;
    import std.utf : toUTF16z;

    extern (Windows) nothrow @nogc
    {
        BOOL OpenProcessToken(HANDLE ProcessHandle, DWORD DesiredAccess, HANDLE* TokenHandle);
        BOOL GetTokenInformation(HANDLE TokenHandle, int TokenInformationClass,
            void* TokenInformation, DWORD TokenInformationLength, DWORD* ReturnLength);
    }

    private enum int TokenElevation = 20;
    private struct TOKEN_ELEVATION
    {
        DWORD TokenIsElevated;
    }

    // Virtual Disk API structs & constants
    struct VIRTUAL_STORAGE_TYPE
    {
        ULONG DeviceId;
        GUID VendorId;
    }

    enum ULONG VIRTUAL_STORAGE_TYPE_DEVICE_UNKNOWN = 0;
    enum ULONG VIRTUAL_STORAGE_TYPE_DEVICE_VHD = 2;
    enum ULONG VIRTUAL_STORAGE_TYPE_DEVICE_VHDX = 3;

    immutable GUID VIRTUAL_STORAGE_TYPE_VENDOR_MICROSOFT = GUID(
        0xec984aec, 0xa0f9, 0x47e9,
        [0x90, 0x1f, 0x71, 0x41, 0x5a, 0x66, 0x34, 0x5b]
    );

    enum int OPEN_VIRTUAL_DISK_VERSION_1 = 1;
    enum uint VIRTUAL_DISK_ACCESS_ATTACH_RW = 0x00020000;
    enum uint VIRTUAL_DISK_ACCESS_DETACH = 0x00040000;
    enum uint VIRTUAL_DISK_ACCESS_GET_INFO = 0x00080000;
    enum uint VIRTUAL_DISK_ACCESS_ALL = 0x003f0000;

    enum uint OPEN_VIRTUAL_DISK_FLAG_NONE = 0x00000000;
    enum uint ATTACH_VIRTUAL_DISK_FLAG_NONE = 0x00000000;
    enum uint ATTACH_VIRTUAL_DISK_FLAG_PERMANENT_LIFETIME = 0x00000004;
    enum uint DETACH_VIRTUAL_DISK_FLAG_NONE = 0x00000000;

    struct OPEN_VIRTUAL_DISK_PARAMETERS_V1
    {
        ULONG RWDepth;
    }

    struct OPEN_VIRTUAL_DISK_PARAMETERS
    {
        int Version;
        OPEN_VIRTUAL_DISK_PARAMETERS_V1 Version1;
    }

    extern (Windows) nothrow @nogc
    {
        DWORD OpenVirtualDisk(
            const(VIRTUAL_STORAGE_TYPE)* VirtualStorageType,
            PCWSTR Path,
            uint VirtualDiskAccessMask,
            uint Flags,
            OPEN_VIRTUAL_DISK_PARAMETERS* Parameters,
            HANDLE* Handle
        );

        DWORD AttachVirtualDisk(
            HANDLE VirtualDiskHandle,
            void* SecurityDescriptor,
            uint Flags,
            ULONG ProviderSpecificFlags,
            void* Parameters,
            void* Overlapped
        );

        DWORD DetachVirtualDisk(
            HANDLE VirtualDiskHandle,
            uint Flags,
            ULONG ProviderSpecificFlags
        );

        DWORD GetVirtualDiskPhysicalPath(
            HANDLE VirtualDiskHandle,
            ULONG* DiskPathSizeInBytes,
            wchar* DiskPath
        );
    }

    private VIRTUAL_STORAGE_TYPE storageTypeForPath(string path) @safe pure
    {
        import std.string : toLower;
        VIRTUAL_STORAGE_TYPE vst;
        vst.VendorId = VIRTUAL_STORAGE_TYPE_VENDOR_MICROSOFT;
        const lower = path.toLower();
        if (lower.length >= 5 && lower[$ - 5 .. $] == ".vhdx")
            vst.DeviceId = VIRTUAL_STORAGE_TYPE_DEVICE_VHDX;
        else if (lower.length >= 4 && lower[$ - 4 .. $] == ".vhd")
            vst.DeviceId = VIRTUAL_STORAGE_TYPE_DEVICE_VHD;
        else
            vst.DeviceId = VIRTUAL_STORAGE_TYPE_DEVICE_UNKNOWN;
        return vst;
    }

    /// Returns true if the current Windows process holds an elevated administrator token.
    bool isProcessElevated() @trusted nothrow
    {
        HANDLE token;
        if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token))
            return false;
        scope (exit) CloseHandle(token);
        TOKEN_ELEVATION elev;
        DWORD retLen = 0;
        if (!GetTokenInformation(token, TokenElevation, &elev, TOKEN_ELEVATION.sizeof, &retLen))
            return false;
        return elev.TokenIsElevated != 0;
    }

    /// Relaunches the current executable elevated via UAC (`ShellExecuteExW` with verb `"runas"`).
    bool relaunchElevated(string extraArgs = "") @trusted
    {
        import core.sys.windows.shellapi : SHELLEXECUTEINFOW, ShellExecuteExW, SEE_MASK_NOCLOSEPROCESS;
        import core.sys.windows.winuser : SW_SHOWNORMAL;
        import std.file : thisExePath;

        SHELLEXECUTEINFOW sei;
        sei.cbSize = SHELLEXECUTEINFOW.sizeof;
        sei.fMask = SEE_MASK_NOCLOSEPROCESS;
        sei.lpVerb = "runas"w.toUTF16z;
        sei.lpFile = thisExePath().toUTF16z;
        sei.lpParameters = extraArgs.length ? extraArgs.toUTF16z : null;
        sei.nShow = SW_SHOWNORMAL;
        return ShellExecuteExW(&sei) != 0;
    }

    /// Attach a VHD/VHDX permanently (so it stays attached after this handle closes).
    bool nativeAttachVhd(string path, out string physicalPath, out uint winError) @trusted
    {
        auto vst = storageTypeForPath(path);
        OPEN_VIRTUAL_DISK_PARAMETERS params;
        params.Version = OPEN_VIRTUAL_DISK_VERSION_1;
        params.Version1.RWDepth = 1;

        HANDLE hDisk;
        winError = OpenVirtualDisk(&vst, path.toUTF16z,
            VIRTUAL_DISK_ACCESS_ATTACH_RW | VIRTUAL_DISK_ACCESS_GET_INFO,
            OPEN_VIRTUAL_DISK_FLAG_NONE, &params, &hDisk);
        if (winError != 0)
            return false;
        scope (exit) CloseHandle(hDisk);

        winError = AttachVirtualDisk(hDisk, null,
            ATTACH_VIRTUAL_DISK_FLAG_PERMANENT_LIFETIME, 0, null, null);
        // ERROR_ACCESS_DENIED or already attached handled by caller; 0 == success
        if (winError != 0 && winError != 87)
            return false;

        wchar[260] buf;
        ULONG sz = cast(ULONG)(buf.length * wchar.sizeof);
        if (GetVirtualDiskPhysicalPath(hDisk, &sz, buf.ptr) == 0)
        {
            const chars = sz / wchar.sizeof;
            size_t len = 0;
            while (len < chars && len < buf.length && buf[len] != 0)
                len++;
            import std.conv : to;
            physicalPath = buf[0 .. len].to!string;
        }
        winError = 0;
        return true;
    }

    /// Detach a mounted VHD/VHDX container.
    bool nativeDetachVhd(string path, out uint winError) @trusted
    {
        auto vst = storageTypeForPath(path);
        OPEN_VIRTUAL_DISK_PARAMETERS params;
        params.Version = OPEN_VIRTUAL_DISK_VERSION_1;
        params.Version1.RWDepth = 1;

        HANDLE hDisk;
        winError = OpenVirtualDisk(&vst, path.toUTF16z,
            VIRTUAL_DISK_ACCESS_DETACH | VIRTUAL_DISK_ACCESS_GET_INFO,
            OPEN_VIRTUAL_DISK_FLAG_NONE, &params, &hDisk);
        if (winError != 0)
            return false;
        scope (exit) CloseHandle(hDisk);

        winError = DetachVirtualDisk(hDisk, DETACH_VIRTUAL_DISK_FLAG_NONE, 0);
        return winError == 0;
    }
}
else
{
    bool isProcessElevated() @safe nothrow { return false; }
    bool relaunchElevated(string extraArgs = "") @safe { return false; }
    bool nativeAttachVhd(string path, out string physicalPath, out uint winError) @safe
    {
        winError = 1;
        return false;
    }
    bool nativeDetachVhd(string path, out uint winError) @safe
    {
        winError = 1;
        return false;
    }
}
