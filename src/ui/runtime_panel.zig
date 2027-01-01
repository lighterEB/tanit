//! Right-hand workflow panel exposing Runtime capabilities off the UI event loop:
//! Roles, Skills, MCP services, Background tasks and Workspace changes.
const std = @import("std");
const i18n = @import("../i18n.zig");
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
    delegate,
    skills_list,
    skill_preview,
    mcp_list,
    mcp_preview,
    changes_report,
    working_diff,
    recovery_report,
    job_output,
};

const Load = struct {
    arena: std.heap.ArenaAllocator,
    io: std.Io,
    kind: JobKind,
    target: []const u8,
    home: ?[]const u8,
    system_root: ?[]const u8,
    project: []const u8,
    chat: ?*const Chat = null,
    baseline: ?@import("../core/changes.zig").Baseline = null,
    manager: ?*@import("../core/command/manager.zig") = null,
    pipes: [2][]const u8 = .{ "", "" },
    job_id: usize = 0,
    done: std.Io.Event = .unset,
    task: std.Io.Future(void) = undefined,
    failure: ?anyerror = null,
    names: []const []const u8 = &.{},
    chosen: std.ArrayList(usize) = .empty,
    selected_config: ?@import("../core/provider.zig").Config = null,
    delegate_key: []u8 = &.{},
    assignments: []const runtime.Delegation.Assignment = &.{},
    answers: []const runtime.Delegation.Result = &.{},
    wake: std.Io.Event = .unset,
    stop: std.Io.Event = .unset,

    catalog: skills_core.Catalog = undefined,
    mcp_cfg: runtime.Mcp.Config = undefined,
    text: []const u8 = "",
    change_report: runtime.Changes.Report = .{},
    recovery_summary: runtime.Recovery.Summary = .{},

    // The next turn can replace both the baseline and the history buffer.
    fn prepareReport(l: *Load, chat: *const Chat, controller: *Controller) !void {
        const a = l.arena.allocator();
        const snapshot = try a.create(Chat);
        snapshot.* = .{ .io = l.io, .allocator = a, .config = .{ .endpoint = "", .key = "" } };
        snapshot.command_env.system_root = l.system_root;
        l.chat = snapshot;
        if (l.kind == .changes_report) {
            if (controller.tracking.base) |base| l.baseline = try @import("../core/changes.zig").cloneBaseline(a, base);
        }
        var last = chat.outcomes.last() orelse return;
        const start = Chat.Outcome.continuationStart(chat.outcomes.items);
        const messages = chat.history.items[start..last.end];
        try snapshot.history.ensureTotalCapacity(a, messages.len);
        for (messages) |m| snapshot.history.appendAssumeCapacity(try m.clone(a));
        last.end = messages.len;
        try snapshot.outcomes.append(a, last);
    }

    fn prepareDelegation(l: *Load, chat: *Chat, model: []const u8, draft: []const u8, list: *Load) !void {
        const a = l.arena.allocator();
        const cfg = chat.config;
        _ = try cfg.validate();
        const tasks = try a.alloc(runtime.Delegation.Assignment, list.chosen.items.len);
        const prompt = try a.dupe(u8, draft);
        for (tasks, list.chosen.items) |*task, i| task.* = .{ .role = try a.dupe(u8, list.names[i]), .prompt = prompt };
        l.assignments = tasks;
        if (model.len == 0) return error.MissingModel;
        var selected = cfg;
        selected.reasoning_value = try a.dupe(u8, cfg.reasoning_value);
        selected.endpoint = try a.dupe(u8, cfg.endpoint);
        l.delegate_key = try a.dupe(u8, cfg.key);
        errdefer std.crypto.secureZero(u8, l.delegate_key);
        selected.key = l.delegate_key;
        selected.tool_model = "";
        selected.web_model = "";
        selected.network = try cfg.network.snapshot(a);
        l.selected_config = selected;
    }

    fn dispatch(l: *Load) void {
        defer l.wake.set(l.io);
        if (l.stop.isSet()) return;
        l.answers = runtime.Delegation.run(l.io, l.arena.allocator(), l.arena.child_allocator, l.home, l.target, l.selected_config.?, l.assignments) catch |err| {
            l.failure = err;
            return;
        };
    }

    fn cancel(l: *Load) void {
        l.stop.set(l.io);
        l.wake.set(l.io);
    }

    fn run(l: *Load) void {
        defer l.done.set(l.io);
        const a = l.arena.allocator();
        switch (l.kind) {
            .delegate => {
                defer l.selected_config.?.network.wipeSnapshot();
                defer std.crypto.secureZero(u8, l.delegate_key);
                var task = l.io.concurrent(dispatch, .{l}) catch |err| {
                    l.failure = err;
                    return;
                };
                l.wake.waitUncancelable(l.io);
                if (l.stop.isSet()) task.cancel(l.io) else task.await(l.io);
            },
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
            .working_diff => l.text = @import("../core/git.zig").reviewPath(l.io, a, l.project, .unstaged, l.system_root, l.target) catch |err| {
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
            .job_output => l.pipes = l.manager.?.localOutput(l.job_id, a) catch |err| {
                l.failure = err;
                return;
            },
        }
    }

    fn destroy(l: *Load) void {
        if (l.kind == .delegate and !l.done.isSet()) l.cancel();
        l.task.await(l.io);
        const a = l.arena.child_allocator;
        l.arena.deinit();
        a.destroy(l);
    }
};

review_draft: ?*ui.TextBuffer = null,
owner: ?usize = null,
tab: Tab = .roles,
job: ?*Load = null,
previous: ?*Load = null,
notice: ?i18n.Key = null,
notice_error: bool = false,
url: ui.TextBuffer = .{},
url_owner: ?usize = null,
url_error: bool = false,

pub fn deinit(s: *Panel) void {
    s.url.deinit();
    if (s.previous) |l| l.destroy();
    if (s.job) |l| l.destroy();
}

pub fn update(s: *Panel, c: *ui.Context, id: usize) void {
    if (s.previous) |l| {
        l.destroy();
        s.previous = null;
    }
    if (s.owner != id) s.owner = null;
    if (s.url_owner != null and s.url_owner != id) {
        s.url.clear();
        s.url_owner = null;
        s.url_error = false;
    }
    if (s.job) |l| {
        if (!l.done.isSet()) {
            c.frameIn(0.05);
        } else if (s.owner == null) {
            l.destroy();
            s.job = null;
        }
    }
}

pub fn busy(s: *const Panel) bool {
    return if (s.job) |l| !l.done.isSet() else false;
}

pub fn inspectPath(s: *Panel, c: *ui.Context, id: usize, chat: *Chat, controller: *Controller, path: []const u8) void {
    s.owner = id;
    s.tab = .changes;
    s.notice = null;
    s.startLoad(c, chat, controller, .working_diff, path, 0);
}

pub fn requestRecoveryCheck(s: *Panel, c: *ui.Context, id: usize, chat: *Chat, controller: *Controller) void {
    s.owner = id;
    s.tab = .changes;
    s.notice = null;
    s.notice_error = false;
    s.startLoad(c, chat, controller, .recovery_report, "", 0);
}

pub fn selectTab(s: *Panel, c: *ui.Context, tab: Tab, chat: *Chat, controller: *Controller) void {
    s.tab = tab;
    s.notice = null;
    s.notice_error = false;
    switch (tab) {
        .roles => s.startLoad(c, chat, controller, .roles_list, "", 0),
        .skills => s.startLoad(c, chat, controller, .skills_list, "", 0),
        .mcp => s.startLoad(c, chat, controller, .mcp_list, "", 0),
        .jobs, .changes => {
            if (tab == .changes and chat.project.len != 0 and !controller.isRunning(chat)) return s.startLoad(c, chat, controller, .changes_report, "", 0);
            if (s.job) |old| if (old.done.isSet()) {
                s.previous = old;
                s.job = null;
            };
        },
    }
}

fn startLoad(s: *Panel, c: *ui.Context, chat: *Chat, controller: *Controller, kind: JobKind, target: []const u8, job_id: usize) void {
    if (s.job) |old| if (!old.done.isSet()) {
        s.notice = i18n.Key.read_pending;
        s.notice_error = true;
        return;
    };
    const l = chat.allocator.create(Load) catch {
        s.notice = i18n.Key.load_memory;
        s.notice_error = true;
        return;
    };
    l.* = .{
        .arena = .init(chat.allocator),
        .io = chat.io,
        .kind = kind,
        .target = undefined,
        .home = undefined,
        .system_root = chat.command_env.system_root,
        .project = undefined,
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
    if (kind == .changes_report or kind == .recovery_report) {
        l.prepareReport(chat, controller) catch {
            l.arena.deinit();
            chat.allocator.destroy(l);
            return s.setNotice(.load_memory, true);
        };
    }
    if (kind == .delegate) {
        l.prepareDelegation(chat, target, s.review_draft.?.text(), s.job.?) catch |err| {
            l.arena.deinit();
            chat.allocator.destroy(l);
            return s.setNotice(runtime.Workflow.errorKey(err) orelse .load_memory, true);
        };
    }
    l.task = chat.io.concurrent(Load.run, .{l}) catch {
        if (l.selected_config) |config| {
            config.network.wipeSnapshot();
            std.crypto.secureZero(u8, l.delegate_key);
        }
        l.arena.deinit();
        chat.allocator.destroy(l);
        s.notice = i18n.Key.load_failed;
        s.notice_error = true;
        return;
    };
    s.previous = s.job;
    s.job = l;
    c.changed = true;
    c.frameIn(0.033);
}

fn setNotice(s: *Panel, text: i18n.Key, is_error: bool) void {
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
    defer controls.deliver(&s.notice, if (s.notice_error) .danger else .success);
    ui.key(c, "runtime-panel");
    const panel = ui.div(c).column().w(width).hFull().grow().bg(p.inset).clip();
    defer panel.end();
    const body = ui.div(c).column().sizeFull().grow().p(12).gap(10);
    defer body.end();
    const loading = s.busy();
    if (s.tab != .jobs and s.tab != .changes) {
        const row = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(6);
        defer row.end();
        {
            const tabs = controls.segmentTrack(c, p);
            defer tabs.end();
            for ([_]Tab{ .roles, .skills, .mcp }, [_][]const u8{ i18n.tr(.roles), i18n.tr(.skills), "MCP" }) |tab, label| {
                if (controls.segmentItemCompact(c, p, label, s.tab == tab, loading, 7, 11.5)) return s.selectTab(c, tab, chat, controller);
            }
        }
        if (controls.iconButton(c, p, "arrow.clockwise", i18n.tr(.refresh), false) and !loading) return s.selectTab(c, s.tab, chat, controller);
    }
    if (loading) {
        if (s.job) |l| if (l.kind == .delegate) {
            controls.hint(c, if (l.stop.isSet()) i18n.tr(.stopping) else i18n.fmt(c, .delegating, .{l.assignments.len}));
            if (ui.button(c, i18n.tr(.stop), .{ .variant = .secondary, .disabled = l.stop.isSet() }).clicked) l.cancel();
            return;
        };
        controls.hint(c, i18n.tr(.loading));
        return;
    }
    if (s.job) |l| if (l.failure) |err| {
        const msg = i18n.tr(if (l.kind == .working_diff) switch (err) {
            error.NotRepository => .not_git,
            error.NonUtf8Diff => .git_encoding,
            error.Timeout => .git_timeout,
            error.StreamTooLong => .git_too_large,
            error.FileNotFound => .git_missing,
            else => .git_failed,
        } else runtime.Workflow.errorKey(err) orelse .panel_failed);
        controls.report(msg, .{ .kind = .danger });
    };

    switch (s.tab) {
        .roles => s.rolesTab(c, p, chat, controller, model),
        .skills => s.skillsTab(c, p, chat, controller),
        .mcp => s.mcpTab(c, p, chat, controller, model, environ),
        .jobs => s.jobsTab(c, p, chat, controller),
        .changes => s.changesTab(c, p, chat, controller),
    }
}

fn rolesTab(s: *Panel, c: *ui.Context, p: Palette, chat: *Chat, controller: *Controller, model: []const u8) void {
    if (s.job) |job| if (job.kind == .delegate) {
        if (ui.button(c, i18n.tr(.back_list), .{ .variant = .ghost }).clicked) return s.selectTab(c, .roles, chat, controller);
        if (job.stop.isSet()) return controls.hint(c, i18n.tr(.stopped));
        ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 10 });
        defer ui.end(c);
        for (job.answers) |answer| {
            ui.key(c, answer.role);
            controls.sectionHead(c, p, answer.role);
            if (answer.answer) |text| {
                ui.text(c, text, .{ .wrap = true, .size = 13, .leading = 1.5 });
                if (s.review_draft) |draft| if (ui.button(c, i18n.tr(.add_draft), .{ .variant = .secondary, .size = 12 }).clicked) {
                    const extra = c.print("{s}{s}\n{s}", .{ if (draft.text().len == 0) "" else "\n\n", answer.role, text });
                    if (draft.insert(draft.text().len, extra) != extra.len) s.setNotice(.draft_failed, true);
                    c.changed = true;
                };
            } else controls.hint(c, i18n.tr(.request_failed));
        }
        return;
    };
    const idle = !controller.isRunning(chat);
    const can_bind_role = idle and chat.history.items.len == 0;
    {
        const sec = ui.div(c).column().wFull().gap(6);
        defer sec.end();
        controls.sectionHead(c, p, i18n.tr(.current_chat));
        const row = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(8);
        const label = if (controller.role) |r| i18n.fmt(c, .role_name, .{r}) else i18n.tr(.role_none);
        ui.text(c, label, .{ .size = 12.5, .weight = .medium, .color = c.theme.text, .wrap = true });
        if (controller.role != null and can_bind_role and ui.button(c, i18n.tr(.clear_role), .{ .variant = .ghost, .size = 12 }).clicked) {
            controller.setRole(chat, null) catch |err| s.setNotice(runtime.Workflow.errorKey(err) orelse i18n.Key.clear_role_failed, true);
        }
        row.end();
        if (!can_bind_role and chat.history.items.len > 0) {
            ui.text(c, i18n.tr(.role_locked), .{ .size = 11.5, .color = p.hint, .wrap = true });
        }
        _ = controls.toggleRow(c, p, i18n.tr(.compact_results), i18n.tr(.compact_info), &controller.compact_results, !idle);
    }
    {
        const sec = ui.div(c).column().wFull().gap(6);
        defer sec.end();
        controls.sectionHead(c, p, i18n.tr(.grants));
        const list = controller.permissions.entries.items;
        if (list.len == 0) {
            ui.text(c, i18n.tr(.no_grants), .{ .size = 12, .color = p.hint });
        } else {
            for (list) |g| {
                ui.keyInt(c, g.id);
                const row = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(6).px(8).py(5).rounded(7).bg(p.inset).border(p.divider);
                const scope: []const u8 = if (g.scope == .task) i18n.tr(.task_scope) else i18n.tr(.session_scope);
                ui.text(c, c.print("#{d} {s} · {s}", .{ g.id, scope, g.value }), .{ .size = 12, .mono = true, .truncate = .middle });
                if (ui.button(c, i18n.tr(.revoke), .{ .variant = .ghost, .size = 11.5 }).clicked) {
                    controller.permissions.revoke(g.id) catch {};
                    row.end();
                    break;
                }
                row.end();
            }
            if (ui.button(c, i18n.tr(.revoke_all), .{ .variant = .secondary, .size = 12 }).clicked) {
                controller.permissions.clear();
            }
        }
    }
    controls.sectionHead(c, p, i18n.tr(.user_roles));
    const l = s.job orelse return;
    if (l.kind == .role_preview and l.failure == null) {
        const actions = ui.div(c).row().wFull().gap(6).itemsCenter();
        if (ui.button(c, i18n.tr(.back_list), .{ .variant = .ghost, .size = 12 }).clicked) {
            actions.end();
            return s.startLoad(c, chat, controller, .roles_list, "", 0);
        }
        if (can_bind_role and ui.button(c, i18n.tr(.use_role), .{ .variant = .primary, .size = 12 }).clicked) {
            if (controller.setRole(chat, l.target)) |_| {
                s.setNotice(i18n.Key.role_applied, false);
            } else |err| s.setNotice(runtime.Workflow.errorKey(err) orelse i18n.Key.role_apply_failed, true);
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
        controls.hint(c, i18n.tr(.roles_empty));
        return;
    }
    ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 6 });
    defer ui.end(c);
    if (s.review_draft) |draft| {
        const ready = idle and model.len != 0 and chat.config.endpoint.len != 0 and (!chat.config.requires_key or chat.config.key.len != 0) and std.mem.trim(u8, draft.text(), " \t\r\n").len != 0;
        controls.hint(c, i18n.fmt(c, .delegate_hint, .{model}));
        if (ui.button(c, i18n.fmt(c, .delegate_draft, .{l.chosen.items.len}), .{ .variant = .primary, .size = 12, .disabled = !ready or l.chosen.items.len == 0 }).clicked) return s.startLoad(c, chat, controller, .delegate, model, 0);
    }
    for (l.names, 0..) |name, i| {
        ui.key(c, name);
        const selected = std.mem.findScalar(usize, l.chosen.items, i);
        const row = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(6).px(9).py(7).rounded(8).bg(p.inset).border(p.divider);
        ui.text(c, name, .{ .size = 12.5, .weight = .medium, .truncate = .middle });
        const btns = ui.div(c).row().gap(4).itemsCenter();
        if (s.review_draft != null and controls.segmentItemCompact(c, p, i18n.tr(if (selected != null) .delegated_role else .delegate_role), selected != null, selected == null and l.chosen.items.len >= runtime.Delegation.limit, 5, 11.5)) {
            if (selected) |idx| {
                _ = l.chosen.orderedRemove(idx);
            } else l.chosen.append(l.arena.allocator(), i) catch s.setNotice(.load_memory, true);
            c.changed = true;
        }
        if (ui.button(c, i18n.tr(.details), .{ .variant = .ghost, .size = 11.5 }).clicked) {
            btns.end();
            row.end();
            return s.startLoad(c, chat, controller, .role_preview, name, 0);
        }
        if (can_bind_role and ui.button(c, i18n.tr(.choose), .{ .variant = .secondary, .size = 11.5 }).clicked) {
            if (controller.setRole(chat, name)) |_| {
                s.setNotice(i18n.Key.role_selected, false);
            } else |err| s.setNotice(runtime.Workflow.errorKey(err) orelse i18n.Key.role_select_failed, true);
        }
        btns.end();
        row.end();
    }
}

