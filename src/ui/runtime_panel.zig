//! Right-hand workflow panel exposing Runtime capabilities off the UI event loop:
//! Roles, Skills, MCP services, Background tasks and Workspace changes.
const std = @import("std");
const ui = @import("nanoui").ui;
const runtime = @import("../runtime.zig");
const Chat = runtime.Chat;
const Controller = runtime.Controller;
const skills_core = @import("../core/skills.zig");
const Palette = @import("theme.zig").Palette;
const controls = @import("controls.zig");
const Panel = @This();

pub const Tab = enum { roles, skills, mcp, jobs, changes };

const JobKind = enum {
    roles_list,
    role_preview,
    skills_list,
    skill_preview,
    mcp_list,
    mcp_preview,
    changes_report,
    recovery_report,
    job_output,
};

const Load = struct {
    arena: std.heap.ArenaAllocator,
    io: std.Io,
    kind: JobKind,
    target: []const u8,
    home: ?[]const u8,
    project: []const u8,
    chat: ?*const Chat = null,
    baseline: ?@import("../core/changes.zig").Baseline = null,
    manager: ?*@import("../core/command/manager.zig") = null,
    job_id: usize = 0,
    done: std.Io.Event = .unset,
    task: std.Io.Future(void) = undefined,
    failure: ?anyerror = null,
    names: []const []const u8 = &.{},
    catalog: skills_core.Catalog = undefined,
    mcp_cfg: runtime.Mcp.Config = undefined,
    text: []const u8 = "",
    change_report: runtime.Changes.Report = .{},
    recovery_summary: runtime.Recovery.Summary = .{},

    fn run(l: *Load) void {
        defer l.done.set(l.io);
        const a = l.arena.allocator();
        switch (l.kind) {
            .roles_list => l.names = runtime.Agents.list(l.io, a, l.home) catch |err| {
                l.failure = err;
                return;
            },
            .role_preview => l.text = runtime.Agents.showJson(l.io, a, l.home, l.target, false) catch |err| {
                l.failure = err;
                return;
            },
            .skills_list => {
                var rt = runtime.Skills.init(a, l.io, l.project, l.home);
                defer rt.deinit();
                l.catalog = rt.discover(a) catch |err| {
                    l.failure = err;
                    return;
                };
            },
            .skill_preview => {
                var rt = runtime.Skills.init(a, l.io, l.project, l.home);
                defer rt.deinit();
                l.text = rt.preview(a, l.target) catch |err| {
                    l.failure = err;
                    return;
                };
            },
            .mcp_list => l.names = runtime.Mcp.list(l.io, a, l.home) catch |err| {
                l.failure = err;
                return;
            },
            .mcp_preview => l.mcp_cfg = runtime.Mcp.load(l.io, a, l.home, l.target) catch |err| {
                l.failure = err;
                return;
            },
            .changes_report => l.change_report = runtime.Changes.analyze(a, l.chat.?, l.project, l.baseline) catch |err| {
                l.failure = err;
                return;
            },
            .recovery_report => l.recovery_summary = runtime.Recovery.inspect(a, l.chat.?, if (l.project.len != 0) l.project else null) catch |err| {
                l.failure = err;
                return;
            },
            .job_output => l.text = l.manager.?.access(null, l.job_id, .output, a) catch |err| {
                l.failure = err;
                return;
            },
        }
    }

    fn destroy(l: *Load) void {
        l.task.await(l.io);
        const a = l.arena.child_allocator;
        l.arena.deinit();
        a.destroy(l);
    }
};

owner: ?usize = null,
tab: Tab = .roles,
job: ?*Load = null,
previous: ?*Load = null,
notice: []const u8 = "",
notice_error: bool = false,

pub fn deinit(s: *Panel) void {
    if (s.previous) |l| l.destroy();
    if (s.job) |l| l.destroy();
}

pub fn update(s: *Panel, c: *ui.Context, id: usize) void {
    if (s.previous) |l| {
        l.destroy();
        s.previous = null;
    }
    if (s.owner != id) s.owner = null;
    if (s.job) |l| {
        if (!l.done.isSet()) {
            c.frameIn(0.05);
        } else if (s.owner == null) {
            l.destroy();
            s.job = null;
        }
    }
}

