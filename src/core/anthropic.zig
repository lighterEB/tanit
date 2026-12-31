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
// Some gateways start text before closing a thinking block. Track active
// indices separately; never retain thinking or signature payloads.
next_index: usize = 0,
text_index: ?usize = null,
other_index: ?usize = null,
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
        // Initial output counts are provisional. Never spend a turn budget against them.
        if (e.message) |msg| if (msg.usage) |u| {
            var input = u;
            input.output_tokens = null;
            input.total_tokens = null;
            input.report(&s.usage, sink);
        };
    } else if (eq(e.type, "content_block_start")) {
        const index = e.index orelse return error.InvalidStream;
        if (s.finished or index != s.next_index) return error.InvalidStream;
        s.next_index += 1;
        const block = e.content_block orelse return error.InvalidStream;
        if (eq(block.type, "tool_use")) {
            if (block.id == null or block.name == null) return error.InvalidToolCall;
            const slot = try b.start(a, index);
            try slot.append(a, .{ .index = index, .id = block.id, .function = .{ .name = block.name } });
            if (block.input) |input| {
                if (input != .object) return error.InvalidToolCall;
                if (input.object.count() != 0) {
                    const args = try std.json.Stringify.valueAlloc(a, input, .{});
                    defer a.free(args);
                    try slot.append(a, .{ .index = index, .function = .{ .arguments = args } });
                }
            }
        } else if (eq(block.type, "text")) {
            if (s.text_index != null) return error.InvalidStream;
            s.text_index = index;
            try s.append(block.text orelse "", sink);
        } else {
            if (s.other_index != null) return error.InvalidStream;
            s.other_index = index;
        }
    } else if (eq(e.type, "content_block_delta")) {
        const index = e.index orelse return error.InvalidStream;
        const active = b.find(index);
        if (s.text_index != index and s.other_index != index and (active == null or active.?.closed)) return error.InvalidStream;
        const d = e.delta orelse return error.InvalidStream;
        if (eq(d.type, "input_json_delta")) {
            const slot = active orelse return error.InvalidToolCall;
            try slot.append(a, .{ .index = index, .function = .{ .arguments = d.partial_json orelse return error.InvalidStream } });
        } else if (eq(d.type, "text_delta")) {
            if (s.text_index != index) return error.InvalidStream;
            try s.append(d.text orelse return error.InvalidStream, sink);
        }
    } else if (eq(e.type, "content_block_stop")) {
        const index = e.index orelse return error.InvalidStream;
        if (s.text_index == index) {
            s.text_index = null;
        } else if (b.find(index)) |slot| {
            if (slot.closed) return error.InvalidStream;
            if (slot.args.items.len == 0) try slot.append(a, .{ .index = index, .function = .{ .arguments = "{}" } });
            slot.closed = true;
        } else if (s.other_index == index) {
            s.other_index = null;
        } else return error.InvalidStream;
    } else if (eq(e.type, "message_delta")) {
        if (e.usage) |u| u.report(&s.usage, sink);
        const d = e.delta orelse return error.InvalidStream;
        const reason = d.stop_reason orelse return false;
        if (eq(reason, "max_tokens") or eq(reason, "model_context_window_exceeded")) return error.Truncated;
        if (s.finished or s.text_index != null or s.other_index != null) return error.InvalidStream;
        for (b.slots.items) |slot| if (!slot.closed) return error.InvalidStream;
        if (eq(reason, "tool_use") != b.seen()) return error.IncompleteToolCall;
        if (!b.seen() and !eq(reason, "end_turn") and !eq(reason, "stop_sequence")) return error.UnsupportedFinish;
        s.finished = true;
    } else if (eq(e.type, "message_stop")) {
        if (!s.finished) return error.InvalidStream;
        return true;
    }
    return false;
}
