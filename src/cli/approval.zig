const std = @import("std");
const Io = std.Io;
const Chat = @import("../core/chat.zig");
const Approval = @import("../core/agent.zig").Approval;

fn answer(io: Io, code: []const u8, done: *Io.Event) bool {
    defer done.set(io);
    var buf: [64]u8 = undefined;
    var reader = Io.File.stdin().readerStreaming(io, &buf);
    const line = reader.interface.takeDelimiterInclusive('\n') catch return false;
    return std.mem.eql(u8, std.mem.trimEnd(u8, line, "\r\n"), code);
}

pub fn confirm(chat: *Chat, approval: Approval, deadline: Io.Timeout) !bool {
    const io = chat.io;
    if (chat.manager) |manager| {
        if (manager.active() and approval.request.kind == .command and approval.request.process == null) {
            try Io.File.stderr().writeStreamingAll(io, "后台进程仍在运行，本次检查不能作为最终验证。\n");
        }
    }
    const req = approval.request;
    const title: []const u8 = switch (req.kind) {
        .web => "访问公开网页并将结果发送给模型",
        .clock => "读取本机日期和时间",
        .js => "运行离线 JavaScript",
        .read => if (req.directory) "列出目录" else "读取文件",
        .search => "搜索项目",
        .edit => "替换文本",
        .create => "创建文件",
        .command => if (req.external != null) "将参数发送给已连接的 MCP 服务，结果会发送给模型" else if (req.process) |action| switch (action) {
            .start => "启动后台命令（非沙箱，可访问项目外文件和网络）",
            .output => "将后台输出发送给模型",
            .stop => "停止后台任务",
            .wait => "等待后台任务结束",
            .status => "查看后台任务状态",
        } else "执行命令（非沙箱，可访问项目外文件和网络）",
    };
    // Quote all untrusted terminal data, including control and bidi characters.
    const details = try std.json.Stringify.valueAlloc(chat.allocator, .{
        .project = chat.project,
        .destination = chat.sent_requests.last().?.destination,
        .action = req,
    }, .{ .escape_unicode = true, .emit_null_optional_fields = false });
    defer chat.allocator.free(details);
    var random: [3]u8 = undefined;
    io.random(&random);
    const code = std.fmt.bytesToHex(random, .lower);
    const question = try chat.allocator.print(
        "\n第 {d} 次操作：{s}\n{s}\n操作结果可能发送给模型。输入 {s} 并回车仅允许本次操作，其他输入拒绝：",
        .{ approval.round, title, details, code },
    );
    defer chat.allocator.free(question);
    try Io.File.stderr().writeStreamingAll(io, question);
    var done: Io.Event = .unset;
    var task = try io.concurrent(answer, .{ io, &code, &done });
    done.waitTimeout(io, deadline) catch |err| {
        _ = task.cancel(io);
        return err;
    };
    return task.await(io);
}
