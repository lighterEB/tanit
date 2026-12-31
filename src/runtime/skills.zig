//! Session-only skill switches and one-turn snapshots. Roots are borrowed.
const std = @import("std");
const skills = @import("../core/skills.zig");
const Allocator = std.mem.Allocator;
pub const Runtime = @This();
const eq = std.mem.eql;
const Selection = struct { scope: skills.Scope, path: []const u8, text: []const u8 };

a: Allocator,
io: std.Io,
roots: skills.Roots,
disabled: std.StringHashMapUnmanaged(void) = .empty,
queue: std.ArrayList(Selection) = .empty,
allowed: ?[]const []const u8 = null,

pub fn init(a: Allocator, io: std.Io, root: []const u8, home: ?[]const u8) Runtime {
    return .{ .a = a, .io = io, .roots = .{ .project = root, .home = home } };
}

pub fn deinit(self: *Runtime) void {
    self.clear();
    self.queue.deinit(self.a);
    var keys = self.disabled.keyIterator();
    while (keys.next()) |key| self.a.free(key.*);
    self.disabled.deinit(self.a);
}

fn remove(self: *Runtime, i: usize) void {
    const item = self.queue.orderedRemove(i);
    self.a.free(item.path);
    self.a.free(item.text);
}

pub fn clear(self: *Runtime) void {
    while (self.queue.items.len != 0) self.remove(self.queue.items.len - 1);
}

pub fn render(self: *Runtime, a: Allocator) ![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    errdefer text.deinit(a);
    for (self.queue.items) |item| {
        const name = std.fs.path.basename(@import("../core/workspace.zig").parent(item.path));
        if (!self.permitted(item.scope, name)) return error.SkillNotAllowed;
        try text.appendSlice(a, item.text);
    }
    return text.toOwnedSlice(a);
}

pub fn discover(self: *const Runtime, arena: Allocator) !skills.Catalog {
    const catalog = try self.roots.discover(self.io, arena);
    for (catalog.sources) |*s| s.enabled = !self.disabled.contains(s.path);
    return catalog;
}

pub fn preview(self: *const Runtime, arena: Allocator, name: []const u8) ![]const u8 {
    const source = try (try self.roots.discover(self.io, arena)).resolve(name);
    return self.roots.load(self.io, arena, source, null);
}

pub fn toggle(self: *Runtime, arena: Allocator, name: []const u8, enabled: bool) !skills.Source {
    const source = try (try self.roots.discover(self.io, arena)).resolve(name);
    try self.setEnabled(source.path, enabled);
    return source;
}

pub fn selectResolved(self: *Runtime, arena: Allocator, name: []const u8, resource: ?[]const u8) !skills.Source {
    const source = try (try self.roots.discover(self.io, arena)).resolve(name);
    try self.enqueue(source, resource);
    return source;
}

fn permitted(self: *const Runtime, scope: skills.Scope, skill_name: []const u8) bool {
    const names = self.allowed orelse return true;
    for (names) |name| {
        const colon = std.mem.findScalar(u8, name, ':') orelse continue;
        if (eq(u8, name[0..colon], @tagName(scope)) and eq(u8, name[colon + 1 ..], skill_name)) return true;
    }
    return false;
}

fn enqueue(self: *Runtime, source: skills.Source, resource: ?[]const u8) !void {
    if (!self.permitted(source.scope, source.name)) return error.SkillNotAllowed;
    if (self.disabled.contains(source.path)) return error.SkillDisabled;
    if (self.queue.items.len == 4) return error.SkillLimit;
    const text = try self.roots.load(self.io, self.a, source, resource);
    errdefer self.a.free(text);
    const path = try self.a.dupe(u8, source.path);
    errdefer self.a.free(path);
    try self.queue.append(self.a, .{ .scope = source.scope, .path = path, .text = text });
}

pub fn select(self: *Runtime, name: []const u8, resource: ?[]const u8) !void {
    var arena = std.heap.ArenaAllocator.init(self.a);
    defer arena.deinit();
    _ = try self.selectResolved(arena.allocator(), name, resource);
}

pub fn setEnabled(self: *Runtime, path: []const u8, enabled: bool) !void {
    if (enabled) {
        if (self.disabled.fetchRemove(path)) |old| self.a.free(old.key);
    } else if (!self.disabled.contains(path)) {
        // A session can outlive many changes to the two bounded directories.
        if (self.disabled.count() >= 4096) return error.SkillLimit;
        const key = try self.a.dupe(u8, path);
        errdefer self.a.free(key);
        try self.disabled.put(self.a, key, {});
        var i = self.queue.items.len;
        while (i != 0) {
            i -= 1;
            if (eq(u8, self.queue.items[i].path, path)) self.remove(i);
        }
    }
}

test "conflicts require explicit scope and disabling removes only that queued snapshot" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];
    const project = ".agents/skills/demo";
    const user = @import("../core/paths.zig").skills_dir ++ "/demo";
    try tmp.dir.createDirPath(io, project);
    try tmp.dir.createDirPath(io, user ++ "/ref");
    try tmp.dir.writeFile(io, .{ .sub_path = project ++ "/SKILL.md", .data = "项目规则" });
    try tmp.dir.writeFile(io, .{ .sub_path = user ++ "/SKILL.md", .data = "用户规则" });
    try tmp.dir.writeFile(io, .{ .sub_path = user ++ "/ref/a", .data = "附加内容" });
    const a = std.testing.allocator;
    var runtime = init(a, io, root, root);
    defer runtime.deinit();
    try std.testing.expectError(error.AmbiguousSkill, runtime.select("demo", null));
    try std.testing.expectError(error.UnknownSkill, runtime.select("../escape", null));
    try runtime.select("project:demo", null);
    try runtime.select("user:demo", "ref/a");
    try runtime.setEnabled(project ++ "/SKILL.md", false);
    try std.testing.expectError(error.SkillDisabled, runtime.select("project:demo", null));
    runtime.allowed = &.{"project:demo"};
    try std.testing.expectError(error.SkillNotAllowed, runtime.render(a));
    runtime.allowed = &.{"user:demo"};
    const text = try runtime.render(a);
    defer a.free(text);
    try std.testing.expect(std.mem.find(u8, text, "项目规则") == null);
    try std.testing.expect(std.mem.find(u8, text, "用户规则") != null);
    try std.testing.expect(std.mem.find(u8, text, "附加内容") != null);
    runtime.clear();
    try std.testing.expectEqualStrings("", try runtime.render(a));
}
