const std = @import("std");
const provider = @import("provider.zig");
const agent = @import("agent.zig");
const Chat = @This();

allocator: std.mem.Allocator,
io: std.Io,
config: provider.Config,
origin: ?[32]u8 = null,
project: []const u8 = "",
command_env: @import("command.zig").Environment = .{},
read_once: ?[]const u8 = null,
enabled: @import("tools.zig").Enabled = .full,
max_tool_calls: usize = agent.max_calls,
compact_results: bool = false,
batch_read: bool = false,
checkpoint_pairs: bool = false,
running_command: bool = false,
approval: ?agent.Approval = null,
history: std.ArrayList(provider.Message) = .empty,
// CLI snapshots borrow strings from the input buffer until all workers have joined.
restored: ?std.heap.ArenaAllocator = null,
restored_count: usize = 0,
sent_requests: std.ArrayList(@import("context.zig").Sent) = .empty,
outcomes: std.ArrayList(Outcome) = .empty,
reply: std.ArrayList(u8) = .empty,
job: ?*Job = null,
failure: ?anyerror = null,
expected_tool: ?[]const u8 = null,
turn_output_tokens: ?u32 = null,
required_check: ?[]const u8 = null,
verification: ?agent.Verification = null,
tool_failures: usize = 0,
files_read: usize = 0,
http_status: u16 = 0,

// One job borrows immutable history and config until the UI reaps its supervisor.
// Published pairs and approval prompts live until the job is reaped.
const Job = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    uri: std.Uri,
    protocol: provider.Protocol,
    key: []const u8,
    network: @import("network.zig").Settings,
    model: []const u8,
    messages: []const provider.Message,
    project: []const u8,
    command_env: @import("command.zig").Environment,
    tools: bool,
    max_tool_calls: usize,
    compact_results: bool,
    batch_read: bool,
    checkpoint_pairs: bool,
    checkpoint_done: std.Io.Event = .unset,
    compacted: usize = 0,
    read_once: ?[]const u8,
    enabled: @import("tools.zig").Enabled,
    budget: usize,
    include_usage: bool,
    max_output_tokens: ?u32,
    reasoning: ?provider.Reasoning,
    remaining_output: ?u32,
    required_check: ?[]const u8,
    verification: ?agent.Verification,
    tool_failures: usize = 0,
    files_read: usize = 0,
    arena: std.heap.ArenaAllocator,
    builder: @import("calls.zig").Builder = .{},
    round_text: std.ArrayList(u8) = .empty,
    prompt: ?agent.Approval = null,
    decision: std.Io.Event = .unset,
    approved: bool = false,
    pairs: [agent.hard_max_calls * 2]provider.Message = undefined,
    published: usize = 0,
    consumed: usize = 0,
    destination_label: []const u8,
    requests: [agent.hard_max_calls + 1]@import("context.zig").Sent = undefined,
    sent_count: usize = 0,
    recorded: usize = 0,
    mutex: std.Io.Mutex = .init,
    pending: std.ArrayList(u8) = .empty,
    wake: std.Io.Event = .unset,
    stop: std.Io.Event = .unset,
    done: std.Io.Event = .unset,
    updated: std.Io.Event = .unset,
    supervisor: std.Io.Future(void) = undefined,
    failure: ?anyerror = null,
    expected_tool: ?[]const u8 = null,
    http_status: u16 = 0,

    pub fn sent(j: *Job, first: usize, end: usize, bytes: usize) void {
        j.mutex.lockUncancelable(j.io);
        defer j.mutex.unlock(j.io);
        j.requests[j.sent_count] = .{ .first = first, .end = end, .body_bytes = bytes, .model = j.model, .destination = j.destination_label, .tools = j.tools, .compacted_results = if (j.compacted == 0) null else j.compacted };
        j.sent_count += 1;
        j.updated.set(j.io);
    }

    pub fn reportUsage(j: *Job, usage: provider.Usage) void {
        j.mutex.lockUncancelable(j.io);
        defer j.mutex.unlock(j.io);
        j.requests[j.sent_count - 1].usage = usage;
    }

    pub fn append(j: *Job, text: []const u8) !void {
        if (j.tools) try j.round_text.appendSlice(j.allocator, text);
        try j.mutex.lock(j.io);
        defer j.mutex.unlock(j.io);
        if (j.stop.isSet()) return error.Canceled;
        try j.pending.appendSlice(j.allocator, text);
        j.updated.set(j.io);
    }

    pub fn ask(j: *Job, prompt: agent.Approval) !bool {
        try j.mutex.lock(j.io);
        j.decision.reset();
        j.prompt = prompt;
        j.updated.set(j.io);
        j.mutex.unlock(j.io);
        try j.decision.wait(j.io);
        return j.approved;
    }

    pub fn publish(j: *Job, assistant: provider.Message, result: provider.Message) !void {
        j.mutex.lockUncancelable(j.io);
        if (j.checkpoint_pairs) j.checkpoint_done.reset();
        j.pairs[j.published] = assistant;
        j.pairs[j.published + 1] = result;
        j.published += 2;
        j.pending.clearRetainingCapacity();
        j.updated.set(j.io);
        j.mutex.unlock(j.io);
        // Only the persistent headless host asks for this barrier. Never wait under the mutex.
        if (j.checkpoint_pairs) try j.checkpoint_done.wait(j.io);
    }

    fn request(j: *Job) void {
        defer j.wake.set(j.io);
        if (j.stop.isSet()) return;
        agent.run(j) catch |err| {
            j.failure = err;
        };
    }

    fn supervise(j: *Job) void {
        defer j.updated.set(j.io);
        defer j.done.set(j.io);
        var task = j.io.concurrent(request, .{j}) catch |err| {
            j.failure = err;
            return;
        };
        j.wake.waitUncancelable(j.io);
        // Future.cancel interrupts a blocked socket read and waits for cleanup.
        // Never perform that wait on the event thread.
        if (j.stop.isSet()) task.cancel(j.io) else task.await(j.io);
    }

    fn destroy(j: *Job) void {
        j.allocator.free(j.destination_label);
        j.pending.deinit(j.allocator);
        j.builder.deinit(j.allocator);
        j.round_text.deinit(j.allocator);
        j.network.wipeSnapshot();
        j.arena.deinit();
        j.allocator.free(j.model);
        j.allocator.destroy(j);
    }
};

