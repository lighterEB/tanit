const std = @import("std");
const Io = std.Io;
const Chat = @import("core/chat.zig");
const Discovery = @import("core/discovery.zig");
const instructions = @import("core/instructions.zig");
const workspace = @import("core/workspace.zig");
const config = @import("config.zig");

const tools = @import("core/tools.zig");
const Output = @import("cli_output.zig");
const Brief = @import("cli_brief.zig");
const Session = @import("cli_session.zig");
const agent = @import("core/agent.zig");

const help =
    \\tanit [chat] [消息] [--json | --jsonl] [--timeout 秒] [--context-kib 32|128|512]
    \\  [--max-tool-calls 0..16] [--compact-results] [--include-usage]
    \\  [--max-output-tokens 正整数] 每次模型请求的输出上限，工具续推时重新计算。
    \\  [--turn-output-tokens 正整数] 整轮输出预算，要求模型服务返回每次用量。
    \\  [--require-check 命令] 最后一次修改后必须通过指定检查；仍需逐次审批。
    \\  [--project 目录] [--skill 名称] [--instructions] [--design] [--allow-read 相对路径 | --ask-tools 工具列表]
    \\  [--attach 相对路径] 最多四份项目文本附件，按参数顺序发送内容。不授予工具权限。
    \\  [--batch-read] 配合 --ask-tools read 并发读取 2 至 4 份文件，每份单独批准并计入预算。
    \\  [--reasoning-effort low|medium|high] 仅用于支持推理强度的 Chat 或 Responses 模型。
    \\  [--session 文件] 明文保存对话，再次指定时会把历史发送给同一模型。不会恢复工具授权。
    \\  [--with-brief] 仅本轮发送已保存的事实、摘要和任务。交互模式使用 /brief 预览、/send 发送。
    \\tanit models [--json] [--timeout 秒]
    \\tanit skills --project 目录 [--json]
    \\在终端直接运行 tanit 开始多轮对话。/status 查看状态，/exit 退出。用 -- 分隔以短横线开头的消息。
    \\--ask-tools 可选 read,search,edit,create,command，逐次在终端确认。每轮默认最多调用 4 次。
    \\--compact-results 仅在本轮超出发送上限时摘录工具结果。--jsonl 逐行输出事件。--include-usage 请求用量。
    \\通过 TANIT_ENDPOINT、TANIT_MODEL、TANIT_PROTOCOL 和 TANIT_API_KEY 指定连接。
    \\协议：chat（默认）、responses、anthropic。请输入完整端点地址。
    \\省略消息时从标准输入读取。默认不读取项目内容、不使用工具、不保存会话。
    \\--instructions、--design 和 --skill 分别发送 AGENTS.md、DESIGN.md 和所选技能文本。
    \\--allow-read 仅授权读取并发送指定文件一次。
    \\
;

