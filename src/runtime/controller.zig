//! Unified per-thread runtime controller shared by desktop and future hosts.
//! Executes turns, MCP connections and workspace baseline capture off the UI thread.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Chat = @import("../core/chat.zig");
const agent = @import("../core/agent.zig");
const changes = @import("../core/changes.zig");
const command = @import("../core/command.zig");
const Manager = @import("../core/command/manager.zig");
const McpClient = @import("../core/mcp.zig");
const Network = @import("../core/network.zig").Settings;
const permissions_core = @import("../core/permissions.zig");
const profiles = @import("../core/profiles.zig");
const tools = @import("../core/tools.zig");
const Brief = @import("brief.zig");
const Changes = @import("changes.zig");
const Mcp = @import("mcp.zig");
const Skills = @import("skills.zig");
const Turn = @import("turn.zig");
const Workflow = @import("workflow.zig");
const Controller = @This();

const BaselineJob = struct {
    arena: std.heap.ArenaAllocator,
    io: Io,
    root: []const u8,
    system_root: ?[]const u8,
    done: Io.Event = .unset,
    task: Io.Future(void) = undefined,
    base: ?changes.Baseline = null,

    fn run(job: *BaselineJob) void {
        defer job.done.set(job.io);
        job.base = changes.capture(job.io, job.arena.allocator(), job.root, job.system_root) catch null;
    }

    fn destroy(job: *BaselineJob) void {
        job.task.await(job.io);
        const a = job.arena.child_allocator;
        job.arena.deinit();
        a.destroy(job);
    }
};

const McpConnectJob = struct {
    allocator: Allocator,
    io: Io,
    arena: std.heap.ArenaAllocator,
    project: []const u8,
    create_chat_dir: bool,
    name: []const u8,
    cfg: Mcp.Config,
    network: Network,
    token: []u8,
    model: []const u8,
    done: Io.Event = .unset,
    task: Io.Future(void) = undefined,
    client: ?*McpClient = null,
    failure: ?anyerror = null,

    fn run(job: *McpConnectJob) void {
        defer job.done.set(job.io);
        defer std.crypto.secureZero(u8, job.token);
        if (job.create_chat_dir and job.cfg.url == null) {
            @import("../core/workspace.zig").ensureChatDir(job.io, job.project) catch |err| {
                job.failure = err;
                return;
            };
        }
        job.client = (if (job.cfg.url != null)
            McpClient.connectHttp(job.allocator, job.io, job.cfg, job.network, job.token)
        else
            McpClient.connect(job.allocator, job.io, job.project, job.cfg)) catch |err| switch (err) {
            error.OutOfMemory,
            error.Canceled,
            error.TlsInitializationFailed,
            error.CertificateHostMismatch,
            error.CertificateExpired,
            error.TlsCertificateNotVerified,
            => {
                job.failure = err;
                return;
            },
            else => {
                job.failure = error.ServiceConnectFailed;
                return;
            },
        };
    }

    fn destroy(job: *McpConnectJob) void {
        job.task.await(job.io);
        job.release();
    }

    fn release(job: *McpConnectJob) void {
        if (job.client) |client| client.close();
        std.crypto.secureZero(u8, job.token);
        job.network.wipeSnapshot();
        const a = job.allocator;
        job.arena.deinit();
        a.destroy(job);
    }
};

allocator: Allocator,
io: Io,
home: ?[]const u8,
env: command.Environment,
permissions: permissions_core,
skills: Skills,
tracking: Changes.Tracking,
manager: ?*Manager = null,
brief: Brief = .{},
role: ?[]u8 = null,
mcp_name: ?[]const u8 = null,
mcp_config: ?Mcp.Config = null,
mcp_connection: ?*McpConnectJob = null,
mcp_owns_tool_model: bool = false,
workflow_arena: std.heap.ArenaAllocator,
runner: ?Turn.Runner = null,
background: bool = false,
track_changes: bool = false,
checkpoint_urgent: bool = false,
last_phase: ?[]const u8 = null,
mcp_error: ?anyerror = null,
baseline_job: ?*BaselineJob = null,
mcp_job: ?*McpConnectJob = null,

