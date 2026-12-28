const std = @import("std");
const ui = @import("nanoui").ui;
const Profile = @import("../config.zig").Profile;
const Catalog = @import("../config.zig").Catalog;
const Chat = @import("../core/chat.zig");
const Palette = @import("theme.zig").Palette;
const controls = @import("controls.zig");
const Settings = @This();

pub const Page = enum { appearance, endpoint, security, data, about };
const labels = [_][]const u8{ "偏好与外观", "模型与端点", "工具与安全", "工作区与数据", "关于 Tanit" };
const icons = [_][]const u8{ "sun.max", "cpu", "lock", "folder", "info.circle" };
const NavGroup = struct { title: []const u8, pages: []const Page };
const nav_groups = [_]NavGroup{
    .{ .title = "常规", .pages = &.{ .appearance, .endpoint } },
    .{ .title = "安全与数据", .pages = &.{ .security, .data } },
    .{ .title = "信息", .pages = &.{.about} },
};

catalog: Catalog,
edited: ?usize = 0,
bearer: bool = false,
tools: bool = false,
include_usage: bool = false,
context_kib: u16 = @import("../core/context.zig").default_kib,
path: []const u8,
visible: bool = false,
page: Page = .endpoint,
search: ui.TextBuffer = .{},
url: ui.TextBuffer = .{},
model: ui.TextBuffer = .{},
key: ui.TextBuffer = .{},
discovery: ?*@import("../core/discovery.zig") = null,
offset: usize = 0,
notice: []const u8 = "",
failed: bool = false,
probe: ?struct { profile: Profile, chat: Chat } = null,
follow: bool = true,
from_env: bool = false,
saving: ?struct { catalog: Catalog, io: std.Io, task: std.Io.Future(anyerror!void) } = null,
saved: std.Io.Event = .unset,

fn write(p: Catalog, a: std.mem.Allocator, io: std.Io, path: []const u8, done: *std.Io.Event) anyerror!void {
    defer done.set(io);
    try p.save(a, io, path);
}

pub fn deinit(s: *Settings, a: std.mem.Allocator) void {
    if (s.discovery) |d| d.destroy();
    s.releaseProbe(a);
    if (s.saving) |*save| {
        save.task.await(save.io) catch |err| std.log.err("Settings write failed: {t}", .{err});
        save.catalog.deinit(a);
    }
    s.catalog.deinit(a);
    s.url.deinit();
    s.model.deinit();
    s.key.deinit();
    s.search.deinit();
}

fn releaseProbe(s: *Settings, a: std.mem.Allocator) void {
    if (s.probe) |*p| {
        p.chat.deinit();
        p.profile.deinit(a);
        s.probe = null;
    }
}

pub fn show(s: *Settings, page: Page) void {
    s.page = page;
    s.visible = true;
    s.search.clear();
    s.selectProfile(0, s.catalog.active);
}

pub fn selectProfile(s: *Settings, index: usize, p: Profile) void {
    if (s.discovery) |d| d.cancel();
    s.edited = index;
    s.url.set(p.endpoint);
    s.model.set(p.model);
    s.key.set(p.key);
    s.bearer = p.bearer;
    s.tools = p.tools;
    s.context_kib = p.context_kib;
    s.include_usage = p.include_usage;
    s.notice = "";
}

fn result(s: *Settings, failed: bool, message: []const u8) void {
    s.failed = failed;
    s.notice = message;
}

fn failure(s: *Settings, err: anyerror) void {
    s.result(true, switch (err) {
        error.MissingEndpoint => "请输入完整的端点地址。",
        error.InvalidConfig => "请检查端点地址、模型名称和密钥格式。",
        error.InsecureEndpoint => "远程端点必须使用 HTTPS。",
        error.QueryNotAllowed => "请移除地址中的查询参数，密钥应单独填写。",
        error.MissingModel => "请输入默认模型名称。",
        error.MissingKey => "请填写本次运行使用的 API 密钥，或明确选择无认证。",
        error.DuplicateProfile => "此端点和模型已保存，请选择已有配置。",
        error.Canceled => "已取消测试。",
        error.Busy => "请先等待其他对话生成完毕或停止生成。",
        error.OutOfMemory => "系统内存不足。",
        else => "测试失败，请检查网络、证书和流式响应格式。",
    });
}