const Options = struct {
    command: enum { chat, models, skills },
    json: bool = false,
    jsonl: bool = false,
    usage: bool = false,
    budget: ?u16 = null,
    ask: ?tools.Enabled = null,
    session: ?[]const u8 = null,
    max_calls: ?usize = null,
    max_output_tokens: ?u32 = null,
    turn_output: ?u32 = null,
    reasoning: ?@import("core/provider.zig").Reasoning = null,
    attachments: @import("core/read_batch.zig") = .{},
    batch_read: bool = false,
    check: ?[]const u8 = null,
    compact: bool = false,
    with_brief: bool = false,
    timeout: u16 = 90,
    project: ?[]const u8 = null,
    skill: ?[]const u8 = null,
    instructions: bool = false,
    design: bool = false,
    read: ?[]const u8 = null,
    prompt: ?[]const u8 = null,

    fn parse(args: []const [:0]const u8) !Options {
        const eq = std.mem.eql;
        const command = if (args.len == 0) null else std.meta.stringToEnum(@FieldType(Options, "command"), args[0]);
        var o: Options = .{ .command = command orelse .chat };
        var i: usize = @intFromBool(command != null);
        while (i < args.len) : (i += 1) {
            const opt = args[i];
            if (eq(u8, opt, "--")) {
                if (o.prompt != null or i + 2 != args.len) return error.InvalidArguments;
                o.prompt = args[i + 1];
                break;
            } else if (eq(u8, opt, "--compact-results")) {
                o.compact = true;
            } else if (eq(u8, opt, "--with-brief")) {
                o.with_brief = true;
            } else if (eq(u8, opt, "--batch-read")) {
                o.batch_read = true;
            } else if (eq(u8, opt, "--json")) {
                o.json = true;
            } else if (eq(u8, opt, "--jsonl")) {
                o.jsonl = true;
            } else if (eq(u8, opt, "--include-usage")) {
                o.usage = true;
            } else if (eq(u8, opt, "--instructions")) {
                o.instructions = true;
            } else if (eq(u8, opt, "--design")) {
                o.design = true;
            } else if (std.mem.startsWith(u8, opt, "--")) {
                i += 1;
                if (i == args.len or args[i].len == 0) return error.InvalidArguments;
                const value = args[i];
                if (eq(u8, opt, "--project")) {
                    if (o.project != null) return error.InvalidArguments;
                    o.project = value;
                } else if (eq(u8, opt, "--attach")) {
                    try o.attachments.add(value);
                } else if (eq(u8, opt, "--reasoning-effort")) {
                    if (o.reasoning != null) return error.InvalidArguments;
                    o.reasoning = std.meta.stringToEnum(@import("core/provider.zig").Reasoning, value) orelse return error.InvalidArguments;
                } else if (eq(u8, opt, "--session")) {
                    if (o.session != null) return error.InvalidArguments;
                    o.session = value;
                } else if (eq(u8, opt, "--skill")) {
                    o.skill = value;
                } else if (eq(u8, opt, "--allow-read")) {
                    try workspace.validate(value);
                    if (o.read != null) return error.InvalidArguments;
                    o.read = value;
                } else if (eq(u8, opt, "--context-kib")) {
                    if (o.budget != null) return error.InvalidArguments;
                    const kib = std.fmt.parseInt(u16, value, 10) catch return error.InvalidArguments;
                    if (std.mem.findScalar(u16, &@import("core/context.zig").choices, kib) == null) return error.InvalidArguments;
                    o.budget = kib;
                } else if (eq(u8, opt, "--ask-tools")) {
                    if (o.ask != null) return error.InvalidArguments;
                    var enabled: tools.Enabled = .empty;
                    var names = std.mem.splitScalar(u8, value, ',');
                    while (names.next()) |name| {
                        const kind = std.meta.stringToEnum(tools.Kind, name) orelse return error.InvalidArguments;
                        if (enabled.contains(kind)) return error.InvalidArguments;
                        enabled.insert(kind);
                    }
                    o.ask = enabled;
                } else if (eq(u8, opt, "--require-check")) {
                    if (o.check != null or value.len > 4096 or std.mem.trim(u8, value, " ").len == 0 or std.mem.findAny(u8, value, "\r\n\t") != null) return error.InvalidArguments;
                    o.check = value;
                } else if (eq(u8, opt, "--turn-output-tokens")) {
                    if (o.turn_output != null) return error.InvalidArguments;
                    o.turn_output = std.fmt.parseInt(u32, value, 10) catch return error.InvalidArguments;
                    if (o.turn_output == 0) return error.InvalidArguments;
                } else if (eq(u8, opt, "--max-output-tokens")) {
                    if (o.max_output_tokens != null) return error.InvalidArguments;
                    o.max_output_tokens = std.fmt.parseInt(u32, value, 10) catch return error.InvalidArguments;
                    if (o.max_output_tokens == 0) return error.InvalidArguments;
                } else if (eq(u8, opt, "--max-tool-calls")) {
                    if (o.max_calls != null) return error.InvalidArguments;
                    o.max_calls = std.fmt.parseInt(usize, value, 10) catch return error.InvalidArguments;
                    if (o.max_calls.? > agent.hard_max_calls) return error.InvalidArguments;
                } else if (eq(u8, opt, "--timeout")) {
                    o.timeout = std.fmt.parseInt(u16, value, 10) catch return error.InvalidArguments;
                    if (o.timeout == 0 or o.timeout > 3600) return error.InvalidArguments;
                } else return error.InvalidArguments;
            } else if (o.prompt == null and !std.mem.startsWith(u8, opt, "-")) o.prompt = opt else return error.InvalidArguments;
        }
        if (o.json and o.jsonl) return error.InvalidArguments;
        if (o.command != .chat and (o.jsonl or o.usage or o.budget != null or o.session != null or o.max_calls != null or o.max_output_tokens != null or o.compact)) return error.InvalidArguments;
        if (o.ask != null and o.read != null) return error.InvalidArguments;
        if (o.command != .chat and (o.turn_output != null or o.check != null or o.reasoning != null)) return error.InvalidArguments;
        if (o.with_brief and (o.command != .chat or o.session == null)) return error.InvalidArguments;
        if (o.check != null and (o.ask == null or !o.ask.?.contains(.command) or o.max_calls == 0)) return error.InvalidArguments;
        if (o.batch_read and (o.ask == null or !o.ask.?.contains(.read) or (o.max_calls orelse agent.max_calls) < 2)) return error.InvalidArguments;
        const uses_project = o.instructions or o.design or o.skill != null or o.read != null or o.ask != null or o.attachments.count > 0;
        if (o.command != .chat and (o.prompt != null or uses_project)) return error.InvalidArguments;
        if (o.command == .models and o.project != null) return error.InvalidArguments;
        if ((o.command == .skills or uses_project) and o.project == null) return error.MissingProject;
        return o;
    }
};

