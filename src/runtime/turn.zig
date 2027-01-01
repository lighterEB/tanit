//! Host-agnostic turn execution loop producing structured events and delegating approvals.
//! Supports both non-blocking frame-driven polling (`Runner`) and blocking loops (`run`).
const std = @import("std");
const Io = std.Io;
const Chat = @import("../core/chat.zig");
const agent = @import("../core/agent.zig");
const context = @import("../core/context.zig");
const provider = @import("../core/provider.zig");
const permissions_core = @import("../core/permissions.zig");
const task_core = @import("../core/task.zig");
const tools = @import("../core/tools.zig");
const Changes = @import("changes.zig");
const Mcp = @import("mcp.zig");
const Session = @import("session.zig");
const Skills = @import("skills.zig");
const Turn = @This();

pub const Mode = enum { normal, brief, continuation, handoff };

pub const Policy = struct {
    ask: ?tools.Enabled = null,
    read: ?[]const u8 = null,
    check: ?[]const u8 = null,
    require_repro: bool = false,
    timeout: ?u16 = null,
    usage: bool = false,
    turn_output: ?u32 = null,
    max_output_tokens: ?u32 = null,
    max_requests: ?usize = null,
    track_changes: bool = false,
    sync_baseline: bool = true,
    task: task_core.Limits = .{},
    role_limits: task_core.Limits = .{},
};

pub const Start = struct {
    brief_bytes: usize,
    protocol: provider.Protocol,
    model: []const u8,
    context_kib: u16,
    max_output_tokens: ?u32,
    turn_output_tokens: ?u32,
    check_required: bool,
    max_tool_calls: ?usize,
    max_requests: ?usize,
    context_tokens: ?u32,
    task_limits: task_core.Limits,
    compact_results: bool,
};

pub const Request = struct {
    round: usize,
    first: usize,
    end: usize,
    body_bytes: usize,
    tools: bool,
    compacted_results: usize,
};

pub const Text = struct {
    round: usize,
    delta: []const u8,
};

pub const ToolRequest = struct {
    round: usize,
    operation: usize,
    id: []const u8,
    tool: []const u8,
};

pub const Decision = struct {
    round: usize,
    operation: usize,
    id: []const u8,
    approved: bool,
    source: permissions_core.Source,
};

pub const ToolResult = struct {
    round: usize,
    id: []const u8,
    status: @FieldType(tools.Result, "status"),
    bytes: usize,
};

pub const End = struct {
    ok: bool,
    failure: ?anyerror,
    timeout_phase: ?[]const u8,
    http_status: ?u16,
    task: ?task_core,
    protocol: provider.Protocol,
    model: []const u8,
    final_text: ?[]const u8,
    requests: usize,
    reads: usize,
    tool_failures: usize,
    verification: ?agent.Verification,
    first_text_ms: ?i64,
    elapsed_ms: i64,
    usage: []const ?provider.Usage,
};

pub const Event = union(enum) {
    start: Start,
    request: Request,
    text: Text,
    tool_request: ToolRequest,
    decision: Decision,
    tool_result: ToolResult,
    invalid_arguments: []const u8,
    timeout_phase: []const u8,
    end: End,
};

pub const EventSink = struct {
    ctx: *anyopaque,
    onEvent: *const fn (*anyopaque, Event) anyerror!void,

    pub fn emit(self: EventSink, event: Event) !void {
        return self.onEvent(self.ctx, event);
    }

    var dummy: u8 = 0;
    pub const noop: EventSink = .{ .ctx = @ptrCast(&dummy), .onEvent = ignore };
    fn ignore(_: *anyopaque, _: Event) !void {}
};

pub const Host = struct {
    ctx: *anyopaque,
    onEvent: *const fn (*anyopaque, Event) anyerror!void,
    approve: *const fn (*anyopaque, *Chat, agent.Approval, Io.Timeout) anyerror!bool,

    pub fn sink(self: Host) EventSink {
        return .{ .ctx = self.ctx, .onEvent = self.onEvent };
    }
};

pub const Status = enum {
    running,
    awaiting_checkpoint,
    awaiting_approval,
    finished,
};

