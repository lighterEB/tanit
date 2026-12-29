//! Plain, JSON and JSONL presentation adapter for runtime turn events.
const std = @import("std");
const provider = @import("../core/provider.zig");
const Runtime = @import("../runtime/turn.zig");
const Output = @This();

pub const Mode = enum { plain, json, jsonl };

io: std.Io,
mode: Mode,
buffer: std.Io.Writer.Allocating,

fn writeJsonLine(out: *Output, value: anytype) !void {
    out.buffer.clearRetainingCapacity();
    try std.json.Stringify.value(value, .{}, &out.buffer.writer);
    try out.buffer.writer.writeByte('\n');
    try std.Io.File.stdout().writeStreamingAll(out.io, out.buffer.written());
}

fn event(out: *Output, value: anytype) !void {
    if (out.mode != .jsonl) return;
    try out.writeJsonLine(value);
}

pub fn handle(out: *Output, ev: Runtime.Event) !void {
    switch (ev) {
        .start => |s| try out.event(.{
            .type = "start",
            .brief_bytes = s.brief_bytes,
            .protocol = s.protocol,
            .model = s.model,
            .context_kib = s.context_kib,
            .max_output_tokens = s.max_output_tokens,
            .turn_output_tokens = s.turn_output_tokens,
            .check_required = s.check_required,
            .max_tool_calls = s.max_tool_calls,
            .max_requests = s.max_requests,
            .context_tokens = s.context_tokens,
            .task_limits = s.task_limits,
            .compact_results = s.compact_results,
        }),
        .request => |r| try out.event(.{
            .type = "request",
            .round = r.round,
            .first = r.first,
            .end = r.end,
            .body_bytes = r.body_bytes,
            .tools = r.tools,
            .compacted_results = r.compacted_results,
        }),
        .text => |t| switch (out.mode) {
            .plain => try std.Io.File.stdout().writeStreamingAll(out.io, t.delta),
            .jsonl => try out.event(.{ .type = "text", .round = t.round, .text = t.delta }),
            .json => {},
        },
        .tool_request => |r| try out.event(.{
            .type = "tool_request",
            .round = r.round,
            .operation = r.operation,
            .id = r.id,
            .tool = r.tool,
        }),
        .decision => |d| try out.event(.{
            .type = "decision",
            .round = d.round,
            .operation = d.operation,
            .id = d.id,
            .approved = d.approved,
            .source = d.source,
        }),
        .tool_result => |r| try out.event(.{
            .type = "tool_result",
            .round = r.round,
            .id = r.id,
            .status = r.status,
            .bytes = r.bytes,
        }),
        .invalid_arguments => |signature| {
            try out.event(.{ .type = "invalid_arguments", .expected = signature });
            var buf: [512]u8 = undefined;
            const line = std.fmt.bufPrint(&buf, "工具参数应为：{s}\n", .{signature}) catch blk: {
                try std.Io.File.stderr().writeStreamingAll(out.io, "工具参数应为：");
                try std.Io.File.stderr().writeStreamingAll(out.io, signature);
                break :blk "\n";
            };
            try std.Io.File.stderr().writeStreamingAll(out.io, line);
        },
        .timeout_phase => |phase| try @import("workflow.zig").timeout(out.io, phase),
        .end => |e| try out.finish(e),
    }
}

fn finish(out: *Output, e: Runtime.End) !void {
    if (out.mode == .jsonl) {
        try out.event(.{
            .type = "end",
            .ok = e.ok,
            .code = if (e.failure) |err| @errorName(err) else null,
            .timeout_phase = e.timeout_phase,
            .http_status = e.http_status,
            .http_failure = if (e.http_status) |code| provider.httpFailure(code) else null,
            .task = e.task,
            .requests = e.requests,
            .reads = e.reads,
            .tool_failures = e.tool_failures,
            .verification = e.verification,
            .first_text_ms = e.first_text_ms,
            .elapsed_ms = e.elapsed_ms,
            .usage = e.usage,
        });
    } else if (e.ok) {
        if (out.mode == .plain) {
            try std.Io.File.stdout().writeStreamingAll(out.io, "\n");
        } else {
            try out.writeJsonLine(.{
                .text = e.final_text.?,
                .task = e.task,
                .protocol = e.protocol,
                .model = e.model,
                .requests = e.requests,
                .reads = e.reads,
                .tool_failures = e.tool_failures,
                .verification = e.verification,
                .first_text_ms = e.first_text_ms,
                .elapsed_ms = e.elapsed_ms,
                .usage = e.usage,
            });
        }
    }
    if (!e.ok and e.http_status != null) {
        const code = e.http_status.?;
        const help: []const u8 = switch (provider.httpFailure(code)) {
            .rate_limit => "请求受到限流，请稍后再试。",
            .unavailable => "模型服务暂时不可用，请稍后再试。",
            .auth => "请检查凭据和模型访问权限。",
            .other => "请检查服务地址和请求参数。",
        };
        var buf: [256]u8 = undefined;
        try std.Io.File.stderr().writeStreamingAll(out.io, try std.fmt.bufPrint(&buf, "HTTP {d} · {s}\n", .{ code, help }));
    }
}
