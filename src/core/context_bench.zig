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
    const large: [16384]u8 = @splat('x');
    try compare(init.io, history[0..8], "结果");
    try compare(init.io, &history, "结果");
    try compare(init.io, &history, &large);
}

fn compare(bench_io: std.Io, history: []const Message, result: []const u8) !void {
    var messages: [2048 + 9]Message = undefined;
    @memcpy(messages[0..history.len], history);
    messages[history.len] = .{ .role = .user, .content = "继续" };
    const n = history.len + 1;
    inline for (0..4) |step| {
        const id = ([_][]const u8{ "a", "b", "c", "d" })[step];
        messages[n + step * 2] = .{ .role = .assistant, .content = "", .tool_calls = &.{.{ .id = id, .function = .{ .name = "read_file", .arguments = "{}" } }} };
        messages[n + step * 2 + 1] = .{ .role = .tool, .tool_call_id = id, .content = result };
    }
    var reference: usize = 0;
    inline for (.{ false, true }) |incremental| {
        var samples: [11]i96 = undefined;
        var checksum: usize = 0;
        for (0..12) |batch| {
            const start = std.Io.Timestamp.now(bench_io, .awake);
            for (0..40) |i| {
                const budget = 128 * 1024 - i * 17;
                var w = try context.Window.init(messages[0..n], budget);
                checksum += w.start + w.bytes;
                for (0..4) |step| {
                    const at = n + step * 2;
                    if (incremental) try w.extend(messages[0..n], messages[at..][0..2]) else w = try context.Window.init(messages[0 .. at + 2], budget);
                    checksum += w.start + w.bytes;
                }
            }
            if (batch > 0) samples[batch - 1] = @divTrunc(start.durationTo(.now(bench_io, .awake)).toNanoseconds(), 40);
        }
        if (!incremental) reference = checksum else if (checksum != reference) return error.WindowMismatch;
        std.mem.sort(i96, &samples, {}, std.sort.asc(i96));
        std.debug.print("history {d}, result {d}, incremental {}: median {d}, max {d} ns/5 steps, checksum {d}\n", .{ history.len, result.len, incremental, samples[5], samples[10], checksum });
    }
}
