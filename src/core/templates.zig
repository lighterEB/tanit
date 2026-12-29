//! Explicit, single-pass user templates. Values are literal, not shell or environment expressions.
const std = @import("std");
const workspace = @import("workspace.zig");
const Allocator = std.mem.Allocator;
const limit = 64 * 1024;

pub fn validName(name: []const u8) bool {
    if (name.len == 0 or name.len > 64) return false;
    for (name) |c| if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '-') return false;
    return true;
}

pub const Variables = struct {
    entries: [16]struct { key: []const u8, value: []const u8 } = undefined,
    count: usize = 0,

    pub fn add(self: *Variables, pair: []const u8) !void {
        const i = std.mem.findScalar(u8, pair, '=') orelse return error.InvalidTemplate;
        const key = pair[0..i];
        if (!validName(key) or self.count == self.entries.len or !std.unicode.utf8ValidateSlice(pair))
            return error.InvalidTemplate;
        for (self.entries[0..self.count]) |e| if (std.mem.eql(u8, key, e.key)) return error.InvalidTemplate;
        self.entries[self.count] = .{ .key = key, .value = pair[i + 1 ..] };
        self.count += 1;
    }
};

pub fn load(io: std.Io, a: Allocator, home: ?[]const u8, name: []const u8, vars: Variables) ![]const u8 {
    if (!validName(name)) return error.InvalidTemplate;
    const path = try a.print("{s}/{s}.md", .{ @import("paths.zig").templates_dir, name });
    const body = workspace.read(io, a, home orelse return error.UnknownTemplate, path) catch |err| switch (err) {
        error.FileNotFound => return error.UnknownTemplate,
        else => return err,
    };
    var used: [16]bool = @splat(false);
    var out: std.ArrayList(u8) = .empty;
    var rest = body;
    while (std.mem.find(u8, rest, "{{")) |start| {
        try out.appendSlice(a, rest[0..start]);
        rest = rest[start + 2 ..];
        const end = std.mem.find(u8, rest, "}}") orelse return error.InvalidTemplate;
        const key = std.mem.trim(u8, rest[0..end], " \t");
        if (!validName(key)) return error.InvalidTemplate;
        for (vars.entries[0..vars.count], 0..) |e, i| {
            if (!std.mem.eql(u8, e.key, key)) continue;
            if (e.value.len > limit -| out.items.len) return error.FileTooBig;
            try out.appendSlice(a, e.value);
            used[i] = true;
            break;
        } else return error.MissingVariable;
        rest = rest[end + 2 ..];
    }
    if (std.mem.findScalar(bool, used[0..vars.count], false) != null) return error.UnusedVariable;
    if (out.items.len + rest.len > limit) return error.FileTooBig;
    try out.appendSlice(a, rest);
    return a.print("【用户模板：{s}】\n{s}\n【结束】\n", .{ name, out.items });
}
