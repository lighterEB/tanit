const std = @import("std");

pub const View = enum { status, unstaged, staged };

pub fn review(io: std.Io, arena: std.mem.Allocator, root: []const u8, mode: View, system_root: ?[]const u8) ![]const u8 {
    return reviewPath(io, arena, root, mode, system_root, "");
}

pub fn reviewPath(io: std.Io, arena: std.mem.Allocator, root: []const u8, mode: View, system_root: ?[]const u8, path: []const u8) ![]const u8 {
    if (path.len != 0) try @import("workspace.zig").validate(path);
    const text = try run(io, arena, root, switch (mode) {
        inline else => |view| @field(Mode, @tagName(view)),
    }, system_root, path);
    if (!std.unicode.utf8ValidateSlice(text)) return error.NonUtf8Diff;
    return text;
}

/// Unlike an explicit diff, tracking can run on task start. Refuse repositories
/// with configured filter drivers: even read-only status can run clean filters.
pub fn porcelain(io: std.Io, arena: std.mem.Allocator, root: []const u8, system_root: ?[]const u8) ![]const u8 {
    const names = try run(io, arena, root, .config, system_root, "");
    var keys = std.mem.tokenizeScalar(u8, names, 0);
    while (keys.next()) |key| {
        if (std.ascii.startsWithIgnoreCase(key, "filter.") or std.ascii.startsWithIgnoreCase(key, "include.") or
            std.ascii.startsWithIgnoreCase(key, "includeif.") or std.ascii.eqlIgnoreCase(key, "core.worktree")) return error.UnsafeRepository;
    }
    return run(io, arena, root, .porcelain, system_root, "");
}

pub fn stagedPreview(io: std.Io, a: std.mem.Allocator, root: []const u8, system_root: ?[]const u8) ![]const u8 {
    const patch = try run(io, a, root, .commit_preview, system_root, "");
    if (!std.unicode.utf8ValidateSlice(patch)) return error.NonUtf8Diff;
    return patch;
}

const Mode = enum { status, unstaged, staged, config, porcelain, commit_preview };

fn run(io: std.Io, arena: std.mem.Allocator, root: []const u8, mode: Mode, system_root: ?[]const u8, path: []const u8) ![]const u8 {
    if (!std.fs.path.isAbsolute(root)) return error.InvalidProject;
    var env = std.process.Environ.Map.init(arena);
    defer env.deinit();
    if (system_root) |value| try env.put("SystemRoot", value);
    try env.put("GIT_TERMINAL_PROMPT", "0");
    try env.put("GIT_CONFIG_NOSYSTEM", "1");
    try env.put("GIT_CONFIG_GLOBAL", if (@import("builtin").os.tag == .windows) "NUL" else "/dev/null");
    try env.put("LC_ALL", "C");
    try env.put("GIT_NO_LAZY_FETCH", "1");
    try env.put("GIT_ALLOW_PROTOCOL", "");
    const target = if (path.len == 0) "." else path;
    try env.put("GIT_LITERAL_PATHSPECS", "1");
    const common = [_][]const u8{ "git", "--no-pager", "--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "core.quotePath=false", "-C", root };
    const diff = [_][]const u8{ "diff", "--no-ext-diff", "--no-textconv", "--no-color", "--relative", "--ignore-submodules=all" };
    const local = common ++ .{ "--git-dir=.git", "--work-tree=.", "-c", "core.hooksPath=/dev/null", "-c", "core.untrackedCache=false" };
    const result = try std.process.run(arena, io, .{
        .argv = switch (mode) {
            .commit_preview => &(local ++ .{ "diff", "--cached", "--full-index", "--no-ext-diff", "--no-textconv", "--no-color", "--ignore-submodules=none", "--", "." }),
            .config => &(local ++ .{ "config", "--list", "--name-only", "--no-includes", "-z" }),
            .porcelain => &(local ++ .{ "status", "--porcelain=v1", "-z", "--no-renames", "--untracked-files=all", "--ignore-submodules=all", "--", "." }),
            .status => &(common ++ .{ "status", "--short", "--branch", "--ignore-submodules=all", "--", "." }),
            .unstaged => &(common ++ diff ++ .{ "--", target }),
            .staged => &(common ++ diff ++ .{ "--cached", "--", target }),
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
    return result.stdout;
}