pub fn poll(s: *Settings, app: anytype, c: *ui.Context) void {
    const a = app.allocator;
    if (s.discovery) |d| {
        if (!d.done.isSet()) {
            c.frameIn(0.033);
        } else if (d.stop.isSet() or d.failure != null) {
            if (!d.stop.isSet()) s.result(true, switch (d.failure.?) {
                error.AuthenticationFailed => "认证失败，请检查密钥及模型权限。",
                error.NoModels => "未找到模型，请手动输入模型 ID。",
                else => "无法获取模型列表，请检查地址和网络，或手动输入模型 ID。",
            });
            d.destroy();
            s.discovery = null;
        }
    }
    if (s.saving) |*save| {
        c.frameIn(0.033);
        if (!s.saved.isSet()) return;
        defer s.saving = null;
        save.task.await(save.io) catch {
            save.catalog.deinit(a);
            s.result(true, "无法写入本地设置，请检查用户目录权限。");
            return;
        };
        s.apply(app, save.catalog);
    }
    const p = if (s.probe) |*p| p else return;
    c.frameIn(0.033);
    p.chat.poll() catch |err| {
        p.chat.cancel();
        s.failure(err);
        return;
    };
    if (p.chat.job != null) return;
    defer s.releaseProbe(a);
    if (p.chat.failure) |err| {
        switch (p.chat.http_status) {
            401, 403 => s.result(true, "认证失败，请检查密钥及模型权限。"),
            404 => s.result(true, "找不到端点或模型（HTTP 404）。"),
            429 => s.result(true, "请求受限，请检查配额（HTTP 429）。"),
            else => if (err == error.HttpStatus) s.result(true, "服务器拒绝请求，请检查端点和模型。") else s.failure(err),
        }
    } else s.result(false, "连接成功，已收到模型的流式回答。");
}

fn submit(s: *Settings, app: anytype, test_only: bool) !void {
    const a = app.allocator;
    const io = app.threads.items[0].chat.io;
    var p = try Profile.init(a, std.mem.trim(u8, s.url.text(), " \t"), std.mem.trim(u8, s.model.text(), " \t"), if (s.bearer) std.mem.trim(u8, s.key.text(), " \t") else "");
    var owned = true;
    errdefer if (owned) p.deinit(a);
    p.bearer = s.bearer;
    p.tools = s.tools;
    p.context_kib = s.context_kib;
    p.include_usage = s.include_usage;
    try p.check();
    if (test_only) {
        var chat: Chat = .{ .allocator = a, .io = io, .config = p.provider() };
        errdefer chat.deinit();
        try chat.send(p.model, "请只回复：你好");
        s.probe = .{ .profile = p, .chat = chat };
        s.notice = "";
        return;
    }
    // A running request borrows its endpoint and key until it is joined.
    for (app.threads.items) |t| if (t.chat.job != null) return error.Busy;
    s.saved.reset();
    var next = try s.catalog.replacing(a, p, s.edited);
    owned = false;
    errdefer next.deinit(a);
    s.saving = .{ .catalog = next, .io = io, .task = try io.concurrent(write, .{ next, a, io, s.path, &s.saved }) };
}

fn apply(s: *Settings, app: anytype, next: Catalog) void {
    const p = next.active;
    for (app.threads.items) |t| {
        t.chat.config = p.provider();
        if (t.chat.failure == null) continue;
        switch (t.chat.failure.?) {
            error.EndpointChanged, error.QueryNotAllowed, error.MissingKey, error.MissingEndpoint, error.MissingModel, error.InvalidConfig, error.InsecureEndpoint => t.chat.failure = null,
            else => {},
        }
    }
    s.catalog.deinit(app.allocator);
    s.catalog = next;
    s.edited = 0;
    app.composer.model.set(p.model);
    s.result(false, "已保存端点和默认模型。密钥仅在本次运行有效。");
}

fn close(s: *Settings, c: *ui.Context) void {
    if (s.probe) |*p| p.chat.cancel();
    if (s.discovery) |d| d.cancel();
    s.visible = false;
    s.key.clear();
    c.changed = true;
}