const Cursor = struct {
    io: Io,
    start: Io.Timestamp,
    next: usize,
    request_start: usize,
    round: usize = 0,
    written: usize = 0,
    first_ms: ?i64 = null,
    timeout_phase: ?[]const u8 = null,

    fn elapsed(self: *const Cursor) i64 {
        return self.start.durationTo(.now(self.io, .awake)).toMilliseconds();
    }

    fn emitText(self: *Cursor, sink: EventSink, content: []const u8) !void {
        if (content.len <= self.written) return;
        if (self.first_ms == null) self.first_ms = self.elapsed();
        try sink.emit(.{ .text = .{ .round = self.round, .delta = content[self.written..] } });
        self.written = content.len;
    }

    // A single wakeup can carry a tool pair, the next POST and its first text.
    fn drain(self: *Cursor, chat: *Chat, sink: EventSink) !void {
        const requests = chat.sent_requests.items[self.request_start..];
        while (true) {
            if (self.round < requests.len and requests[self.round].end == self.next) {
                const r = requests[self.round];
                self.round += 1;
                try sink.emit(.{ .request = .{
                    .round = self.round,
                    .first = r.first,
                    .end = r.end,
                    .body_bytes = r.body_bytes,
                    .tools = r.tools,
                    .compacted_results = r.compacted_results orelse 0,
                } });
            }
            if (self.next == chat.history.items.len) break;
            const m = chat.history.items[self.next];
            if (m.role == .assistant) {
                try self.emitText(sink, m.content);
                self.written = 0;
            } else if (m.role == .tool) {
                const result = try std.json.parseFromSlice(tools.Result, chat.allocator, m.content, .{});
                defer result.deinit();
                try sink.emit(.{ .tool_result = .{
                    .round = self.round,
                    .id = m.tool_call_id.?,
                    .status = result.value.status,
                    .bytes = result.value.text.len,
                } });
            }
            self.next += 1;
        }
        try self.emitText(sink, chat.reply.items);
    }
};

chat: *Chat,
policy: Policy,
project: []const u8,
model: []const u8,
session: ?*Session,
permissions: *permissions_core,
skills: *Skills,
guidance: []const u8,
service: ?Mcp.Config,
template: []const u8,
capacity: ?u32,
tracking: *Changes.Tracking,

pub fn taskId(t: Turn, continuing: bool) usize {
    return if (continuing) Chat.Outcome.continuationStart(t.chat.outcomes.items) else t.chat.history.items.len;
}

