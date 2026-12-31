//! Desktop multi-thread session store sharing core turn validation and runtime fields.
const std = @import("std");
const Message = @import("../core/provider.zig").Message;
const Sent = @import("../core/context.zig").Sent;
const session = @import("../core/session.zig");
const changes = @import("../core/changes.zig");
const workspace = @import("../core/workspace.zig");
const Brief = @import("brief.zig");
const Outcome = session.Outcome;
const Store = @This();
const Projects = @import("projects.zig");
pub const max_bytes = session.max_bytes;

const Thread = struct {
    origin: ?[32]u8 = null,
    project: []const u8 = "",
    chat_dir_id: ?[16]u8 = null,
    permission_mode: @import("../core/permissions.zig").Mode = .ask,
    visited: i64 = 0,
    role: ?[]const u8 = null,
    brief: ?[]const Brief.Entry = null,
    changes: ?changes.Baseline = null,
    messages: []const Message,
    compact_history: bool = false,
    compact_results: bool = true,
    track_changes: bool = false,
    fast: bool = false,
    reasoning: ?@import("../config.zig").Reasoning = null,
    message_minutes: []const ?u16 = &.{},
    requests: []const Sent = &.{},
    outcomes: []const Outcome = &.{},
    draft: []const u8,
    model: ?[]const u8 = null,
    provider_origin: ?[32]u8 = null,
    archived: bool = false,
    interrupted: bool,
};
const Snapshot = struct {
    version: u8 = 1,
    local_roots_only: bool = false,
    active: usize,
    dark: ?bool = null,
    follow: bool,
    reading_size: u8 = 15,
    send_modified: bool = false,
    language: []const u8 = "auto",
    threads: []const Thread,
    projects: ?[]const Projects.Entry = null,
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

fn validateRoleName(name: []const u8) !void {
    try workspace.validate(name);
    if (std.mem.findScalar(u8, name, '/') != null) return error.InvalidSnapshot;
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
        const is_remote = if (data.projects) |items| blk: {
            for (items) |item| {
                if (item.source != .remote) continue;
                for (item.roots) |r| if (std.mem.eql(u8, r, t.project)) break :blk true;
            }
            break :blk false;
        } else false;
        if (t.project.len != 0 and (((data.local_roots_only or !is_remote) and !std.fs.path.isAbsolute(t.project)) or std.mem.findScalar(u8, t.project, 0) != null)) return error.InvalidSnapshot;
        if (t.role) |name| validateRoleName(name) catch return error.InvalidSnapshot;
        if (t.changes) |base| {
            if (t.project.len == 0) return error.InvalidSnapshot;
            changes.validate(base) catch return error.InvalidSnapshot;
        }
        if (t.brief) |entries| {
            var check: Brief = .{};
            defer check.deinit(s.a);
            for (entries) |entry| check.add(s.a, entry, false) catch return error.InvalidSnapshot;
        }
        if (t.messages.len != 0 and (t.origin == null or t.messages[0].role != .user)) return error.InvalidSnapshot;
        if (t.model) |m| if (m.len > 512 or std.mem.findAny(u8, m, "\r\n\x00") != null) return error.InvalidSnapshot;
        if (!std.unicode.utf8ValidateSlice(t.draft)) return error.InvalidSnapshot;
        if (t.message_minutes.len > t.messages.len) return error.InvalidSnapshot;
        for (t.message_minutes) |minute| if (minute != null and minute.? >= 1440) return error.InvalidSnapshot;
        try session.validate(t.messages, t.outcomes, 0, .legacy_or_active);
        var previous: usize = 0;
        for (t.requests) |r| {
            if (r.first >= r.end or r.end > t.messages.len or r.end <= previous) return error.InvalidSnapshot;
            if (t.messages[r.first].role != .user or t.messages[r.end - 1].role == .assistant) return error.InvalidSnapshot;
            previous = r.end;
        }
    }
    var projects: Projects = .{};
    errdefer projects.deinit(s.a);
    if (data.projects) |items| for (items) |item| {
        try projects.add(s.a, item);
    };
    for (data.threads) |t| {
        const has_multi = @hasDecl(@TypeOf(app.settings.catalog), "findByOrigin");
        const matched_idx: ?usize = if (has_multi) blk: {
            if (t.origin) |origin| break :blk app.settings.catalog.findByOrigin(origin);
            if (t.provider_origin) |origin| {
                if (app.settings.catalog.findByOrigin(origin)) |idx| {
                    if (app.settings.catalog.get(idx).isReady()) break :blk idx;
                }
            }
            if (t.provider_origin != null) break :blk null;
            break :blk app.settings.catalog.firstReady();
        } else null;
        const init_cfg = if (has_multi)
            (if (matched_idx) |idx| app.settings.catalog.get(idx).provider() else app.settings.catalog.active.provider())
        else
            app.settings.catalog.active.provider();
        try app.start(.{ .allocator = s.a, .io = s.io, .config = init_cfg, .origin = t.origin, .chat_dir_id = t.chat_dir_id });
        const current = app.threads.items[app.active];
        current.chat.config.reasoning = t.reasoning;
        if (@hasField(@TypeOf(current.*), "fast")) current.fast = t.fast;
        if (@hasField(@TypeOf(current.*), "selected_model")) {
            if (t.model) |m| {
                current.selected_model.set(m);
            } else if (t.requests.len > 0) {
                current.selected_model.set(t.requests[t.requests.len - 1].model);
            }
            if (has_multi) {
                if (matched_idx == null and t.origin == null and t.provider_origin != null) {
                    current.pending_provider = t.provider_origin;
                    current.provider_endpoint.clear();
                    current.chat.config = .{ .endpoint = "", .key = "" };
                }
                if (matched_idx) |idx| {
                    const prof = app.settings.catalog.get(idx);
                    current.provider_endpoint.set(prof.endpoint);
                    current.provider_protocol = prof.protocol;
                    if (current.selected_model.text().len > 0) {
                        current.chat.config = prof.providerForModel(current.selected_model.text(), t.reasoning, t.fast);
                    }
                }
            }
        }
        // Older desktop snapshots used a remote path as a local chat root.
        const detached = !data.local_roots_only and projects.findLocal(t.project) == null and projects.find(t.project) != null;
        if (detached) {
            if (@hasField(@TypeOf(app.*), "storage_warning")) app.storage_warning = .remote_detached;
        } else current.chat.project = try s.a.dupe(u8, t.project);
        current.runtime.syncProject(&current.chat);
        // Restore only after binding the original tool root. New roots start in Ask mode.
        if (!detached and (t.project.len != 0 or t.chat_dir_id != null)) {
            current.runtime.permissions.setMode(t.permission_mode);
        }
        current.visited = t.visited;
        if (@hasField(@TypeOf(current.*), "archived")) current.archived = t.archived;
        if (t.role) |name| current.runtime.role = try s.a.dupe(u8, name);
        if (t.brief) |entries| {
            for (entries) |entry| try current.runtime.brief.add(s.a, entry, false);
        }
        if (t.changes) |base| {
            if (!detached) current.runtime.tracking.base = try changes.cloneBaseline(current.runtime.tracking.arena.allocator(), base);
        }
        current.draft.set(t.draft);
        if (current.draft.text().len != t.draft.len) return error.OutOfMemory;
        current.chat.compact_history = t.compact_history;
        current.runtime.compact_results = t.compact_results;
        current.runtime.track_changes = !detached and t.project.len != 0 and t.track_changes;
        try current.chat.history.ensureTotalCapacity(s.a, t.messages.len);
        for (t.messages) |m| current.chat.history.appendAssumeCapacity(try m.clone(s.a));
        if (@hasField(@TypeOf(current.*), "message_minutes")) {
            try current.message_minutes.resize(s.a, t.messages.len);
            @memcpy(current.message_minutes.items[0..t.message_minutes.len], t.message_minutes);
            @memset(current.message_minutes.items[t.message_minutes.len..], null);
        }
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
    app.projects = projects;
    app.active = data.active;
    app.appearance = data.dark;
    app.settings.follow = data.follow;
    app.reading_size = switch (data.reading_size) {
        14, 15, 17 => data.reading_size,
        else => 15,
    };
    app.send_modified = data.send_modified;
    app.language = @import("../i18n.zig").Language.parse(data.language);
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
    std.hash.autoHash(&hash, app.language);
    // Named groups are append-only; existing root sets are immutable.
    std.hash.autoHash(&hash, app.projects.items.items.len);
    for (app.threads.items) |t| {
        std.hash.autoHash(&hash, t.id);
        std.hash.autoHash(&hash, t.visited);
        if (@hasField(@TypeOf(t.*), "archived")) std.hash.autoHash(&hash, t.archived);
        hash.update(t.chat.project);
        std.hash.autoHash(&hash, t.runtime.permissions.mode);
        if (t.runtime.role) |r| hash.update(r);
        std.hash.autoHash(&hash, t.runtime.brief.entries.items.len);
        std.hash.autoHash(&hash, t.runtime.tracking.base != null);
        std.hash.autoHash(&hash, t.chat.compact_history);
        std.hash.autoHash(&hash, t.runtime.compact_results);
        std.hash.autoHash(&hash, t.runtime.track_changes);
        std.hash.autoHash(&hash, t.chat.config.reasoning);
        if (@hasField(@TypeOf(t.*), "fast")) std.hash.autoHash(&hash, t.fast);
        std.hash.autoHash(&hash, t.chat.history.items.len);
        std.hash.autoHash(&hash, t.chat.reply.items.len);
        std.hash.autoHash(&hash, t.chat.sent_requests.items.len);
        if (t.chat.sent_requests.last()) |request| std.hash.autoHash(&hash, request.usage);
        std.hash.autoHash(&hash, t.chat.outcomes.items.len);
        std.hash.autoHash(&hash, t.runtime.isRunning(&t.chat));
        if (@hasField(@TypeOf(t.*), "selected_model")) {
            std.hash.autoHash(&hash, t.selected_model.text().len);
            hash.update(t.selected_model.text());
        }
        if (@hasField(@TypeOf(t.*), "provider_endpoint")) {
            if (@hasField(@TypeOf(t.*), "pending_provider")) std.hash.autoHash(&hash, t.pending_provider);
            std.hash.autoHash(&hash, t.provider_protocol);
            std.hash.autoHash(&hash, t.provider_endpoint.text().len);
            hash.update(t.provider_endpoint.text());
        }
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
    var urgent = false;
    for (app.threads.items) |t| {
        if (t.runtime.takeCheckpointUrgent()) urgent = true;
    }
    const rev = revision(app);
    if (!urgent and rev == s.last) {
        s.dirty_since = null;
        return false;
    }
    if (!urgent) {
        if (s.dirty_since == null) s.dirty_since = .now(s.io, .awake);
        if (s.dirty_since.?.untilNow(s.io, .awake).toMilliseconds() < 500) return true;
    }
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
    const projects = try a.alloc(Projects.Entry, app.projects.items.items.len);
    for (projects, app.projects.items.items) |*dest, entry| dest.* = try entry.clone(a);
    const threads = try a.alloc(Thread, app.threads.items.len);
    for (threads, app.threads.items) |*dest, t| {
        const chat = &t.chat;
        const messages = try a.alloc(Message, chat.history.items.len + @as(usize, @intFromBool(chat.reply.items.len > 0)));
        for (chat.history.items, 0..) |m, i| messages[i] = try m.clone(a);
        if (chat.reply.items.len > 0) messages[chat.history.items.len] = .{ .role = .assistant, .content = try a.dupe(u8, chat.reply.items) };
        const requests = try a.alloc(Sent, chat.sent_requests.items.len);
        for (requests, chat.sent_requests.items) |*copy, r| copy.* = try r.clone(a);
        const brief_entries = t.runtime.brief.entries.items;
        const brief_copy = if (brief_entries.len == 0) null else blk: {
            const list = try a.alloc(Brief.Entry, brief_entries.len);
            for (brief_entries, list) |src, *dst| dst.* = .{ .kind = src.kind, .text = try a.dupe(u8, src.text) };
            break :blk list;
        };
        dest.* = .{
            .origin = chat.origin,
            .project = try a.dupe(u8, chat.project),
            .chat_dir_id = if (chat.project.len == 0) chat.chat_dir_id else null,
            .permission_mode = t.runtime.permissions.mode,
            .visited = t.visited,
            .role = if (t.runtime.role) |r| try a.dupe(u8, r) else null,
            .brief = brief_copy,
            .changes = if (t.runtime.tracking.base) |b| try changes.cloneBaseline(a, b) else null,
            .draft = try a.dupe(u8, t.draft.text()),
            .model = if (@hasField(@TypeOf(t.*), "selected_model") and t.selected_model.text().len > 0) try a.dupe(u8, t.selected_model.text()) else null,
            .provider_origin = if (@hasField(@TypeOf(t.*), "pending_provider") and t.pending_provider != null) t.pending_provider else if (@hasField(@TypeOf(t.*), "provider_endpoint") and chat.origin == null and t.provider_endpoint.text().len > 0) blk: {
                const probe: @import("../core/chat.zig") = .{
                    .allocator = a,
                    .io = app.threads.items[0].chat.io,
                    .config = .{ .protocol = t.provider_protocol, .endpoint = t.provider_endpoint.text(), .key = "" },
                };
                break :blk probe.destination();
            } else null,
            .messages = messages,
            .compact_history = chat.compact_history,
            .compact_results = t.runtime.compact_results,
            .track_changes = t.runtime.track_changes,
            .reasoning = chat.config.reasoning,
            .fast = if (@hasField(@TypeOf(t.*), "fast")) t.fast else false,
            .message_minutes = if (@hasField(@TypeOf(t.*), "message_minutes")) try a.dupe(?u16, t.message_minutes.items) else &.{},
            .requests = requests,
            .outcomes = try a.dupe(Outcome, chat.outcomes.items),
            .archived = if (@hasField(@TypeOf(t.*), "archived")) t.archived else false,
            .interrupted = t.runtime.isRunning(chat) or (chat.failure != null and chat.failure.? == error.Canceled),
        };
    }
    return .{
        .threads = threads,
        .local_roots_only = true,
        .projects = if (projects.len > 0) projects else null,
        .active = app.active,
        .dark = app.appearance,
        .follow = app.settings.follow,
        .reading_size = app.reading_size,
        .send_modified = app.send_modified,
        .language = app.language.name(),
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
        .permissions = if (@import("builtin").target.os.tag == .windows) .default_file else .fromMode(0o600),
    });
    defer file.deinit(s.io);
    try file.file.writeStreamingAll(s.io, bytes);
    try file.file.sync(s.io);
    try file.replace(s.io);
}

test "store restores legacy snapshots and persists role, brief and baseline without grants" {
    const FakeDraft = struct {
        buf: std.ArrayList(u8) = .empty,
        pub fn set(self: *@This(), v: []const u8) void {
            self.buf.clearRetainingCapacity();
            self.buf.appendSlice(std.testing.allocator, v) catch {};
        }
        pub fn text(self: *const @This()) []const u8 {
            return self.buf.items;
        }
    };
    const FakeChat = @import("../core/chat.zig");
    const Controller = @import("controller.zig");
    const FakeThread = struct {
        id: usize = 0,
        visited: i64 = 0,
        chat: FakeChat,
        runtime: Controller,
        fast: bool = false,
        draft: FakeDraft = .{},
    };
    const FakeApp = struct {
        projects: Projects = .{},
        a: std.mem.Allocator,
        io: std.Io,
        threads: std.ArrayList(*FakeThread) = .empty,
        active: usize = 0,
        appearance: ?bool = null,
        reading_size: u8 = 15,
        send_modified: bool = false,
        language: @import("../i18n.zig").Language = .auto,
        settings: struct {
            follow: bool = true,
            catalog: struct {
                active: @import("../config.zig").Profile,
            },
        },

        fn start(self: *@This(), chat: FakeChat) !void {
            const t = try self.a.create(FakeThread);
            t.* = .{
                .id = self.threads.items.len,
                .chat = chat,
                .runtime = Controller.init(self.a, self.io, chat.project, null, .{}),
            };
            try self.threads.append(self.a, t);
            self.active = self.threads.items.len - 1;
        }

        fn deinit(self: *@This()) void {
            self.projects.deinit(self.a);
            for (self.threads.items) |t| {
                t.runtime.deinit(&t.chat);
                t.chat.deinit();
                t.draft.buf.deinit(self.a);
                self.a.destroy(t);
            }
            self.threads.deinit(self.a);
        }
    };

    const a = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];
    const settings_path = try std.fs.path.join(a, &.{ root, "settings.json" });
    defer a.free(settings_path);
    try tmp.dir.writeFile(io, .{ .sub_path = "sessions.json", .data =
        \\{"active":0,"follow":true,"threads":[{"messages":[],"draft":"旧草稿","interrupted":false}]}
    });

    const profile = try @import("../config.zig").Profile.init(a, "", "", "");
    defer profile.deinit(a);
    var app1: FakeApp = .{ .a = a, .io = io, .settings = .{ .catalog = .{ .active = profile } } };
    defer app1.deinit();
    var store = try Store.open(a, io, settings_path);
    defer store.close();
    try store.restore(&app1);
    try std.testing.expectEqualStrings("旧草稿", app1.threads.items[0].draft.text());
    try std.testing.expect(app1.threads.items[0].runtime.role == null);
    try std.testing.expect(app1.language == .auto);
    app1.language = .en;

    const t = app1.threads.items[0];
    t.chat.project = try a.dupe(u8, root);
    try app1.projects.add(a, .{ .name = "Work", .roots = &.{root} });
    t.runtime.syncProject(&t.chat);
    try t.runtime.setRole(&t.chat, "review");
    t.runtime.track_changes = true;
    t.runtime.compact_results = false;
    t.fast = true;
    t.chat.config.reasoning = .high;
    try t.runtime.brief.add(a, .{ .kind = .fact, .text = "关键事实" }, false);
    const entry = try t.runtime.tracking.arena.allocator().dupe(u8, "a.txt");
    const entries = try t.runtime.tracking.arena.allocator().alloc(changes.Entry, 1);
    entries[0] = .{ .path = entry, .xy = .{ ' ', 'M' } };
    t.runtime.tracking.base = .{ .source = .git, .entries = entries };
    _ = try t.runtime.permissions.add(.session, 0, .file, "a.txt");
    try store.flush(&app1);

    var app2: FakeApp = .{ .a = a, .io = io, .settings = .{ .catalog = .{ .active = profile } } };
    defer app2.deinit();
    try store.restore(&app2);
    const r = app2.threads.items[0];
    try std.testing.expect(app2.language == .en);
    try std.testing.expect(r.fast and r.chat.config.reasoning == .high);
    try std.testing.expect(r.runtime.track_changes and !r.runtime.compact_results);
    try std.testing.expectEqualStrings("Work", app2.projects.find(root).?.name);
    try std.testing.expectEqualStrings("review", r.runtime.role.?);
    try std.testing.expectEqual(@as(usize, 1), r.runtime.brief.entries.items.len);
    try std.testing.expectEqualStrings("关键事实", r.runtime.brief.entries.items[0].text);
    try std.testing.expectEqualStrings("a.txt", r.runtime.tracking.base.?.entries[0].path);
    // Grants are never restored from disk.
    try std.testing.expectEqual(@as(usize, 0), r.runtime.permissions.entries.items.len);
}
