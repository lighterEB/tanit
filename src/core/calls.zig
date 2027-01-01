const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Call = struct {
    id: []const u8,
    signature: ?[]const u8 = null,
    signature_scope: ?[32]u8 = null,
    continuation: ?bool = null,
    type: enum { function } = .function,
    function: struct { name: []const u8, arguments: []const u8 },
};

pub const Delta = struct {
    index: usize,
    id: ?[]const u8 = null,
    type: ?[]const u8 = null,
    function: ?struct {
        name: ?[]const u8 = null,
        arguments: ?[]const u8 = null,
    } = null,
};

// Bound a single model response independently of the number of tool rounds.
pub const limit = 16;

// Stream indices may include non-tool outputs. Keep only tool slots, in wire order.
pub const Builder = struct {
    slots: std.ArrayList(Slot) = .empty,
    calls: [limit]Call = undefined,

    pub fn deinit(b: *Builder, a: Allocator) void {
        for (b.slots.items) |*slot| slot.deinit(a);
        b.slots.deinit(a);
    }

    pub fn seen(b: *const Builder) bool {
        return b.slots.items.len != 0;
    }

    pub fn find(b: *Builder, index: usize) ?*Slot {
        for (b.slots.items) |*slot| if (slot.index == index) return slot;
        return null;
    }

    // Slot pointers are valid until the next insertion.
    pub fn start(b: *Builder, a: Allocator, index: usize) !*Slot {
        var pos: usize = 0;
        while (pos < b.slots.items.len and b.slots.items[pos].index < index) pos += 1;
        if (pos < b.slots.items.len and b.slots.items[pos].index == index) return error.InvalidToolCall;
        if (b.slots.items.len >= limit) return error.ToolLimit;
        try b.slots.insert(a, pos, .{ .index = index });
        return &b.slots.items[pos];
    }

    pub fn append(b: *Builder, a: Allocator, delta: Delta) !void {
        const slot = b.find(delta.index) orelse try b.start(a, delta.index);
        try slot.append(a, delta);
    }

    // The returned calls borrow the builder until the agent publishes all pairs.
    pub fn finish(b: *Builder, a: Allocator) ![]const Call {
        if (!b.seen()) return error.IncompleteToolCall;
        for (b.slots.items, 0..) |*slot, i| {
            const call = try slot.finish(a);
            for (b.calls[0..i]) |prev| if (std.mem.eql(u8, prev.id, call.id)) return error.DuplicateCall;
            b.calls[i] = call;
        }
        return b.calls[0..b.slots.items.len];
    }
};

pub const Slot = struct {
    index: usize,
    closed: bool = false,
    args_done: bool = false,
    signature: ?[]const u8 = null,
    signature_scope: ?[32]u8 = null,
    continuation: ?bool = null,
    stream_id: std.ArrayList(u8) = .empty,
    id: std.ArrayList(u8) = .empty,
    name: std.ArrayList(u8) = .empty,
    args: std.ArrayList(u8) = .empty,

    fn deinit(b: *Slot, a: Allocator) void {
        if (b.signature) |v| a.free(v);
        b.stream_id.deinit(a);
        b.id.deinit(a);
        b.name.deinit(a);
        b.args.deinit(a);
    }

    pub fn append(b: *Slot, a: Allocator, delta: Delta) !void {
        if (b.closed or b.args_done or delta.index != b.index) return error.InvalidToolCall;
        if (delta.type) |kind| if (!std.mem.eql(u8, kind, "function")) return error.InvalidToolCall;
        if (delta.id) |id| {
            if (b.id.items.len != 0 and id.len != 0) return error.InvalidToolCall;
            if (id.len > 256 or std.mem.findAny(u8, id, "\r\n\x00") != null) return error.InvalidToolCall;
            try b.id.appendSlice(a, id);
        }
        if (delta.function) |f| {
            if (f.name) |name| {
                if (b.name.items.len + name.len > 64) return error.InvalidToolCall;
                try b.name.appendSlice(a, name);
            }
            if (f.arguments) |args| {
                if (b.args.items.len + args.len > 128 * 1024) return error.InvalidToolCall;
                try b.args.appendSlice(a, args);
            }
        }
    }

    fn finish(b: *const Slot, a: Allocator) !Call {
        if (b.id.items.len == 0 or b.name.items.len == 0) return error.IncompleteToolCall;
        for (b.name.items) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '_' and ch != '-') return error.InvalidToolCall;
        const parsed = std.json.parseFromSlice(std.json.Value, a, b.args.items, .{}) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return error.InvalidToolCall,
        };
        defer parsed.deinit();
        if (parsed.value != .object) return error.InvalidToolCall;
        return .{ .signature = b.signature, .signature_scope = b.signature_scope, .continuation = b.continuation, .id = b.id.items, .function = .{ .name = b.name.items, .arguments = b.args.items } };
    }
};
