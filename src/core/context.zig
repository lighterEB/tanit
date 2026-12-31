const std = @import("std");
const Message = @import("provider.zig").Message;
const Allocator = std.mem.Allocator;

// A byte bound on encoded messages, not a provider-specific token count.
pub const default_kib = 512;
pub const choices = [_]u16{ 128, default_kib, 2048, 8192 };

pub fn isValidKib(kib: u16) bool {
    return kib >= 32 and kib <= 16384;
}

// Extra bytes for a JSON string: short escapes add one, \u00XX adds five.
const escape_cost = blk: {
    var table: [256]u8 = @splat(0);
    @memset(table[0..32], 5);
    for ("\"\\\x08\x0c\n\r\t") |byte| table[byte] = 1;
    break :blk table;
};

fn size(message: Message) usize {
    // The message window covers text. Image bytes have a separate attachment cap.
    // Invalid UTF-8 serializes as a byte array, not a JSON string.
    if (message.role != .tool and message.tool_calls == null and message.tool_call_id == null and
        std.unicode.utf8ValidateSlice(message.content))
    {
        const envelope = "{\"role\":\"\",\"content\":\"\"}".len + @tagName(message.role).len;
        var bytes = envelope + message.content.len;
        for (message.content) |byte| bytes += escape_cost[byte];
        return bytes;
    }
    var buf: [256]u8 = undefined;
    var count = std.Io.Writer.Discarding.init(&buf);
    std.json.Stringify.value(message, .{ .emit_null_optional_fields = false }, &count.writer) catch unreachable;
    return @intCast(count.fullCount());
}

pub fn fitsUser(text: []const u8, budget: usize) bool {
    return text.len <= budget and size(.{ .role = .user, .content = text }) + 2 <= budget;
}

pub fn preview(messages: []const Message, draft: []const u8, budget: usize) !usize {
    if (draft.len > budget) return error.ContextTooLarge;
    const added = size(.{ .role = .user, .content = draft }) + 1;
    if (added + 1 > budget) return error.ContextTooLarge;
    return first(messages, budget - added) catch messages.len;
}

// Keep a contiguous suffix beginning at a user message. An assistant call
// and its result must never become orphans when pruning an older turn.
pub fn first(messages: []const Message, budget: usize) !usize {
    return (try Window.init(messages, budget)).start;
}

// One append-only transcript per send. After the initial scan only complete
// tool pairs are appended; a previously omitted turn can never fit again.
pub const Window = struct {
    start: usize,
    bytes: usize,
    turn_bytes: usize,
    budget: usize,

    pub fn init(messages: []const Message, budget: usize) !Window {
        var used: usize = 1;
        var index = messages.len;
        var best: ?Window = null;
        while (index > 0) {
            index -= 1;
            const message = messages[index];
            if (message.content.len > budget) break;
            used += size(message) + 1;
            if (used > budget) break;
            if (message.role != .user) continue;
            const turn_bytes = if (best) |later| later.turn_bytes else used;
            best = .{
                .start = index,
                .bytes = used,
                .turn_bytes = turn_bytes,
                .budget = budget,
            };
        }
        return best orelse error.ContextTooLarge;
    }

    pub fn extend(w: *Window, history: []const Message, pair: *const [2]Message) !void {
        var added: usize = 0;
        for (pair) |m| {
            if (m.content.len > w.budget) return error.ContextTooLarge;
            added += size(m) + 1;
        }
        if (w.turn_bytes + added > w.budget) return error.ContextTooLarge;
        w.turn_bytes += added;
        w.bytes += added;
        while (w.bytes > w.budget) {
            while (true) {
                if (w.start + 1 == history.len) return error.ContextTooLarge;
                w.bytes -= size(history[w.start]) + 1;
                w.start += 1;
                if (history[w.start].role == .user) break;
            }
        }
    }
};

const Evidence = @import("context/evidence.zig");

