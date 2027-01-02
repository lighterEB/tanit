const std = @import("std");
const Dir = std.Io.Dir;
const Allocator = std.mem.Allocator;

pub fn ensureChatDir(io: std.Io, path: []const u8) !void {
    const dir = try Dir.cwd().createDirPathOpen(io, path, .{ .open_options = .{ .follow_symlinks = false } });
    dir.close(io);
}

pub fn validate(path: []const u8) !void {
    if (path.len == 0 or path.len > 1024 or !std.unicode.utf8ValidateSlice(path)) return error.InvalidPath;
    for (path) |ch| if (ch < 32 or ch == 127 or ch == '\\' or ch == ':') return error.InvalidPath;
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |part| {
        if (part.len == 0 or part[part.len - 1] == '.' or part[part.len - 1] == ' ') return error.InvalidPath;
    }
}

/// Create missing parents one component at a time, without traversing links.
pub fn ensureDirectory(io: std.Io, home: []const u8, directory: []const u8) !void {
    try validate(directory);
    if (!std.fs.path.isAbsolute(home)) return error.InvalidPath;
    var dir = try std.Io.Dir.openDirAbsolute(io, home, .{ .follow_symlinks = false });
    defer dir.close(io);
    var parts = std.mem.splitScalar(u8, directory, '/');
    while (parts.next()) |name| {
        dir.createDir(io, name, if (@import("builtin").target.os.tag == .windows) .default_dir else .fromMode(0o700)) catch |err| switch (err) {
            error.PathAlreadyExists => {},
            else => return err,
        };
        if ((try dir.statFile(io, name, .{ .follow_symlinks = false })).kind != .directory) return error.InvalidPath;
        const child = try dir.openDir(io, name, .{ .follow_symlinks = false });
        dir.close(io);
        dir = child;
    }
}

pub fn parent(path: []const u8) []const u8 {
    return if (std.mem.findScalarLast(u8, path, '/')) |i| path[0..i] else "";
}

// Walk relative to open directory handles, never following project symlinks.
fn open(io: std.Io, root: []const u8, path: []const u8, iterate: bool) !Dir {
    if (!std.fs.path.isAbsolute(root)) return error.InvalidProject;
    if (path.len != 0) try validate(path);
    var dir = try Dir.openDirAbsolute(io, root, .{ .follow_symlinks = false, .iterate = iterate and path.len == 0 });
    errdefer dir.close(io);
    var parts = std.mem.tokenizeScalar(u8, path, '/');
    while (parts.next()) |name| {
        if ((try dir.statFile(io, name, .{ .follow_symlinks = false })).kind != .directory) return error.InvalidPath;
        const child = try dir.openDir(io, name, .{ .follow_symlinks = false, .iterate = iterate and parts.peek() == null });
        dir.close(io);
        dir = child;
    }
    return dir;
}

pub fn read(io: std.Io, a: Allocator, root: []const u8, path: []const u8) ![]const u8 {
    return readLimited(io, a, root, path, 65536);
}

pub fn readForRange(io: std.Io, a: Allocator, root: []const u8, path: []const u8) ![]const u8 {
    return readLimited(io, a, root, path, 4 * 1024 * 1024);
}

fn readLimited(io: std.Io, a: Allocator, root: []const u8, path: []const u8, limit: usize) ![]const u8 {
    try validate(path);
    const dir = try open(io, root, parent(path), false);
    defer dir.close(io);
    return readAt(io, a, dir, std.fs.path.basename(path), limit);
}

fn readAt(io: std.Io, a: Allocator, dir: Dir, leaf: []const u8, limit: usize) ![]const u8 {
    const bytes = try readBytesAt(io, a, dir, leaf, limit);
    errdefer a.free(bytes);
    if (!std.unicode.utf8ValidateSlice(bytes) or std.mem.findScalar(u8, bytes, 0) != null) return error.BinaryFile;
    return bytes;
}

pub fn snapshot(io: std.Io, a: Allocator, root: []const u8, path: []const u8, limit: usize) ![]const u8 {
    try validate(path);
    const dir = try open(io, root, parent(path), false);
    defer dir.close(io);
    return readBytesAt(io, a, dir, std.fs.path.basename(path), limit);
}

fn readBytesAt(io: std.Io, a: Allocator, dir: Dir, leaf: []const u8, limit: usize) ![]const u8 {
    if ((try dir.statFile(io, leaf, .{ .follow_symlinks = false })).kind != .file) return error.InvalidPath;
    const file = try dir.openFile(io, leaf, .{ .follow_symlinks = false, .allow_directory = false });
    defer file.close(io);
    const stat = try file.stat(io);
    if (stat.kind != .file) return error.InvalidPath;
    if (stat.size > limit) return error.FileTooBig;
    var reader = file.reader(io, &.{});
    const bytes = try reader.interface.allocRemaining(a, .limited(limit + 1));
    errdefer a.free(bytes);
    if (bytes.len > limit) return error.FileTooBig;

    return bytes;
}

