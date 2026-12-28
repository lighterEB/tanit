const std = @import("std");
const Tokens = @import("native.zig").Tokens;
const Str = []const u8;

pub const Event = struct {
    type: Str,
    message: ?struct { usage: ?Tokens = null } = null,
    usage: ?Tokens = null,
    index: ?usize = null,
    content_block: ?struct {
        type: Str,
        text: ?Str = null,
        id: ?Str = null,
        name: ?Str = null,
        input: ?std.json.Value = null,
    } = null,
    delta: ?struct {
        type: ?Str = null,
        text: ?Str = null,
        partial_json: ?Str = null,
        stop_reason: ?Str = null,
    } = null,
};

usage: @import("provider.zig").Usage = .{},
received: bool = false,
index: usize = 0,
block: enum { none, text, tool, other } = .none,
finished: bool = false,

fn eq(left: ?Str, right: Str) bool {
    return std.mem.eql(u8, left orelse return false, right);
}

fn append(s: *@This(), text: Str, sink: anytype) !void {
    if (text.len == 0) return;
    try sink.append(text);
    s.received = true;
}

pub fn accept(s: *@This(), a: std.mem.Allocator, e: Event, sink: anytype) !bool {
    const b = &sink.builder;
    if (eq(e.type, "error")) return error.ProviderError;
    if (eq(e.type, "message_start")) {
        if (e.message) |msg| if (msg.usage) |u| u.report(&s.usage, sink);
    } else if (eq(e.type, "content_block_start")) {
        if (s.finished or e.index != s.index or s.block != .none) return error.InvalidStream;
        const block = e.content_block orelse return error.InvalidStream;
        if (eq(block.type, "tool_use")) {
            if (b.seen) return error.ParallelCalls;
            s.block = .tool;
            try b.append(a, .{ .index = 0, .id = block.id, .function = .{ .name = block.name } });
            if (block.input) |input| {
                if (input != .object) return error.InvalidToolCall;
                if (input.object.count() != 0) {
                    const args = try std.json.Stringify.valueAlloc(a, input, .{});
                    defer a.free(args);
                    try b.append(a, .{ .index = 0, .function = .{ .arguments = args } });
                }
            }
        } else if (eq(block.type, "text")) {
            s.block = .text;
            try s.append(block.text orelse "", sink);
        } else s.block = .other;
    } else if (eq(e.type, "content_block_delta")) {
        if (e.index != s.index or s.block == .none) return error.InvalidStream;
        const d = e.delta orelse return error.InvalidStream;
        if (eq(d.type, "input_json_delta")) {
            if (s.block != .tool) return error.InvalidToolCall;
            try b.append(a, .{ .index = 0, .function = .{ .arguments = d.partial_json orelse return error.InvalidStream } });
        } else if (eq(d.type, "text_delta")) {
            if (s.block != .text) return error.InvalidStream;
            try s.append(d.text orelse return error.InvalidStream, sink);
        }
    } else if (eq(e.type, "content_block_stop")) {
        if (e.index != s.index or s.block == .none) return error.InvalidStream;
        s.index += 1;
        s.block = .none;
    } else if (eq(e.type, "message_delta")) {
        if (e.usage) |u| u.report(&s.usage, sink);
        const d = e.delta orelse return error.InvalidStream;
        const reason = d.stop_reason orelse return false;
        if (eq(reason, "max_tokens") or eq(reason, "model_context_window_exceeded")) return error.Truncated;
        if (s.finished or s.block != .none) return error.InvalidStream;
        if (eq(reason, "tool_use") != b.seen) return error.IncompleteToolCall;
        if (!b.seen and !eq(reason, "end_turn") and !eq(reason, "stop_sequence")) return error.UnsupportedFinish;
        s.finished = true;
    } else if (eq(e.type, "message_stop")) {
        if (!s.finished) return error.InvalidStream;
        return true;
    }
    return false;
}
