const std = @import("std");
const ui = @import("nanoui").ui;
const Profile = @import("../config.zig").Profile;
const Catalog = @import("../config.zig").Catalog;
const Chat = @import("../core/chat.zig");
const Settings = @This();

pub const Page = enum { appearance, endpoint, security, data, about };
const labels = [_][]const u8{ "偏好与外观", "模型与端点", "工具与安全", "工作区与数据", "关于 Tanit" };
const icons = [_][]const u8{ "sun.max", "cpu", "lock", "folder", "info.circle" };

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

fn hint(c: *ui.Context, text: []const u8) void {
    ui.text(c, text, .{ .size = 13, .color = c.theme.muted, .wrap = true, .leading = 1.35 });
}

fn heading(c: *ui.Context, title: []const u8) void {
    ui.div(c).wFull().h(1).bg(c.theme.border).end();
    ui.text(c, title, .{ .size = 15, .weight = .semibold });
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

fn endpoint(s: *Settings, c: *ui.Context, app: anytype) void {
    heading(c, "供应商配置");
    if (s.saving != null) return hint(c, "正在保存配置…");
    @import("providers.zig").view(c, s);
    hint(c, "填写 OpenAI 兼容的 Chat Completions 完整地址。仅本机回环地址允许 HTTP。");
    const url = ui.textField(c, &s.url, .{ .label = "端点地址", .placeholder = "https://example.com/v1/chat/completions", .width = .fill, .select_all_on_focus = true });
    if (url.changed) s.key.clear();
    if (url.changed) s.include_usage = false;
    ui.text(c, "默认模型", .{ .weight = .medium });
    const model = ui.textField(c, &s.model, .{ .placeholder = "输入模型 ID", .width = .fill, .select_all_on_focus = true });
    if (model.changed or url.changed) s.tools = false;
    const auth = ui.div(c).row().wFull().wrapRows(4).itemsCenter().gap(6);
    const previous = s.bearer;
    for ([_][]const u8{ "无认证", "API 密钥" }, 0..) |label, i| {
        if (ui.button(c, label, .{ .variant = if (s.bearer == (i == 1)) .primary else .secondary }).clicked) s.bearer = i == 1;
    }
    _ = ui.toggle(c, "模型支持工具调用", &s.tools);
    const previous_usage = s.include_usage;
    _ = ui.toggle(c, "请求 Token 用量", &s.include_usage);
    auth.end();
    {
        const limits = ui.div(c).row().wFull().wrapRows(4).itemsCenter().gap(6);
        defer limits.end();
        ui.text(c, "消息发送上限", .{ .size = 13, .color = c.theme.muted });
        for (@import("../core/context.zig").choices) |kib| {
            if (ui.button(c, c.print("{d} KiB", .{kib}), .{ .size = 12, .variant = if (s.context_kib == kib) .primary else .secondary, .focusable = true }).clicked) {
                s.context_kib = kib;
                s.notice = "";
            }
        }
    }
    if (previous != s.bearer) s.key.clear();
    const key_changed = s.bearer and ui.textField(c, &s.key, .{ .password = true, .placeholder = "仅本次运行使用", .width = .fill, .select_all_on_focus = true }).changed;
    const changed = previous != s.bearer or key_changed;
    if (url.changed or model.changed or changed or previous_usage != s.include_usage) {
        s.notice = "";
        if (url.changed or changed) if (s.discovery) |d| d.cancel();
        if (s.probe) |*p| p.chat.cancel();
    }
    hint(c, "修改地址会清空密钥。测试会向该端点发送一条独立请求，可能产生费用。保存后，新对话使用此端点；已有对话只能发往原端点。");
    if (s.from_env) hint(c, "启动时环境变量优先于已保存的配置。");
    const running = s.probe != null;
    {
        const actions = ui.div(c).row().wFull().wrapRows(6).itemsCenter().gap(10);
        defer actions.end();
        const label = if (s.discovery) |d| (if (d.done.isSet()) "收起列表" else "取消发现") else "发现模型";
        if (ui.button(c, label, .{ .disabled = running, .focusable = true }).clicked) {
            s.discover(app);
            c.frameIn(0.033);
        }
        if (ui.button(c, if (running) "取消测试" else "测试连接", .{ .focusable = true }).clicked) {
            if (s.probe) |*p| p.chat.cancel() else s.submit(app, true) catch |err| s.failure(err);
            c.frameIn(0.033);
        }
        if (ui.button(c, "保存配置", .{ .variant = .primary, .disabled = running, .focusable = true }).clicked) {
            s.submit(app, false) catch |err| s.failure(err);
            c.frameIn(0.033);
        }
    }
    if (s.notice.len > 0) ui.text(c, s.notice, .{ .wrap = true, .color = if (s.failed) c.theme.danger else c.theme.success });
    if (s.discovery) |d| {
        if (!d.done.isSet() or d.stop.isSet() or d.failure != null) return;
        const end = @min(s.offset + 8, d.models.len);
        const list = ui.div(c).row().wFull().wrapRows(6).gap(6);
        defer list.end();
        for (d.models[s.offset..end], s.offset..) |entry, i| {
            ui.keyInt(c, i);
            if (ui.button(c, entry.id, .{ .disabled = running }).clicked) {
                if (!std.mem.eql(u8, s.model.text(), entry.id)) s.tools = false;
                s.model.set(entry.id);
                s.notice = "";
                d.cancel();
            }
        }
        if (s.offset > 0 and ui.button(c, "上一页", .{}).clicked) s.offset -= 8;
        if (end < d.models.len and ui.button(c, "下一页", .{}).clicked) s.offset = end;
    }
}

fn navigation(s: *Settings, c: *ui.Context) void {
    _ = ui.textField(c, &s.search, .{ .placeholder = "搜索设置", .width = .fill });
    var found = false;
    for (labels, 0..) |label, i| {
        if (std.ascii.findIgnoreCase(label, s.search.text()) == null) continue;
        found = true;
        const page: Page = @fromBackingInt(@intCast(i));
        ui.keyInt(c, i);
        const row = ui.div(c).row().wFull().itemsCenter().px(12).h(38).gap(10).control().rounded(9);
        defer row.end();
        const it = c.interact(row.index, .{ .focusable = true });
        c.addA11y(row.index, .button, label, "", s.page == page, true);
        if (s.page == page or it.hovered) _ = row.bg(c.theme.surface);
        if (it.clicked) {
            s.page = page;
            c.changed = true;
        }
        ui.icon(c, icons[i], .{ .size = 15, .color = c.theme.muted });
        ui.text(c, label, .{ .weight = if (s.page == page) .semibold else .regular });
    }
    if (!found) hint(c, "没有匹配的设置");
}

pub fn view(s: *Settings, c: *ui.Context, app: anytype) void {
    const narrow = c.size.w < 760;
    const root = ui.div(c).column().sizeFull().bg(c.theme.background).p(8);
    defer root.end();
    {
        const top = ui.div(c).row().wFull().h(44).itemsCenter().pl(if (@import("builtin").os.tag == .macos) 74 else 8).windowDrag();
        defer top.end();
        if (ui.button(c, "返回对话", .{ .variant = .ghost, .icon = "chevron.left", .focusable = true, .disabled = s.saving != null }).clicked or (s.saving == null and c.shortcut(.{ .key = ui.Shortcut.escape }))) {
            if (s.probe) |*p| p.chat.cancel();
            if (s.discovery) |d| d.cancel();
            s.visible = false;
            s.key.clear();
            c.changed = true;
            return;
        }
    }
    const body = ui.div(c).row().sizeFull().grow();
    defer body.end();
    if (!narrow) {
        const nav = ui.div(c).column().w(220).hFull().p(12).gap(8);
        defer nav.end();
        s.navigation(c);
    }
    const paper = ui.div(c).column().sizeFull().grow().itemsCenter().rounded(12).border(c.theme.border).bg(c.theme.surface).clip();
    defer paper.end();
    const width = @min(720, c.size.w - @as(f32, if (narrow) 48 else 300));
    ui.scroll(c, .{ .width = .{ .px = width }, .height = .fill, .grow = 1, .gap = 14, .padding = .xy(0, 24) });
    defer ui.end(c);
    if (narrow) {
        const tabs = ui.div(c).row().wFull().wrapRows(6).gap(4);
        defer tabs.end();
        for (labels, 0..) |label, i| {
            const page: Page = @fromBackingInt(@intCast(i));
            if (ui.button(c, label, .{ .variant = if (s.page == page) .primary else .ghost, .size = 12 }).clicked) s.page = page;
        }
    }
    ui.text(c, labels[@backingInt(s.page)], .{ .size = 23, .weight = .semibold });
    ui.keyInt(c, @backingInt(s.page));
    const content = ui.div(c).column().wFull().gap(14);
    defer content.end();
    switch (s.page) {
        .endpoint => s.endpoint(c, app),
        .appearance => {
            heading(c, "主题模式");
            const row = ui.div(c).row().gap(8);
            for ([_][]const u8{ "浅色", "深色" }, 0..) |label, i| {
                if (ui.button(c, label, .{ .variant = if (c.theme.dark == (i == 1)) .primary else .secondary }).clicked) app.appearance = i == 1;
            }
            row.end();
            heading(c, "阅读体验");
            _ = ui.toggle(c, "流式输出自动跟随底部", &s.follow);
            hint(c, if (app.store == null) app.storage_warning else "外观和阅读偏好随会话保存。回车发送，Shift + 回车换行。");
        },
        .security => {
            heading(c, "工具权限");
            hint(c, "在项目对话中，每次读取、精确修改或创建文件都需单独确认。批准读取后，内容会发送至当前端点并保存在对话中。仅支持不超过 64 KiB 的 UTF-8 文本，修改前须先读取，新建不会覆盖已有文件。");
            hint(c, "命令以当前用户权限运行，不是沙箱。每次执行前应核对命令、工作目录和接收输出的端点。限时 60 秒，标准输出和错误输出各限 64 KiB。停止不会撤销已发生的修改。");
            heading(c, "凭据");
            hint(c, "密钥仅从启动环境或本次运行的输入读取，不写入设置文件。切换服务前，请确认目标端点可信。");
        },
        .data => {
            heading(c, "对话数据");
            hint(c, if (app.store == null) app.storage_warning else "消息和草稿以明文保存在设置目录的 sessions.json 中。删除对话会移除对应记录。切换端点后，已有对话只能发往原端点。");
            heading(c, "本地设置文件");
            hint(c, if (s.path.len == 0) "未找到用户配置目录。" else s.path);
        },
        .about => {
            heading(c, "Tanit");
            hint(c, "原生桌面 Agent 工作台 · MIT 许可证");
            hint(c, "Zig " ++ @import("builtin").zig_version_string ++ "  ·  NanoUI 0.16.3");
        },
    }
}
