const std = @import("std");
const Chat = @import("../core/chat.zig");
const Brief = @This();
const Allocator = std.mem.Allocator;

pub const Entry = struct {
    kind: enum { fact, todo, done, summary },
    text: []const u8,
};

pub const help =
    \\/recap [轮次] 查看用户消息首行和检查状态 · /pin-turn 轮次 固定该摘录
    \\/pin 事实 · /summary 摘要（替换原摘要）· /task 任务
    \\/done 编号 · /reopen 编号 · /forget 编号 · /brief 预览
    \\/send 消息：仅本轮附上摘要和清单。普通消息不附加。以上命令需要 --session。
    \\最多 24 条，合计 8 KiB。任务状态由你标记，不代表检查通过。
    \\
;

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

pub const Command = enum { pin, summary, task, done, reopen, forget, brief };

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

fn excerpt(chat: *const Chat, n: usize, buf: *[512]u8) ![]const u8 {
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

pub fn recap(chat: *const Chat, arg: []const u8, pin: ?*Brief) !void {
    const turns = chat.outcomes.items;
    const n = if (arg.len == 0 and pin == null)
        null
    else
        std.fmt.parseInt(usize, arg, 10) catch return error.InvalidBrief;
    var buf: [512]u8 = undefined;
    if (pin) |target| {
        const part = try excerpt(chat, n.?, &buf);
        return target.add(chat.allocator, .{ .kind = .fact, .text = part }, false);
    }
    if (n != null and (n.? == 0 or n.? > turns.len)) return error.InvalidBrief;
    const terminal = std.Io.File.stderr();
    if (turns.len == 0) return terminal.writeStreamingAll(chat.io, "还没有历史消息。\n");
    const begin = if (n) |v| v - 1 else turns.len -| 8;
    for (turns[begin .. n orelse turns.len], begin + 1..) |turn, number| {
        const check: []const u8 = if (turn.verification) |v| switch (v) {
            .passed => "检查通过",
            .failed => "检查失败",
            .missing => "未执行检查",
            .stale => "需重新检查",
        } else "无检查记录";
        const part = excerpt(chat, number, &buf) catch
            try std.fmt.bufPrint(&buf, "第 {d} 轮：首行为空或包含控制字符", .{number});
        var line: [640]u8 = undefined;
        try terminal.writeStreamingAll(chat.io, try std.fmt.bufPrint(&line, "{s} · {s}\n", .{ part, check }));
    }
}
