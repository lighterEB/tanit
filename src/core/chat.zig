const std = @import("std");
const provider = @import("provider.zig");
const agent = @import("agent.zig");
const Job = @import("job.zig");
const Chat = @This();
const Task = @import("task.zig");

allocator: std.mem.Allocator,
io: std.Io,
config: provider.Config,
origin: ?[32]u8 = null,
project: []const u8 = "",
compact_history: bool = false,
running_web: ?@import("web.zig").Action = null,
pending_image: ?[]const u8 = null,
search_endpoint: ?[]const u8 = null,
chat_dir_id: ?[16]u8 = null,
chat_dir: []const u8 = "",
command_env: @import("command.zig").Environment = .{},
read_once: ?[]const u8 = null,
enabled: @import("tools.zig").Enabled = .full,
max_tool_calls: ?usize = agent.max_calls,
max_requests: ?usize = null,
task: ?Task = null,
task_request_start: usize = 0,
task_started: ?std.Io.Timestamp = null,
task_operations: usize = 0,
handoff: bool = false,
multi_edit: bool = false,
scoped_search: bool = false,
command_timeout: u16 = 60,
manager: ?*@import("command/manager.zig") = null,
mcp: ?*@import("mcp.zig") = null,
task_id: usize = 0,
range_read: bool = false,
compact_results: bool = false,
batch_read: bool = false,
checkpoint_pairs: bool = false,
continuing: bool = false,
running_command: bool = false,
approval: ?agent.Approval = null,
history: std.ArrayList(provider.Message) = .empty,
// CLI snapshots borrow strings from the input buffer until all workers have joined.
restored: ?std.heap.ArenaAllocator = null,
restored_count: usize = 0,
sent_requests: std.ArrayList(@import("context.zig").Sent) = .empty,
outcomes: std.ArrayList(Outcome) = .empty,
summary: std.ArrayList(u8) = .empty,
reply: std.ArrayList(u8) = .empty,
job: ?*Job = null,
failure: ?anyerror = null,
expected_tool: ?[]const u8 = null,
turn_output_tokens: ?u32 = null,
required_check: ?[]const u8 = null,
require_repro: bool = false,
verification: ?agent.Verification = null,
tool_failures: usize = 0,
files_read: usize = 0,
http_status: u16 = 0,

pub const Outcome = @import("session.zig").Outcome;

pub fn taskSnapshot(chat: *const Chat) ?Task {
    const base = chat.task orelse return null;
    var task = base.snapshot(chat.sent_requests.items[chat.task_request_start..], chat.task_operations);
    if (chat.task_started) |start| {
        const elapsed: u64 = @intCast(@max(0, start.durationTo(.now(chat.io, .awake)).toMilliseconds()));
        if (task.elapsed_ms) |ms| task.elapsed_ms = ms +| elapsed;
    }
    return task;
}

/// Sample on the host before cancellation. The code outlives the job.
pub fn timeoutPhase(self: *const Chat) []const u8 {
    const j = self.job orelse return "completed";
    return @tagName(j.phase.load(.monotonic));
}

pub fn finish(self: *Chat) !void {
    const j = self.job orelse return;
    self.cancel();
    j.done.waitUncancelable(self.io);
    try self.poll();
}

pub fn destination(self: *const Chat) [32]u8 {
    return self.config.protocol.destination(self.config.endpoint);
}

pub fn changedEndpoint(self: *const Chat) bool {
    if (self.history.items.len == 0) return false;
    const origin = self.origin orelse return true;
    return !self.config.protocol.matchesService(self.config.endpoint, origin);
}

pub fn toolRoot(self: *const Chat) []const u8 {
    return if (self.project.len != 0) self.project else self.chat_dir;
}

