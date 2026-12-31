//! Host-agnostic user role definitions. Management never resolves skills or starts services.
const std = @import("std");
const profiles = @import("../core/profiles.zig");
const workspace = @import("../core/workspace.zig");
const Allocator = std.mem.Allocator;

pub const max_bytes = 65536;

pub fn list(io: std.Io, a: Allocator, home: ?[]const u8) ![]const []const u8 {
    return profiles.list(io, a, home);
}

pub fn readRaw(io: std.Io, a: Allocator, home: ?[]const u8, name: []const u8) ![]const u8 {
    const root = home orelse return error.UnknownProfile;
    const path = try profiles.pathFor(a, name);
    return workspace.read(io, a, root, path) catch |err| switch (err) {
        error.FileNotFound => return error.UnknownProfile,
        else => return err,
    };
}

pub fn create(io: std.Io, a: Allocator, home: ?[]const u8, name: []const u8, bytes: []const u8) !void {
    if (bytes.len > max_bytes) return error.FileTooBig;
    _ = try profiles.parse(a, bytes);
    const root = home orelse return error.UnknownProfile;
    const path = try profiles.pathFor(a, name);
    try workspace.ensureDirectory(io, root, @import("../core/paths.zig").agents_dir);
    return workspace.save(io, a, root, path, null, bytes);
}

pub fn update(io: std.Io, a: Allocator, home: ?[]const u8, name: []const u8, before: []const u8, bytes: []const u8) !void {
    if (bytes.len > max_bytes) return error.FileTooBig;
    _ = try profiles.parse(a, bytes);
    const root = home orelse return error.UnknownProfile;
    const path = try profiles.pathFor(a, name);
    return workspace.save(io, a, root, path, before, bytes);
}

pub fn copy(io: std.Io, a: Allocator, home: ?[]const u8, from: []const u8, to: []const u8) !void {
    const root = home orelse return error.UnknownProfile;
    const before = try readRaw(io, a, home, from);
    _ = try profiles.parse(a, before);
    return workspace.save(io, a, root, try profiles.pathFor(a, to), null, before);
}

pub fn setEnabled(io: std.Io, a: Allocator, home: ?[]const u8, name: []const u8, enabled: bool) !void {
    const root = home orelse return error.UnknownProfile;
    const path = try profiles.pathFor(a, name);
    const before = try readRaw(io, a, home, name);
    var def = try profiles.parse(a, before);
    try def.json.object.put(a, "enabled", .{ .bool = enabled });
    const bytes = try std.json.Stringify.valueAlloc(a, def.json, .{});
    try workspace.save(io, a, root, path, before, bytes);
}

pub fn showJson(io: std.Io, a: Allocator, home: ?[]const u8, name: []const u8, escape_unicode: bool) ![]const u8 {
    const before = try readRaw(io, a, home, name);
    const def = try profiles.parse(a, before);
    return std.json.Stringify.valueAlloc(a, def.json, .{ .escape_unicode = escape_unicode });
}
