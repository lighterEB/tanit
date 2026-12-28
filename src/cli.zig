const std = @import("std");
const Io = std.Io;
const Chat = @import("core/chat.zig");
const Discovery = @import("core/discovery.zig");
const instructions = @import("core/instructions.zig");
const workspace = @import("core/workspace.zig");
const config = @import("config.zig");

const help =
    \\tanit-cli chat [--json] [--timeout 秒] [--project 目录] [--skill 名称] [--instructions] [--design] [--allow-read 相对路径] [消息]
    \\tanit-cli models [--json] [--timeout 秒]
    \\tanit-cli skills --project 目录 [--json]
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
    timeout: u16 = 90,
    project: ?[]const u8 = null,
    skill: ?[]const u8 = null,
    instructions: bool = false,
    design: bool = false,
    read: ?[]const u8 = null,
    prompt: ?[]const u8 = null,

    fn parse(args: []const [:0]const u8) !Options {
        const eq = std.mem.eql;
        var o: Options = .{ .command = std.meta.stringToEnum(@FieldType(Options, "command"), args[0]) orelse return error.InvalidArguments };
        var i: usize = 1;
        while (i < args.len) : (i += 1) {
            const opt = args[i];
            if (eq(u8, opt, "--json")) {
                o.json = true;
            } else if (eq(u8, opt, "--instructions")) {
                o.instructions = true;
            } else if (eq(u8, opt, "--design")) {
                o.design = true;
            } else if (std.mem.startsWith(u8, opt, "--")) {
                i += 1;
                if (i == args.len or args[i].len == 0) return error.InvalidArguments;
                const value = args[i];
                if (eq(u8, opt, "--project")) {
                    o.project = value;
                } else if (eq(u8, opt, "--skill")) {
                    o.skill = value;
                } else if (eq(u8, opt, "--allow-read")) {
                    try workspace.validate(value);
                    o.read = value;
                } else if (eq(u8, opt, "--timeout")) {
                    o.timeout = std.fmt.parseInt(u16, value, 10) catch return error.InvalidArguments;
                    if (o.timeout == 0 or o.timeout > 3600) return error.InvalidArguments;
                } else return error.InvalidArguments;
            } else if (o.prompt == null) o.prompt = opt else return error.InvalidArguments;
        }
        const uses_project = o.instructions or o.design or o.skill != null or o.read != null;
        if (o.command != .chat and (o.prompt != null or uses_project)) return error.InvalidArguments;
        if (o.command == .models and o.project != null) return error.InvalidArguments;
        if ((o.command == .skills or uses_project) and o.project == null) return error.MissingProject;
        return o;
    }
};