pub const Runner = struct {
    turn: Turn,
    model_copy: []u8,
    previous_turns: usize,
    turn_ms: ?u64,
    task_ms: ?u64,
    timeout_ms: ?i64,
    cursor: Cursor,
    last_history_len: usize,
    awaiting_checkpoint: bool = false,
    hold_approvals: bool = false,
    approval: ?agent.Approval = null,
    timed_out: bool = false,
    idle_timeout: bool = false,
    defer_end: bool = false,
    end_emitted: bool = false,
    failure: ?anyerror = null,
    done: bool = false,

    pub fn deinit(self: *Runner) void {
        self.turn.chat.allocator.free(self.model_copy);
    }

    pub fn deadline(self: *const Runner) Io.Timeout {
        const limit = self.timeout_ms orelse return .none;
        return .{ .deadline = .{
            .clock = .awake,
            .raw = self.cursor.start.addDuration(.fromMilliseconds(limit)),
        } };
    }

    pub fn elapsedMs(self: *const Runner) i64 {
        return self.cursor.elapsed();
    }

    pub fn pendingApproval(self: *const Runner) ?agent.Approval {
        return if (self.turn.chat.stopping()) null else self.approval;
    }

    pub fn checkpointSaved(self: *Runner) void {
        self.awaiting_checkpoint = false;
        self.turn.chat.checkpointSaved();
    }

    pub fn cancel(self: *Runner) void {
        self.approval = null;
        self.turn.chat.cancel();
    }

    pub fn decide(self: *Runner, round: usize, allow: bool, source: permissions_core.Source, sink: EventSink) !void {
        const chat = self.turn.chat;
        const current = self.approval orelse return error.NoPendingApproval;
        if (current.round != round or chat.stopping()) return error.NoPendingApproval;
        chat.task_operations = round;
        self.approval = null;
        try sink.emit(.{ .decision = .{
            .round = self.cursor.round,
            .operation = round,
            .id = current.id,
            .approved = allow,
            .source = source,
        } });
        chat.decide(round, allow);
    }

    pub fn poll(self: *Runner, sink: EventSink) !Status {
        if (self.done) return .finished;
        if (self.awaiting_checkpoint) return .awaiting_checkpoint;
        const chat = self.turn.chat;
        if (self.timeout_ms) |limit| {
            if (!self.timed_out and self.cursor.elapsed() >= limit) {
                self.timed_out = true;
                self.cursor.timeout_phase = chat.timeoutPhase();
                self.cancel();
                // Emit the phase before joining or draining: cleanup itself may be delayed.
                sink.emit(.{ .timeout_phase = self.cursor.timeout_phase.? }) catch |write_err| {
                    try chat.finish();
                    self.cleanupTurn();
                    self.done = true;
                    return write_err;
                };
            }
        }
        if (chat.job) |job| if (!self.timed_out and job.idle()) {
            self.idle_timeout = true;
            self.cancel();
        };
        chat.poll() catch |err| {
            self.failure = err;
            self.cancel();
            try chat.finish();
            try self.finalize(sink);
            return .finished;
        };
        if (chat.job != null and chat.checkpoint_pairs and chat.history.items.len > self.last_history_len) {
            self.last_history_len = chat.history.items.len;
            self.awaiting_checkpoint = true;
            return .awaiting_checkpoint;
        }
        self.last_history_len = chat.history.items.len;
        try self.cursor.drain(chat, sink);
        if (chat.job != null) {
            if (!chat.stopping()) {
                if (chat.approval) |approval| {
                    if (self.hold_approvals) return .running;
                    if (self.approval == null or self.approval.?.round != approval.round) {
                        try sink.emit(.{ .tool_request = .{
                            .round = self.cursor.round,
                            .operation = approval.round,
                            .id = approval.id,
                            .tool = if (approval.request.external != null) "mcp" else @tagName(approval.request.kind),
                        } });
                        const policy = self.turn.policy;
                        const source: permissions_core.Source = if (policy.ask != null or self.turn.service != null)
                            self.turn.permissions.match(self.turn.project, chat.task_id, approval.request, policy.check) orelse .manual
                        else
                            .once;
                        if (policy.ask == null and self.turn.service == null) {
                            const allow = approval.round == 1 and approval.request.kind == .read and policy.read != null and
                                std.mem.eql(u8, approval.request.path, policy.read.?);
                            self.approval = approval;
                            try self.decide(approval.round, allow, source, sink);
                            return .running;
                        }
                        if (source != .manual) {
                            self.approval = approval;
                            try self.decide(approval.round, true, source, sink);
                            return .running;
                        }
                        self.approval = approval;
                    }
                    return .awaiting_approval;
                }
            }
            self.approval = null;
            return .running;
        }
        try self.finalize(sink);
        return .finished;
    }

    pub fn finish(self: *Runner, sink: EventSink) !void {
        if (self.done) return;
        self.cancel();
        try self.turn.chat.finish();
        try self.cursor.drain(self.turn.chat, sink);
        try self.finalize(sink);
    }

    fn cleanupTurn(self: *Runner) void {
        const chat = self.turn.chat;
        if (chat.outcomes.items.len > self.previous_turns) {
            self.turn.skills.clear();
            const outcome = chat.outcomes.last().?;
            if (!outcome.resumable() or (outcome.kind == .stopped and outcome.pause == null)) self.turn.permissions.expire(null);
        }
        chat.task = null;
        chat.task_started = null;
        chat.continuing = false;
        chat.handoff = false;
    }

    fn finalize(self: *Runner, sink: EventSink) !void {
        if (self.done) return;
        const chat = self.turn.chat;
        if (self.idle_timeout and chat.outcomes.items.len > self.previous_turns) {
            self.failure = error.ModelIdleTimeout;
            chat.failure = self.failure;
            chat.outcomes.lastPtr().?.* = Chat.Outcome.capture(chat, self.failure);
        } else if (self.timed_out and chat.outcomes.items.len > self.previous_turns) {
            const reason = if (self.task_ms != null and (self.turn_ms == null or self.task_ms.? <= self.turn_ms.?))
                error.TaskTimeout
            else
                error.Timeout;
            chat.outcomes.lastPtr().?.* = Chat.Outcome.capture(chat, reason);
            self.failure = reason;
        } else if (self.failure == null) {
            self.failure = chat.failure;
        }
        self.cleanupTurn();
        self.done = true;
        if (!self.defer_end) try self.flushEnd(sink);
    }

    pub fn flushEnd(self: *Runner, sink: EventSink) !void {
        if (self.end_emitted) return;
        self.end_emitted = true;
        const chat = self.turn.chat;
        if (chat.expected_tool) |signature| {
            try sink.emit(.{ .invalid_arguments = signature });
        }
        try emitEnd(chat, &self.cursor, self.model_copy, self.failure, sink);
    }
};

