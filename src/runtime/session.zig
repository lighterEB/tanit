const std = @import("std");
const Io = std.Io;
const Chat = @import("../core/chat.zig");
const sessions = @import("../core/session.zig");
const Brief = @import("brief.zig");
const Session = @This();
const permissions: Io.File.Permissions = if (@import("builtin").target.os.tag == .windows) .default_file else .fromMode(0o600);
const threshold = 1024 * 1024;
const Message = @import("../core/provider.zig").Message;

const Snapshot = struct {
    version: u8,
    origin: [32]u8,
    model: []const u8,
    role: ?[]const u8 = null,
    project: []const u8,
    messages: []const Message,
    outcomes: []const Chat.Outcome,
    changes: ?@import("../core/changes.zig").Baseline = null,
    merged: ?[16]u8 = null,
    brief: ?[]const Brief.Entry = null,
};

// A checkpoint replaces only the suffix since the last full snapshot. Outcome
// offsets stay absolute, including after a second interruption during recovery.
const Pending = struct {
    version: u8,
    id: [16]u8,
    base: Stamp,
    from: usize,
    awaiting_first_tool: ?bool = null,
    messages: []const Message,
    outcomes: []const Chat.Outcome,
    changes: ?@import("../core/changes.zig").Baseline = null,
};

const Stamp = struct {
    inode: Io.File.INode,
    size: u64,
    mtime: i96,
    ctime: i96,

    fn get(io: Io, path: []const u8) !?Stamp {
        const st = Io.Dir.cwd().statFile(io, path, .{ .follow_symlinks = false }) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return err,
        };
        if (st.kind != .file) return error.InvalidSnapshot;
        return .{ .inode = st.inode, .size = st.size, .mtime = st.mtime.nanoseconds, .ctime = st.ctime.nanoseconds };
    }
};

allow_transfer: bool,
path: []const u8,
pending_path: []const u8,
lock: Io.File,
baseline: ?Stamp = null,
pending: ?Stamp = null,
base_messages: usize = 0,
base_turns: usize = 0,
incremental: bool = false,
id: ?[16]u8 = null,
project: []const u8,
model: []const u8,
role: ?[]const u8,
brief: Brief = .{},
changes: ?@import("../core/changes.zig").Baseline = null,

fn restore(chat: *Chat, messages: []const Message, outcomes: []const Chat.Outcome) !void {
    try sessions.validate(messages, outcomes, chat.history.items.len, .complete);
    try chat.history.appendSlice(chat.allocator, messages);
    chat.restored_count = chat.history.items.len;
    try chat.outcomes.appendSlice(chat.allocator, outcomes);
}

fn load(s: *Session, chat: *Chat, comptime T: type, path: []const u8, stamp: Stamp) !void {
    if (stamp.size > sessions.max_bytes) return error.InvalidSnapshot;
    const file = try Io.Dir.cwd().openFile(chat.io, path, .{ .follow_symlinks = false });
    defer file.close(chat.io);
    if (chat.restored == null) chat.restored = .init(chat.allocator);
    const a = chat.restored.?.allocator();
    const bytes = try a.alloc(u8, @intCast(stamp.size));
    if (try file.readPositionalAll(chat.io, bytes, 0) != bytes.len) return error.InvalidSnapshot;
    const data = std.json.parseFromSliceLeaky(T, a, bytes, .{}) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return error.InvalidSnapshot,
    };
    if (data.version != 1) return error.InvalidSnapshot;
    if (comptime T == Snapshot) {
        if (!std.mem.eql(u8, s.role orelse "", data.role orelse "") or
            !std.mem.eql(u8, s.project, data.project)) return error.SessionMismatch;
        if (!s.allow_transfer and !chat.config.protocol.matchesService(chat.config.endpoint, data.origin))
            return error.SessionTransferRequired;
        chat.origin = chat.destination();
        s.incremental = std.mem.eql(u8, &data.origin, &chat.destination()) and std.mem.eql(u8, s.model, data.model);
        if (data.brief) |entries| {
            for (entries) |entry| try s.brief.add(chat.allocator, entry, false);
            if (data.messages.len == 0 and data.outcomes.len == 0) {
                if (data.merged != null or s.pending != null) return error.InvalidSnapshot;
                return;
            }
        }
        s.id = data.merged;
    } else {
        // A crash between replacing the main file and removing the suffix is harmless.
        if (s.id) |merged| if (std.mem.eql(u8, &merged, &data.id)) return;
        if (!std.meta.eql(data.base, s.baseline.?) or data.from != s.base_messages) return error.SessionConflict;
        if (stamp.size + s.baseline.?.size > sessions.max_bytes or data.messages.len == 0) return error.InvalidSnapshot;
        const last = data.messages[data.messages.len - 1].role;
        if (data.awaiting_first_tool orelse false) {
            if (last != .user or data.outcomes.len == 0) return error.InvalidSnapshot;
            const task = data.outcomes[data.outcomes.len - 1].task orelse return error.InvalidSnapshot;
            if (task.requests == 0) return error.InvalidSnapshot;
        } else if (last != .tool) return error.InvalidSnapshot;
        for (data.outcomes) |turn| if (turn.kind != .stopped) return error.InvalidSnapshot;
        s.id = data.id;
    }
    if (data.changes) |base| {
        if (s.project.len == 0) return error.InvalidSnapshot;
        try @import("../core/changes.zig").validate(base);
    }
    s.changes = data.changes;
    try restore(chat, data.messages, data.outcomes);
}

