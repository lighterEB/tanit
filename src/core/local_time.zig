//! Read the local calendar without a shell, project directory or network request.
const std = @import("std");

extern fn CFTimeZoneCopySystem() ?*const anyopaque;
extern fn CFTimeZoneGetSecondsFromGMT(*const anyopaque, f64) f64;
extern fn CFAbsoluteTimeGetCurrent() f64;
extern fn CFRelease(*const anyopaque) void;
extern "kernel32" fn GetLocalTime(*[8]u16) callconv(.winapi) void;

const LocalTime = @This();
year: u16,
month: u16,
day: u16,
hour: u16,
minute: u16,
second: u16,

pub fn now() ?LocalTime {
    switch (@import("builtin").os.tag) {
        .macos => {
            const zone = CFTimeZoneCopySystem() orelse return null;
            defer CFRelease(zone);
            const instant = CFAbsoluteTimeGetCurrent();
            // Core Foundation counts from 2001-01-01 UTC.
            const local = instant + 978307200 + CFTimeZoneGetSecondsFromGMT(zone, instant);
            if (local < 0) return null;
            const epoch: std.time.epoch.EpochSeconds = .{ .secs = @intFromFloat(local) };
            const year_day = epoch.getEpochDay().calculateYearDay();
            const date = year_day.calculateMonthDay();
            const time = epoch.getDaySeconds();
            return .{
                .year = year_day.year,
                .month = date.month.numeric(),
                .day = date.day_index + 1,
                .hour = time.getHoursIntoDay(),
                .minute = time.getMinutesIntoHour(),
                .second = time.getSecondsIntoMinute(),
            };
        },
        .windows => {
            var t: [8]u16 = undefined;
            GetLocalTime(&t);
            return .{ .year = t[0], .month = t[1], .day = t[3], .hour = t[4], .minute = t[5], .second = t[6] };
        },
        else => return null,
    }
}

pub fn text(t: LocalTime, a: std.mem.Allocator) ![]const u8 {
    return a.print("{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}", .{ t.year, t.month, t.day, t.hour, t.minute, t.second });
}
