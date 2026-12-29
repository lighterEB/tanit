//! Explicit local review. Only successful tool pairs can establish task writes.
const std = @import("std");
const Chat = @import("../core/chat.zig");
const changes = @import("../core/changes.zig");
const workspace = @import("../core/workspace.zig");
const tools = @import("../core/tools.zig");
const Batch = @import("../core/read_batch.zig");
const Message = @import("../core/provider.zig").Message;
const recovery = @import("recovery.zig");
const Allocator = std.mem.Allocator;
const Digest = [32]u8;

fn digest(bytes: []const u8) Digest {
    var out: Digest = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &out, .{});
    return out;
}

const Evidence = struct {
    writes: usize = 0,
    saved: ?Digest = null,
    read: ?Digest = null,
    partial: bool = false,
    intervening: bool = false,
};
const Paths = std.StringArrayHashMapUnmanaged(Evidence);

fn evidence(a: Allocator, paths: *Paths, path: []const u8) !*Evidence {
    try changes.checkPath(path);
    if (paths.getPtr(path)) |item| return item;
    const stored = try a.dupe(u8, path);
    try paths.put(a, stored, .{});
    return paths.getPtr(stored).?;
}

fn noteRead(item: *Evidence, text: []const u8) !void {
    if (text.len > 65536) return error.InvalidRecord;
    const next = digest(text);
    if (item.read orelse item.saved) |previous| {
        if (!std.mem.eql(u8, &previous, &next)) item.intervening = true;
    }
    item.read = next;
}

fn collect(a: Allocator, scratch: Allocator, paths: *Paths, earlier: []const Message, assistant: Message, result: Message) !void {
    const calls = assistant.tool_calls orelse return error.InvalidRecord;
    if (assistant.role != .assistant or calls.len != 1) return error.InvalidRecord;
    const call = calls[0];
    if (!std.mem.eql(u8, call.id, result.tool_call_id orelse return error.InvalidRecord)) return error.InvalidRecord;
    if (try recovery.recordedWrite(scratch, assistant, result)) |req| {
        const item = try evidence(a, paths, req.path);
        item.writes += 1;
        item.read = null;
        item.saved = null;
        item.saved = digest(try recovery.expected(scratch, earlier, req));
        return;
    }
    const name = call.function.name;
    if (!std.mem.eql(u8, name, "read_file") and !std.mem.eql(u8, name, "read_files")) return;
    if (call.function.arguments.len > 128 * 1024 or result.content.len > 4 * 1024 * 1024) return error.InvalidRecord;
    const output = try std.json.parseFromSliceLeaky(tools.Result, scratch, result.content, .{});
    if (output.status != .success) return;
    const req = try tools.Request.parse(scratch, call);
    if (req.batch) |batch| {
        const files = try std.json.parseFromSliceLeaky([]Batch.File, scratch, output.text, .{});
        if (files.len != batch.count) return error.InvalidRecord;
        for (files, 0..) |file, n| {
            if (!std.mem.eql(u8, file.path, batch.paths[n]) or file.text.len > 65536) return error.InvalidRecord;
        }
        for (files) |file| try noteRead(try evidence(a, paths, file.path), file.text);
    } else {
        const item = try evidence(a, paths, req.path);
        if (req.range != null) item.partial = true else try noteRead(item, output.text);
    }
}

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

