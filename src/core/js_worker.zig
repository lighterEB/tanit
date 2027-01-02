const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const limit = 65536;
const snapshot_limit = 8 * 1024 * 1024;
pub const max_files = 32;
const Snapshot = extern struct { path: [*]const u8, path_len: usize, data: [*]const u8, len: usize, text: bool };
extern fn tanit_eval(files: [*]const Snapshot, count: usize, code: [*:0]const u8, len: usize, output: [*]u8, size: *usize) c_int;

pub fn dispatch(args: std.process.Args) ?u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const argv = args.toSlice(a) catch return 2;
    if (argv.len != 2 or !std.mem.eql(u8, argv[1], "--js-worker")) return null;
    var threaded = Io.Threaded.init(a, .{});
    defer threaded.deinit();
    return worker(threaded.io(), a) catch 2;
}

fn worker(io: Io, a: Allocator) !u8 {
    var buf: [4096]u8 = undefined;
    var in = Io.File.stdin().readerStreaming(io, &buf);
    const n = try in.interface.takeInt(u32, .little);
    if (n == 0 or n > limit) return 2;
    const code = try a.allocSentinel(u8, n, 0);
    try in.interface.readSliceAll(code);
    if (!std.unicode.utf8ValidateSlice(code)) return 2;
    const count = try in.interface.takeInt(u32, .little);
    if (count > max_files) return 2;
    const files = try a.alloc(Snapshot, count);
    var remaining: usize = snapshot_limit;
    for (files) |*file| {
        const path_len = try in.interface.takeInt(u32, .little);
        if (path_len == 0 or path_len > 1024) return 2;
        const path = try a.alloc(u8, path_len);
        try in.interface.readSliceAll(path);
        const len = try in.interface.takeInt(u32, .little);
        if (len > remaining) return 2;
        remaining -= len;
        const bytes = try a.alloc(u8, len);
        try in.interface.readSliceAll(bytes);
        file.* = .{ .path = path.ptr, .path_len = path.len, .data = bytes.ptr, .len = len, .text = std.unicode.utf8ValidateSlice(bytes) };
    }
    const out = try a.alloc(u8, limit);
    var size: usize = limit;
    const status = tanit_eval(files.ptr, files.len, code, n, out.ptr, &size);
    try Io.File.stdout().writeStreamingAll(io, out[0..size]);
    return @intCast(status);
}

pub const Script = struct { code: []const u8, read_files: []const []const u8 = &.{} };
const Result = @import("tools.zig").Result;

fn exchange(io: Io, child: *std.process.Child, input: []const u8, output: []u8, done: *Io.Event) anyerror!Result {
    defer done.set(io);
    try child.stdin.?.writeStreamingAll(io, input);
    child.stdin.?.close(io);
    child.stdin = null;
    var reader = child.stdout.?.readerStreaming(io, &.{});
    const count = try reader.interface.readSliceShort(output);
    if (count > limit or !std.unicode.utf8ValidateSlice(output[0..count])) return error.InvalidOutput;
    const term = try child.wait(io);
    if (term != .exited) return error.WorkerFailed;
    return switch (term.exited) {
        0 => .{ .status = .success, .text = if (count == 0) "undefined" else output[0..count] },
        1 => .{ .status = .failed, .text = if (count == 0) "JavaScript error" else output[0..count] },
        3 => .{ .status = .failed, .text = "JavaScript output exceeded 64 KiB." },
        else => error.WorkerFailed,
    };
}

// Each byte string has a little-endian u32 length. The child never resolves paths.
fn field(w: *Io.Writer, bytes: []const u8) !void {
    try w.writeInt(u32, @intCast(bytes.len), .little);
    try w.writeAll(bytes);
}

pub fn run(io: Io, a: Allocator, root: []const u8, script: Script) !Result {
    var frame: Io.Writer.Allocating = .init(std.heap.page_allocator);
    defer frame.deinit();
    const w = &frame.writer;
    try field(w, script.code);
    try w.writeInt(u32, @intCast(script.read_files.len), .little);
    var remaining: usize = snapshot_limit;
    for (script.read_files) |path| {
        if (!std.fs.path.isAbsolute(root)) return error.InvalidProject;
        const bytes = try @import("workspace.zig").snapshot(io, std.heap.page_allocator, root, path, remaining);
        defer std.heap.page_allocator.free(bytes);
        remaining -= bytes.len;
        try field(w, path);
        try field(w, bytes);
    }
    const input = frame.written();
    const exe = try std.process.executablePathAlloc(io, a);
    var env = std.process.Environ.Map.init(a);
    defer env.deinit();
    const output = try a.alloc(u8, limit + 1);
    var child = try std.process.spawn(io, .{
        .argv = &.{ exe, "--js-worker" },
        .environ_map = &env,
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .ignore,
        .create_no_window = true,
    });
    defer child.kill(io);
    var done: Io.Event = .unset;
    var task = try io.concurrent(exchange, .{ io, &child, input, output, &done });
    done.waitTimeout(io, .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(5) } }) catch |err| {
        _ = task.cancel(io) catch {};
        return err;
    };
    return task.await(io);
}