pub fn toggle(s: *Panel, c: *ui.Context, id: usize, chat: *Chat, controller: *Controller) void {
    if (s.owner == id) {
        s.owner = null;
        return;
    }
    s.owner = id;
    s.notice = "";
    s.notice_error = false;
    s.selectTab(c, .roles, chat, controller);
}

pub fn requestRecoveryCheck(s: *Panel, c: *ui.Context, id: usize, chat: *Chat, controller: *Controller) void {
    s.owner = id;
    s.tab = .changes;
    s.notice = "";
    s.notice_error = false;
    s.startLoad(c, chat, controller, .recovery_report, "", 0);
}

fn selectTab(s: *Panel, c: *ui.Context, tab: Tab, chat: *Chat, controller: *Controller) void {
    s.tab = tab;
    s.notice = "";
    s.notice_error = false;
    switch (tab) {
        .roles => s.startLoad(c, chat, controller, .roles_list, "", 0),
        .skills => s.startLoad(c, chat, controller, .skills_list, "", 0),
        .mcp => s.startLoad(c, chat, controller, .mcp_list, "", 0),
        .jobs, .changes => {
            if (s.job) |old| if (old.done.isSet()) {
                s.previous = old;
                s.job = null;
            };
        },
    }
}

fn startLoad(s: *Panel, c: *ui.Context, chat: *Chat, controller: *Controller, kind: JobKind, target: []const u8, job_id: usize) void {
    if (s.job) |old| if (!old.done.isSet()) {
        s.notice = "上次读取尚未结束，请稍后刷新。";
        s.notice_error = true;
        return;
    };
    const l = chat.allocator.create(Load) catch {
        s.notice = "内存不足，无法启动读取任务。";
        s.notice_error = true;
        return;
    };
    l.* = .{
        .arena = .init(chat.allocator),
        .io = chat.io,
        .kind = kind,
        .target = undefined,
        .home = undefined,
        .project = undefined,
        .chat = if (kind == .changes_report or kind == .recovery_report) chat else null,
        .baseline = if (kind == .changes_report) controller.tracking.base else null,
        .manager = if (kind == .job_output) controller.manager else null,
        .job_id = job_id,
    };
    const a = l.arena.allocator();
    l.target = a.dupe(u8, target) catch {
        l.arena.deinit();
        chat.allocator.destroy(l);
        return;
    };
    l.home = if (controller.home) |h| (a.dupe(u8, h) catch null) else null;
    l.project = a.dupe(u8, chat.project) catch "";
    l.task = chat.io.concurrent(Load.run, .{l}) catch {
        l.arena.deinit();
        chat.allocator.destroy(l);
        s.notice = "无法启动后台读取任务。";
        s.notice_error = true;
        return;
    };
    s.previous = s.job;
    s.job = l;
    c.changed = true;
    c.frameIn(0.033);
}

fn setNotice(s: *Panel, text: []const u8, is_error: bool) void {
    s.notice = text;
    s.notice_error = is_error;
}

