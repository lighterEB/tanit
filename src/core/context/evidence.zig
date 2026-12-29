//! Only inspect current-turn pairs produced by the executor. Never infer a write
//! from different read contents: the change could have come from outside Tanit.
const std = @import("std");
const tools = @import("../tools.zig");
const Variant = @import("../tools/registry.zig").Variant;
const Message = @import("../provider.zig").Message;
const Evidence = @This();

path: []const u8,
text: ?[]const u8, // null is an acknowledged edit, not an empty file.

pub fn parse(a: std.mem.Allocator, assistant: Message, result: Message) !?Evidence {
    const calls = assistant.tool_calls orelse return null;
    if (calls.len != 1) return null;
    const variant = Variant.lookup(calls[0].function.name) orelse return null;
    if (variant != .read_file and variant.kind() != .edit) return null;
    const request = tools.Request.parse(a, calls[0]) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return null,
    };
    if (request.range != null) return null;
    const output = try std.json.parseFromSliceLeaky(tools.Result, a, result.content, .{});
    if (output.status != .success) return null;
    return .{ .path = request.path, .text = if (variant == .read_file) output.text else null };
}

pub fn reference(self: Evidence, later: []const ?Evidence) ?[]const u8 {
    const text = self.text orelse return null;
    var edited = false;
    for (later) |candidate| {
        const next = candidate orelse continue;
        if (!std.mem.eql(u8, self.path, next.path)) continue;
        const current = next.text orelse {
            edited = true;
            continue;
        };
        if (edited) return
        \\{"status":"success","text":"[修改前的旧版本，见后续读取]"}
        ;
        if (std.mem.eql(u8, text, current)) return
        \\{"status":"success","text":"[重复内容，见后文]"}
        ;
    }
    return null;
}
