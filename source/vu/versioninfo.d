/// Version metadata for `vhd-unlock` (single source of truth: root `VERSION`).
module vu.versioninfo;

import std.string : strip;

enum string APP_ID = "vhd-unlock";
enum string APP_NAME = "VHD Unlock";
enum string APP_REPO = "Desktop-Tooling/vhd-unlock";
enum string APP_VERSION = import("VERSION").strip;

string appVersionLine() @safe pure nothrow
{
    return APP_NAME ~ " v" ~ APP_VERSION;
}
