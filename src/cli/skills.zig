//! CLI rendering and slash-command adapter for runtime skill management.
const std = @import("std");
pub const Runtime = @import("../runtime/skills.zig");
const Allocator = std.mem.Allocator;
const eq = std.mem.eql;

pub fn manage(io: std.Io, a: Allocator, home: ?[]const u8, args: []const [:0]const u8) !void {
    const core = @import("../core/skills.zig");
    const workspace = @import("../core/workspace.zig");
    const root = home orelse return error.UnknownSkill;
    if (args.len < 2) return error.InvalidArguments;
    const name = args[1];
    const path = try core.userPath(a, name);
    if (eq(u8, args[0], "remove")) {
        if (args.len != 3 or !eq(u8, args[2], "--confirm")) return error.InvalidArguments;
        return workspace.removeFile(io, root, path);
    }
    if (args.len != 2) return error.InvalidArguments;
    const before = if (eq(u8, args[0], "update")) try workspace.read(io, a, root, path) else null;
    var buf: [4096]u8 = undefined;
    var reader = std.Io.File.stdin().readerStreaming(io, &buf);
    const bytes = reader.interface.allocRemaining(a, .limited(65536)) catch |err| switch (err) {
        error.StreamTooLong => return error.InvalidSkill,
        else => return err,
    };
    try core.saveUser(io, a, root, name, before, bytes);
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

pub fn list(self: *const Runtime, json: bool) !void {
    try show(self, .stdout(), json);
}

fn show(self: *const Runtime, file: std.Io.File, json: bool) !void {
    var arena = std.heap.ArenaAllocator.init(self.a);
    defer arena.deinit();
    const a = arena.allocator();
    const catalog = try self.discover(a);
    if (json) {
        const bytes = try std.json.Stringify.valueAlloc(a, catalog, .{ .escape_unicode = true });
        try file.writeStreamingAll(self.io, bytes);
        return file.writeStreamingAll(self.io, "\n");
    }
    if (catalog.sources.len == 0) try file.writeStreamingAll(self.io, "未发现项目文档或技能。\n");
    for (catalog.sources) |s| {
        const line = try self.a.print("{s}{s}\t{s}{s}{s}\n", .{
            if (!s.skill) "" else if (s.scope == .project) "project:" else "user:",
            s.name,
            s.path,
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
        try show(self, .stderr(), false);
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
    const message = switch (action) {
        .preview => try self.preview(a, name),
        .enable, .disable => blk: {
            const source = try self.toggle(a, name, action == .enable);
            break :blk try a.print("{s}：{s}\n", .{ if (action == .enable) "已启用" else "已禁用", source.path });
        },
        .use => blk: {
            const source = try self.selectResolved(a, name, resource);
            break :blk try a.print("下一轮将发送：{s}{s}{s}\n", .{ source.path, if (resource != null) " 资源：" else "", resource orelse "" });
        },
    };
    try safeWrite(self.io, .stderr(), self.a, message);
    return true;
}

test "skill command ignores unrelated slash commands" {
    var runtime = Runtime.init(std.testing.allocator, std.testing.io, "", null);
    defer runtime.deinit();
    try std.testing.expect(!try command(&runtime, "/status"));
}
