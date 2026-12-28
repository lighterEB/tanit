const std = @import("std");
const Message = @import("provider.zig").Message;
const Sent = @import("context.zig").Sent;
const Outcome = @import("chat.zig").Outcome;
const Store = @This();
pub const max_bytes = 32 * 1024 * 1024;

const Thread = struct {
    origin: ?[32]u8 = null,
    project: []const u8 = "",
    visited: i64 = 0,
    messages: []const Message,
    requests: []const Sent = &.{},
    outcomes: []const Outcome = &.{},
    draft: []const u8,
    interrupted: bool,
};
const Snapshot = struct {
    version: u8 = 1,
    active: usize,
    dark: ?bool = null,
    follow: bool,
    reading_size: u8 = 15,
    send_modified: bool = false,
    threads: []const Thread,
};

a: std.mem.Allocator,
io: std.Io,
dir: std.Io.Dir,
lock: std.Io.File,
writer: ?std.Io.Future(anyerror!void) = null,
done: std.Io.Event = .unset,
last: u64 = 0,
dirty_since: ?std.Io.Timestamp = null,
failed: bool = false,

pub fn open(a: std.mem.Allocator, io: std.Io, settings_path: []const u8) !Store {
    const folder = std.fs.path.dirname(settings_path) orelse return error.NoConfigDirectory;
    const dir = try std.Io.Dir.cwd().createDirPathOpen(io, folder, .{});
    errdefer dir.close(io);
    const lock = try dir.createFile(io, "sessions.lock", .{ .truncate = false, .lock = .exclusive, .lock_nonblocking = true });
    return .{ .a = a, .io = io, .dir = dir, .lock = lock };
}

pub fn close(s: *Store) void {
    if (s.writer) |*w| w.await(s.io) catch |err| std.log.err("Session save failed: {t}", .{err});
    s.lock.close(s.io);
    s.dir.close(s.io);
}

pub fn restore(s: *Store, app: anytype) !void {
    // Restore only after validating every thread.
    const bytes = s.dir.readFileAlloc(s.io, "sessions.json", s.a, .limited(max_bytes)) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer s.a.free(bytes);
    const parsed = try std.json.parseFromSlice(Snapshot, s.a, bytes, .{});
    defer parsed.deinit();
    const data = parsed.value;
    if (data.version != 1 or data.active >= data.threads.len) return error.InvalidSnapshot;
    for (data.threads) |t| {
        if (t.project.len != 0 and (!std.fs.path.isAbsolute(t.project) or std.mem.findScalar(u8, t.project, 0) != null)) return error.InvalidSnapshot;
        if (t.messages.len != 0 and (t.origin == null or t.messages[0].role != .user)) return error.InvalidSnapshot;
        if (!std.unicode.utf8ValidateSlice(t.draft)) return error.InvalidSnapshot;
        var previous: usize = 0;
        for (t.outcomes) |outcome| {
            if (outcome.end <= previous or outcome.end > t.messages.len) return error.InvalidSnapshot;
            if (outcome.end < t.messages.len and t.messages[outcome.end].role != .user) return error.InvalidSnapshot;
            previous = outcome.end;
        }
        previous = 0;
        for (t.requests) |r| {
            if (r.first >= r.end or r.end > t.messages.len or r.end <= previous) return error.InvalidSnapshot;
            if (t.messages[r.first].role != .user or t.messages[r.end - 1].role == .assistant) return error.InvalidSnapshot;
            previous = r.end;
        }
        try validateMessages(t.messages);
    }
    for (data.threads) |t| {
        try app.start(.{ .allocator = s.a, .io = s.io, .config = app.settings.catalog.active.provider(), .origin = t.origin });
        const current = app.threads.items[app.active];
        current.chat.project = try s.a.dupe(u8, t.project);
        current.visited = t.visited;
        current.draft.set(t.draft);
        if (current.draft.text().len != t.draft.len) return error.OutOfMemory;
        try current.chat.history.ensureTotalCapacity(s.a, t.messages.len);
        for (t.messages) |m| current.chat.history.appendAssumeCapacity(try m.clone(s.a));
        try current.chat.sent_requests.ensureTotalCapacity(s.a, t.requests.len);
        for (t.requests) |r| current.chat.sent_requests.appendAssumeCapacity(try r.clone(s.a));
        try current.chat.outcomes.appendSlice(s.a, t.outcomes);
        if (t.interrupted) {
            current.chat.failure = error.Canceled;
            if (t.messages.len > 0 and (t.outcomes.len == 0 or t.outcomes[t.outcomes.len - 1].end < t.messages.len)) {
                try current.chat.outcomes.append(s.a, .{ .end = t.messages.len, .kind = .stopped });
            }
        }
    }
    app.active = data.active;
    app.appearance = data.dark;
    app.settings.follow = data.follow;
    app.reading_size = switch (data.reading_size) {
        14, 15, 17 => data.reading_size,
        else => 15,
    };
    app.send_modified = data.send_modified;
    s.last = revision(app);
}

