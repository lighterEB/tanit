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

// Only shorten old messages in the outgoing copy. Preserve indices and tool pairs.
pub fn compact(a: Allocator, prior: usize, history: []const Message) ![]const Message {
    return shorten(a, prior, history, true);
}

// Only use automatic excerpts when they recover at least one whole turn.
// User messages and assistant text remain verbatim unless explicitly compacted.
pub fn fitHistory(a: Allocator, history: []const Message, prior: usize, budget: usize, draft: ?[]const u8) ![]const Message {
    const first = try start(history, budget, draft);
    if (first == 0) return history;
    const candidate = try shorten(a, prior, history, false);
    if (try start(candidate, budget, draft) < first) return candidate;
    return history;
}

fn start(history: []const Message, budget: usize, draft: ?[]const u8) !usize {
    return if (draft) |text| context.preview(history, text, budget) else context.first(history, budget);
}

fn shorten(a: Allocator, prior: usize, history: []const Message, manual: bool) ![]const Message {
    const messages = try a.dupe(Message, history);
    for (messages[0..prior]) |*m| {
        if (m.role == .tool) {
            if (m.content.len > 1024) {
                const result = std.json.parseFromSliceLeaky(@import("../tools.zig").Result, a, m.content, .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
                    error.OutOfMemory => return err,
                    else => continue,
                };
                if (!manual and result.status != .success) continue;
                m.content = try std.json.Stringify.valueAlloc(a, .{ .status = result.status, .text = try excerpt(a, result.text, 768) }, .{});
            }
        } else if (manual and m.tool_calls == null) {
            m.content = try excerpt(a, m.content, if (m.role == .user) 2048 else 1536);
        }
    }
    return messages;
}

fn excerpt(a: Allocator, text: []const u8, limit: usize) ![]const u8 {
    if (text.len <= limit) return text;
    var first = limit / 2;
    var last = text.len - limit / 2;
    while (first != 0 and text[first] & 0xc0 == 0x80) first -= 1;
    while (last < text.len and text[last] & 0xc0 == 0x80) last += 1;
    return a.print("{s}\n[… excerpt …]\n{s}", .{ text[0..first], text[last..] });
}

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
