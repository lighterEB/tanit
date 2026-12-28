const std = @import("std");
const Tokens = @import("native.zig").Tokens;
const Builder = @import("calls.zig").Builder;
const Allocator = std.mem.Allocator;
const Str = []const u8;

const Item = struct {
    type: Str,
    id: ?Str = null,
    call_id: ?Str = null,
    name: ?Str = null,
    arguments: ?Str = null,
    status: ?Str = null,
};

pub const Event = struct {
    type: Str,
    output_index: ?usize = null,
    item_id: ?Str = null,
    item: ?Item = null,
    delta: ?Str = null,
    arguments: ?Str = null,
    name: ?Str = null,
    response: ?struct {
        status: ?Str = null,
        usage: ?Tokens = null,
        output: ?[]const Item = null,
        @"error": ?std.json.Value = null,
    } = null,
};

received: bool = false,
index: ?usize = null,
item_buf: [256]u8 = undefined,
item_len: usize = 0,
args_done: bool = false,
item_done: bool = false,

fn eq(left: ?Str, right: Str) bool {
    return std.mem.eql(u8, left orelse return false, right);
}

// The stream item ID groups fragments; only call_id belongs in the transcript.
fn check(s: *@This(), index: ?usize, id: ?Str) !void {
    if (index == null or index != s.index) return error.InvalidToolCall;
    if (id) |value| {
        if (value.len == 0 or value.len > s.item_buf.len) return error.InvalidToolCall;
        if (s.item_len != 0 and !eq(value, s.item_buf[0..s.item_len])) return error.InvalidToolCall;
        @memcpy(s.item_buf[0..value.len], value);
        s.item_len = value.len;
    }
}

fn completeArgs(s: *@This(), a: Allocator, b: *Builder, args: Str) !void {
    if (b.args.items.len == 0 and !s.args_done) {
        try b.append(a, .{ .index = 0, .function = .{ .arguments = args } });
    } else if (!eq(args, b.args.items)) return error.InvalidToolCall;
    s.args_done = true;
}

fn item(s: *@This(), a: Allocator, b: *Builder, i: ?usize, it: Item, done: bool) !void {
    if (!eq(it.type, "function_call")) {
        if (s.index != null and s.index == i) return error.InvalidToolCall;
        return;
    }
    if (done and it.status != null and !eq(it.status, "completed")) return error.IncompleteToolCall;
    if (!b.seen) {
        s.index = i;
        try b.append(a, .{ .index = 0, .id = it.call_id, .function = .{ .name = it.name } });
    } else {
        if (!done or i != s.index) return error.ParallelCalls;
        if (!eq(it.call_id, b.id.items) or !eq(it.name, b.name.items)) return error.InvalidToolCall;
    }
    try s.check(i, it.id);
    if (done) {
        try s.completeArgs(a, b, it.arguments orelse return error.IncompleteToolCall);
        s.item_done = true;
    } else if (it.arguments) |args| try b.append(a, .{ .index = 0, .function = .{ .arguments = args } });
}

pub fn accept(s: *@This(), a: Allocator, e: Event, sink: anytype) !bool {
    const b = &sink.builder;
    if (e.response) |r| {
        var usage: @import("provider.zig").Usage = .{};
        if (r.usage) |u| u.report(&usage, sink);
        if (r.@"error" != null or eq(r.status, "failed")) return error.ProviderError;
        if (eq(r.status, "incomplete")) return error.Truncated;
    }
    if (eq(e.type, "error") or eq(e.type, "response.failed")) return error.ProviderError;
    if (eq(e.type, "response.incomplete")) return error.Truncated;
    if (eq(e.type, "response.output_text.delta") or eq(e.type, "response.refusal.delta")) {
        const text = e.delta orelse return error.InvalidStream;
        if (text.len != 0) {
            try sink.append(text);
            s.received = true;
        }
    } else if (eq(e.type, "response.output_item.added") or eq(e.type, "response.output_item.done")) {
        if (s.item_done and e.output_index == s.index) return error.InvalidToolCall;
        try s.item(a, b, e.output_index, e.item orelse return error.InvalidStream, eq(e.type, "response.output_item.done"));
    } else if (eq(e.type, "response.function_call_arguments.delta") or eq(e.type, "response.function_call_arguments.done")) {
        try s.check(e.output_index, e.item_id);
        if (s.args_done or (e.name != null and !eq(e.name, b.name.items))) return error.InvalidToolCall;
        if (eq(e.type, "response.function_call_arguments.delta")) {
            try b.append(a, .{ .index = 0, .function = .{ .arguments = e.delta orelse return error.InvalidStream } });
        } else try s.completeArgs(a, b, e.arguments orelse return error.IncompleteToolCall);
    } else if (eq(e.type, "response.completed")) {
        const r = e.response orelse return error.InvalidStream;
        if (r.status != null and !eq(r.status, "completed")) return error.UnsupportedFinish;
        if (r.output) |items| {
            for (items, 0..) |it, i| try s.item(a, b, i, it, true);
            if (s.index) |i| if (i >= items.len) return error.IncompleteToolCall;
        }
        if (b.seen and !s.args_done) return error.IncompleteToolCall;
        return true;
    }
    return false;
}
