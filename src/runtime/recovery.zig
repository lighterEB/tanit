//! Local recovery evidence, not a claim about the current working tree.
const std = @import("std");
const Chat = @import("../core/chat.zig");
const tools = @import("../core/tools.zig");
const Message = @import("../core/provider.zig").Message;
const max_operations = @import("../core/agent.zig").hard_max_calls;
const workspace = @import("../core/workspace.zig");
const Batch = @import("../core/read_batch.zig");
const Allocator = std.mem.Allocator;

pub const WriteKind = enum { edit, create };
pub const FileState = enum { matched, changed, missing, unverifiable };

pub const WriteRecord = struct {
    kind: WriteKind,
    path: []const u8,
};

pub const FileCheck = struct {
    path: []const u8,
    state: FileState,
};

pub const Summary = struct {
    resumable: bool = false,
    incomplete: bool = false,
    writes: []const WriteRecord = &.{},
    checks: []const FileCheck = &.{},
};

pub fn recordedWrite(a: Allocator, assistant: Message, result: Message) !?tools.Request {
    const calls = assistant.tool_calls orelse return null;
    if (calls.len != 1 or result.role != .tool) return null;
    const call = calls[0];
    if (!std.mem.eql(u8, result.tool_call_id orelse return null, call.id)) return null;
    const name = call.function.name;
    if (!std.mem.eql(u8, name, "edit_file") and !std.mem.eql(u8, name, "edit_file_many") and
        !std.mem.eql(u8, name, "create_file")) return null;
    if (call.function.arguments.len > 128 * 1024 or result.content.len > 128 * 1024) return error.InvalidRecord;
    const output = try std.json.parseFromSliceLeaky(tools.Result, a, result.content, .{});
    if (output.status != .success) return null;
    const req = try tools.Request.parse(a, call);
    // A restored path is untrusted host input, even when its JSON is valid.
    var chars = (try std.unicode.Utf8View.init(req.path)).iterator();
    while (chars.nextCodepoint()) |cp| switch (cp) {
        0x80...0x9f, 0x061c, 0x200b...0x200f, 0x2028...0x202e, 0x2066...0x2069, 0xfeff => return error.InvalidRecord,
        else => {},
    };
    return req;
}

// Rebuild only the last saved write, never from a model-supplied diff alone.
pub fn expected(a: Allocator, earlier: []const Message, req: tools.Request) ![]const u8 {
    if (req.kind == .create) return req.after;
    return req.updated(a, try previousContent(a, earlier, req));
}

fn previousContent(a: Allocator, earlier: []const Message, req: tools.Request) ![]const u8 {
    var i = earlier.len;
    while (i >= 2) {
        i -= 1;
        const result = earlier[i];
        if (result.role == .user) return error.UnknownBaseline;
        if (result.role != .tool) continue;
        const calls = earlier[i - 1].tool_calls orelse return error.InvalidRecord;
        if (calls.len != 1 or earlier[i - 1].role != .assistant or !std.mem.eql(u8, calls[0].id, result.tool_call_id orelse return error.InvalidRecord)) return error.InvalidRecord;
        const call = calls[0];
        if (call.function.arguments.len > 128 * 1024) return error.InvalidRecord;
        const op = try tools.Request.parse(a, call);
        if (op.kind == .command) return error.UnknownBaseline;
        if (op.kind != .read) {
            if (std.mem.eql(u8, op.path, req.path)) return error.UnknownBaseline;
            continue;
        }
        const batch = op.batch;
        if (batch) |paths| {
            for (paths.paths[0..paths.count]) |path| {
                if (std.mem.eql(u8, path, req.path)) break;
            } else continue;
        } else if (!std.mem.eql(u8, op.path, req.path)) continue;
        if (op.range != null) return error.UnknownBaseline;
        if (result.content.len > 4 * 1024 * 1024) return error.InvalidRecord;
        const output = try std.json.parseFromSliceLeaky(tools.Result, a, result.content, .{});
        if (output.status != .success) return error.UnknownBaseline;
        const original = if (batch) |paths| blk: {
            const files = try std.json.parseFromSliceLeaky([]Batch.File, a, output.text, .{});
            if (files.len != paths.count) return error.InvalidRecord;
            var matched: ?[]const u8 = null;
            for (files, 0..) |file, n| {
                if (file.text.len > 65536 or !std.mem.eql(u8, file.path, paths.paths[n])) return error.InvalidRecord;
                if (std.mem.eql(u8, file.path, req.path)) matched = file.text;
            }
            break :blk matched orelse return error.UnknownBaseline;
        } else output.text;
        if (original.len > 65536) return error.InvalidRecord;
        return original;
    }
    return error.UnknownBaseline;
}