// Rebuild only the current turn after overflow. Reserve all assistant calls
// and small results first, then divide the remaining space among large ones.
pub fn rebalance(a: Allocator, w: *Window, history: []const Message, originals: []const Message, outgoing: []Message) !usize {
    const current = history.len - 1;
    var next = try Window.init(history[current..], w.budget);
    next.start = current;
    const count = originals.len / 2;
    var scratch = std.heap.ArenaAllocator.init(a);
    defer scratch.deinit();
    const temp = scratch.allocator();
    const costs = try temp.alloc(usize, count);
    const evidence = try temp.alloc(?Evidence, count);
    var available = w.budget - next.bytes;
    var references: usize = 0;
    // Start from full evidence on every overflow, not the previous excerpts.
    @memcpy(outgoing, originals);
    var i = count;
    while (i > 0) {
        i -= 1;
        const overhead = size(originals[2 * i]) + 2;
        if (overhead >= available) return error.ContextTooLarge;
        available -= overhead;
        const result = &outgoing[2 * i + 1];
        costs[i] = size(result.*);
        evidence[i] = try Evidence.parse(temp, originals[2 * i], result.*);
        const item = evidence[i] orelse continue;
        if (item.reference(evidence[i + 1 ..])) |content| {
            var marker = result.*;
            marker.content = content;
            const bytes = size(marker);
            if (bytes >= costs[i]) continue;
            if (bytes > available) return error.ContextTooLarge;
            available -= bytes;
            result.* = marker;
            costs[i] = 0;
            references += 1;
        }
    }
    var remaining = count - references;
    while (remaining != 0) {
        const share = available / remaining;
        const before = remaining;
        for (costs) |*cost| {
            if (cost.* == 0 or cost.* > share) continue;
            available -= cost.*;
            cost.* = 0;
            remaining -= 1;
        }
        if (remaining == before) break;
    }
    for (costs, 0..) |cost, index| {
        const pair = outgoing[2 * index ..][0..2];
        if (cost != 0) pair[1] = try fitResult(a, pair[1], available / remaining);
        try next.extend(history, pair);
    }
    w.* = next;
    return references + remaining;
}

const Result = struct { status: []const u8, text: []const u8 };

/// Only the returned content may be arena-owned. The call and ID stay borrowed.
pub fn compactResult(a: Allocator, window: Window, assistant: Message, result: Message) !Message {
    const budget = window.budget -| (window.turn_bytes + size(assistant) + 2);
    return fitResult(a, result, budget);
}

fn fitResult(a: Allocator, result: Message, budget: usize) !Message {
    if (result.content.len <= budget and size(result) <= budget) return result;

    var output = try std.json.parseFromSliceLeaky(Result, a, result.content, .{});
    const text = output.text;
    if (!std.unicode.utf8ValidateSlice(text)) return error.ContextTooLarge;

    // Measure the nested JSON envelopes and marker once, excluding decimal digits.
    const prefix = "\n[已省略 ";
    const suffix = " 字节]\n";
    var copy = result;
    output.text = prefix ++ suffix;
    copy.content = try std.json.Stringify.valueAlloc(a, output, .{});
    var used = size(copy);
    var head: usize = 0;
    var tail = text.len;
    while (head < tail) {
        const from_head = head <= text.len - tail;
        var next = if (from_head) head + 1 else tail - 1;
        while (next < text.len and text[next] & 0xc0 == 0x80) {
            if (from_head) next += 1 else next -= 1;
        }
        const part = if (from_head) text[head..next] else text[next..tail];
        // Inner escapes are escaped again in the outer message string.
        used += switch (escape_cost[part[0]]) {
            1 => if (part[0] == '"' or part[0] == '\\') @as(usize, 4) else 3,
            5 => @as(usize, 7),
            else => part.len,
        };
        const omitted = tail - head - part.len;
        if (omitted == 0 or used + std.math.log10_int(omitted) + 1 > budget) break;
        if (from_head) head = next else tail = next;
    }
    if (head == 0 or tail == text.len) return error.ContextTooLarge;
    output.text = try a.print("{s}" ++ prefix ++ "{d}" ++ suffix ++ "{s}", .{ text[0..head], tail - head, text[tail..] });
    copy.content = try std.json.Stringify.valueAlloc(a, output, .{});
    if (size(copy) > budget) return error.ContextTooLarge;
    return copy;
}

// Message indexes refer to the durable transcript. Never store authorization,
// URL paths, headers, or another copy of prompt/tool content in this record.
pub const Sent = struct {
    first: usize,
    end: usize,
    body_bytes: usize,
    model: []const u8,
    destination: []const u8,
    tools: bool,
    usage: ?@import("provider.zig").Usage = null,
    compacted_results: ?usize = null,
    history_excerpts: ?bool = null,
    native_search: ?bool = null,
    input_price: ?f64 = null,
    output_price: ?f64 = null,

    pub fn estimatedCost(r: Sent) ?f64 {
        const usage = r.usage orelse return null;
        const input: f64 = @floatFromInt(usage.prompt_tokens orelse return null);
        const output: f64 = @floatFromInt(usage.completion_tokens orelse return null);
        return (input * (r.input_price orelse return null) + output * (r.output_price orelse return null)) / 1e6;
    }

    pub fn clone(r: Sent, a: Allocator) !Sent {
        var copy = r;
        copy.model = try a.dupe(u8, r.model);
        errdefer a.free(copy.model);
        copy.destination = try a.dupe(u8, r.destination);
        return copy;
    }

    pub fn deinit(r: Sent, a: Allocator) void {
        a.free(r.model);
        a.free(r.destination);
    }
};