fn emitEnd(chat: *const Chat, cursor: *const Cursor, model: []const u8, failure: ?anyerror, sink: EventSink) !void {
    const requests = chat.sent_requests.items[cursor.request_start..];
    const usage = try chat.allocator.alloc(?provider.Usage, requests.len);
    defer chat.allocator.free(usage);
    for (requests, 0..) |request, i| usage[i] = request.usage;
    const http_status: ?u16 = if (chat.http_status != 0) chat.http_status else null;
    try sink.emit(.{ .end = .{
        .ok = failure == null,
        .failure = failure,
        .timeout_phase = cursor.timeout_phase,
        .http_status = http_status,
        .task = if (chat.history.items.len >= cursor.next and chat.outcomes.last() != null)
            chat.outcomes.last().?.task
        else
            null,
        .protocol = chat.config.protocol,
        .model = model,
        .final_text = if (failure == null) if (chat.history.last()) |last| last.content else null else null,
        .requests = requests.len,
        .reads = chat.files_read,
        .tool_failures = chat.tool_failures,
        .verification = chat.verification,
        .first_text_ms = cursor.first_ms,
        .elapsed_ms = cursor.elapsed(),
        .usage = usage,
    } });
}

/// Start a turn without blocking the caller on model I/O or tool approvals.
pub fn start(t: Turn, prefix: []const u8, prompt: []const u8, mode: Mode, sink: EventSink) !Runner {
    const chat = t.chat;
    const policy = t.policy;
    const io = chat.io;
    var scratch = std.heap.ArenaAllocator.init(chat.allocator);
    defer scratch.deinit();
    const arena = scratch.allocator();
    const input: @import("../core/context/builder.zig").Input = .{
        .prefix = prefix,
        .prompt = prompt,
        .check = policy.check,
        .require_repro = policy.require_repro,
    };
    const message = try input.compose(arena);
    const previous_turns = chat.outcomes.items.len;
    const continuing = mode == .continuation or mode == .handoff;
    if (continuing) {
        const last = chat.outcomes.last() orelse return error.NothingToContinue;
        if (!last.resumable()) return error.NothingToContinue;
        if (last.verification != null and policy.check == null) return error.MissingResumeCheck;
        if (mode != .handoff) {
            const first = try context.preview(chat.history.items, message, chat.config.budget());
            if (first > Chat.Outcome.continuationStart(chat.outcomes.items)) return error.ResumeContextMissing;
        }
    }
    const previous = if (chat.outcomes.last()) |last| last.task else null;
    const limits = task_core.restricted(previous, continuing, policy.task, policy.role_limits);
    const task = try task_core.begin(previous, continuing, limits);
    const skill = try t.skills.render(arena);
    const template = if (chat.sent_requests.items.len == 0) t.template else "";
    const selected = if (t.guidance.len == 0 and template.len == 0) skill else try std.mem.concat(arena, u8, &.{ t.guidance, template, skill });
    if (selected.len != 0 and mode == .continuation) {
        const wire = try std.mem.concat(arena, u8, &.{ selected, message });
        const first = try context.preview(chat.history.items, wire, chat.config.budget());
        if (first > t.taskId(continuing)) return error.ResumeContextMissing;
    }
    const extra = switch (mode) {
        .brief => try (t.session orelse return error.EmptyBrief).brief.render(arena),
        .handoff => try @import("handoff.zig").render(arena, chat),
        else => "",
    };
    const brief = if (selected.len == 0) extra else try std.mem.concat(arena, u8, &.{ extra, selected });
    const model_copy = try chat.allocator.dupe(u8, t.model);
    errdefer chat.allocator.free(model_copy);
    var next: Changes.Tracking = .{ .arena = .init(chat.allocator) };
    defer next.deinit();
    if (!continuing and policy.track_changes and policy.sync_baseline) {
        next.base = try @import("../core/changes.zig").capture(io, next.arena.allocator(), t.project, chat.command_env.system_root);
    }
    const start_time = Io.Timestamp.now(io, .awake);
    var cursor: Cursor = .{
        .io = io,
        .start = start_time,
        .next = chat.history.items.len + 1,
        .request_start = chat.sent_requests.items.len,
    };
    const turn_ms: ?u64 = if (policy.timeout) |secs| @as(u64, secs) * 1000 else null;
    const task_ms = task.remainingMs();
    const timeout_ms: ?i64 = if (turn_ms != null and task_ms != null)
        @intCast(@min(turn_ms.?, task_ms.?))
    else if (turn_ms) |ms|
        @intCast(ms)
    else if (task_ms) |ms|
        @intCast(ms)
    else
        null;

    chat.task = task;
    chat.task_id = t.taskId(continuing);
    t.permissions.expire(chat.task_id);
    chat.task_request_start = chat.sent_requests.items.len;
    chat.task_operations = 0;
    chat.config.include_usage = policy.usage or policy.turn_output != null or task.limits.output != null;
    chat.continuing = continuing;
    chat.handoff = mode == .handoff;
    chat.task_started = start_time;

    try sink.emit(.{ .start = .{
        .brief_bytes = brief.len,
        .protocol = chat.config.protocol,
        .model = model_copy,
        .context_kib = chat.config.context_kib,
        .max_output_tokens = policy.max_output_tokens,
        .turn_output_tokens = policy.turn_output,
        .check_required = policy.check != null,
        .max_tool_calls = chat.max_tool_calls,
        .max_requests = chat.max_requests,
        .context_tokens = t.capacity,
        .task_limits = task.limits,
        .compact_results = chat.compact_results,
    } });
    if (timeout_ms) |limit| {
        if (cursor.elapsed() >= limit) {
            chat.task = null;
            chat.task_started = null;
            chat.continuing = false;
            chat.handoff = false;
            chat.failure = error.Timeout;
            try emitEnd(chat, &cursor, model_copy, error.Timeout, sink);
            return error.Timeout;
        }
    }
    chat.sendWithBrief(model_copy, message, brief) catch |err| {
        chat.task = null;
        chat.task_started = null;
        chat.continuing = false;
        chat.handoff = false;
        chat.failure = err;
        try emitEnd(chat, &cursor, model_copy, err, sink);
        return err;
    };
    if (!continuing and policy.track_changes and policy.sync_baseline) t.tracking.install(&next, t.session);
    return .{
        .turn = t,
        .model_copy = model_copy,
        .previous_turns = previous_turns,
        .turn_ms = turn_ms,
        .task_ms = task_ms,
        .timeout_ms = timeout_ms,
        .cursor = cursor,
        .last_history_len = chat.history.items.len,
    };
}

