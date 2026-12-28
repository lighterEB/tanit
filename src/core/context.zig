const std = @import("std");
const Message = @import("provider.zig").Message;
const Allocator = std.mem.Allocator;

// A byte bound on encoded messages, not a provider-specific token count.
pub const default_kib = 128;
pub const choices = [_]u16{ 32, default_kib, 512 };

fn size(message: Message) usize {
    // Invalid UTF-8 serializes as a byte array, not a JSON string.
    if (message.role != .tool and message.tool_calls == null and message.tool_call_id == null and
        std.unicode.utf8ValidateSlice(message.content))
    {
        const envelope = "{\"role\":\"\",\"content\":\"\"}".len + @tagName(message.role).len;
        var bytes = envelope + message.content.len;
        for (message.content) |byte| switch (byte) {
            '"', '\\', 0x08, 0x0c, '\n', '\r', '\t' => bytes += 1,
            else => if (byte < 0x20) {
                bytes += 5; // Six bytes for \u00XX instead of one.
            },
        };
        return bytes;
    }
    var buf: [256]u8 = undefined;
    var count = std.Io.Writer.Discarding.init(&buf);
    std.json.Stringify.value(message, .{ .emit_null_optional_fields = false }, &count.writer) catch unreachable;
    return @intCast(count.fullCount());
}

pub fn fitsUser(text: []const u8, budget: usize) bool {
    return text.len <= budget and size(.{ .role = .user, .content = text }) + 2 <= budget;
}

pub fn preview(messages: []const Message, draft: []const u8, budget: usize) !usize {
    if (draft.len > budget) return error.ContextTooLarge;
    const added = size(.{ .role = .user, .content = draft }) + 1;
    if (added + 1 > budget) return error.ContextTooLarge;
    return first(messages, budget - added) catch messages.len;
}

// Keep a contiguous suffix beginning at a user message. An assistant call
// and its result must never become orphans when pruning an older turn.
pub fn first(messages: []const Message, budget: usize) !usize {
    var used: usize = 1;
    var index = messages.len;
    var start: ?usize = null;
    while (index > 0) {
        index -= 1;
        const message = messages[index];
        if (message.content.len > budget) break;
        used += size(message) + 1;
        if (used > budget) break;
        if (message.role == .user) start = index;
    }
    return start orelse error.ContextTooLarge;
}

// Message indexes refer to the durable transcript. Never store authorization,
// URL paths, headers, or another copy of prompt/tool content in this record.
pub const Sent = struct {
    first: usize,
    end: usize,
    body_bytes: usize,
    model: []const u8,
    destination: []const u8,
    tools: bool,
    usage: ?@import("provider.zig").Usage = null,

    pub fn clone(r: Sent, a: Allocator) !Sent {
        var copy = r;
        copy.model = try a.dupe(u8, r.model);
        errdefer a.free(copy.model);
        copy.destination = try a.dupe(u8, r.destination);
        return copy;
    }

    pub fn deinit(r: Sent, a: Allocator) void {
        a.free(r.model);
        a.free(r.destination);
    }
};

test "context omits whole turns and counts escaped JSON including delimiters" {
    const messages = [_]Message{
        .{ .role = .user, .content = "较早的对话" },
        .{ .role = .assistant, .content = "之前的回复" },
        .{ .role = .user, .content = "读取\n文件" },
        .{ .role = .assistant, .content = "", .tool_calls = &.{.{ .id = "c", .function = .{ .name = "read_file", .arguments = "{\"path\":\"x\"}" } }} },
        .{ .role = .tool, .content = "结果", .tool_call_id = "c" },
    };
    const bytes = try std.json.Stringify.valueAlloc(std.testing.allocator, messages[2..], .{ .emit_null_optional_fields = false });
    defer std.testing.allocator.free(bytes);
    try std.testing.expectEqual(2, try first(&messages, bytes.len));
    try std.testing.expectError(error.ContextTooLarge, first(&messages, bytes.len - 1));
    try std.testing.expectEqual(0, try first(&messages, default_kib * 1024));

    const draft = Message{ .role = .user, .content = "继续\n检查" };
    const combined = try std.json.Stringify.valueAlloc(std.testing.allocator, messages[2..].* ++ .{draft}, .{ .emit_null_optional_fields = false });
    defer std.testing.allocator.free(combined);
    try std.testing.expectEqual(2, try preview(&messages, draft.content, combined.len));
    try std.testing.expectEqual(messages.len, try preview(&messages, draft.content, combined.len - 1));
}

test "plain message sizes match JSON for controls, escaping, Unicode and invalid bytes" {
    var ascii: [128]u8 = undefined;
    for (&ascii, 0..) |*byte, i| byte.* = @intCast(i);
    const inputs = [_][]const u8{ "", &ascii, "中文🙂\u{2028}\n\"\\/", "\xff", &@as([300]u8, @splat('\n')) };
    for (inputs) |text| {
        inline for (.{ .user, .assistant }) |role| {
            const message = Message{ .role = role, .content = text };
            const encoded = try std.json.Stringify.valueAlloc(std.testing.allocator, message, .{ .emit_null_optional_fields = false });
            defer std.testing.allocator.free(encoded);
            try std.testing.expectEqual(encoded.len, size(message));
            if (role == .user) {
                try std.testing.expect(fitsUser(text, encoded.len + 2));
                try std.testing.expect(!fitsUser(text, encoded.len + 1));
            }
        }
    }
}