pub fn init(a: Allocator, io: Io, project: []const u8, home: ?[]const u8, env: command.Environment) Controller {
    return .{
        .allocator = a,
        .io = io,
        .home = home,
        .env = env,
        .permissions = .{ .allocator = a, .root = project },
        .skills = Skills.init(a, io, project, home),
        .tracking = .{ .arena = .init(a) },
        .workflow_arena = .init(a),
    };
}

pub fn deinit(self: *Controller, chat: *Chat) void {
    self.shutdown(chat) catch |err| std.log.err("Runtime shutdown failed: {t}", .{err});
    if (self.baseline_job) |job| {
        job.destroy();
        self.baseline_job = null;
    }
    if (self.mcp_job) |job| {
        job.destroy();
        self.mcp_job = null;
    }
    self.disconnectMcp(chat);
    if (self.manager) |m| {
        chat.manager = null;
        m.deinit();
        self.allocator.destroy(m);
        self.manager = null;
    }
    self.permissions.deinit();
    self.skills.deinit();
    self.tracking.deinit();
    self.brief.deinit(self.allocator);
    if (self.role) |name| self.allocator.free(name);
    self.workflow_arena.deinit();
}

pub fn syncProject(self: *Controller, chat: *Chat) void {
    const changed = !std.mem.eql(u8, self.permissions.root, chat.toolRoot());
    self.permissions.root = chat.toolRoot();
    self.skills.roots.project = chat.project;
    if (!changed) return;
    self.permissions.setMode(.ask);
    self.skills.clear();
    self.disconnectMcp(chat);
    self.tracking.deinit();
    self.tracking = .{ .arena = .init(self.allocator) };
    if (self.manager) |m| {
        if (!m.active() and !self.isRunning(chat)) {
            chat.manager = null;
            m.deinit();
            self.allocator.destroy(m);
            self.manager = null;
            if (self.background and chat.project.len != 0) {
                self.ensureManager(chat) catch {};
            }
        }
    }
}

pub fn setRole(self: *Controller, chat: *const Chat, name: ?[]const u8) !void {
    if (self.isRunning(chat) or chat.history.items.len != 0) return error.Busy;
    if (self.role) |old| self.allocator.free(old);
    self.role = null;
    self.skills.allowed = null;
    if (name) |n| {
        if (n.len == 0) return;
        self.role = try self.allocator.dupe(u8, n);
    }
}

fn ensureManager(self: *Controller, chat: *Chat) !void {
    if (self.manager != null) return;
    if (chat.toolRoot().len == 0) return error.MissingProject;
    const m = try self.allocator.create(Manager);
    errdefer self.allocator.destroy(m);
    m.* = Manager.init(self.allocator, self.io, chat.toolRoot(), self.env);
    self.manager = m;
    chat.manager = m;
}

pub fn setBackground(self: *Controller, chat: *Chat, enabled: bool) !void {
    if (self.isRunning(chat)) return error.Busy;
    if (enabled) {
        try self.ensureManager(chat);
        self.background = true;
        chat.manager = self.manager;
    } else {
        self.background = false;
        chat.manager = null;
        if (self.manager) |m| {
            if (!m.active()) {
                m.deinit();
                self.allocator.destroy(m);
                self.manager = null;
            }
        }
    }
}

pub fn mcpConnecting(self: *const Controller) bool {
    return self.mcp_job != null;
}