pub fn main(init: std.process.Init) u8 {
    run(init) catch |err| {
        report(init.io, err);
        return if (err == error.InvalidArguments or err == error.MissingProject) 2 else 1;
    };
    return 0;
}

fn report(io: Io, err: anyerror) void {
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
    Io.File.stderr().writeStreamingAll(io, std.fmt.bufPrint(&buf, "{s} ({t})\n", .{ reason, err }) catch reason) catch {};
}

fn output(io: Io, text: []const u8) !void {
    try Io.File.stdout().writeStreamingAll(io, text);
}

fn jsonLine(init: std.process.Init, value: anytype) !void {
    const bytes = try std.json.Stringify.valueAlloc(init.arena.allocator(), value, .{});
    try output(init.io, bytes);
    try output(init.io, "\n");
}

fn run(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    if (args.len >= 2 and (std.mem.eql(u8, args[1], "--help") or std.mem.eql(u8, args[1], "-h"))) return output(io, help);
    const opts = try Options.parse(args[1..]);
    if (opts.ask != null and (!try Io.File.stdin().isTty(io) or !try Io.File.stderr().isTty(io))) return error.TerminalRequired;
    const root = if (opts.project) |path| try Io.Dir.cwd().realPathFileAlloc(io, path, arena) else "";
    if (opts.command == .skills) {
        const stop: Io.Event = .unset;
        const catalog = try instructions.discover(io, arena, root, &stop);
        if (opts.json) return jsonLine(init, catalog);
        for (catalog.sources) |source| try output(io, try arena.print("{s}\t{s}\n", .{ source.name, source.path }));
        if (catalog.partial) try Io.File.stderr().writeStreamingAll(io, "部分项目指令或技能未能读取。\n");
        return;
    }
    var providers = try config.load(init.gpa, io, "", init.environ_map);
    defer providers.deinit(init.gpa);
    const profile = providers.active;
    if (opts.reasoning != null and profile.protocol == .anthropic) return error.UnsupportedReasoning;
    const timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(opts.timeout) } };
    if (opts.command == .models) {
        const listing = try Discovery.start(init.gpa, io, profile.provider());
        defer listing.destroy();
        try listing.done.waitTimeout(io, timeout);
        if (listing.failure) |err| return err;
        if (opts.json) return jsonLine(init, listing.models);
        for (listing.models) |m| try output(io, try arena.print("{s}\n", .{m.id}));
        return;
    }
    var chat: Chat = .{ .allocator = init.gpa, .io = io, .config = profile.provider(), .read_once = opts.read };
    chat.max_tool_calls = opts.max_calls orelse agent.max_calls;
    chat.compact_results = opts.compact;
    chat.batch_read = opts.batch_read;
    chat.checkpoint_pairs = opts.session != null;
    chat.turn_output_tokens = opts.turn_output;
    chat.config.reasoning = opts.reasoning;
    chat.required_check = opts.check;
    chat.config.include_usage = opts.usage or opts.turn_output != null;
    chat.config.max_output_tokens = opts.max_output_tokens;
    if (opts.budget) |kib| chat.config.context_kib = kib;
    defer chat.deinit();
    if (opts.ask) |enabled| {
        chat.enabled = enabled;
        chat.command_env = .fromMap(init.environ_map);
    }
    if (opts.read != null or opts.ask != null) {
        chat.project = try init.gpa.dupe(u8, root);
        chat.config.tool_model = profile.model;
    }
    const interactive = opts.prompt == null and try Io.File.stdin().isTty(io);
    if (interactive and opts.with_brief) return error.InvalidArguments;
    if (interactive and (opts.json or opts.jsonl or opts.read != null)) return error.InvalidArguments;
    var text: std.ArrayList(u8) = .empty;
    if (opts.instructions) try addSource(io, arena, &text, root, "AGENTS.md");
    if (opts.design) try addSource(io, arena, &text, root, "DESIGN.md");
    if (opts.skill) |name| {
        if (std.mem.findAny(u8, name, "/\\") != null or name[0] == '.') return error.UnknownSkill;
        const path = try arena.print(".agents/skills/{s}/SKILL.md", .{name});
        addSource(io, arena, &text, root, path) catch |err| return if (err == error.FileNotFound) error.UnknownSkill else err;
    }
    if (opts.attachments.count != 0) {
        const files = opts.attachments.read(io, arena, root) catch |err| return switch (err) {
            error.OutOfMemory, error.Canceled => err,
            else => error.AttachmentFailed,
        };
        for (files) |file| try text.appendSlice(arena, try arena.print("【文件：{s}】\n{s}\n【文件结束】\n", .{ file.path, file.text }));
    }
    var session = if (opts.session) |path| try Session.open(&chat, path, root, profile.model) else null;
    defer if (session) |*s| s.close(&chat);
    const store = if (session) |*s| s else null;
    if (interactive) {
        _ = try chat.config.validate();
        if (profile.model.len == 0) return error.MissingModel;
        const buf = try arena.alloc(u8, chat.config.budget() + 2);
        var reader = Io.File.stdin().readerStreaming(io, buf);
        const terminal = Io.File.stderr();
        try terminal.writeStreamingAll(io, "Tanit · /help 查看命令，/exit 退出。\n");
        while (true) {
            try terminal.writeStreamingAll(io, "你 > ");
            const raw = try reader.interface.takeDelimiter('\n') orelse break;
            const line = std.mem.trimEnd(u8, raw, "\r");
            if (std.mem.trim(u8, line, " \t").len == 0) continue;
            if (std.mem.eql(u8, line, "/exit") or std.mem.eql(u8, line, "/quit")) break;
            if (line[0] == '/') {
                var parts = std.mem.splitScalar(u8, line[1..], ' ');
                const action = parts.first();
                const arg = std.mem.trim(u8, parts.rest(), " \t");
                const pin_turn = std.mem.eql(u8, action, "pin-turn");
                if (pin_turn or std.mem.eql(u8, action, "recap")) {
                    const s = store orelse {
                        try terminal.writeStreamingAll(io, "请用 --session 指定会话文件。\n");
                        continue;
                    };
                    Brief.recap(&chat, arg, if (pin_turn) &s.brief else null) catch |err| {
                        report(io, err);
                        continue;
                    };
                    if (pin_turn) {
                        try s.save(&chat);
                        try terminal.writeStreamingAll(io, "已固定摘录，使用 /brief 查看。\n");
                    }
                    continue;
                }
                if (std.meta.stringToEnum(Brief.Command, action)) |command| {
                    const s = store orelse {
                        try terminal.writeStreamingAll(io, "请用 --session 指定会话文件。\n");
                        continue;
                    };
                    if (command == .brief) {
                        const preview = s.brief.render(init.gpa) catch |err| {
                            report(io, err);
                            continue;
                        };
                        defer init.gpa.free(preview);
                        try terminal.writeStreamingAll(io, preview);
                    } else {
                        s.brief.change(init.gpa, command, arg) catch |err| {
                            report(io, err);
                            continue;
                        };
                        try s.save(&chat);
                        try terminal.writeStreamingAll(io, "已保存到本地，尚未发送。\n");
                    }
                    continue;
                }
            }
            if (std.mem.eql(u8, line, "/status")) {
                var status: [256]u8 = undefined;
                try terminal.writeStreamingAll(io, try std.fmt.bufPrint(&status, "历史 {d} 轮 · 上限 {d} KiB · 每轮最多 {d} 次工具调用 · {s}\n", .{ chat.outcomes.items.len, chat.config.context_kib, if (opts.ask == null) 0 else chat.max_tool_calls, if (store == null) "临时对话" else "本地保存" }));
                if (store) |s| {
                    var pending: usize = 0;
                    for (s.brief.entries.items) |entry| {
                        if (entry.kind == .todo) pending += 1;
                    }
                    try terminal.writeStreamingAll(io, try std.fmt.bufPrint(&status, "本地条目 {d} 条 · 待办 {d} 项 · /brief 预览\n", .{ s.brief.entries.items.len, pending }));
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
                    const failures = if (store == null) chat.tool_failures else last.tool_failures;
                    if (failures) |n| {
                        try terminal.writeStreamingAll(io, try std.fmt.bufPrint(&status, "上一轮：{s} · 指定检查：{s} · 工具失败 {d} 次\n", .{ state, check, n }));
                    } else {
                        try terminal.writeStreamingAll(io, try std.fmt.bufPrint(&status, "上一轮：{s} · 检查结果和工具失败次数未记录\n", .{state}));
                    }
                }
                continue;
            }
            const include = std.mem.startsWith(u8, line, "/send ");
            if (!include and line[0] == '/' and !std.mem.startsWith(u8, line, "//")) {
                try terminal.writeStreamingAll(io, Brief.help ++ "/status 查看状态，/exit 退出。以 // 开头发送以 / 起始的消息。\n");
                continue;
            }
            const prompt = if (include) line[6..] else if (line[0] == '/') line[1..] else line;
            var current = opts;
            current.with_brief = include;
            const turns = chat.outcomes.items.len;
            turn(&chat, current, profile.model, text.items, prompt, store, timeout) catch |err| switch (err) {
                error.SessionConflict, error.SessionSaveFailed, error.OutOfMemory, error.WriteFailed, error.BrokenPipe => return err,
                else => report(io, err),
            };
            if (chat.outcomes.items.len > turns) text.clearRetainingCapacity();
        }
        return;
    }
    const prompt = opts.prompt orelse blk: {
        var buf: [4096]u8 = undefined;
        var reader = Io.File.stdin().readerStreaming(io, &buf);
        break :blk try reader.interface.allocRemaining(arena, .limited(chat.config.budget() + 1));
    };
    try turn(&chat, opts, profile.model, text.items, prompt, store, timeout);
}

