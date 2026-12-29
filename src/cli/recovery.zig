//! Local recovery evidence, not a claim about the current working tree.
const std = @import("std");
const Chat = @import("../core/chat.zig");
const tools = @import("../core/tools.zig");
const Message = @import("../core/provider.zig").Message;
const max_operations = @import("../core/agent.zig").hard_max_calls;

fn recordedWrite(a: std.mem.Allocator, assistant: Message, result: Message) !?tools.Request {
    const calls = assistant.tool_calls orelse return null;
    if (calls.len != 1 or result.role != .tool) return null;
    const call = calls[0];
    if (!std.mem.eql(u8, result.tool_call_id orelse return null, call.id)) return null;
    const name = call.function.name;
    if (!std.mem.eql(u8, name, "edit_file") and !std.mem.eql(u8, name, "create_file")) return null;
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

pub fn report(chat: *const Chat) !void {
    const last = chat.outcomes.last() orelse return;
    if (last.kind != .stopped) return;
    const turns = chat.outcomes.items;
    const start = if (turns.len > 1) turns[turns.len - 2].end else 0;
    const messages = chat.history.items[start..last.end];
    const terminal = std.Io.File.stderr();
    var scratch = std.heap.ArenaAllocator.init(chat.allocator);
    defer scratch.deinit();
    var written: usize = 0;
    var examined: usize = 0;
    var incomplete = false;
    for (messages, 0..) |msg, i| {
        if (msg.role != .tool or i == 0) continue;
        if (examined == max_operations) {
            incomplete = true;
            break;
        }
        examined += 1;
        _ = scratch.reset(.retain_capacity);
        const a = scratch.allocator();
        const req = recordedWrite(a, messages[i - 1], msg) catch |err| {
            if (err == error.OutOfMemory) return err;
            incomplete = true;
            continue;
        } orelse continue;
        const verb = if (req.kind == .create) "已创建" else "已修改";
        try terminal.writeStreamingAll(chat.io, try a.print("上轮记录 · {s}：{s}\n", .{ verb, req.path }));
        written += 1;
    }
    if (incomplete) try terminal.writeStreamingAll(chat.io, "部分写入记录无法确认，请核对项目文件。\n");
    if (written > 0 or incomplete) {
        try terminal.writeStreamingAll(chat.io, "任务中断，变更可能不完整。请核对差异，继续修改后重新验证。\n");
    }
}