pub fn startMcpConnect(
    self: *Controller,
    chat: *Chat,
    name: []const u8,
    cfg: Mcp.Config,
    token: []const u8,
    model: []const u8,
) !void {
    if (self.isRunning(chat) or self.mcp_job != null) return error.Busy;
    if (chat.toolRoot().len == 0) return error.MissingProject;
    if (cfg.token_env != null and (token.len == 0 or token.len > 4096 or std.mem.eql(u8, token, chat.config.key)))
        return error.MissingServiceToken;
    self.syncProject(chat);
    self.disconnectMcp(chat);
    self.mcp_error = null;
    const job = try self.allocator.create(McpConnectJob);
    errdefer self.allocator.destroy(job);
    job.* = .{
        .allocator = self.allocator,
        .io = self.io,
        .arena = .init(self.allocator),
        .project = undefined,
        .create_chat_dir = chat.project.len == 0,
        .name = undefined,
        .cfg = undefined,
        .network = .{},
        .token = undefined,
        .model = undefined,
    };
    errdefer job.arena.deinit();
    const a = job.arena.allocator();
    job.project = try a.dupe(u8, chat.toolRoot());
    job.name = try a.dupe(u8, name);
    job.model = try a.dupe(u8, model);
    job.token = try a.dupe(u8, token);
    errdefer std.crypto.secureZero(u8, job.token);
    job.network = try chat.config.network.snapshot(a);
    errdefer job.network.wipeSnapshot();
    const argv = try a.alloc([]const u8, cfg.argv.len);
    for (cfg.argv, argv) |src, *dst| dst.* = try a.dupe(u8, src);
    const allowed_tools = try a.alloc([]const u8, cfg.tools.len);
    for (cfg.tools, allowed_tools) |src, *dst| dst.* = try a.dupe(u8, src);
    job.cfg = .{
        .argv = argv,
        .url = if (cfg.url) |u| try a.dupe(u8, u) else null,
        .token_env = if (cfg.token_env) |t| try a.dupe(u8, t) else null,
        .tools = allowed_tools,
        .timeout = cfg.timeout,
    };
    job.task = try self.io.concurrent(McpConnectJob.run, .{job});
    self.mcp_job = job;
}

pub fn disconnectMcp(self: *Controller, chat: *Chat) void {
    if (self.runner != null or chat.job != null) return;
    chat.mcp = null;
    if (self.mcp_owns_tool_model) {
        chat.config.tool_model = "";
        self.mcp_owns_tool_model = false;
    }
    self.mcp_name = null;
    self.mcp_config = null;
    if (self.mcp_connection) |job| job.release();
    self.mcp_connection = null;
}

fn finishMcpJob(self: *Controller, chat: *Chat) void {
    const job = self.mcp_job orelse return;
    if (!job.done.isSet()) return;
    self.mcp_job = null;
    job.task.await(self.io);
    if (job.client == null or job.failure != null or !std.mem.eql(u8, job.project, chat.toolRoot())) {
        self.mcp_error = job.failure orelse error.ServiceConnectFailed;
        job.release();
        return;
    }
    // Both transports borrow configuration and HTTP also borrows the proxy
    // snapshot. Keep the owning arena alive until after Client.close().
    self.mcp_connection = job;
    self.mcp_error = null;
    self.mcp_name = job.name;
    self.mcp_config = job.cfg;
    chat.mcp = job.client;
    self.mcp_owns_tool_model = chat.config.tool_model.len == 0;
    if (self.mcp_owns_tool_model) chat.config.tool_model = job.model;
}

fn startBaselineJob(self: *Controller, chat: *const Chat) !void {
    if (self.baseline_job != null) return;
    if (chat.project.len == 0) return;
    const job = try self.allocator.create(BaselineJob);
    errdefer self.allocator.destroy(job);
    job.* = .{
        .arena = .init(self.allocator),
        .io = self.io,
        .root = undefined,
        .system_root = undefined,
    };
    errdefer job.arena.deinit();
    const a = job.arena.allocator();
    job.root = try a.dupe(u8, chat.project);
    job.system_root = if (chat.command_env.system_root) |sr| try a.dupe(u8, sr) else null;
    job.task = try self.io.concurrent(BaselineJob.run, .{job});
    self.baseline_job = job;
}

fn finishBaselineJob(self: *Controller) void {
    const job = self.baseline_job orelse return;
    if (!job.done.isSet()) return;
    self.baseline_job = null;
    job.task.await(self.io);
    self.tracking.arena.deinit();
    self.tracking.arena = job.arena;
    self.tracking.base = job.base orelse .{ .source = .unavailable };
    self.checkpoint_urgent = true;
    self.allocator.destroy(job);
}

fn onEvent(ctx: *anyopaque, event: Turn.Event) !void {
    const self: *Controller = @ptrCast(@alignCast(ctx));
    switch (event) {
        .tool_result, .end => self.checkpoint_urgent = true,
        .timeout_phase => |phase| self.last_phase = phase,
        else => {},
    }
}

fn sink(self: *Controller) Turn.EventSink {
    return .{ .ctx = self, .onEvent = onEvent };
}

