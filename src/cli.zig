const std = @import("std");
const Io = std.Io;
const Chat = @import("core/chat.zig");
const Discovery = @import("core/discovery.zig");
const instructions = @import("core/instructions.zig");
const workspace = @import("core/workspace.zig");
const config = @import("config.zig");
const Options = @import("cli/options.zig");
const Session = @import("cli/session.zig");
const Turn = @import("cli/turn.zig");
const terminal = @import("cli/terminal.zig");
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

pub fn main(init: std.process.Init) u8 {
    run(init) catch |err| {
        terminal.report(init.io, err);
        return if (err == error.InvalidArguments or err == error.MissingProject) 2 else 1;
    };
    return 0;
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
    if (args.len >= 2 and (std.mem.eql(u8, args[1], "--help") or std.mem.eql(u8, args[1], "-h"))) {
        return output(io, help);
    }
    const opts = try Options.parse(args[1..]);
    if (opts.ask != null and (!try Io.File.stdin().isTty(io) or !try Io.File.stderr().isTty(io))) {
        return error.TerminalRequired;
    }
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
        addSource(io, arena, &text, root, path) catch |err| {
            return if (err == error.FileNotFound) error.UnknownSkill else err;
        };
    }
    if (opts.attachments.count != 0) {
        const files = opts.attachments.read(io, arena, root) catch |err| return switch (err) {
            error.OutOfMemory, error.Canceled => err,
            else => error.AttachmentFailed,
        };
        for (files) |file| {
            const block = try arena.print("【文件：{s}】\n{s}\n【文件结束】\n", .{ file.path, file.text });
            try text.appendSlice(arena, block);
        }
    }
    var session = if (opts.session) |path| try Session.open(&chat, path, root, profile.model) else null;
    defer if (session) |*s| s.close(&chat);
    const turn: Turn = .{
        .chat = &chat,
        .opts = &opts,
        .model = profile.model,
        .session = if (session) |*s| s else null,
        .timeout = timeout,
    };
    if (interactive) return terminal.run(turn, arena, text.items);
    const prompt = opts.prompt orelse blk: {
        var buf: [4096]u8 = undefined;
        var reader = Io.File.stdin().readerStreaming(io, &buf);
        break :blk try reader.interface.allocRemaining(arena, .limited(chat.config.budget() + 1));
    };
    try turn.run(text.items, prompt, opts.with_brief);
}

fn addSource(io: Io, a: std.mem.Allocator, text: *std.ArrayList(u8), root: []const u8, path: []const u8) !void {
    const bytes = try workspace.read(io, a, root, path);
    try text.appendSlice(a, try instructions.draftBlock(a, path, bytes, text.items.len != 0));
}