fn backButton(s: *Settings, c: *ui.Context, p: Palette) bool {
    const disabled = s.saving != null;
    const btn = ui.div(c).row().control().itemsCenter().gap(6).h(30).px(8).rounded(8).opacity(if (disabled) 0.45 else 1);
    defer btn.end();
    c.addA11y(btn.index, .button, "返回对话", "", false, !disabled);
    const it = c.interact(btn.index, .{ .focusable = !disabled });
    if (!disabled and (it.hovered or it.focus_visible)) _ = btn.bg(p.hover);
    ui.icon(c, "chevron.left", .{ .size = 12, .weight = .semibold, .color = if (it.hovered) c.theme.text else c.theme.muted });
    ui.text(c, "返回对话", .{ .size = 13, .weight = .medium, .color = if (it.hovered) c.theme.text else c.theme.muted });
    return (!disabled and it.clicked) or (!disabled and c.shortcut(.{ .key = ui.Shortcut.escape }));
}

fn infoRow(c: *ui.Context, title: []const u8, desc: []const u8, tag: ?struct { text: []const u8, bg: ui.Color, fg: ui.Color, border: ?ui.Color = null }) void {
    const row = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(16).py(12);
    defer row.end();
    const info = ui.div(c).column().grow().gap(3);
    ui.text(c, title, .{ .size = 13.5, .weight = .medium, .color = c.theme.text });
    if (desc.len > 0) ui.text(c, desc, .{ .size = 12, .color = c.theme.muted, .wrap = true, .leading = 1.45 });
    info.end();
    if (tag) |t| controls.badge(c, t.text, t.bg, t.fg, t.border);
}

fn kvRow(c: *ui.Context, title: []const u8, value: []const u8, mono: bool) void {
    const row = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(16).py(11);
    defer row.end();
    ui.text(c, title, .{ .size = 13, .weight = .medium, .color = c.theme.text });
    ui.text(c, value, .{ .size = 12.5, .mono = mono, .color = c.theme.muted });
}

fn discover(s: *Settings, app: anytype) void {
    s.notice = "";
    if (s.discovery) |d| {
        d.cancel();
        return;
    }
    s.offset = 0;
    s.discovery = @import("../core/discovery.zig").start(app.allocator, app.threads.items[0].chat.io, .{
        .endpoint = std.mem.trim(u8, s.url.text(), " \t"),
        .key = if (s.bearer) std.mem.trim(u8, s.key.text(), " \t") else "",
        .requires_key = s.bearer,
    }) catch |err| {
        if (err == error.NonstandardPath) return s.result(true, "此地址不支持自动发现，请手动输入模型 ID。");
        return s.failure(err);
    };
}