pub fn startTurn(self: *Controller, chat: *Chat, model: []const u8, text: []const u8, mode: Turn.Mode) !void {
    if (self.isRunning(chat) or self.mcpConnecting()) return error.Busy;
    self.syncProject(chat);
    const trimmed_model = std.mem.trim(u8, model, " \t\r\n");
    self.skills.allowed = null;
    _ = self.workflow_arena.reset(.retain_capacity);
    const wa = self.workflow_arena.allocator();
    const has_mcp = if (chat.mcp) |client| client.connected() else false;
    const provider_tools = !self.mcp_owns_tool_model and std.mem.eql(u8, trimmed_model, chat.config.tool_model);
    const web_tools = chat.config.web_search and std.mem.eql(u8, trimmed_model, chat.config.web_model);
    var available: tools.Enabled = if (!provider_tools) .empty else if (chat.toolRoot().len == 0) .initMany(&.{ .clock, .js }) else .full;
    if (web_tools) available.insert(.web) else available.remove(.web);
    var effective_ask: ?tools.Enabled = if (available.count() != 0) available else null;
    var prepared: Workflow.Prepared = .{};
    if (self.role) |role_name| {
        const role = profiles.load(self.io, wa, self.home, role_name, trimmed_model) catch |err| {
            const mapped = if (err == error.FileNotFound) error.UnknownProfile else err;
            chat.failure = mapped;
            return mapped;
        };
        if (available.count() != 0) {
            chat.enabled = role.tools.intersectWith(available);
            effective_ask = if (chat.enabled.count() != 0) chat.enabled else null;
        } else {
            chat.enabled = .empty;
            effective_ask = null;
        }
        var constraints: Workflow.Constraints = .{
            .ask = effective_ask,
            .service = if (has_mcp) (self.mcp_name orelse "mcp") else null,
            .usage = chat.config.include_usage,
        };
        const fake_profile: @import("../config.zig").Profile = .{
            .endpoint = @constCast(chat.config.endpoint),
            .model = @constCast(trimmed_model),
            .protocol = chat.config.protocol,
            .key = @constCast(chat.config.key),
            .bearer = chat.config.requires_key,
            .tools = provider_tools or web_tools,
            .include_usage = chat.config.include_usage,
            .context_kib = chat.config.context_kib,
            .network = chat.config.network,
        };
        prepared = Workflow.prepare(self.io, wa, self.home, chat.project, fake_profile, .{ .role = role_name }, &constraints) catch |err| {
            chat.failure = err;
            return err;
        };
        self.skills.allowed = prepared.role_skills;
    } else {
        chat.enabled = available;
        self.skills.allowed = null;
    }
    chat.batch_read = true;
    chat.range_read = true;
    chat.multi_edit = true;
    chat.scoped_search = true;
    chat.compact_results = true;
    chat.manager = if (self.background) self.manager else null;
    const continuing = mode == .continuation or mode == .handoff;
    const turn: Turn = .{
        .chat = chat,
        .policy = .{
            .ask = if (has_mcp and effective_ask == null) null else effective_ask,
            .timeout = null,
            .usage = chat.config.include_usage,
            .track_changes = false,
            .sync_baseline = false,
            .role_limits = prepared.role_limits,
        },
        .project = chat.toolRoot(),
        .model = trimmed_model,
        .session = null,
        .permissions = &self.permissions,
        .skills = &self.skills,
        .guidance = prepared.guidance,
        .service = if (has_mcp) self.mcp_config else null,
        .template = prepared.template,
        .capacity = prepared.capacity,
        .tracking = &self.tracking,
    };
    const runner = Turn.start(turn, "", text, mode, self.sink()) catch |err| recover: {
        // This preflight error occurs before a request or operation can be sent.
        if (mode == .continuation and err == error.ResumeContextMissing) {
            break :recover Turn.start(turn, "", text, .handoff, self.sink()) catch |failure| {
                chat.failure = failure;
                return failure;
            };
        }
        chat.failure = err;
        return err;
    };
    // Tool execution waits for the host to approve. Capture the initial state
    // after a successful send and before polling can grant the first operation.
    if (!continuing) {
        self.tracking.deinit();
        self.tracking = .{ .arena = .init(self.allocator) };
        if (self.track_changes and chat.project.len != 0) {
            self.startBaselineJob(chat) catch |err| {
                std.log.err("Baseline capture start failed: {t}", .{err});
                self.tracking.base = .{ .source = .unavailable };
            };
        }
    }
    self.runner = runner;
    self.last_phase = null;
}

