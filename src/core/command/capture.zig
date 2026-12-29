//! Per-pipe command transcript. Keep small outputs intact and fit longer
//! excerpts, including diagnostics and markers, in the tool's 6 KiB budget.
const std = @import("std");
const Capture = @This();
const limit = 6144;
const head = 1536;
const ring = limit - head;
const tail = 3200;

bytes: [limit]u8 = undefined,
total: usize = 0,
line: [320]u8 = undefined,
line_len: usize = 0,
errors: [3]Diagnostic = undefined,
count: usize = 0,

const Diagnostic = struct { text: [320]u8, len: usize, end: usize };

pub fn append(c: *Capture, input: []const u8) void {
    const prefix = @min(head -| c.total, input.len);
    if (prefix != 0) {
        @memcpy(c.bytes[c.total..][0..prefix], input[0..prefix]);
        c.total += prefix;
    }
    var rest = input[prefix..];
    while (rest.len != 0) {
        const start = head + (c.total - head) % ring;
        const n = @min(limit - start, rest.len);
        @memcpy(c.bytes[start..][0..n], rest[0..n]);
        c.scan(rest[0..n]);
        c.total += n;
        rest = rest[n..];
    }
}

// Match across reads without retaining unbounded lines or scanning again
// once the diagnostic slots are full.
fn scan(c: *Capture, chunk: []const u8) void {
    var pos: usize = 0;
    while (pos < chunk.len and c.count < c.errors.len) {
        const end = std.mem.findScalarPos(u8, chunk, pos, '\n') orelse chunk.len;
        const n = @min(end - pos, c.line.len - c.line_len);
        @memcpy(c.line[c.line_len..][0..n], chunk[pos..][0..n]);
        c.line_len += n;
        if (end == chunk.len) return;
        const line = c.line[0..c.line_len];
        if (std.ascii.findIgnoreCase(line, "error") != null or std.ascii.findIgnoreCase(line, "failed") != null or std.mem.find(u8, line, "错误") != null) {
            c.errors[c.count] = .{ .text = c.line, .len = line.len, .end = c.total + end + 1 };
            c.count += 1;
        }
        c.line_len = 0;
        pos = end + 1;
    }
}

pub fn finish(c: *Capture, arena: std.mem.Allocator) ![]const u8 {
    if (c.total <= limit) return clean(try arena.dupe(u8, c.bytes[0..c.total]));
    const out = try arena.alloc(u8, limit);
    @memcpy(out[0..head], c.bytes[0..head]);
    var used: usize = head;
    var diagnostics = false;
    for (c.errors[0..c.count]) |item| {
        if (item.end > c.total - tail) break;
        if (!diagnostics) {
            const label = "\n… 错误摘录 …\n";
            @memcpy(out[used..][0..label.len], label);
            used += label.len;
            diagnostics = true;
        }
        @memcpy(out[used..][0..item.len], item.text[0..item.len]);
        used += item.len;
        out[used] = '\n';
        used += 1;
    }
    const marker = try std.fmt.bufPrint(out[used..], "\n… 已省略部分输出（共 {d} 字节）…\n", .{c.total});
    used += marker.len;
    const start = head + (c.total - tail - head) % ring;
    const first = @min(limit - start, tail);
    @memcpy(out[used..][0..first], c.bytes[start..][0..first]);
    @memcpy(out[used + first ..][0 .. tail - first], c.bytes[head..][0 .. tail - first]);
    return clean(out[0 .. used + tail]);
}

// Preserve readable context around binary bytes and split UTF-8 sequences
// without expanding the transcript beyond the presentation budget.
fn clean(text: []u8) []const u8 {
    var i: usize = 0;
    while (i < text.len) {
        const n = std.unicode.utf8ByteSequenceLength(text[i]) catch 0;
        if (text[i] == 0 or n == 0 or i + n > text.len or !std.unicode.utf8ValidateSlice(text[i..][0..n])) {
            text[i] = '?';
            i += 1;
        } else i += n;
    }
    return text;
}

test "split diagnostic survives ring wraps, invalid bytes and split code points" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Capture = .{};
    const padding: [head - 1]u8 = @splat('a');
    c.append(&padding);
    c.append("行\nfile.zig:4: Er");
    c.append("ror: 类型不匹配\n");
    for (0..5000) |_| c.append("进度");
    c.append("\x00\xff完成");
    const text = try c.finish(arena.allocator());
    try std.testing.expect(std.unicode.utf8ValidateSlice(text));
    try std.testing.expect(std.mem.find(u8, text, "file.zig:4: Error: 类型不匹配") != null);
    try std.testing.expect(std.mem.endsWith(u8, text, "??完成"));
}