pub fn view(
    s: *Panel,
    c: *ui.Context,
    p: Palette,
    chat: *Chat,
    controller: *Controller,
    model: []const u8,
    environ: ?*const std.process.Environ.Map,
    width: f32,
) void {
    ui.key(c, "runtime-panel");
    const panel = ui.div(c).column().w(width).hFull().rounded(12).border(c.theme.border).bg(c.theme.surface).clip();
    defer panel.end();
    const loading = if (s.job) |l| !l.done.isSet() else false;
    {
        const bar = ui.div(c).row().wFull().h(44).px(12).itemsCenter().gap(6);
        defer bar.end();
        ui.icon(c, "slider.horizontal.3", .{ .size = 13.5, .color = c.theme.muted });
        ui.text(c, "工作流", .{ .size = 13.5, .weight = .semibold });
        ui.div(c).grow().end();
        if (s.tab != .jobs and s.tab != .changes and controls.iconButton(c, p, "arrow.clockwise", "刷新", false)) {
            if (!loading) s.selectTab(c, s.tab, chat, controller);
        }
        if (controls.iconButton(c, p, "xmark", "关闭", false)) {
            s.owner = null;
            return;
        }
    }
    controls.divider(c, p);

    const body = ui.div(c).column().sizeFull().grow().p(12).gap(10);
    defer body.end();
    {
        const tabs = ui.div(c).row().wFull().wrapRows(3).gap(2).p(2).rounded(9).bg(p.subtle).border(c.theme.border);
        defer tabs.end();
        for (
            [_]Tab{ .roles, .skills, .mcp, .jobs, .changes },
            [_][]const u8{ "角色", "技能", "MCP", "后台任务", "工作区变更" },
        ) |tab, label| {
            if (controls.segmentItemCompact(c, p, label, s.tab == tab, loading, 7, 11.5)) {
                return s.selectTab(c, tab, chat, controller);
            }
        }
    }
    if (s.notice.len > 0) controls.banner(c, p, s.notice, if (s.notice_error) .danger else .neutral);
    if (loading) {
        controls.banner(c, p, "正在读取…", .neutral);
        return;
    }
    if (s.job) |l| if (l.failure) |err| {
        const msg = runtime.Workflow.describeError(err) orelse "无法读取，请检查路径和配置。";
        controls.banner(c, p, msg, .danger);
    };

    switch (s.tab) {
        .roles => s.rolesTab(c, p, chat, controller),
        .skills => s.skillsTab(c, p, chat, controller),
        .mcp => s.mcpTab(c, p, chat, controller, model, environ),
        .jobs => s.jobsTab(c, p, chat, controller),
        .changes => s.changesTab(c, p, chat, controller),
    }
}

fn rolesTab(s: *Panel, c: *ui.Context, p: Palette, chat: *Chat, controller: *Controller) void {
    const idle = !controller.isRunning(chat);
    const can_bind_role = idle and chat.history.items.len == 0;
    {
        const sec = ui.div(c).column().wFull().gap(6);
        defer sec.end();
        controls.sectionHead(c, p, "当前会话");
        const row = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(8);
        const label = if (controller.role) |r| c.print("角色：{s}", .{r}) else "角色：未使用";
        ui.text(c, label, .{ .size = 12.5, .weight = .medium, .color = c.theme.text, .wrap = true });
        if (controller.role != null and can_bind_role and ui.button(c, "清除角色", .{ .variant = .ghost, .size = 12 }).clicked) {
            controller.setRole(chat, null) catch |err| s.setNotice(runtime.Workflow.describeError(err) orelse "无法清除角色。", true);
        }
        row.end();
        if (!can_bind_role and chat.history.items.len > 0) {
            ui.text(c, "对话开始后角色已锁定；如需切换请新建对话。", .{ .size = 11.5, .color = p.hint, .wrap = true });
        }
        _ = controls.toggleRow(c, p, "溢出时压缩工具结果", "仅在本轮超过发送上限时摘录较早结果，本地历史保持完整。", &controller.compact_results, !idle);
    }
    {
        const sec = ui.div(c).column().wFull().gap(6);
        defer sec.end();
        controls.sectionHead(c, p, "临时授权");
        const list = controller.permissions.entries.items;
        if (list.len == 0) {
            ui.text(c, "当前没有临时授权。", .{ .size = 12, .color = p.hint });
        } else {
            for (list) |g| {
                ui.keyInt(c, g.id);
                const row = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(6).px(8).py(5).rounded(7).bg(p.inset).border(p.divider);
                const scope: []const u8 = if (g.scope == .task) "本任务" else "本会话";
                ui.text(c, c.print("#{d} {s} · {s}", .{ g.id, scope, g.value }), .{ .size = 12, .mono = true, .truncate = .middle });
                if (ui.button(c, "撤销", .{ .variant = .ghost, .size = 11.5 }).clicked) {
                    controller.permissions.revoke(g.id) catch {};
                    row.end();
                    break;
                }
                row.end();
            }
            if (ui.button(c, "全部撤销", .{ .variant = .secondary, .size = 12 }).clicked) {
                controller.permissions.clear();
            }
        }
    }
    controls.sectionHead(c, p, "用户角色");
    const l = s.job orelse return;
    if (l.kind == .role_preview and l.failure == null) {
        const actions = ui.div(c).row().wFull().gap(6).itemsCenter();
        if (ui.button(c, "返回列表", .{ .variant = .ghost, .size = 12 }).clicked) {
            actions.end();
            return s.startLoad(c, chat, controller, .roles_list, "", 0);
        }
        if (can_bind_role and ui.button(c, "使用此角色", .{ .variant = .primary, .size = 12 }).clicked) {
            controller.setRole(chat, l.target) catch |err| s.setNotice(runtime.Workflow.describeError(err) orelse "无法应用角色。", true);
            s.setNotice("已为当前对话选择角色。", false);
        }
        actions.end();
        const box = ui.div(c).column().sizeFull().grow().p(10).rounded(9).bg(p.inset).border(p.divider).clip();
        defer box.end();
        _ = ui.scrollBox(c, .{ .width = .fill, .height = .fill, .grow = 1 }, l.target);
        defer ui.end(c);
        ui.text(c, l.text, .{ .mono = true, .size = 12, .wrap = true, .leading = 1.45 });
        return;
    }
    if (l.kind != .roles_list) return;
    if (l.names.len == 0) {
        controls.banner(c, p, "未发现用户角色（~/.config/tanit/agents/）。", .neutral);
        return;
    }
    ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 6 });
    defer ui.end(c);
    for (l.names) |name| {
        ui.key(c, name);
        const row = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(6).px(9).py(7).rounded(8).bg(p.inset).border(p.divider);
        ui.text(c, name, .{ .size = 12.5, .weight = .medium, .truncate = .middle });
        const btns = ui.div(c).row().gap(4).itemsCenter();
        if (ui.button(c, "详情", .{ .variant = .ghost, .size = 11.5 }).clicked) {
            btns.end();
            row.end();
            return s.startLoad(c, chat, controller, .role_preview, name, 0);
        }
        if (can_bind_role and ui.button(c, "选择", .{ .variant = .secondary, .size = 11.5 }).clicked) {
            controller.setRole(chat, name) catch |err| s.setNotice(runtime.Workflow.describeError(err) orelse "无法选择角色。", true);
            s.setNotice("已为当前对话选择角色，不自动授予工具权限。", false);
        }
        btns.end();
        row.end();
    }
}

