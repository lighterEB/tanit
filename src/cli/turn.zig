const std = @import("std");
const Io = std.Io;
const Chat = @import("../core/chat.zig");
const Options = @import("options.zig");
const Output = @import("output.zig");
const Session = @import("session.zig");
const Turn = @This();

chat: *Chat,
opts: *const Options,
project: []const u8,
model: []const u8,
session: ?*Session,
permissions: *@import("../core/permissions.zig"),
skills: *@import("skills.zig"),
guidance: []const u8,
service: ?@import("../core/mcp.zig").Config,
environ: *const std.process.Environ.Map,
template: []const u8,
capacity: ?u32,
tracking: *@import("tracking.zig"),

pub fn taskId(t: Turn, continuing: bool) usize {
    return if (continuing) Chat.Outcome.continuationStart(t.chat.outcomes.items) else t.chat.history.items.len;
}

pub const Mode = enum { normal, brief, continuation, handoff };

pub fn run(t: Turn, prefix: []const u8, prompt: []const u8, mode: Mode) !void {
    const chat = t.chat;
    const opts = t.opts;
    const io = chat.io;
    var scratch = std.heap.ArenaAllocator.init(chat.allocator);
    defer scratch.deinit();
    const arena = scratch.allocator();
    const input: @import("../core/context/builder.zig").Input = .{
        .prefix = prefix,
        .prompt = prompt,
        .check = opts.check,
        .require_repro = opts.require_repro,
    };
    const message = try input.compose(arena);
    const previous_turns = chat.outcomes.items.len;
    const continuing = mode == .continuation or mode == .handoff;
    if (continuing) {
        const last = chat.outcomes.last() orelse return error.NothingToContinue;
        if (!last.resumable()) return error.NothingToContinue;
        if (last.verification != null and opts.check == null) return error.MissingResumeCheck;
        if (mode != .handoff) {
            const first = try @import("../core/context.zig").preview(chat.history.items, message, chat.config.budget());
            if (first > Chat.Outcome.continuationStart(chat.outcomes.items)) return error.ResumeContextMissing;
        }
    }
    const previous = if (chat.outcomes.last()) |last| last.task else null;
    const limits = @import("../core/task.zig").restricted(previous, continuing, opts.task, opts.role_limits);
    const task = try @import("../core/task.zig").begin(previous, continuing, limits);
    chat.task = task;
    chat.task_id = t.taskId(continuing);
    t.permissions.expire(chat.task_id);
    defer if (chat.outcomes.items.len > previous_turns) {
        t.skills.clear();
        const outcome = chat.outcomes.last().?;
        if (!outcome.resumable() or (outcome.kind == .stopped and outcome.pause == null)) t.permissions.expire(null);
    };
    chat.task_request_start = chat.sent_requests.items.len;
    chat.task_operations = 0;
    chat.config.include_usage = opts.usage or opts.turn_output != null or task.limits.output != null;
    chat.continuing = continuing;
    chat.handoff = mode == .handoff;
    defer {
        chat.task = null;
        chat.task_started = null;
        chat.continuing = false;
        chat.handoff = false;
    }
    var out: Output = .{
        .io = io,
        .start = .now(io, .awake),
        .buffer = .init(chat.allocator),
        .next = chat.history.items.len + 1,
        .request_start = chat.sent_requests.items.len,
        .mode = if (opts.jsonl) .jsonl else if (opts.json) .json else .plain,
    };
    defer out.buffer.deinit();
    chat.task_started = out.start;
    const skill = try t.skills.render(arena);
    const template = if (chat.sent_requests.items.len == 0) t.template else "";
    const selected = if (t.guidance.len == 0 and template.len == 0) skill else try std.mem.concat(arena, u8, &.{ t.guidance, template, skill });
    if (selected.len != 0 and mode == .continuation) {
        const wire = try std.mem.concat(arena, u8, &.{ selected, message });
        const first = try @import("../core/context.zig").preview(chat.history.items, wire, chat.config.budget());
        if (first > chat.task_id) return error.ResumeContextMissing;
    }
    const extra = switch (mode) {
        .brief => try (t.session orelse return error.EmptyBrief).brief.render(arena),
        .handoff => try @import("handoff.zig").render(arena, chat),
        else => "",
    };
    const brief = if (selected.len == 0) extra else try std.mem.concat(arena, u8, &.{ extra, selected });
    try out.event(.{
        .type = "start",
        .brief_bytes = brief.len,
        .protocol = chat.config.protocol,
        .model = t.model,
        .context_kib = chat.config.context_kib,
        .max_output_tokens = opts.max_output_tokens,
        .turn_output_tokens = opts.turn_output,
        .check_required = opts.check != null,
        .max_tool_calls = chat.max_tool_calls,
        .max_requests = opts.max_requests,
        .context_tokens = t.capacity,
        .task_limits = task.limits,
        .compact_results = chat.compact_results,
    });
    const turn_ms = @as(u64, opts.timeout) * 1000;
    const task_ms = task.remainingMs();
    const timeout_ms: i64 = @intCast(@min(task_ms orelse turn_ms, turn_ms));
    var failure: ?anyerror = t.drive(&out, message, timeout_ms, brief) catch |err| blk: {
        if (err == error.Timeout) {
            out.timeout_phase = chat.timeoutPhase();
            chat.cancel();
            // Emit the phase before joining: cleanup itself may be delayed.
            @import("workflow.zig").timeout(io, out.timeout_phase.?) catch |write_err| {
                try chat.finish();
                return write_err;
            };
        }
        try chat.finish();
        if (err == error.Timeout and chat.outcomes.items.len > previous_turns) {
            const reason = if (task_ms != null and task_ms.? <= turn_ms) error.TaskTimeout else error.Timeout;
            chat.outcomes.lastPtr().?.* = Chat.Outcome.capture(chat, reason);
            break :blk reason;
        }
        break :blk err;
    };
    if (t.session) |s| {
        const save_failed = if (failure) |err|
            err == error.SessionConflict or err == error.SessionSaveFailed
        else
            false;
        if (chat.outcomes.items.len > previous_turns and !save_failed) {
            s.save(chat) catch |err| {
                failure = err;
            };
        }
    }
    if (chat.expected_tool) |signature| {
        try out.event(.{ .type = "invalid_arguments", .expected = signature });
        try Io.File.stderr().writeStreamingAll(io, try arena.print("工具参数应为：{s}\n", .{signature}));
    }
    try out.finish(chat, t.model, failure);
    if (failure) |err| {
        if (chat.http_status != 0) {
            const help: []const u8 = switch (@import("../core/provider.zig").httpFailure(chat.http_status)) {
                .rate_limit => "请求受到限流，请稍后再试。",
                .unavailable => "模型服务暂时不可用，请稍后再试。",
                .auth => "请检查凭据和模型访问权限。",
                .other => "请检查服务地址和请求参数。",
            };
            try Io.File.stderr().writeStreamingAll(io, try arena.print("HTTP {d} · {s}\n", .{ chat.http_status, help }));
        }
        return err;
    }
}