pub fn open(chat: *Chat, path: []const u8, root: []const u8, model: []const u8, role: ?[]const u8, allow_transfer: bool) !Session {
    const a = chat.allocator;
    const io = chat.io;
    const dir = Io.Dir.cwd();
    const lock_name = try a.print("{s}.lock", .{path});
    defer a.free(lock_name);
    const lock = try dir.createFile(io, lock_name, .{
        .truncate = false,
        .lock = .exclusive,
        .lock_nonblocking = true,
        .permissions = permissions,
    });
    errdefer lock.close(io);
    const pending_path = try a.print("{s}.pending", .{path});
    errdefer a.free(pending_path);
    var s: Session = .{ .allow_transfer = allow_transfer, .path = path, .pending_path = pending_path, .lock = lock, .project = root, .model = model, .role = role };
    errdefer s.brief.deinit(a);
    s.pending = try Stamp.get(io, pending_path);
    s.baseline = try Stamp.get(io, path);
    const stamp = s.baseline orelse {
        if (s.pending != null) return error.SessionConflict;
        return s;
    };
    try s.load(chat, Snapshot, path, stamp);
    s.incremental = s.incremental and chat.history.items.len != 0 and stamp.size >= threshold;
    s.base_messages = chat.history.items.len;
    s.base_turns = chat.outcomes.items.len;
    if (s.pending) |p| try s.load(chat, Pending, pending_path, p);
    try s.check(io);
    return s;
}

pub fn close(s: *Session, chat: *Chat) void {
    s.brief.deinit(chat.allocator);
    s.lock.close(chat.io);
    chat.allocator.free(s.pending_path);
}

pub fn save(s: *Session, chat: *Chat) !void {
    const pending = chat.job != null;
    if (pending) chat.outcomes.appendAssumeCapacity(Chat.Outcome.capture(chat, error.Canceled));
    defer if (pending) {
        _ = chat.outcomes.pop();
    };
    s.write(chat, pending) catch |err| return switch (err) {
        error.FileChanged, error.PathAlreadyExists, error.FileNotFound => error.SessionConflict,
        else => error.SessionSaveFailed,
    };
}

fn check(s: *const Session, io: Io) !void {
    if (!std.meta.eql(s.baseline, try Stamp.get(io, s.path)) or
        !std.meta.eql(s.pending, try Stamp.get(io, s.pending_path))) return error.FileChanged;
}

fn publish(s: *Session, io: Io, path: []const u8, replace: bool, value: anytype, limit: u64) !Stamp {
    var file = try Io.Dir.cwd().createFileAtomic(io, path, .{ .replace = replace, .permissions = permissions });
    defer file.deinit(io);
    var buffer: [32768]u8 = undefined;
    var writer = file.file.writer(io, &buffer);
    try std.json.Stringify.value(value, .{ .emit_null_optional_fields = false }, &writer.interface);
    try writer.interface.flush();
    if (writer.pos > limit) return error.FileTooBig;
    try file.file.sync(io);
    try s.check(io);
    if (replace) try file.replace(io) else try file.link(io);
    return try Stamp.get(io, path) orelse error.FileChanged;
}

fn write(s: *Session, chat: *Chat, pending: bool) !void {
    if (pending and s.incremental) {
        var id: [16]u8 = undefined;
        chat.io.random(&id);
        const delta: Pending = .{
            .version = 1,
            .id = id,
            .base = s.baseline.?,
            .from = s.base_messages,
            .awaiting_first_tool = if (chat.history.items[chat.history.items.len - 1].role == .user) true else null,
            .messages = chat.history.items[s.base_messages..],
            .outcomes = chat.outcomes.items[s.base_turns..],
            .changes = s.changes,
        };
        const limit = sessions.max_bytes - s.baseline.?.size;
        s.pending = try s.publish(chat.io, s.pending_path, s.pending != null, delta, limit);
        s.id = id;
        return;
    }
    const entries = s.brief.entries.items;
    const snapshot: Snapshot = .{
        .version = 1,
        .origin = chat.destination(),
        .model = s.model,
        .role = s.role,
        .project = s.project,
        .messages = chat.history.items,
        .outcomes = chat.outcomes.items,
        .changes = s.changes,
        .merged = s.id,
        .brief = if (entries.len > 0 or chat.history.items.len == 0) entries else null,
    };
    s.baseline = try s.publish(chat.io, s.path, s.baseline != null, snapshot, sessions.max_bytes);
    if (s.pending != null) {
        try s.check(chat.io);
        try Io.Dir.cwd().deleteFile(chat.io, s.pending_path);
        s.pending = null;
        s.id = null;
    }
    if (!pending) {
        s.incremental = chat.history.items.len != 0 and s.baseline.?.size >= threshold;
        s.base_messages = chat.history.items.len;
        s.base_turns = chat.outcomes.items.len;
    }
}