pub fn deinit(self: *Chat) void {
    if (self.job) |j| {
        self.cancel();
        j.supervisor.await(self.io);
        j.destroy();
    }
    self.summary.deinit(self.allocator);
    self.reply.deinit(self.allocator);
    for (self.history.items[self.restored_count..]) |message| message.deinit(self.allocator);
    if (self.restored) |*arena| arena.deinit();
    self.allocator.free(self.project);
    self.allocator.free(self.chat_dir);
    self.history.deinit(self.allocator);
    for (self.sent_requests.items) |r| r.deinit(self.allocator);
    self.sent_requests.deinit(self.allocator);
    self.outcomes.deinit(self.allocator);
}

pub fn send(self: *Chat, model: []const u8, text: []const u8) !void {
    return self.sendWithBrief(model, text, "");
}

pub fn sendWithBrief(self: *Chat, model: []const u8, text: []const u8, brief: []const u8) !void {
    if (self.job != null) return error.Busy;
    if (self.max_tool_calls) |limit| if (limit > agent.hard_max_calls) return error.InvalidMaxToolCalls;
    if (self.changedEndpoint()) return error.EndpointChanged;
    const uri = try self.config.validate();
    const name = std.mem.trim(u8, model, " \t\r\n");
    if (name.len == 0) return error.MissingModel;
    if (self.config.protocol == .gemini and !@import("gemini.zig").validModel(name)) return error.InvalidConfig;
    if (std.mem.trim(u8, text, " \t\r\n").len == 0) return error.EmptyMessage;
    const a = self.allocator;
    const web = self.config.web_search and self.enabled.contains(.web) and std.mem.eql(u8, name, self.config.web_model);
    const general = (self.toolRoot().len != 0 or self.enabled.contains(.clock) or self.enabled.contains(.js)) and std.mem.eql(u8, name, self.config.tool_model);
    const tools = self.max_tool_calls != 0 and (web or general);
    try self.history.ensureUnusedCapacity(a, 2);
    try self.outcomes.ensureUnusedCapacity(a, 1);
    if (!@import("context.zig").fitsUser(text, self.config.budget())) return error.ContextTooLarge;
    try self.sent_requests.ensureUnusedCapacity(a, 1);
    const content = try a.dupe(u8, text);
    errdefer a.free(content);
    const image = if (self.pending_image) |img| try a.dupe(u8, img) else null;
    errdefer if (image) |img| a.free(img);
    self.history.appendAssumeCapacity(.{ .role = .user, .content = content, .image = image });
    errdefer _ = self.history.pop();
    self.job = try Job.start(self, uri, name, tools, brief);
    self.summary.clearRetainingCapacity();
    self.origin = self.destination();
    self.failure = null;
    self.verification = if (self.required_check != null) .missing else null;
    self.tool_failures = 0;
    self.files_read = 0;
    self.expected_tool = null;
    self.http_status = 0;
}

pub fn checkpointSaved(self: *Chat) void {
    if (self.job) |j| j.checkpoint_done.set(self.io);
}

pub fn decide(self: *Chat, round: usize, approve: bool) void {
    const j = self.job orelse return;
    const current = self.approval orelse return;
    if (current.round != round or j.stop.isSet()) return;
    j.mutex.lockUncancelable(j.io);
    defer j.mutex.unlock(j.io);
    if (j.prompt == null or j.prompt.?.round != round) return;
    self.approval = null;
    j.prompt = null;
    j.approved = approve;
    self.running_web = if (approve) current.request.web else null;
    self.running_command = approve and current.request.kind == .command;
    j.decision.set(self.io);
}

pub fn stopping(self: *Chat) bool {
    return if (self.job) |j| j.stop.isSet() else false;
}

pub fn cancel(self: *Chat) void {
    if (self.job) |j| j.cancel();
}

/// Single-consumer alternative to polling for a headless host. Reset before
/// draining; concurrent updates remain signaled for the next iteration.
pub fn waitForUpdate(self: *Chat, timeout: std.Io.Timeout) !void {
    const j = self.job orelse return;
    try j.updated.waitTimeout(self.io, timeout);
    j.updated.reset();
    try self.poll();
}

