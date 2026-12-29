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
        if (chat.manager) |manager| try @import("jobs.zig").notify(manager);
        try terminal.writeStreamingAll(io, "你 > ");
        const raw = try reader.interface.takeDelimiter('\n') orelse break;
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (std.mem.trim(u8, line, " \t").len == 0) continue;
        if (std.mem.eql(u8, line, "/exit") or std.mem.eql(u8, line, "/quit")) break;
        const check_files = std.mem.eql(u8, line, "/status --check-files");
        if (check_files or std.mem.eql(u8, line, "/status")) {
            try status(turn);
            const root = if (check_files) blk: {
                const session = turn.session orelse {
                    try terminal.writeStreamingAll(io, "请指定 --session 和 --project 后再核对。\n");
                    continue;
                };
                if (session.project.len == 0) {
                    try terminal.writeStreamingAll(io, "该会话未绑定项目。\n");
                    continue;
                }
                break :blk session.project;
            } else null;
            try @import("recovery.zig").report(chat, root);
            continue;
        }
        if (line[0] == '/' and !std.mem.startsWith(u8, line, "//")) {
            if (localRuntime(turn, line, &reader.interface) catch |err| {
                report(io, err);
                continue;
            }) continue;
        }
        const include = std.mem.startsWith(u8, line, "/send ");
        const compact = std.mem.eql(u8, line, "/continue --compact");
        const resume_task = compact or std.mem.eql(u8, line, "/continue");
        if (!include and !resume_task and line[0] == '/' and !std.mem.startsWith(u8, line, "//")) {
            try localCommand(turn, line[1..]);
            continue;
        }
        const mode: Turn.Mode = if (compact) .handoff else if (include) .brief else if (resume_task)
            .continuation
        else
            .normal;
        const prompt = switch (mode) {
            .brief => line[6..],
            .normal => if (line[0] == '/') line[1..] else line,
            .continuation, .handoff => @import("handoff.zig").prompt,
        };
        const turns = chat.outcomes.items.len;
        turn.run(prefix, prompt, mode) catch |err| switch (err) {
            error.SessionConflict, error.SessionSaveFailed => return err,
            error.OutOfMemory, error.WriteFailed, error.BrokenPipe => return err,
            else => report(io, err),
        };
        if (chat.outcomes.items.len > turns) prefix = "";
    }
}

fn localRuntime(turn: Turn, line: []const u8, reader: *Io.Reader) !bool {
    if (try @import("mcp.zig").handle(turn.chat, turn.service, turn.environ, line, reader)) {
        if (turn.chat.mcp != null) turn.chat.config.tool_model = turn.model;
        return true;
    }
    if (std.mem.eql(u8, line, "/context")) {
        try @import("workflow.zig").preview(turn);
        return true;
    }
    if (try @import("grants.zig").handle(turn, line, reader)) return true;
    if (std.mem.eql(u8, line, "/changes")) {
        if (turn.project.len == 0) return error.MissingProject;
        try @import("changes.zig").show(turn.chat, turn.project, turn.tracking.base);
        return true;
    }
    if (std.mem.eql(u8, line, "/jobs") or std.mem.startsWith(u8, line, "/jobs ")) {
        const manager = turn.chat.manager orelse return error.BackgroundDisabled;
        try @import("jobs.zig").show(manager, std.mem.trim(u8, line[5..], " \t"));
        return true;
    }
    return turn.skills.command(line);
}

