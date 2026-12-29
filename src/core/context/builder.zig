//! Separate persisted user input from the transient context approved for one turn.
const std = @import("std");
const context = @import("../context.zig");
const Message = @import("../provider.zig").Message;
const Allocator = std.mem.Allocator;

pub const Input = struct {
    prefix: []const u8,
    prompt: []const u8,
    check: ?[]const u8,
    require_repro: bool,

    pub fn compose(input: Input, arena: Allocator) ![]const u8 {
        if (!std.unicode.utf8ValidateSlice(input.prompt) or std.mem.trim(u8, input.prompt, " \t\r\n").len == 0)
            return error.EmptyMessage;
        if (input.check) |check| {
            const reproduce = "{s}{s}\n\n首次工具调用必须使用 run_command 原样执行以下命令，确认退出码为 1：\n{s}\n" ++
                "复现后请完整读取再修改。最后重新执行同一命令并确认通过。";
            const verify = "{s}{s}\n\n完成前请在最后一次修改后使用 run_command 执行以下确切命令并确认成功：\n{s}";
            const args = .{ input.prefix, input.prompt, check };
            return if (input.require_repro) arena.print(reproduce, args) else arena.print(verify, args);
        }
        if (input.require_repro) return error.InvalidArguments;
        if (input.prefix.len == 0) return input.prompt;
        return std.mem.concat(arena, u8, &.{ input.prefix, input.prompt });
    }
};

// The job borrows the original messages and owns only the overlay. No concatenation
// or history copy is needed for ordinary turns without an approved brief.
pub fn overlay(arena: Allocator, history: []const Message, extra: []const u8, budget: usize) ![]const Message {
    if (extra.len == 0) return history;
    const last = history.len - 1;
    const prompt = history[last].content;
    if (extra.len > budget -| prompt.len) return error.ContextTooLarge;
    const wire = try std.mem.concat(arena, u8, &.{ extra, prompt });
    if (!context.fitsUser(wire, budget)) return error.ContextTooLarge;
    const messages = try arena.dupe(Message, history);
    messages[last].content = wire;
    return messages;
}
