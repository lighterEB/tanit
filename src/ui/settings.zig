const std = @import("std");
const ui = @import("nanoui").ui;
const Profile = @import("../config.zig").Profile;
const Catalog = @import("../config.zig").Catalog;
const Chat = @import("../core/chat.zig");
const Palette = @import("theme.zig").Palette;
const controls = @import("controls.zig");
const Settings = @This();
const Network = @import("../core/network.zig").Settings;
const providers = @import("providers.zig");
const Protocol = @import("../config.zig").Protocol;
const Navigation = union(enum) { exit, page: Page, profile: usize, preset: providers.Preset };

pub const Page = enum { appearance, endpoint, network, security, data, about };
const labels = [_][]const u8{ "常规", "供应商与模型", "网络与代理", "权限与安全", "数据管理", "关于 Tanit" };
const icons = [_][]const u8{ "sun.max", "cpu", "globe", "lock", "folder", "info.circle" };
const keywords = [_][]const u8{ "主题 外观 字号 阅读 快捷键 发送方式 跟随", "API 协议 Chat Completions Responses Anthropic Messages OpenAI Ollama 端点 连接 认证 密钥 发现 Token 工具调用", "proxy HTTP 直连 系统代理 端口 绕过", "命令 文件 审批", "会话 历史 存储 路径", "版本 许可" };

fn matches(page: Page, query: []const u8) bool {
    const i = @backingInt(page);
    return std.ascii.findIgnoreCase(labels[i], query) != null or std.ascii.findIgnoreCase(keywords[i], query) != null;
}
const NavGroup = struct { title: []const u8, pages: []const Page };
const nav_groups = [_]NavGroup{
    .{ .title = "偏好设置", .pages = &.{ .appearance, .endpoint } },
    .{ .title = "系统", .pages = &.{ .network, .security, .data } },
    .{ .title = "信息", .pages = &.{.about} },
};

catalog: Catalog,
load_failed: bool = false,
pending: ?Navigation = null,
route: @import("network_form.zig") = .{},
network_test: bool = false,
extra: ui.TextBuffer = .{},
models: ui.TextBuffer = .{},
selection_after_save: usize = 0,
activated: bool = false,
edited: ?usize = 0,
preset: providers.Preset = .{},
name: ui.TextBuffer = .{},
protocol: Protocol = .chat,
advanced: bool = false,
directory_open: bool = false,
protocol_picker: providers.ProtocolPicker = .{},
stale_probe: bool = false,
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
    s.route.deinit();
    s.extra.deinit();
    s.models.deinit();
    s.url.deinit();
    s.name.deinit();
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
    s.resetForm();
}

fn resetForm(s: *Settings) void {
    s.route.load(s.catalog.active.network);
    const idx: usize = if (s.catalog.active.endpoint.len == 0 and s.catalog.others.items.len > 0) 1 else 0;
    s.selectProfile(idx, s.catalog.get(idx));
}

pub fn selectProfile(s: *Settings, index: usize, p: Profile) void {
    if (s.discovery) |d| d.cancel();
    s.edited = index;
    s.name.set(p.name);
    s.protocol = p.protocol;
    s.advanced = false;
    s.directory_open = false;
    s.protocol_picker.open = false;
    s.url.set(p.endpoint);
    s.model.set(p.model);
    s.extra.clear();
    s.models.clear();
    for (p.models) |id| s.addModel(id);
    s.key.set(p.key);
    s.bearer = p.bearer;
    s.tools = p.tools;
    s.context_kib = p.context_kib;
    s.include_usage = p.include_usage;
    s.notice = "";
}

fn addModel(s: *Settings, id: []const u8) void {
    if (id.len == 0) return;
    var ids = std.mem.tokenizeScalar(u8, s.models.text(), '\n');
    while (ids.next()) |old| if (std.mem.eql(u8, old, id)) return;
    const buf = &s.models.buf;
    buf.ensureUnusedCapacity(std.heap.c_allocator, id.len + 1) catch return s.failure(error.OutOfMemory);
    buf.appendSliceAssumeCapacity(id);
    buf.appendAssumeCapacity('\n');
}

pub fn canClose(s: *Settings) bool {
    if (s.saving != null) return false;
    if (!s.visible or !s.dirty()) return true;
    const answer = @import("nanoui").dialog.message(.{ .title = "设置尚未保存", .kind = .warning, .detail = "退出将放弃本次设置更改。", .buttons = &.{ "继续编辑", "放弃并退出" } });
    if (answer.button != 1) return false;
    s.visible = false;
    return true;
}

