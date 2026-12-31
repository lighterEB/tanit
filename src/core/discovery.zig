const std = @import("std");
const Config = @import("provider.zig").Config;
const Discovery = @This();
const Entry = struct {
    id: []const u8,
    supported_parameters: ?std.json.Value = null,
    capabilities: ?std.json.Value = null,
    architecture: ?std.json.Value = null,
    context_length: ?std.json.Value = null,
    max_output_tokens: ?std.json.Value = null,
    pricing: ?std.json.Value = null,

    fn has(raw: ?std.json.Value, name: []const u8) bool {
        const v = raw orelse return false;
        if (v == .array) for (v.array.items) |value| {
            if (value == .string and std.mem.eql(u8, value.string, name)) return true;
        };
        if (v == .object) {
            const flag = v.object.get(name) orelse return false;
            return flag == .bool and flag.bool;
        }
        return false;
    }
    pub fn supports(self: Entry, name: []const u8) bool {
        return has(self.supported_parameters, name) or has(self.capabilities, name);
    }
    pub fn images(self: Entry) bool {
        if (self.supports("vision")) return true;
        const arch = self.architecture orelse return false;
        return arch == .object and has(arch.object.get("input_modalities"), "image");
    }
    pub fn limit(raw: ?std.json.Value) ?u32 {
        const v = raw orelse return null;
        if (v != .integer or v.integer < 1000 or v.integer > 4096000) return null;
        return @intCast(@divTrunc(v.integer, 1000));
    }
    pub fn price(self: Entry, key: []const u8) ?f64 {
        const rates = self.pricing orelse return null;
        if (rates != .object) return null;
        const raw = rates.object.get(key) orelse return null;
        if (raw != .string) return null;
        const rate = std.fmt.parseFloat(f64, raw.string) catch return null;
        return if (std.math.isFinite(rate) and rate >= 0 and rate <= 1) rate * 1e6 else null;
    }
};
const Response = struct { data: []Entry };

arena: std.heap.ArenaAllocator,
io: std.Io,
uri: std.Uri,
protocol: @import("provider.zig").Protocol,
key: []u8,
network: @import("network.zig").Settings,
models: []const Entry = &.{},
failure: ?anyerror = null,
stop: std.Io.Event = .unset,
wake: std.Io.Event = .unset,
done: std.Io.Event = .unset,
task: std.Io.Future(void) = undefined,

pub fn start(a: std.mem.Allocator, io: std.Io, config: Config) !*Discovery {
    _ = try config.validate();
    const suffix = config.protocol.suffix();
    const url = std.mem.trimEnd(u8, config.endpoint, "/");
    if (!std.mem.endsWith(u8, url, suffix)) return error.NonstandardPath;
    const d = try a.create(Discovery);
    errdefer a.destroy(d);
    d.arena = .init(a);
    errdefer d.arena.deinit();
    const arena = d.arena.allocator();
    const target = try arena.print("{s}/models", .{url[0 .. url.len - suffix.len]});
    const key = try arena.dupe(u8, config.key);
    errdefer std.crypto.secureZero(u8, key);
    const settings = try config.network.snapshot(arena);
    errdefer settings.wipeSnapshot();
    d.* = .{ .arena = d.arena, .io = io, .uri = try std.Uri.parse(target), .protocol = config.protocol, .key = key, .network = settings };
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
    d.network.wipeSnapshot();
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
    const req = try @import("network.zig").Request.send(a, d.io, d.network, d.uri, d.protocol, d.key, null);
    defer req.destroy();
    const response = try req.receiveHead();
    switch (response.status) {
        .ok => {},
        .unauthorized, .forbidden => return error.AuthenticationFailed,
        else => return error.HttpStatus,
    }
    var buffer: [8192]u8 = undefined;
    const bytes = try req.reader(response, &buffer).allocRemaining(a, .limited(1024 * 1024));
    defer a.free(bytes);
    if (d.protocol == .gemini) {
        const Model = struct { name: []const u8, supportedGenerationMethods: []const []const u8 = &.{}, inputTokenLimit: ?std.json.Value = null, outputTokenLimit: ?std.json.Value = null };
        const arena = d.arena.allocator();
        const list = try std.json.parseFromSliceLeaky(struct { models: []const Model }, arena, bytes, .{ .ignore_unknown_fields = true, .allocate = .alloc_always });
        var entries: std.ArrayList(Entry) = .empty;
        for (list.models) |model| {
            if (!std.mem.startsWith(u8, model.name, "models/")) continue;
            const id = model.name[7..];
            if (!@import("gemini.zig").validModel(id)) continue;
            for (model.supportedGenerationMethods) |method| {
                if (!std.mem.eql(u8, method, "generateContent")) continue;
                try entries.append(arena, .{ .id = id, .context_length = model.inputTokenLimit, .max_output_tokens = model.outputTokenLimit });
                break;
            }
        }
        if (entries.items.len == 0) return error.NoModels;
        d.models = entries.items;
        return;
    }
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
