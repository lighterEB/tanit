const std = @import("std");
const Io = std.Io;
const Chat = @import("core/chat.zig");
const sessions = @import("core/sessions.zig");
const Session = @This();
const permissions: Io.File.Permissions = if (@import("builtin").os.tag == .windows) .default_file else .fromMode(0o600);

const Snapshot = struct {
    version: u8,
    origin: [32]u8,
    model: []const u8,
    project: []const u8,
    messages: []const @import("core/provider.zig").Message,
    outcomes: []const Chat.Outcome,
};

path: []const u8,
lock: Io.File,
baseline: ?Io.File.Stat = null,
project: []const u8,
model: []const u8,

pub fn open(chat: *Chat, path: []const u8, root: []const u8, model: []const u8) !Session {
    const a = chat.allocator;
    const io = chat.io;
    const dir = Io.Dir.cwd();
    const lock_name = try a.print("{s}.lock", .{path});
    defer a.free(lock_name);
    const lock = try dir.createFile(io, lock_name, .{ .truncate = false, .lock = .exclusive, .lock_nonblocking = true, .permissions = permissions });
    errdefer lock.close(io);
    var session: Session = .{ .path = path, .lock = lock, .project = root, .model = model };
    const stat = dir.statFile(io, path, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return session,
        else => return err,
    };
    if (stat.kind != .file or stat.size > sessions.max_bytes) return error.InvalidSnapshot;
    const file = try dir.openFile(io, path, .{ .follow_symlinks = false });
    defer file.close(io);
    const bytes = try a.alloc(u8, @intCast(stat.size));
    defer a.free(bytes);
    if (try file.readPositionalAll(io, bytes, 0) != bytes.len) return error.InvalidSnapshot;
    const parsed = std.json.parseFromSlice(Snapshot, a, bytes, .{}) catch return error.InvalidSnapshot;
    defer parsed.deinit();
    const data = parsed.value;
    if (data.version != 1 or data.outcomes.len == 0) return error.InvalidSnapshot;
    if (!std.mem.eql(u8, &data.origin, &chat.destination()) or !std.mem.eql(u8, model, data.model) or !std.mem.eql(u8, root, data.project)) return error.SessionMismatch;
    try sessions.validateMessages(data.messages);
    var start: usize = 0;
    for (data.outcomes) |turn| {
        if (turn.end <= start or turn.end > data.messages.len or data.messages[start].role != .user) return error.InvalidSnapshot;
        for (data.messages[start + 1 .. turn.end]) |m| if (m.role == .user) return error.InvalidSnapshot;
        start = turn.end;
    }
    if (start != data.messages.len) return error.InvalidSnapshot;
    chat.origin = data.origin;
    try chat.history.ensureTotalCapacity(a, data.messages.len);
    for (data.messages) |m| chat.history.appendAssumeCapacity(try m.clone(a));
    try chat.outcomes.appendSlice(a, data.outcomes);
    session.baseline = stat;
    return session;
}

pub fn save(s: *Session, chat: *Chat) !void {
    const snapshot: Snapshot = .{ .version = 1, .origin = chat.destination(), .model = s.model, .project = s.project, .messages = chat.history.items, .outcomes = chat.outcomes.items };
    const bytes = try std.json.Stringify.valueAlloc(chat.allocator, snapshot, .{ .emit_null_optional_fields = false });
    defer chat.allocator.free(bytes);
    if (bytes.len > sessions.max_bytes) return error.FileTooBig;
    var file = try Io.Dir.cwd().createFileAtomic(chat.io, s.path, .{ .replace = s.baseline != null, .permissions = permissions });
    defer file.deinit(chat.io);
    try file.file.writeStreamingAll(chat.io, bytes);
    try file.file.sync(chat.io);
    if (s.baseline) |original| {
        // The sidecar lock coordinates CLI writers, not editors or approved commands.
        const current = try Io.Dir.cwd().statFile(chat.io, s.path, .{ .follow_symlinks = false });
        if (current.kind != .file or current.inode != original.inode or current.size != original.size or
            !std.meta.eql(current.mtime, original.mtime) or !std.meta.eql(current.ctime, original.ctime)) return error.FileChanged;
        try file.replace(chat.io);
    } else try file.link(chat.io);
    s.baseline = try Io.Dir.cwd().statFile(chat.io, s.path, .{ .follow_symlinks = false });
}
