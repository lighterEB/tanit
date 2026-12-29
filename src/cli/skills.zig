//! Session-only skill switches and one-turn snapshots. Roots are borrowed.
const std = @import("std");
const skills = @import("../core/skills.zig");
const Allocator = std.mem.Allocator;
pub const Runtime = @This();
const eq = std.mem.eql;
const Selection = struct { path: []const u8, text: []const u8 };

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
    for (self.queue.items) |item| try text.appendSlice(a, item.text);
    return text.toOwnedSlice(a);
}

fn permitted(self: *const Runtime, source: skills.Source) bool {
    const names = self.allowed orelse return true;
    for (names) |name| {
        const colon = std.mem.findScalar(u8, name, ':') orelse continue;
        if (eq(u8, name[0..colon], @tagName(source.scope)) and eq(u8, name[colon + 1 ..], source.name)) return true;
    }
    return false;
}

fn enqueue(self: *Runtime, source: skills.Source, resource: ?[]const u8) !void {
    if (!self.permitted(source)) return error.SkillNotAllowed;
    if (self.disabled.contains(source.path)) return error.SkillDisabled;
    if (self.queue.items.len == 4) return error.SkillLimit;
    const text = try self.roots.load(self.io, self.a, source, resource);
    errdefer self.a.free(text);
    const path = try self.a.dupe(u8, source.path);
    errdefer self.a.free(path);
    try self.queue.append(self.a, .{ .path = path, .text = text });
}

pub fn select(self: *Runtime, name: []const u8, resource: ?[]const u8) !void {
    var arena = std.heap.ArenaAllocator.init(self.a);
    defer arena.deinit();
    const catalog = try self.roots.discover(self.io, arena.allocator());
    try self.enqueue(try catalog.resolve(name), resource);
}

fn setEnabled(self: *Runtime, path: []const u8, enabled: bool) !void {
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

pub fn safeWrite(io: std.Io, file: std.Io.File, a: Allocator, text: []const u8) !void {
    var safe: std.ArrayList(u8) = .empty;
    defer safe.deinit(a);
    var iter = (try std.unicode.Utf8View.init(text)).iterator();
    while (iter.nextCodepointSlice()) |bytes| {
        const cp = try std.unicode.utf8Decode(bytes);
        switch (cp) {
            0...8, 11...31, 127...159, 0x061c, 0x200b...0x200f, 0x2028...0x202e, 0x2066...0x2069, 0xfeff => try safe.print(a, "\\u{{{x}}}", .{cp}),
            else => try safe.appendSlice(a, bytes),
        }
    }
    try file.writeStreamingAll(io, safe.items);
}

pub fn list(self: *Runtime, json: bool) !void {
    try self.show(.stdout(), json);
}

fn show(self: *Runtime, file: std.Io.File, json: bool) !void {
    var arena = std.heap.ArenaAllocator.init(self.a);
    defer arena.deinit();
    const a = arena.allocator();
    const catalog = try self.roots.discover(self.io, a);
    for (catalog.sources) |*s| s.enabled = !self.disabled.contains(s.path);
    if (json) {
        const bytes = try std.json.Stringify.valueAlloc(a, catalog, .{ .escape_unicode = true });
        try file.writeStreamingAll(self.io, bytes);
        return file.writeStreamingAll(self.io, "\n");
    }
    if (catalog.sources.len == 0) try file.writeStreamingAll(self.io, "未发现项目文档或技能。\n");
    for (catalog.sources) |s| {
        const line = try self.a.print("{s}{s}\t{s}{s}{s}\n", .{
            if (!s.skill) "" else if (s.scope == .project) "project:" else "user:", s.name, s.path,
            if (s.conflict) "（同名，请指定来源）" else "",
            if (s.enabled) "" else "（已禁用）",
        });
        defer self.a.free(line);
        try safeWrite(self.io, file, self.a, line);
    }
    if (catalog.project_partial) try std.Io.File.stderr().writeStreamingAll(self.io, "部分项目技能缺失、未能读取或超出列表上限。\n");
    if (catalog.user_partial) try std.Io.File.stderr().writeStreamingAll(self.io, "部分用户技能缺失、未能读取或超出列表上限。\n");
}

pub fn command(self: *Runtime, line: []const u8) !bool {
    var words = std.mem.tokenizeAny(u8, line, " \t");
    const first = words.next() orelse return false;
    if (eq(u8, first, "/skills")) {
        if (words.next() != null) return error.InvalidArguments;
        try self.show(.stderr(), false);
        return true;
    }
    if (!eq(u8, first, "/skill")) return false;
    if (eq(u8, line, "/skill clear")) {
        self.clear();
        try std.Io.File.stderr().writeStreamingAll(self.io, "已清空待发送的技能。\n");
        return true;
    }
    const Action = enum { preview, enable, disable, use };
    const action = std.meta.stringToEnum(Action, words.next() orelse return error.InvalidArguments) orelse return error.InvalidArguments;
    const name = words.next() orelse return error.InvalidArguments;
    const resource = if (action == .use) words.next() else null;
    if (words.next() != null) return error.InvalidArguments;
    var arena = std.heap.ArenaAllocator.init(self.a);
    defer arena.deinit();
    const a = arena.allocator();
    const source = try (try self.roots.discover(self.io, a)).resolve(name);
    const message = switch (action) {
        .preview => try self.roots.load(self.io, a, source, null),
        .enable, .disable => blk: {
            try self.setEnabled(source.path, action == .enable);
            break :blk try a.print("{s}：{s}\n", .{ if (action == .enable) "已启用" else "已禁用", source.path });
        },
        .use => blk: {
            try self.enqueue(source, resource);
            break :blk try a.print("下一轮将发送：{s}{s}{s}\n", .{ source.path, if (resource != null) " 资源：" else "", resource orelse "" });
        },
    };
    try safeWrite(self.io, .stderr(), self.a, message);
    return true;
}

test "conflicts require explicit scope and disabling removes only that queued snapshot" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];
    const project = ".agents/skills/demo";
    const user = ".config/tanit/skills/demo";
    try tmp.dir.createDirPath(io, project);
    try tmp.dir.createDirPath(io, user ++ "/ref");
    try tmp.dir.writeFile(io, .{ .sub_path = project ++ "/SKILL.md", .data = "项目规则" });
    try tmp.dir.writeFile(io, .{ .sub_path = user ++ "/SKILL.md", .data = "用户规则" });
    try tmp.dir.writeFile(io, .{ .sub_path = user ++ "/ref/a", .data = "附加内容" });
    const a = std.testing.allocator;
    var runtime = init(a, io, root, root);
    defer runtime.deinit();
    try std.testing.expect(!try runtime.command("/status"));
    try std.testing.expectError(error.AmbiguousSkill, runtime.select("demo", null));
    try std.testing.expectError(error.UnknownSkill, runtime.select("../escape", null));
    try runtime.select("project:demo", null);
    try runtime.select("user:demo", "ref/a");
    try runtime.setEnabled(project ++ "/SKILL.md", false);
    try std.testing.expectError(error.SkillDisabled, runtime.select("project:demo", null));
    const text = try runtime.render(a);
    defer a.free(text);
    try std.testing.expect(std.mem.find(u8, text, "项目规则") == null);
    try std.testing.expect(std.mem.find(u8, text, "用户规则") != null);
    try std.testing.expect(std.mem.find(u8, text, "附加内容") != null);
    runtime.clear();
    try std.testing.expectEqualStrings("", try runtime.render(a));
}
