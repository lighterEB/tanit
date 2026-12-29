//! Local recovery evidence, not a claim about the current working tree.
const std = @import("std");
const Chat = @import("../core/chat.zig");
const tools = @import("../core/tools.zig");
const Message = @import("../core/provider.zig").Message;
const max_operations = @import("../core/agent.zig").hard_max_calls;
const workspace = @import("../core/workspace.zig");
const Batch = @import("../core/read_batch.zig");

pub fn recordedWrite(a: std.mem.Allocator, assistant: Message, result: Message) !?tools.Request {
    const calls = assistant.tool_calls orelse return null;
    if (calls.len != 1 or result.role != .tool) return null;
    const call = calls[0];
    if (!std.mem.eql(u8, result.tool_call_id orelse return null, call.id)) return null;
    const name = call.function.name;
    if (!std.mem.eql(u8, name, "edit_file") and !std.mem.eql(u8, name, "edit_file_many") and
        !std.mem.eql(u8, name, "create_file")) return null;
    if (call.function.arguments.len > 128 * 1024 or result.content.len > 128 * 1024) return error.InvalidRecord;
    const output = try std.json.parseFromSliceLeaky(tools.Result, a, result.content, .{});
    if (output.status != .success) return null;
    const req = try tools.Request.parse(a, call);
    // A restored path is untrusted terminal input, even when its JSON is valid.
    var chars = (try std.unicode.Utf8View.init(req.path)).iterator();
    while (chars.nextCodepoint()) |cp| switch (cp) {
        0x80...0x9f, 0x061c, 0x200b...0x200f, 0x2028...0x202e, 0x2066...0x2069, 0xfeff => return error.InvalidRecord,
        else => {},
    };
    return req;
}

// Rebuild only the last saved write, never from a model-supplied diff alone.
pub fn expected(a: std.mem.Allocator, earlier: []const Message, req: tools.Request) ![]const u8 {
    if (req.kind == .create) return req.after;
    var i = earlier.len;
    while (i >= 2) {
        i -= 1;
        const result = earlier[i];
        if (result.role == .user) return error.UnknownBaseline;
        if (result.role != .tool) continue;
        const call = earlier[i - 1].tool_calls.?[0];
        if (call.function.arguments.len > 128 * 1024) return error.InvalidRecord;
        const op = try tools.Request.parse(a, call);
        if (op.kind == .command) return error.UnknownBaseline;
        if (op.kind != .read) {
            if (std.mem.eql(u8, op.path, req.path)) return error.UnknownBaseline;
            continue;
        }
        const batch = op.batch;
        if (batch) |paths| {
            for (paths.paths[0..paths.count]) |path| {
                if (std.mem.eql(u8, path, req.path)) break;
            } else continue;
        } else if (!std.mem.eql(u8, op.path, req.path)) continue;
        if (op.range != null) return error.UnknownBaseline;
        if (result.content.len > 4 * 1024 * 1024) return error.InvalidRecord;
        const output = try std.json.parseFromSliceLeaky(tools.Result, a, result.content, .{});
        if (output.status != .success) return error.UnknownBaseline;
        const original = if (batch) |paths| blk: {
            const files = try std.json.parseFromSliceLeaky([]Batch.File, a, output.text, .{});
            if (files.len != paths.count) return error.InvalidRecord;
            var matched: ?[]const u8 = null;
            for (files, 0..) |file, n| {
                if (file.text.len > 65536 or !std.mem.eql(u8, file.path, paths.paths[n])) return error.InvalidRecord;
                if (std.mem.eql(u8, file.path, req.path)) matched = file.text;
            }
            break :blk matched orelse return error.UnknownBaseline;
        } else output.text;
        if (original.len > 65536) return error.InvalidRecord;
        return req.updated(a, original);
    }
    return error.UnknownBaseline;
}

fn compare(
    io: std.Io,
    a: std.mem.Allocator,
    root: []const u8,
    earlier: []const Message,
    req: tools.Request,
) ![]const u8 {
    const baseline = expected(a, earlier, req) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return "无法核对",
    };
    const current = workspace.read(io, a, root, req.path) catch |err| switch (err) {
        error.OutOfMemory, error.Canceled => return err,
        error.FileNotFound => return "文件不存在",
        else => return "无法核对",
    };
    return if (std.mem.eql(u8, baseline, current)) "内容一致" else "内容已变化";
}

pub fn report(chat: *const Chat, check_root: ?[]const u8) !void {
    const last = chat.outcomes.last() orelse return;
    if (!last.resumable()) {
        if (check_root != null) try std.Io.File.stderr().writeStreamingAll(chat.io, "没有暂停或中断的任务。\n");
        return;
    }
    const turns = chat.outcomes.items;
    const start = Chat.Outcome.continuationStart(turns);
    const history = chat.history.items[start..last.end];
    // Keep the newest operations so older writes cannot supersede later ones.
    var from = history.len;
    var count: usize = 0;
    while (from > 0) {
        from -= 1;
        if (history[from].role != .tool) continue;
        if (count == max_operations * 4) {
            from += 1;
            break;
        }
        count += 1;
    }
    const messages = history[from..];
    const terminal = std.Io.File.stderr();
    var scratch = std.heap.ArenaAllocator.init(chat.allocator);
    defer scratch.deinit();
    var latest: std.StringArrayHashMapUnmanaged(usize) = .empty;
    defer latest.deinit(chat.allocator);
    var names = std.heap.ArenaAllocator.init(chat.allocator);
    defer names.deinit();
    var written: usize = 0;
    var incomplete = from != 0;
    for (messages, 0..) |msg, i| {
        if (msg.role != .tool or i == 0) continue;
        _ = scratch.reset(.retain_capacity);
        const a = scratch.allocator();
        const req = recordedWrite(a, messages[i - 1], msg) catch |err| {
            if (err == error.OutOfMemory) return err;
            incomplete = true;
            continue;
        } orelse continue;
        if (check_root != null) {
            try latest.put(chat.allocator, try names.allocator().dupe(u8, req.path), i);
        }
        const verb = if (req.kind == .create) "已创建" else "已修改";
        try terminal.writeStreamingAll(chat.io, try a.print("任务记录 · {s}：{s}\n", .{ verb, req.path }));
        written += 1;
    }
    if (incomplete) try terminal.writeStreamingAll(chat.io, "部分写入记录无法确认，请核对项目文件。\n");
    if (check_root) |root| {
        for (latest.values()) |i| {
            _ = scratch.reset(.retain_capacity);
            const a = scratch.allocator();
            const req = (try recordedWrite(a, messages[i - 1], messages[i])).?;
            const state = try compare(chat.io, a, root, messages[0 .. i - 1], req);
            try terminal.writeStreamingAll(chat.io, try a.print("本地核对 · {s}：{s}\n", .{ state, req.path }));
        }
        if (written == 0) try terminal.writeStreamingAll(chat.io, "没有可核对的写入记录。\n");
    }
    if (written > 0 or incomplete) {
        try terminal.writeStreamingAll(chat.io, "任务尚未完成，请核对变更。使用 /continue 续做后需重新验证。\n");
    }
}
