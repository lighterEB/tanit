const std = @import("std");
const provider = @import("provider.zig");
const tools = @import("tools.zig");
const Call = @import("calls.zig").Call;
const Message = provider.Message;

pub const max_calls = 4;
pub const Approval = struct { request: tools.Request, round: usize };

// The request task owns the transcript. Only complete pairs are published to the UI.
pub fn run(j: anytype) !void {
    const arena = j.arena.allocator();
    var transcript: std.ArrayList(Message) = .empty;
    try transcript.ensureTotalCapacity(arena, j.messages.len + max_calls * 2);
    transcript.appendSliceAssumeCapacity(j.messages);
    var round: usize = 0;
    var context: tools.Context = .{ .env = j.command_env };
    while (true) {
        try j.io.checkCancel();
        if (j.stop.isSet()) return error.Canceled;
        const call = try provider.stream(j.io, j.allocator, j.uri, j.key, j.model, transcript.items, j) orelse return;
        if (!j.tools) return error.ToolsDisabled;
        if (round >= max_calls) return error.ToolLimit;
        for (transcript.items[j.messages.len..]) |message| {
            if (message.tool_call_id) |id| if (std.mem.eql(u8, id, call.id)) return error.DuplicateCall;
        }
        const req = tools.Request.parse(arena, call) catch |err| switch (err) {
            error.OutOfMemory, error.UnknownTool, error.InvalidPath => return err,
            else => return error.InvalidToolCall,
        };
        if (j.read_once) |path| {
            if (req.kind != .read or !std.mem.eql(u8, path, req.path)) return error.ToolDenied;
        }
        round += 1;
        const approved = try j.ask(.{ .request = req, .round = round });
        if (j.stop.isSet()) return error.Canceled;
        const output = if (approved) context.execute(req, j.io, arena, j.project) catch |err| switch (err) {
            error.Canceled => tools.Result{ .status = .canceled, .text = "操作已中断，请检查项目中的实际变更。" },
            else => return err,
        } else tools.Result{ .status = .denied, .text = "用户拒绝了本次操作，未执行工具。" };
        const assistant = try (Message{ .role = .assistant, .content = j.round_text.items, .tool_calls = &[_]Call{call} }).clone(arena);
        const result = Message{ .role = .tool, .tool_call_id = assistant.tool_calls.?[0].id, .content = try std.json.Stringify.valueAlloc(arena, output, .{}) };
        transcript.appendAssumeCapacity(assistant);
        transcript.appendAssumeCapacity(result);
        j.publish(assistant, result);
        if (j.read_once != null) j.tools = false;
        j.builder.deinit(j.allocator);
        j.builder = .{};
        j.round_text.clearRetainingCapacity();
        if (!approved) return error.ToolDenied;
        if (output.status == .canceled) return error.Canceled;
        if (j.read_once != null and output.status == .failed) return error.ReadFailed;
    }
}
