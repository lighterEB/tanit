const std = @import("std");
const Turn = @import("turn.zig");
const Policy = @import("../core/permissions.zig");
const eq = std.mem.eql;

fn describe(turn: Turn, scope: Policy.Scope, target: Policy.Target, value: []const u8) !void {
    const a = turn.runtime.chat.allocator;
    const terminal = std.Io.File.stderr();
    const io = turn.runtime.chat.io;
    const lifetime: []const u8 = if (scope == .task) "当前任务及其续做" else "本次会话";
    const action: []const u8 = switch (target) {
        .file => "读取文件",
        .directory => "递归读取目录下的文件",
        .check => "运行指定检查（非沙箱，可访问项目外文件和网络）",
    };
    const detail = try std.json.Stringify.valueAlloc(a, .{ .project = turn.runtime.project, .target = value }, .{ .escape_unicode = true });
    defer a.free(detail);
    try terminal.writeStreamingAll(io, lifetime);
    try terminal.writeStreamingAll(io, " · ");
    try terminal.writeStreamingAll(io, action);
    try terminal.writeStreamingAll(io, " · ");
    try terminal.writeStreamingAll(io, detail);
    try terminal.writeStreamingAll(io, "\n");
}

pub fn handle(turn: Turn, line: []const u8, reader: *std.Io.Reader) !bool {
    const p = turn.runtime.permissions;
    const io = turn.runtime.chat.io;
    const terminal = std.Io.File.stderr();
    var buf: [256]u8 = undefined;
    if (eq(u8, line, "/permissions")) {
        if (p.entries.items.len == 0) try terminal.writeStreamingAll(io, "没有临时授权。\n");
        for (p.entries.items) |g| {
            try terminal.writeStreamingAll(io, try std.fmt.bufPrint(&buf, "#{d} · ", .{g.id}));
            try describe(turn, g.scope, g.target, g.value);
        }
        return true;
    }
    if (std.mem.startsWith(u8, line, "/revoke ")) {
        const arg = line[8..];
        if (eq(u8, arg, "all")) p.clear() else try p.revoke(std.fmt.parseInt(usize, arg, 10) catch return error.InvalidGrant);
        try terminal.writeStreamingAll(io, "已撤销授权。\n");
        return true;
    }
    if (!std.mem.startsWith(u8, line, "/grant ")) return false;
    const enabled = turn.runtime.policy.ask orelse return error.InvalidGrant;
    if (turn.runtime.chat.max_tool_calls == 0) return error.InvalidGrant;
    var parts = std.mem.splitScalar(u8, line[7..], ' ');
    const scope = std.meta.stringToEnum(Policy.Scope, parts.first()) orelse return error.InvalidGrant;
    const kind = parts.next() orelse return error.InvalidGrant;
    const check = eq(u8, kind, "check");
    if (check) {
        if (parts.index != null or turn.runtime.policy.check == null or !enabled.contains(.command)) return error.InvalidGrant;
    } else if (!eq(u8, kind, "read") or !enabled.contains(.read)) return error.InvalidGrant;
    const value = if (check) turn.runtime.policy.check.? else parts.rest();
    const target: Policy.Target = if (check) .check else if (std.mem.endsWith(u8, value, "/")) .directory else .file;
    if (check) {
        try describe(turn, scope, target, value);
        var random: [3]u8 = undefined;
        io.random(&random);
        const code = std.fmt.bytesToHex(random, .lower);
        try terminal.writeStreamingAll(io, try std.fmt.bufPrint(&buf, "检查命令可执行项目代码，后续不再逐次询问。输入 {s} 并回车确认：", .{code}));
        const answer = try reader.takeDelimiter('\n') orelse return error.InvalidGrant;
        if (!eq(u8, std.mem.trimEnd(u8, answer, "\r"), &code)) {
            try terminal.writeStreamingAll(io, "未授权。\n");
            return true;
        }
    }
    const last = turn.runtime.chat.outcomes.last();
    const task = turn.taskId(if (last) |outcome| outcome.resumable() else false);
    const grant = try p.add(scope, task, target, value);
    try terminal.writeStreamingAll(io, try std.fmt.bufPrint(&buf, "已授权 #{d} · ", .{grant.id}));
    try describe(turn, scope, target, grant.value);
    try terminal.writeStreamingAll(io, "操作结果可能发送给模型。\n");
    return true;
}
