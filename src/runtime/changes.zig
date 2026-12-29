//! Task workspace baseline tracking and host-agnostic change evidence analysis.
const std = @import("std");
const Chat = @import("../core/chat.zig");
const changes = @import("../core/changes.zig");
const workspace = @import("../core/workspace.zig");
const tools = @import("../core/tools.zig");
const Batch = @import("../core/read_batch.zig");
const Message = @import("../core/provider.zig").Message;
const recovery = @import("recovery.zig");
const Session = @import("session.zig");
const Allocator = std.mem.Allocator;
const Digest = [32]u8;

/// One in-memory baseline for the current task. Restored slices borrow Chat.restored.
pub const Tracking = struct {
    arena: std.heap.ArenaAllocator,
    base: ?changes.Baseline = null,

    pub fn deinit(self: *Tracking) void {
        self.arena.deinit();
    }

    pub fn install(self: *Tracking, next: *Tracking, session: ?*Session) void {
        std.mem.swap(Tracking, self, next);
        if (session) |s| s.changes = self.base;
    }
};

pub const DriftState = enum { changed, deleted, unverifiable };
pub const PathState = enum {
    matched,
    changed_after_write,
    changed_after_read,
    changed_unknown,
    deleted_unknown,
    partial_only,
    unverifiable,
};

pub const BaselineEntry = struct {
    path: []const u8,
    xy: ?[2]u8 = null,
    drift: ?DriftState = null,
};

pub const PathReport = struct {
    path: []const u8,
    writes: usize,
    intervening: bool,
    state: PathState,
};

pub const CurrentEntry = struct {
    path: []const u8,
    xy: ?[2]u8 = null,
    created_unknown_base: bool = false,
};

pub const Report = struct {
    has_task: bool = false,
    before_source: @FieldType(changes.Baseline, "source") = .unavailable,
    now_source: @FieldType(changes.Baseline, "source") = .unavailable,
    before_limited: bool = false,
    now_limited: bool = false,
    before_empty: bool = false,
    now_empty: bool = false,
    incomplete: bool = false,
    baseline_entries: []const BaselineEntry = &.{},
    path_reports: []const PathReport = &.{},
    current_entries: []const CurrentEntry = &.{},
};

fn digest(bytes: []const u8) Digest {
    var out: Digest = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &out, .{});
    return out;
}

const Evidence = struct {
    writes: usize = 0,
    saved: ?Digest = null,
    read: ?Digest = null,
    partial: bool = false,
    intervening: bool = false,
};
const Paths = std.StringArrayHashMapUnmanaged(Evidence);

fn evidence(a: Allocator, paths: *Paths, path: []const u8) !*Evidence {
    try changes.checkPath(path);
    if (paths.getPtr(path)) |item| return item;
    const stored = try a.dupe(u8, path);
    try paths.put(a, stored, .{});
    return paths.getPtr(stored).?;
}

fn noteRead(item: *Evidence, text: []const u8) !void {
    if (text.len > 65536) return error.InvalidRecord;
    const next = digest(text);
    if (item.read orelse item.saved) |previous| {
        if (!std.mem.eql(u8, &previous, &next)) item.intervening = true;
    }
    item.read = next;
}

fn collect(a: Allocator, scratch: Allocator, paths: *Paths, earlier: []const Message, assistant: Message, result: Message) !void {
    const calls = assistant.tool_calls orelse return error.InvalidRecord;
    if (assistant.role != .assistant or calls.len != 1) return error.InvalidRecord;
    const call = calls[0];
    if (!std.mem.eql(u8, call.id, result.tool_call_id orelse return error.InvalidRecord)) return error.InvalidRecord;
    if (try recovery.recordedWrite(scratch, assistant, result)) |req| {
        const item = try evidence(a, paths, req.path);
        item.writes += 1;
        item.read = null;
        item.saved = null;
        item.saved = digest(try recovery.expected(scratch, earlier, req));
        return;
    }
    const name = call.function.name;
    if (!std.mem.eql(u8, name, "read_file") and !std.mem.eql(u8, name, "read_files")) return;
    if (call.function.arguments.len > 128 * 1024 or result.content.len > 4 * 1024 * 1024) return error.InvalidRecord;
    const output = try std.json.parseFromSliceLeaky(tools.Result, scratch, result.content, .{});
    if (output.status != .success) return;
    const req = try tools.Request.parse(scratch, call);
    if (req.batch) |batch| {
        const files = try std.json.parseFromSliceLeaky([]Batch.File, scratch, output.text, .{});
        if (files.len != batch.count) return error.InvalidRecord;
        for (files, 0..) |file, n| {
            if (!std.mem.eql(u8, file.path, batch.paths[n]) or file.text.len > 65536) return error.InvalidRecord;
        }
        for (files) |file| try noteRead(try evidence(a, paths, file.path), file.text);
    } else {
        const item = try evidence(a, paths, req.path);
        if (req.range != null) item.partial = true else try noteRead(item, output.text);
    }
}

