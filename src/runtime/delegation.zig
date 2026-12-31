//! Explicit one-shot role assignments. Only the supplied task and role instructions
//! are shared with a worker. No conversation, tool grants or services are inherited.
const std = @import("std");
const Turn = @import("turn.zig");
const Chat = @import("../core/chat.zig");
const Profile = @import("../core/profiles.zig");
const Config = @import("../core/provider.zig").Config;
const Text = []const u8;
const Allocator = std.mem.Allocator;
pub const limit = 4;
pub const Assignment = struct { role: Text, prompt: Text };
pub const Result = struct {
    role: Text,
    model: Text,
    answer: ?Text = null,
    failure: ?Text = null,
    task: ?@import("../core/task.zig") = null,
};

const Worker = struct {
    io: std.Io,
    allocator: Allocator,
    config: Config,
    prompt: Text,
    role: Profile.Profile,
    result: Result,

    fn run(self: *Worker) void {
        self.execute() catch |err| {
            self.result.failure = @errorName(err);
        };
    }
    fn execute(self: *Worker) !void {
        const a = self.allocator;
        var chat = Chat{ .io = self.io, .allocator = a, .config = self.config, .max_tool_calls = 0, .max_requests = 1, .enabled = .empty };
        defer chat.deinit();
        defer if (chat.outcomes.last()) |outcome| {
            self.result.task = outcome.task;
        };
        var permissions = @import("../core/permissions.zig"){ .allocator = a, .root = "" };
        defer permissions.deinit();
        var skills = @import("skills.zig").init(a, self.io, "", null);
        defer skills.deinit();
        var tracking = @import("changes.zig").Tracking{ .arena = .init(a) };
        defer tracking.deinit();
        const guidance = try a.print("【角色指令：{s}】\n{s}\n", .{ self.result.role, self.role.instructions });
        defer a.free(guidance);
        const turn = Turn{
            .chat = &chat,
            .policy = .{ .role_limits = self.role.limits, .timeout = 90, .max_requests = 1, .usage = self.config.include_usage },
            .project = "",
            .model = self.result.model,
            .session = null,
            .permissions = &permissions,
            .skills = &skills,
            .guidance = guidance,
            .service = null,
            .template = "",
            .capacity = self.config.context_tokens,
            .tracking = &tracking,
        };
        try turn.run("", self.prompt, .normal, .{ .ctx = self, .onEvent = Turn.EventSink.noop.onEvent, .approve = deny });
        const message = chat.history.last() orelse return error.EmptyResponse;
        if (message.role != .assistant) return error.EmptyResponse;
        self.result.answer = try a.dupe(u8, message.content);
    }
    fn deny(_: *anyopaque, _: *Chat, _: @import("../core/agent.zig").Approval, _: std.Io.Timeout) !bool {
        return false;
    }
};

// Validate every assignment before dispatch. Return results in input order even
// when a sibling fails. The caller owns the returned data through its arena.
pub fn run(io: std.Io, arena: Allocator, worker_allocator: Allocator, home: ?Text, model: Text, selected: Config, tasks: []const Assignment) ![]const Result {
    if (tasks.len == 0 or tasks.len > limit) return error.InvalidArguments;
    var workers: [limit]Worker = undefined;
    const active = workers[0..tasks.len];
    for (active, tasks) |*worker, t| {
        const def = try Profile.parse(arena, try @import("agents.zig").readRaw(io, arena, home, t.role));
        if (!def.enabled) return error.ProfileDisabled;
        if (def.model) |required| if (!std.mem.eql(u8, model, required)) return error.ProfileModelMismatch;
        if (model.len == 0) return error.MissingModel;
        if (std.mem.trim(u8, t.prompt, " \t\r\n").len == 0) return error.EmptyMessage;
        var config = selected;
        config.tool_model = "";
        config.web_model = "";
        config.web_search = false;
        config.native_web = false;
        _ = try config.validate();
        if (t.prompt.len + def.profile.instructions.len > config.budget()) return error.ContextTooLarge;
        worker.* = .{ .io = io, .allocator = worker_allocator, .prompt = t.prompt, .config = config, .role = def.profile, .result = .{ .role = t.role, .model = model } };
    }
    const results = try arena.alloc(Result, tasks.len);
    defer for (active) |*worker| if (worker.result.answer) |bytes| worker_allocator.free(bytes);
    var group: std.Io.Group = .init;
    defer group.cancel(io);
    for (active) |*worker| try group.concurrent(io, Worker.run, .{worker});
    try group.await(io);
    for (active, results) |worker, *result| {
        result.* = worker.result;
        if (result.answer) |text| result.answer = try arena.dupe(u8, text);
    }
    return results;
}
