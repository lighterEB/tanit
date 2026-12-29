const std = @import("std");
const Io = std.Io;
const Brief = @import("brief.zig");
const Turn = @import("turn.zig");

pub fn run(turn: Turn, arena: std.mem.Allocator, initial: []const u8) !void {
    const chat = turn.chat;
    const io = chat.io;
    _ = try chat.config.validate();
    if (turn.model.len == 0) return error.MissingModel;
    const buf = try arena.alloc(u8, chat.config.budget() + 2);
    var reader = Io.File.stdin().readerStreaming(io, buf);
    const terminal = Io.File.stderr();
    var prefix = initial;
    try terminal.writeStreamingAll(io, "Tanit · /help 查看命令，/exit 退出。\n");
    while (true) {
        try terminal.writeStreamingAll(io, "你 > ");
        const raw = try reader.interface.takeDelimiter('\n') orelse break;
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (std.mem.trim(u8, line, " \t").len == 0) continue;
        if (std.mem.eql(u8, line, "/exit") or std.mem.eql(u8, line, "/quit")) break;
        if (std.mem.eql(u8, line, "/status")) {
            try status(turn);
            try @import("recovery.zig").report(chat);
            continue;
        }
        const include = std.mem.startsWith(u8, line, "/send ");
        if (!include and line[0] == '/' and !std.mem.startsWith(u8, line, "//")) {
            try localCommand(turn, line[1..]);
            continue;
        }
        const prompt = if (include) line[6..] else if (line[0] == '/') line[1..] else line;
        const turns = chat.outcomes.items.len;
        turn.run(prefix, prompt, include) catch |err| switch (err) {
            error.SessionConflict, error.SessionSaveFailed => return err,
            error.OutOfMemory, error.WriteFailed, error.BrokenPipe => return err,
            else => report(io, err),
        };
        if (chat.outcomes.items.len > turns) prefix = "";
    }
}

fn localCommand(turn: Turn, line: []const u8) !void {
    const chat = turn.chat;
    const io = chat.io;
    const terminal = Io.File.stderr();
    var parts = std.mem.splitScalar(u8, line, ' ');
    const action = parts.first();
    const arg = std.mem.trim(u8, parts.rest(), " \t");
    const pin_turn = std.mem.eql(u8, action, "pin-turn");
    const command = std.meta.stringToEnum(Brief.Command, action);
    if (!pin_turn and !std.mem.eql(u8, action, "recap") and command == null) {
        return terminal.writeStreamingAll(io, Brief.help ++
            "/status 查看状态，/exit 退出。以 // 开头发送以 / 起始的消息。\n");
    }
    const s = turn.session orelse return terminal.writeStreamingAll(io, "请用 --session 指定会话文件。\n");
    if (command) |cmd| {
        if (cmd == .brief) {
            const preview = s.brief.render(chat.allocator) catch |err| return report(io, err);
            defer chat.allocator.free(preview);
            return terminal.writeStreamingAll(io, preview);
        }
        s.brief.change(chat.allocator, cmd, arg) catch |err| return report(io, err);
        try s.save(chat);
        try terminal.writeStreamingAll(io, "已保存到本地，尚未发送。\n");
    } else {
        Brief.recap(chat, arg, if (pin_turn) &s.brief else null) catch |err| return report(io, err);
        if (pin_turn) {
            try s.save(chat);
            try terminal.writeStreamingAll(io, "已固定摘录，使用 /brief 查看。\n");
        }
    }
}