pub const Outcome = struct {
    end: usize,
    kind: enum { complete, stopped, truncated, denied, tool_limit, context_limit, failed },
    http_status: u16 = 0,
    verification: ?agent.Verification = null,
    tool_failures: ?usize = null,

    fn fromChat(chat: *const Chat) Outcome {
        return .{
            .end = chat.history.items.len,
            .kind = if (chat.failure) |err| switch (err) {
                error.Canceled => .stopped,
                error.Truncated => .truncated,
                error.ToolDenied => .denied,
                error.ToolLimit => .tool_limit,
                error.ContextTooLarge => .context_limit,
                else => .failed,
            } else .complete,
            .http_status = chat.http_status,
            .verification = chat.verification,
            .tool_failures = if (chat.checkpoint_pairs) chat.tool_failures else null,
        };
    }
};

pub fn finish(self: *Chat) !void {
    const j = self.job orelse return;
    self.cancel();
    j.done.waitUncancelable(self.io);
    try self.poll();
}

pub fn destination(self: *const Chat) [32]u8 {
    var digest: [32]u8 = undefined;
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    // Keep the original endpoint-only digest for existing chat sessions.
    if (self.config.protocol != .chat) {
        hash.update(@tagName(self.config.protocol));
        hash.update("\x00");
    }
    hash.update(self.config.endpoint);
    hash.final(&digest);
    return digest;
}

pub fn changedEndpoint(self: *const Chat) bool {
    if (self.history.items.len == 0) return false;
    const origin = self.origin orelse return true;
    return !std.mem.eql(u8, &origin, &self.destination());
}

