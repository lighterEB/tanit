//! CLI formatting and help text for the host-agnostic task brief.
const std = @import("std");
const Chat = @import("../core/chat.zig");
pub const Brief = @import("../runtime/brief.zig");
pub const Entry = Brief.Entry;
pub const Command = Brief.Command;

pub const help =
    \\/recap [轮次] 查看用户消息首行和检查状态 · /pin-turn 轮次 固定该摘录
    \\/pin 事实 · /summary 摘要（替换原摘要）· /task 任务
    \\/done 编号 · /reopen 编号 · /forget 编号 · /brief 预览
    \\/send 消息：仅本轮附上摘要和清单。普通消息不附加。以上命令需要 --session。
    \\最多 24 条，合计 8 KiB。任务状态由你标记，不代表检查通过。
    \\
;

pub fn recap(chat: *const Chat, arg: []const u8, pin: ?*Brief) !void {
    const turns = chat.outcomes.items;
    const n = try Brief.parseRecapTarget(chat, arg, pin != null);
    if (pin) |target| return target.pinTurn(chat, n.?);
    const terminal = std.Io.File.stderr();
    if (turns.len == 0) return terminal.writeStreamingAll(chat.io, "还没有历史消息。\n");
    var buf: [512]u8 = undefined;
    const begin = if (n) |v| v - 1 else turns.len -| 8;
    for (turns[begin .. n orelse turns.len], begin + 1..) |turn, number| {
        const check: []const u8 = if (turn.verification) |v| switch (v) {
            .passed => "检查通过",
            .failed => "检查失败",
            .missing => "未执行检查",
            .stale => "需重新检查",
        } else "无检查记录";
        const part = Brief.excerpt(chat, number, &buf) catch
            try std.fmt.bufPrint(&buf, "第 {d} 轮：首行为空或包含控制字符", .{number});
        var line: [640]u8 = undefined;
        try terminal.writeStreamingAll(chat.io, try std.fmt.bufPrint(&line, "{s} · {s}\n", .{ part, check }));
    }
}