/// Blocking turn loop built on top of `Runner` for headless hosts.
pub fn run(t: Turn, prefix: []const u8, prompt: []const u8, mode: Mode, host: Host) !void {
    const chat = t.chat;
    const sink = host.sink();
    var runner = try start(t, prefix, prompt, mode, sink);
    runner.defer_end = true;
    defer runner.deinit();
    errdefer {
        runner.finish(sink) catch {};
    }
    while (true) {
        const status = try runner.poll(sink);
        // A manual prompt can outlive the process. Persist the completed request,
        // but not its unapproved operation, before handing control to the host.
        if (status == .awaiting_checkpoint or status == .awaiting_approval) {
            if (t.session) |s| {
                s.save(chat) catch |err| {
                    runner.failure = err;
                    try runner.finish(sink);
                    break;
                };
                if (runner.timeout_ms) |limit| {
                    if (runner.elapsedMs() >= limit) {
                        _ = try runner.poll(sink);
                        try runner.finish(sink);
                        break;
                    }
                }
            }
        }
        switch (status) {
            .awaiting_checkpoint => runner.checkpointSaved(),
            .awaiting_approval => {
                const approval = runner.pendingApproval() orelse continue;
                const allow = host.approve(host.ctx, chat, approval, runner.deadline()) catch |err| {
                    if (err == error.Timeout) {
                        _ = try runner.poll(sink);
                        try runner.finish(sink);
                        break;
                    }
                    runner.failure = err;
                    try runner.finish(sink);
                    break;
                };
                if (runner.timeout_ms) |limit| {
                    if (runner.elapsedMs() >= limit) {
                        _ = try runner.poll(sink);
                        try runner.finish(sink);
                        break;
                    }
                }
                try runner.decide(approval.round, allow, .manual, sink);
            },
            .running => {
                chat.waitForUpdate(runner.deadline()) catch |err| switch (err) {
                    error.Timeout => {
                        _ = try runner.poll(sink);
                        try runner.finish(sink);
                        break;
                    },
                    else => {
                        runner.failure = err;
                        try runner.finish(sink);
                        break;
                    },
                };
            },
            .finished => break,
        }
    }
    if (t.session) |s| {
        const save_failed = if (runner.failure) |err|
            err == error.SessionConflict or err == error.SessionSaveFailed
        else
            false;
        if (chat.outcomes.items.len > runner.previous_turns and !save_failed) {
            s.save(chat) catch |err| {
                runner.failure = err;
            };
        }
    }
    try runner.flushEnd(sink);
    if (runner.failure) |err| return err;
}

