const std = @import("std");
const Io = std.Io;
const runtime = @import("runtime.zig");
const Chat = runtime.Chat;
const Discovery = @import("core/discovery.zig");
const instructions = @import("core/instructions.zig");
const workspace = @import("core/workspace.zig");
const config = runtime.config;
const Options = @import("cli/options.zig");
const Session = runtime.Session;
const Turn = @import("cli/turn.zig");
const terminal = @import("cli/terminal.zig");
const agent = @import("core/agent.zig");

test {
    _ = @import("cli/credentials.zig");
    _ = @import("cli/skills.zig");
}

const help =
    \\tanit [chat] [消息] [--json | --jsonl] [--timeout 秒] [--context-kib 32..16384]
    \\  [--max-tool-calls 0..16] [--compact-results] [--include-usage]
    \\  [--max-requests 1..17] 限制每轮模型请求次数。暂停后可在交互终端用 /continue 继续。
    \\  [--task-requests 次数] [--task-operations 次数] [--task-output-tokens 数量] 跨续做轮次累计。
    \\  [--task-timeout 秒] 限制任务累计运行时间，含等待审批，不含轮次之间的空闲时间。
    \\  [--background] 在交互会话中允许申请后台任务，需启用 command。/jobs 查看任务。
    \\  [--track-changes] 新任务开始时记录项目基线。/changes 在本地核对变更。
    \\  [--skill-resource 相对路径] 随 --skill 发送一份技能目录内的资源，仅限本轮。
    \\  [--command-timeout 秒] 单条命令最多 3600 秒，仍受整轮 --timeout 限制。
    \\  [--multi-edit] 允许模型申请一次修改同一文件中的多处文本，需启用 edit。
    \\  [--max-output-tokens 正整数] 每次模型请求的输出上限，工具续推时重新计算。
    \\  [--turn-output-tokens 正整数] 整轮输出预算，要求模型服务返回每次用量。
    \\  [--require-check 命令] 最后一次修改后必须通过指定检查；仍需逐次审批。
    \\  [--require-repro] 首步必须执行 --require-check 指定的命令并得到退出码 1，最后仍需通过。
    \\  [--project 目录] [--skill 名称] [--instructions] [--design] [--allow-read 相对路径 | --ask-tools 工具列表]
    \\  [--attach 相对路径] 最多四份项目文本附件，按参数顺序发送内容。不授予工具权限。
    \\  [--batch-read] 配合 --ask-tools read 并发读取 2 至 4 份文件，每份单独批准并计入预算。
    \\  [--reasoning-effort low|medium|high] 仅用于支持推理强度的 Chat、Responses 或 Gemini 模型。
    \\  [--session 文件] 明文保存对话，再次指定时会把历史发送给当前模型。不会恢复工具授权。
    \\  [--allow-session-transfer] 允许将会话历史发送到新的服务地址。
    \\  [--with-brief] 仅本轮发送已保存的事实、摘要和任务。交互模式使用 /brief 预览、/send 发送。
    \\tanit models [--json] [--timeout 秒]
    \\tanit skills [--project 目录] [--json] | install|update 名称 < SKILL.md | remove 名称 --confirm
    \\tanit delegate 角色 "任务" [角色 "任务" ...]  并行处理最多四项任务，输出 JSON，不调用工具。
    \\tanit agents [--json] | create|update|enable|disable|show 名称 | copy 原名 新名
    \\tanit credentials set|status|delete --confirm（设置密钥请用管道）
    \\  密钥以明文保存在用户目录中，优先使用 TANIT_API_KEY。
    \\  [--model-policy 名称] 校验连接、模型能力、输出及请求体上限。
    \\  [--user-instructions] 加载用户指令。[--template 名称 --var 参数=值] 首轮应用模板。
    \\  [--agent 名称] 使用用户角色，不自动授予工具权限。
    \\  [--instructions-for 相对目录] 按项目根到目标目录加载 AGENTS.md。
    \\  [--mcp 名称] 选择本地或远程服务。交互终端使用 /mcp connect 确认连接。
    \\在终端直接运行 tanit 开始多轮对话。/status 查看状态，/exit 退出。用 -- 分隔以短横线开头的消息。
    \\--ask-tools 可选 read,search,edit,create,command,clock,web,js，逐次在终端确认。每轮默认最多调用 4 次。
    \\--compact-results 仅在本轮超出发送上限时摘录工具结果。--jsonl 逐行输出事件。--include-usage 请求用量。
    \\通过 TANIT_ENDPOINT、TANIT_MODEL、TANIT_PROTOCOL 和 TANIT_API_KEY 指定连接。
    \\协议：chat（默认）、responses、anthropic、gemini。请输入完整端点地址。
    \\省略消息时从标准输入读取。默认不读取项目内容、不使用工具、不保存会话。
    \\--instructions、--design 和 --skill 分别发送 AGENTS.md、DESIGN.md 和所选技能文本。
    \\--allow-read 仅授权读取并发送指定文件一次。
    \\
