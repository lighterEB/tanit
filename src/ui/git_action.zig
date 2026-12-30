//! Explicit desktop operations. A job owns the exact preview and message the
//! user confirmed and never uses a shell or retries a write.
const std = @import("std");
const git = @import("../core/git.zig");
const workspace = @import("../core/workspace.zig");
const Chat = @import("../core/chat.zig");
const i18n = @import("../i18n.zig");
const Action = @This();

pub const Kind = enum { stage, commit };
arena: std.heap.ArenaAllocator,
io: std.Io,
root: []const u8,
kind: Kind,
argument: []const u8,
preview: []const u8,
env: @import("../core/command.zig").Environment,
task: std.Io.Future(void) = undefined,
done: std.Io.Event = .unset,
failure: ?i18n.Key = null,
detail: []const u8 = "",

pub fn begin(chat: *Chat, kind: Kind, argument: []const u8, preview: []const u8) !*Action {
    if (!std.fs.path.isAbsolute(chat.project) or argument.len == 0 or std.mem.findScalar(u8, argument, 0) != null) return error.InvalidProject;
    const self = try chat.allocator.create(Action);
    errdefer chat.allocator.destroy(self);
    self.* = .{ .arena = .init(chat.allocator), .io = chat.io, .kind = kind, .env = chat.command_env, .root = undefined, .argument = undefined, .preview = undefined };
    errdefer self.arena.deinit();
    const a = self.arena.allocator();
    self.root = try a.dupe(u8, chat.project);
    self.argument = try a.dupe(u8, argument);
    self.preview = try a.dupe(u8, preview);
    self.task = try chat.io.concurrent(run, .{self});
    return self;
}

pub fn destroy(self: *Action) void {
    self.task.await(self.io);
    const a = self.arena.child_allocator;
    self.arena.deinit();
    a.destroy(self);
}

fn run(self: *Action) void {
    defer self.done.set(self.io);
    self.execute() catch |err| {
        self.failure = switch (err) {
            error.IndexChanged => .git_changed,
            error.FileChanged => .file_conflict,
            error.UnknownOutcome => .git_write_unknown,
            else => .git_action_failed,
        };
    };
}

fn execute(self: *Action) !void {
    const a = self.arena.allocator();
    // Only operate from a repository root. In particular, a nested project
    // must never commit unrelated staged changes in its parent repository.
    const root = try std.Io.Dir.openDirAbsolute(self.io, self.root, .{ .follow_symlinks = false });
    defer root.close(self.io);
    const metadata = try root.openDir(self.io, ".git", .{ .follow_symlinks = false });
    defer metadata.close(self.io);
    const current = switch (self.kind) {
        .stage => try workspace.read(self.io, a, self.root, self.argument),
        .commit => try git.stagedPreview(self.io, a, self.root, self.env.system_root),
    };
    if (!std.mem.eql(u8, current, self.preview)) {
        if (self.kind == .stage) return error.FileChanged;
        return error.IndexChanged;
    }
    var vars = std.process.Environ.Map.init(a);
    defer vars.deinit();
    try vars.put("PATH", self.env.path);
    if (self.env.home) |home| try vars.put("HOME", home);
    if (self.env.system_root) |system| try vars.put("SystemRoot", system);
    try vars.put("GIT_TERMINAL_PROMPT", "0");
    try vars.put("GIT_LITERAL_PATHSPECS", "1");
    try vars.put("GIT_ALLOW_PROTOCOL", "");
    const base = [_][]const u8{ "git", "--no-pager", "-C", self.root, "--git-dir=.git", "--work-tree=." };
    const result = std.process.run(a, self.io, .{
        .argv = switch (self.kind) {
            .stage => &(base ++ .{ "add", "--", self.argument }),
            .commit => &(base ++ .{ "commit", "-m", self.argument }),
        },
        .environ_map = &vars,
        .stdout_limit = .limited(64 * 1024),
        .stderr_limit = .limited(64 * 1024),
        .timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(60) } },
    }) catch return error.UnknownOutcome;
    if (!result.term.success()) {
        if (std.unicode.utf8ValidateSlice(result.stderr)) self.detail = result.stderr;
        return error.UnknownOutcome;
    }
}
