//! Host-agnostic MCP configuration loading and connection lifecycle.
const std = @import("std");
const Client = @import("../core/mcp.zig");
const Chat = @import("../core/chat.zig");
const paths = @import("../core/paths.zig");
const workspace = @import("../core/workspace.zig");

pub const Config = Client.Config;

fn validName(name: []const u8) bool {
    if (name.len == 0 or name.len > 64) return false;
    for (name) |c| if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') return false;
    return true;
}

pub fn load(io: std.Io, a: std.mem.Allocator, home: ?[]const u8, name: []const u8) !Config {
    if (!validName(name)) return error.InvalidService;
    const path = try a.print("{s}/{s}.json", .{ paths.mcp_dir, name });
    const bytes = try workspace.read(io, a, home orelse return error.InvalidService, path);
    const config = std.json.parseFromSliceLeaky(Config, a, bytes, .{}) catch return error.InvalidService;
    if (config.argv.len > 64 or config.tools.len > 64 or config.timeout > 120) return error.InvalidService;
    for (config.argv) |arg| if (arg.len > 4096 or !std.unicode.utf8ValidateSlice(arg)) return error.InvalidService;
    Client.validate(config) catch return error.InvalidService;
    return config;
}

/// Discover configured service names without reading contents or starting servers.
pub fn list(io: std.Io, a: std.mem.Allocator, home: ?[]const u8) ![]const []const u8 {
    const entries = workspace.list(io, a, home orelse return &.{}, paths.mcp_dir) catch |err| switch (err) {
        error.FileNotFound => return &.{},
        else => return err,
    };
    if (entries.limited) return error.TooManyEntries;
    var names: std.ArrayList([]const u8) = .empty;
    for (entries.items) |entry| {
        if (entry.directory or !std.mem.endsWith(u8, entry.name, ".json")) continue;
        const name = entry.name[0 .. entry.name.len - ".json".len];
        if (!validName(name)) continue;
        try names.append(a, name);
    }
    return names.items;
}

pub fn disconnect(chat: *Chat) void {
    if (chat.mcp) |client| client.close();
    chat.mcp = null;
    if (chat.enabled.count() == 0) chat.config.tool_model = "";
}

pub fn refresh(chat: *Chat) bool {
    if (chat.mcp) |client| if (!client.connected()) disconnect(chat);
    return chat.mcp != null;
}

pub fn connect(chat: *Chat, cfg: Config, token: []const u8, model: []const u8) !void {
    if (cfg.token_env != null and (token.len == 0 or token.len > 4096 or std.mem.eql(u8, token, chat.config.key)))
        return error.MissingServiceToken;
    chat.mcp = (if (cfg.url != null)
        Client.connectHttp(chat.allocator, chat.io, cfg, chat.config.network, token)
    else
        Client.connect(chat.allocator, chat.io, chat.project, cfg)) catch |err| switch (err) {
        error.OutOfMemory,
        error.Canceled,
        error.TlsInitializationFailed,
        error.CertificateHostMismatch,
        error.CertificateExpired,
        error.TlsCertificateNotVerified,
        => return err,
        else => return error.ServiceConnectFailed,
    };
    chat.config.tool_model = model;
}
