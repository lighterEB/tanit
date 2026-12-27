const std = @import("std");

pub const View = enum { status, unstaged, staged };

pub fn review(io: std.Io, arena: std.mem.Allocator, root: []const u8, mode: View, system_root: ?[]const u8) ![]const u8 {
    if (!std.fs.path.isAbsolute(root)) return error.InvalidProject;
    var env = std.process.Environ.Map.init(arena);
    defer env.deinit();
    if (system_root) |value| try env.put("SystemRoot", value);
    try env.put("GIT_TERMINAL_PROMPT", "0");
    try env.put("GIT_CONFIG_NOSYSTEM", "1");
    try env.put("GIT_CONFIG_GLOBAL", if (@import("builtin").os.tag == .windows) "NUL" else "/dev/null");
    try env.put("LC_ALL", "C");
    const common = [_][]const u8{ "git", "--no-pager", "--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "core.quotePath=false", "-C", root };
    const diff = [_][]const u8{ "diff", "--no-ext-diff", "--no-textconv", "--no-color", "--relative", "--ignore-submodules=all" };
    const result = try std.process.run(arena, io, .{
        .argv = switch (mode) {
            .status => &(common ++ .{ "status", "--short", "--branch", "--ignore-submodules=all", "--", "." }),
            .unstaged => &(common ++ diff ++ .{ "--", "." }),
            .staged => &(common ++ diff ++ .{ "--cached", "--", "." }),
        },
        .environ_map = &env,
        .stdout_limit = .limited(512 * 1024),
        .stderr_limit = .limited(8192),
        .timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(10) } },
    });
    if (!result.term.success()) {
        if (std.mem.find(u8, result.stderr, "not a git repository") != null) return error.NotRepository;
        return error.GitFailed;
    }
    if (!std.unicode.utf8ValidateSlice(result.stdout)) return error.NonUtf8Diff;
    return result.stdout;
}
