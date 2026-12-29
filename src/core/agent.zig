const std = @import("std");
const provider = @import("provider.zig");
const tools = @import("tools.zig");
const Call = @import("calls.zig").Call;
const Message = provider.Message;

pub const max_calls = 4;
pub const hard_max_calls = 16;
pub const Approval = struct { request: tools.Request, round: usize, id: []const u8 };
pub const Verification = enum { missing, passed, failed, stale };

// Parsed arguments live in the job arena, independent of call IDs and JSON formatting.
fn sameRequest(a: tools.Request, b: tools.Request) bool {
    if (a.kind != b.kind) return false;
    if (a.batch) |left| {
        const right = b.batch orelse return false;
        if (left.count != right.count) return false;
        for (0..left.count) |i| if (!std.mem.eql(u8, left.paths[i], right.paths[i])) return false;
        return true;
    }
    if (b.batch != null) return false;
    return switch (a.kind) {
        .command => std.mem.eql(u8, a.script, b.script),
        .search => a.lookup.?.mode == b.lookup.?.mode and std.mem.eql(u8, a.lookup.?.query, b.lookup.?.query),
        .read, .create, .edit => std.mem.eql(u8, a.path, b.path) and
            std.mem.eql(u8, a.before, b.before) and std.mem.eql(u8, a.after, b.after),
    };
}

// The request task owns the transcript. Only complete pairs are published to the UI.
pub fn run(j: anytype) !void {
    const arena = j.arena.allocator();
    var window = try @import("context.zig").Window.init(j.messages, j.budget);
    const initial = window.start;
    var transcript: std.ArrayList(Message) = .empty;
    var round: usize = 0;
    var context: tools.Context = .{ .env = j.command_env };
    var last_failed: ?tools.Request = null;
    while (true) {
        try j.io.checkCancel();
        if (j.stop.isSet()) return error.Canceled;
        const selected = if (round == 0) j.messages[initial..] else transcript.items[window.start - initial ..];
        if (j.remaining_output) |remaining| {
            if (remaining == 0) return error.OutputBudgetExceeded;
            j.max_output_tokens = @min(j.max_output_tokens orelse remaining, remaining);
        }
        const response = try provider.stream(j.io, j.allocator, j.uri, j.key, j.model, selected, window.start, j);
        if (j.remaining_output) |remaining| {
            const usage = j.requests[j.sent_count - 1].usage orelse return error.OutputUsageMissing;
            const spent = usage.completion_tokens orelse return error.OutputUsageMissing;
            if (spent > j.max_output_tokens.?) return error.OutputBudgetExceeded;
            j.remaining_output = remaining - @as(u32, @intCast(spent));
        }
        const call = response orelse {
            if (j.verification) |state| switch (state) {
                .passed => {},
                .failed => return error.CheckFailed,
                .missing, .stale => return error.CheckRequired,
            };
            return;
        };
        if (j.remaining_output == 0) return error.OutputBudgetExceeded;
        if (!j.tools) return error.ToolsDisabled;
        if (round >= j.max_tool_calls) return error.ToolLimit;
        if (round == 0) {
            try transcript.ensureTotalCapacityPrecise(arena, selected.len + j.max_tool_calls * 2);
            transcript.appendSliceAssumeCapacity(selected);
        }
        for (transcript.items[j.messages.len - initial ..]) |message| {
            if (message.tool_call_id) |id| if (std.mem.eql(u8, id, call.id)) return error.DuplicateCall;
        }
        const req = tools.Request.parse(arena, call) catch |err| switch (err) {
            error.OutOfMemory, error.UnknownTool, error.InvalidPath => return err,
            else => {
                j.expected_tool = tools.signature(call.function.name);
                return error.InvalidToolCall;
            },
        };
        if (!j.enabled.contains(req.kind)) return error.ToolDenied;
        if (req.batch != null and !j.batch_read) return error.ToolDenied;
        if (j.read_once) |path| {
            if (req.kind != .read or !std.mem.eql(u8, path, req.path)) return error.ToolDenied;
        }
        if (last_failed) |failed| {
            if (sameRequest(failed, req)) return error.RepeatedToolFailure;
        }
        const cost = if (req.batch) |batch| batch.count else 1;
        if (cost > j.max_tool_calls - round) return error.ToolLimit;
        var approved = true;
        for (0..cost) |index| {
            round += 1;
            const operation = if (req.batch) |batch|
                tools.Request{ .kind = .read, .path = batch.paths[index] }
            else
                req;
            if (!try j.ask(.{ .request = operation, .round = round, .id = call.id })) {
                approved = false;
                break;
            }
            if (j.stop.isSet()) return error.Canceled;
        }
        if (j.stop.isSet()) return error.Canceled;
        const output = if (approved) context.execute(req, j.io, arena, j.project) catch |err| switch (err) {
            error.Canceled => tools.Result{ .status = .canceled, .text = "操作已中断，请检查项目中的实际变更。" },
            else => return err,
        } else tools.Result{ .status = .denied, .text = "用户拒绝了本次操作，未执行工具。" };
        if (output.status == .failed) j.tool_failures += 1;
        if (req.kind == .read and output.status == .success) j.files_read += cost;
        if (j.required_check) |check| {
            if (req.kind == .command and std.mem.eql(u8, req.script, check) and approved) {
                j.verification = if (output.status == .success) .passed else .failed;
            } else if (approved and j.verification == .passed and
                (req.kind == .command or req.kind == .edit or req.kind == .create))
            {
                j.verification = .stale;
            }
        }
        const assistant = try (Message{
            .role = .assistant,
            .content = j.round_text.items,
            .tool_calls = &[_]Call{call},
        }).clone(arena);
        const result = Message{
            .role = .tool,
            .tool_call_id = assistant.tool_calls.?[0].id,
            .content = try std.json.Stringify.valueAlloc(arena, output, .{}),
        };
        try j.publish(assistant, result);
        if (j.read_once != null) j.tools = false;
        j.builder.deinit(j.allocator);
        j.builder = .{};
        j.round_text.clearRetainingCapacity();
        if (!approved) return error.ToolDenied;
        if (output.status == .canceled) return error.Canceled;
        if (j.read_once != null and output.status == .failed) return error.ReadFailed;
        last_failed = if (output.status == .failed) req else null;
        transcript.appendAssumeCapacity(assistant);
        transcript.appendAssumeCapacity(result);
        window.extend(j.messages, &.{ assistant, result }) catch |err| {
            if (!j.compact_results) return err;
            const pairs = transcript.items[j.messages.len - initial ..];
            const originals = j.pairs[0..j.published];
            j.compacted = try @import("context.zig").rebalance(arena, &window, j.messages, originals, pairs);
        };
    }
}