test "context omits whole turns and counts escaped JSON including delimiters" {
    const messages = [_]Message{
        .{ .role = .user, .content = "较早的对话" },
        .{ .role = .assistant, .content = "之前的回复" },
        .{ .role = .user, .content = "读取\n文件" },
        .{ .role = .assistant, .content = "", .tool_calls = &.{.{ .id = "c", .function = .{ .name = "read_file", .arguments = "{\"path\":\"x\"}" } }} },
        .{ .role = .tool, .content = "结果", .tool_call_id = "c" },
    };
    const bytes = try std.json.Stringify.valueAlloc(std.testing.allocator, messages[2..], .{ .emit_null_optional_fields = false });
    defer std.testing.allocator.free(bytes);
    try std.testing.expectEqual(2, try first(&messages, bytes.len));
    for (bytes.len - 1..bytes.len + 128) |budget| {
        var window = try Window.init(messages[0..3], budget);
        if (budget < bytes.len) {
            try std.testing.expectError(error.ContextTooLarge, window.extend(messages[0..3], messages[3..5]));
        } else {
            try window.extend(messages[0..3], messages[3..5]);
            try std.testing.expectEqual(try first(&messages, budget), window.start);
            const wire = try std.json.Stringify.valueAlloc(std.testing.allocator, messages[window.start..], .{ .emit_null_optional_fields = false });
            defer std.testing.allocator.free(wire);
            try std.testing.expectEqual(wire.len, window.bytes);
        }
    }
    try std.testing.expectError(error.ContextTooLarge, first(&messages, bytes.len - 1));
    try std.testing.expectEqual(0, try first(&messages, default_kib * 1024));
    const large_draft: [250 * 1024]u8 = @splat('a');
    try std.testing.expect(fitsUser(&large_draft, default_kib * 1024));
    try std.testing.expect(isValidKib(128) and isValidKib(8192) and !isValidKib(16) and !isValidKib(20000));

    const draft = Message{ .role = .user, .content = "继续\n检查" };
    const combined = try std.json.Stringify.valueAlloc(std.testing.allocator, messages[2..].* ++ .{draft}, .{ .emit_null_optional_fields = false });
    defer std.testing.allocator.free(combined);
    try std.testing.expectEqual(2, try preview(&messages, draft.content, combined.len));
    try std.testing.expectEqual(messages.len, try preview(&messages, draft.content, combined.len - 1));
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var history = messages[2..].* ++ .{draft};
    const original = try std.json.Stringify.valueAlloc(a, .{ .status = "success", .text = large_draft[0..] }, .{});
    history[2].content = original;
    const fit = @import("context/builder.zig").fitHistory;
    const selected = try fit(a, &history, 3, 4096, null);
    try std.testing.expectEqual(0, try first(selected, 4096));
    try std.testing.expectEqualStrings(original, history[2].content);
    try std.testing.expectEqualStrings(draft.content, selected[3].content);
    const planned = try fit(a, history[0..3], 3, 4096, draft.content);
    try std.testing.expectEqualStrings(selected[2].content, planned[2].content);
}

test "plain message sizes match JSON for controls, escaping, Unicode and invalid bytes" {
    var ascii: [128]u8 = undefined;
    for (&ascii, 0..) |*byte, i| byte.* = @intCast(i);
    const inputs = [_][]const u8{ "", &ascii, "中文🙂\u{2028}\n\"\\/", "\xff", &@as([300]u8, @splat('\n')) };
    for (inputs) |text| {
        inline for (.{ .user, .assistant }) |role| {
            const message = Message{ .role = role, .content = text };
            const encoded = try std.json.Stringify.valueAlloc(std.testing.allocator, message, .{ .emit_null_optional_fields = false });
            defer std.testing.allocator.free(encoded);
            try std.testing.expectEqual(encoded.len, size(message));
            if (role == .user) {
                try std.testing.expect(fitsUser(text, encoded.len + 2));
                try std.testing.expect(!fitsUser(text, encoded.len + 1));
            }
        }
    }
}