fn skillsTab(s: *Panel, c: *ui.Context, p: Palette, chat: *Chat, controller: *Controller) void {
    {
        const top = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(8);
        ui.text(c, c.print("待发送：{d}/4（仅下一轮）", .{controller.skills.queue.items.len}), .{ .size = 12, .color = c.theme.muted });
        if (controller.skills.queue.items.len > 0 and ui.button(c, "清空待发", .{ .variant = .ghost, .size = 12 }).clicked) {
            controller.skills.clear();
        }
        top.end();
    }
    const l = s.job orelse return;
    if (l.kind == .skill_preview and l.failure == null) {
        if (ui.button(c, "返回列表", .{ .variant = .ghost, .size = 12 }).clicked) {
            return s.startLoad(c, chat, controller, .skills_list, "", 0);
        }
        const box = ui.div(c).column().sizeFull().grow().p(10).rounded(9).bg(p.inset).border(p.divider).clip();
        defer box.end();
        _ = ui.scrollBox(c, .{ .width = .fill, .height = .fill, .grow = 1 }, l.target);
        defer ui.end(c);
        ui.text(c, l.text, .{ .mono = true, .size = 12, .wrap = true, .leading = 1.45 });
        return;
    }
    if (l.kind != .skills_list) return;
    var skill_count: usize = 0;
    ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 6 });
    defer ui.end(c);
    for (l.catalog.sources) |src| {
        if (!src.skill) continue;
        skill_count += 1;
        const qualified = c.print("{s}:{s}", .{ @tagName(src.scope), src.name });
        const enabled = !controller.skills.disabled.contains(src.path);
        ui.key(c, src.path);
        const card = ui.div(c).column().wFull().px(9).py(7).gap(5).rounded(8).bg(p.inset).border(p.divider);
        const head = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(6);
        ui.text(c, qualified, .{ .size = 12.5, .weight = .medium, .truncate = .middle });
        if (!enabled) controls.badge(c, "已禁用", p.warning_bg, c.theme.text, null);
        head.end();
        ui.text(c, src.path, .{ .size = 11, .mono = true, .color = p.hint, .truncate = .middle });
        const btns = ui.div(c).row().gap(6).itemsCenter();
        if (ui.button(c, "预览", .{ .variant = .ghost, .size = 11.5 }).clicked) {
            btns.end();
            card.end();
            return s.startLoad(c, chat, controller, .skill_preview, qualified, 0);
        }
        if (ui.button(c, if (enabled) "禁用" else "启用", .{ .variant = .ghost, .size = 11.5 }).clicked) {
            controller.skills.setEnabled(src.path, !enabled) catch |err| s.setNotice(runtime.Workflow.describeError(err) orelse "无法更新技能状态。", true);
        }
        if (enabled and ui.button(c, "下轮发送", .{ .variant = .secondary, .size = 11.5 }).clicked) {
            controller.skills.select(qualified, null) catch |err| s.setNotice(runtime.Workflow.describeError(err) orelse "无法加入技能。", true);
            s.setNotice("已加入下一轮技能队列。", false);
        }
        btns.end();
        card.end();
    }
    if (skill_count == 0) {
        controls.banner(c, p, "未发现项目或用户技能。打开项目不会自动运行脚本。", .neutral);
    }
}

