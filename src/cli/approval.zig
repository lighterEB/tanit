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
    const req = approval.request;
    const title: []const u8 = switch (req.kind) {
        .read => "读取文件",
        .search => "搜索项目",
        .edit => "替换文本",
        .create => "创建文件",
        .command => "执行命令（非沙箱，可访问项目外文件和网络）",
    };
    // Quote all untrusted terminal data, including control and bidi characters.
    const details = try std.json.Stringify.valueAlloc(chat.allocator, .{
        .project = chat.project,
        .destination = chat.sent_requests.last().?.destination,
        .action = req,
    }, .{ .escape_unicode = true });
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
