//! Terminal rendering for runtime recovery inspection.
const std = @import("std");
const Chat = @import("../core/chat.zig");
const recovery = @import("../runtime/recovery.zig");

pub fn report(chat: *const Chat, check_root: ?[]const u8) !void {
    var arena = std.heap.ArenaAllocator.init(chat.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const summary = try recovery.inspect(a, chat, check_root);
    const terminal = std.Io.File.stderr();
    if (!summary.resumable) {
        if (check_root != null) try terminal.writeStreamingAll(chat.io, "没有暂停或中断的任务。\n");
        return;
    }
    for (summary.writes) |w| {
        const verb: []const u8 = if (w.kind == .create) "已创建" else "已修改";
        try terminal.writeStreamingAll(chat.io, try a.print("任务记录 · {s}：{s}\n", .{ verb, w.path }));
    }
    if (summary.incomplete) try terminal.writeStreamingAll(chat.io, "部分写入记录无法确认，请核对项目文件。\n");
    if (check_root != null) {
        for (summary.checks) |c| {
            const state: []const u8 = switch (c.state) {
                .matched => "内容一致",
                .changed => "内容已变化",
                .missing => "文件不存在",
                .unverifiable => "无法核对",
            };
            try terminal.writeStreamingAll(chat.io, try a.print("本地核对 · {s}：{s}\n", .{ state, c.path }));
        }
        if (summary.writes.len == 0) try terminal.writeStreamingAll(chat.io, "没有可核对的写入记录。\n");
    }
    if (summary.writes.len > 0 or summary.incomplete) {
        try terminal.writeStreamingAll(chat.io, "任务尚未完成，请核对变更。使用 /continue 续做后需重新验证。\n");
    }
}
