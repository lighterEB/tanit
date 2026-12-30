//! Versioned settings on disk. Only non-secret fields belong in this schema.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Network = @import("../core/network.zig").Settings;
const provider = @import("../core/provider.zig");
const Protocol = provider.Protocol;
const Reasoning = provider.Reasoning;
const ReasoningMode = provider.ReasoningMode;
const default_kib = @import("../core/context.zig").default_kib;

pub const limit = 1024 * 1024;

pub const ThinkMap = struct {
    mode: ReasoningMode = .effort,
    low: []const u8 = "",
    medium: []const u8 = "",
    high: []const u8 = "",
    xhigh: []const u8 = "",
    max: []const u8 = "",

    pub fn valueFor(self: ThinkMap, level: ?Reasoning) []const u8 {
        const l = level orelse return "";
        return switch (l) {
            .low => self.low,
            .medium => self.medium,
            .high => self.high,
            .xhigh => self.xhigh,
            .max => self.max,
        };
    }

    pub fn hasAny(self: ThinkMap) bool {
        return self.low.len != 0 or self.medium.len != 0 or self.high.len != 0 or self.xhigh.len != 0 or self.max.len != 0;
    }

    pub fn eql(a: ThinkMap, b: ThinkMap) bool {
        return a.mode == b.mode and
            std.mem.eql(u8, a.low, b.low) and
            std.mem.eql(u8, a.medium, b.medium) and
            std.mem.eql(u8, a.high, b.high) and
            std.mem.eql(u8, a.xhigh, b.xhigh) and
            std.mem.eql(u8, a.max, b.max);
    }
};

pub const ModelSpec = struct {
    id: []const u8,
    tools: bool = false,
    web_search: bool = false,
    fast: bool = false,
    thinking: bool = false,
    context_k: u32 = 128,
    max_out_k: ?u32 = null,
    // Older profiles used 1024 tokens per K. Preserve untouched limits.
    decimal_output: bool = false,
    think_map: ThinkMap = .{},

    pub const max_context_k = 4096;
    pub const max_output_k = 1024;

    pub fn defaultEffort(id: []const u8) ThinkMap {
        var map: ThinkMap = .{ .low = "low", .medium = "medium", .high = "high" };
        const name = id[(if (std.mem.findScalarLast(u8, id, '/')) |i| i + 1 else 0)..];
        if (std.mem.startsWith(u8, name, "gpt-6.3-astra") or std.mem.startsWith(u8, name, "gpt-6.2-sol")) {
            map.xhigh = "xhigh";
            map.max = "max";
        }
        return map;
    }

    pub fn eql(a: ModelSpec, b: ModelSpec) bool {
        return std.mem.eql(u8, a.id, b.id) and
            a.tools == b.tools and
            a.web_search == b.web_search and
            a.fast == b.fast and
            a.thinking == b.thinking and
            a.context_k == b.context_k and
            a.max_out_k == b.max_out_k and
            a.decimal_output == b.decimal_output and
            a.think_map.eql(b.think_map);
    }
};

pub const Record = struct {
    endpoint: []const u8,
    model: []const u8,
    protocol: Protocol = .chat,
    name: []const u8 = "",
    models: []const []const u8 = &.{},
    model_specs: []const ModelSpec = &.{},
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
    model_specs: []const ModelSpec = &.{},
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
            .model_specs = active.model_specs,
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
            .model_specs = self.model_specs,
            .bearer = self.bearer,
            .tools = self.tools,
            .context_kib = self.context_kib,
            .include_usage = self.include_usage,
        };
    }

    pub fn save(self: File, a: Allocator, io: std.Io, path: []const u8, legacy: ?[]const u8) !void {
        const bytes = try std.json.Stringify.valueAlloc(a, self, .{ .whitespace = .indent_2, .emit_null_optional_fields = false });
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
