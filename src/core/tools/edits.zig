//! One file, one immutable baseline, one replacement buffer.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const max_count = 8;
pub const Edit = struct { old_text: []const u8, new_text: []const u8 };

pub fn validate(items: []const Edit) !void {
    if (items.len < 2 or items.len > max_count) return error.InvalidToolCall;
    var removed: usize = 0;
    var added: usize = 0;
    for (items) |item| {
        removed += item.old_text.len;
        added += item.new_text.len;
        if (removed > 65536 or added > 65536) return error.InvalidToolCall;
        for ([_][]const u8{ item.old_text, item.new_text }) |text| {
            if (std.mem.findScalar(u8, text, 0) != null or !std.unicode.utf8ValidateSlice(text)) return error.InvalidToolCall;
        }
    }
}

const Match = struct {
    start: usize,
    end: usize,
    replacement: []const u8,

    fn earlier(_: void, lhs: Match, rhs: Match) bool {
        return lhs.start < rhs.start;
    }
};

pub fn replace(a: Allocator, original: []const u8, items: []const Edit) ![]const u8 {
    try validate(items);
    if (original.len > 65536) return error.FileTooBig;
    var storage: [max_count]Match = undefined;
    const matches = storage[0..items.len];
    for (items, matches) |item, *match| {
        const old = item.old_text;
        if (old.len == 0 or std.mem.eql(u8, old, item.new_text)) return error.NoChange;
        const at = std.mem.find(u8, original, old) orelse return error.NoMatch;
        if (std.mem.findPos(u8, original, at + 1, old) != null) return error.AmbiguousMatch;
        match.* = .{ .start = at, .end = at + old.len, .replacement = item.new_text };
    }
    std.mem.sort(Match, matches, {}, Match.earlier);
    var parts: [2 * max_count + 1][]const u8 = undefined;
    var cursor: usize = 0;
    var size: usize = original.len;
    for (matches, 0..) |match, i| {
        if (match.start < cursor) return error.OverlappingEdits;
        parts[2 * i] = original[cursor..match.start];
        parts[2 * i + 1] = match.replacement;
        size = size - (match.end - match.start) + match.replacement.len;
        cursor = match.end;
    }
    if (size > 65536) return error.FileTooBig;
    parts[2 * items.len] = original[cursor..];
    const result = try std.mem.concat(a, u8, parts[0 .. 2 * items.len + 1]);
    if (std.mem.eql(u8, original, result)) {
        a.free(result);
        return error.NoChange;
    }
    return result;
}

// Called only after replace has confirmed every match. Lines refer to the original.
pub fn receipt(arena: Allocator, original: []const u8, items: []const Edit) ![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    try text.print(arena, "已替换 {d} 处（按原文行号）：", .{items.len});
    for (items, 1..) |item, i| {
        const at = std.mem.find(u8, original, item.old_text).?;
        const line = 1 + std.mem.countScalar(u8, original[0..at], '\n');
        try text.print(arena, "\n{d}. 第 {d} 行起，{d} 字节 → {d} 字节", .{ i, line, item.old_text.len, item.new_text.len });
    }
    return text.items;
}