fn dirty(s: *Settings) bool {
    if (s.page == .network) return s.route.changed(s.catalog.active.network);
    if (s.page != .endpoint) return false;
    const eq = std.mem.eql;
    const saved = if (s.edited) |i| s.catalog.get(i) else null;
    const base: providers.Preset = if (saved) |p| .{ .url = p.endpoint, .name = p.name, .protocol = p.protocol, .bearer = p.bearer } else s.preset;
    if (s.protocol != base.protocol or s.bearer != base.bearer or !eq(u8, s.name.text(), base.name) or !eq(u8, s.url.text(), base.url)) return true;
    if (!eq(u8, s.key.text(), if (saved) |p| p.key else "") or !eq(u8, s.model.text(), if (saved) |p| p.model else "")) return true;
    if (s.tools != (if (saved) |p| p.tools else false) or s.include_usage != (if (saved) |p| p.include_usage else false)) return true;
    if (s.context_kib != (if (saved) |p| p.context_kib else @import("../core/context.zig").default_kib)) return true;
    var ids = std.mem.tokenizeScalar(u8, s.models.text(), '\n');
    if (saved) |p| for (p.models) |id| {
        if (!eq(u8, id, ids.next() orelse return true)) return true;
    };
    return ids.next() != null or s.extra.text().len != 0;
}

pub fn navigate(s: *Settings, c: *ui.Context, dest: Navigation) void {
    if (s.saving != null) return;
    if (dest == .page and dest.page == s.page) return;
    if (dest == .profile and dest.profile == s.edited) {
        s.directory_open = false;
        c.changed = true;
        return;
    }
    if (dest == .preset and s.edited == null and std.mem.eql(u8, dest.preset.url, s.preset.url)) return;
    if (s.dirty()) {
        s.pending = dest;
        c.changed = true;
        return;
    }
    s.go(c, dest);
}

fn go(s: *Settings, c: *ui.Context, dest: Navigation) void {
    s.invalidateProbe();
    if (s.discovery) |d| d.cancel();
    s.pending = null;
    s.resetForm();
    switch (dest) {
        .exit => s.close(c),
        .page => |page| s.page = page,
        .profile => |i| s.selectProfile(i, s.catalog.get(i)),
        .preset => |preset| {
            s.edited = null;
            s.preset = preset;
            s.name.set(preset.name);
            s.protocol = preset.protocol;
            s.url.set(preset.url);
            s.key.clear();
            s.model.clear();
            s.models.clear();
            s.bearer = preset.bearer;
            s.tools = false;
            s.include_usage = false;
            s.context_kib = @import("../core/context.zig").default_kib;
        },
    }
    c.changed = true;
}

fn result(s: *Settings, failed: bool, message: []const u8) void {
    s.failed = failed;
    s.notice = message;
}