/// Offer a draft only for an edit backed by a complete read and a confirmed
/// write. Saving still compares the editor baseline to the current file.
pub fn undoDraft(a: Allocator, history: []const Message, path: []const u8, current: []const u8) ![]const u8 {
    var end = history.len;
    while (end >= 2) : (end -= 1) {
        const result = history[end - 1];
        if (result.role != .tool) continue;
        const request = (try recordedWrite(a, history[end - 2], result)) orelse continue;
        if (!std.mem.eql(u8, request.path, path)) continue;
        if (request.kind != .edit) return error.UnknownBaseline;
        const before = try previousContent(a, history[0 .. end - 2], request);
        if (!std.mem.eql(u8, try request.updated(a, before), current)) return error.FileChanged;
        return before;
    }
    return error.UnknownBaseline;
}

fn compare(
    io: std.Io,
    a: Allocator,
    root: []const u8,
    earlier: []const Message,
    req: tools.Request,
) !FileState {
    const baseline = expected(a, earlier, req) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return .unverifiable,
    };
    const current = workspace.read(io, a, root, req.path) catch |err| switch (err) {
        error.OutOfMemory, error.Canceled => return err,
        error.FileNotFound => return .missing,
        else => return .unverifiable,
    };
    return if (std.mem.eql(u8, baseline, current)) .matched else .changed;
}

/// Inspect recorded writes in the paused task and optionally verify latest states on disk.
/// All returned slices are allocated from `a` (typically a caller-owned arena).
pub fn inspect(a: Allocator, chat: *const Chat, check_root: ?[]const u8) !Summary {
    const last = chat.outcomes.last() orelse return .{};
    if (!last.resumable()) return .{};
    const turns = chat.outcomes.items;
    const start = Chat.Outcome.continuationStart(turns);
    const history = chat.history.items[start..last.end];
    // Keep the newest operations so older writes cannot supersede later ones.
    var from = history.len;
    var count: usize = 0;
    while (from > 0) {
        from -= 1;
        if (history[from].role != .tool) continue;
        if (count == max_operations * 4) {
            from += 1;
            break;
        }
        count += 1;
    }
    const messages = history[from..];
    var scratch = std.heap.ArenaAllocator.init(chat.allocator);
    defer scratch.deinit();
    var latest: std.StringArrayHashMapUnmanaged(usize) = .empty;
    defer latest.deinit(chat.allocator);
    var writes: std.ArrayList(WriteRecord) = .empty;
    var checks: std.ArrayList(FileCheck) = .empty;
    var incomplete = from != 0;
    for (messages, 0..) |msg, i| {
        if (msg.role != .tool or i == 0) continue;
        _ = scratch.reset(.retain_capacity);
        const tmp = scratch.allocator();
        const req = recordedWrite(tmp, messages[i - 1], msg) catch |err| {
            if (err == error.OutOfMemory) return err;
            incomplete = true;
            continue;
        } orelse continue;
        const path = try a.dupe(u8, req.path);
        try writes.append(a, .{
            .kind = if (req.kind == .create) .create else .edit,
            .path = path,
        });
        if (check_root != null) {
            try latest.put(chat.allocator, path, i);
        }
    }
    if (check_root) |root| {
        for (latest.values()) |i| {
            _ = scratch.reset(.retain_capacity);
            const tmp = scratch.allocator();
            const req = (try recordedWrite(tmp, messages[i - 1], messages[i])).?;
            const state = try compare(chat.io, tmp, root, messages[0 .. i - 1], req);
            try checks.append(a, .{
                .path = try a.dupe(u8, req.path),
                .state = state,
            });
        }
    }
    return .{
        .resumable = true,
        .incomplete = incomplete,
        .writes = writes.items,
        .checks = checks.items,
    };
}