pub fn deinit(self: *Chat) void {
    if (self.job) |j| {
        self.cancel();
        j.supervisor.await(self.io);
        j.destroy();
    }
    self.reply.deinit(self.allocator);
    for (self.history.items[self.restored_count..]) |message| message.deinit(self.allocator);
    if (self.restored) |*arena| arena.deinit();
    self.allocator.free(self.project);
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
    if (self.max_tool_calls > agent.hard_max_calls) return error.InvalidMaxToolCalls;
    if (self.changedEndpoint()) return error.EndpointChanged;
    const uri = try self.config.validate();
    const name = std.mem.trim(u8, model, " \t\r\n");
    if (name.len == 0) return error.MissingModel;
    if (std.mem.trim(u8, text, " \t\r\n").len == 0) return error.EmptyMessage;
    const a = self.allocator;
    const tools = self.max_tool_calls != 0 and self.project.len != 0 and std.mem.eql(u8, name, self.config.tool_model);
    const calls = if (tools) self.max_tool_calls else 0;
    try self.history.ensureUnusedCapacity(a, 2 + calls * 2);
    try self.outcomes.ensureUnusedCapacity(a, 1);
    if (!@import("context.zig").fitsUser(text, self.config.budget())) return error.ContextTooLarge;
    try self.sent_requests.ensureUnusedCapacity(a, calls + 1);
    var host_buf: [std.Io.net.HostName.max_len]u8 = undefined;
    const host = try std.Io.net.HostName.fromUri(uri, &host_buf);
    const port = uri.port orelse @as(u16, if (std.mem.eql(u8, uri.scheme, "https")) 443 else 80);
    const label = try a.print("{s}://{s}:{d}", .{ uri.scheme, host.bytes, port });
    errdefer a.free(label);
    const content = try a.dupe(u8, text);
    errdefer a.free(content);
    self.history.appendAssumeCapacity(.{ .role = .user, .content = content });
    errdefer _ = self.history.pop();
    const j = try a.create(Job);
    errdefer a.destroy(j);
    j.* = .{
        .allocator = a,
        .io = self.io,
        .uri = uri,
        .protocol = self.config.protocol,
        .key = self.config.key,
        .network = .{},
        .destination_label = label,
        .model = try a.dupe(u8, name),
        .messages = self.history.items,
        .project = self.project,
        .command_env = self.command_env,
        .tools = tools,
        .max_tool_calls = self.max_tool_calls,
        .compact_results = self.compact_results,
        .batch_read = self.batch_read and self.enabled.contains(.read) and self.read_once == null,
        .checkpoint_pairs = self.checkpoint_pairs,
        .read_once = self.read_once,
        .enabled = self.enabled,
        .budget = self.config.budget(),
        .include_usage = self.config.include_usage,
        .max_output_tokens = self.config.max_output_tokens,
        .reasoning = self.config.reasoning,
        .remaining_output = self.turn_output_tokens,
        .required_check = self.required_check,
        .verification = if (self.required_check != null) .missing else null,
        .arena = .init(a),
    };
    errdefer a.free(j.model);
    errdefer j.arena.deinit();
    j.network = try self.config.network.snapshot(j.arena.allocator());
    errdefer j.network.wipeSnapshot();
    if (brief.len != 0) {
        // Keep the approved context on the wire for this turn only, including continuations.
        const arena = j.arena.allocator();
        const wire = try std.mem.concat(arena, u8, &.{ brief, text });
        if (!@import("context.zig").fitsUser(wire, self.config.budget())) return error.ContextTooLarge;
        const messages = try arena.dupe(provider.Message, j.messages);
        messages[messages.len - 1].content = wire;
        j.messages = messages;
    }
    j.supervisor = try self.io.concurrent(Job.supervise, .{j});
    self.job = j;
    if (self.origin == null) self.origin = self.destination();
    self.failure = null;
    self.verification = null;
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
    if (!j.mutex.tryLock()) return;
    defer j.mutex.unlock(j.io);
    if (j.prompt == null or j.prompt.?.round != round) return;
    self.approval = null;
    j.prompt = null;
    j.approved = approve;
    self.running_command = approve and current.request.kind == .command;
    j.decision.set(self.io);
}

pub fn stopping(self: *Chat) bool {
    return if (self.job) |j| j.stop.isSet() else false;
}