pub fn poll(self: *Chat) !void {
    const j = self.job orelse return;
    const done = j.done.isSet();
    if (!j.mutex.tryLock()) {
        j.updated.set(self.io);
        return;
    }
    {
        defer j.mutex.unlock(self.io);
        self.approval = if (done or j.stop.isSet()) null else j.prompt;
        if (done or j.consumed < j.pairs.items.len) {
            self.running_command = false;
            self.running_web = null;
        }
        try self.history.ensureUnusedCapacity(self.allocator, j.pairs.items.len - j.consumed + 1);
        try self.sent_requests.ensureUnusedCapacity(self.allocator, j.requests.items.len - j.recorded);
        while (j.consumed < j.pairs.items.len) : (j.consumed += 2) {
            if (j.checkpoint_pairs) {
                self.verification = j.verification;
                self.tool_failures = j.tool_failures;
            }
            const assistant = try j.pairs.items[j.consumed].clone(self.allocator);
            errdefer assistant.deinit(self.allocator);
            const result = try j.pairs.items[j.consumed + 1].clone(self.allocator);
            self.history.appendAssumeCapacity(assistant);
            self.history.appendAssumeCapacity(result);
            self.reply.clearRetainingCapacity();
        }
        // Only the last published request could have received usage since the previous poll.
        if (j.recorded > 0) {
            const record = self.sent_requests.lastPtr().?;
            record.usage = j.requests.items[j.recorded - 1].usage;
            record.native_search = j.requests.items[j.recorded - 1].native_search;
        }
        while (j.recorded < j.requests.items.len) : (j.recorded += 1) {
            const r = j.requests.items[j.recorded];
            std.debug.assert(r.end <= self.history.items.len);
            self.sent_requests.appendAssumeCapacity(try r.clone(self.allocator));
        }
        try self.summary.appendSlice(self.allocator, j.summary.items[self.summary.items.len..]);
        try self.reply.appendSlice(self.allocator, j.pending.items);
        j.pending.clearRetainingCapacity();
    }
    if (!done) return;
    j.supervisor.await(self.io);
    defer {
        self.job = null;
        j.destroy();
    }
    self.failure = if (j.stop.isSet()) error.Canceled else j.failure;
    self.verification = j.verification;
    self.tool_failures = j.tool_failures;
    self.files_read = j.files_read;
    self.expected_tool = j.expected_tool;
    self.http_status = j.http_status;
    if (self.reply.items.len > 0) {
        errdefer self.reply.clearRetainingCapacity();
        const content = try self.reply.toOwnedSlice(self.allocator);
        errdefer self.allocator.free(content);
        self.history.appendAssumeCapacity(.{
            .role = .assistant,
            .content = content,
            .summary = if (self.summary.items.len != 0) try self.summary.toOwnedSlice(self.allocator) else null,
        });
    }
    self.outcomes.appendAssumeCapacity(Outcome.capture(self, self.failure));
}

test "invalid tool budget rejects the send before recording a turn" {
    var chat: Chat = .{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .config = .{ .endpoint = "https://example.invalid/model", .key = "" },
        .max_tool_calls = agent.hard_max_calls + 1,
    };
    defer chat.deinit();
    try std.testing.expectError(error.InvalidMaxToolCalls, chat.send("model", "你好"));
    try std.testing.expect(chat.history.items.len == 0 and chat.job == null);
}

const stream_header = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n";

