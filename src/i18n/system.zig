//! Read the preferred interface language once, not the region used for formatting.
const std = @import("std");
const builtin = @import("builtin");

pub fn preferred(buf: *[128]u8) ?[]const u8 {
    switch (builtin.os.tag) {
        .macos => {
            const list = CFLocaleCopyPreferredLanguages() orelse return null;
            defer CFRelease(list);
            if (CFArrayGetCount(list) == 0) return null;
            const first = CFArrayGetValueAtIndex(list, 0) orelse return null;
            if (CFStringGetCString(first, buf, buf.len, 0x08000100) == 0) return null;
            return std.mem.sliceTo(buf, 0);
        },
        .windows => {
            // Primary LANGID is independent of the Chinese script and region.
            const id = GetUserDefaultUILanguage();
            if (id == 0) return null;
            return if (id & 0x3ff == 0x04) "zh" else "en";
        },
        else => return null,
    }
}

extern fn CFLocaleCopyPreferredLanguages() ?*const anyopaque;
extern fn CFArrayGetCount(*const anyopaque) isize;
extern fn CFArrayGetValueAtIndex(*const anyopaque, isize) ?*const anyopaque;
extern fn CFStringGetCString(*const anyopaque, [*]u8, isize, u32) u8;
extern fn CFRelease(*const anyopaque) void;
extern "kernel32" fn GetUserDefaultUILanguage() callconv(.winapi) u16;
