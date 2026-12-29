const std = @import("std");
const Io = std.Io;
const Chat = @import("../core/chat.zig");
const Options = @import("options.zig");
const Output = @import("output.zig");
const Session = @import("session.zig");
const Turn = @This();

chat: *Chat,
opts: *const Options,
model: []const u8,
session: ?*Session,
timeout: Io.Timeout,

pub fn run(t: Turn, prefix: []const u8, prompt: []const u8, with_brief: bool) !void {
    if (!std.unicode.utf8ValidateSlice(prompt) or std.mem.trim(u8, prompt, " \t\r\n").len == 0) {
        return error.EmptyMessage;
    }
    const chat = t.chat;
    const opts = t.opts;
    const io = chat.io;
    var scratch = std.heap.ArenaAllocator.init(chat.allocator);
    defer scratch.deinit();
    const arena = scratch.allocator();
    const message = if (opts.check) |check|
        try arena.print("{s}{s}\n\n完成前请在最后一次修改后使用 run_command 执行以下确切命令并确认成功：\n{s}", .{
            prefix, prompt, check,
        })
    else if (prefix.len == 0)
        prompt
    else
        try std.mem.concat(arena, u8, &.{ prefix, prompt });
    const previous_turns = chat.outcomes.items.len;
    var out: Output = .{
        .io = io,
        .start = .now(io, .awake),
        .buffer = .init(chat.allocator),
        .next = chat.history.items.len + 1,
        .request_start = chat.sent_requests.items.len,
        .mode = if (opts.jsonl) .jsonl else if (opts.json) .json else .plain,
    };
    defer out.buffer.deinit();
    const brief = if (with_brief) try (t.session orelse return error.EmptyBrief).brief.render(arena) else "";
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
        .compact_results = chat.compact_results,
    });
    var failure: ?anyerror = t.drive(&out, message, t.timeout.toDeadline(io), brief) catch |err| blk: {
        try chat.finish();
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
            try Io.File.stderr().writeStreamingAll(io, try arena.print("HTTP {d}\n", .{chat.http_status}));
        }
        return err;
    }
}

fn drive(t: Turn, out: *Output, prompt: []const u8, deadline: Io.Timeout, brief: []const u8) !?anyerror {
    const chat = t.chat;
    const opts = t.opts;
    const timeout_ms = @as(i64, opts.timeout) * 1000;
    try chat.sendWithBrief(t.model, prompt, brief);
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
                .tool = approval.request.kind,
            });
            const allow = if (opts.ask != null)
                try @import("approval.zig").confirm(chat, approval, deadline)
            else
                approval.round == 1 and approval.request.kind == .read and opts.read != null and
                    std.mem.eql(u8, approval.request.path, opts.read.?);
            if (out.elapsed() >= timeout_ms) return error.Timeout;
            try out.event(.{
                .type = "decision",
                .round = out.round,
                .operation = approval.round,
                .id = approval.id,
                .approved = allow,
            });
            chat.decide(approval.round, allow);
        }
    }
    return chat.failure;
}