fn skillsTab(s: *Panel, c: *ui.Context, p: Palette, chat: *Chat, controller: *Controller) void {
    {
        const top = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(8);
        ui.text(c, i18n.fmt(c, .skill_queue, .{controller.skills.queue.items.len}), .{ .size = 12, .color = c.theme.muted });
        if (controller.skills.queue.items.len > 0 and ui.button(c, i18n.tr(.clear_queue), .{ .variant = .ghost, .size = 12 }).clicked) {
            controller.skills.clear();
        }
        top.end();
    }
    const l = s.job orelse return;
    if (l.kind == .skill_preview and l.failure == null) {
        if (ui.button(c, i18n.tr(.back_list), .{ .variant = .ghost, .size = 12 }).clicked) {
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
        if (!enabled) controls.badge(c, i18n.tr(.disabled), p.warning_bg, c.theme.text, null);
        head.end();
        ui.text(c, src.path, .{ .size = 11, .mono = true, .color = p.hint, .truncate = .middle });
        const btns = ui.div(c).row().gap(6).itemsCenter();
        if (ui.button(c, i18n.tr(.preview), .{ .variant = .ghost, .size = 11.5 }).clicked) {
            btns.end();
            card.end();
            return s.startLoad(c, chat, controller, .skill_preview, qualified, 0);
        }
        if (ui.button(c, if (enabled) i18n.tr(.disable) else i18n.tr(.enable), .{ .variant = .ghost, .size = 11.5 }).clicked) {
            controller.skills.setEnabled(src.path, !enabled) catch |err| s.setNotice(runtime.Workflow.errorKey(err) orelse i18n.Key.skill_update_failed, true);
        }
        if (enabled and ui.button(c, i18n.tr(.queue_skill), .{ .variant = .secondary, .size = 11.5 }).clicked) {
            if (controller.skills.select(qualified, null)) |_| {
                s.setNotice(i18n.Key.queued, false);
            } else |err| s.setNotice(runtime.Workflow.errorKey(err) orelse i18n.Key.queue_failed, true);
        }
        btns.end();
        card.end();
    }
    if (skill_count == 0) {
        controls.hint(c, i18n.tr(.skills_empty));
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
        controls.report(i18n.tr(runtime.Workflow.errorKey(err) orelse .mcp_failed), .{ .kind = .danger });
    }
    if (controller.mcpConnecting()) {
        controls.hint(c, i18n.tr(.mcp_connecting));
        return;
    }
    if (chat.mcp) |client| {
        if (controller.isRunning(chat) or client.connected()) {
            const box = ui.div(c).column().wFull().p(10).gap(6).rounded(9).bg(p.inset).border(p.divider);
            ui.text(c, i18n.fmt(c, .mcp_connected, .{controller.mcp_name orelse "MCP"}), .{ .size = 12.5, .weight = .semibold });
            if (!controller.isRunning(chat)) {
                const names = client.names();
                if (names.len == 0) {
                    ui.text(c, i18n.tr(.no_allowed_tools), .{ .size = 12, .color = p.hint });
                } else {
                    for (names) |name| ui.text(c, c.print("• {s}", .{name}), .{ .size = 12, .mono = true, .color = c.theme.muted });
                }
            }
            if (ui.button(c, i18n.tr(.disconnect), .{ .variant = .secondary, .size = 12, .disabled = controller.isRunning(chat) }).clicked) {
                controller.disconnectMcp(chat);
                s.setNotice(i18n.Key.disconnected, false);
            }
            box.end();
        }
    }
    const l = s.job orelse return;
    if (l.kind == .mcp_preview and l.failure == null) {
        if (ui.button(c, i18n.tr(.back_list), .{ .variant = .ghost, .size = 12 }).clicked) {
            return s.startLoad(c, chat, controller, .mcp_list, "", 0);
        }
        const cfg = l.mcp_cfg;
        controls.hint(c, if (cfg.url != null) i18n.tr(.remote_warning) else i18n.tr(.local_warning));
        const box = ui.div(c).column().wFull().p(10).gap(6).rounded(9).bg(p.inset).border(p.divider);
        ui.text(c, i18n.fmt(c, .service_name, .{ l.target, cfg.timeout }), .{ .size = 12.5, .weight = .medium });
        if (cfg.url) |url| {
            ui.text(c, i18n.fmt(c, .address, .{url}), .{ .size = 12, .mono = true, .wrap = true });
            if (cfg.token_env) |ref| ui.text(c, i18n.fmt(c, .credential_variable, .{ref}), .{ .size = 12, .mono = true, .color = c.theme.muted });
        } else {
            for (cfg.argv) |arg| ui.text(c, arg, .{ .size = 12, .mono = true, .wrap = true });
        }
        ui.text(c, i18n.fmt(c, .allowed_tools, .{cfg.tools.len}), .{ .size = 12, .color = c.theme.muted });
        const can_connect = chat.toolRoot().len != 0 and !controller.isRunning(chat) and model.len != 0;
        if (ui.button(c, i18n.tr(.connect), .{ .variant = .primary, .size = 12, .disabled = !can_connect }).clicked) {
            const token = if (cfg.token_env) |ref|
                if (environ) |env| env.get(ref) orelse "" else ""
            else
                "";
            controller.startMcpConnect(chat, l.target, cfg, token, model) catch |err| {
                s.setNotice(runtime.Workflow.errorKey(err) orelse i18n.Key.connect_failed, true);
            };
            c.frameIn(0.033);
        }
        if (chat.toolRoot().len == 0) ui.text(c, i18n.tr(.project_required), .{ .size = 11.5, .color = p.hint });
        box.end();
        return;
    }
    if (l.kind != .mcp_list) return;
    if (l.names.len == 0) {
        controls.hint(c, i18n.tr(.mcp_empty));
        return;
    }
    ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 6 });
    defer ui.end(c);
    for (l.names) |name| {
        ui.key(c, name);
        const row = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(6).px(9).py(7).rounded(8).bg(p.inset).border(p.divider);
        ui.text(c, name, .{ .size = 12.5, .weight = .medium, .truncate = .middle });
        if (ui.button(c, i18n.tr(.review_connect), .{ .variant = .secondary, .size = 11.5 }).clicked) {
            row.end();
            return s.startLoad(c, chat, controller, .mcp_preview, name, 0);
        }
        row.end();
    }
}

