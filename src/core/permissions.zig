//! In-memory grants only. The caller must first validate the enabled tool and its arguments.
const std = @import("std");
const workspace = @import("workspace.zig");
const Permissions = @This();
const Allocator = std.mem.Allocator;

pub const Scope = enum { task, session };
pub const Target = enum { file, directory, check };
pub const Mode = enum { ask, automatic, full };
pub const Source = enum { manual, once, task, session, automatic, full };
pub const Grant = struct {
    id: usize,
    scope: Scope,
    task: usize,
    target: Target,
    value: []const u8,
};

allocator: Allocator,
root: []const u8,
mode: Mode = .ask,
entries: std.ArrayList(Grant) = .empty,
next: usize = 1,

pub fn deinit(self: *Permissions) void {
    self.clear();
    self.entries.deinit(self.allocator);
}

pub fn setMode(self: *Permissions, mode: Mode) void {
    self.clear();
    self.mode = mode;
}

pub fn clear(self: *Permissions) void {
    for (self.entries.items) |g| self.allocator.free(g.value);
    self.entries.clearRetainingCapacity();
}

pub fn revoke(self: *Permissions, id: usize) !void {
    for (self.entries.items, 0..) |entry, i| {
        if (entry.id != id) continue;
        self.allocator.free(self.entries.orderedRemove(i).value);
        return;
    }
    return error.UnknownGrant;
}

pub fn expire(self: *Permissions, keep: ?usize) void {
    var i = self.entries.items.len;
    while (i > 0) {
        i -= 1;
        const g = self.entries.items[i];
        if (g.scope == .task and g.task != keep) self.allocator.free(self.entries.orderedRemove(i).value);
    }
}

pub fn add(self: *Permissions, scope: Scope, task: usize, target: Target, value: []const u8) !Grant {
    if (self.entries.items.len >= 64) return error.TooManyGrants;
    if (!std.fs.path.isAbsolute(self.root) or value.len == 0) return error.InvalidGrant;
    switch (target) {
        .file => try workspace.validate(value),
        .directory => {
            if (value[value.len - 1] != '/') return error.InvalidGrant;
            try workspace.validate(value[0 .. value.len - 1]);
        },
        .check => if (value.len > 4096 or !std.unicode.utf8ValidateSlice(value)) return error.InvalidGrant,
    }
    const copy = try self.allocator.dupe(u8, value);
    errdefer self.allocator.free(copy);
    const grant: Grant = .{ .id = self.next, .scope = scope, .task = task, .target = target, .value = copy };
    try self.entries.append(self.allocator, grant);
    self.next += 1;
    return grant;
}

pub fn match(self: *const Permissions, root: []const u8, task: usize, req: @import("tools.zig").Request, check: ?[]const u8) ?Source {
    if (!std.mem.eql(u8, self.root, root)) return null;
    if (req.web) |action| return switch (self.mode) {
        .ask => null,
        .automatic => if (action.public_lookup) .automatic else null,
        .full => .full,
    };
    if (req.js) |script| if (script.read_files.len != 0 and root.len == 0) return null;
    if (req.kind == .clock or req.kind == .js) return switch (self.mode) {
        .ask => null,
        .automatic => .automatic,
        .full => .full,
    };
    if (root.len == 0) return null;
    if (self.mode == .full) return .full;
    if (req.batch != null or req.process != null or req.external != null or req.program != null) return null;
    if (req.kind == .read and !req.directory) workspace.validate(req.path) catch return null;
    if (self.mode == .automatic and (req.kind == .read or req.kind == .search)) return .automatic;
    for (self.entries.items) |g| {
        if (g.scope == .task and g.task != task) continue;
        const allowed = switch (g.target) {
            .file => req.kind == .read and !req.directory and std.mem.eql(u8, req.path, g.value),
            .directory => req.kind == .read and std.mem.startsWith(u8, req.path, g.value),
            .check => req.kind == .command and check != null and std.mem.eql(u8, check.?, g.value) and
                std.mem.eql(u8, req.script, g.value),
        };
        if (allowed) return if (g.scope == .task) .task else .session;
    }
    return null;
}
