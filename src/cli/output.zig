const std = @import("std");
const Chat = @import("../core/chat.zig");
const provider = @import("../core/provider.zig");
const tools = @import("../core/tools.zig");
const Output = @This();

io: std.Io,
start: std.Io.Timestamp,
mode: enum { plain, json, jsonl },
buffer: std.Io.Writer.Allocating,
next: usize,
request_start: usize,
round: usize = 0,
written: usize = 0,
first_ms: ?i64 = null,
timeout_phase: ?[]const u8 = null,

pub fn elapsed(out: *Output) i64 {
    return out.start.durationTo(.now(out.io, .awake)).toMilliseconds();
}

pub fn event(out: *Output, value: anytype) !void {
    if (out.mode != .jsonl) return;
    out.buffer.clearRetainingCapacity();
    try std.json.Stringify.value(value, .{}, &out.buffer.writer);
    try out.buffer.writer.writeByte('\n');
    try std.Io.File.stdout().writeStreamingAll(out.io, out.buffer.written());
}

fn text(out: *Output, content: []const u8) !void {
    if (content.len <= out.written) return;
    if (out.first_ms == null) out.first_ms = out.elapsed();
    const delta = content[out.written..];
    switch (out.mode) {
        .plain => try std.Io.File.stdout().writeStreamingAll(out.io, delta),
        .jsonl => try out.event(.{ .type = "text", .round = out.round, .text = delta }),
        .json => {},
    }
    out.written = content.len;
}

// A single wakeup can carry a tool pair, the next POST and its first text.
pub fn drain(out: *Output, chat: *Chat) !void {
    const requests = chat.sent_requests.items[out.request_start..];
    while (true) {
        if (out.round < requests.len and requests[out.round].end == out.next) {
            const r = requests[out.round];
            out.round += 1;
            try out.event(.{
                .type = "request",
                .round = out.round,
                .first = r.first,
                .end = r.end,
                .body_bytes = r.body_bytes,
                .tools = r.tools,
                .compacted_results = r.compacted_results orelse 0,
            });
        }
        if (out.next == chat.history.items.len) break;
        const m = chat.history.items[out.next];
        if (m.role == .assistant) {
            try out.text(m.content);
            out.written = 0;
        } else if (m.role == .tool and out.mode == .jsonl) {
            const result = try std.json.parseFromSlice(tools.Result, chat.allocator, m.content, .{});
            defer result.deinit();
            try out.event(.{
                .type = "tool_result",
                .round = out.round,
                .id = m.tool_call_id.?,
                .status = result.value.status,
                .bytes = result.value.text.len,
            });
        }
        out.next += 1;
    }
    try out.text(chat.reply.items);
}

pub fn finish(out: *Output, chat: *Chat, model: []const u8, failure: ?anyerror) !void {
    const requests = chat.sent_requests.items[out.request_start..];
    var usage: [@import("../core/agent.zig").hard_max_calls + 1]?provider.Usage = undefined;
    for (requests, 0..) |request, i| usage[i] = request.usage;
    const status: ?u16 = if (chat.http_status != 0) chat.http_status else null;
    if (out.mode == .jsonl) {
        try out.event(.{
            .type = "end",
            .ok = failure == null,
            .code = if (failure) |err| @errorName(err) else null,
            .timeout_phase = out.timeout_phase,
            .http_status = status,
            .http_failure = if (status) |code| provider.httpFailure(code) else null,
            .task = if (chat.history.items.len >= out.next and chat.outcomes.last() != null)
                chat.outcomes.last().?.task
            else
                null,
            .requests = requests.len,
            .reads = chat.files_read,
            .tool_failures = chat.tool_failures,
            .verification = chat.verification,
            .first_text_ms = out.first_ms,
            .elapsed_ms = out.elapsed(),
            .usage = usage[0..requests.len],
        });
    } else if (failure == null) {
        if (out.mode == .plain) return std.Io.File.stdout().writeStreamingAll(out.io, "\n");
        const last = chat.history.last().?;
        try std.json.Stringify.value(.{
            .text = last.content,
            .task = chat.outcomes.last().?.task,
            .protocol = chat.config.protocol,
            .model = model,
            .requests = requests.len,
            .reads = chat.files_read,
            .tool_failures = chat.tool_failures,
            .verification = chat.verification,
            .first_text_ms = out.first_ms,
            .elapsed_ms = out.elapsed(),
            .usage = usage[0..requests.len],
        }, .{}, &out.buffer.writer);
        try out.buffer.writer.writeByte('\n');
        try std.Io.File.stdout().writeStreamingAll(out.io, out.buffer.written());
    }
}