pub const Entry = struct {
    name: []const u8,
    directory: bool,

    fn before(_: void, left: Entry, right: Entry) bool {
        if (left.directory != right.directory) return left.directory;
        return std.ascii.lessThanIgnoreCase(left.name, right.name);
    }
};

pub const Listing = struct {
    items: []const Entry,
    limited: bool,
    skipped: usize,
};

pub fn list(io: std.Io, arena: Allocator, root: []const u8, path: []const u8) !Listing {
    const dir = try open(io, root, path, true);
    defer dir.close(io);
    var iterator = dir.iterate();
    var entries: std.ArrayList(Entry) = .empty;
    var skipped: usize = 0;
    var limited = false;
    while (try iterator.next(io)) |item| {
        try io.checkCancel();
        if (entries.items.len == 2048) {
            limited = true;
            break;
        }
        if (item.kind != .directory and item.kind != .file) {
            skipped += 1;
            continue;
        }
        validate(item.name) catch {
            skipped += 1;
            continue;
        };
        try entries.append(arena, .{ .name = try arena.dupe(u8, item.name), .directory = item.kind == .directory });
    }
    std.mem.sort(Entry, entries.items, {}, Entry.before);
    return .{ .items = entries.items, .limited = limited, .skipped = skipped };
}

pub fn replaceOnce(a: Allocator, original: []const u8, old: []const u8, new: []const u8) ![]const u8 {
    if (old.len == 0 or std.mem.eql(u8, old, new)) return error.NoChange;
    const at = std.mem.find(u8, original, old) orelse return error.NoMatch;
    if (std.mem.findPos(u8, original, at + 1, old) != null) return error.AmbiguousMatch;
    if (original.len - old.len + new.len > 65536) return error.FileTooBig;
    return std.mem.concat(a, u8, &.{ original[0..at], new, original[at + old.len ..] });
}

// A null baseline means create-only. Compare against the actual approved read,
// not a model-supplied copy. External writers can still race the final rename.
pub fn save(io: std.Io, a: Allocator, root: []const u8, path: []const u8, baseline: ?[]const u8, bytes: []const u8) !void {
    try validate(path);
    if (bytes.len > 65536) return error.FileTooBig;
    if (!std.unicode.utf8ValidateSlice(bytes) or std.mem.findScalar(u8, bytes, 0) != null) return error.BinaryFile;
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |part| if (std.ascii.eqlIgnoreCase(part, ".git")) return error.InvalidPath;
    const dir = try open(io, root, parent(path), false);
    defer dir.close(io);
    const leaf = std.fs.path.basename(path);
    const windows = @import("builtin").os.tag == .windows;
    var atomic = try dir.createFileAtomic(io, leaf, .{ .replace = baseline != null, .permissions = if (windows) .default_file else .fromMode(0o600) });
    defer atomic.deinit(io);
    try atomic.file.writeStreamingAll(io, bytes);
    if (baseline) |expected| {
        const stat = try dir.statFile(io, leaf, .{ .follow_symlinks = false });
        const read_only = if (windows) stat.permissions.toAttributes().READONLY else stat.permissions.readOnly();
        if (stat.kind != .file or stat.nlink != 1 or read_only) return error.UnsafeTarget;
        if (!windows) try atomic.file.setPermissions(io, .fromMode(stat.permissions.toMode() & 0o777));
        try atomic.file.sync(io);
        const current = try readAt(io, a, dir, leaf, 65536);
        defer a.free(current);
        if (!std.mem.eql(u8, current, expected)) return error.FileChanged;
        try io.checkCancel();
        try atomic.replace(io);
    } else {
        try atomic.file.sync(io);
        try io.checkCancel();
        try atomic.link(io);
    }
}

pub fn removeFile(io: std.Io, root: []const u8, path: []const u8) !void {
    try validate(path);
    const dir = try open(io, root, parent(path), false);
    defer dir.close(io);
    const leaf = std.fs.path.basename(path);
    if ((try dir.statFile(io, leaf, .{ .follow_symlinks = false })).kind != .file) return error.UnsafeTarget;
    try dir.deleteFile(io, leaf);
}

pub fn isRegularFile(io: std.Io, root: []const u8, path: []const u8) !bool {
    try validate(path);
    const dir = try open(io, root, parent(path), false);
    defer dir.close(io);
    const stat = dir.statFile(io, std.fs.path.basename(path), .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    return stat.kind == .file;
}