fn localCommand(turn: Turn, line: []const u8) !void {
    if (std.mem.eql(u8, line, "git") or std.mem.startsWith(u8, line, "git ")) {
        @import("review.zig").show(turn, line[3..]) catch |err| report(turn.chat.io, err);
        return;
    }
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
            "/status 查看任务，/status --check-files 在本地核对暂停前的写入。\n" ++
            "/continue 续做，/continue --compact 只发送原任务和操作摘要。仍需审批。\n" ++
            "/git [status|staged|unstaged] 在本地查看项目变更。\n" ++
            "/grant task|session read 路径（目录以 / 结尾）或 check 授权指定检查。\n" ++
            "/permissions 查看授权，/revoke 编号或 all 撤销授权。\n" ++
            "/jobs [output|wait|stop 编号] 管理后台任务，/changes 核对工作区变化。\n" ++
            "/skills 列出技能，/skill preview|enable|disable|use 名称 [资源]。\n" ++
            "/context 预览角色和目录指令，/mcp connect|tools|disconnect 管理本地服务。\n" ++
            "/skill clear 清空待发送的技能。\n" ++
            "/exit 退出。以 // 开头发送以 / 起始的消息。\n");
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
        if (last.task) |task| {
            const label: []const u8 = if (task.complete_history) "任务累计" else "已记录部分";
            try terminal.writeStreamingAll(io, try std.fmt.bufPrint(&buf, "{s} · {d} 轮 · {d} 次请求 · {d} 次工具决策\n", .{ label, task.turns, task.requests, task.operations }));
            if (task.elapsed_ms) |elapsed| {
                try terminal.writeStreamingAll(io, try std.fmt.bufPrint(&buf, "累计运行 {d} 毫秒", .{elapsed}));
                if (task.remainingMs()) |remaining| {
                    try terminal.writeStreamingAll(io, try std.fmt.bufPrint(&buf, " · 剩余 {d} 毫秒", .{remaining}));
                }
                try terminal.writeStreamingAll(io, "\n");
            }
            if (task.input != null or task.output != null) {
                if (task.cached_input) |n| try terminal.writeStreamingAll(io, try std.fmt.bufPrint(&buf, "缓存读取 {d} Token\n", .{n}));
                if (task.cache_creation) |n| try terminal.writeStreamingAll(io, try std.fmt.bufPrint(&buf, "缓存创建 {d} Token\n", .{n}));
                if (task.reasoning) |n| try terminal.writeStreamingAll(io, try std.fmt.bufPrint(&buf, "推理用量 {d} Token\n", .{n}));
                var in_buf: [32]u8 = undefined;
                var out_buf: [32]u8 = undefined;
                const input = if (task.input) |n| try std.fmt.bufPrint(&in_buf, "{d}", .{n}) else "未知";
                const output = if (task.output) |n| try std.fmt.bufPrint(&out_buf, "{d}", .{n}) else "未知";
                try terminal.writeStreamingAll(io, try std.fmt.bufPrint(&buf, "Token 用量 · 输入 {s} · 输出 {s}\n", .{ input, output }));
            }
        }
        const check: []const u8 = if (last.verification) |v| switch (v) {
            .passed => "已通过",
            .missing => "未执行",
            .failed => "未通过",
            .stale => "需重新检查",
        } else "未指定";
        const state: []const u8 = switch (last.kind) {
            .complete => "正常结束",
            .stopped => if (last.pause) |reason| switch (reason) {
                .requests => "已暂停，模型请求次数达到上限",
                .output => "已暂停，输出预算达到上限",
                .timeout => "已暂停，本轮运行超时",
                .task_timeout => "已暂停，任务累计时间达到上限",
            } else "已停止或中断",
            .truncated => "已截断",
            .denied => "已拒绝",
            .tool_limit => "工具次数达到上限",
            .context_limit => "上下文超限",
            .failed => if (last.resumable()) "服务请求失败，可稍后用 /continue 续做" else "失败",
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
        error.RequestLimit => "已达到本轮模型请求上限，任务已暂停。",
        error.TaskOperationLimit => "任务工具次数不足，请调整 --task-operations 后续做。",
        error.TaskRequestLimit => "任务请求次数已用尽，请提高 --task-requests 后续做。",
        error.TaskOutputLimit => "任务输出预算已用尽，请提高 --task-output-tokens 后续做。",
        error.TaskTimeout => "任务累计时间已用尽，请提高 --task-timeout 后续做。",
        error.TaskUsageMissing => "历史用量不完整，无法核算任务预算。请重新说明任务。",
        error.NotRepository => "项目不在 Git 仓库中。",
        error.GitFailed, error.NonUtf8Diff => "无法读取 Git 变更，请检查项目与文件编码。",
        error.InvalidGitView => "请使用 /git status、/git staged 或 /git unstaged。",
        error.NothingToContinue => "上一轮没有可继续的任务。",
        error.MissingResumeCheck => "上次指定了检查命令，请重新设置 --require-check 后再继续。",
        error.ResumeContextMissing => "无法完整保留上次任务，请增大 --context-kib 或重新说明任务。",
        error.RepeatedToolFailure => "同一操作已失败，已阻止重复执行。请调整任务后继续。",
        error.InvalidSnapshot => "会话文件损坏或格式不受支持，未覆盖原文件。",
        error.SessionMismatch => "会话的端点、协议、模型、角色或项目不匹配，请恢复原配置或使用新文件。",
        error.WouldBlock => "会话正被使用，请稍后重试。",
        error.SessionConflict => "会话文件已被其他操作更改，未覆盖。请检查文件后再继续。",
        error.SessionSaveFailed => "会话未保存，请检查文件权限、大小和可用空间。",
        error.InvalidToolCall => "工具参数不符合声明，请检查必填字段和类型。",
        error.UnknownTool => "模型请求了未知工具。",
        error.MissingProject => "请使用 --project 指定项目目录。",
        error.MissingEndpoint => "请设置 TANIT_ENDPOINT。",
        error.MissingModel => "请设置 TANIT_MODEL。",
        error.EmptyMessage => "请输入消息或通过标准输入传入文本。",
        error.InvalidProfile, error.UnknownProfile => "角色配置无效或不存在，请运行 tanit agents 查看。",
        error.ProfileDisabled => "该角色已停用。",
        error.ProfileModelMismatch => "角色指定的模型与当前模型不一致，请核对配置。",
        error.ProfileDenied => "角色不允许所选工具或服务，请缩小启用范围。",
        error.NoGuidance => "项目根到所选目录之间没有 AGENTS.md。",
        error.InvalidTemplate => "模板或变量无效。请使用 --template 名称 和 --var 名称=值，不要重复变量。",
        error.MissingVariable => "模板缺少变量，请补充 --var 名称=值。",
        error.UnusedVariable => "存在模板未使用的变量，请核对变量名称。",
        error.UnknownTemplate => "未找到指定的用户模板。",
        error.NoUserInstructions => "未找到用户指令，请检查 ~/.config/tanit/AGENTS.md。",
        error.SkillNotAllowed => "当前角色不允许使用此来源的技能。",
        error.InvalidModelPolicy => "模型策略无效，请检查文件及上下文与输出上限。",
        error.ModelPolicyMismatch => "策略与当前端点、协议或模型不匹配。",
        error.ModelOutputLimit => "请求的输出上限超出模型策略。",
        error.ModelRequestTooLarge => "完整请求超过模型策略的字节上限，未发送。",
        error.ModelToolsDisabled => "模型策略未允许工具调用。",
        error.InvalidCredentialCommand => "请使用 credentials set、status 或 delete --confirm。",
        error.CredentialConfirmationRequired => "删除密钥需要显式指定 --confirm。",
        error.InvalidCredential, error.CredentialRequiresPipe => "请从标准输入管道传入单行密钥，不要使用命令行参数。",
        error.KeychainUnsupported => "此系统暂不支持钥匙串。",
        error.CredentialNotFound => "钥匙串中没有当前端点、协议及模型的密钥。",
        error.KeychainAccessDenied, error.KeychainFailure => "无法访问钥匙串，请检查系统授权。",
        error.MissingServiceToken => "缺少独立的 MCP 凭据，请检查服务指定的环境变量。",
        error.InvalidService => "请检查 MCP 服务名称、地址或启动参数及工具白名单。",
        error.ServiceDisabled => "请使用 --project 和 --mcp 选择 MCP 服务。",
        error.ServiceConnectFailed => "MCP 服务连接失败，请检查地址或启动命令、协议版本和超时设置。",
        error.CertificateHostMismatch => "证书与服务主机名不匹配，请核对连接地址。",
        error.CertificateExpired => "服务证书已过期，请检查系统时间或联系服务提供方。",
        error.TlsCertificateNotVerified => "无法验证服务证书，请检查证书链和系统信任设置。",
        error.InvalidServiceCommand => "请使用 /mcp connect、/mcp tools 或 /mcp disconnect。",
        error.UnknownSkill => "未找到指定技能。请使用 /skills 查看。",
        error.AmbiguousSkill => "请用 project:名称 或 user:名称 指定技能来源。",
        error.SkillDisabled => "该技能已禁用，请先用 /skill enable 启用。",
        error.SkillLimit => "技能数量达到上限。每轮最多选择四份技能。",
        error.InvalidBaseline => "任务基线无效，未覆盖会话文件。",
        error.BinaryFile, error.FileTooBig => "请选择不超过 64 KiB 的 UTF-8 文本。",
        error.InvalidGrant => "授权无效。请核对路径、已启用的工具和指定检查。",
        error.UnknownGrant => "找不到该授权，请使用 /permissions 查看编号。",
        error.TooManyGrants => "授权已达上限，请先撤销不再使用的授权。",
        error.BackgroundDisabled => "请在交互终端启用 --background 和 --ask-tools command。",
        error.UnsupportedReasoning => "此协议不支持该推理强度选项，请移除 --reasoning-effort。",
        error.AttachmentFailed => "附件读取失败，未发送消息。请选择项目内不超过 64 KiB 的 UTF-8 文本文件。",
        error.TlsInitializationFailed => "未能建立安全连接，请检查网络、代理和系统证书。",
        error.Timeout => "请求超时，已停止。",
        error.Truncated => "模型回复已截断，请检查输出上限与上下文长度。",
        error.OutputBudgetExceeded => "本轮输出预算已用尽或服务返回的用量超过上限，已停止。",
        error.OutputUsageMissing => "服务未返回输出用量，无法核算本轮预算，已停止。",
        error.ReproductionRequired => "首步必须执行指定检查并确认退出码为 1，本轮未继续修改。",
        error.CheckFailed => "指定检查未通过，请查看执行结果。",
        error.CheckRequired => "尚未通过指定检查，或检查后又进行了修改。",
        error.ToolDenied, error.ToolsDisabled => "工具调用不在本次授权范围内。",
        error.PathAlreadyExists => "目标文件已存在，请换一个名称。",
        error.FileChanged => "文件已被修改，请重新读取后再保存。",
        error.UnsafeTarget => "无法安全写入，请检查目标文件及上级目录是否为链接。",
        error.InvalidPath => "文件路径无效，请检查相对路径和目录范围。",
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
