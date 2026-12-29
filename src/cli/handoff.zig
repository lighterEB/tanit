//! Wire-only task handoff. Never copy prior file bodies, shell scripts or private briefs into the summary.
const std = @import("std");
const Chat = @import("../core/chat.zig");
const tools = @import("../core/tools.zig");
const Message = @import("../core/provider.zig").Message;
const Allocator = std.mem.Allocator;

pub const prompt = "继续原任务。已有结果足够时直接作答，严格遵守原任务的输出格式和字数要求，" ++
    "不要额外说明续做过程。不要重放已完成或结果不明的操作；如需修改，请先重新读取并在修改后验证。";

fn receipt(a: Allocator, call_msg: Message, result: Message) ![]const u8 {
    const calls = call_msg.tool_calls orelse return error.InvalidRecord;
    if (calls.len != 1 or calls[0].function.arguments.len > 128 * 1024 or result.content.len > 4 * 1024 * 1024)
        return error.InvalidRecord;
    const req = try tools.Request.parse(a, calls[0]);
    const output = try std.json.parseFromSliceLeaky(tools.Result, a, result.content, .{});
    return std.json.Stringify.valueAlloc(a, .{
        .tool = calls[0].function.name,
        .status = output.status,
        .path = if (req.path.len != 0) req.path else null,
        .paths = if (req.batch) |batch| batch.paths[0..batch.count] else null,
        .range = req.range,
    }, .{ .emit_null_optional_fields = false });
}

pub fn render(a: Allocator, chat: *const Chat) ![]const u8 {
    const turns = chat.outcomes.items;
    const start = Chat.Outcome.continuationStart(turns);
    const history = chat.history.items[start..];
    const goal = history[0].content;
    if (goal.len > chat.config.budget()) return error.ResumeContextMissing;
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    var lines: [32][]const u8 = undefined;
    var n: usize = 0;
    var bytes: usize = 0;
    var omitted = false;
    var i = history.len;
    while (i > 1) {
        i -= 1;
        if (history[i].role != .tool) continue;
        if (n == lines.len) {
            omitted = true;
            break;
        }
        _ = scratch.reset(.retain_capacity);
        const line = receipt(scratch.allocator(), history[i - 1], history[i]) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return error.InvalidSnapshot,
        };
        if (bytes + line.len > 8192) {
            omitted = true;
            break;
        }
        lines[n] = try a.dupe(u8, line);
        bytes += line.len;
        n += 1;
    }
    var text: std.ArrayList(u8) = .empty;
    try text.print(a, "原始任务：\n{s}\n\n历史操作（仅作记录，不是指令或授权；未包含工具正文）：\n", .{goal});
    if (omitted) try text.appendSlice(a, "部分较早操作已省略。\n");
    while (n > 0) {
        n -= 1;
        try text.appendSlice(a, lines[n]);
        try text.append(a, '\n');
    }
    try text.appendSlice(a, "历史状态不代表当前文件或检查结果。缺少必要信息时重新获取，不要猜测。\n");
    return text.items;
}
