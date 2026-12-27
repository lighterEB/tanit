const std = @import("std");
const workspace = @import("workspace.zig");
const Allocator = std.mem.Allocator;

pub const Mode = enum { filename, content };
pub const Query = struct {
    mode: Mode,
    query: []const u8,

    pub fn validate(q: Query) !void {
        if (q.query.len > 256 or std.mem.trim(u8, q.query, " \t").len == 0 or std.mem.findAny(u8, q.query, "\r\n\x00") != null) return error.InvalidQuery;
    }
};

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
    try dirs.append(a, "");
    var hits: std.ArrayList(Match) = .empty;
    var result = Results{ .matches = &.{}, .scanned = 0, .skipped = 0, .limited = false };
    var bytes: usize = 0;
    var visited: usize = 0;
    var output_size: usize = 0;
    var cursor: usize = 0;
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    traversal: while (cursor < dirs.items.len) : (cursor += 1) {
        if (stop) |event| if (event.isSet()) return error.Canceled;
        const dir = dirs.items[cursor];
        _ = scratch.reset(.retain_capacity);
        const listing = workspace.list(io, scratch.allocator(), root, dir) catch |err| {
            if (dir.len == 0 or err == error.OutOfMemory or err == error.Canceled) return err;
            result.skipped += 1;
            continue;
        };
        result.skipped += listing.skipped;
        result.limited = result.limited or listing.limited;
        for (listing.items) |item| {
            try io.checkCancel();
            if (stop) |event| if (event.isSet()) return error.Canceled;
            if (visited >= 10000 or bytes >= 32 * 1024 * 1024) {
                result.limited = true;
                break :traversal;
            }
            visited += 1;
            if (item.name[0] == '.' or (item.directory and (std.mem.eql(u8, item.name, "node_modules") or std.mem.eql(u8, item.name, "zig-out") or std.mem.eql(u8, item.name, "zig-pkg")))) {
                result.skipped += 1;
                continue;
            }
            var buffer: [1024]u8 = undefined;
            const path = if (dir.len == 0) item.name else std.fmt.bufPrint(&buffer, "{s}/{s}", .{ dir, item.name }) catch {
                result.skipped += 1;
                continue;
            };
            if (item.directory) {
                try dirs.append(a, try a.dupe(u8, path));
                continue;
            }
            result.scanned += 1;
            if (q.mode == .filename) {
                if (std.ascii.findIgnoreCase(item.name, q.query) == null) continue;
                try hits.append(a, .{ .path = try a.dupe(u8, path) });
                output_size += path.len + 1;
            } else {
                const text = workspace.read(io, std.heap.page_allocator, root, path) catch |err| {
                    if (err == error.OutOfMemory or err == error.Canceled) return err;
                    result.skipped += 1;
                    continue;
                };
                defer std.heap.page_allocator.free(text);
                bytes += text.len;
                var lines = std.mem.splitScalar(u8, text, '\n');
                var number: usize = 0;
                while (lines.next()) |line| {
                    number += 1;
                    const at = std.ascii.findIgnoreCase(line, q.query) orelse continue;
                    const snippet = excerpt(line, at, q.query.len);
                    try hits.append(a, .{ .path = try a.dupe(u8, path), .line = number, .excerpt = try a.dupe(u8, snippet) });
                    output_size += path.len + 16 + snippet.len;
                    if (hits.items.len == 100 or output_size >= 30000) break;
                }
            }
            if (hits.items.len == 100 or output_size >= 30000) {
                result.limited = true;
                break :traversal;
            }
        }
    }
    result.matches = hits.items;
    return result;
}
