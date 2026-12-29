//! Thin CLI host adapter wiring runtime turn events to Output and approvals to terminal confirmation.
const std = @import("std");
const Io = std.Io;
const Chat = @import("../core/chat.zig");
const agent = @import("../core/agent.zig");
const Output = @import("output.zig");
pub const Runtime = @import("../runtime/turn.zig");
pub const Mode = Runtime.Mode;
const Turn = @This();

runtime: Runtime,
environ: *const std.process.Environ.Map,
mode: Output.Mode,

pub fn taskId(t: Turn, continuing: bool) usize {
    return t.runtime.taskId(continuing);
}

fn onEvent(ctx: *anyopaque, ev: Runtime.Event) !void {
    const out: *Output = @ptrCast(@alignCast(ctx));
    try out.handle(ev);
}

fn approve(_: *anyopaque, chat: *Chat, approval: agent.Approval, deadline: Io.Timeout) !bool {
    return @import("approval.zig").confirm(chat, approval, deadline);
}

pub fn run(t: Turn, prefix: []const u8, prompt: []const u8, mode: Mode) !void {
    var out: Output = .{
        .io = t.runtime.chat.io,
        .mode = t.mode,
        .buffer = .init(t.runtime.chat.allocator),
    };
    defer out.buffer.deinit();
    try t.runtime.run(prefix, prompt, mode, .{
        .ctx = &out,
        .onEvent = onEvent,
        .approve = approve,
    });
}