fn compare(io: std.Io, a: Allocator, root: []const u8, path: []const u8, item: Evidence) !PathState {
    const expected = if (item.writes > 0) item.saved else item.read;
    if (expected == null and item.partial and item.writes == 0) return .partial_only;
    const current = workspace.read(io, a, root, path) catch |err| switch (err) {
        error.OutOfMemory, error.Canceled => return err,
        error.FileNotFound => return .deleted_unknown,
        error.FileTooBig, error.BinaryFile => return if (expected != null) .changed_unknown else .unverifiable,
        else => return .unverifiable,
    };
    const saved = expected orelse return .unverifiable;
    if (std.mem.eql(u8, &saved, &digest(current))) return .matched;
    return if (item.writes > 0) .changed_after_write else .changed_after_read;
}

fn find(base: changes.Baseline, path: []const u8) ?changes.Entry {
    for (base.entries) |entry| if (std.mem.eql(u8, path, entry.path)) return entry;
    return null;
}

/// Analyze workspace drift against the baseline and recorded task reads/writes.
/// All returned slices are allocated from `a` (typically a caller-owned arena).
pub fn analyze(a: Allocator, chat: *const Chat, root: []const u8, base: ?changes.Baseline) !Report {
    if (root.len == 0) return error.MissingProject;
    const io = chat.io;
    const last = chat.outcomes.last() orelse return .{};
    const before = base orelse changes.Baseline{ .source = .unavailable };
    try changes.validate(before);
    var scratch = std.heap.ArenaAllocator.init(chat.allocator);
    defer scratch.deinit();
    const tmp = scratch.allocator();
    var paths: Paths = .empty;
    const history = chat.history.items[Chat.Outcome.continuationStart(chat.outcomes.items)..last.end];
    // Keep the newest evidence. Never let an invalid pair supply a save baseline.
    const start = history.len -| 512;
    var incomplete = start != 0;
    var boundary = start;
    for (history[start..], start..) |msg, i| {
        if (msg.role != .tool or i == start) continue;
        _ = scratch.reset(.retain_capacity);
        collect(a, tmp, &paths, history[@min(boundary, i - 1) .. i - 1], history[i - 1], msg) catch |err| {
            if (err == error.OutOfMemory) return err;
            incomplete = true;
            boundary = i + 1;
        };
    }
    const now = changes.capture(io, a, root, chat.command_env.system_root) catch |err| switch (err) {
        error.Canceled, error.OutOfMemory => return err,
        else => changes.Baseline{ .source = .unavailable },
    };
    var baseline_entries: std.ArrayList(BaselineEntry) = .empty;
    for (before.entries) |entry| {
        var drift: ?DriftState = null;
        if (entry.stamp) |previous| {
            const current = if (find(now, entry.path)) |match| match.stamp orelse {
                try baseline_entries.append(a, .{ .path = entry.path, .xy = entry.xy });
                continue;
            } else changes.stamp(io, root, entry.path) catch |err| {
                if (err == error.Canceled) return err;
                drift = if (err == error.FileNotFound) .deleted else .unverifiable;
                try baseline_entries.append(a, .{ .path = entry.path, .xy = entry.xy, .drift = drift });
                continue;
            };
            if (!std.meta.eql(previous, current)) drift = .changed;
        }
        try baseline_entries.append(a, .{ .path = entry.path, .xy = entry.xy, .drift = drift });
    }
    var path_reports: std.ArrayList(PathReport) = .empty;
    for (paths.keys(), paths.values()) |path, item| {
        _ = scratch.reset(.retain_capacity);
        try path_reports.append(a, .{
            .path = path,
            .writes = item.writes,
            .intervening = item.intervening,
            .state = try compare(io, tmp, root, path, item),
        });
    }
    var current_entries: std.ArrayList(CurrentEntry) = .empty;
    for (now.entries) |entry| {
        if (entry.xy) |xy| {
            try current_entries.append(a, .{ .path = entry.path, .xy = xy });
        } else {
            if (before.source != .files or find(before, entry.path) != null) continue;
            try current_entries.append(a, .{ .path = entry.path, .created_unknown_base = before.limited });
        }
    }
    return .{
        .has_task = true,
        .before_source = before.source,
        .now_source = now.source,
        .before_limited = before.limited,
        .now_limited = now.limited,
        .before_empty = before.source == .git and !before.limited and before.entries.len == 0,
        .now_empty = now.source == .git and !now.limited and now.entries.len == 0,
        .incomplete = incomplete,
        .baseline_entries = baseline_entries.items,
        .path_reports = path_reports.items,
        .current_entries = current_entries.items,
    };
}