fn mcpTab(
    s: *Panel,
    c: *ui.Context,
    p: Palette,
    chat: *Chat,
    controller: *Controller,
    model: []const u8,
    environ: ?*const std.process.Environ.Map,
) void {
    if (controller.mcp_error) |err| {
        controls.banner(c, p, runtime.Workflow.describeError(err) orelse "MCP 连接失败。", .danger);
    }
    if (controller.mcpConnecting()) {
        controls.banner(c, p, "正在连接 MCP 服务…", .neutral);
        return;
    }
    if (chat.mcp) |client| {
        if (client.connected()) {
            const box = ui.div(c).column().wFull().p(10).gap(6).rounded(9).bg(p.inset).border(p.divider);
            ui.text(c, c.print("已连接：{s}", .{controller.mcp_name orelse "MCP"}), .{ .size = 12.5, .weight = .semibold });
            const names = client.names();
            if (names.len == 0) {
                ui.text(c, "没有可用的白名单工具。", .{ .size = 12, .color = p.hint });
            } else {
                for (names) |name| ui.text(c, c.print("• {s}", .{name}), .{ .size = 12, .mono = true, .color = c.theme.muted });
            }
            if (ui.button(c, "断开", .{ .variant = .secondary, .size = 12 }).clicked) {
                controller.disconnectMcp(chat);
                s.setNotice("已断开 MCP 服务。", false);
            }
            box.end();
        }
    }
    const l = s.job orelse return;
    if (l.kind == .mcp_preview and l.failure == null) {
        if (ui.button(c, "返回列表", .{ .variant = .ghost, .size = 12 }).clicked) {
            return s.startLoad(c, chat, controller, .mcp_list, "", 0);
        }
        const cfg = l.mcp_cfg;
        controls.banner(c, p, if (cfg.url != null) "远程服务将收到连接请求和已批准的参数，工具名会发送给模型。" else "本地服务以当前用户权限运行，可访问项目外文件和网络。", .warning);
        const box = ui.div(c).column().wFull().p(10).gap(6).rounded(9).bg(p.inset).border(p.divider);
        ui.text(c, c.print("服务：{s}（超时 {d} 秒）", .{ l.target, cfg.timeout }), .{ .size = 12.5, .weight = .medium });
        if (cfg.url) |url| {
            ui.text(c, c.print("地址：{s}", .{url}), .{ .size = 12, .mono = true, .wrap = true });
            if (cfg.token_env) |ref| ui.text(c, c.print("凭据变量：{s}", .{ref}), .{ .size = 12, .mono = true, .color = c.theme.muted });
        } else {
            for (cfg.argv) |arg| ui.text(c, arg, .{ .size = 12, .mono = true, .wrap = true });
        }
        ui.text(c, c.print("白名单工具：{d} 个", .{cfg.tools.len}), .{ .size = 12, .color = c.theme.muted });
        const can_connect = chat.toolRoot().len != 0 and !controller.isRunning(chat) and model.len != 0;
        if (ui.button(c, "连接服务", .{ .variant = .primary, .size = 12, .disabled = !can_connect }).clicked) {
            const token = if (cfg.token_env) |ref|
                if (environ) |env| env.get(ref) orelse "" else ""
            else
                "";
            controller.startMcpConnect(chat, l.target, cfg, token, model) catch |err| {
                s.setNotice(runtime.Workflow.describeError(err) orelse "无法启动 MCP 连接。", true);
            };
            c.frameIn(0.033);
        }
        if (chat.toolRoot().len == 0) ui.text(c, "请先为当前对话选择项目目录。", .{ .size = 11.5, .color = p.hint });
        box.end();
        return;
    }
    if (l.kind != .mcp_list) return;
    if (l.names.len == 0) {
        controls.banner(c, p, "未发现 MCP 配置（~/.config/tanit/mcp/）。不会自动启动任何服务。", .neutral);
        return;
    }
    ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 6 });
    defer ui.end(c);
    for (l.names) |name| {
        ui.key(c, name);
        const row = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(6).px(9).py(7).rounded(8).bg(p.inset).border(p.divider);
        ui.text(c, name, .{ .size = 12.5, .weight = .medium, .truncate = .middle });
        if (ui.button(c, "查看并连接", .{ .variant = .secondary, .size = 11.5 }).clicked) {
            row.end();
            return s.startLoad(c, chat, controller, .mcp_preview, name, 0);
        }
        row.end();
    }
}

