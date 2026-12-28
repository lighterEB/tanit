// zig run -O fast src/core/context_bench.zig
const std = @import("std");
const context = @import("context.zig");
const Message = @import("provider.zig").Message;

pub fn main(init: std.process.Init) !void {
    var history: [2048]Message = undefined;
    for (&history, 0..) |*message, i| {
        message.* = if (i % 2 == 0)
            .{ .role = .user, .content = "请检查 \"src/main.zig\" 中的错误。\n请说明原因和修复方法。" }
        else
            .{ .role = .assistant, .content = "检查结果：\n文件路径中的反斜杠需要转义。示例：C:\\project\\main.zig\n请重新运行测试，确认结果。" };
    }
    const draft = "继续检查\n下一步";
    const iterations = 100;
    inline for (.{ "first", "preview" }) |name| {
        var samples: [11]i96 = undefined;
        var checksum: usize = 0;
        for (0..samples.len + 1) |round| {
            const start = std.Io.Timestamp.now(init.io, .awake);
            for (0..iterations) |i| {
                const budget = 128 * 1024 - i * 17;
                checksum += if (comptime std.mem.eql(u8, name, "first"))
                    try context.first(&history, budget)
                else
                    try context.preview(&history, draft, budget);
            }
            const elapsed = start.durationTo(.now(init.io, .awake)).toNanoseconds();
            if (round != 0) samples[round - 1] = elapsed;
        }
        std.mem.sort(i96, &samples, {}, std.sort.asc(i96));
        std.debug.print("{s}: median {d} ns/scan, checksum {d}\n", .{ name, @divTrunc(samples[samples.len / 2], iterations), checksum });
    }
}
