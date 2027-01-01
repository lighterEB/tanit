//! Background process operations require individual approvals and a task-local handle.
const std = @import("std");
const tools = @import("../tools.zig");
const Allocator = std.mem.Allocator;

fn run(ctx: *tools.Context, req: tools.Request, a: Allocator) ![]const u8 {
    const manager = ctx.manager orelse return error.ToolsDisabled;
    const action = req.process.?;
    if (action == .start) {
        const id = try manager.start(ctx.task_id, req.script, ctx.command_timeout);
        return a.print("已提交后台任务 #{d}。请等待完成；输出需要单独授权。", .{id});
    }
    return manager.access(ctx.task_id, req.process_id.?, switch (action) {
        .start => unreachable,
        .wait => .wait,
        .output => .output,
        .stop => .stop,
        .status => .status,
    }, a);
}

pub fn execute(ctx: *tools.Context, req: tools.Request, a: Allocator) !tools.Result {
    const text = run(ctx, req, a) catch |err| switch (err) {
        error.OutOfMemory, error.Canceled => return err,
        error.JobCleanupFailed => return .{ .status = .failed, .uncertain = true, .text = "后台进程清理未确认，请核对项目与进程状态。" },
        error.TooManyJobs => return .{ .status = .failed, .text = "后台并发已达上限，请先等待或停止已有进程。" },
        error.JobHistoryFull => return .{ .status = .failed, .text = "本次会话的后台进程记录已满。" },
        else => return .{ .status = .failed, .text = if (req.process == .start)
            "后台任务未启动，请检查命令、项目目录和并发限制。"
        else
            "无法访问该后台任务，请确认编号属于本次任务。" },
    };
    return .{ .status = .success, .text = text };
}
