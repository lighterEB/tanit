//! Shared turn records and validation. The two hosts retain their own disk envelopes.
const std = @import("std");
const Message = @import("provider.zig").Message;
const Task = @import("task.zig");
const Chat = @import("chat.zig");

pub const max_bytes = 32 * 1024 * 1024;

pub const Outcome = struct {
    end: usize,
    kind: enum { complete, stopped, truncated, denied, tool_limit, context_limit, failed },
    http_status: u16 = 0,
    failure_kind: ?enum { empty, stream, provider, tool } = null,
    verification: ?@import("agent.zig").Verification = null,
    tool_failures: ?usize = null,
    continued: ?bool = null,
    task: ?Task = null,
    pause: ?enum { requests, output, timeout, task_timeout, no_progress, uncertain, invalid_call, connection } = null,

    pub fn continuationStart(turns: []const Outcome) usize {
        if (turns.len == 0) return 0;
        var index = turns.len - 1;
        while (index > 0 and turns[index].continued == true) index -= 1;
        return if (index == 0) 0 else turns[index - 1].end;
    }

    pub fn resumable(self: Outcome) bool {
        if (self.kind == .failed and self.http_status != 0) {
            return switch (@import("provider.zig").httpFailure(self.http_status)) {
                .rate_limit, .unavailable => true,
                .auth, .other => false,
            };
        }
        if (self.kind == .failed and self.failure_kind != null) return true;
        return self.kind == .stopped or self.kind == .tool_limit or self.kind == .context_limit;
    }

    pub fn capture(chat: *const Chat, reason: ?anyerror) Outcome {
        const connection_failed = chat.max_tool_calls == null and (if (reason) |err| switch (err) {
            error.ConnectionRefused, error.NetworkUnreachable, error.ProxyConnectionFailed, error.EndOfStream, error.ConnectionResetByPeer => true,
            else => false,
        } else false);
        return .{
            .failure_kind = if (reason) |err| switch (err) {
                error.EmptyResponse => .empty,
                error.InvalidStream, error.StreamTooLong => .stream,
                error.ProviderError, error.UnsupportedFinish => .provider,
                error.InvalidToolCall, error.UnknownTool, error.IncompleteToolCall, error.DuplicateCall => .tool,
                else => null,
            } else null,
            .continued = if (chat.continuing) true else null,
            .task = chat.taskSnapshot(),
            .end = chat.history.items.len,
            .pause = if (connection_failed) .connection else if (reason) |err| switch (err) {
                error.RequestLimit => .requests,
                error.OutputBudgetExceeded => .output,
                error.Timeout => .timeout,
                error.TaskTimeout => .task_timeout,
                error.NoProgress, error.RepeatedToolFailure => .no_progress,
                error.UnconfirmedOperation => .uncertain,
                error.TextToolCall => .invalid_call,
                error.ModelIdleTimeout => .connection,
                else => null,
            } else null,
            .kind = if (connection_failed) .stopped else if (reason) |err| switch (err) {
                error.Canceled, error.RequestLimit, error.OutputBudgetExceeded, error.Timeout, error.TaskTimeout, error.NoProgress, error.RepeatedToolFailure, error.UnconfirmedOperation, error.TextToolCall, error.ModelIdleTimeout => .stopped,
                error.Truncated => .truncated,
                error.ToolDenied => .denied,
                error.ToolLimit, error.TaskOperationLimit => .tool_limit,
                error.ModelRequestTooLarge, error.ContextTooLarge => .context_limit,
                else => .failed,
            } else .complete,
            .http_status = chat.http_status,
            .verification = chat.verification,
            .tool_failures = if (chat.checkpoint_pairs) chat.tool_failures else null,
        };
    }
};

pub const Coverage = enum { complete, legacy_or_active };

// CLI suffixes store absolute offsets. Desktop history can predate outcome tracking
// or include an unfinished last turn; do not manufacture records for the missing prefix.
pub fn validate(messages: []const Message, turns: []const Outcome, offset: usize, coverage: Coverage) !void {
    if (messages.len != 0 and messages[0].role != .user) return error.InvalidSnapshot;
    var previous: usize = 0;
    for (turns) |turn| {
        if (turn.end <= offset) return error.InvalidSnapshot;
        const end = turn.end - offset;
        if (end <= previous or end > messages.len) return error.InvalidSnapshot;
        if (end < messages.len and messages[end].role != .user) return error.InvalidSnapshot;
        if (coverage == .complete) {
            for (messages[previous + 1 .. end]) |m| if (m.role == .user) return error.InvalidSnapshot;
        }
        if (turn.pause != null and turn.kind != .stopped) return error.InvalidSnapshot;
        previous = end;
    }
    if (coverage == .complete and (turns.len == 0 or previous != messages.len)) return error.InvalidSnapshot;
    var pending: ?[]const u8 = null;
    for (messages) |m| {
        if (m.image) |url| {
            if (m.role != .user or url.len > 6 * 1024 * 1024 or !(std.mem.startsWith(u8, url, "data:image/png;base64,") or std.mem.startsWith(u8, url, "data:image/jpeg;base64,"))) return error.InvalidSnapshot;
        }
        if (!std.unicode.utf8ValidateSlice(m.content)) return error.InvalidSnapshot;
        if (pending) |id| {
            if (m.role != .tool or !std.mem.eql(u8, m.tool_call_id orelse return error.InvalidSnapshot, id))
                return error.InvalidSnapshot;
            pending = null;
        } else if (m.role == .tool or m.tool_call_id != null) return error.InvalidSnapshot;
        if (m.tool_calls) |items| {
            if (items.len != 1 or m.role != .assistant or items[0].id.len == 0) return error.InvalidSnapshot;
            pending = items[0].id;
        }
    }
    if (pending != null) return error.InvalidSnapshot;
}