fn endpoint(s: *Settings, c: *ui.Context, p: Palette, app: anytype) void {
    if (s.saving != null) {
        controls.banner(c, p, "正在保存配置…", .neutral);
        return;
    }
    const running = s.probe != null;

    {
        const sec = ui.div(c).column().wFull().gap(8);
        defer sec.end();
        controls.sectionHead(c, p, "供应商配置");
        @import("providers.zig").view(c, s, p);
    }

    {
        const sec = ui.div(c).column().wFull().gap(8);
        defer sec.end();
        controls.sectionHead(c, p, "连接参数");

        const url_group = ui.div(c).column().wFull().gap(4);
        const url_head = ui.div(c).row().wFull().wrapRows(2).itemsCenter().justifyBetween().gap(8);
        ui.text(c, "端点地址", .{ .size = 13, .weight = .medium });
        ui.text(c, "OpenAI 兼容 Chat Completions URL · 仅回环允许 HTTP", .{ .size = 11.5, .color = p.hint });
        url_head.end();
        const url = ui.textField(c, &s.url, .{
            .label = "端点地址",
            .placeholder = "https://example.com/v1/chat/completions",
            .width = .fill,
            .mono = true,
            .size = 13,
            .select_all_on_focus = true,
        });
        url_group.end();
        if (url.changed) {
            s.key.clear();
            s.include_usage = false;
        }

        const model_group = ui.div(c).column().wFull().gap(4);
        const model_head = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(8);
        ui.text(c, "默认模型", .{ .size = 13, .weight = .medium });
        const discover_label = if (s.discovery) |d| (if (d.done.isSet()) "收起列表" else "取消发现") else "发现模型";
        if (ui.button(c, discover_label, .{ .variant = .secondary, .size = 12, .disabled = running, .focusable = true }).clicked) {
            s.discover(app);
            c.frameIn(0.033);
        }
        model_head.end();
        const model = ui.textField(c, &s.model, .{
            .placeholder = "输入模型 ID",
            .width = .fill,
            .mono = true,
            .size = 13,
            .select_all_on_focus = true,
        });
        model_group.end();
        if (model.changed or url.changed) s.tools = false;

        if (s.discovery) |d| {
            if (!d.done.isSet()) {
                controls.banner(c, p, "正在获取可用模型列表…", .neutral);
            } else if (!d.stop.isSet() and d.failure == null) {
                const box = ui.div(c).column().wFull().p(10).gap(8).rounded(9).bg(p.inset).border(c.theme.border);
                defer box.end();
                const end = @min(s.offset + 8, d.models.len);
                const bar = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(8);
                ui.text(c, c.print("已发现 {d} 个模型 · 点击填入", .{d.models.len}), .{ .size = 12, .color = c.theme.muted });
                const pager = ui.div(c).row().itemsCenter().gap(6);
                if (s.offset > 0 and ui.button(c, "上一页", .{ .variant = .ghost, .size = 12 }).clicked) s.offset -= 8;
                if (end < d.models.len and ui.button(c, "下一页", .{ .variant = .ghost, .size = 12 }).clicked) s.offset = end;
                pager.end();
                bar.end();
                const list = ui.div(c).row().wFull().wrapRows(6).gap(6);
                defer list.end();
                for (d.models[s.offset..end], s.offset..) |entry, i| {
                    ui.keyInt(c, i);
                    const matched = std.mem.eql(u8, s.model.text(), entry.id);
                    if (ui.button(c, entry.id, .{ .size = 12, .variant = if (matched) .primary else .secondary, .disabled = running }).clicked) {
                        if (!matched) s.tools = false;
                        s.model.set(entry.id);
                        s.notice = "";
                        d.cancel();
                    }
                }
            }
        }

        const previous = s.bearer;
        {
            const auth_row = ui.div(c).row().wFull().wrapRows(8).itemsCenter().justifyBetween().gap(12).pt(2);
            defer auth_row.end();
            const auth_info = ui.div(c).column().grow().minW(180).gap(2);
            ui.text(c, "鉴权方式", .{ .size = 13, .weight = .medium });
            ui.text(c, "修改地址会清空密钥，密钥仅驻留本次运行内存。", .{ .size = 11.5, .color = c.theme.muted, .wrap = true });
            auth_info.end();
            const seg = controls.segmentTrack(c, p);
            defer seg.end();
            if (controls.segmentItem(c, p, "无认证", !s.bearer, running)) s.bearer = false;
            if (controls.segmentItem(c, p, "API 密钥", s.bearer, running)) s.bearer = true;
        }
        if (previous != s.bearer) s.key.clear();
        const key_changed = s.bearer and ui.textField(c, &s.key, .{
            .password = true,
            .placeholder = "仅本次运行使用",
            .width = .fill,
            .mono = true,
            .size = 13,
            .select_all_on_focus = true,
        }).changed;

        const changed = previous != s.bearer or key_changed;
        if (url.changed or model.changed or changed) {
            s.notice = "";
            if (url.changed or changed) if (s.discovery) |d| d.cancel();
            if (s.probe) |*probe| probe.chat.cancel();
        }
    }

    {
        const sec = ui.div(c).column().wFull().gap(0);
        defer sec.end();
        controls.sectionHead(c, p, "能力与上下文");
        _ = controls.toggleRow(c, p, "模型支持工具调用", "声明模型具备函数调用能力，具体操作仍需逐次审批。", &s.tools, running);
        controls.divider(c, p);
        const usage_changed = controls.toggleRow(c, p, "请求 Token 用量", "向兼容端点请求流式用量，并在发送详情中展示。", &s.include_usage, running);
        if (usage_changed) {
            s.notice = "";
            if (s.probe) |*probe| probe.chat.cancel();
        }
        controls.divider(c, p);
        const limits = ui.div(c).row().wFull().wrapRows(8).itemsCenter().justifyBetween().gap(12).py(9);
        defer limits.end();
        const info = ui.div(c).column().grow().minW(180).gap(2);
        ui.text(c, "消息发送上限", .{ .size = 13.5, .weight = .medium });
        ui.text(c, "按编码字节预算裁剪，超限时仅省略最早的完整轮次。", .{ .size = 12, .color = c.theme.muted, .wrap = true });
        info.end();
        const seg = controls.segmentTrack(c, p);
        defer seg.end();
        for (@import("../core/context.zig").choices) |kib| {
            if (controls.segmentItem(c, p, c.print("{d} KiB", .{kib}), s.context_kib == kib, running)) {
                s.context_kib = kib;
                s.notice = "";
            }
        }
    }

    if (s.from_env) controls.banner(c, p, "启动时环境变量优先于已保存的配置。", .neutral);
    if (s.notice.len > 0) controls.banner(c, p, s.notice, if (s.failed) .danger else .success);
}