test "runtime turn streams structured events through a mock host without CLI or UI" {
    const fixture = struct {
        fn serve(listener: *Io.net.Server) !void {
            const io = std.testing.io;
            const headers = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n";
            for (0..2) |step| {
                const stream = try listener.accept(io);
                defer stream.close(io);
                var read_buf: [4096]u8 = undefined;
                var reader = stream.reader(io, &read_buf);
                var length: usize = 0;
                while (try reader.interface.takeDelimiter('\n')) |line| {
                    const trimmed = std.mem.trimEnd(u8, line, "\r");
                    if (trimmed.len == 0) break;
                    if (std.ascii.startsWithIgnoreCase(trimmed, "content-length:")) {
                        length = try std.fmt.parseInt(usize, std.mem.trim(u8, trimmed["content-length:".len..], " "), 10);
                    }
                }
                const body = try std.testing.allocator.alloc(u8, length);
                defer std.testing.allocator.free(body);
                try reader.interface.readSliceAll(body);
                var write_buf: [2048]u8 = undefined;
                var writer = stream.writer(io, &write_buf);
                try writer.interface.writeAll(headers);
                if (step == 0) {
                    try writer.interface.writeAll(
                        "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call-1\",\"type\":\"function\",\"function\":{\"name\":\"read_file\",\"arguments\":\"{\\\"path\\\":\\\"note.txt\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}]}\n\n" ++
                            "data: [DONE]\n\n",
                    );
                } else {
                    try std.testing.expect(std.mem.find(u8, body, "RUNTIME-OK") != null);
                    try writer.interface.writeAll(
                        "data: {\"choices\":[{\"delta\":{\"content\":\"已完成\"},\"finish_reason\":\"stop\"}]}\n\n" ++
                            "data: [DONE]\n\n",
                    );
                }
                try writer.interface.flush();
            }
        }
    };
    const MockHost = struct {
        events: std.ArrayList(std.meta.Tag(Event)) = .empty,
        text: std.ArrayList(u8) = .empty,
        final_ok: bool = false,
        reads: usize = 0,
        approvals: usize = 0,
        final_text: []const u8 = "",

        fn onEvent(ctx: *anyopaque, event: Event) !void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            try self.events.append(std.testing.allocator, event);
            switch (event) {
                .text => |t| try self.text.appendSlice(std.testing.allocator, t.delta),
                .end => |e| {
                    self.final_ok = e.ok;
                    self.reads = e.reads;
                    if (e.final_text) |ft| self.final_text = try std.testing.allocator.dupe(u8, ft);
                },
                else => {},
            }
        }

        fn approve(ctx: *anyopaque, _: *Chat, approval: agent.Approval, _: Io.Timeout) !bool {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.approvals += 1;
            return approval.request.kind == .read and std.mem.eql(u8, approval.request.path, "note.txt");
        }
    };

    const io = std.testing.io;
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "note.txt", .data = "RUNTIME-OK" });
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try address.listen(io, .{});
    defer listener.deinit(io);
    var url_buf: [128]u8 = undefined;
    const endpoint = try std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/v1/chat/completions", .{listener.socket.address.getPort()});
    var server_task = try io.concurrent(fixture.serve, .{&listener});
    defer server_task.cancel(io) catch {};

    var chat: Chat = .{
        .allocator = a,
        .io = io,
        .config = .{ .endpoint = endpoint, .key = "", .tool_model = "mock" },
        .enabled = .initOne(.read),
        .project = try a.dupe(u8, root),
    };
    defer chat.deinit();
    var permissions: permissions_core = .{ .allocator = a, .root = root };
    defer permissions.deinit();
    var skills = Skills.init(a, io, root, null);
    defer skills.deinit();
    var tracking: Changes.Tracking = .{ .arena = .init(a) };
    defer tracking.deinit();
    var mock: MockHost = .{};
    defer {
        mock.events.deinit(a);
        mock.text.deinit(a);
        if (mock.final_text.len != 0) a.free(mock.final_text);
    }

    const turn: Turn = .{
        .chat = &chat,
        .policy = .{ .ask = .initOne(.read), .timeout = 10 },
        .project = root,
        .model = "mock",
        .session = null,
        .permissions = &permissions,
        .skills = &skills,
        .guidance = "",
        .service = null,
        .template = "",
        .capacity = null,
        .tracking = &tracking,
    };
    try turn.run("", "读取 note.txt", .normal, .{
        .ctx = &mock,
        .onEvent = MockHost.onEvent,
        .approve = MockHost.approve,
    });
    try server_task.await(io);
    try std.testing.expect(mock.final_ok);
    try std.testing.expectEqual(@as(usize, 1), mock.reads);
    try std.testing.expectEqual(@as(usize, 1), mock.approvals);
    try std.testing.expectEqualStrings("已完成", mock.text.items);
    try std.testing.expectEqualStrings("已完成", mock.final_text);
    try std.testing.expectEqualSlices(std.meta.Tag(Event), &.{
        .start,
        .request,
        .tool_request,
        .decision,
        .tool_result,
        .request,
        .text,
        .end,
    }, mock.events.items);
}

