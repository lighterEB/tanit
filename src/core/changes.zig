//! Bounded, local-only workspace evidence. Never persist file bodies or Git output.
const std = @import("std");
const workspace = @import("workspace.zig");
const git = @import("git.zig");
const Allocator = std.mem.Allocator;
const Dir = std.Io.Dir;
const max_entries = 256;
const max_names = 32 * 1024;

pub const Baseline = struct {
    source: enum { git, files, unavailable },
    entries: []const Entry = &.{},
    limited: bool = false,
};

pub const Entry = struct {
    path: []const u8,
    xy: ?[2]u8 = null,
    stamp: ?Stamp = null,
};
pub const Stamp = struct { size: u64, mtime: i96 };

pub fn cloneBaseline(a: std.mem.Allocator, base: Baseline) !Baseline {
    const entries = try a.alloc(Entry, base.entries.len);
    for (base.entries, entries) |src, *dst| {
        dst.* = .{
            .path = try a.dupe(u8, src.path),
            .xy = src.xy,
            .stamp = src.stamp,
        };
    }
    return .{ .source = base.source, .entries = entries, .limited = base.limited };
}

pub fn checkPath(path: []const u8) !void {
    try workspace.validate(path);
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |part| if (std.ascii.eqlIgnoreCase(part, ".git")) return error.InvalidPath;
}

fn validStatus(xy: [2]u8) bool {
    if (std.mem.eql(u8, &xy, "??")) return true;
    for (xy) |c| if (std.mem.findScalar(u8, " MADTU", c) == null) return false;
    return !std.mem.eql(u8, &xy, "  ");
}

pub fn validate(base: Baseline) !void {
    if (base.entries.len > max_entries) return error.InvalidBaseline;
    var bytes: usize = 0;
    for (base.entries) |entry| {
        try checkPath(entry.path);
        bytes += entry.path.len;
        if (bytes > max_names) return error.InvalidBaseline;
        switch (base.source) {
            .git => if (!validStatus(entry.xy orelse return error.InvalidBaseline)) return error.InvalidBaseline,
            .files => if (entry.stamp == null or entry.xy != null) return error.InvalidBaseline,
            .unavailable => return error.InvalidBaseline,
        }
    }
}

/// Metadata only, including when rechecking a path missing from a later sample.
pub fn stamp(io: std.Io, root: []const u8, path: []const u8) !Stamp {
    try checkPath(path);
    if (!std.fs.path.isAbsolute(root)) return error.InvalidProject;
    var dir = try Dir.openDirAbsolute(io, root, .{ .follow_symlinks = false });
    defer dir.close(io);
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |name| {
        const stat = try dir.statFile(io, name, .{ .follow_symlinks = false });
        if (parts.peek() == null) {
            if (stat.kind != .file) return error.InvalidPath;
            return .{ .size = stat.size, .mtime = stat.mtime.nanoseconds };
        }
        if (stat.kind != .directory) return error.InvalidPath;
        const child = try dir.openDir(io, name, .{ .follow_symlinks = false });
        dir.close(io);
        dir = child;
    }
    return error.InvalidPath;
}

