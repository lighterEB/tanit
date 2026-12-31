//! Skill names come from directory entries, never from executable or document content.
const std = @import("std");
const instructions = @import("instructions.zig");
const workspace = @import("workspace.zig");
const Allocator = std.mem.Allocator;
const eq = std.mem.eql;

pub const Scope = enum { project, user };
pub const Source = struct {
    name: []const u8,
    path: []const u8,
    scope: Scope,
    skill: bool,
    conflict: bool = false,
    requires_scope: bool = false,
    enabled: bool = true,
};

pub const Catalog = struct {
    sources: []Source,
    partial: bool,
    project_partial: bool,
    user_partial: bool,

    pub fn resolve(self: Catalog, selector: []const u8) !Source {
        const colon = std.mem.findScalar(u8, selector, ':');
        const name = if (colon) |i| selector[i + 1 ..] else selector;
        for (self.sources) |source| {
            if (!source.skill or !eq(u8, source.name, name)) continue;
            if (colon) |i| {
                if (!eq(u8, @tagName(source.scope), selector[0..i])) continue;
            } else if (source.requires_scope) return error.AmbiguousSkill;
            return source;
        }
        return error.UnknownSkill;
    }
};

pub fn userPath(a: Allocator, name: []const u8) ![]const u8 {
    try workspace.validate(name);
    if (name[0] == '.' or std.mem.findScalar(u8, name, '/') != null) return error.InvalidPath;
    return a.print(@import("paths.zig").skills_dir ++ "/{s}/SKILL.md", .{name});
}

// Import one document only. Resources and scripts are never copied or executed.
pub fn saveUser(io: std.Io, a: Allocator, home: []const u8, name: []const u8, previous: ?[]const u8, body: []const u8) !void {
    const path = try userPath(a, name);
    if (body.len > 65536 or std.mem.trim(u8, body, " \r\n\t").len == 0 or !std.unicode.utf8ValidateSlice(body) or std.mem.findScalar(u8, body, 0) != null) return error.InvalidSkill;
    if (previous == null) try workspace.ensureDirectory(io, home, workspace.parent(path));
    try workspace.save(io, a, home, path, previous, body);
}

pub const Roots = struct {
    project: []const u8,
    home: ?[]const u8,

    // Keep the full relative prefix under HOME so workspace checks every component.
    pub fn discover(self: Roots, io: std.Io, arena: Allocator) !Catalog {
        const stop: std.Io.Event = .unset;
        const empty: instructions.Catalog = .{ .sources = &.{} };
        const project = if (self.project.len == 0) empty else try instructions.discover(io, arena, self.project, &stop);
        const home = self.home orelse "";
        const user = if (home.len == 0) empty else try instructions.discoverAt(io, arena, home, &stop, @import("paths.zig").skills_dir, false);
        const sources = try arena.alloc(Source, project.sources.len + user.sources.len);
        var names: std.StringHashMapUnmanaged(usize) = .empty;
        for (project.sources, 0..) |s, i| {
            const skill = std.mem.startsWith(u8, s.path, instructions.skills_dir ++ "/");
            sources[i] = .{ .name = s.name, .path = s.path, .scope = .project, .skill = skill };
            sources[i].requires_scope = skill and user.limited;
            if (skill) try names.put(arena, s.name, i);
        }
        for (user.sources, sources[project.sources.len..]) |s, *item| {
            item.* = .{ .name = s.name, .path = s.path, .scope = .user, .skill = true };
            item.requires_scope = project.limited;
            if (names.get(s.name)) |i| {
                item.conflict = true;
                sources[i].conflict = true;
                item.requires_scope = true;
                sources[i].requires_scope = true;
            }
        }
        return .{ .sources = sources, .partial = project.partial or user.partial, .project_partial = project.partial, .user_partial = user.partial };
    }

    pub fn load(self: Roots, io: std.Io, a: Allocator, source: Source, resource: ?[]const u8) ![]const u8 {
        if (!source.skill) return error.UnknownSkill;
        const root = switch (source.scope) {
            .project => self.project,
            .user => self.home orelse return error.UnknownSkill,
        };
        const body = try workspace.read(io, a, root, source.path);
        defer a.free(body);
        const label = if (source.scope == .project) "项目技能" else "用户技能";
        const block = "【{s}：{s}】\n{s}\n【结束】\n";
        const args = .{ label, source.path, body };
        const relative = resource orelse return a.print(block, args);
        try workspace.validate(relative);
        const path = try a.print("{s}/{s}", .{ workspace.parent(source.path), relative });
        defer a.free(path);
        const extra = try workspace.read(io, a, root, path);
        defer a.free(extra);
        return a.print(block ++ "【技能资源：{s}】\n{s}\n【结束】\n", args ++ .{ path, extra });
    }
};

test "user skill discovery and resources reject intermediate and leaf symlinks" {
    if (@import("builtin").target.os.tag == .windows) return error.SkipZigTest;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const roots: Roots = .{ .project = "", .home = buf[0..try tmp.dir.realPath(io, &buf)] };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = ".config/tanit/skills/demo/";
    try tmp.dir.createDirPath(io, dir);
    try tmp.dir.writeFile(io, .{ .sub_path = dir ++ "SKILL.md", .data = "规则" });
    try tmp.dir.writeFile(io, .{ .sub_path = "private", .data = "禁止读取" });
    try tmp.dir.symLink(io, "../../../..", dir ++ "ref", .{ .is_directory = true });
    try tmp.dir.symLink(io, "../../../../private", dir ++ "file", .{});
    const source = try (try roots.discover(io, a)).resolve("demo");
    for ([_][]const u8{ "../../../../private", "ref/private", "file", "/private", "..\\private" }) |path| {
        try std.testing.expectError(error.InvalidPath, roots.load(io, a, source, path));
    }
    try tmp.dir.rename(".config/tanit", tmp.dir, "outside", io);
    try tmp.dir.symLink(io, "../outside", ".config/tanit", .{ .is_directory = true });
    try std.testing.expectError(error.InvalidPath, saveUser(io, a, roots.home.?, "new", null, "rules"));
    const catalog = try roots.discover(io, a);
    try std.testing.expect(catalog.user_partial and catalog.sources.len == 0);
    try std.testing.expectError(error.InvalidPath, roots.load(io, a, source, null));
}