fn endpointFooter(s: *Settings, c: *ui.Context, p: Palette, app: anytype, narrow: bool) void {
    const running = s.probe != null;
    const busy = s.saving != null;
    controls.divider(c, p);
    const foot = ui.div(c).row().wFull().itemsCenter().justifyBetween().px(if (narrow) 16 else 24).py(11).gap(12).bg(c.theme.surface);
    defer foot.end();
    if (!narrow) {
        const note = ui.div(c).row().grow().itemsCenter().clip();
        ui.text(c, "测试连接将发送一条独立请求（可能计费）；已有对话仍沿用原端点。", .{ .size = 11.5, .color = p.hint, .truncate = .ellipsis });
        note.end();
    } else {
        ui.div(c).grow().end();
    }
    const actions = ui.div(c).row().itemsCenter().gap(8);
    defer actions.end();
    if (ui.button(c, if (running) "取消测试" else "测试连接", .{ .variant = .secondary, .size = 13, .disabled = busy, .focusable = true }).clicked) {
        if (s.probe) |*probe| probe.chat.cancel() else s.submit(app, true) catch |err| s.failure(err);
        c.frameIn(0.033);
    }
    if (ui.button(c, "保存配置", .{ .variant = .primary, .size = 13, .disabled = running or busy, .focusable = true }).clicked) {
        s.submit(app, false) catch |err| s.failure(err);
        c.frameIn(0.033);
    }
}

fn navigation(s: *Settings, c: *ui.Context, p: Palette) bool {
    const mac = @import("builtin").os.tag == .macos;
    if (mac) ui.div(c).wFull().h(28).windowDrag().end();
    if (s.backButton(c, p)) {
        s.close(c);
        return true;
    }
    {
        const box = ui.div(c).row().itemsCenter().wFull().gap(7).px(9).h(30).rounded(8).bg(p.hover);
        defer box.end();
        ui.icon(c, "magnifyingglass", .{ .size = 12, .color = p.hint });
        _ = ui.textField(c, &s.search, .{ .bare = true, .size = 12.5, .width = .fill, .placeholder = "搜索设置" });
    }
    ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 12, .padding = .xy(0, 2) });
    var found = false;
    for (nav_groups) |group| {
        var any = false;
        for (group.pages) |page| {
            if (std.ascii.findIgnoreCase(labels[@backingInt(page)], s.search.text()) != null) {
                any = true;
                break;
            }
        }
        if (!any) continue;
        const sec = ui.div(c).column().wFull().gap(2);
        defer sec.end();
        const head = ui.div(c).row().wFull().px(8).pb(3);
        ui.text(c, group.title, .{ .size = 11, .weight = .semibold, .color = p.hint });
        head.end();
        for (group.pages) |page| {
            const idx = @backingInt(page);
            const label = labels[idx];
            if (std.ascii.findIgnoreCase(label, s.search.text()) == null) continue;
            found = true;
            const active = s.page == page;
            ui.keyInt(c, idx);
            const row = ui.div(c).row().wFull().itemsCenter().px(9).h(32).gap(8).control().rounded(8);
            defer row.end();
            const it = c.interact(row.index, .{ .focusable = true });
            c.addA11y(row.index, .button, label, "", active, true);
            if (active) {
                _ = row.bg(p.active).shadow(.{ .color = c.theme.shadow.alpha(0.75), .blur = 3, .y = 1 });
            } else if (it.hovered or it.focus_visible) {
                _ = row.bg(p.hover);
            }
            if (it.clicked) {
                s.page = page;
                c.changed = true;
            }
            ui.icon(c, icons[idx], .{ .size = 14, .color = if (active or it.hovered) c.theme.text else c.theme.muted });
            ui.text(c, label, .{
                .size = 13,
                .weight = if (active) .semibold else .regular,
                .color = if (active or it.hovered) c.theme.text else c.theme.muted,
            });
        }
    }
    if (!found) {
        const empty = ui.div(c).row().wFull().px(9).py(6);
        ui.text(c, "没有匹配的设置", .{ .size = 12, .color = p.hint });
        empty.end();
    }
    ui.end(c);
    controls.divider(c, p);
    const foot = ui.div(c).row().wFull().itemsCenter().gap(7).px(8).pt(6).pb(2);
    defer foot.end();
    const configured = s.catalog.active.endpoint.len != 0;
    ui.div(c).size(6, 6).roundedFull().bg(if (configured) c.theme.success else p.hint.alpha(0.5)).end();
    ui.text(c, if (configured) "本地端点已就绪" else "尚未配置模型端点", .{ .size = 12, .color = c.theme.muted, .truncate = .ellipsis });
    return false;
}