// Completed messages are immutable. Do not rehash their contents on every frame.
fn revision(app: anytype) u64 {
    var hash = std.hash.Wyhash.init(0);
    std.hash.autoHash(&hash, app.active);
    std.hash.autoHash(&hash, app.appearance);
    std.hash.autoHash(&hash, app.settings.follow);
    std.hash.autoHash(&hash, app.reading_size);
    std.hash.autoHash(&hash, app.send_modified);
    for (app.threads.items) |t| {
        std.hash.autoHash(&hash, t.id);
        std.hash.autoHash(&hash, t.visited);
        hash.update(t.chat.project);
        std.hash.autoHash(&hash, t.chat.history.items.len);
        std.hash.autoHash(&hash, t.chat.reply.items.len);
        std.hash.autoHash(&hash, t.chat.sent_requests.items.len);
        if (t.chat.sent_requests.last()) |request| std.hash.autoHash(&hash, request.usage);
        std.hash.autoHash(&hash, t.chat.outcomes.items.len);
        std.hash.autoHash(&hash, t.chat.job != null);
        std.hash.autoHash(&hash, t.draft.text().len);
        hash.update(t.draft.text());
    }
    return hash.final();
}

pub fn tick(s: *Store, app: anytype) !bool {
    if (s.writer) |*w| {
        if (!s.done.isSet()) return true;
        const result = w.await(s.io);
        s.writer = null;
        try result;
        s.failed = false;
    }
    const rev = revision(app);
    if (rev == s.last) {
        s.dirty_since = null;
        return false;
    }
    if (s.dirty_since == null) s.dirty_since = .now(s.io, .awake);
    if (s.dirty_since.?.untilNow(s.io, .awake).toMilliseconds() < 500) return true;
    s.dirty_since = null;
    s.last = rev;
    var arena = std.heap.ArenaAllocator.init(s.a);
    errdefer arena.deinit();
    const data = try capture(arena.allocator(), app);
    s.done.reset();
    s.writer = try s.io.concurrent(write, .{ s, arena, data });
    return true;
}

pub fn flush(s: *Store, app: anytype) !void {
    if (s.writer) |*w| {
        w.await(s.io) catch |err| std.log.err("Session checkpoint failed: {t}", .{err});
        s.writer = null;
    }
    var arena = std.heap.ArenaAllocator.init(s.a);
    const data = capture(arena.allocator(), app) catch |err| {
        arena.deinit();
        return err;
    };
    try s.write(arena, data);
}

fn capture(a: std.mem.Allocator, app: anytype) !Snapshot {
    const threads = try a.alloc(Thread, app.threads.items.len);
    for (threads, app.threads.items) |*dest, t| {
        const chat = &t.chat;
        const messages = try a.alloc(Message, chat.history.items.len + @as(usize, @intFromBool(chat.reply.items.len > 0)));
        for (chat.history.items, 0..) |m, i| messages[i] = try m.clone(a);
        if (chat.reply.items.len > 0) messages[chat.history.items.len] = .{ .role = .assistant, .content = try a.dupe(u8, chat.reply.items) };
        const requests = try a.alloc(Sent, chat.sent_requests.items.len);
        for (requests, chat.sent_requests.items) |*copy, r| copy.* = try r.clone(a);
        dest.* = .{
            .origin = chat.origin,
            .project = try a.dupe(u8, chat.project),
            .visited = t.visited,
            .draft = try a.dupe(u8, t.draft.text()),
            .messages = messages,
            .requests = requests,
            .outcomes = try a.dupe(Outcome, chat.outcomes.items),
            .interrupted = chat.job != null or (chat.failure != null and chat.failure.? == error.Canceled),
        };
    }
    return .{
        .threads = threads,
        .active = app.active,
        .dark = app.appearance,
        .follow = app.settings.follow,
        .reading_size = app.reading_size,
        .send_modified = app.send_modified,
    };
}

fn write(s: *Store, owned: std.heap.ArenaAllocator, data: Snapshot) anyerror!void {
    defer s.done.set(s.io);
    var arena = owned;
    defer arena.deinit();
    const bytes = try std.json.Stringify.valueAlloc(arena.allocator(), data, .{ .emit_null_optional_fields = false });
    if (bytes.len > max_bytes) return error.FileTooBig;
    var file = try s.dir.createFileAtomic(s.io, "sessions.json", .{
        .replace = true,
        .permissions = if (@import("builtin").os.tag == .windows) .default_file else .fromMode(0o600),
    });
    defer file.deinit(s.io);
    try file.file.writeStreamingAll(s.io, bytes);
    try file.file.sync(s.io);
    try file.replace(s.io);
}

pub fn validateMessages(messages: []const Message) !void {
    if (messages.len != 0 and messages[0].role != .user) return error.InvalidSnapshot;
    var pending: ?[]const u8 = null;
    for (messages) |m| {
        if (!std.unicode.utf8ValidateSlice(m.content)) return error.InvalidSnapshot;
        if (pending) |id| {
            if (m.role != .tool or !std.mem.eql(u8, m.tool_call_id orelse return error.InvalidSnapshot, id)) return error.InvalidSnapshot;
            pending = null;
        } else if (m.role == .tool or m.tool_call_id != null) return error.InvalidSnapshot;
        if (m.tool_calls) |items| {
            if (items.len != 1 or m.role != .assistant or items[0].id.len == 0) return error.InvalidSnapshot;
            pending = items[0].id;
        }
    }
    if (pending != null) return error.InvalidSnapshot;
}
