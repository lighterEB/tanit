//! Project labels group roots for navigation only. Each chat still owns one root.
const std = @import("std");
const Projects = @This();
const Allocator = std.mem.Allocator;

pub const Source = enum { local, git, remote };

pub const Entry = struct {
    name: []const u8,
    roots: []const []const u8,
    source: Source = .local,
    remote_host: []const u8 = "",

    pub fn clone(self: Entry, arena: Allocator) !Entry {
        const roots = try arena.alloc([]const u8, self.roots.len);
        for (roots, self.roots) |*dest, root| dest.* = try arena.dupe(u8, root);
        return .{
            .name = try arena.dupe(u8, self.name),
            .roots = roots,
            .source = self.source,
            .remote_host = try arena.dupe(u8, self.remote_host),
        };
    }
};

arena: std.heap.ArenaAllocator.State = .init,
items: std.ArrayList(Entry) = .empty,

pub fn deinit(self: *Projects, a: Allocator) void {
    var arena = self.arena.promote(a);
    arena.deinit();
}

pub fn find(self: *const Projects, path: []const u8) ?Entry {
    for (self.items.items) |entry| for (entry.roots) |root| {
        if (std.mem.eql(u8, root, path)) return entry;
    };
    return null;
}

pub fn findLocal(self: *const Projects, path: []const u8) ?Entry {
    for (self.items.items) |entry| {
        if (entry.source == .remote) continue;
        for (entry.roots) |root| if (std.mem.eql(u8, root, path)) return entry;
    }
    return null;
}

pub fn add(self: *Projects, a: Allocator, entry: Entry) !void {
    const name = std.mem.trim(u8, entry.name, " \t");
    if (name.len == 0 or name.len > 128 or std.mem.findAny(u8, name, "\r\n\x00") != null or !std.unicode.utf8ValidateSlice(name)) return error.InvalidProject;
    if (entry.roots.len == 0 or entry.roots.len > 16 or self.items.items.len >= 256) return error.InvalidProject;
    const host = std.mem.trim(u8, entry.remote_host, " \t");
    if (entry.source == .remote) {
        if (host.len == 0 or host.len > 255 or std.mem.findAny(u8, host, " \t\r\n\x00") != null or !std.unicode.utf8ValidateSlice(host)) return error.InvalidRemote;
    } else if (host.len != 0) {
        if (host.len > 255 or std.mem.findAny(u8, host, "\r\n\x00") != null or !std.unicode.utf8ValidateSlice(host)) return error.InvalidProject;
    }
    for (self.items.items) |existing| if (std.ascii.eqlIgnoreCase(existing.name, name)) return error.DuplicateProject;
    for (entry.roots, 0..) |root, i| {
        if (entry.source == .remote) {
            if (std.mem.trim(u8, root, " \t").len == 0 or std.mem.findAny(u8, root, "\x00\r\n") != null or !std.unicode.utf8ValidateSlice(root)) return error.InvalidRemote;
        } else {
            if (!std.fs.path.isAbsolute(root) or std.mem.findAny(u8, root, "\x00\r\n") != null or !std.unicode.utf8ValidateSlice(root)) return error.InvalidProject;
        }
        for (self.items.items) |existing| {
            if ((existing.source == .remote) != (entry.source == .remote)) continue;
            if (entry.source == .remote and !std.mem.eql(u8, existing.remote_host, host)) continue;
            for (existing.roots) |other| if (std.mem.eql(u8, other, root)) return error.DuplicateProject;
        }
        for (entry.roots[0..i]) |other| if (std.mem.eql(u8, root, other)) return error.DuplicateProject;
    }
    var arena = self.arena.promote(a);
    defer self.arena = arena.state;
    const alloc = arena.allocator();
    try self.items.append(alloc, try (Entry{
        .name = name,
        .roots = entry.roots,
        .source = entry.source,
        .remote_host = host,
    }).clone(alloc));
}

test "projects accept local, git and remote entries with validation" {
    const a = std.testing.allocator;
    var projects: Projects = .{};
    defer projects.deinit(a);
    const local_root = if (@import("builtin").os.tag == .windows) "C:\\Projects\\web" else "/tmp/tanit-web";
    const git_root = if (@import("builtin").os.tag == .windows) "C:\\Projects\\api" else "/tmp/tanit-api";
    try projects.add(a, .{ .name = "Local", .roots = &.{local_root}, .source = .local });
    try projects.add(a, .{ .name = "GitApp", .roots = &.{git_root}, .source = .git });
    try projects.add(a, .{ .name = "RemoteApp", .roots = &.{"/srv/app/web"}, .source = .remote, .remote_host = "dev@10.0.0.12" });
    try std.testing.expectEqual(@as(usize, 3), projects.items.items.len);
    try std.testing.expectEqual(Source.remote, projects.find("/srv/app/web").?.source);
    try std.testing.expectEqualStrings("dev@10.0.0.12", projects.find("/srv/app/web").?.remote_host);
    try std.testing.expectError(error.InvalidRemote, projects.add(a, .{ .name = "BadRemote", .roots = &.{"/srv/x"}, .source = .remote, .remote_host = "" }));
    try std.testing.expectError(error.InvalidProject, projects.add(a, .{ .name = "BadLocal", .roots = &.{"relative/path"}, .source = .local }));
    try std.testing.expectError(error.DuplicateProject, projects.add(a, .{ .name = "remoteapp", .roots = &.{"/srv/y"}, .source = .remote, .remote_host = "h" }));
}