test "non-blocking runner handles manual approval, scoped auto-approval and cancel while waiting" {
    const fixture = struct {
        fn serve(listener: *Io.net.Server, cancel_mode: bool) !void {
            const io = std.testing.io;
            const headers = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n";
            const steps: usize = if (cancel_mode) 1 else 3;
            for (0..steps) |step| {
                const stream = try listener.accept(io);
                defer stream.close(io);
                var read_buf: [4096]u8 = undefined;
                var reader = stream.reader(io, &read_buf);
                var length: usize = 0;
                while (try reader.interface.takeDelimiter('\n')) |line| {
                    const trimmed = std.mem.trimEnd(u8, line, "\r");
                    if (trimmed.len == 0) break;
                    if (std.ascii.startsWithIgnoreCase(trimmed, "content-length:")) {
                        length = try std.fmt.parseInt(usize, std.mem.trim(u8, trimmed["content-length:".len..], " "), 10);
                    }
                }
                const body = try std.testing.allocator.alloc(u8, length);
                defer std.testing.allocator.free(body);
                try reader.interface.readSliceAll(body);
                var write_buf: [2048]u8 = undefined;
                var writer = stream.writer(io, &write_buf);
                try writer.interface.writeAll(headers);
                if (step < 2 and !cancel_mode) {
                    const call_id = if (step == 0) "c1" else "c2";
                    try writer.interface.print(
                        "data: {{\"choices\":[{{\"delta\":{{\"tool_calls\":[{{\"index\":0,\"id\":\"{s}\",\"type\":\"function\",\"function\":{{\"name\":\"read_file\",\"arguments\":\"{{\\\"path\\\":\\\"note.txt\\\"}}\"}}}}]}},\"finish_reason\":\"tool_calls\"}}]}}\n\n" ++
                            "data: [DONE]\n\n",
                        .{call_id},
                    );
                } else if (cancel_mode) {
                    try writer.interface.writeAll(
                        "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"c1\",\"type\":\"function\",\"function\":{\"name\":\"read_file\",\"arguments\":\"{\\\"path\\\":\\\"note.txt\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}]}\n\n" ++
                            "data: [DONE]\n\n",
                    );
                } else {
                    try writer.interface.writeAll(
                        "data: {\"choices\":[{\"delta\":{\"content\":\"OK\"},\"finish_reason\":\"stop\"}]}\n\n" ++
                            "data: [DONE]\n\n",
                    );
                }
                try writer.interface.flush();
            }
        }
    };
    const Recorder = struct {
        saw_end: bool = false,
        ok: bool = false,
        failure: ?anyerror = null,
        sources: std.ArrayList(permissions_core.Source) = .empty,

        fn onEvent(ctx: *anyopaque, event: Event) !void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            switch (event) {
                .decision => |d| try self.sources.append(std.testing.allocator, d.source),
                .end => |e| {
                    self.saw_end = true;
                    self.ok = e.ok;
                    self.failure = e.failure;
                },
                else => {},
            }
        }
    };

    const io = std.testing.io;
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "note.txt", .data = "RUNNER-OK" });
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try address.listen(io, .{});
    defer listener.deinit(io);
    var url_buf: [128]u8 = undefined;
    const endpoint = try std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/v1/chat/completions", .{listener.socket.address.getPort()});

    // Case 1: manual approval on round 1 with task grant -> round 2 auto-approves without awaiting_approval.
    {
        var server_task = try io.concurrent(fixture.serve, .{ &listener, false });
        defer server_task.cancel(io) catch {};
        var chat: Chat = .{
            .allocator = a,
            .io = io,
            .config = .{ .endpoint = endpoint, .key = "", .tool_model = "mock" },
            .enabled = .initOne(.read),
            .project = try a.dupe(u8, root),
        };
        defer chat.deinit();
        var permissions: permissions_core = .{ .allocator = a, .root = root };
        defer permissions.deinit();
        var skills = Skills.init(a, io, root, null);
        defer skills.deinit();
        var tracking: Changes.Tracking = .{ .arena = .init(a) };
        defer tracking.deinit();
        var rec: Recorder = .{};
        defer rec.sources.deinit(a);
        const sink: EventSink = .{ .ctx = &rec, .onEvent = Recorder.onEvent };
        const turn: Turn = .{
            .chat = &chat,
            .policy = .{ .ask = .initOne(.read), .timeout = null },
            .project = root,
            .model = "mock",
            .session = null,
            .permissions = &permissions,
            .skills = &skills,
            .guidance = "",
            .service = null,
            .template = "",
            .capacity = null,
            .tracking = &tracking,
        };
        var runner = try start(turn, "", "读两次", .normal, sink);
        defer runner.deinit();
        var approvals: usize = 0;
        while (true) {
            const st = try runner.poll(sink);
            if (st == .awaiting_approval) {
                const req = runner.pendingApproval().?;
                approvals += 1;
                _ = try permissions.add(.task, chat.task_id, .file, req.request.path);
                try runner.decide(req.round, true, .task, sink);
            } else if (st == .finished) break else {
                try io.sleep(.fromMilliseconds(10), .awake);
            }
        }
        try server_task.await(io);
        try std.testing.expectEqual(@as(usize, 1), approvals);
        try std.testing.expect(rec.saw_end and rec.ok);
        try std.testing.expectEqualSlices(permissions_core.Source, &.{ .task, .task }, rec.sources.items);
    }

    // Case 2: cancel while awaiting approval cleanly finalizes as Canceled.
    {
        var server_task = try io.concurrent(fixture.serve, .{ &listener, true });
        defer server_task.cancel(io) catch {};
        var chat: Chat = .{
            .allocator = a,
            .io = io,
            .config = .{ .endpoint = endpoint, .key = "", .tool_model = "mock" },
            .enabled = .initOne(.read),
            .project = try a.dupe(u8, root),
        };
        defer chat.deinit();
        var permissions: permissions_core = .{ .allocator = a, .root = root };
        defer permissions.deinit();
        var skills = Skills.init(a, io, root, null);
        defer skills.deinit();
        var tracking: Changes.Tracking = .{ .arena = .init(a) };
        defer tracking.deinit();
        var rec: Recorder = .{};
        defer rec.sources.deinit(a);
        const sink: EventSink = .{ .ctx = &rec, .onEvent = Recorder.onEvent };
        const turn: Turn = .{
            .chat = &chat,
            .policy = .{ .ask = .initOne(.read), .timeout = null },
            .project = root,
            .model = "mock",
            .session = null,
            .permissions = &permissions,
            .skills = &skills,
            .guidance = "",
            .service = null,
            .template = "",
            .capacity = null,
            .tracking = &tracking,
        };
        var runner = try start(turn, "", "等待审批", .normal, sink);
        defer runner.deinit();
        while (true) {
            const st = try runner.poll(sink);
            if (st == .awaiting_approval) {
                runner.cancel();
            } else if (st == .finished) break else {
                try io.sleep(.fromMilliseconds(10), .awake);
            }
        }
        try server_task.await(io);
        try std.testing.expect(rec.saw_end and !rec.ok);
        try std.testing.expectEqual(@as(?anyerror, error.Canceled), rec.failure);
    }
}