;

pub fn main(init: std.process.Init) u8 {
    if (@import("core/js_worker.zig").dispatch(init.minimal.args)) |status| return status;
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
    const env = @import("core/command.zig").Environment.fromMap(init.environ_map);
    if (args.len >= 3 and std.mem.eql(u8, args[1], "skills") and (std.mem.eql(u8, args[2], "install") or std.mem.eql(u8, args[2], "update") or std.mem.eql(u8, args[2], "remove"))) {
        return @import("cli/skills.zig").manage(io, arena, env.home, args[2..]);
    }
    if (args.len >= 3 and std.mem.eql(u8, args[1], "agents") and !std.mem.eql(u8, args[2], "--json")) {
        return @import("cli/agents.zig").manage(io, arena, env.home, args[2..]);
    }
    if (args.len >= 2 and std.mem.eql(u8, args[1], "credentials")) {
        const endpoint = init.environ_map.get("TANIT_ENDPOINT") orelse return error.MissingEndpoint;
        const model = init.environ_map.get("TANIT_MODEL") orelse return error.MissingModel;
        const protocol = std.meta.stringToEnum(config.Protocol, init.environ_map.get("TANIT_PROTOCOL") orelse "chat") orelse
            return error.InvalidConfig;
        return @import("cli/credentials.zig").manage(io, init.gpa, try config.location(arena, init.environ_map), args[2..], endpoint, model, protocol);
    }
    const delegating = args.len >= 2 and std.mem.eql(u8, args[1], "delegate");
    if (delegating and (args.len < 4 or args.len % 2 != 0 or args.len > 2 + 2 * runtime.Delegation.limit)) return error.InvalidArguments;
    var opts = try Options.parse(if (delegating) args[1..1] else args[1..]);
    if ((opts.ask != null or opts.service != null) and
        (!try Io.File.stdin().isTty(io) or !try Io.File.stderr().isTty(io)))
    {
        return error.TerminalRequired;
    }
    const root = if (opts.project) |path| try Io.Dir.cwd().realPathFileAlloc(io, path, arena) else "";
    var skills = runtime.Skills.init(init.gpa, io, root, env.home);
    defer skills.deinit();
    if (opts.command == .skills) return @import("cli/skills.zig").list(&skills, opts.json);
    if (opts.command == .agents) {
        const names = try runtime.Agents.list(io, arena, env.home);
        if (opts.json) return jsonLine(init, names);
        for (names) |name| try jsonLine(init, name);
        return;
    }
    var providers = try config.load(init.gpa, io, "", init.environ_map);
    defer providers.deinit(init.gpa);
    const active = &providers.active;
    if (active.endpoint.len != 0 and active.model.len != 0 and init.environ_map.get("TANIT_API_KEY") == null) {
        const settings = try config.location(arena, init.environ_map);
        if (settings.len != 0) {
            const item = try runtime.credentials.Credential.init(arena, settings, active.endpoint, active.model, active.protocol);
            if (try item.read(init.gpa, io)) |key| {
                init.gpa.free(active.key);
                active.key = key;
                active.bearer = true;
            }
        }
    }
    const profile = providers.active;
    if (delegating) {
        var tasks: [runtime.Delegation.limit]runtime.Delegation.Assignment = undefined;
        const selected = tasks[0 .. (args.len - 2) / 2];
        for (selected, 0..) |*task, i| task.* = .{ .role = args[2 + 2 * i], .prompt = args[3 + 2 * i] };
        const results = try runtime.Delegation.run(io, arena, init.gpa, env.home, profile.model, profile.providerForModel(profile.model, null, false), selected);
        try jsonLine(init, results);
        for (results) |r| if (r.failure != null) return error.DelegationFailed;
        return;
    }
    var constraints: runtime.Workflow.Constraints = .{
        .ask = opts.ask,
        .read = opts.read,
        .service = opts.service,
        .reasoning = opts.reasoning,
        .max_output_tokens = opts.max_output_tokens,
        .usage = opts.usage,
    };
    const prepared = try runtime.Workflow.prepare(io, arena, env.home, root, profile, .{
        .user_instructions = opts.user_instructions,
        .role = opts.role,
        .scope = opts.scope,
        .template = opts.template,
        .vars = opts.vars,
        .policy = opts.policy,
    }, &constraints);
    skills.allowed = prepared.role_skills;
    const service = if (opts.service) |name| try runtime.Mcp.load(io, arena, env.home, name) else null;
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
    var manager = @import("core/command/manager.zig").init(init.gpa, io, root, env);
    defer manager.deinit();
    var permissions: runtime.permissions = .{ .allocator = init.gpa, .root = root };
    defer permissions.deinit();
    var chat: Chat = .{ .allocator = init.gpa, .io = io, .config = profile.provider(), .read_once = opts.read };
    chat.max_tool_calls = opts.max_calls orelse agent.max_calls;
    chat.config.web_search = if (opts.ask) |enabled| enabled.contains(.web) else false;
    if (chat.config.web_search) chat.config.web_model = profile.model;
    chat.search_endpoint = init.environ_map.get("TANIT_SEARCH_URL");
    chat.max_requests = opts.max_requests;
    chat.range_read = opts.ask != null;
    chat.scoped_search = opts.ask != null;
    chat.multi_edit = opts.multi_edit;
    chat.command_timeout = opts.command_timeout orelse 60;
    chat.compact_results = opts.compact;
    chat.batch_read = opts.batch_read;
    chat.checkpoint_pairs = opts.session != null;
    chat.turn_output_tokens = opts.turn_output;
    chat.config.reasoning = constraints.reasoning;
    chat.required_check = opts.check;
    chat.require_repro = opts.require_repro;
    chat.config.include_usage = constraints.usage or opts.turn_output != null;
    chat.config.max_output_tokens = constraints.max_output_tokens;
    chat.config.max_request_bytes = prepared.max_request_bytes;
    if (opts.budget) |kib| chat.config.context_kib = kib;
    defer runtime.Mcp.disconnect(&chat);
    defer chat.deinit();
    chat.command_env = env;
    if (opts.background) chat.manager = &manager;
    if (opts.ask) |enabled| chat.enabled = enabled else if (service != null) chat.enabled = .empty;
    if (opts.read != null or opts.ask != null or service != null) {
        chat.project = try init.gpa.dupe(u8, root);
        if (opts.read != null or opts.ask != null) chat.config.tool_model = profile.model else chat.config.tool_model = "";
    }
    const interactive = opts.prompt == null and try Io.File.stdin().isTty(io);
    if (interactive and opts.with_brief) return error.InvalidArguments;
    if (interactive and (opts.json or opts.read != null)) return error.InvalidArguments;
    var text: std.ArrayList(u8) = .empty;
    if (opts.instructions) try addSource(io, arena, &text, root, "AGENTS.md");
    if (opts.design) try addSource(io, arena, &text, root, "DESIGN.md");
    if (opts.background and !interactive) return error.TerminalRequired;
    if (opts.skill) |name| try skills.select(name, opts.resource);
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
    var session = if (opts.session) |path| try Session.open(&chat, path, root, profile.model, opts.role, opts.allow_transfer) else null;
    defer if (session) |*s| s.close(&chat);
    var tracking: runtime.Changes.Tracking = .{
        .arena = .init(init.gpa),
        .base = if (session) |s| s.changes else null,
    };
    defer tracking.deinit();
    const turn: Turn = .{
        .runtime = .{
            .chat = &chat,
            .policy = .{
                .ask = opts.ask,
                .read = opts.read,
                .check = opts.check,
                .require_repro = opts.require_repro,
                .timeout = opts.timeout,
                .usage = constraints.usage,
                .turn_output = opts.turn_output,
                .max_output_tokens = constraints.max_output_tokens,
                .max_requests = opts.max_requests,
                .track_changes = opts.track_changes,
                .task = opts.task,
                .role_limits = prepared.role_limits,
            },
            .permissions = &permissions,
            .skills = &skills,
            .guidance = prepared.guidance,
            .service = service,
            .template = prepared.template,
            .capacity = prepared.capacity,
            .tracking = &tracking,
            .project = root,
            .model = profile.model,
            .session = if (session) |*s| s else null,
        },
        .environ = init.environ_map,
        .mode = if (opts.jsonl) .jsonl else if (opts.json) .json else .plain,
    };
    if (interactive) return terminal.run(turn, arena, text.items);
    const prompt = opts.prompt orelse blk: {
        var buf: [4096]u8 = undefined;
        var reader = Io.File.stdin().readerStreaming(io, &buf);
        break :blk try reader.interface.allocRemaining(arena, .limited(chat.config.budget() + 1));
    };
    try turn.run(text.items, prompt, if (opts.with_brief) .brief else .normal);
}

fn addSource(io: Io, a: std.mem.Allocator, text: *std.ArrayList(u8), root: []const u8, path: []const u8) !void {
    const bytes = try workspace.read(io, a, root, path);
    try text.appendSlice(a, try instructions.draftBlock(a, path, bytes, text.items.len != 0));
}
