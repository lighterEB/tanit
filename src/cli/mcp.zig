//! Terminal confirmation adapter for host-agnostic MCP sessions.
const std = @import("std");
const mcp = @import("../runtime/mcp.zig");
const Chat = @import("../core/chat.zig");
const eq = std.mem.eql;

pub const load = mcp.load;
pub const disconnect = mcp.disconnect;

pub fn handle(
    chat: *Chat,
    config: ?mcp.Config,
    env: *const std.process.Environ.Map,
    model: []const u8,
    line: []const u8,
    reader: *std.Io.Reader,
) !bool {
    const terminal = std.Io.File.stderr();
    if (!eq(u8, line, "/mcp") and !std.mem.startsWith(u8, line, "/mcp ")) return false;
    const cfg = config orelse return error.ServiceDisabled;
    const io = chat.io;
    if (eq(u8, line, "/mcp disconnect")) {
        mcp.disconnect(chat);
        try terminal.writeStreamingAll(io, "已断开 MCP 服务。\n");
        return true;
    }
    const connected = mcp.refresh(chat);
    if (eq(u8, line, "/mcp connect") and !connected) {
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
        try mcp.connect(chat, cfg, token, model);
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