pub fn jobLabel(c: *ui.Context, state: @import("../core/command/manager.zig").State) []const u8 {
    return switch (state) {
        .running => i18n.tr(.running),
        .uncertain => i18n.tr(.job_unverified),
        .stopped => i18n.tr(.stopped),
        .timeout => i18n.tr(.job_timeout),
        .failure => i18n.tr(.job_monitor),
        .unknown => i18n.tr(.job_unknown),
        .exited => |code| i18n.fmt(c, .job_exit, .{code}),
        .signal => |sig| i18n.fmt(c, .job_signal, .{sig}),
        .abnormal => i18n.tr(.job_abnormal),
    };
}

pub fn showOutput(s: *Panel, c: *ui.Context, chat: *Chat, controller: *Controller, id: usize) void {
    s.startLoad(c, chat, controller, .job_output, "", id);
}

fn jobsTab(s: *Panel, c: *ui.Context, p: Palette, chat: *Chat, controller: *Controller) void {
    ui.text(c, i18n.tr(.ws_terminal_note), .{ .size = 11.5, .wrap = true, .color = p.hint });
    var enabled = controller.background;
    if (controls.toggleRow(c, p, i18n.tr(.allow_jobs), i18n.tr(.jobs_info), &enabled, controller.isRunning(chat) or chat.toolRoot().len == 0)) {
        controller.setBackground(chat, enabled) catch |err| {
            s.setNotice(runtime.Workflow.errorKey(err) orelse i18n.Key.jobs_failed, true);
        };
    }
    if (chat.toolRoot().len == 0) {
        controls.hint(c, i18n.tr(.project_required));
        return;
    }
    const manager = controller.manager orelse {
        controls.hint(c, i18n.tr(.jobs_off));
        return;
    };
    const items = manager.snapshot(c.alloc()) catch {
        controls.report(i18n.tr(.job_status_failed), .{ .kind = .danger });
        return;
    };
    if (s.job) |l| if (l.kind == .job_output and l.failure == null) {
        if (ui.button(c, i18n.tr(.hide_output), .{ .variant = .ghost, .size = 12 }).clicked) {
            s.previous = l;
            s.job = null;
            return;
        }
        const box = ui.div(c).column().wFull().maxH(200).p(9).rounded(8).bg(p.inset).border(p.divider).clip();
        defer box.end();
        _ = ui.scrollBox(c, .{ .width = .fill, .height = .{ .px = 160 } }, c.print("job-out-{d}", .{l.job_id}));
        defer ui.end(c);
        ui.text(c, c.print("#{d}", .{l.job_id}), .{ .size = 12, .weight = .medium });
        for (l.pipes, [_]i18n.Key{ .stdout_label, .stderr_label }) |bytes, key| {
            ui.text(c, i18n.tr(key), .{ .size = 11.5, .color = c.theme.muted });
            ui.text(c, bytes, .{ .mono = true, .size = 11.5, .wrap = true, .leading = 1.4 });
        }
    };
    if (items.len == 0) {
        controls.hint(c, i18n.tr(.no_jobs));
        return;
    }
    ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 6 });
    defer ui.end(c);
    for (items) |item| {
        ui.keyInt(c, item.id);
        const card = ui.div(c).column().wFull().px(9).py(7).gap(4).rounded(8).bg(p.inset).border(p.divider);
        const head = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(6);
        const state = jobLabel(c, item.state);
        ui.text(c, c.print("#{d} · {s}", .{ item.id, state }), .{ .size = 12.5, .weight = .medium, .wrap = true });
        if (item.running) controls.badge(c, i18n.tr(.running), p.success_bg, c.theme.success, null);
        head.end();
        ui.text(c, item.script, .{ .size = 11.5, .mono = true, .wrap = true, .color = p.hint });
        const btns = ui.div(c).row().gap(6).itemsCenter();
        if (ui.button(c, i18n.tr(.view_output), .{ .variant = .ghost, .size = 11.5 }).clicked) {
            btns.end();
            card.end();
            return s.showOutput(c, chat, controller, item.id);
        }
        if (item.running and ui.button(c, i18n.tr(.stop), .{ .variant = .danger, .size = 11.5 }).clicked) {
            manager.requestStop(item.id) catch {
                s.setNotice(.jobs_failed, true);
            };
            c.frameIn(0.05);
        }
        btns.end();
        card.end();
    }
}