fn compare(io: std.Io, a: Allocator, root: []const u8, path: []const u8, item: Evidence) ![]const u8 {
    const expected = if (item.writes > 0) item.saved else item.read;
    if (expected == null and item.partial and item.writes == 0) return "仅分段读取，无法核对全文";
    const current = workspace.read(io, a, root, path) catch |err| switch (err) {
        error.OutOfMemory, error.Canceled => return err,
        error.FileNotFound => return "已删除，来源未知",
        error.FileTooBig, error.BinaryFile => return if (expected != null) "内容已变化，来源未知" else "无法核对",
        else => return "无法核对",
    };
    const saved = expected orelse return "无法核对";
    if (std.mem.eql(u8, &saved, &digest(current))) return "内容一致";
    return if (item.writes > 0) "写入后再次变化，来源未知" else "读取后变化，来源未知";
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

fn find(base: changes.Baseline, path: []const u8) ?changes.Entry {
    for (base.entries) |entry| if (std.mem.eql(u8, path, entry.path)) return entry;
    return null;
}

pub fn show(chat: *const Chat, root: []const u8, base: ?changes.Baseline) !void {
    if (root.len == 0) return error.MissingProject;
    const io = chat.io;
    const terminal = std.Io.File.stderr();
    const last = chat.outcomes.last() orelse return terminal.writeStreamingAll(io, "没有可核对的任务。\n");
    const before = base orelse changes.Baseline{ .source = .unavailable };
    try changes.validate(before);
    var arena = std.heap.ArenaAllocator.init(chat.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var scratch = std.heap.ArenaAllocator.init(chat.allocator);
    defer scratch.deinit();
    const tmp = scratch.allocator();
    var paths: Paths = .empty;
    const history = chat.history.items[Chat.Outcome.continuationStart(chat.outcomes.items)..last.end];
    // Keep the newest evidence. Never let an invalid pair supply a save baseline.
    const start = history.len -| 512;
    var incomplete = start != 0;
    var boundary = start;
    for (history[start..], start..) |msg, i| {
        if (msg.role != .tool or i == start) continue;
        _ = scratch.reset(.retain_capacity);
        collect(a, tmp, &paths, history[@min(boundary, i - 1) .. i - 1], history[i - 1], msg) catch |err| {
            if (err == error.OutOfMemory) return err;
            incomplete = true;
            boundary = i + 1;
        };
    }
    const now = changes.capture(io, a, root, chat.command_env.system_root) catch |err| switch (err) {
        error.Canceled, error.OutOfMemory => return err,
        else => changes.Baseline{ .source = .unavailable },
    };
    if (before.source == .unavailable) try terminal.writeStreamingAll(io, "任务前状态未知。\n");
    if (now.source == .unavailable) try terminal.writeStreamingAll(io, "当前项目状态无法核对。\n");
    if (before.source == .files or now.source == .files) try terminal.writeStreamingAll(io, "仅比较部分非隐藏文件的大小和修改时间，无法判断任务前是否已有修改。\n");
    if (incomplete or now.limited or before.limited) try terminal.writeStreamingAll(io, "部分路径或记录无法核对，结果不完整。\n");
    if (before.source == .git and !before.limited and before.entries.len == 0) try terminal.writeStreamingAll(io, "任务前 Git 未报告变更。\n");
    if (now.source == .git and !now.limited and now.entries.len == 0) try terminal.writeStreamingAll(io, "当前 Git 未报告变更。\n");
    for (before.entries) |entry| {
        if (entry.xy) |xy| {
            try terminal.writeStreamingAll(io, try a.print("任务前已有 · {s}：{s}\n", .{ try status(a, xy), try safePath(a, entry.path) }));
        }
        if (entry.stamp) |previous| {
            const current = if (find(now, entry.path)) |match| match.stamp orelse continue else changes.stamp(io, root, entry.path) catch |err| {
                if (err == error.Canceled) return err;
                const label = if (err == error.FileNotFound) "已删除" else "无法核对";
                try terminal.writeStreamingAll(io, try a.print("{s} · 来源未知：{s}\n", .{ label, try safePath(a, entry.path) }));
                continue;
            };
            if (!std.meta.eql(previous, current)) try terminal.writeStreamingAll(io, try a.print("文件大小或修改时间变化 · 来源未知：{s}\n", .{try safePath(a, entry.path)}));
        }
    }
    if (paths.count() == 0) try terminal.writeStreamingAll(io, "没有可核对的任务读写记录。\n");
    for (paths.keys(), paths.values()) |path, item| {
        _ = scratch.reset(.retain_capacity);
        const label = if (item.writes != 0) try tmp.print("已确认任务写入 {d} 次", .{item.writes}) else "任务读取";
        const state = try compare(io, tmp, root, path, item);
        try terminal.writeStreamingAll(io, try tmp.print("{s} · {s}{s}：{s}\n", .{ label, state, if (item.intervening) "（两次记录之间曾变化，来源未知）" else "", try safePath(tmp, path) }));
    }
    for (now.entries) |entry| {
        const label = if (entry.xy) |xy| try status(a, xy) else blk: {
            if (before.source != .files or find(before, entry.path) != null) continue;
            break :blk if (before.limited) "任务前状态未知" else "新增";
        };
        try terminal.writeStreamingAll(io, try a.print("当前 · {s} · 来源未知：{s}\n", .{ label, try safePath(a, entry.path) }));
    }
}