test "silent HTTP and usage trailers are interruptible; late usage updates the original request" {
    const io = std.testing.io;
    const fixture = struct {
        const Mode = enum { headers, unauthorized, late, silent, cancel };
        fn serve(listener: *std.Io.net.Server, ready: *std.Io.Event, release: *std.Io.Event, mode: Mode) !void {
            const stream = try listener.accept(io);
            defer stream.close(io);
            var in: [4096]u8 = undefined;
            var out: [256]u8 = undefined;
            var input = stream.reader(io, &in);
            var output = stream.writer(io, &out);
            var server = std.http.Server.init(&input.interface, &output.interface);
            var req = try server.receiveHead();
            _ = try req.readerExpectNone(&.{}).discardRemaining();
            if (mode == .unauthorized) {
                try output.interface.writeAll("HTTP/1.1 401 Unauthorized\r\nContent-Length: 100\r\n\r\n");
                try output.interface.flush();
            }
            if (mode == .late or mode == .silent or mode == .cancel) {
                try output.interface.writeAll(stream_header ++
                    "data: {\"choices\":[{\"delta\":{\"content\":\"你好\"},\"finish_reason\":\"stop\"}]}\n\n");
                try output.interface.flush();
            }
            ready.set(io);
            if (mode == .late) {
                try release.wait(io);
                try output.interface.writeAll("data: {\"choices\":[],\"usage\":{\"total_tokens\":17}}\n\n");
                try output.interface.flush();
            }
            // Windows can report a peer disconnect as a reset rather than EOF.
            _ = input.interface.takeByte() catch |err| switch (err) {
                error.EndOfStream => return,
                error.ReadFailed => switch (input.err.?) {
                    error.ConnectionResetByPeer => return,
                    else => |cause| return cause,
                },
            };
            return error.UnexpectedDataAfterRequest;
        }
    };
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try address.listen(io, .{});
    defer listener.deinit(io);
    var url: [128]u8 = undefined;
    const port = listener.socket.address.getPort();
    const endpoint = try std.fmt.bufPrint(&url, "http://127.0.0.1:{d}/v1/chat/completions", .{port});
    var chat: Chat = .{ .io = io, .allocator = std.testing.allocator, .config = .{ .endpoint = endpoint, .key = "" } };
    defer chat.deinit();
    const timeout: std.Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(2000) } };
    chat.config.include_usage = true;
    chat.project = try chat.allocator.dupe(u8, ".");
    chat.config.tool_model = "local";
    chat.max_tool_calls = 0;
    for ([_]fixture.Mode{ .headers, .unauthorized, .late, .silent, .cancel }, 1..) |mode, count| {
        var release: std.Io.Event = .unset;
        var ready: std.Io.Event = .unset;
        var task = try io.concurrent(fixture.serve, .{ &listener, &ready, &release, mode });
        defer task.cancel(io) catch {};
        try chat.send("local", "你好");
        try ready.waitTimeout(io, timeout);
        if (mode == .late or mode == .cancel) {
            // Simulate a UI frame after the text arrives, before the trailer deadline.
            try io.sleep(.fromMilliseconds(100), .awake);
            try chat.poll();
            try std.testing.expectEqualStrings("你好", chat.reply.items);
            try std.testing.expectEqual(count, chat.sent_requests.items.len);
            try std.testing.expect(chat.sent_requests.last().?.usage == null);
            release.set(io);
        }
        if (mode == .headers or mode == .cancel) chat.cancel();
        try chat.job.?.done.waitTimeout(io, timeout);
        try chat.poll();
        try task.await(io);
        try std.testing.expect(chat.job == null);
        switch (mode) {
            .headers, .cancel => try std.testing.expect(chat.failure.? == error.Canceled),
            .unauthorized => {
                try std.testing.expect(chat.failure.? == error.HttpStatus);
                try std.testing.expectEqual(401, chat.http_status);
            },
            .late, .silent => try std.testing.expect(chat.failure == null),
        }
        const usage = chat.sent_requests.last().?.usage;
        try std.testing.expect(!chat.sent_requests.last().?.tools);
        if (mode == .late) {
            try std.testing.expectEqual(17, usage.?.total_tokens.?);
        } else try std.testing.expect(usage == null);
    }
}