pub fn poll(self: *Controller, chat: *Chat) !bool {
    self.finishBaselineJob();
    self.finishMcpJob(chat);
    if (self.runner) |*runner| {
        runner.hold_approvals = self.baseline_job != null;
        const st = runner.poll(self.sink()) catch |err| {
            runner.cancel();
            chat.finish() catch {};
            runner.deinit();
            self.runner = null;
            self.checkpoint_urgent = true;
            chat.failure = err;
            return err;
        };
        if (st == .finished) {
            runner.deinit();
            self.runner = null;
            self.checkpoint_urgent = true;
        }
    }
    return self.runner != null or self.baseline_job != null or self.mcp_job != null or
        (self.manager != null and self.manager.?.active());
}

pub fn pendingApproval(self: *const Controller) ?agent.Approval {
    const runner = &(self.runner orelse return null);
    return runner.pendingApproval();
}

pub fn decide(self: *Controller, chat: *Chat, round: usize, allow: bool) !void {
    _ = chat;
    const runner = if (self.runner) |*r| r else return error.NoPendingApproval;
    try runner.decide(round, allow, .manual, self.sink());
}

pub fn grantReadAndApprove(self: *Controller, chat: *Chat, round: usize, scope: permissions_core.Scope) !void {
    const runner = if (self.runner) |*r| r else return error.NoPendingApproval;
    const approval = runner.pendingApproval() orelse return error.NoPendingApproval;
    if (approval.round != round or approval.request.kind != .read or
        approval.request.batch != null or approval.request.range != null) return error.InvalidGrant;
    _ = try self.permissions.add(scope, chat.task_id, .file, approval.request.path);
    try runner.decide(round, true, if (scope == .task) .task else .session, self.sink());
}

pub fn cancel(self: *Controller, chat: *Chat) void {
    if (self.runner) |*runner| {
        runner.cancel();
    } else {
        chat.cancel();
    }
}

pub fn shutdown(self: *Controller, chat: *Chat) !void {
    if (self.runner) |*runner| {
        runner.cancel();
        defer {
            runner.deinit();
            self.runner = null;
        }
        try runner.finish(self.sink());
    } else {
        chat.cancel();
        try chat.finish();
    }
}

pub fn isRunning(self: *const Controller, chat: *const Chat) bool {
    return self.runner != null or chat.job != null or self.baseline_job != null;
}

pub fn canResume(self: *const Controller, chat: *const Chat) bool {
    if (self.isRunning(chat) or chat.changedEndpoint()) return false;
    const last = chat.outcomes.last() orelse return false;
    return last.resumable();
}

pub fn takeCheckpointUrgent(self: *Controller) bool {
    const value = self.checkpoint_urgent;
    self.checkpoint_urgent = false;
    return value;
}