fn failure(s: *Settings, err: anyerror) void {
    if (@import("network_form.zig").failure(err)) |text| return s.result(true, text);
    s.result(true, switch (err) {
        error.MissingEndpoint => "请输入完整的端点地址。",
        error.InvalidConfig => "请检查端点地址、模型名称和密钥格式。",
        error.InvalidName => "供应商名称不能超过 128 字节。",
        error.InsecureEndpoint => "远程端点必须使用 HTTPS。",
        error.QueryNotAllowed => "请移除地址中的查询参数，密钥应单独填写。",
        error.MissingModel => "请输入默认模型名称。",
        error.MissingKey => "请填写本次运行使用的 API 密钥，或明确选择无认证。",
        error.TooManyModels => "每个供应商最多保存 256 个模型。",
        error.InvalidProxy => "请检查代理地址、端口和认证信息。",
        error.InvalidSettings => "原设置无法读取，请先修复原文件并重启。",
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
        } else if (s.network_test) {
            if (!d.stop.isSet()) {
                if (d.failure) |err| switch (err) {
                    error.AuthenticationFailed => s.result(false, "已连接到供应商。请在供应商页面验证身份。"),
                    else => s.failure(err),
                } else s.result(false, "已连接到模型目录。测试不会自动应用设置。");
            }
            d.destroy();
            s.discovery = null;
            s.network_test = false;
        } else if (d.stop.isSet() or d.failure != null) {
            if (!d.stop.isSet()) s.result(true, @import("network_form.zig").failure(d.failure.?) orelse switch (d.failure.?) {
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
        save.task.await(save.io) catch |err| {
            save.catalog.deinit(a);
            s.result(true, switch (err) {
                error.BackupConflict, error.FileChanged => "设置或备份已变化，未覆盖原文件。请核对后重启。",
                else => "无法写入本地设置，请检查用户目录权限。",
            });
            return;
        };
        if (save.catalog.legacy) |bytes| a.free(bytes);
        save.catalog.legacy = null;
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
    if (s.stale_probe) return;
    if (p.chat.failure) |err| {
        switch (p.chat.http_status) {
            401, 403 => s.result(true, "认证失败，请检查密钥及模型权限。"),
            404 => s.result(true, "找不到端点或模型（HTTP 404）。"),
            429 => s.result(true, "请求受限，请检查配额（HTTP 429）。"),
            else => if (err == error.HttpStatus) s.result(true, "服务器拒绝请求，请检查端点和模型。") else s.failure(err),
        }
    } else s.result(false, "连接成功，已收到模型的流式回答。");
}

fn invalidateProbe(s: *Settings) void {
    if (s.probe) |*probe| {
        s.stale_probe = true;
        probe.chat.cancel();
    }
}

fn requestUrl(s: *Settings, buf: *[4096]u8) ![]const u8 {
    const raw = std.mem.trim(u8, s.url.text(), " \t");
    if (raw.len == 0) return error.MissingEndpoint;
    if (raw.len > buf.len or std.mem.findAny(u8, raw, "?#") != null) return error.InvalidConfig;
    if (s.edited) |i| {
        const old = s.catalog.get(i);
        if (old.protocol == s.protocol and std.mem.eql(u8, raw, old.endpoint)) return raw;
    }
    return providers.resolve(buf, raw, s.protocol);
}

fn submit(s: *Settings, app: anytype, test_only: bool) !void {
    const a = app.allocator;
    const io = app.threads.items[0].chat.io;
    var buf: [4096]u8 = undefined;
    var p = try Profile.init(a, try s.requestUrl(&buf), std.mem.trim(u8, s.model.text(), " \t"), if (s.bearer) std.mem.trim(u8, s.key.text(), " \t") else "");
    defer if (!test_only) p.deinit(a);
    errdefer if (test_only) p.deinit(a);
    p.network = s.catalog.active.network;
    p.protocol = s.protocol;
    const title = std.mem.trim(u8, s.name.text(), " \t");
    if (title.len > 128) return error.InvalidName;
    p.name = try a.dupe(u8, title);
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
        s.stale_probe = false;
        s.notice = "";
        return;
    }
    var ids = std.mem.tokenizeScalar(u8, s.models.text(), '\n');
    while (ids.next()) |id| try p.addModel(a, id);
    const extra = std.mem.trim(u8, s.extra.text(), " \t");
    if (extra.len != 0) try p.addModel(a, extra);
    const edit = if (s.edited == 0 and (s.catalog.temporary or p.protocol != s.catalog.active.protocol or !std.mem.eql(u8, s.catalog.active.endpoint, p.endpoint))) null else s.edited;
    try s.persist(app, edit, p, false, p.network);
}

fn persist(s: *Settings, app: anytype, edit: ?usize, replacement: ?Profile, activate: bool, network: Network) !void {
    if (s.load_failed) return error.InvalidSettings;
    if (s.saving != null or s.probe != null) return error.Busy;
    for (app.threads.items) |t| if (t.runtime.isRunning(&t.chat)) return error.Busy;
    if (s.discovery) |d| d.cancel();
    const a = app.allocator;
    const io = app.threads.items[0].chat.io;
    var next = try s.catalog.candidate(a, edit, replacement, activate, network);
    errdefer next.deinit(a);
    s.saved.reset();
    s.activated = activate;
    s.selection_after_save = if (activate or replacement == null) 0 else edit orelse next.others.items.len;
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
    if (app.threads.items[app.active].chat.history.items.len == 0 and (s.activated or (s.page == .endpoint and s.selection_after_save == 0 and !std.mem.eql(u8, s.catalog.active.model, p.model)))) app.composer.model.set(p.model);
    s.catalog.deinit(app.allocator);
    s.catalog = next;
    s.selectProfile(s.selection_after_save, next.get(s.selection_after_save));
    s.route.load(p.network);
    s.result(false, if (s.page == .network) "网络设置已应用。" else if (s.activated) "已设为当前供应商，已有对话仍绑定原端点。" else if (s.selection_after_save != 0) "已保存。选择“设为当前”后用于新对话。" else "已保存当前供应商的配置。");
}

fn close(s: *Settings, c: *ui.Context) void {
    if (s.probe) |*p| p.chat.cancel();
    if (s.discovery) |d| d.cancel();
    s.visible = false;
    s.key.clear();
    s.route.password.clear();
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
    return !disabled and it.clicked;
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
    var buf: [4096]u8 = undefined;
    s.discovery = @import("../core/discovery.zig").start(app.allocator, app.threads.items[0].chat.io, .{
        .endpoint = s.requestUrl(&buf) catch |err| return s.failure(err),
        .protocol = s.protocol,
        .key = if (s.bearer) std.mem.trim(u8, s.key.text(), " \t") else "",
        .requires_key = s.bearer,
        .network = s.catalog.active.network,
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

    if (c.size.w < 1080) {
        const sec = ui.div(c).column().wFull().gap(8);
        defer sec.end();
        if (ui.button(c, if (s.directory_open) "收起供应商目录" else "选择或添加供应商", .{ .variant = .secondary, .size = 13 }).clicked) {
            s.directory_open = !s.directory_open;
            c.changed = true;
        }
        if (s.directory_open) providers.view(c, s, p);
    }

    {
        const sec = ui.div(c).column().wFull().gap(8);
        defer sec.end();
        const title = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(8).pb(4);
        const is_new = s.edited == null or (s.edited == 0 and s.catalog.active.endpoint.len == 0);
        ui.text(c, if (is_new) "新建连接" else "连接设置", .{ .size = 16, .weight = .semibold });
        if (s.dirty()) ui.text(c, "尚未保存", .{ .size = 12, .color = c.theme.text });
        title.end();
        ui.text(c, "供应商名称", .{ .size = 13, .weight = .medium });
        _ = ui.textField(c, &s.name, .{ .label = "供应商名称", .placeholder = "可选，例如团队网关", .width = .fill, .size = 13, .select_all_on_focus = true });
        if (s.protocol_picker.draw(c, p, s.protocol)) |kind| {
            if (kind != s.protocol) {
                s.protocol = kind;
                s.resetConnection();
            }
        }

        const url_group = ui.div(c).column().wFull().gap(4);
        const url_head = ui.div(c).row().wFull().wrapRows(2).itemsCenter().justifyBetween().gap(8);
        ui.text(c, "端点地址", .{ .size = 13, .weight = .medium });
        ui.text(c, "基础地址或完整请求地址", .{ .size = 11.5, .color = p.hint });
        url_head.end();
        const url = ui.textField(c, &s.url, .{
            .label = "端点地址",
            .placeholder = switch (s.protocol) {
                .chat => "https://example.com/v1/chat/completions",
                .responses => "https://example.com/v1/responses",
                .anthropic => "https://example.com/v1/messages",
            },
            .width = .fill,
            .mono = true,
            .size = 13,
            .select_all_on_focus = true,
        });
        url_group.end();
        if (url.changed) s.resetConnection();
        var buf: [4096]u8 = undefined;
        if (s.requestUrl(&buf)) |address| {
            ui.text(c, c.print("POST  {s}", .{address}), .{ .mono = true, .size = 11.5, .color = p.hint, .wrap = true });
        } else |_| {
            ui.text(c, c.print("请求路径  /v1{s}", .{s.protocol.suffix()}), .{ .size = 11.5, .color = p.hint });
        }
        s.authentication(c, p, running);
    }
    {
        const model_section = ui.div(c).column().wFull().gap(8).pt(6);
        defer model_section.end();
        controls.divider(c, p);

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
        if (model.changed) {
            s.restoreToolDefault();
            s.notice = "";
            s.invalidateProbe();
        }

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
                        s.model.set(entry.id);
                        if (!matched) s.restoreToolDefault();
                        s.addModel(entry.id);
                        s.notice = "";
                        d.cancel();
                    }
                }
            }
        }

        s.modelList(c, p, running);
    }
    if (s.from_env) controls.banner(c, p, "启动时环境变量优先于已保存的配置。", .neutral);
    controls.divider(c, p);
    const advanced = ui.div(c).row().control().wFull().h(36).itemsCenter().gap(8).rounded(7).px(5);
    c.addA11y(advanced.index, .button, "高级选项", "", s.advanced, true);
    const it = c.interact(advanced.index, .{ .focusable = true });
    if (it.hovered or it.focus_visible) _ = advanced.bg(p.hover);
    ui.icon(c, if (s.advanced) "chevron.down" else "chevron.right", .{ .size = 11, .color = p.hint });
    ui.text(c, "高级选项", .{ .size = 13, .weight = .medium });
    ui.text(c, if (s.protocol == .chat) "工具调用、用量和发送上限" else "工具调用和发送上限", .{ .size = 12, .color = p.hint, .truncate = .ellipsis });
    if (it.clicked) {
        s.advanced = !s.advanced;
        c.changed = true;
    }
    advanced.end();
    if (s.advanced) s.advancedOptions(c, p, running);
}

fn originalConnection(s: *Settings) ?Profile {
    const p = s.catalog.get(s.edited orelse return null);
    if (p.protocol != s.protocol or !std.mem.eql(u8, p.endpoint, s.url.text())) return null;
    return p;
}

fn restoreToolDefault(s: *Settings) void {
    const p = s.originalConnection();
    s.tools = if (p) |profile| profile.tools and std.mem.eql(u8, profile.model, s.model.text()) else false;
}

fn resetKey(s: *Settings) void {
    s.key.clear();
    if (s.originalConnection()) |p| {
        if (s.bearer and p.bearer) s.key.set(p.key);
    }
}

fn resetConnection(s: *Settings) void {
    if (s.discovery) |d| d.cancel();
    s.invalidateProbe();
    s.resetKey();
    s.notice = "";
    s.restoreToolDefault();
    s.include_usage = if (s.originalConnection()) |p| p.include_usage else false;
}

fn authentication(s: *Settings, c: *ui.Context, p: Palette, running: bool) void {
    const previous = s.bearer;
    {
        const auth_row = ui.div(c).row().wFull().wrapRows(8).itemsCenter().justifyBetween().gap(12).pt(2);
        defer auth_row.end();
        const auth_info = ui.div(c).column().grow().minW(180).gap(2);
        ui.text(c, "认证方式", .{ .size = 13, .weight = .medium });
        if (s.bearer) ui.text(c, if (s.protocol == .anthropic) "x-api-key · 仅本次运行" else "Bearer · 仅本次运行", .{ .size = 11.5, .color = c.theme.muted });
        auth_info.end();
        const seg = controls.segmentTrack(c, p);
        defer seg.end();
        if (controls.segmentItem(c, p, "无认证", !s.bearer, running)) s.bearer = false;
        if (controls.segmentItem(c, p, "API 密钥", s.bearer, running)) s.bearer = true;
    }
    if (previous != s.bearer) s.resetKey();
    const key_changed = s.bearer and ui.textField(c, &s.key, .{
        .password = true,
        .placeholder = "仅本次运行使用",
        .width = .fill,
        .mono = true,
        .size = 13,
        .select_all_on_focus = true,
    }).changed;

    if (previous != s.bearer or key_changed) {
        s.notice = "";
        if (s.discovery) |d| d.cancel();
        s.invalidateProbe();
    }
}

fn advancedOptions(s: *Settings, c: *ui.Context, p: Palette, running: bool) void {
    const sec = ui.div(c).column().wFull().gap(0);
    defer sec.end();
    _ = controls.toggleRow(c, p, "模型支持工具调用", @import("../i18n.zig").tr(.tools_info), &s.tools, running);
    controls.divider(c, p);
    if (s.protocol == .chat) {
        if (controls.toggleRow(c, p, "请求 Token 用量", "向兼容端点请求流式用量，并在发送详情中展示。", &s.include_usage, running)) s.notice = "";
        controls.divider(c, p);
    }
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

fn endpointFooter(s: *Settings, c: *ui.Context, p: Palette, app: anytype, narrow: bool) void {
    const running = s.probe != null;
    const busy = s.saving != null;
    controls.divider(c, p);
    const stacked = c.size.w < 560;
    const foot = ui.div(c).wFull().px(if (narrow) 16 else 24).py(11).gap(8).bg(c.theme.surface);
    defer foot.end();
    if (stacked) _ = foot.column() else _ = foot.row().itemsCenter();
    const note = ui.div(c).column();
    if (stacked) _ = note.wFull() else _ = note.grow();
    ui.text(c, "测试连接会发送独立请求，可能计费。已有对话仍使用原连接。", .{ .size = 12, .color = c.theme.muted, .wrap = true });
    note.end();
    const actions = ui.div(c).row().itemsCenter().gap(8);
    if (stacked) _ = actions.wFull().justifyEnd();
    defer actions.end();
    if (ui.button(c, if (running) "取消测试" else "测试连接", .{ .variant = .secondary, .size = 13, .disabled = busy, .focusable = true }).clicked) {
        if (s.probe) |*probe| probe.chat.cancel() else s.submit(app, true) catch |err| s.failure(err);
        c.frameIn(0.033);
    }
    if (s.edited != null and s.edited != 0 and ui.button(c, "设为当前", .{ .variant = .secondary, .size = 13, .disabled = busy or running or s.dirty() }).clicked) {
        s.persist(app, s.edited, null, true, s.catalog.active.network) catch |err| s.failure(err);
        c.frameIn(0.033);
    }
    if (ui.button(c, "保存配置", .{ .variant = .primary, .size = 13, .disabled = running or busy or !s.dirty(), .focusable = true }).clicked) {
        s.submit(app, false) catch |err| s.failure(err);
        c.frameIn(0.033);
    }
}

fn navigation(s: *Settings, c: *ui.Context, p: Palette) bool {
    const mac = @import("builtin").os.tag == .macos;
    if (mac) ui.div(c).wFull().h(28).windowDrag().end();
    if (s.backButton(c, p)) {
        s.navigate(c, .exit);
        return true;
    }
    {
        const box = ui.div(c).row().itemsCenter().wFull().gap(7).px(9).h(30).rounded(8).bg(p.hover);
        defer box.end();
        ui.icon(c, "magnifyingglass", .{ .size = 12, .color = p.hint });
        s.searchBox(c, true);
    }
    ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 12, .padding = .{ .top = 2, .bottom = 2, .right = 14 } });
    var found = false;
    for (nav_groups) |group| {
        var any = false;
        for (group.pages) |page| {
            if (matches(page, s.search.text())) {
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
            if (!matches(page, s.search.text())) continue;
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
                s.navigate(c, .{ .page = page });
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
    ui.text(c, if (configured) "已选择供应商" else "尚未启用供应商", .{ .size = 12, .color = c.theme.muted, .truncate = .ellipsis });
    return false;
}

pub fn view(s: *Settings, c: *ui.Context, app: anytype) void {
    const p: Palette = app.palette;
    const narrow = c.size.w < 760;
    defer if (!s.visible) app.threads.items[app.active].draft.focus();
    if (s.pending) |dest| {
        const overlay = ui.div(c).column().sizeFull().center().bg(c.theme.background);
        defer overlay.end();
        const dialog = ui.div(c).column().w(@min(360, c.size.w - 32)).p(20).gap(16).rounded(12).bg(c.theme.surface).border(c.theme.border);
        defer dialog.end();
        ui.text(c, "放弃未保存的更改？", .{ .size = 16, .weight = .semibold });
        ui.text(c, "已保存的设置不受影响。", .{ .size = 13, .color = c.theme.muted });
        const buttons = ui.div(c).row().gap(8);
        defer buttons.end();
        const outside = if (c.rects.get(dialog.id())) |rect| c.input.pressed and !rect.contains(c.input.mouse) else false;
        if (ui.button(c, "继续编辑", .{}).clicked or controls.escape(c) or outside) {
            s.pending = null;
            c.changed = true;
        }
        if (ui.button(c, "放弃更改", .{ .variant = .secondary }).clicked) s.go(c, dest);
        return;
    }
    if (controls.escape(c)) {
        if (s.protocol_picker.open) {
            s.protocol_picker.open = false;
            c.changed = true;
            return;
        }
        if (s.discovery) |d| d.cancel() else if (s.probe) |*probe| probe.chat.cancel() else if (s.search.text().len > 0) s.search.clear() else s.navigate(c, .exit);
        c.changed = true;
        return;
    }
    const mac = @import("builtin").os.tag == .macos;
    const root = ui.div(c).column().sizeFull().bg(c.theme.background).p(8).gap(8);
    defer root.end();

    if (narrow) {
        const top = ui.div(c).row().wFull().h(36).itemsCenter().pl(if (mac) 72 else 4).pr(if (mac) 4 else 136).gap(8).windowDrag();
        defer top.end();
        if (s.backButton(c, p)) {
            s.navigate(c, .exit);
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
        s.searchBox(c, false);
        const tabs = ui.div(c).row().wFull().wrapRows(4).gap(4).px(16).py(8).bg(c.theme.surface);
        for (labels, 0..) |label, i| {
            const page: Page = @fromBackingInt(@intCast(i));
            const active = s.page == page;
            if (!matches(page, s.search.text())) continue;
            if (ui.button(c, label, .{ .variant = if (active) .secondary else .ghost, .size = 12 }).clicked) s.navigate(c, .{ .page = page });
        }
        tabs.end();
        controls.divider(c, p);
    }

    const split = s.page == .endpoint and c.size.w >= 1080;
    const catalog_width: f32 = if (c.size.w >= 1200) 252 else 224;
    const columns = ui.div(c).row().sizeFull().grow();
    if (split) {
        const catalog = ui.div(c).column().w(catalog_width).hFull().bg(p.inset).clip();
        defer catalog.end();
        ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 14, .padding = .{ .top = 14, .bottom = 14, .left = 12, .right = 16 } });
        @import("providers.zig").view(c, s, p);
        ui.end(c);
    }
    // NanoUI draws the scrollbar inside the scroll viewport. Keep its rail
    // at the panel edge, outside the centered editor and its hit targets.
    const stage = ui.div(c).column().sizeFull().grow();
    ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .align_items = .center, .padding = .xy(if (narrow) 16 else 24, 14) });
    ui.keyInt(c, @backingInt(s.page));
    const content = ui.div(c).column().wFull().maxW(700).gap(14);
    switch (s.page) {
        .endpoint => s.endpoint(c, p, app),
        .network => s.networkPage(c, p, app),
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
                const send = ui.div(c).row().wFull().itemsCenter().justifyBetween().wrapRows(2).gap(8).py(10);
                ui.text(c, "发送方式", .{ .size = 13.5, .weight = .medium });
                const mode = controls.segmentTrack(c, p);
                if (controls.segmentItem(c, p, "Enter", !app.send_modified, false)) app.send_modified = false;
                if (controls.segmentItem(c, p, if (mac) "⌘ + Enter" else "Ctrl + Enter", app.send_modified, false)) app.send_modified = true;
                mode.end();
                send.end();
                infoRow(c, "换行快捷键", if (app.send_modified) "按 Enter 插入换行。" else "按 Shift + Enter 插入换行。", null);
                const size = ui.div(c).row().wFull().itemsCenter().justifyBetween().wrapRows(2).gap(8).py(10);
                ui.text(c, "阅读字号", .{ .size = @floatFromInt(app.reading_size) });
                const sizes = controls.segmentTrack(c, p);
                for ([_]u8{ 14, 15, 17 }, [_][]const u8{ "小号", "标准", "大号" }) |v, label| {
                    if (controls.segmentItem(c, p, label, app.reading_size == v, false)) app.reading_size = v;
                }
                sizes.end();
                size.end();
            }
            {
                const sec = ui.div(c).column().wFull().gap(0);
                defer sec.end();
                controls.sectionHead(c, p, "阅读体验");
                _ = controls.toggleRow(
                    c,
                    p,
                    "流式输出自动跟随底部",
                    if (mac) "向上滚动浏览历史时自动暂停，回到底部或按 ⌘⇧J 恢复跟随。" else "向上滚动浏览历史时自动暂停，回到底部或按 Ctrl+Shift+J 恢复跟随。",
                    &s.follow,
                    false,
                );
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
                infoRow(c, @import("../i18n.zig").tr(.current_chat), @import("../i18n.zig").tr(.file_policy), .{ .text = @import("composer_menu.zig").accessLabel(app.threads.items[app.active].runtime.permissions.mode), .bg = p.inset, .fg = c.theme.muted, .border = c.theme.border });
                controls.divider(c, p);
                infoRow(c, "项目命令执行", @import("../i18n.zig").tr(.command_policy), .{ .text = "非沙箱", .bg = p.warning_bg, .fg = c.theme.text });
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
    columns.end();

    if (s.page == .endpoint and s.notice.len > 0) controls.banner(c, p, s.notice, if (s.failed) .danger else .success);
    if (s.page == .endpoint) s.endpointFooter(c, p, app, narrow);
}

fn searchBox(s: *Settings, c: *ui.Context, bare: bool) void {
    const search = ui.textField(c, &s.search, .{ .bare = bare, .size = 12.5, .width = .fill, .placeholder = "搜索设置" });
    if (!search.submitted or s.search.text().len == 0) return;
    for (nav_groups) |group| for (group.pages) |page| {
        if (!matches(page, s.search.text())) continue;
        s.navigate(c, .{ .page = page });
        s.search.clear();
        return;
    };
}

fn modelList(s: *Settings, c: *ui.Context, p: Palette, running: bool) void {
    const models = ui.div(c).column().wFull().gap(8);
    defer models.end();
    {
        const add = ui.div(c).row().wFull().gap(8).itemsCenter();
        defer add.end();
        _ = ui.textField(c, &s.extra, .{ .width = .fill, .placeholder = "其他模型 ID", .size = 13 });
        if (ui.button(c, "添加模型", .{ .size = 12, .disabled = running }).clicked) {
            const id = std.mem.trim(u8, s.extra.text(), " \t");
            if (id.len == 0 or id.len > 512) return s.failure(error.MissingModel);
            s.addModel(id);
            if (s.model.text().len == 0) s.model.set(id);
            s.extra.clear();
            s.notice = "";
        }
    }
    var ids = std.mem.tokenizeScalar(u8, s.models.text(), '\n');
    while (ids.next()) |id| {
        const selected = std.mem.eql(u8, id, s.model.text());
        const pos = @intFromPtr(id.ptr) - @intFromPtr(s.models.text().ptr);
        ui.keyInt(c, pos);
        const line = ui.div(c).row().wFull().h(34).gap(6).px(8).rounded(6).bg(p.inset).itemsCenter();
        defer line.end();
        const id_box = ui.div(c).row().grow().clip();
        ui.text(c, id, .{ .size = 12, .mono = true, .truncate = .middle });
        id_box.end();
        if (selected) {
            controls.badge(c, "默认", p.active, c.theme.text, null);
        } else if (ui.button(c, "设为默认", .{ .variant = .ghost, .size = 12, .disabled = running }).clicked) {
            s.model.set(id);
            s.restoreToolDefault();
            s.notice = "";
        }
        if (!selected and ui.button(c, "移除", .{ .variant = .ghost, .size = 12, .disabled = running }).clicked) {
            s.models.remove(pos, pos + id.len + 1);
            break;
        }
    }
}

fn networkPage(s: *Settings, c: *ui.Context, p: Palette, app: anytype) void {
    if (s.saving != null) return controls.banner(c, p, "正在应用网络设置…", .neutral);
    const current = s.catalog.active;
    if (s.route.draw(c, p, current.network)) {
        if (s.discovery) |d| d.cancel();
        s.notice = "";
    }
    controls.divider(c, p);
    const available = current.endpoint.len > 0;
    ui.text(c, if (available) c.print("测试会匿名访问当前供应商的模型目录，不发送对话或 API 密钥。\n{s}", .{current.endpoint}) else "可以先应用网络设置。启用供应商后即可测试连接。", .{ .size = 12, .color = c.theme.muted, .wrap = true });
    const buttons = ui.div(c).row().gap(8).itemsCenter();
    if (ui.button(c, if (s.network_test) "取消测试" else "测试草稿", .{ .variant = .secondary, .disabled = !available }).clicked) {
        if (s.discovery) |d| d.cancel() else s.testRoute(app) catch |err| s.failure(err);
        c.frameIn(0.033);
    }
    if (ui.button(c, "应用网络设置", .{ .disabled = s.discovery != null or !s.dirty() }).clicked) {
        if (s.route.value()) |n| s.persist(app, null, null, false, n) catch |err| s.failure(err) else |err| s.failure(err);
        c.frameIn(0.033);
    }
    buttons.end();
    if (s.notice.len > 0) controls.banner(c, p, s.notice, if (s.failed) .danger else .success);
}

fn testRoute(s: *Settings, app: anytype) !void {
    s.notice = "";
    s.discovery = try @import("../core/discovery.zig").start(app.allocator, app.threads.items[0].chat.io, .{
        .endpoint = s.catalog.active.endpoint,
        .protocol = s.catalog.active.protocol,
        .key = "",
        .network = try s.route.value(),
    });
    s.network_test = true;
}