fn jobsTab(s: *Panel, c: *ui.Context, p: Palette, chat: *Chat, controller: *Controller) void {
    var enabled = controller.background;
    if (controls.toggleRow(c, p, "允许后台任务", @import("../i18n.zig").tr(.jobs_info), &enabled, controller.isRunning(chat) or chat.toolRoot().len == 0)) {
        controller.setBackground(chat, enabled) catch |err| {
            s.setNotice(runtime.Workflow.describeError(err) orelse "无法切换后台任务。", true);
        };
    }
    if (chat.toolRoot().len == 0) {
        controls.banner(c, p, "请先为当前对话选择项目目录。", .neutral);
        return;
    }
    const manager = controller.manager orelse {
        controls.banner(c, p, "当前未开启后台任务。", .neutral);
        return;
    };
    const items = manager.snapshot(c.alloc()) catch {
        controls.banner(c, p, "无法读取后台任务状态。", .danger);
        return;
    };
    if (s.job) |l| if (l.kind == .job_output and l.failure == null) {
        if (ui.button(c, "收起输出", .{ .variant = .ghost, .size = 12 }).clicked) {
            s.previous = l;
            s.job = null;
            return;
        }
        const box = ui.div(c).column().wFull().maxH(200).p(9).rounded(8).bg(p.inset).border(p.divider).clip();
        defer box.end();
        _ = ui.scrollBox(c, .{ .width = .fill, .height = .{ .px = 160 } }, c.print("job-out-{d}", .{l.job_id}));
        defer ui.end(c);
        ui.text(c, l.text, .{ .mono = true, .size = 11.5, .wrap = true, .leading = 1.4 });
    };
    if (items.len == 0) {
        controls.banner(c, p, "暂无后台任务。", .neutral);
        return;
    }
    ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 6 });
    defer ui.end(c);
    for (items) |item| {
        ui.keyInt(c, item.id);
        const card = ui.div(c).column().wFull().px(9).py(7).gap(4).rounded(8).bg(p.inset).border(p.divider);
        const head = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(6);
        ui.text(c, c.print("#{d} · {s}", .{ item.id, item.state }), .{ .size = 12.5, .weight = .medium, .wrap = true });
        if (item.running) controls.badge(c, "运行中", p.success_bg, c.theme.success, null);
        head.end();
        ui.text(c, item.script, .{ .size = 11.5, .mono = true, .truncate = .middle, .color = p.hint });
        const btns = ui.div(c).row().gap(6).itemsCenter();
        if (ui.button(c, "查看输出", .{ .variant = .ghost, .size = 11.5 }).clicked) {
            btns.end();
            card.end();
            return s.startLoad(c, chat, controller, .job_output, "", item.id);
        }
        if (item.running and ui.button(c, "停止", .{ .variant = .danger, .size = 11.5 }).clicked) {
            manager.requestStop(item.id) catch {};
            c.frameIn(0.05);
        }
        btns.end();
        card.end();
    }
}

