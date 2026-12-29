const std = @import("std");
const workspace = @import("workspace.zig");
const max_bytes = 128 * 1024;

/// An empty directory or "." selects only the project root.
pub fn render(io: std.Io, a: std.mem.Allocator, root: []const u8, dir: []const u8) ![]const u8 {
    const relative = if (std.mem.eql(u8, dir, ".")) "" else dir;
    if (relative.len != 0) try workspace.validate(relative);
    var output: std.ArrayList(u8) = .empty;
    var end: usize = 0;
    while (true) {
        const path = if (end == 0) "AGENTS.md" else try a.print("{s}/AGENTS.md", .{relative[0..end]});
        const text = workspace.read(io, a, root, path) catch |err| switch (err) {
            error.FileNotFound => blk: {
                // Only a missing leaf is optional. This probe propagates absent parents.
                if (try workspace.isRegularFile(io, root, path)) return err;
                break :blk null;
            },
            else => return err,
        };
        if (text) |body| {
            try output.print(a, "【项目指令：{s}】\n{s}\n【结束】\n", .{ path, body });
            if (output.items.len > max_bytes) return error.FileTooBig;
        }
        if (end == relative.len) break;
        end = std.mem.findScalarPos(u8, relative, end + 1, '/') orelse relative.len;
    }
    if (output.items.len == 0) return error.NoGuidance;
    return output.items;
}

test "guidance skips missing documents but requires the target directory and bounds the combined blocks" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try tmp.dir.createDirPath(io, "src/core");
    try std.testing.expectError(error.NoGuidance, render(io, a, root, "src/core"));
    try tmp.dir.writeFile(io, .{ .sub_path = "AGENTS.md", .data = "全局" });
    try tmp.dir.writeFile(io, .{ .sub_path = "src/core/AGENTS.md", .data = "核心" });
    const first = "【项目指令：AGENTS.md】\n全局\n【结束】\n";
    try std.testing.expectEqualStrings(first, try render(io, a, root, "."));
    try std.testing.expectEqualStrings(first ++ "【项目指令：src/core/AGENTS.md】\n核心\n【结束】\n", try render(io, a, root, "src/core"));
    try std.testing.expectError(error.InvalidPath, render(io, a, root, "src/.."));
    try std.testing.expectError(error.FileNotFound, render(io, a, root, "src/missing"));
    const large: [65536]u8 = @splat('a');
    try tmp.dir.writeFile(io, .{ .sub_path = "AGENTS.md", .data = &large });
    try tmp.dir.writeFile(io, .{ .sub_path = "src/AGENTS.md", .data = &large });
    try std.testing.expectError(error.FileTooBig, render(io, a, root, "src"));
}

test "guidance rejects symlinked directories and documents" {
    if (@import("builtin").target.os.tag == .windows) return error.SkipZigTest;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try tmp.dir.createDirPath(io, "src");
    try tmp.dir.symLink(io, "src", "alias", .{ .is_directory = true });
    try std.testing.expectError(error.InvalidPath, render(io, a, root, "alias"));
    try tmp.dir.symLink(io, "absent", "src/AGENTS.md", .{});
    try std.testing.expectError(error.InvalidPath, render(io, a, root, "src"));
}
