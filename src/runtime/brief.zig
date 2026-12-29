//! Host-agnostic user-authored task brief entries and bounded turn excerpts.
const std = @import("std");
const Chat = @import("../core/chat.zig");
const Brief = @This();
const Allocator = std.mem.Allocator;

pub const Entry = struct {
    kind: enum { fact, todo, done, summary },
    text: []const u8,
};

pub const Command = enum { pin, summary, task, done, reopen, forget, brief };

entries: std.ArrayList(Entry) = .empty,

pub fn deinit(self: *Brief, a: Allocator) void {
    for (self.entries.items) |entry| a.free(entry.text);
    self.entries.deinit(a);
}

fn validate(text: []const u8) !void {
    if (text.len == 0 or text.len > 8192) return error.InvalidBrief;
    var chars = (std.unicode.Utf8View.init(text) catch return error.InvalidBrief).iterator();
    while (chars.nextCodepoint()) |ch| switch (ch) {
        0...31, 127...159, 0x2028...0x202e, 0x2066...0x2069 => return error.InvalidBrief,
        else => {},
    };
}

pub fn add(self: *Brief, a: Allocator, entry: Entry, replace: bool) !void {
    try validate(entry.text);
    var total = entry.text.len;
    var at: ?usize = null;
    for (self.entries.items, 0..) |old, i| {
        if (old.kind == .summary and entry.kind == .summary) {
            if (!replace) return error.InvalidBrief;
            at = i;
        } else total += old.text.len;
    }
    if (total > 8192 or (at == null and self.entries.items.len >= 24)) return error.InvalidBrief;
    const copy = Entry{ .kind = entry.kind, .text = try a.dupe(u8, entry.text) };
    errdefer a.free(copy.text);
    if (at) |i| {
        a.free(self.entries.items[i].text);
        self.entries.items[i] = copy;
    } else try self.entries.append(a, copy);
}

pub fn render(self: Brief, a: Allocator) ![]u8 {
    if (self.entries.items.len == 0) return error.EmptyBrief;
    var buf: std.Io.Writer.Allocating = .init(a);
    defer buf.deinit();
    const w = &buf.writer;
    try w.writeAll("【用户整理的上下文，任务状态不代表验证结果】\n");
    for (self.entries.items, 1..) |entry, i| {
        const label: []const u8 = switch (entry.kind) {
            .fact => "事实",
            .summary => "摘要",
            .todo => "待办",
            .done => "已完成",
        };
        try w.print("{d}. {s}：{s}\n", .{ i, label, entry.text });
    }
    try w.writeAll("【上下文结束】\n");
    return buf.toOwnedSlice();
}

pub fn change(self: *Brief, a: Allocator, command: Command, arg: []const u8) !void {
    switch (command) {
        .pin, .summary, .task => try self.add(a, .{
            .text = arg,
            .kind = if (command == .pin) .fact else if (command == .task) .todo else .summary,
        }, true),
        .done, .reopen, .forget => {
            const n = std.fmt.parseInt(usize, arg, 10) catch return error.InvalidBrief;
            if (n == 0 or n > self.entries.items.len) return error.InvalidBrief;
            const entry = &self.entries.items[n - 1];
            if (command == .forget) {
                a.free(self.entries.orderedRemove(n - 1).text);
            } else {
                if (entry.kind != .todo and entry.kind != .done) return error.InvalidBrief;
                entry.kind = if (command == .done) .done else .todo;
            }
        },
        .brief => unreachable,
    }
}

pub fn excerpt(chat: *const Chat, n: usize, buf: *[512]u8) ![]const u8 {
    const turns = chat.outcomes.items;
    if (n == 0 or n > turns.len) return error.InvalidBrief;
    const start = if (n == 1) 0 else turns[n - 2].end;
    const text = chat.history.items[start].content;
    const first = std.mem.sliceTo(text, '\n');
    var it = std.unicode.Utf8View.initUnchecked(first).iterator();
    const part = it.peek(96);
    try validate(part);
    return std.fmt.bufPrint(buf, "第 {d} 轮：{s}{s}", .{ n, part, if (part.len < text.len) "…" else "" });
}

pub fn pinTurn(self: *Brief, chat: *const Chat, turn_number: usize) !void {
    var buf: [512]u8 = undefined;
    const part = try excerpt(chat, turn_number, &buf);
    try self.add(chat.allocator, .{ .kind = .fact, .text = part }, false);
}

pub fn parseRecapTarget(chat: *const Chat, arg: []const u8, required: bool) !?usize {
    if (arg.len == 0 and !required) return null;
    const n = std.fmt.parseInt(usize, arg, 10) catch return error.InvalidBrief;
    if (!required and (n == 0 or n > chat.outcomes.items.len)) return error.InvalidBrief;
    return n;
}
