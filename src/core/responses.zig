const std = @import("std");
const Tokens = @import("native.zig").Tokens;
const Slot = @import("calls.zig").Slot;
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
    content: ?[]const struct { annotations: ?[]const struct { url: ?Str = null } = null } = null,
};

pub const Event = struct {
    type: Str,
    annotation: ?struct { url: ?Str = null } = null,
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
fn eq(left: ?Str, right: Str) bool {
    return std.mem.eql(u8, left orelse return false, right);
}

// The stream item ID groups fragments; only call_id belongs in the transcript.
fn check(a: Allocator, batch: *Builder, slot: *Slot, id: ?Str) !void {
    const value = id orelse return;
    if (value.len == 0 or value.len > 256) return error.InvalidToolCall;
    if (slot.stream_id.items.len != 0) {
        if (!eq(value, slot.stream_id.items)) return error.InvalidToolCall;
        return;
    }
    for (batch.slots.items) |other| if (eq(value, other.stream_id.items)) return error.InvalidToolCall;
    try slot.stream_id.appendSlice(a, value);
}

fn completeArgs(a: Allocator, slot: *Slot, args: Str) !void {
    if (slot.args.items.len == 0 and !slot.args_done) {
        try slot.append(a, .{ .index = slot.index, .function = .{ .arguments = args } });
    } else if (!eq(args, slot.args.items)) return error.InvalidToolCall;
    slot.args_done = true;
}

fn item(a: Allocator, batch: *Builder, i: ?usize, it: Item, done: bool, snapshot: bool) !void {
    if (!eq(it.type, "function_call")) {
        if (i) |index| if (batch.find(index) != null) return error.InvalidToolCall;
        return;
    }
    const index = i orelse return error.InvalidToolCall;
    if (done and it.status != null and !eq(it.status, "completed")) return error.IncompleteToolCall;
    const slot = if (batch.find(index)) |existing| blk: {
        if (!done or (existing.closed and !snapshot)) return error.InvalidToolCall;
        if (!eq(it.call_id, existing.id.items) or !eq(it.name, existing.name.items)) return error.InvalidToolCall;
        break :blk existing;
    } else blk: {
        const created = try batch.start(a, index);
        try created.append(a, .{ .index = index, .id = it.call_id, .function = .{ .name = it.name } });
        break :blk created;
    };
    try check(a, batch, slot, it.id);
    if (done) {
        try completeArgs(a, slot, it.arguments orelse return error.IncompleteToolCall);
        slot.closed = true;
    } else if (it.arguments) |args| try slot.append(a, .{ .index = index, .function = .{ .arguments = args } });
}

pub fn accept(s: *@This(), a: Allocator, e: Event, sink: anytype) !bool {
    const b = &sink.builder;
    if (@hasDecl(@TypeOf(sink.*), "cite")) {
        if (eq(e.type, "response.output_text.annotation.added")) if (e.annotation) |ann| if (ann.url) |url| try sink.cite(url);
        if (eq(e.type, "response.web_search_call.completed")) sink.searched = true;
        if (e.item) |it| if (eq(it.type, "web_search_call") and eq(it.status, "completed")) {
            sink.searched = true;
        };
        if (e.response) |r| if (r.output) |output| for (output) |it| {
            if (eq(it.type, "web_search_call") and eq(it.status, "completed")) sink.searched = true;
            if (it.content) |blocks| for (blocks) |block| {
                if (block.annotations) |annotations| for (annotations) |ann| if (ann.url) |url| try sink.cite(url);
            };
        };
    }
    if (e.response) |r| {
        var usage: @import("provider.zig").Usage = .{};
        if (r.usage) |u| u.report(&usage, sink);
        if (r.@"error" != null or eq(r.status, "failed")) return error.ProviderError;
        if (eq(r.status, "incomplete")) return error.Truncated;
    }
    if (eq(e.type, "error") or eq(e.type, "response.failed")) return error.ProviderError;
    if (eq(e.type, "response.incomplete")) return error.Truncated;
    if (eq(e.type, "response.reasoning_summary_text.delta")) {
        if (@hasDecl(@TypeOf(sink.*), "appendSummary")) try sink.appendSummary(e.delta orelse return error.InvalidStream);
        return false;
    }
    if (eq(e.type, "response.output_text.delta") or eq(e.type, "response.refusal.delta")) {
        const text = e.delta orelse return error.InvalidStream;
        if (text.len != 0) {
            try sink.append(text);
            s.received = true;
        }
    } else if (eq(e.type, "response.output_item.added") or eq(e.type, "response.output_item.done")) {
        try item(a, b, e.output_index, e.item orelse return error.InvalidStream, eq(e.type, "response.output_item.done"), false);
    } else if (eq(e.type, "response.function_call_arguments.delta") or eq(e.type, "response.function_call_arguments.done")) {
        const slot = b.find(e.output_index orelse return error.InvalidToolCall) orelse return error.InvalidToolCall;
        try check(a, b, slot, e.item_id);
        if (slot.args_done or (e.name != null and !eq(e.name, slot.name.items))) return error.InvalidToolCall;
        if (eq(e.type, "response.function_call_arguments.delta")) {
            try slot.append(a, .{ .index = slot.index, .function = .{ .arguments = e.delta orelse return error.InvalidStream } });
        } else try completeArgs(a, slot, e.arguments orelse return error.IncompleteToolCall);
    } else if (eq(e.type, "response.completed")) {
        const r = e.response orelse return error.InvalidStream;
        if (r.status != null and !eq(r.status, "completed")) return error.UnsupportedFinish;
        if (r.output) |items| {
            for (items, 0..) |it, i| try item(a, b, i, it, true, true);
            for (b.slots.items) |slot| if (slot.index >= items.len) return error.IncompleteToolCall;
        }
        for (b.slots.items) |slot| if (!slot.args_done) return error.IncompleteToolCall;
        return true;
    }
    return false;
}