test "protocol changes retain history but different service paths require approval" {
    const a = std.testing.allocator;
    var chat: Chat = .{
        .allocator = a,
        .io = std.testing.io,
        .config = .{ .endpoint = "https://example.invalid/model", .key = "" },
    };
    defer chat.deinit();
    try chat.history.append(a, try (provider.Message{ .role = .user, .content = "你好" }).clone(a));
    var legacy: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(chat.config.endpoint, &legacy, .{});
    chat.origin = legacy;
    try std.testing.expect(!chat.changedEndpoint());
    for ([_]provider.Protocol{ .responses, .anthropic, .chat }) |protocol| {
        chat.config.protocol = protocol;
        try std.testing.expect(!chat.changedEndpoint());
        chat.origin = chat.destination();
    }
    chat.origin = provider.Protocol.chat.destination("https://example.invalid/team/v1/chat/completions");
    chat.config.protocol = .responses;
    chat.config.endpoint = "https://example.invalid/team/v1/responses";
    try std.testing.expect(!chat.changedEndpoint());
    for ([_][]const u8{ "https://example.invalid/other/v1/responses", "https://example.invalid:8443/team/v1/responses", "https://other.invalid/team/v1/responses" }) |url| {
        chat.config.endpoint = url;
        try std.testing.expectError(error.EndpointChanged, chat.send("model", "继续"));
    }
    try std.testing.expectEqual(@as(usize, 1), chat.history.items.len);
}

test "per-send tool budget allows repeated reads but stops consecutive identical failures before approval" {
    const io = std.testing.io;
    const fixture = struct {
        fn serve(listener: *std.Io.net.Server, paths: []const []const u8) !void {
            for (paths, 1..) |path, id| {
                const stream = try listener.accept(io);
                defer stream.close(io);
                var in: [4096]u8 = undefined;
                var out: [512]u8 = undefined;
                var input = stream.reader(io, &in);
                var output = stream.writer(io, &out);
                var server = std.http.Server.init(&input.interface, &output.interface);
                var req = try server.receiveHead();
                _ = try req.readerExpectNone(&.{}).discardRemaining();
                try output.interface.writeAll(stream_header ++ "data: ");
                var buf: [32]u8 = undefined;
                const call = .{
                    .index = 0,
                    .id = try std.fmt.bufPrint(&buf, "call{d}", .{id}),
                    .type = "function",
                    .function = .{ .name = "read_file", .arguments = path },
                };
                const delta = .{ .tool_calls = .{call} };
                const choice = .{ .delta = delta, .finish_reason = "tool_calls" };
                try std.json.Stringify.value(.{ .choices = .{choice} }, .{}, &output.interface);
                try output.interface.writeAll("\n\ndata: [DONE]\n\n");
                try output.interface.flush();
            }
        }
    };
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "ok", .data = "内容" });
    var root: [std.fs.max_path_bytes]u8 = undefined;
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try address.listen(io, .{});
    defer listener.deinit(io);
    var url: [128]u8 = undefined;
    const port = listener.socket.address.getPort();
    const endpoint = try std.fmt.bufPrint(&url, "http://127.0.0.1:{d}/v1/chat/completions", .{port});
    const ok = "{\"path\":\"ok\"}";
    const missing = "{\"path\":\"missing\"}";
    const successes: [agent.hard_max_calls + 1][]const u8 = @splat(ok);
    const cases = [_][]const []const u8{ &successes, &.{ missing, ok, missing, missing } };
    for (cases, [_]anyerror{ error.ToolLimit, error.RepeatedToolFailure }) |paths, expected| {
        var chat: Chat = .{
            .io = io,
            .allocator = std.testing.allocator,
            .config = .{ .endpoint = endpoint, .key = "", .tool_model = "local" },
            .max_tool_calls = agent.hard_max_calls,
        };
        defer chat.deinit();
        chat.project = try chat.allocator.dupe(u8, root[0..try tmp.dir.realPath(io, &root)]);
        var task = try io.concurrent(fixture.serve, .{ &listener, paths });
        defer task.cancel(io) catch {};
        try chat.send("local", "读取文件");
        chat.max_tool_calls = 0;
        while (chat.job != null) {
            try chat.waitForUpdate(.{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(2000) } });
            if (chat.approval) |prompt| {
                try std.testing.expect(prompt.round < paths.len);
                chat.decide(prompt.round, true);
            }
        }
        try std.testing.expectEqual(expected, chat.failure.?);
        try std.testing.expectEqual(paths.len, chat.sent_requests.items.len);
        try std.testing.expectEqual(1 + 2 * (paths.len - 1), chat.history.items.len);
        try task.await(io);
    }
}
