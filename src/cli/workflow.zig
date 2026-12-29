//! Terminal preview and timeout-phase rendering for runtime workflow overlays.
const std = @import("std");
const workflow = @import("../runtime/workflow.zig");
const Turn = @import("turn.zig");

pub fn preview(t: Turn) !void {
    const rt = t.runtime;
    const terminal = std.Io.File.stderr();
    if (rt.capacity) |capacity| {
        var buf: [192]u8 = undefined;
        try terminal.writeStreamingAll(rt.chat.io, try std.fmt.bufPrint(&buf, "模型策略 · 声明容量 {d} Token · 每次输出上限 {d} Token\n", .{ capacity, rt.policy.max_output_tokens.? }));
    }
    if (rt.guidance.len == 0 and (rt.template.len == 0 or rt.chat.sent_requests.items.len != 0))
        return terminal.writeStreamingAll(rt.chat.io, "没有选择用户指令、角色、目录指令或模板。\n");
    const safeWrite = @import("skills.zig").safeWrite;
    try safeWrite(rt.chat.io, terminal, rt.chat.allocator, rt.guidance);
    if (rt.chat.sent_requests.items.len == 0) try safeWrite(rt.chat.io, terminal, rt.chat.allocator, rt.template);
}

pub fn timeout(io: std.Io, phase: []const u8) !void {
    const label = workflow.timeoutPhaseLabel(phase) orelse return;
    var buf: [128]u8 = undefined;
    try std.Io.File.stderr().writeStreamingAll(io, try std.fmt.bufPrint(&buf, "超时时所处阶段：{s}。\n", .{label}));
}
