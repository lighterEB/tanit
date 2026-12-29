//! Cumulative accounting for one goal and its explicit continuations.
const std = @import("std");
const Sent = @import("context.zig").Sent;
const Task = @This();

pub const Limits = struct {
    requests: ?u32 = null,
    operations: ?u32 = null,
    output: ?u32 = null,
    seconds: ?u32 = null,
};

limits: Limits = .{},
turns: u32 = 0,
input: ?u64 = null,
output: ?u64 = null,
requests: u32 = 0,
operations: u32 = 0,
complete_history: bool = true,
elapsed_ms: ?u64 = null,
cached_input: ?u64 = null,
cache_creation: ?u64 = null,
reasoning: ?u64 = null,

pub fn restricted(previous: ?Task, continuing: bool, requested: Limits, ceiling: Limits) Limits {
    var limits = requested;
    inline for (comptime std.meta.fieldNames(Limits)) |field| {
        if (@field(ceiling, field)) |cap| {
            const prior = if (continuing and previous != null) @field(previous.?.limits, field) else null;
            @field(limits, field) = @min(cap, @field(requested, field) orelse prior orelse cap);
        }
    }
    return limits;
}

pub fn begin(previous: ?Task, continuing: bool, limits: Limits) !Task {
    var t: Task = if (continuing) previous orelse .{
        .complete_history = false,
    } else .{ .input = 0, .output = 0, .elapsed_ms = 0, .cached_input = 0, .cache_creation = 0, .reasoning = 0 };
    inline for (comptime std.meta.fieldNames(Limits)) |field| {
        if (@field(limits, field)) |n| @field(t.limits, field) = n;
    }
    if (!t.complete_history and !std.meta.eql(t.limits, Limits{})) return error.TaskUsageMissing;
    if (t.limits.requests) |limit| if (t.requests >= limit) return error.TaskRequestLimit;
    if (t.limits.seconds != null) {
        if (t.elapsed_ms == null) return error.TaskUsageMissing;
        if (t.remainingMs() == 0) return error.TaskTimeout;
    }
    if (t.limits.output) |limit| {
        if ((t.output orelse return error.TaskUsageMissing) >= limit) return error.TaskOutputLimit;
    }
    t.turns +|= 1;
    return t;
}

pub fn remainingMs(t: Task) ?u64 {
    const seconds = t.limits.seconds orelse return null;
    return @as(u64, seconds) * 1000 -| (t.elapsed_ms orelse return null);
}

pub fn requestCap(t: Task, per_turn: ?usize) ?usize {
    const limit = t.limits.requests orelse return per_turn;
    return @min(per_turn orelse limit, limit -| t.requests);
}

pub fn operationCap(t: Task) ?usize {
    const limit = t.limits.operations orelse return null;
    return limit -| t.operations;
}

pub fn outputCap(t: Task, per_turn: ?u32) ?u32 {
    const limit = t.limits.output orelse return per_turn;
    return @min(per_turn orelse limit, limit -| @as(u32, @intCast(t.output.?)));
}

// Compute from the same pre-turn base for each checkpoint; never add a pair twice.
pub fn snapshot(base: Task, requests: []const Sent, operations: usize) Task {
    var t = base;
    t.operations +|= @intCast(operations);
    t.requests +|= @intCast(requests.len);
    for (requests) |request| {
        const usage = request.usage orelse {
            t.input = null;
            t.output = null;
            t.cached_input = null;
            t.cache_creation = null;
            t.reasoning = null;
            break;
        };
        t.input = add(t.input, usage.prompt_tokens);
        t.output = add(t.output, usage.completion_tokens);
        t.cached_input = add(t.cached_input, usage.cached_input_tokens);
        t.cache_creation = add(t.cache_creation, usage.cache_creation_tokens);
        t.reasoning = add(t.reasoning, usage.reasoning_tokens);
    }
    return t;
}

fn add(total: ?u64, delta: ?u64) ?u64 {
    return std.math.add(u64, total orelse return null, delta orelse return null) catch null;
}