fn turn(chat: *Chat, opts: Options, model: []const u8, prefix: []const u8, prompt: []const u8, session: ?*Session, timeout: Io.Timeout) !void {
    if (!std.unicode.utf8ValidateSlice(prompt) or std.mem.trim(u8, prompt, " \t\r\n").len == 0) return error.EmptyMessage;
    const io = chat.io;
    var scratch = std.heap.ArenaAllocator.init(chat.allocator);
    defer scratch.deinit();
    const arena = scratch.allocator();
    const message = if (opts.check) |check| try arena.print("{s}{s}\n\n完成前请在最后一次修改后使用 run_command 执行以下确切命令并确认成功：\n{s}", .{ prefix, prompt, check }) else if (prefix.len == 0) prompt else try std.mem.concat(arena, u8, &.{ prefix, prompt });
    const previous_turns = chat.outcomes.items.len;
    var out: Output = .{ .io = io, .start = .now(io, .awake), .buffer = .init(chat.allocator), .next = chat.history.items.len + 1, .request_start = chat.sent_requests.items.len, .mode = if (opts.jsonl) .jsonl else if (opts.json) .json else .plain };
    defer out.buffer.deinit();
    const brief = if (opts.with_brief) try (session orelse return error.EmptyBrief).brief.render(arena) else "";
    try out.event(.{ .type = "start", .brief_bytes = brief.len, .protocol = chat.config.protocol, .model = model, .context_kib = chat.config.context_kib, .max_output_tokens = opts.max_output_tokens, .turn_output_tokens = opts.turn_output, .check_required = opts.check != null, .max_tool_calls = chat.max_tool_calls, .compact_results = chat.compact_results });
    var failure: ?anyerror = drive(chat, &out, opts, model, message, timeout.toDeadline(io), session, brief) catch |err| blk: {
        try chat.finish();
        break :blk err;
    };
    if (session) |s| {
        const save_failed = if (failure) |err| err == error.SessionConflict or err == error.SessionSaveFailed else false;
        if (chat.outcomes.items.len > previous_turns and !save_failed) {
            s.save(chat) catch |err| {
                failure = err;
            };
        }
    }
    if (chat.expected_tool) |signature| {
        try out.event(.{ .type = "invalid_arguments", .expected = signature });
        try Io.File.stderr().writeStreamingAll(io, try arena.print("工具参数应为：{s}\n", .{signature}));
    }
    try out.finish(chat, model, failure);
    if (failure) |err| {
        if (chat.http_status != 0) try Io.File.stderr().writeStreamingAll(io, try arena.print("HTTP {d}\n", .{chat.http_status}));
        return err;
    }
}