fn changesTab(s: *Panel, c: *ui.Context, p: Palette, chat: *Chat, controller: *Controller) void {
    const kind: ?JobKind = if (s.job) |l| l.kind else null;
    {
        const tabs = controls.segmentTrack(c, p).wrapRows(3).wFull();
        defer tabs.end();
        const running = controller.isRunning(chat);
        if (controls.segmentItemCompact(c, p, i18n.tr(.ws_changes), kind == .changes_report, running or chat.project.len == 0, 7, 11.5)) return s.startLoad(c, chat, controller, .changes_report, "", 0);
        if (controller.canResume(chat) and controls.segmentItemCompact(c, p, i18n.tr(.ws_check), kind == .recovery_report, chat.project.len == 0, 7, 11.5)) return s.startLoad(c, chat, controller, .recovery_report, "", 0);
        if (controls.segmentItemCompact(c, p, i18n.tr(.ws_diffs), kind == .working_diff, chat.project.len == 0, 7, 11.5)) return s.startLoad(c, chat, controller, .working_diff, "", 0);
    }
    if (kind == .working_diff) {
        const l = s.job.?;
        if (l.target.len != 0) {
            ui.text(c, l.target, .{ .size = 12, .mono = true, .wrap = true });
            if (ui.button(c, i18n.tr(.all_diffs), .{ .variant = .ghost, .size = 12, .focusable = true }).clicked) return s.startLoad(c, chat, controller, .working_diff, "", 0);
        }
        if (l.failure != null) return;
        if (l.text.len == 0) return controls.hint(c, i18n.tr(.no_unstaged));
        ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 10 });
        defer ui.end(c);
        const output = ui.div(c).column().wFull().gap(10);
        defer output.end();
        c.node(output.index).style.selectable = true;
        return @import("workspace_diff.zig").annotated(c, p, l.text, "", s.review_draft);
    }
    _ = controls.toggleRow(c, p, i18n.tr(.track_changes), i18n.tr(.track_info), &controller.track_changes, controller.isRunning(chat) or chat.project.len == 0);
    const l = s.job orelse return;
    if (l.kind == .recovery_report and l.failure == null) {
        const sum = l.recovery_summary;
        if (!sum.resumable) {
            controls.hint(c, i18n.tr(.not_paused));
            return;
        }
        if (sum.incomplete) controls.report(i18n.tr(.writes_unknown), .{ .kind = .warning });
        ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 5 });
        defer ui.end(c);
        for (sum.checks) |item| {
            const label: []const u8 = switch (item.state) {
                .matched => i18n.tr(.matched),
                .changed => i18n.tr(.changed),
                .missing => i18n.tr(.missing_file),
                .unverifiable => i18n.tr(.unverifiable),
            };
            reportCard(c, p, item.path, label, item.state == .matched);
        }
        if (sum.writes.len == 0) ui.text(c, i18n.tr(.no_writes), .{ .size = 12, .color = p.hint });
        return;
    }
    if (l.kind != .changes_report or l.failure != null) return;
    const r = l.change_report;
    if (!r.has_task) {
        controls.hint(c, i18n.tr(.no_task));
        return;
    }
    if (r.incomplete or r.before_limited or r.now_limited) {
        controls.report(i18n.tr(.incomplete), .{ .kind = .warning });
    }
    ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 5 });
    defer ui.end(c);
    if (r.before_empty) ui.text(c, i18n.tr(.baseline_clean), .{ .size = 12, .color = p.hint });
    if (r.now_empty) ui.text(c, i18n.tr(.clean), .{ .size = 12, .color = p.hint });
    for (r.path_reports) |item| {
        const state: []const u8 = switch (item.state) {
            .matched => i18n.tr(.matched),
            .changed_after_write => i18n.tr(.changed_after_write),
            .changed_after_read => i18n.tr(.changed_after_read),
            .changed_unknown => i18n.tr(.changed_unknown),
            .deleted_unknown => i18n.tr(.deleted_unknown),
            .partial_only => i18n.tr(.partial_read),
            .unverifiable => i18n.tr(.unverifiable),
        };
        const verb = if (item.writes > 0) i18n.fmt(c, .writes, .{item.writes}) else i18n.tr(.read);
        reportCard(c, p, item.path, c.print("{s} · {s}", .{ verb, state }), item.state == .matched);
    }
    for (r.current_entries) |entry| {
        ui.text(c, i18n.fmt(c, .unknown_change, .{entry.path}), .{ .size = 12, .mono = true, .color = c.theme.muted, .wrap = true });
    }
}

