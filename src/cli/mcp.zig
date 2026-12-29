//! Configuration is inert until the terminal user confirms the exact transport and destination.
const std = @import("std");
const Client = @import("../core/mcp.zig");
const Chat = @import("../core/chat.zig");
const workspace = @import("../core/workspace.zig");
const eq = std.mem.eql;

pub fn load(io: std.Io, a: std.mem.Allocator, home: ?[]const u8, name: []const u8) !Client.Config {
    if (name.len == 0 or name.len > 64) return error.InvalidService;
    for (name) |c| if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') return error.InvalidService;
    const path = try a.print(".config/tanit/mcp/{s}.json", .{name});
    const bytes = try workspace.read(io, a, home orelse return error.InvalidService, path);
    const config = std.json.parseFromSliceLeaky(Client.Config, a, bytes, .{}) catch return error.InvalidService;
    if (config.argv.len > 64 or config.tools.len > 64 or config.timeout > 120) return error.InvalidService;
    for (config.argv) |arg| if (arg.len > 4096 or !std.unicode.utf8ValidateSlice(arg)) return error.InvalidService;
    Client.validate(config) catch return error.InvalidService;
    return config;
}

pub fn disconnect(chat: *Chat) void {
    if (chat.mcp) |client| client.close();
    chat.mcp = null;
}

pub fn handle(chat: *Chat, config: ?Client.Config, env: *const std.process.Environ.Map, line: []const u8, reader: *std.Io.Reader) !bool {
    const terminal = std.Io.File.stderr();
    if (!eq(u8, line, "/mcp") and !std.mem.startsWith(u8, line, "/mcp ")) return false;
    const cfg = config orelse return error.ServiceDisabled;
    const io = chat.io;
    if (eq(u8, line, "/mcp disconnect")) {
        disconnect(chat);
        if (chat.enabled.count() == 0) chat.config.tool_model = "";
        try terminal.writeStreamingAll(io, "已断开 MCP 服务。\n");
        return true;
    }
    if (chat.mcp) |client| if (!client.connected()) disconnect(chat);
    if (eq(u8, line, "/mcp connect") and chat.mcp == null) {
        const details = try std.json.Stringify.valueAlloc(chat.allocator, .{
            .project = chat.project,
            .argv = cfg.argv,
            .url = cfg.url,
            .token_env = cfg.token_env,
            .tools = cfg.tools,
            .timeout = cfg.timeout,
        }, .{ .escape_unicode = true });
        defer chat.allocator.free(details);
        var random: [3]u8 = undefined;
        io.random(&random);
        const code = std.fmt.bytesToHex(random, .lower);
        try terminal.writeStreamingAll(io, details);
        var buf: [256]u8 = undefined;
        const warning: []const u8 = if (cfg.url != null)
            "远程服务将收到连接请求和已批准的参数，工具名会发送给模型。"
        else
            "本地服务可访问项目外文件和网络，工具名会发送给模型。";
        try terminal.writeStreamingAll(io, try std.fmt.bufPrint(&buf, "\n{s}输入 {s} 并回车确认连接：", .{ warning, code }));
        const answer = try reader.takeDelimiter('\n') orelse return true;
        if (!eq(u8, std.mem.trimEnd(u8, answer, "\r"), &code)) {
            try terminal.writeStreamingAll(io, "未启动服务。\n");
            return true;
        }
        const token = if (cfg.token_env) |ref| env.get(ref) orelse return error.MissingServiceToken else "";
        if (cfg.token_env != null and (token.len == 0 or token.len > 4096 or eq(u8, token, chat.config.key)))
            return error.MissingServiceToken;
        chat.mcp = (if (cfg.url != null)
            Client.connectHttp(chat.allocator, io, cfg, chat.config.network, token)
        else
            Client.connect(chat.allocator, io, chat.project, cfg)) catch |err| switch (err) {
            error.OutOfMemory, error.Canceled, error.TlsInitializationFailed, error.CertificateHostMismatch, error.CertificateExpired, error.TlsCertificateNotVerified => return err,
            else => return error.ServiceConnectFailed,
        };
    } else if (!eq(u8, line, "/mcp") and !eq(u8, line, "/mcp tools") and !eq(u8, line, "/mcp connect")) {
        return error.InvalidServiceCommand;
    }
    if (chat.mcp) |client| {
        const names = try std.json.Stringify.valueAlloc(chat.allocator, client.names(), .{ .escape_unicode = true });
        defer chat.allocator.free(names);
        try terminal.writeStreamingAll(io, "已连接，可用工具：");
        try terminal.writeStreamingAll(io, names);
        try terminal.writeStreamingAll(io, "\n");
    } else try terminal.writeStreamingAll(io, "尚未连接。使用 /mcp connect 连接服务。\n");
    return true;
}