fn drive(chat: *Chat, out: *Output, opts: Options, model: []const u8, prompt: []const u8, deadline: Io.Timeout, session: ?*Session, brief: []const u8) !?anyerror {
    try chat.sendWithBrief(model, prompt, brief);
    while (chat.job != null) {
        if (out.elapsed() >= @as(i64, opts.timeout) * 1000) return error.Timeout;
        const before = chat.history.items.len;
        try chat.waitForUpdate(deadline);
        if (session) |s| {
            if (chat.job != null and chat.history.items.len > before) {
                try s.save(chat);
                if (out.elapsed() >= @as(i64, opts.timeout) * 1000) return error.Timeout;
                chat.checkpointSaved();
            }
        }
        try out.drain(chat);
        if (chat.approval) |approval| {
            try out.event(.{ .type = "tool_request", .round = out.round, .operation = approval.round, .id = approval.id, .tool = approval.request.kind });
            const allow = if (opts.ask != null) try @import("cli_approval.zig").confirm(chat, approval, deadline) else approval.round == 1 and approval.request.kind == .read and opts.read != null and std.mem.eql(u8, approval.request.path, opts.read.?);
            if (out.elapsed() >= @as(i64, opts.timeout) * 1000) return error.Timeout;
            try out.event(.{ .type = "decision", .round = out.round, .operation = approval.round, .id = approval.id, .approved = allow });
            chat.decide(approval.round, allow);
        }
    }
    return chat.failure;
}

fn addSource(io: Io, a: std.mem.Allocator, text: *std.ArrayList(u8), root: []const u8, path: []const u8) !void {
    const bytes = try workspace.read(io, a, root, path);
    try text.appendSlice(a, try instructions.draftBlock(a, path, bytes, text.items.len != 0));
}
