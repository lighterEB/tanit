//! Explicit user configuration only. A profile restricts an existing selection, never enables it.
const std = @import("std");
const Options = @import("options.zig");
const profiles = @import("../core/profiles.zig");
const Turn = @import("turn.zig");

pub fn prepare(io: std.Io, a: std.mem.Allocator, home: ?[]const u8, root: []const u8, model: []const u8, opts: *Options) ![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    if (opts.user_instructions) {
        const body = @import("../core/workspace.zig").read(io, a, home orelse return error.NoUserInstructions, ".config/tanit/AGENTS.md") catch |err| switch (err) {
            error.FileNotFound => return error.NoUserInstructions,
            else => return err,
        };
        try text.print(a, "【用户指令】\n{s}\n【结束】\n", .{body});
    }
    if (opts.role) |name| {
        const profile = profiles.load(io, a, home, name, model) catch |err| switch (err) {
            error.FileNotFound => return error.UnknownProfile,
            else => return err,
        };
        opts.role_skills = profile.skills;
        opts.role_limits = profile.limits;
        if (opts.ask) |enabled| if (!enabled.subsetOf(profile.tools)) return error.ProfileDenied;
        if (opts.read != null and !profile.tools.contains(.read)) return error.ProfileDenied;
        if (opts.service != null and !profile.mcp) return error.ProfileDenied;
        try text.print(a, "【角色指令：{s}】\n{s}\n【结束】\n", .{ name, profile.instructions });
    }
    if (opts.scope) |dir| try text.appendSlice(a, try @import("../core/guidance.zig").render(io, a, root, dir));
    return text.items;
}

pub fn preview(t: Turn) !void {
    const terminal = std.Io.File.stderr();
    if (t.capacity) |capacity| {
        var buf: [192]u8 = undefined;
        try terminal.writeStreamingAll(t.chat.io, try std.fmt.bufPrint(&buf, "模型策略 · 声明容量 {d} Token · 每次输出上限 {d} Token\n", .{ capacity, t.opts.max_output_tokens.? }));
    }
    if (t.guidance.len == 0 and (t.template.len == 0 or t.chat.sent_requests.items.len != 0))
        return terminal.writeStreamingAll(t.chat.io, "没有选择用户指令、角色、目录指令或模板。\n");
    const safeWrite = @import("skills.zig").safeWrite;
    try safeWrite(t.chat.io, terminal, t.chat.allocator, t.guidance);
    if (t.chat.sent_requests.items.len == 0) try safeWrite(t.chat.io, terminal, t.chat.allocator, t.template);
}

pub fn timeout(io: std.Io, phase: []const u8) !void {
    const terminal = std.Io.File.stderr();
    const labels = .{
        .request_setup = "准备模型请求",
        .connecting = "连接模型服务",
        .awaiting_headers = "等待响应头",
        .streaming_before_text = "等待首段正文",
        .streaming_after_text = "接收后续内容",
        .tool_approval = "等待工具审批",
        .tool_execution = "执行工具",
        .tool_result = "保存工具结果",
        .completed = "结束本轮",
    };
    inline for (comptime std.meta.fieldNames(@TypeOf(labels))) |key| {
        if (std.mem.eql(u8, phase, key)) return terminal.writeStreamingAll(io, "超时时所处阶段：" ++ @field(labels, key) ++ "。\n");
    }
}