test "long task respects role and read grants, pauses on repeated evidence and resumes" {
    const fixture = struct {
        fn serve(listener: *Io.net.Server, dir: Io.Dir) !void {
            const io = std.testing.io;
            const headers = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n";
            for (0..25) |step| {
                const stream = try listener.accept(io);
                defer stream.close(io);
                var read_buf: [4096]u8 = undefined;
                var reader = stream.reader(io, &read_buf);
                var length: usize = 0;
                while (try reader.interface.takeDelimiter('\n')) |line| {
                    const trimmed = std.mem.trimEnd(u8, line, "\r");
                    if (trimmed.len == 0) break;
                    if (std.ascii.startsWithIgnoreCase(trimmed, "content-length:")) {
                        length = try std.fmt.parseInt(usize, std.mem.trim(u8, trimmed["content-length:".len..], " "), 10);
                    }
                }
                const body = try std.testing.allocator.alloc(u8, length);
                defer std.testing.allocator.free(body);
                try reader.interface.readSliceAll(body);
                var write_buf: [2048]u8 = undefined;
                var writer = stream.writer(io, &write_buf);
                try writer.interface.writeAll(headers);
                if (step == 22) try std.testing.expect(std.mem.find(u8, body, "Change approach") != null);
                if (step < 24) {
                    var name: [32]u8 = undefined;
                    const id = try std.fmt.bufPrint(&name, "r{d}", .{step});
                    // Same path, changing evidence. Only the final five reads are identical.
                    if (step < 20) try dir.writeFile(io, .{ .sub_path = "a.txt", .data = id });
                    try std.testing.expect(std.mem.find(u8, body, "\"tools\":") != null);
                    try std.testing.expect(std.mem.find(u8, body, "run_command") == null);
                    try writer.interface.print(
                        "data: {{\"choices\":[{{\"delta\":{{\"tool_calls\":[{{\"index\":0,\"id\":\"{s}\",\"type\":\"function\",\"function\":{{\"name\":\"read_file\",\"arguments\":\"{{\\\"path\\\":\\\"a.txt\\\"}}\"}}}}]}},\"finish_reason\":\"tool_calls\"}}]}}\n\n" ++
                            "data: [DONE]\n\n",
                        .{id},
                    );
                } else {
                    try writer.interface.writeAll(
                        "data: {\"choices\":[{\"delta\":{\"content\":\"DONE\"},\"finish_reason\":\"stop\"}]}\n\n" ++
                            "data: [DONE]\n\n",
                    );
                }
                try writer.interface.flush();
            }
        }
    };

    const io = std.testing.io;
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, ".config/tanit/agents");
    try tmp.dir.writeFile(io, .{ .sub_path = ".config/tanit/agents/reader.json", .data =
        \\{"instructions":"只读角色","tools":["read"],"model":"m1","skills":[]}
    });
    try tmp.dir.writeFile(io, .{ .sub_path = ".config/tanit/agents/off.json", .data =
        \\{"instructions":"停用","tools":[],"enabled":false}
    });
    try tmp.dir.writeFile(io, .{ .sub_path = "a.txt", .data = "ALPHA" });
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try address.listen(io, .{});
    defer listener.deinit(io);
    var url_buf: [128]u8 = undefined;
    const endpoint = try std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/v1/chat/completions", .{listener.socket.address.getPort()});

    var chat: Chat = .{
        .allocator = a,
        .io = io,
        .config = .{ .endpoint = endpoint, .key = "", .tool_model = "m1" },
        .project = try a.dupe(u8, root),
        .max_tool_calls = null,
    };
    defer chat.deinit();
    var ctrl = Controller.init(a, io, root, root, .{ .home = root });
    defer ctrl.deinit(&chat);

    try ctrl.setRole(&chat, "off");
    try std.testing.expectError(error.ProfileDisabled, ctrl.startTurn(&chat, "m1", "hi", .normal));
    try ctrl.setRole(&chat, "reader");
    try std.testing.expectError(error.ProfileModelMismatch, ctrl.startTurn(&chat, "other", "hi", .normal));

    var server_task = try io.concurrent(fixture.serve, .{ &listener, tmp.dir });
    defer server_task.cancel(io) catch {};
    ctrl.track_changes = true;
    try ctrl.startTurn(&chat, "m1", "Read updates", .normal);
    var approvals: usize = 0;
    while (try ctrl.poll(&chat)) {
        if (ctrl.pendingApproval()) |req| {
            try std.testing.expect(ctrl.tracking.base.?.source == .files);
            approvals += 1;
            try ctrl.grantReadAndApprove(&chat, req.round, .task);
        } else {
            try io.sleep(.fromMilliseconds(10), .awake);
        }
    }
    try std.testing.expectEqual(@as(?anyerror, error.NoProgress), chat.failure);
    try std.testing.expectEqual(24, chat.sent_requests.items.len);
    try std.testing.expectEqual(24, chat.files_read);
    try std.testing.expect(ctrl.canResume(&chat));
    try std.testing.expect(chat.outcomes.last().?.pause == .no_progress);
    try ctrl.startTurn(&chat, "m1", "Continue", .continuation);
    while (try ctrl.poll(&chat)) try io.sleep(.fromMilliseconds(10), .awake);
    try server_task.await(io);
    try std.testing.expectEqual(@as(usize, 1), approvals);
    try std.testing.expect(ctrl.takeCheckpointUrgent());
    try std.testing.expect(chat.failure == null);
    try std.testing.expectEqualStrings("DONE", chat.history.last().?.content);
    try std.testing.expectEqual(@as(usize, 0), ctrl.permissions.entries.items.len);
}