fn changesTab(s: *Panel, c: *ui.Context, p: Palette, chat: *Chat, controller: *Controller) void {
    _ = controls.toggleRow(c, p, "记录任务基线", "发送新任务时在后台记录工作区元数据，用于事后核对。", &controller.track_changes, controller.isRunning(chat) or chat.project.len == 0);
    const btns = ui.div(c).row().wFull().gap(6).itemsCenter();
    if (ui.button(c, "核对变更", .{ .variant = .secondary, .size = 12, .disabled = chat.project.len == 0 }).clicked) {
        btns.end();
        return s.startLoad(c, chat, controller, .changes_report, "", 0);
    }
    if (controller.canResume(chat) and ui.button(c, "核对暂停写入", .{ .variant = .secondary, .size = 12, .disabled = chat.project.len == 0 }).clicked) {
        btns.end();
        return s.startLoad(c, chat, controller, .recovery_report, "", 0);
    }
    btns.end();
    const l = s.job orelse return;
    if (l.kind == .recovery_report and l.failure == null) {
        const sum = l.recovery_summary;
        if (!sum.resumable) {
            controls.banner(c, p, "没有暂停或中断的任务。", .neutral);
            return;
        }
        if (sum.incomplete) controls.banner(c, p, "部分写入记录无法确认，请手动核对项目文件。", .warning);
        ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 5 });
        defer ui.end(c);
        for (sum.checks) |item| {
            const label: []const u8 = switch (item.state) {
                .matched => "内容一致",
                .changed => "内容已变化",
                .missing => "文件不存在",
                .unverifiable => "无法核对",
            };
            ui.text(c, c.print("{s}：{s}", .{ label, item.path }), .{ .size = 12, .mono = true, .wrap = true });
        }
        if (sum.writes.len == 0) ui.text(c, "没有可核对的写入记录。", .{ .size = 12, .color = p.hint });
        return;
    }
    if (l.kind != .changes_report or l.failure != null) return;
    const r = l.change_report;
    if (!r.has_task) {
        controls.banner(c, p, "没有可核对的任务。", .neutral);
        return;
    }
    if (r.incomplete or r.before_limited or r.now_limited) {
        controls.banner(c, p, "部分路径或记录无法核对，结果不完整。", .warning);
    }
    ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 5 });
    defer ui.end(c);
    if (r.before_empty) ui.text(c, "任务前 Git 未报告变更。", .{ .size = 12, .color = p.hint });
    if (r.now_empty) ui.text(c, "当前 Git 未报告变更。", .{ .size = 12, .color = p.hint });
    for (r.path_reports) |item| {
        const state: []const u8 = switch (item.state) {
            .matched => "内容一致",
            .changed_after_write => "写入后再次变化，来源未知",
            .changed_after_read => "读取后变化，来源未知",
            .changed_unknown => "内容已变化，来源未知",
            .deleted_unknown => "已删除，来源未知",
            .partial_only => "仅分段读取，无法核对全文",
            .unverifiable => "无法核对",
        };
        const verb = if (item.writes > 0) c.print("写入 {d} 次", .{item.writes}) else "读取";
        ui.text(c, c.print("{s} · {s}：{s}", .{ verb, state, item.path }), .{ .size = 12, .mono = true, .wrap = true });
    }
    for (r.current_entries) |entry| {
        ui.text(c, c.print("当前变更 · 来源未知：{s}", .{entry.path}), .{ .size = 12, .mono = true, .color = c.theme.muted, .wrap = true });
    }
}