fn drive(t: Turn, out: *Output, prompt: []const u8, timeout_ms: i64, brief: []const u8) !?anyerror {
    const chat = t.chat;
    const opts = t.opts;
    const deadline: Io.Timeout = .{ .deadline = .{
        .clock = .awake,
        .raw = out.start.addDuration(.fromMilliseconds(timeout_ms)),
    } };
    var next: @import("tracking.zig") = .{ .arena = .init(chat.allocator) };
    defer next.deinit();
    if (!chat.continuing and opts.track_changes) {
        next.base = try @import("../core/changes.zig").capture(chat.io, next.arena.allocator(), t.project, chat.command_env.system_root);
    }
    if (out.elapsed() >= timeout_ms) return error.Timeout;
    try chat.sendWithBrief(t.model, prompt, brief);
    if (!chat.continuing) t.tracking.install(&next, t.session);
    while (chat.job != null) {
        if (out.elapsed() >= timeout_ms) return error.Timeout;
        const before = chat.history.items.len;
        try chat.waitForUpdate(deadline);
        if (t.session) |s| {
            if (chat.job != null and chat.history.items.len > before) {
                try s.save(chat);
                if (out.elapsed() >= timeout_ms) return error.Timeout;
                chat.checkpointSaved();
            }
        }
        try out.drain(chat);
        if (chat.approval) |approval| {
            try out.event(.{
                .type = "tool_request",
                .round = out.round,
                .operation = approval.round,
                .id = approval.id,
                .tool = if (approval.request.external != null) "mcp" else @tagName(approval.request.kind),
            });
            const source: @import("../core/permissions.zig").Source = if (opts.ask != null or t.service != null)
                t.permissions.match(t.project, chat.task_id, approval.request, opts.check) orelse .manual
            else
                .once;
            const allow = if (opts.ask != null or t.service != null)
                source != .manual or try @import("approval.zig").confirm(chat, approval, deadline)
            else
                approval.round == 1 and approval.request.kind == .read and opts.read != null and
                    std.mem.eql(u8, approval.request.path, opts.read.?);
            chat.task_operations = approval.round;
            if (out.elapsed() >= timeout_ms) return error.Timeout;
            try out.event(.{
                .type = "decision",
                .round = out.round,
                .operation = approval.round,
                .id = approval.id,
                .approved = allow,
                .source = source,
            });
            chat.decide(approval.round, allow);
        }
    }
    return chat.failure;
}