pub fn cancel(self: *Chat) void {
    const j = self.job orelse return;
    if (j.done.isSet()) return;
    j.stop.set(self.io);
    j.wake.set(self.io);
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
        if (done or j.consumed < j.published) self.running_command = false;
        while (j.consumed < j.published) : (j.consumed += 2) {
            if (j.checkpoint_pairs) {
                self.verification = j.verification;
                self.tool_failures = j.tool_failures;
            }
            const assistant = try j.pairs[j.consumed].clone(self.allocator);
            errdefer assistant.deinit(self.allocator);
            const result = try j.pairs[j.consumed + 1].clone(self.allocator);
            self.history.appendAssumeCapacity(assistant);
            self.history.appendAssumeCapacity(result);
            self.reply.clearRetainingCapacity();
        }
        // Only the last published request could have received usage since the previous poll.
        if (j.recorded > 0) self.sent_requests.lastPtr().?.usage = j.requests[j.recorded - 1].usage;
        while (j.recorded < j.sent_count) : (j.recorded += 1) {
            const r = j.requests[j.recorded];
            std.debug.assert(r.end <= self.history.items.len);
            self.sent_requests.appendAssumeCapacity(try r.clone(self.allocator));
        }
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
        self.history.appendAssumeCapacity(.{ .role = .assistant, .content = try self.reply.toOwnedSlice(self.allocator) });
    }
    self.outcomes.appendAssumeCapacity(Outcome.fromChat(self));
}

test "invalid tool budget rejects the send before recording a turn" {
    var chat: Chat = .{ .allocator = std.testing.allocator, .io = std.testing.io, .config = .{ .endpoint = "https://example.invalid/model", .key = "" }, .max_tool_calls = agent.hard_max_calls + 1 };
    defer chat.deinit();
    try std.testing.expectError(error.InvalidMaxToolCalls, chat.send("model", "你好"));
    try std.testing.expect(chat.history.items.len == 0 and chat.job == null);
}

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
                try output.interface.writeAll("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\ndata: {\"choices\":[{\"delta\":{\"content\":\"你好\"},\"finish_reason\":\"stop\"}]}\n\n");
                try output.interface.flush();
            }
            ready.set(io);
            if (mode == .late) {
                try release.wait(io);
                try output.interface.writeAll("data: {\"choices\":[],\"usage\":{\"total_tokens\":17}}\n\n");
                try output.interface.flush();
            }
            try std.testing.expectError(error.EndOfStream, input.interface.takeByte());
        }
    };
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try address.listen(io, .{});
    defer listener.deinit(io);
    var url: [128]u8 = undefined;
    const endpoint = try std.fmt.bufPrint(&url, "http://127.0.0.1:{d}/v1/chat/completions", .{listener.socket.address.getPort()});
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
        if (mode == .late) try std.testing.expectEqual(17, usage.?.total_tokens.?) else try std.testing.expect(usage == null);
    }
}

test "same endpoint cannot replay history under another protocol" {
    const a = std.testing.allocator;
    var chat: Chat = .{ .allocator = a, .io = std.testing.io, .config = .{ .endpoint = "https://example.invalid/model", .key = "" } };
    defer chat.deinit();
    try chat.history.append(a, try (provider.Message{ .role = .user, .content = "你好" }).clone(a));
    var legacy: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(chat.config.endpoint, &legacy, .{});
    chat.origin = legacy;
    try std.testing.expect(!chat.changedEndpoint());
    for ([_]provider.Protocol{ .responses, .anthropic, .chat }) |protocol| {
        chat.config.protocol = protocol;
        try std.testing.expectError(error.EndpointChanged, chat.send("model", "继续"));
        chat.origin = chat.destination();
    }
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
                try output.interface.writeAll("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\ndata: ");
                var buf: [32]u8 = undefined;
                const call = .{
                    .index = 0,
                    .id = try std.fmt.bufPrint(&buf, "call{d}", .{id}),
                    .type = "function",
                    .function = .{ .name = "read_file", .arguments = path },
                };
                const delta = .{ .tool_calls = .{call} };
                try std.json.Stringify.value(.{ .choices = .{.{ .delta = delta, .finish_reason = "tool_calls" }} }, .{}, &output.interface);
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
    const endpoint = try std.fmt.bufPrint(&url, "http://127.0.0.1:{d}/v1/chat/completions", .{listener.socket.address.getPort()});
    const ok = "{\"path\":\"ok\"}";
    const missing = "{\"path\":\"missing\"}";
    const successes: [agent.hard_max_calls + 1][]const u8 = @splat(ok);
    for ([_][]const []const u8{ &successes, &.{ missing, ok, missing, missing } }, [_]anyerror{ error.ToolLimit, error.RepeatedToolFailure }) |paths, expected| {
        var chat: Chat = .{ .io = io, .allocator = std.testing.allocator, .config = .{ .endpoint = endpoint, .key = "", .tool_model = "local" }, .max_tool_calls = agent.hard_max_calls };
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