fn reportCard(c: *ui.Context, p: Palette, path: []const u8, label: []const u8, matched: bool) void {
    const card = ui.div(c).column().wFull().px(11).py(10).gap(5).rounded(9).bg(c.theme.surface).border(c.theme.border);
    defer card.end();
    ui.text(c, path, .{ .size = 12, .weight = .semibold, .mono = true, .wrap = true });
    ui.text(c, label, .{ .size = 11.5, .wrap = true, .leading = 1.45, .color = if (matched) c.theme.success else p.warning });
}

pub fn browser(s: *Panel, c: *ui.Context, p: Palette, dock: *@import("browser.zig"), window: ?*@import("nanoui").Window) void {
    if (s.url_owner != s.owner) {
        s.url.clear();
        s.url_error = false;
        s.url_owner = s.owner;
    }
    const body = ui.div(c).column().sizeFull().grow().p(12).gap(10);
    defer body.end();
    const row = ui.div(c).row().wFull().itemsCenter().gap(6);
    const field = ui.div(c).row().grow().itemsCenter().h(30).gap(6).px(9).rounded(7).bg(c.theme.surface).border(p.outline);
    ui.icon(c, "globe", .{ .size = 12, .color = p.hint });
    const input = ui.textField(c, &s.url, .{ .bare = true, .width = .fill, .placeholder = i18n.tr(.ws_url), .mono = true, .size = 12 });
    field.end();
    const go = ui.button(c, i18n.tr(.ws_browser_open), .{ .size = 12, .variant = .secondary, .focusable = true, .disabled = s.url.text().len == 0 });
    row.end();
    if (input.changed) s.url_error = false;
    const url = std.mem.trim(u8, s.url.text(), " ");
    if (input.submitted or go.clicked) {
        s.url_error = false;
        dock.open(window, s.owner.?, url) catch {
            s.url_error = true;
        };
        c.changed = true;
    }
    if (ui.button(c, i18n.tr(.ws_browser_external), .{ .size = 12, .variant = .ghost, .focusable = true, .disabled = url.len == 0 }).clicked) {
        s.url_error = !@import("browser.zig").valid(url) or !@import("nanoui").shell.openUrl(url);
    }
    if (dock.page == null) ui.text(c, i18n.tr(.ws_browser_hint), .{ .size = 11.5, .wrap = true, .color = p.hint });
    if (dock.failed) controls.report(i18n.tr(.ws_page_failed), .{ .kind = .danger });
    if (s.url_error) {
        controls.notify(i18n.tr(.ws_url_failed), .danger);
        s.url_error = false;
    }
    if (dock.owner == s.owner and dock.page != null) {
        const slot = ui.div(c).column().wFull().grow().clip();
        dock.slot = slot.id();
        slot.end();
    }
}