pub fn view(s: *Settings, c: *ui.Context, app: anytype) void {
    const p: Palette = app.palette;
    const narrow = c.size.w < 760;
    const mac = @import("builtin").os.tag == .macos;
    const root = ui.div(c).column().sizeFull().bg(c.theme.background).p(8).gap(8);
    defer root.end();

    if (narrow) {
        const top = ui.div(c).row().wFull().h(36).itemsCenter().pl(if (mac) 72 else 4).pr(if (mac) 4 else 136).gap(8).windowDrag();
        defer top.end();
        if (s.backButton(c, p)) {
            s.close(c);
            return;
        }
        ui.div(c).grow().end();
        ui.text(c, "设置", .{ .size = 13, .weight = .semibold, .color = c.theme.muted });
    }

    const body = ui.div(c).row().sizeFull().grow().gap(8);
    defer body.end();

    if (!narrow) {
        const nav = ui.div(c).column().w(220).hFull().px(4).py(4).gap(10);
        defer nav.end();
        if (s.navigation(c, p)) return;
    }

    const paper = ui.div(c).column().sizeFull().grow().rounded(12).border(c.theme.border).bg(c.theme.surface).clip();
    defer paper.end();

    {
        const header = ui.div(c).row().wFull().h(46).px(if (narrow) 16 else 24).pr(if (mac or narrow) (if (narrow) 16 else 24) else 144).itemsCenter().justifyBetween().windowDrag();
        defer header.end();
        ui.text(c, labels[@backingInt(s.page)], .{ .size = 15, .weight = .semibold });
        if (!narrow and mac) ui.text(c, "Esc 返回对话", .{ .size = 11.5, .color = p.hint });
    }
    controls.divider(c, p);

    if (narrow) {
        const tabs = ui.div(c).row().wFull().wrapRows(4).gap(4).px(16).py(8).bg(c.theme.surface);
        for (labels, 0..) |label, i| {
            const page: Page = @fromBackingInt(@intCast(i));
            const active = s.page == page;
            if (ui.button(c, label, .{ .variant = if (active) .secondary else .ghost, .size = 12 }).clicked) s.page = page;
        }
        tabs.end();
        controls.divider(c, p);
    }

    const stage = ui.div(c).column().sizeFull().grow().itemsCenter();
    const width = @max(240, @min(700, c.size.w - @as(f32, if (narrow) 40 else 292)));
    ui.scroll(c, .{ .width = .{ .px = width }, .height = .fill, .grow = 1, .gap = 14, .padding = .xy(0, 14) });
    ui.keyInt(c, @backingInt(s.page));
    const content = ui.div(c).column().wFull().gap(14);
    switch (s.page) {
        .endpoint => s.endpoint(c, p, app),
        .appearance => {
            {
                const sec = ui.div(c).column().wFull().gap(0);
                defer sec.end();
                controls.sectionHead(c, p, "外观");
                {
                    const row = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(16).py(12);
                    defer row.end();
                    const info = ui.div(c).column().grow().gap(3);
                    ui.text(c, "主题模式", .{ .size = 13.5, .weight = .medium });
                    ui.text(c, "浅色采用冷白月光石纸面，深色采用黑曜石底壳。", .{ .size = 12, .color = c.theme.muted, .wrap = true });
                    info.end();
                    const seg = controls.segmentTrack(c, p);
                    defer seg.end();
                    if (controls.segmentItem(c, p, "浅色", !c.theme.dark, false)) app.appearance = false;
                    if (controls.segmentItem(c, p, "深色", c.theme.dark, false)) app.appearance = true;
                }
                controls.divider(c, p);
                infoRow(c, "发送快捷键", "回车发送消息，Shift + 回车插入换行。", .{ .text = "Enter / Shift+Enter", .bg = p.inset, .fg = c.theme.muted, .border = c.theme.border });
            }
            {
                const sec = ui.div(c).column().wFull().gap(0);
                defer sec.end();
                controls.sectionHead(c, p, "阅读体验");
                _ = controls.toggleRow(c, p, "流式输出自动跟随底部", "向上滚动浏览历史时自动暂停，回到底部或按 ⌘⇧J 恢复跟随。", &s.follow, false);
            }
            if (app.store == null) {
                controls.banner(c, p, app.storage_warning, .warning);
            } else {
                controls.banner(c, p, "外观和阅读偏好随本地会话自动保存。", .neutral);
            }
        },
        .security => {
            {
                const sec = ui.div(c).column().wFull().gap(0);
                defer sec.end();
                controls.sectionHead(c, p, "工具审批边界");
                infoRow(c, "文件读写与搜索", "在项目对话中，每次读取、精确修改、创建文件或项目搜索均需单独确认。仅支持不超过 64 KiB 的 UTF-8 文本，修改前须先读取，新建不会覆盖已有文件。", .{ .text = "逐次确认", .bg = p.inset, .fg = c.theme.muted, .border = c.theme.border });
                controls.divider(c, p);
                infoRow(c, "项目命令执行", "命令以当前用户权限直接运行，不是沙箱。执行前请核对命令、工作目录与接收端点。限时 60 秒，标准输出和错误输出各限 64 KiB；停止不会撤销已发生的修改。", .{ .text = "非沙箱", .bg = p.warning_bg, .fg = p.warning });
            }
            {
                const sec = ui.div(c).column().wFull().gap(0);
                defer sec.end();
                controls.sectionHead(c, p, "凭据隔离");
                infoRow(c, "API 密钥仅存内存", "密钥仅从启动环境变量或本次运行输入读取，不写入设置文件或会话记录。切换服务前请确认目标端点可信。", .{ .text = "不落盘", .bg = p.success_bg, .fg = c.theme.success });
            }
        },
        .data => {
            if (app.store == null) controls.banner(c, p, app.storage_warning, .warning);
            {
                const sec = ui.div(c).column().wFull().gap(0);
                defer sec.end();
                controls.sectionHead(c, p, "对话数据");
                infoRow(c, "本地会话快照（sessions.json）", "消息和草稿以明文保存在设置目录的 sessions.json 中（上限 32 MiB）。删除对话会移除对应记录；切换端点后，已有对话只能发往原端点。", .{ .text = "明文存储", .bg = p.inset, .fg = c.theme.muted, .border = c.theme.border });
            }
            {
                const sec = ui.div(c).column().wFull().gap(10);
                defer sec.end();
                controls.sectionHead(c, p, "本地设置文件");
                const path_card = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(10).px(12).py(10).rounded(9).bg(p.inset).border(c.theme.border);
                defer path_card.end();
                const path_wrap = ui.div(c).column().grow();
                c.node(path_wrap.index).style.selectable = true;
                ui.text(c, if (s.path.len == 0) "未找到用户配置目录。" else s.path, .{ .size = 12, .mono = s.path.len > 0, .color = c.theme.muted, .wrap = true });
                path_wrap.end();
                if (s.path.len > 0 and ui.button(c, "复制路径", .{ .variant = .ghost, .size = 12, .focusable = true }).clicked) {
                    c.clipboard.write(c.clipboard.ctx, s.path);
                }
            }
        },
        .about => {
            const hero = ui.div(c).row().wFull().itemsCenter().gap(16).pb(4);
            controls.logo(c, 52);
            const meta = ui.div(c).column().gap(4);
            ui.text(c, "Tanit", .{ .size = 20, .weight = .semibold });
            ui.text(c, "原生桌面 Agent 工作台 · 本地优先 · MIT 许可证", .{ .size = 13, .color = c.theme.muted });
            meta.end();
            hero.end();
            {
                const sec = ui.div(c).column().wFull().gap(0);
                defer sec.end();
                controls.sectionHead(c, p, "运行基线");
                kvRow(c, "工具链", "Zig " ++ @import("builtin").zig_version_string, true);
                controls.divider(c, p);
                kvRow(c, "界面框架", "NanoUI 0.16.3（原生绘制）", false);
                controls.divider(c, p);
                kvRow(c, "目标平台", "macOS / Windows", false);
            }
        },
    }
    content.end();
    ui.end(c);
    stage.end();

    if (s.page == .endpoint) s.endpointFooter(c, p, app, narrow);
}
