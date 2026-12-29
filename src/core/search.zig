const std = @import("std");
const workspace = @import("workspace.zig");
const Allocator = std.mem.Allocator;

pub const Mode = enum { filename, content };
pub const Query = struct {
    mode: Mode,
    query: []const u8,
    directory: ?[]const u8 = null,
    extension: ?[]const u8 = null,

    pub fn eql(a: Query, b: Query) bool {
        return a.mode == b.mode and std.mem.eql(u8, a.query, b.query) and
            same(a.directory, b.directory) and same(a.extension, b.extension);
    }

    fn same(a: ?[]const u8, b: ?[]const u8) bool {
        if (a == null or b == null) return a == null and b == null;
        return std.mem.eql(u8, a.?, b.?);
    }

    pub fn validate(q: Query) !void {
        if (q.directory) |dir| {
            workspace.validate(dir) catch return error.InvalidQuery;
            var parts = std.mem.splitScalar(u8, dir, '/');
            while (parts.next()) |part| if (ignored(part, true)) return error.InvalidQuery;
        }
        if (q.extension) |ext| {
            if (ext.len == 0 or ext.len > 255 or !std.unicode.utf8ValidateSlice(ext)) return error.InvalidQuery;
            for (ext) |ch| switch (ch) {
                'a'...'z', 'A'...'Z', '0'...'9', '+', '-', '_', 0x80...0xff => {},
                else => return error.InvalidQuery,
            };
        }
        // An explicitly scoped filename search can enumerate the subtree's files.
        if (q.mode == .filename and q.directory != null and q.query.len == 0) return;
        if (q.query.len > 256 or !std.unicode.utf8ValidateSlice(q.query) or std.mem.trim(u8, q.query, " \t").len == 0 or std.mem.findAny(u8, q.query, "\r\n\x00") != null) return error.InvalidQuery;
    }
};

fn ignored(name: []const u8, directory: bool) bool {
    if (name[0] == '.') return true;
    return directory and (std.ascii.eqlIgnoreCase(name, "node_modules") or
        std.ascii.eqlIgnoreCase(name, "zig-out") or std.ascii.eqlIgnoreCase(name, "zig-pkg"));
}

pub const Match = struct { path: []const u8, line: usize = 0, excerpt: []const u8 = "" };
pub const Results = struct {
    matches: []const Match,
    scanned: usize,
    skipped: usize,
    limited: bool,

    pub fn summary(r: Results, a: Allocator) ![]const u8 {
        return a.print("{d} 项匹配 · 检查 {d} 个文件 · 略过 {d} 项{s}", .{ r.matches.len, r.scanned, r.skipped, if (r.limited) " · 已达上限，结果不完整" else "" });
    }

    pub fn report(r: Results, a: Allocator) ![]const u8 {
        var text: std.ArrayList(u8) = .empty;
        try text.appendSlice(a, try r.summary(a));
        for (r.matches) |m| {
            try text.append(a, '\n');
            try text.appendSlice(a, m.path);
            if (m.line > 0) try text.print(a, ":{d}: {s}", .{ m.line, m.excerpt });
        }
        return text.items;
    }
};

fn excerpt(line: []const u8, index: usize, size: usize) []const u8 {
    var begin = index -| 60;
    var end = @min(line.len, index + size + 100);
    while (begin < index and line[begin] & 0xc0 == 0x80) begin += 1;
    while (end < line.len and line[end] & 0xc0 == 0x80) end += 1;
    return line[begin..end];
}

// The caller's arena owns only traversal paths and hits. Reclaim each file's
// bytes before opening the next one, regardless of the caller's arena lifetime.
pub fn run(io: std.Io, a: Allocator, root: []const u8, q: Query, stop: ?*const std.Io.Event) !Results {
    try q.validate();
    var dirs: std.ArrayList([]const u8) = .empty;
    try dirs.append(a, q.directory orelse "");
    var hits: std.ArrayList(Match) = .empty;
    var result = Results{ .matches = &.{}, .scanned = 0, .skipped = 0, .limited = false };
    var bytes: usize = 0;
    var visited: usize = 0;
    const max_bytes = 32 * 1024 * 1024;
    var output_left: usize = 30000 - 128; // Reserve space for the summary.
    var cursor: usize = 0;
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    traversal: while (cursor < dirs.items.len) : (cursor += 1) {
        if (stop) |event| if (event.isSet()) return error.Canceled;
        const dir = dirs.items[cursor];
        _ = scratch.reset(.retain_capacity);
        const listing = workspace.list(io, scratch.allocator(), root, dir) catch |err| {
            if (cursor == 0 or err == error.OutOfMemory or err == error.Canceled) return err;
            result.skipped += 1;
            continue;
        };
        result.skipped += listing.skipped;
        result.limited = result.limited or listing.limited;
        for (listing.items) |item| {
            try io.checkCancel();
            if (stop) |event| if (event.isSet()) return error.Canceled;
            if (visited >= 10000 or bytes >= max_bytes) {
                result.limited = true;
                break :traversal;
            }
            visited += 1;
            if (ignored(item.name, item.directory)) {
                result.skipped += 1;
                continue;
            }
            var buffer: [1024]u8 = undefined;
            const path = if (dir.len == 0) item.name else std.fmt.bufPrint(&buffer, "{s}/{s}", .{ dir, item.name }) catch {
                result.skipped += 1;
                result.limited = true;
                continue;
            };
            if (item.directory) {
                try dirs.append(a, try a.dupe(u8, path));
                continue;
            }
            if (q.extension) |ext| {
                const dot = std.mem.findScalarLast(u8, item.name, '.') orelse continue;
                if (!std.ascii.eqlIgnoreCase(item.name[dot + 1 ..], ext)) continue;
            }
            result.scanned += 1;
            if (q.mode == .filename) {
                if (q.query.len != 0 and std.ascii.findIgnoreCase(item.name, q.query) == null) continue;
                if (path.len + 1 > output_left) {
                    result.limited = true;
                    break :traversal;
                }
                try hits.append(a, .{ .path = try a.dupe(u8, path) });
                output_left -= path.len + 1;
            } else {
                const text = workspace.readForRange(io, std.heap.page_allocator, root, path) catch |err| {
                    if (err == error.OutOfMemory or err == error.Canceled) return err;
                    if (err == error.FileTooBig or err == error.StreamTooLong) result.limited = true;
                    result.skipped += 1;
                    continue;
                };
                defer std.heap.page_allocator.free(text);
                if (text.len > max_bytes - bytes) {
                    result.limited = true;
                    break :traversal;
                }
                bytes += text.len;
                var lines = std.mem.splitScalar(u8, text, '\n');
                var number: usize = 0;
                while (lines.next()) |line| {
                    number += 1;
                    if (number % 4096 == 0) {
                        try io.checkCancel();
                        if (stop) |event| if (event.isSet()) return error.Canceled;
                    }
                    const at = std.ascii.findIgnoreCase(line, q.query) orelse continue;
                    const snippet = excerpt(std.mem.trimEnd(u8, line, "\r"), at, q.query.len);
                    const size = path.len + 16 + snippet.len;
                    if (size > output_left) {
                        result.limited = true;
                        break :traversal;
                    }
                    try hits.append(a, .{ .path = try a.dupe(u8, path), .line = number, .excerpt = try a.dupe(u8, snippet) });
                    output_left -= size;
                    if (hits.items.len == 100 or output_left == 0) break;
                }
            }
            if (hits.items.len == 100 or output_left == 0) {
                result.limited = true;
                break :traversal;
            }
        }
    }
    result.matches = hits.items;
    return result;
}
