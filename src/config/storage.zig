//! Versioned settings on disk. Only non-secret fields belong in this schema.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Network = @import("../core/network.zig").Settings;
const Protocol = @import("../core/provider.zig").Protocol;
const default_kib = @import("../core/context.zig").default_kib;

pub const limit = 1024 * 1024;

pub const Record = struct {
    endpoint: []const u8,
    model: []const u8,
    protocol: Protocol = .chat,
    name: []const u8 = "",
    models: []const []const u8 = &.{},
    bearer: bool = false,
    tools: bool = false,
    include_usage: bool = false,
    context_kib: u16 = default_kib,
};

const Route = struct {
    mode: @FieldType(Network, "mode") = .direct,
    host: []const u8 = "",
    port: u16 = 8080,
    bypass: []const u8 = "",
    username: []const u8 = "",
};

// Version 1 stored the active profile at the root. Version 2 keeps that layout
// but permits an empty active slot and an ordered list of saved providers.
pub const File = struct {
    version: u8 = 1,
    endpoint: []const u8,
    model: []const u8,
    protocol: Protocol = .chat,
    name: []const u8 = "",
    models: []const []const u8 = &.{},
    bearer: bool = false,
    tools: bool = false,
    include_usage: bool = false,
    context_kib: u16 = default_kib,
    others: []const Record = &.{},
    network: Route = .{},

    pub fn init(active: Record, others: []const Record, network: Network) File {
        return .{
            .version = 2,
            .protocol = active.protocol,
            .name = active.name,
            .endpoint = active.endpoint,
            .model = active.model,
            .models = active.models,
            .bearer = active.bearer,
            .tools = active.tools,
            .context_kib = active.context_kib,
            .include_usage = active.include_usage,
            .others = others,
            .network = .{
                .mode = network.mode,
                .host = network.host,
                .port = network.port,
                .bypass = network.bypass,
                .username = network.username,
            },
        };
    }

    pub fn record(self: File) Record {
        return .{
            .protocol = self.protocol,
            .name = self.name,
            .endpoint = self.endpoint,
            .model = self.model,
            .models = self.models,
            .bearer = self.bearer,
            .tools = self.tools,
            .context_kib = self.context_kib,
            .include_usage = self.include_usage,
        };
    }

    pub fn save(self: File, a: Allocator, io: std.Io, path: []const u8, legacy: ?[]const u8) !void {
        const bytes = try std.json.Stringify.valueAlloc(a, self, .{ .whitespace = .indent_2 });
        defer a.free(bytes);
        if (bytes.len > limit) return error.FileTooBig;
        if (legacy) |data| try preserveOriginal(a, io, path, data);
        try publish(io, path, bytes, true);
    }
};

fn preserveOriginal(a: Allocator, io: std.Io, path: []const u8, data: []const u8) !void {
    const current = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(limit));
    defer a.free(current);
    if (!std.mem.eql(u8, data, current)) return error.FileChanged;
    const backup = try a.print("{s}.v1", .{path});
    defer a.free(backup);
    publish(io, backup, data, false) catch |err| switch (err) {
        error.PathAlreadyExists => {
            const existing = try std.Io.Dir.cwd().readFileAlloc(io, backup, a, .limited(limit));
            defer a.free(existing);
            if (!std.mem.eql(u8, existing, data)) return error.BackupConflict;
        },
        else => return err,
    };
}

fn publish(io: std.Io, path: []const u8, data: []const u8, replace: bool) !void {
    var file = try std.Io.Dir.cwd().createFileAtomic(io, path, .{
        .replace = replace,
        .make_path = true,
        .permissions = if (@import("builtin").os.tag == .windows) .default_file else .fromMode(0o600),
    });
    defer file.deinit(io);
    try file.file.writeStreamingAll(io, data);
    try file.file.sync(io);
    if (replace) try file.replace(io) else try file.link(io);
}
