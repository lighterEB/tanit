//! Terminal rendering for runtime workspace change evidence.
const std = @import("std");
const Chat = @import("../core/chat.zig");
const changes = @import("../core/changes.zig");
const runtime_changes = @import("../runtime/changes.zig");
const Allocator = std.mem.Allocator;

fn safePath(a: Allocator, path: []const u8) ![]const u8 {
    try changes.checkPath(path);
    var text: std.ArrayList(u8) = .empty;
    var iter = (try std.unicode.Utf8View.init(path)).iterator();
    while (iter.nextCodepointSlice()) |bytes| {
        const cp = try std.unicode.utf8Decode(bytes);
        switch (cp) {
            0x80...0x9f, 0x061c, 0x200b...0x200f, 0x2028...0x202e, 0x2060...0x206f, 0xfeff => try text.print(a, "\\u{{{x}}}", .{cp}),
            else => try text.appendSlice(a, bytes),
        }
    }
    return text.items;
}

fn status(a: Allocator, xy: [2]u8) ![]const u8 {
    if (xy[0] == '?') return "新增（未跟踪）";
    if (xy[0] == 'U' or xy[1] == 'U' or (xy[0] == xy[1] and (xy[0] == 'A' or xy[0] == 'D'))) return "合并冲突";
    var text: std.ArrayList(u8) = .empty;
    for (xy, 0..) |c, i| {
        if (c == ' ') continue;
        if (text.items.len > 0) try text.appendSlice(a, "、");
        try text.appendSlice(a, if (i == 0) "已暂存" else "未暂存");
        try text.appendSlice(a, switch (c) {
            'D' => "删除",
            'A' => "新增",
            'T' => "类型变化",
            else => "修改",
        });
    }
    return text.items;
}

pub fn show(chat: *const Chat, root: []const u8, base: ?changes.Baseline) !void {
    const io = chat.io;
    const terminal = std.Io.File.stderr();
    var arena = std.heap.ArenaAllocator.init(chat.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const report = try runtime_changes.analyze(a, chat, root, base);
    if (!report.has_task) return terminal.writeStreamingAll(io, "没有可核对的任务。\n");
    if (report.before_source == .unavailable) try terminal.writeStreamingAll(io, "任务前状态未知。\n");
    if (report.now_source == .unavailable) try terminal.writeStreamingAll(io, "当前项目状态无法核对。\n");
    if (report.before_source == .files or report.now_source == .files) try terminal.writeStreamingAll(io, "仅比较部分非隐藏文件的大小和修改时间，无法判断任务前是否已有修改。\n");
    if (report.incomplete or report.now_limited or report.before_limited) try terminal.writeStreamingAll(io, "部分路径或记录无法核对，结果不完整。\n");
    if (report.before_empty) try terminal.writeStreamingAll(io, "任务前 Git 未报告变更。\n");
    if (report.now_empty) try terminal.writeStreamingAll(io, "当前 Git 未报告变更。\n");
    for (report.baseline_entries) |entry| {
        if (entry.xy) |xy| {
            try terminal.writeStreamingAll(io, try a.print("任务前已有 · {s}：{s}\n", .{ try status(a, xy), try safePath(a, entry.path) }));
        }
        if (entry.drift) |drift| {
            const label: []const u8 = switch (drift) {
                .deleted => "已删除",
                .unverifiable => "无法核对",
                .changed => "文件大小或修改时间变化",
            };
            try terminal.writeStreamingAll(io, try a.print("{s} · 来源未知：{s}\n", .{ label, try safePath(a, entry.path) }));
        }
    }
    if (report.path_reports.len == 0) try terminal.writeStreamingAll(io, "没有可核对的任务读写记录。\n");
    for (report.path_reports) |item| {
        const label = if (item.writes != 0) try a.print("已确认任务写入 {d} 次", .{item.writes}) else "任务读取";
        const state: []const u8 = switch (item.state) {
            .matched => "内容一致",
            .changed_after_write => "写入后再次变化，来源未知",
            .changed_after_read => "读取后变化，来源未知",
            .changed_unknown => "内容已变化，来源未知",
            .deleted_unknown => "已删除，来源未知",
            .partial_only => "仅分段读取，无法核对全文",
            .unverifiable => "无法核对",
        };
        try terminal.writeStreamingAll(io, try a.print("{s} · {s}{s}：{s}\n", .{ label, state, if (item.intervening) "（两次记录之间曾变化，来源未知）" else "", try safePath(a, item.path) }));
    }
    for (report.current_entries) |entry| {
        const label = if (entry.xy) |xy|
            try status(a, xy)
        else if (entry.created_unknown_base)
            "任务前状态未知"
        else
            "新增";
        try terminal.writeStreamingAll(io, try a.print("当前 · {s} · 来源未知：{s}\n", .{ label, try safePath(a, entry.path) }));
    }
}