const Builder = struct {
    a: Allocator,
    list: std.ArrayList(Entry) = .empty,
    remaining: usize = max_names,
    visits: usize = 512,
    limited: bool = false,

    fn add(b: *Builder, entry: Entry) !void {
        if (b.list.items.len == max_entries or entry.path.len > b.remaining) {
            b.limited = true;
            return;
        }
        var copy = entry;
        copy.path = try b.a.dupe(u8, entry.path);
        try b.list.append(b.a, copy);
        b.remaining -= entry.path.len;
    }

    // Only metadata, including for files that would require approval to read.
    fn walk(b: *Builder, io: std.Io, dir: Dir, prefix: []const u8, depth: usize) !void {
        var it = dir.iterate();
        while (try it.next(io)) |item| {
            if (b.visits == 0 or b.list.items.len == max_entries) {
                b.limited = true;
                return;
            }
            b.visits -= 1;
            if (item.name.len == 0 or item.name[0] == '.') continue;
            var buf: [1024]u8 = undefined;
            const path = std.fmt.bufPrint(&buf, "{s}{s}{s}", .{ prefix, if (prefix.len == 0) "" else "/", item.name }) catch {
                b.limited = true;
                continue;
            };
            checkPath(path) catch {
                b.limited = true;
                continue;
            };
            const stat = dir.statFile(io, item.name, .{ .follow_symlinks = false }) catch |err| {
                if (err == error.Canceled) return err;
                b.limited = true;
                continue;
            };
            if (stat.kind == .file) {
                try b.add(.{ .path = path, .stamp = .{ .size = stat.size, .mtime = stat.mtime.nanoseconds } });
            } else if (stat.kind == .directory and depth < 4) {
                const child = dir.openDir(io, item.name, .{ .iterate = true, .follow_symlinks = false }) catch |err| {
                    if (err == error.Canceled) return err;
                    b.limited = true;
                    continue;
                };
                defer child.close(io);
                try b.walk(io, child, path, depth + 1);
            } else b.limited = true;
        }
    }
};

// --no-renames makes each NUL-terminated record independent. In particular,
// a staged deletion and an untracked replacement may have the same name.
fn parse(a: Allocator, bytes: []const u8) !Builder {
    var b: Builder = .{ .a = a };
    var records = std.mem.splitScalar(u8, bytes, 0);
    while (records.next()) |line| {
        if (line.len == 0 and records.peek() == null) break;
        if (line.len < 4 or line[2] != ' ' or !validStatus(line[0..2].*) or records.peek() == null) return error.InvalidStatus;
        checkPath(line[3..]) catch {
            b.limited = true;
            continue;
        };
        try b.add(.{ .path = line[3..], .xy = line[0..2].* });
    }
    return b;
}

/// The caller owns the returned slices through its arena. Only run Git for a
/// real .git directory at this root, never discover a parent or follow gitfiles.
pub fn capture(io: std.Io, a: Allocator, root: []const u8, system_root: ?[]const u8) !Baseline {
    if (!std.fs.path.isAbsolute(root)) return error.InvalidProject;
    const dir = try Dir.openDirAbsolute(io, root, .{ .iterate = true, .follow_symlinks = false });
    defer dir.close(io);
    const meta = dir.statFile(io, ".git", .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => {
            var b: Builder = .{ .a = a };
            try b.walk(io, dir, "", 0);
            return .{ .source = .files, .entries = b.list.items, .limited = b.limited };
        },
        else => return err,
    };
    if (meta.kind != .directory) return .{ .source = .unavailable };
    var tmp = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer tmp.deinit();
    const bytes = git.porcelain(io, tmp.allocator(), root, system_root) catch |err| switch (err) {
        error.Canceled, error.OutOfMemory => return err,
        else => return .{ .source = .unavailable },
    };
    const result = try parse(a, bytes);
    // XY alone cannot distinguish two successive modifications to a dirty file.
    for (result.list.items) |*entry| {
        entry.stamp = stamp(io, root, entry.path) catch |err| switch (err) {
            error.Canceled => return err,
            else => null,
        };
    }
    return .{ .source = .git, .entries = result.list.items, .limited = result.limited };
}

test "NUL records preserve spaces, staged deletion and replacement; unsafe paths never enter evidence" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const b = try parse(arena.allocator(), "MM  a b\x00D  file\x00?? file\x00?? ../x\x00?? .git/config\x00");
    const base: Baseline = .{ .source = .git, .entries = b.list.items, .limited = b.limited };
    try validate(base);
    try std.testing.expect(base.limited and base.entries.len == 3);
    try std.testing.expectEqualStrings(" a b", base.entries[0].path);
    try std.testing.expectError(error.InvalidStatus, parse(arena.allocator(), "?? incomplete"));
    try std.testing.expectError(error.InvalidPath, validate(.{ .source = .git, .entries = &.{.{ .path = "../x", .xy = "??".* }} }));
}
