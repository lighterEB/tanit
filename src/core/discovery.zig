const std = @import("std");
const Config = @import("provider.zig").Config;
const Discovery = @This();
const Entry = struct { id: []const u8 };
const Response = struct { data: []Entry };

arena: std.heap.ArenaAllocator,
io: std.Io,
uri: std.Uri,
key: []u8,
models: []const Entry = &.{},
failure: ?anyerror = null,
stop: std.Io.Event = .unset,
wake: std.Io.Event = .unset,
done: std.Io.Event = .unset,
task: std.Io.Future(void) = undefined,

pub fn start(a: std.mem.Allocator, io: std.Io, config: Config) !*Discovery {
    _ = try config.validate();
    const suffix = "/chat/completions";
    const url = std.mem.trimEnd(u8, config.endpoint, "/");
    if (!std.mem.endsWith(u8, url, suffix)) return error.NonstandardPath;
    const d = try a.create(Discovery);
    errdefer a.destroy(d);
    d.arena = .init(a);
    errdefer d.arena.deinit();
    const arena = d.arena.allocator();
    const target = try arena.print("{s}/models", .{url[0 .. url.len - suffix.len]});
    const key = try arena.dupe(u8, config.key);
    d.* = .{ .arena = d.arena, .io = io, .uri = try std.Uri.parse(target), .key = key };
    d.task = try io.concurrent(supervise, .{d});
    return d;
}

pub fn cancel(d: *Discovery) void {
    d.stop.set(d.io);
    d.wake.set(d.io);
}

pub fn destroy(d: *Discovery) void {
    d.cancel();
    d.task.await(d.io);
    const a = d.arena.child_allocator;
    std.crypto.secureZero(u8, d.key);
    d.arena.deinit();
    a.destroy(d);
}

fn supervise(d: *Discovery) void {
    defer d.done.set(d.io);
    var worker = d.io.concurrent(request, .{d}) catch |err| {
        d.failure = err;
        return;
    };
    d.wake.waitUncancelable(d.io);
    if (d.stop.isSet()) worker.cancel(d.io) else worker.await(d.io);
}

fn request(d: *Discovery) void {
    defer d.wake.set(d.io);
    if (d.stop.isSet()) return;
    d.fetch() catch |err| {
        d.failure = err;
    };
}

fn fetch(d: *Discovery) !void {
    const a = d.arena.child_allocator;
    const auth = try a.print("Bearer {s}", .{d.key});
    defer {
        std.crypto.secureZero(u8, auth);
        a.free(auth);
    }
    var client: std.http.Client = .{ .allocator = a, .io = d.io };
    defer client.deinit();
    var req = try client.request(.GET, d.uri, .{
        .keep_alive = false,
        .redirect_behavior = .unhandled,
        .headers = .{
            .authorization = if (d.key.len == 0) .omit else .{ .override = auth },
            .accept_encoding = .{ .override = "identity" },
        },
    });
    defer {
        if (req.connection) |conn| conn.closing = true;
        req.deinit();
    }
    try req.sendBodiless();
    var response = try req.receiveHead(&.{});
    switch (response.head.status) {
        .ok => {},
        .unauthorized, .forbidden => return error.AuthenticationFailed,
        else => return error.HttpStatus,
    }
    var buffer: [8192]u8 = undefined;
    const bytes = try response.reader(&buffer).allocRemaining(a, .limited(1024 * 1024));
    defer a.free(bytes);
    const parsed = try std.json.parseFromSlice(Response, d.arena.allocator(), bytes, .{ .ignore_unknown_fields = true, .allocate = .alloc_always });
    const entries = parsed.value.data;
    var count: usize = 0;
    for (entries) |entry| {
        if (entry.id.len == 0 or entry.id.len > 512 or std.mem.findAny(u8, entry.id, "\r\n\x00") != null) continue;
        entries[count] = entry;
        count += 1;
    }
    if (count == 0) return error.NoModels;
    d.models = entries[0..count];
}