fn status(turn: Turn) !void {
    const chat = turn.chat;
    const io = chat.io;
    const terminal = Io.File.stderr();
    var buf: [256]u8 = undefined;
    try terminal.writeStreamingAll(io, try std.fmt.bufPrint(
        &buf,
        "历史 {d} 轮 · 上限 {d} KiB · 每轮最多 {d} 次工具调用 · {s}\n",
        .{
            chat.outcomes.items.len,
            chat.config.context_kib,
            if (turn.opts.ask == null) 0 else chat.max_tool_calls,
            if (turn.session == null) "临时对话" else "本地保存",
        },
    ));
    if (turn.session) |s| {
        var pending: usize = 0;
        for (s.brief.entries.items) |entry| {
            if (entry.kind == .todo) pending += 1;
        }
        try terminal.writeStreamingAll(io, try std.fmt.bufPrint(
            &buf,
            "本地条目 {d} 条 · 待办 {d} 项 · /brief 预览\n",
            .{ s.brief.entries.items.len, pending },
        ));
    }
    if (chat.outcomes.last()) |last| {
        const check: []const u8 = if (last.verification) |v| switch (v) {
            .passed => "已通过",
            .missing => "未执行",
            .failed => "未通过",
            .stale => "需重新检查",
        } else "未指定";
        const state: []const u8 = switch (last.kind) {
            .complete => "正常结束",
            .stopped => "已停止或中断",
            .truncated => "已截断",
            .denied => "已拒绝",
            .tool_limit => "工具次数达到上限",
            .context_limit => "上下文超限",
            .failed => "失败",
        };
        const failures = if (turn.session == null) chat.tool_failures else last.tool_failures;
        const summary = if (failures) |n|
            try std.fmt.bufPrint(&buf, "上一轮：{s} · 指定检查：{s} · 工具失败 {d} 次\n", .{ state, check, n })
        else
            try std.fmt.bufPrint(&buf, "上一轮：{s} · 检查结果和工具失败次数未记录\n", .{state});
        try terminal.writeStreamingAll(io, summary);
    }
}

pub fn report(io: Io, err: anyerror) void {
    const reason: []const u8 = switch (err) {
        error.InvalidArguments => "参数不正确。请运行 tanit --help。",
        error.InvalidBrief => "请检查条目内容、编号和长度。最多 24 条，合计 8 KiB。",
        error.EmptyBrief => "还没有可发送的内容。请先使用 /pin、/summary 或 /task。",
        error.TerminalRequired => "此操作需要交互终端，请勿重定向标准输入和标准错误。",
        error.ToolLimit => "本轮已达到工具调用上限。",
        error.RepeatedToolFailure => "同一操作已失败，已阻止重复执行。请调整任务后继续。",
        error.InvalidSnapshot => "会话文件损坏或格式不受支持，未覆盖原文件。",
        error.SessionMismatch => "会话的端点、协议、模型或项目不匹配，请恢复原配置或使用新文件。",
        error.WouldBlock => "会话正被使用，请稍后重试。",
        error.SessionConflict => "会话文件已被其他操作更改，未覆盖。请检查文件后再继续。",
        error.SessionSaveFailed => "会话未保存，请检查文件权限、大小和可用空间。",
        error.InvalidToolCall => "工具参数不符合声明，请检查必填字段和类型。",
        error.UnknownTool => "模型请求了未知工具。",
        error.MissingProject => "请使用 --project 指定项目目录。",
        error.MissingEndpoint => "请设置 TANIT_ENDPOINT。",
        error.MissingModel => "请设置 TANIT_MODEL。",
        error.EmptyMessage => "请输入消息或通过标准输入传入文本。",
        error.UnknownSkill => "未找到指定项目技能。请先运行 skills。",
        error.UnsupportedReasoning => "此协议不支持该推理强度选项，请移除 --reasoning-effort。",
        error.AttachmentFailed => "附件读取失败，未发送消息。请选择项目内不超过 64 KiB 的 UTF-8 文本文件。",
        error.Timeout => "请求超时，已停止。",
        error.Truncated => "模型回复已截断，请检查输出上限与上下文长度。",
        error.OutputBudgetExceeded => "本轮输出预算已用尽或服务返回的用量超过上限，已停止。",
        error.OutputUsageMissing => "服务未返回输出用量，无法核算本轮预算，已停止。",
        error.CheckFailed => "指定检查未通过，请查看执行结果。",
        error.CheckRequired => "尚未通过指定检查，或检查后又进行了修改。",
        error.ToolDenied, error.ToolsDisabled => "工具调用不在本次授权范围内。",
        error.InvalidPath => "文件路径无效，请使用项目内的相对路径。",
        error.ReadFailed => "未能读取已授权的文件，请检查路径、权限和文件大小。",
        error.ParallelCalls => "本次只允许一个工具调用，未执行并行请求。",
        error.AuthenticationFailed => "认证失败，请检查密钥与模型权限。",
        error.ContextTooLarge, error.StreamTooLong => "内容超过本次请求上限。",
        else => "操作失败，请检查配置和服务状态。",
    };
    var buf: [512]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "{s} ({t})\n", .{ reason, err }) catch reason;
    Io.File.stderr().writeStreamingAll(io, text) catch {};
}