pub fn main(init: std.process.Init) u8 {
    run(init) catch |err| {
        const reason: []const u8 = switch (err) {
            error.InvalidArguments => "参数不正确。请运行 tanit-cli --help。",
            error.MissingProject => "请使用 --project 指定项目目录。",
            error.MissingEndpoint => "请设置 TANIT_ENDPOINT。",
            error.MissingModel => "请设置 TANIT_MODEL。",
            error.EmptyMessage => "请输入消息或通过标准输入传入文本。",
            error.UnknownSkill => "未找到指定项目技能。请先运行 skills。",
            error.Timeout => "请求超时，已停止。",
            error.ToolDenied, error.ToolsDisabled => "工具调用不在本次授权范围内。",
            error.InvalidPath => "文件路径无效，请使用项目内的相对路径。",
            error.ReadFailed => "未能读取已授权的文件，请检查路径、权限和文件大小。",
            error.ParallelCalls => "本次只允许一个工具调用，未执行并行请求。",
            error.AuthenticationFailed => "认证失败，请检查密钥与模型权限。",
            error.ContextTooLarge, error.StreamTooLong => "内容超过本次请求上限。",
            else => "操作失败，请检查配置和服务状态。",
        };
        var buf: [512]u8 = undefined;
        Io.File.stderr().writeStreamingAll(init.io, std.fmt.bufPrint(&buf, "{s} ({t})\n", .{ reason, err }) catch reason) catch {};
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
    if (args.len < 2 or std.mem.eql(u8, args[1], "--help")) return output(io, help);
    const opts = try Options.parse(args[1..]);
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
    defer chat.deinit();
    if (opts.read != null) {
        chat.project = try init.gpa.dupe(u8, root);
        chat.config.tool_model = profile.model;
    }
    const prompt = opts.prompt orelse blk: {
        if (try Io.File.stdin().isTty(io)) return error.EmptyMessage;
        var buf: [4096]u8 = undefined;
        var reader = Io.File.stdin().readerStreaming(io, &buf);
        break :blk try reader.interface.allocRemaining(arena, .limited(chat.config.budget() + 1));
    };
    if (!std.unicode.utf8ValidateSlice(prompt) or std.mem.trim(u8, prompt, " \t\r\n").len == 0) return error.EmptyMessage;
    var text: std.ArrayList(u8) = .empty;
    if (opts.instructions) try addSource(io, arena, &text, root, "AGENTS.md");
    if (opts.design) try addSource(io, arena, &text, root, "DESIGN.md");
    if (opts.skill) |name| {
        if (std.mem.findAny(u8, name, "/\\") != null or name[0] == '.') return error.UnknownSkill;
        const path = try arena.print(".agents/skills/{s}/SKILL.md", .{name});
        addSource(io, arena, &text, root, path) catch |err| return if (err == error.FileNotFound) error.UnknownSkill else err;
    }
    try text.appendSlice(arena, prompt);
    const start = Io.Timestamp.now(io, .awake);
    const deadline = timeout.toDeadline(io);
    try chat.send(profile.model, text.items);
    var approved = false;
    var written: usize = 0;
    var next: usize = 1;
    var first_ms: ?i64 = null;
    while (chat.job != null) {
        if (start.durationTo(Io.Timestamp.now(io, .awake)).toMilliseconds() >= @as(i64, opts.timeout) * 1000) return error.Timeout;
        try chat.waitForUpdate(deadline);
        if (chat.approval) |approval| {
            const allow = !approved and approval.request.kind == .read and opts.read != null and std.mem.eql(u8, approval.request.path, opts.read.?);
            chat.decide(approval.round, allow);
            if (allow) approved = true;
        }
        while (next < chat.history.items.len) : (next += 1) {
            const msg = chat.history.items[next];
            if (msg.role != .assistant) continue;
            if (first_ms == null and msg.content.len > 0) first_ms = start.durationTo(Io.Timestamp.now(io, .awake)).toMilliseconds();
            if (!opts.json) try output(io, msg.content[written..]);
            written = 0;
        }
        if (chat.reply.items.len > written) {
            if (first_ms == null) first_ms = start.durationTo(Io.Timestamp.now(io, .awake)).toMilliseconds();
            if (!opts.json) try output(io, chat.reply.items[written..]);
            written = chat.reply.items.len;
        }
    }
    if (chat.failure) |err| {
        if (chat.http_status != 0) try Io.File.stderr().writeStreamingAll(io, try arena.print("HTTP {d}\n", .{chat.http_status}));
        return err;
    }
    if (!opts.json) return output(io, "\n");
    const last = chat.history.items[chat.history.items.len - 1];
    const requests = chat.sent_requests.items;
    const usage = try arena.alloc(?@import("core/provider.zig").Usage, requests.len);
    for (requests, usage) |request, *entry| entry.* = request.usage;
    try jsonLine(init, .{ .text = last.content, .protocol = profile.protocol, .model = profile.model, .requests = requests.len, .reads = @as(u8, @intFromBool(approved)), .first_text_ms = first_ms, .elapsed_ms = start.durationTo(Io.Timestamp.now(io, .awake)).toMilliseconds(), .usage = usage });
}

fn addSource(io: Io, a: std.mem.Allocator, text: *std.ArrayList(u8), root: []const u8, path: []const u8) !void {
    const bytes = try workspace.read(io, a, root, path);
    try text.appendSlice(a, try instructions.draftBlock(a, path, bytes, text.items.len != 0));
}