test "compact only the current turn's overflowing result and preserve the pair" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const history = [_]Message{
        .{ .role = .user, .content = "旧问题" },
        .{ .role = .assistant, .content = "旧回复" },
        .{ .role = .user, .content = "读取文件" },
    };
    const call = Message{ .role = .assistant, .content = "", .tool_calls = &.{.{ .id = "c", .function = .{ .name = "read_file", .arguments = "{}" } }} };
    const head = "中文\n\"\\\x01🙂";
    const tail = "错\t结束🙂";
    const middle: [128]u8 = @splat('x');
    const output = Result{ .status = "failed", .text = head ++ middle ++ tail };
    const result = Message{ .role = .tool, .tool_call_id = "c", .content = try std.json.Stringify.valueAlloc(a, output, .{}) };
    const options = std.json.Stringify.Options{ .emit_null_optional_fields = false };
    const full = try std.json.Stringify.valueAlloc(a, .{ history[2], call, result }, options);
    var window = try Window.init(&history, full.len);
    const unchanged = try compactResult(a, window, call, result);
    try std.testing.expect(unchanged.content.ptr == result.content.ptr);
    try window.extend(&history, &.{ call, unchanged });
    try std.testing.expectEqual(2, window.start);
    try std.testing.expectEqual(full.len, window.turn_bytes);
    try std.testing.expectError(error.ContextTooLarge, compactResult(a, window, call, result));

    const expected = Result{ .status = "failed", .text = head ++ "\n[已省略 128 字节]\n" ++ tail };
    var excerpt = result;
    excerpt.content = try std.json.Stringify.valueAlloc(a, expected, .{});
    const wire = try std.json.Stringify.valueAlloc(a, .{ history[2], call, excerpt }, options);
    window = try Window.init(&history, wire.len);
    const compact = try compactResult(a, window, call, result);
    try std.testing.expectEqualStrings(excerpt.content, compact.content);
    try std.testing.expectEqualStrings(call.tool_calls.?[0].id, compact.tool_call_id.?);
    try window.extend(&history, &.{ call, compact });
    try std.testing.expectEqual(wire.len, window.bytes);
    const rebuilt = try Window.init(&(history ++ .{ call, compact }), full.len);
    try std.testing.expectEqual(window.turn_bytes, rebuilt.turn_bytes);
}

test "overflow drops only older identical successful full reads and rebuilds from originals" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const history = [_]Message{.{ .role = .user, .content = "检查文件" }};
    const path = "{\"path\":\"x\"}";
    const data: [512]u8 = @splat('a');
    const success = try std.json.Stringify.valueAlloc(a, Result{ .status = "success", .text = &data }, .{});
    const changed = try std.json.Stringify.valueAlloc(a, Result{ .status = "success", .text = data ++ "!" }, .{});
    const failure = try std.json.Stringify.valueAlloc(a, Result{ .status = "failed", .text = &data }, .{});
    const Case = struct { args: []const u8 = path, name: []const u8 = "read_file", content: []const u8 };
    const cases = [_]Case{
        .{ .content = success },
        .{ .content = success, .args = "{\"path\":\"X\"}" },
        .{ .content = success, .args = "{\"path\":\"x\",\"offset\":0}" },
        .{ .content = success, .name = "read_files", .args = "{\"paths\":[\"x\",\"y\"]}" },
        .{ .content = failure },
        .{ .content = changed },
        .{ .content = success, .args = "{ \"path\": \"x\" }" },
    };
    var originals: [2 * cases.len]Message = undefined;
    var full = size(history[0]) + 2;
    for (cases, 0..) |case, i| {
        const id = try a.print("call-{d}", .{i});
        const calls = try a.alloc(@import("calls.zig").Call, 1);
        calls[0] = .{ .id = id, .function = .{ .name = case.name, .arguments = case.args } };
        originals[2 * i] = .{ .role = .assistant, .content = "", .tool_calls = calls };
        originals[2 * i + 1] = .{ .role = .tool, .tool_call_id = id, .content = case.content };
        full += size(originals[2 * i]) + size(originals[2 * i + 1]) + 2;
    }
    var outgoing = originals;
    var window = try Window.init(&history, full - 400);
    outgoing[11] = try fitResult(a, originals[11], 240);
    try std.testing.expectEqual(1, try rebalance(a, &window, &history, &originals, &outgoing));
    const marker = try std.json.parseFromSliceLeaky(Result, a, outgoing[1].content, .{});
    try std.testing.expectEqualStrings("success", marker.status);
    try std.testing.expect(std.mem.find(u8, marker.text, "重复") != null);
    for (cases, 0..) |case, i| {
        try std.testing.expectEqualStrings(case.content, originals[2 * i + 1].content);
        try std.testing.expectEqualStrings(originals[2 * i].tool_calls.?[0].id, outgoing[2 * i + 1].tool_call_id.?);
        if (i != 0) try std.testing.expectEqualStrings(case.content, outgoing[2 * i + 1].content);
    }
    const wire = try std.json.Stringify.valueAlloc(a, history ++ outgoing, .{ .emit_null_optional_fields = false });
    try std.testing.expectEqual(wire.len, window.bytes);
    try std.testing.expect(window.bytes <= window.budget);

    window = try Window.init(&history, full - 1200);
    try std.testing.expectEqual(cases.len, try rebalance(a, &window, &history, &originals, &outgoing));
    const latest = try std.json.parseFromSliceLeaky(Result, a, outgoing[outgoing.len - 1].content, .{});
    try std.testing.expect(std.mem.startsWith(u8, latest.text, "aaa"));
    try std.testing.expect(std.mem.find(u8, latest.text, "已省略") != null);
    try std.testing.expect(window.bytes <= window.budget);
}
