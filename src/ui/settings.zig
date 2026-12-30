const std = @import("std");
const i18n = @import("../i18n.zig");
const ui = @import("nanoui").ui;
const config = @import("../config.zig");
const Profile = config.Profile;
const Catalog = config.Catalog;
const ModelSpec = config.ModelSpec;
const Chat = @import("../core/chat.zig");
const Palette = @import("theme.zig").Palette;
const controls = @import("controls.zig");
const Settings = @This();
const Network = @import("../core/network.zig").Settings;
const providers = @import("providers.zig");
const Protocol = @import("../config.zig").Protocol;
const Navigation = union(enum) { exit, page: Page, profile: usize, preset: providers.Preset };

pub const Page = enum { appearance, shortcuts, network, endpoint, agents, skills, mcp, security, data, about };
const labels = [_]i18n.Key{ .general, .v6_pg_shortcuts, .v6_pg_network, .v6_pg_providers, .v6_pg_agents, .skills, .v6_pg_mcp, .v6_pg_security, .v6_pg_data, .about };
const icons = [_][]const u8{ "sun.max", "keyboard", "globe", "cpu", "person", "sparkles", "powerplug", "shield", "externaldrive", "info.circle" };
const keywords = [_][]const u8{ "语言 简体中文 英语 English language locale system theme appearance reading size font light dark send follow 主题 外观 字号 阅读 发送方式 跟随 浅色 深色", "shortcut Enter Cmd Ctrl Esc", "direct system port bypass proxy HTTP 直连 系统代理 端口 绕过", "protocol endpoint connection authentication key discovery tools API 协议 Chat Completions Responses Anthropic Messages OpenAI Gemini DeepSeek OpenRouter Ollama LM Studio Mistral Alibaba alias context fast 端点 连接 认证 密钥 发现 Token 工具调用", "agent role prompt 角色", "skill SKILL.md slash", "MCP server stdio http tool", "command file approval security grant 命令 文件 审批 授权", "session history storage path export clear 会话 历史 存储 路径 导出 清空", "version license 版本 许可 图标" };
fn pageLabel(page: Page) []const u8 {
    return i18n.tr(labels[@backingInt(page)]);
}

fn matches(page: Page, raw: []const u8) bool {
    const query = std.mem.trim(u8, raw, " \t");
    const i = @backingInt(page);
    return std.ascii.findIgnoreCase(i18n.text(.zh_cn, labels[i]), query) != null or std.ascii.findIgnoreCase(i18n.text(.en, labels[i]), query) != null or std.ascii.findIgnoreCase(keywords[i], query) != null;
}
const NavGroup = struct { title: i18n.Key, pages: []const Page };
const nav_groups = [_]NavGroup{
    .{ .title = .v6_sg_basic, .pages = &.{ .appearance, .shortcuts, .network } },
    .{ .title = .v6_sg_models, .pages = &.{ .endpoint, .agents, .skills, .mcp } },
    .{ .title = .v6_sg_security, .pages = &.{ .security, .data, .about } },
};

page_picker: controls.Picker = .{},
detail: bool = false,
reveal: bool = false,
model_editor: @import("settings_model.zig") = .{},
extensions: @import("runtime_panel.zig") = .{},
loaded: ?Page = null,
catalog: Catalog,
load_failed: bool = false,
pending: ?Navigation = null,
route: @import("network_form.zig") = .{},
network_test: bool = false,
draft_models: std.ArrayList(ModelSpec) = .empty,
discover_open: bool = false,
discover_filter: ui.TextBuffer = .{},
discover_selected: std.ArrayList(bool) = .empty,
selection_after_save: usize = 0,
edited: ?usize = 0,
preset: providers.Preset = .{},
name: ui.TextBuffer = .{},
protocol: Protocol = .chat,
advanced: bool = false,
directory_open: bool = false,
protocol_picker: controls.Picker = .{},
language_picker: controls.Picker = .{},
stale_probe: bool = false,
bearer: bool = false,
include_usage: bool = false,
context_kib: u16 = @import("../core/context.zig").default_kib,
path: []const u8,
visible: bool = false,
page: Page = .endpoint,
search: ui.TextBuffer = .{},
url: ui.TextBuffer = .{},
key: ui.TextBuffer = .{},
discovery: ?*@import("../core/discovery.zig") = null,
notice: ?i18n.Key = null,
failed: bool = false,
probe: ?struct { profile: Profile, chat: Chat } = null,
follow: bool = true,
from_env: bool = false,
use_keychain: bool = false,
confirm_clear_history: bool = false,
confirm_delete_provider: bool = false,
save_notice: i18n.Key = .provider_saved,
saving: ?struct { catalog: Catalog, io: std.Io, task: std.Io.Future(anyerror!void) } = null,
saved: std.Io.Event = .unset,

const KeychainOp = struct {
    endpoint: []u8,
    protocol: Protocol,
    secret: ?[]u8,

    fn deinit(op: KeychainOp, a: std.mem.Allocator) void {
        if (op.secret) |sec| {
            std.crypto.secureZero(u8, sec);
            a.free(sec);
        }
        a.free(op.endpoint);
    }

    fn apply(op: KeychainOp) void {
        const credentials = @import("../core/credentials.zig");
        const cred = credentials.Credential.initProvider(op.endpoint, op.protocol) catch |err| {
            std.log.err("Keychain target invalid: {t}", .{err});
            return;
        };
        if (op.secret) |sec| {
            cred.set(sec) catch |err| std.log.err("Keychain save failed: {t}", .{err});
        } else {
            cred.delete() catch |err| if (err != error.CredentialNotFound) {
                std.log.err("Keychain delete failed: {t}", .{err});
            };
        }
    }
};

fn write(p: Catalog, a: std.mem.Allocator, io: std.Io, path: []const u8, done: *std.Io.Event, kc_op: ?KeychainOp) anyerror!void {
    defer done.set(io);
    defer if (kc_op) |op| op.deinit(a);
    try p.save(a, io, path);
    if (kc_op) |op| op.apply();
}

fn clearDraftModels(s: *Settings) void {
    const a = std.heap.c_allocator;
    for (s.draft_models.items) |spec| config.freeModelSpec(a, spec);
    s.draft_models.clearRetainingCapacity();
}

pub fn deinit(s: *Settings, a: std.mem.Allocator) void {
    if (s.discovery) |d| d.destroy();
    s.releaseProbe(a);
    if (s.saving) |*save| {
        save.task.await(save.io) catch |err| std.log.err("Settings write failed: {t}", .{err});
        save.catalog.deinit(a);
    }
    s.catalog.deinit(a);
    s.extensions.deinit();
    s.route.deinit();
    s.model_editor.deinit();
    s.clearDraftModels();
    s.draft_models.deinit(std.heap.c_allocator);
    s.discover_filter.deinit();
    s.discover_selected.deinit(std.heap.c_allocator);
    s.url.deinit();
    s.name.deinit();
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
    s.detail = false;
    s.loaded = null;
    s.confirm_clear_history = false;
    s.confirm_delete_provider = false;
    s.page_picker.open = false;
    s.reveal = false;
    s.model_editor.open = false;
    s.discover_open = false;
    s.discover_filter.clear();
    s.discover_selected.clearRetainingCapacity();
    s.language_picker.open = false;
    s.route.load(s.catalog.active.network);
    const idx: usize = if (s.catalog.active.endpoint.len == 0 and s.catalog.others.items.len > 0) 1 else 0;
    s.selectProfile(idx, s.catalog.get(idx));
}

pub fn selectProfile(s: *Settings, index: usize, p: Profile) void {
    if (s.discovery) |d| d.cancel();
    s.discover_open = false;
    s.discover_filter.clear();
    s.discover_selected.clearRetainingCapacity();
    s.edited = index;
    s.name.set(p.name);
    s.protocol = p.protocol;
    s.advanced = false;
    s.directory_open = false;
    s.protocol_picker.open = false;
    s.url.set(p.endpoint);
    s.model_editor.id.clear();
    s.clearDraftModels();
    if (p.model_specs.len > 0) {
        for (p.model_specs) |spec| s.appendDraftSpec(spec);
    } else if (p.model.len != 0) {
        s.appendDraftSpec(.{ .id = p.model, .tools = p.tools });
    }
    s.key.set(p.key);
    s.bearer = p.bearer;
    s.context_kib = p.context_kib;
    s.include_usage = p.include_usage;
    s.notice = null;
}

fn hasDraftModel(s: *const Settings, id: []const u8) bool {
    for (s.draft_models.items) |spec| if (std.mem.eql(u8, spec.id, id)) return true;
    return false;
}

fn appendDraftSpec(s: *Settings, spec: ModelSpec) void {
    if (spec.id.len == 0 or s.hasDraftModel(spec.id)) return;
    const a = std.heap.c_allocator;
    const copy = config.cloneModelSpec(a, spec) catch return s.failure(error.OutOfMemory);
    s.draft_models.append(a, copy) catch {
        config.freeModelSpec(a, copy);
        s.failure(error.OutOfMemory);
    };
}

pub fn canClose(s: *Settings) bool {
    if (s.saving != null) return false;
    if (!s.visible or !s.dirty()) return true;
    const answer = @import("nanoui").dialog.message(.{ .title = i18n.tr(.unsaved_settings), .kind = .warning, .detail = i18n.tr(.quit_settings), .buttons = &.{ i18n.tr(.keep_editing), i18n.tr(.discard_quit) } });
    if (answer.button != 1) return false;
    s.visible = false;
    return true;
}

fn dirty(s: *Settings) bool {
    if (s.page == .network) return s.route.changed(s.catalog.active.network);
    if (s.page != .endpoint or !s.detail) return false;
    if (s.model_editor.open and s.model_editor.dirty(s)) return true;
    const eq = std.mem.eql;
    const saved = if (s.edited) |i| s.catalog.get(i) else null;
    const base: providers.Preset = if (saved) |p| .{ .url = p.endpoint, .name = p.name, .protocol = p.protocol, .bearer = p.bearer } else s.preset;
    if (s.protocol != base.protocol or s.bearer != base.bearer or !eq(u8, s.name.text(), base.name) or !eq(u8, s.url.text(), base.url)) return true;
    if (!eq(u8, s.key.text(), if (saved) |p| p.key else "")) return true;
    if (s.include_usage != (if (saved) |p| p.include_usage else false)) return true;
    if (s.context_kib != (if (saved) |p| p.context_kib else @import("../core/context.zig").default_kib)) return true;
    if (saved) |p| {
        if (p.model_specs.len != s.draft_models.items.len) return true;
        for (p.model_specs, s.draft_models.items) |old, cur| {
            if (!ModelSpec.eql(old, cur)) return true;
        }
        return false;
    }
    return s.draft_models.items.len != 0;
}

pub fn navigate(s: *Settings, c: *ui.Context, dest: Navigation) void {
    if (s.saving != null or s.model_editor.open or s.discover_open or s.pending != null) return;
    if (dest == .page and dest.page == s.page and !s.detail) return;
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
    s.detail = dest == .profile or dest == .preset;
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
            s.clearDraftModels();
            s.bearer = preset.bearer;
            s.include_usage = false;
            s.context_kib = @import("../core/context.zig").default_kib;
        },
    }
    c.changed = true;
}

fn result(s: *Settings, failed: bool, message: i18n.Key) void {
    s.failed = failed;
    s.notice = message;
}

fn failure(s: *Settings, err: anyerror) void {
    if (@import("network_form.zig").failure(err)) |text| return s.result(true, text);
    s.result(true, switch (err) {
        error.MissingEndpoint => i18n.Key.enter_endpoint,
        error.InvalidConfig => i18n.Key.invalid_config,
        error.MissingName => i18n.Key.provider_name_required,
        error.InvalidName => i18n.Key.name_limit,
        error.InsecureEndpoint => i18n.Key.https_required,
        error.QueryNotAllowed => i18n.Key.query_params,
        error.MissingModel => i18n.Key.default_required,
        error.MissingKey => i18n.Key.auth_required,
        error.TooManyModels => i18n.Key.model_limit,
        error.InvalidProxy => i18n.Key.invalid_proxy,
        error.InvalidSettings => i18n.Key.repair_settings,
        error.Canceled => i18n.Key.test_canceled,
        error.Busy => i18n.Key.wait_chats,
        error.OutOfMemory => i18n.Key.system_memory,
        else => i18n.Key.test_failed,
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
                    error.AuthenticationFailed => s.result(false, i18n.Key.provider_connected),
                    else => s.failure(err),
                } else s.result(false, i18n.Key.catalog_connected);
            }
            d.destroy();
            s.discovery = null;
            s.network_test = false;
        } else if (d.stop.isSet() or d.failure != null) {
            if (!d.stop.isSet()) s.result(true, @import("network_form.zig").failure(d.failure.?) orelse switch (d.failure.?) {
                error.AuthenticationFailed => i18n.Key.auth_failed,
                error.NoModels => i18n.Key.model_missing,
                else => i18n.Key.discovery_failed,
            });
            s.discover_open = false;
            d.destroy();
            s.discovery = null;
        } else if (s.discover_open and s.discover_selected.items.len != d.models.len) {
            s.discover_selected.resize(std.heap.c_allocator, d.models.len) catch {};
            @memset(s.discover_selected.items, false);
        }
    }
    if (s.saving) |*save| {
        c.frameIn(0.033);
        if (!s.saved.isSet()) return;
        defer s.saving = null;
        save.task.await(save.io) catch |err| {
            save.catalog.deinit(a);
            s.result(true, switch (err) {
                error.BackupConflict, error.FileChanged => i18n.Key.settings_conflict,
                else => i18n.Key.settings_write,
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
            401, 403 => s.result(true, i18n.Key.auth_failed),
            404 => s.result(true, i18n.Key.http_missing),
            429 => s.result(true, i18n.Key.rate_limit),
            else => if (err == error.HttpStatus) s.result(true, i18n.Key.http_rejected) else s.failure(err),
        }
    } else s.result(false, i18n.Key.test_success);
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
    const title = std.mem.trim(u8, s.name.text(), " \t\r\n");
    if (title.len == 0 or title.len > 128) {
        s.name.focus();
        return if (title.len == 0) error.MissingName else error.InvalidName;
    }
    if (s.draft_models.items.len == 0) return error.MissingModel;
    var buf: [4096]u8 = undefined;
    var p = try Profile.init(a, try s.requestUrl(&buf), s.draft_models.items[0].id, if (s.bearer) std.mem.trim(u8, s.key.text(), " \t") else "");
    defer if (!test_only) p.deinit(a);
    errdefer if (test_only) p.deinit(a);
    p.network = s.catalog.active.network;
    p.protocol = s.protocol;
    p.name = try a.dupe(u8, title);
    p.bearer = s.bearer;
    p.context_kib = s.context_kib;
    p.include_usage = s.include_usage;
    try p.setModelSpecs(a, s.draft_models.items);
    if (test_only) {
        try p.check();
        var chat: Chat = .{ .allocator = a, .io = io, .config = p.providerForModel(p.model, null, false) };
        errdefer chat.deinit();
        try chat.send(p.model, "请只回复：你好");
        s.probe = .{ .profile = p, .chat = chat };
        s.stale_probe = false;
        s.notice = null;
        return;
    }
    try p.checkSaved();
    const edit = if (s.edited == 0 and s.catalog.temporary) null else s.edited;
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
    var kc_op: ?KeychainOp = null;
    if (s.use_keychain) if (replacement) |p| {
        const ep = try a.dupe(u8, p.endpoint);
        errdefer a.free(ep);
        const secret: ?[]u8 = if (p.bearer and p.key.len > 0) try a.dupe(u8, p.key) else null;
        kc_op = .{ .endpoint = ep, .protocol = p.protocol, .secret = secret };
    };
    errdefer if (kc_op) |op| op.deinit(a);
    s.saved.reset();
    s.save_notice = if (s.page == .network) .network_applied else .provider_saved;
    s.selection_after_save = if (replacement == null) 0 else if (edit) |idx| idx else if (!s.catalog.temporary and s.catalog.active.endpoint.len == 0) 0 else next.others.items.len;
    s.saving = .{ .catalog = next, .io = io, .task = try io.concurrent(write, .{ next, a, io, s.path, &s.saved, kc_op }) };
}

fn removeProvider(s: *Settings, app: anytype, idx: usize) !void {
    if (s.load_failed) return error.InvalidSettings;
    if (s.saving != null or s.probe != null) return error.Busy;
    for (app.threads.items) |t| if (t.runtime.isRunning(&t.chat)) return error.Busy;
    if (s.discovery) |d| d.cancel();
    const a = app.allocator;
    const io = app.threads.items[0].chat.io;
    const old = s.catalog.get(idx);
    var next = try s.catalog.remove(a, idx, s.catalog.active.network);
    errdefer next.deinit(a);
    var kc_op: ?KeychainOp = null;
    if (s.use_keychain and old.bearer and !next.hasEndpoint(old.protocol, old.endpoint)) {
        const ep = try a.dupe(u8, old.endpoint);
        kc_op = .{ .endpoint = ep, .protocol = old.protocol, .secret = null };
    }
    errdefer if (kc_op) |op| op.deinit(a);
    s.saved.reset();
    s.confirm_delete_provider = false;
    s.save_notice = .provider_removed;
    s.selection_after_save = 0;
    s.saving = .{ .catalog = next, .io = io, .task = try io.concurrent(write, .{ next, a, io, s.path, &s.saved, kc_op }) };
}

fn apply(s: *Settings, app: anytype, next: Catalog) void {
    s.catalog.deinit(app.allocator);
    s.catalog = next;
    const saved_prof = next.get(s.selection_after_save);
    for (app.threads.items) |t| {
        if (t.chat.failure) |err| switch (err) {
            error.EndpointChanged, error.QueryNotAllowed, error.MissingKey, error.MissingEndpoint, error.MissingModel, error.InvalidConfig, error.InsecureEndpoint => t.chat.failure = null,
            else => {},
        };
        if (t.chat.history.items.len == 0 and saved_prof.model_specs.len > 0 and
            saved_prof.findModel(t.selected_model.text()) == null and
            (t.provider_endpoint.text().len == 0 or
                (t.provider_protocol == saved_prof.protocol and std.mem.eql(u8, t.provider_endpoint.text(), saved_prof.endpoint))))
        {
            t.selected_model.clear();
        }
        app.syncThreadConfig(t);
    }
    app.restoreModel();
    s.selectProfile(s.selection_after_save, next.get(s.selection_after_save));
    s.detail = false;
    s.reveal = false;
    s.route.load(next.active.network);
    s.result(false, s.save_notice);
}

fn close(s: *Settings, c: *ui.Context) void {
    if (s.probe) |*p| p.chat.cancel();
    if (s.discovery) |d| d.cancel();
    s.visible = false;
    s.key.clear();
    s.route.password.clear();
    c.changed = true;
}

pub fn card(c: *ui.Context) ui.Div {
    return ui.div(c).column().wFull().px(14).py(11).gap(8).rounded(10).bg(c.theme.surface).border(c.theme.border).shadow(.{ .color = c.theme.shadow.alpha(0.55), .blur = 3, .y = 1 });
}

pub fn heading(c: *ui.Context, key: i18n.Key) void {
    const head = ui.div(c).row().wFull().px(4).h(17).itemsCenter();
    defer head.end();
    ui.text(c, i18n.tr(key), .{ .size = 12, .weight = .semibold, .color = c.theme.muted });
}

pub fn infoRow(c: *ui.Context, title: []const u8, desc: []const u8, tag: ?struct { text: []const u8, bg: ui.Color, fg: ui.Color, border: ?ui.Color = null }) void {
    const row = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(14).py(11);
    defer row.end();
    const info = ui.div(c).column().grow().gap(3);
    ui.text(c, title, .{ .size = 13, .weight = .medium, .color = c.theme.text });
    if (desc.len > 0) ui.text(c, desc, .{ .size = 11.5, .color = c.theme.muted, .wrap = true, .leading = 1.45 });
    info.end();
    if (tag) |t| controls.badge(c, t.text, t.bg, t.fg, t.border);
}

pub fn section(c: *ui.Context, title: i18n.Key) ui.Div {
    const sec = ui.div(c).column().wFull().gap(7);
    heading(c, title);
    return sec;
}
pub fn rowInfo(c: *ui.Context, title: []const u8, desc: []const u8) ui.Div {
    const row = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(14).py(if (desc.len == 0) 13 else 11);
    const info = ui.div(c).column().grow().gap(2);
    ui.text(c, title, .{ .size = 13, .weight = .medium, .wrap = true });
    if (desc.len > 0) ui.text(c, desc, .{ .size = 11.5, .color = c.theme.muted, .wrap = true, .leading = 1.45 });
    info.end();
    return row;
}

fn discover(s: *Settings, app: anytype) void {
    s.notice = null;
    if (s.discovery) |d| {
        d.cancel();
        s.discover_open = false;
        return;
    }
    var buf: [4096]u8 = undefined;
    s.discover_filter.clear();
    s.discover_selected.clearRetainingCapacity();
    s.discovery = @import("../core/discovery.zig").start(app.allocator, app.threads.items[0].chat.io, .{
        .endpoint = s.requestUrl(&buf) catch |err| return s.failure(err),
        .protocol = s.protocol,
        .key = if (s.bearer) std.mem.trim(u8, s.key.text(), " \t") else "",
        .requires_key = s.bearer,
        .network = s.catalog.active.network,
    }) catch |err| {
        if (err == error.NonstandardPath) return s.result(true, i18n.Key.no_discovery);
        return s.failure(err);
    };
    s.discover_open = true;
}

fn endpoint(s: *Settings, c: *ui.Context, p: Palette, app: anytype) void {
    if (s.saving != null) {
        controls.banner(c, p, i18n.tr(.saving_settings), .neutral);
        return;
    }
    const running = s.probe != null;

    {
        const group = ui.div(c).column().wFull().gap(7);
        const heading_row = ui.div(c).row().wFull().px(4).h(17).itemsCenter().justifyBetween();
        ui.text(c, i18n.tr(.v6_quick_conn), .{ .size = 12, .weight = .semibold, .color = c.theme.muted });
        if (s.dirty()) ui.text(c, i18n.tr(.not_saved), .{ .size = 11, .color = p.hint, .truncate = .ellipsis });
        heading_row.end();
        defer group.end();
        const sec = card(c);
        defer sec.end();
        const name_row = ui.div(c).row().itemsCenter().wFull().gap(12);
        providers.icon(c, p, s.url.text());
        const name_info = ui.div(c).column().grow().gap(2);
        ui.text(c, i18n.tr(.v6_display_name), .{ .size = 13, .weight = .medium, .wrap = true });
        ui.text(c, i18n.tr(.v6_display_name_desc), .{ .size = 11.5, .color = c.theme.muted, .wrap = true });
        name_info.end();
        const field = ui.div(c).column().w(if (c.size.w < 500) 145 else 200);
        const name_input = ui.textField(c, &s.name, .{ .label = i18n.tr(.v6_display_name), .placeholder = i18n.tr(.provider_placeholder), .width = .fill, .size = 13, .select_all_on_focus = true });
        if (name_input.changed and (s.notice == .provider_name_required or s.notice == .name_limit)) s.notice = null;
        field.end();
        name_row.end();
        controls.divider(c, p);
        ui.text(c, i18n.tr(.v6_api_url), .{ .size = 13, .weight = .medium });
        const url = ui.textField(c, &s.url, .{
            .label = i18n.tr(.endpoint),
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

        if (url.changed) s.resetConnection();
        var buf: [4096]u8 = undefined;
        if (s.requestUrl(&buf)) |address| {
            ui.text(c, c.print("POST  {s}", .{address}), .{ .mono = true, .size = 11.5, .color = p.hint, .wrap = true });
        } else |_| {
            ui.text(c, i18n.fmt(c, .request_path, .{s.protocol.suffix()}), .{ .size = 11.5, .color = p.hint });
        }
        if (s.bearer) {
            controls.divider(c, p);
            ui.text(c, i18n.tr(.api_key), .{ .size = 13, .weight = .medium });
            const key_row = ui.div(c).row().wFull().itemsCenter().gap(4);
            if (ui.textField(c, &s.key, .{ .label = i18n.tr(.api_key), .password = !s.reveal, .placeholder = i18n.tr(.v6_key_placeholder), .width = .fill, .mono = true, .size = 13, .select_all_on_focus = true }).changed) {
                s.notice = null;
                if (s.discovery) |d| d.cancel();
                s.invalidateProbe();
            }
            if (controls.iconButton(c, p, if (s.reveal) "eye.slash" else "eye", if (s.reveal) i18n.tr(.v6_hide) else i18n.tr(.v6_show), false)) s.reveal = !s.reveal;
            key_row.end();
        }
    }
    {
        const model_section = ui.div(c).column().wFull().gap(7);
        defer model_section.end();
        const model_head = ui.div(c).row().wFull().itemsCenter().px(4).gap(6);
        ui.text(c, i18n.fmt(c, .v6_models, .{s.draft_models.items.len}), .{ .size = 12, .weight = .semibold, .color = c.theme.muted });
        ui.spacer(c);
        const discover_label = if (s.discovery) |d| (if (d.done.isSet()) i18n.tr(.hide_list) else i18n.tr(.cancel_discovery)) else i18n.tr(.v6_fetch_models);
        if (ui.button(c, discover_label, .{ .variant = .secondary, .size = 12, .disabled = running, .focusable = true }).clicked) {
            s.discover(app);
            c.frameIn(0.033);
        }
        if (ui.button(c, i18n.tr(.add_model), .{ .size = 12, .variant = .secondary, .disabled = running }).clicked) s.model_editor.show(s, c, null);
        model_head.end();

        s.modelList(c, p, running);
    }
    if (s.from_env) controls.banner(c, p, i18n.tr(.env_priority), .neutral);
    const options = card(c).px(0).py(0).gap(0).clip();
    defer options.end();
    const advanced = ui.div(c).row().control().wFull().px(14).py(11).itemsCenter().gap(8);
    c.addA11y(advanced.index, .button, i18n.tr(.v6_adv_conn_title), providers.label(s.protocol), s.advanced, true);
    const it = c.interact(advanced.index, .{ .focusable = true });
    if (it.hovered or it.focus_visible) _ = advanced.bg(p.hover);
    const info = ui.div(c).column().grow().gap(2);
    const name = ui.div(c).row().itemsCenter().wFull().wrapRows(4).gap(6);
    ui.text(c, i18n.tr(.v6_adv_conn_title), .{ .size = 13, .weight = .medium });
    if (!s.advanced) controls.badge(c, providers.label(s.protocol), p.inset, c.theme.muted, null);
    name.end();
    ui.text(c, i18n.tr(.v6_adv_conn_desc), .{ .size = 11.5, .color = c.theme.muted, .wrap = true });
    info.end();
    ui.icon(c, if (s.advanced) "chevron.down" else "chevron.right", .{ .size = 11, .color = p.hint });
    if (it.clicked) {
        s.advanced = !s.advanced;
        c.changed = true;
    }
    advanced.end();
    if (s.advanced) {
        controls.divider(c, p);
        const body = ui.div(c).column().wFull().px(14).py(12).gap(8);
        defer body.end();
        if (s.protocol_picker.draw(c, p, s.protocol, "request-protocol", i18n.tr(.protocol), i18n.tr(.choose_protocol), providers.label)) |kind| {
            if (kind != s.protocol) {
                s.protocol = kind;
                s.resetConnection();
            }
        }
        s.authentication(c, p, running);
        s.advancedOptions(c, p, running);
    }
}

fn originalConnection(s: *Settings) ?Profile {
    const p = s.catalog.get(s.edited orelse return null);
    if (p.protocol != s.protocol or !std.mem.eql(u8, p.endpoint, s.url.text())) return null;
    return p;
}

fn resetKey(s: *Settings) void {
    s.reveal = false;
    s.key.clear();
    if (s.originalConnection()) |p| {
        if (s.bearer and p.bearer) s.key.set(p.key);
    }
}

fn resetConnection(s: *Settings) void {
    if (s.discovery) |d| d.cancel();
    s.discover_open = false;
    s.invalidateProbe();
    s.resetKey();
    s.notice = null;
    s.include_usage = if (s.originalConnection()) |p| p.include_usage else false;
}

fn authentication(s: *Settings, c: *ui.Context, p: Palette, running: bool) void {
    const previous = s.bearer;
    {
        const auth_row = ui.div(c).row().wFull().wrapRows(8).itemsCenter().justifyBetween().gap(12).pt(2);
        defer auth_row.end();
        const auth_info = ui.div(c).column().grow().minW(180).gap(2);
        ui.text(c, i18n.tr(.auth), .{ .size = 13, .weight = .medium });
        if (s.bearer) ui.text(c, if (s.protocol == .anthropic) i18n.tr(.api_session) else i18n.tr(.bearer_session), .{ .size = 11.5, .color = c.theme.muted });
        auth_info.end();
        const seg = controls.segmentTrack(c, p);
        defer seg.end();
        if (controls.segmentItem(c, p, i18n.tr(.no_auth), !s.bearer, running)) s.bearer = false;
        if (controls.segmentItem(c, p, i18n.tr(.v6_need_key), s.bearer, running)) s.bearer = true;
    }
    if (previous != s.bearer) {
        s.resetKey();
        s.reveal = false;
        s.notice = null;
        if (s.discovery) |d| d.cancel();
        s.invalidateProbe();
    }
}

fn advancedOptions(s: *Settings, c: *ui.Context, p: Palette, running: bool) void {
    const sec = ui.div(c).column().wFull().gap(0);
    defer sec.end();
    if (s.protocol == .chat) {
        if (controls.toggleRow(c, p, i18n.tr(.request_usage), i18n.tr(.usage_info), &s.include_usage, running)) s.notice = null;
        controls.divider(c, p);
    }
    const limits = ui.div(c).row().wFull().wrapRows(8).itemsCenter().justifyBetween().gap(12).py(9);
    defer limits.end();
    const info = ui.div(c).column().grow().minW(180).gap(2);
    ui.text(c, i18n.tr(.message_limit), .{ .size = 13.5, .weight = .medium });
    ui.text(c, i18n.tr(.limit_info), .{ .size = 12, .color = c.theme.muted, .wrap = true });
    info.end();
    const seg = controls.segmentTrack(c, p);
    defer seg.end();
    for (@import("../core/context.zig").choices) |kib| {
        const text = if (kib >= 1024) c.print("{d} MiB", .{kib / 1024}) else c.print("{d} KiB", .{kib});
        if (controls.segmentItem(c, p, text, s.context_kib == kib, running)) {
            s.context_kib = kib;
            s.notice = null;
        }
    }
}

fn endpointFooter(s: *Settings, c: *ui.Context, p: Palette, app: anytype, narrow: bool) void {
    const running = s.probe != null;
    const busy = s.saving != null;
    controls.divider(c, p);
    const stacked = c.size.w < 560;
    const foot = ui.div(c).wFull().px(if (narrow) 14 else 22).py(if (narrow) 8 else 10).gap(8).bg(c.theme.surface);
    defer foot.end();
    if (stacked) _ = foot.column() else _ = foot.row().itemsCenter();
    const left = ui.div(c).row().itemsCenter().gap(6);
    if (stacked) _ = left.wFull() else _ = left.grow();
    const deletable: ?usize = if (s.edited) |idx| (if (!(idx == 0 and s.catalog.temporary) and s.catalog.get(idx).endpoint.len != 0) idx else null) else null;
    if (deletable) |idx| {
        if (s.confirm_delete_provider) {
            if (ui.button(c, i18n.tr(.cancel), .{ .variant = .ghost, .size = 12, .disabled = busy }).clicked) {
                s.confirm_delete_provider = false;
                c.changed = true;
            }
            if (ui.button(c, i18n.tr(.confirm_delete), .{ .variant = .danger, .size = 12, .disabled = running or busy }).clicked) {
                s.removeProvider(app, idx) catch |err| s.failure(err);
                c.frameIn(0.033);
            }
        } else {
            const del = ui.div(c).row().control().h(28).px(10).itemsCenter().rounded(7);
            c.addA11y(del.index, .button, i18n.tr(.delete_provider), "", false, !(running or busy));
            const dit = c.interact(del.index, .{ .focusable = !(running or busy) });
            if (dit.hovered or dit.focus_visible) _ = del.bg(p.danger_bg);
            ui.text(c, i18n.tr(.delete_provider), .{ .size = 12, .weight = .medium, .color = c.theme.danger.alpha(if (running or busy) 0.45 else 1) });
            del.end();
            if (dit.clicked and !(running or busy)) {
                s.confirm_delete_provider = true;
                c.changed = true;
            }
        }
    }
    left.end();
    const actions = ui.div(c).row().itemsCenter().gap(8).wrapRows(5);
    if (stacked) _ = actions.wFull().justifyEnd();
    defer actions.end();
    if (ui.button(c, if (running) i18n.tr(.cancel_test) else i18n.tr(.test_connection), .{ .variant = .secondary, .size = 13, .disabled = busy, .focusable = true }).clicked) {
        if (s.probe) |*probe| probe.chat.cancel() else s.submit(app, true) catch |err| s.failure(err);
        c.frameIn(0.033);
    }
    if (ui.button(c, i18n.tr(.save_settings), .{ .variant = .primary, .size = 13, .disabled = running or busy or !s.dirty(), .focusable = true }).clicked) {
        s.submit(app, false) catch |err| s.failure(err);
        c.frameIn(0.033);
    }
}

// Unlike the protocol field, compact selects share a row with explanatory
// copy or the platform window controls. The page selector groups its options.
pub fn select(c: *ui.Context, p: Palette, picker: *controls.Picker, current: anytype, comptime key: []const u8, title: i18n.Key, width: ?f32, comptime label: fn (@TypeOf(current)) []const u8) ?@TypeOf(current) {
    const T = @TypeOf(current);
    const choices = std.meta.tags(T);
    const accept = picker.open and c.shortcut(.{ .key = ui.Shortcut.enter });
    const field = ui.div(c).row().control().h(if (T == Page) 28 else 32).px(10).gap(6).itemsCenter().rounded(7).bg(c.theme.surface);
    if (width) |w| _ = field.w(w) else _ = field.grow();
    const it = c.interact(field.index, .{ .focusable = true });
    c.addA11y(field.index, .button, i18n.tr(title), label(current), picker.open, true);
    _ = field.border(if (picker.open or it.focus_visible) p.ring else p.outline);
    const text = ui.div(c).row().grow().clip();
    ui.text(c, label(current), .{ .size = 12.5, .truncate = .ellipsis });
    text.end();
    ui.icon(c, "chevron.down", .{ .size = 11, .color = c.theme.muted });
    field.end();
    if (it.clicked) {
        picker.open = true;
        picker.cursor = std.mem.findScalar(T, choices, current).?;
        c.changed = true;
    }
    if (!picker.open) return null;
    const shield = ui.div(c).fixed().sizeFull().layer(19).occlude();
    const outside = shield.clicked();
    shield.end();
    if (outside or accept) {
        picker.open = false;
        c.changed = true;
        return if (accept) choices[picker.cursor] else null;
    }
    const anchor = c.rects.get(field.id()) orelse return null;
    const popup = @import("nanoui").kit.popover(c, key, &picker.open, anchor, .{ .width = @max(anchor.w, if (T == Page) 224 else 170), .placement = .bottom_end, .padding = 5, .gap = 4 }) orelse return null;
    defer popup.end();
    _ = popup.div.bg(p.elevated).border(p.outline).gap(1);
    if (c.shortcut(.{ .key = ui.Shortcut.down })) picker.cursor = (picker.cursor + 1) % choices.len;
    if (c.shortcut(.{ .key = ui.Shortcut.up })) picker.cursor = (picker.cursor + choices.len - 1) % choices.len;
    const moved = !std.meta.eql(c.input.mouse, picker.pointer);
    picker.pointer = c.input.mouse;
    for (choices, 0..) |option, i| {
        if (T == Page and c.size.h >= 460) {
            for (nav_groups) |g| if (g.pages[0] == option) {
                heading(c, g.title);
                break;
            };
        }
        ui.keyInt(c, i);
        const row = ui.div(c).row().control().wFull().h(if (T == Page) 26 else 30).itemsCenter().rounded(5).px(8);
        defer row.end();
        c.addA11y(row.index, .button, label(option), "", current == option, true);
        const item = row.interaction();
        if (moved and item.hovered) picker.cursor = i;
        if (picker.cursor == i) _ = row.bg(p.hover);
        ui.text(c, label(option), .{ .size = 12.5 });
        ui.spacer(c);
        if (current == option) ui.icon(c, "checkmark", .{ .size = 12, .color = c.theme.accent });
        if (item.clicked) {
            picker.open = false;
            c.changed = true;
            return option;
        }
    }
    return null;
}

fn navigation(s: *Settings, c: *ui.Context, p: Palette, thread: anytype) bool {
    const top = ui.div(c).row().wFull().h(22).px(2).gap(6).itemsCenter();
    ui.text(c, i18n.tr(.settings), .{ .size = 14, .weight = .semibold });
    ui.spacer(c);
    const leave = controls.iconButton(c, p, "xmark", i18n.tr(.close), false);
    top.end();
    if (leave) {
        s.navigate(c, .exit);
        return true;
    }
    {
        const box = ui.div(c).row().itemsCenter().wFull().gap(7).px(9).h(30).rounded(8).bg(p.hover);
        defer box.end();
        ui.icon(c, "magnifyingglass", .{ .size = 12, .color = p.hint });
        s.searchBox(c);
    }
    ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 13, .padding = .{ .top = 2, .bottom = 2 } });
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
        const head = ui.div(c).row().wFull().px(8).pb(5);
        ui.text(c, i18n.tr(group.title), .{ .size = 11, .weight = .semibold, .color = p.hint });
        head.end();
        for (group.pages) |page| {
            const idx = @backingInt(page);
            const label = i18n.tr(labels[idx]);
            if (!matches(page, s.search.text())) continue;
            found = true;
            const active = s.page == page;
            ui.keyInt(c, idx);
            const row = ui.div(c).row().wFull().itemsCenter().px(9).h(30).gap(8).control().rounded(7);
            defer row.end();
            const it = c.interact(row.index, .{ .focusable = true });
            c.addA11y(row.index, .button, label, "", active, true);
            if (active) {
                _ = row.bg(if (c.theme.dark) p.active else p.subtle);
            } else if (it.hovered or it.focus_visible) {
                _ = row.bg(p.hover);
            }
            if (it.clicked) {
                s.navigate(c, .{ .page = page });
                c.changed = true;
            }
            ui.icon(c, icons[idx], .{ .size = 14, .color = if (active or it.hovered) c.theme.text else c.theme.muted });
            ui.text(c, label, .{
                .size = 12.5,
                .weight = if (active) .semibold else .regular,
                .color = if (active or it.hovered) c.theme.text else c.theme.muted,
            });
            const count: ?usize = switch (page) {
                .skills => blk: {
                    const job = s.extensions.job orelse break :blk null;
                    if (s.extensions.owner != thread.id or !job.done.isSet() or job.failure != null or job.kind != .skills_list) break :blk null;
                    var enabled: usize = 0;
                    for (job.catalog.sources) |src| if (src.skill and !thread.runtime.skills.disabled.contains(src.path)) {
                        enabled += 1;
                    };
                    break :blk enabled;
                },
                else => null,
            };
            if (count) |n| {
                ui.spacer(c);
                ui.text(c, c.print("{d}", .{n}), .{ .size = 10.5, .color = p.hint });
            }
        }
    }
    if (!found) {
        const empty = ui.div(c).row().wFull().px(9).py(6);
        ui.text(c, i18n.tr(.no_settings), .{ .size = 12, .color = p.hint });
        empty.end();
    }
    ui.end(c);
    return false;
}

pub fn view(s: *Settings, c: *ui.Context, app: anytype) void {
    const p: Palette = app.palette;
    const narrow = c.size.w < 820 or c.size.h < 560;
    const scrim = if (c.theme.dark) ui.Color.hex(0x000000).alpha(0.56) else ui.Color.hex(0x0c0e12).alpha(0.24);
    const backdrop = ui.div(c).fixed().layer(1).column().sizeFull().center().bg(if (narrow) c.theme.background else scrim).occlude();
    defer backdrop.end();
    defer if (!s.visible) app.threads.items[app.active].draft.focus();
    const blocked = s.model_editor.open or s.discover_open or s.pending != null;
    if (!blocked) return s.surface(c, app, narrow, false);
    // Preserve the settings surface behind a nested modal, without forwarding
    // keyboard events, focus traversal or accessibility actions to it.
    const input = c.input;
    const focus = c.focus;
    const focusables = c.focusable_ids.items.len;
    const accessible = c.a11y_items.items.len;
    c.input = .{};
    c.focus = 0;
    s.surface(c, app, narrow, true);
    c.focusable_ids.shrinkRetainingCapacity(focusables);
    c.a11y_items.shrinkRetainingCapacity(accessible);
    c.input = input;
    c.focus = focus;
    const shade = ui.div(c).fixed().sizeFull().center().layer(40).bg(scrim).occlude();
    defer shade.end();
    if (s.model_editor.open) return s.model_editor.draw(s, c, p);
    if (s.discover_open) return s.drawDiscoverModal(c, p);
    if (s.pending) |dest| {
        const overlay = ui.div(c).column().sizeFull().center();
        defer overlay.end();
        const dialog = ui.div(c).column().w(@min(360, c.size.w - 32)).p(20).gap(16).rounded(12).bg(c.theme.surface).border(c.theme.border);
        defer dialog.end();
        ui.text(c, i18n.tr(.discard_question), .{ .size = 16, .weight = .semibold });
        ui.text(c, i18n.tr(.discard_info), .{ .size = 13, .color = c.theme.muted });
        const buttons = ui.div(c).row().gap(8);
        defer buttons.end();
        const outside = if (c.rects.get(dialog.id())) |rect| c.input.pressed and !rect.contains(c.input.mouse) else false;
        if (ui.button(c, i18n.tr(.keep_editing), .{}).clicked or controls.escape(c) or outside) {
            s.pending = null;
            c.changed = true;
        }
        if (ui.button(c, i18n.tr(.discard), .{ .variant = .secondary }).clicked) s.go(c, dest);
        return;
    }
}

pub fn composing(c: *ui.Context) bool {
    if (c.edits.getPtr(c.focus)) |edit| if (edit.marked != null) return true;
    for (c.input.opsFor(c.focus)) |op| switch (op) {
        .set_marked, .unmark => return true,
        else => {},
    };
    return false;
}
fn surface(s: *Settings, c: *ui.Context, app: anytype, narrow: bool, blocked: bool) void {
    const p: Palette = app.palette;
    if (!blocked and !composing(c) and controls.escape(c)) {
        if (s.pickerOpen()) {
            s.page_picker.open = false;
            s.protocol_picker.open = false;
            s.language_picker.open = false;
            s.directory_open = false;
            s.route.picker.open = false;
            c.changed = true;
            return;
        }
        if (s.discovery) |d| d.cancel() else if (s.probe) |*probe| probe.chat.cancel() else if (s.search.text().len > 0) s.search.clear() else s.navigate(c, .exit);
        c.changed = true;
        return;
    }
    const mac = @import("builtin").os.tag == .macos;
    if (!narrow) s.page_picker.open = false;
    const root = ui.div(c).column().bg(c.theme.background).clip();
    defer root.end();
    if (narrow) {
        _ = root.sizeFull();
    } else {
        _ = root.size(@min(880, c.size.w - 40), @min(640, c.size.h - 40)).p(1).rounded(14).border(p.outline).shadow(.{ .color = c.theme.shadow, .blur = 32, .y = 12 });
        if (!s.pickerOpen() and c.input.pressed) {
            if (c.rects.get(root.id())) |rect| {
                if (!rect.contains(c.input.mouse)) {
                    s.navigate(c, .exit);
                    return;
                }
            }
        }
    }

    if (narrow) {
        const top = ui.div(c).row().wFull().h(44).itemsCenter().pl(if (mac) 76 else 12).pr(if (mac) 12 else 144).gap(8).bg(c.theme.surface).windowDrag();
        if (ui.button(c, i18n.tr(.v6_back), .{ .variant = .ghost, .size = 12 }).clicked) s.navigate(c, .exit);
        if (select(c, p, &s.page_picker, s.page, "settings-page", .settings, null, pageLabel)) |page| s.navigate(c, .{ .page = page });
        top.end();
        controls.divider(c, p);
    }

    const body = ui.div(c).row().sizeFull().grow();
    defer body.end();

    if (!narrow) {
        const nav = ui.div(c).column().w(205).hFull().px(10).pt(12).pb(10).gap(10).bg(c.theme.surface);
        const leave = s.navigation(c, p, app.threads.items[app.active]);
        nav.end();
        if (leave) return;
        ui.div(c).w(1).hFull().bg(c.theme.border).end();
    }

    const paper = ui.div(c).column().sizeFull().grow();
    defer paper.end();

    {
        const header = ui.div(c).row().wFull().h(if (narrow) 41 else 47).px(if (narrow) 14 else 22).itemsCenter().justifyBetween().windowDrag();
        defer header.end();
        const title = ui.div(c).row().grow().gap(6).itemsCenter().clip();
        if (s.detail) {
            ui.icon(c, "chevron.left", .{ .size = 11, .color = c.theme.muted });
            if (ui.button(c, i18n.tr(.v6_pg_providers), .{ .variant = .ghost, .size = 12 }).clicked) s.navigate(c, .{ .page = .endpoint });
            ui.text(c, "/", .{ .size = 13, .color = p.hint });
        }
        ui.text(c, if (s.detail) (if (s.name.text().len > 0) s.name.text() else i18n.tr(.custom)) else pageLabel(s.page), .{ .size = 15, .weight = .semibold, .truncate = .middle });
        title.end();
    }
    controls.divider(c, p);

    // NanoUI draws the scrollbar inside the scroll viewport. Keep its rail
    // at the panel edge, outside the centered editor and its hit targets.
    const stage = ui.div(c).column().sizeFull().grow();
    const pad: f32 = if (narrow) 14 else 22;
    ui.keyInt(c, if (s.detail) labels.len else @backingInt(s.page));
    ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .align_items = .center, .padding = .{ .left = pad, .right = pad, .top = if (narrow) 12 else 16, .bottom = if (narrow) 20 else 24 } });
    ui.keyInt(c, @backingInt(s.page));
    const content = ui.div(c).column().wFull().maxW(630).gap(15);
    switch (s.page) {
        .endpoint => if (s.detail) s.endpoint(c, p, app) else providers.view(c, s, p),
        .network => s.networkPage(c, p),
        .appearance, .shortcuts, .about, .agents, .skills, .mcp => @import("settings_pages.zig").draw(s, c, p, app),
        .security => {
            {
                const policy = section(c, .v6_sec_policy);
                defer policy.end();
                const sec = card(c).gap(0).py(3);
                defer sec.end();
                infoRow(c, i18n.tr(.current_chat), i18n.tr(.file_policy), .{ .text = @import("composer_menu.zig").accessLabel(app.threads.items[app.active].runtime.permissions.mode), .bg = p.inset, .fg = c.theme.muted, .border = c.theme.border });
                controls.divider(c, p);
                infoRow(c, i18n.tr(.commands), i18n.tr(.command_policy), .{ .text = i18n.tr(.no_sandbox), .bg = p.warning_bg, .fg = c.theme.text });
            }
            @import("settings_pages.zig").permissions(c, p, app);
        },
        .data => {
            if (app.store == null) if (app.storage_warning) |key| controls.banner(c, p, i18n.tr(key), .warning);
            const storage = section(c, .v6_sec_storage);
            defer storage.end();
            const local = card(c).gap(0).py(0);
            defer local.end();
            const path = rowInfo(c, i18n.tr(.settings_file), if (s.path.len == 0) i18n.tr(.missing_config_dir) else s.path);
            if (s.path.len > 0 and ui.button(c, i18n.tr(.copy_path), .{ .variant = .secondary, .size = 12 }).clicked) c.clipboard.write(c.clipboard.ctx, s.path);
            path.end();
            controls.divider(c, p);
            const clear = rowInfo(c, i18n.tr(.v6_lbl_clear_hist), i18n.tr(.v6_no_clear));
            const any_running = blk: {
                for (app.threads.items) |t| if (t.runtime.isRunning(&t.chat)) break :blk true;
                break :blk false;
            };
            const has_data = app.threads.items.len > 1 or app.threads.items[0].chat.history.items.len > 0 or app.threads.items[0].draft.text().len > 0;
            if (s.confirm_clear_history) {
                const btns = ui.div(c).row().itemsCenter().gap(6);
                if (ui.button(c, i18n.tr(.cancel), .{ .variant = .ghost, .size = 12 }).clicked) s.confirm_clear_history = false;
                if (ui.button(c, i18n.tr(.v6_confirm_clear), .{ .variant = .danger, .size = 12, .disabled = any_running }).clicked) {
                    app.clearHistory();
                    s.confirm_clear_history = false;
                    c.changed = true;
                }
                btns.end();
            } else if (ui.button(c, i18n.tr(.v6_clear), .{ .variant = .secondary, .size = 12, .disabled = any_running or !has_data }).clicked) {
                s.confirm_clear_history = true;
                c.changed = true;
            }
            clear.end();
            controls.divider(c, p);
            infoRow(c, i18n.tr(.local_sessions), i18n.tr(.session_policy), .{ .text = i18n.tr(.plaintext), .bg = p.inset, .fg = c.theme.muted, .border = c.theme.border });
        },
    }
    content.end();
    ui.end(c);
    stage.end();

    if (s.page == .endpoint and s.notice != null) controls.banner(c, p, i18n.tr(s.notice.?), if (s.failed) .danger else .success);
    if (s.detail) s.endpointFooter(c, p, app, narrow);
    if (s.page == .network and s.saving == null) s.networkFooter(c, p, app, narrow);
}

fn pickerOpen(s: *Settings) bool {
    return s.page_picker.open or s.directory_open or s.protocol_picker.open or s.language_picker.open or s.route.picker.open;
}

fn searchBox(s: *Settings, c: *ui.Context) void {
    const search = ui.textField(c, &s.search, .{ .bare = true, .size = 12.5, .width = .fill, .placeholder = i18n.tr(.search_settings) });
    if (!search.submitted or s.search.text().len == 0) return;
    for (nav_groups) |group| for (group.pages) |page| {
        if (!matches(page, s.search.text())) continue;
        s.navigate(c, .{ .page = page });
        s.search.clear();
        return;
    };
}

fn drawDiscoverModal(s: *Settings, c: *ui.Context, p: Palette) void {
    const modal = ui.div(c).column().w(@min(504, c.size.w - 32)).h(@min(520, c.size.h - 48)).p(18).gap(11).rounded(13).bg(p.elevated).border(p.outline).shadowLg();
    defer modal.end();
    const head = ui.div(c).row().wFull().itemsCenter().justifyBetween();
    ui.text(c, i18n.tr(.v6_discover_title), .{ .size = 14.5, .weight = .semibold });
    const close_btn = controls.iconButton(c, p, "xmark", i18n.tr(.close), false);
    head.end();
    const marked = composing(c);
    const outside = if (c.rects.get(modal.id())) |r| c.input.pressed and !r.contains(c.input.mouse) else false;
    const d = s.discovery orelse {
        s.discover_open = false;
        return;
    };
    if (!d.done.isSet()) {
        controls.banner(c, p, i18n.tr(.getting_models), .neutral);
        ui.div(c).grow().end();
        const foot = ui.div(c).row().wFull().justifyEnd();
        if (ui.button(c, i18n.tr(.cancel_discovery), .{ .variant = .secondary, .size = 12 }).clicked or close_btn or (!marked and escapeKey(c)) or outside) {
            d.cancel();
            s.discover_open = false;
            c.changed = true;
        }
        foot.end();
        return;
    }
    const query = std.mem.trim(u8, s.discover_filter.text(), " \t");
    if (s.discover_selected.items.len != d.models.len) {
        s.discover_selected.resize(std.heap.c_allocator, d.models.len) catch {};
        @memset(s.discover_selected.items, false);
    }
    const search_box = ui.div(c).row().itemsCenter().wFull().gap(7).px(9).h(30).rounded(8).bg(p.inset).border(p.divider);
    ui.icon(c, "magnifyingglass", .{ .size = 12, .color = p.hint });
    _ = ui.textField(c, &s.discover_filter, .{ .bare = true, .placeholder = i18n.tr(.v6_discover_search), .width = .fill, .size = 12 });
    search_box.end();
    var selected_count: usize = 0;
    for (d.models, 0..) |entry, i| {
        if (s.discover_selected.items[i] and !s.hasDraftModel(entry.id)) selected_count += 1;
    }
    const bar = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(8);
    ui.text(c, i18n.fmt(c, .v6_discover_count, .{d.models.len}), .{ .size = 11.5, .color = c.theme.muted });
    if (ui.button(c, i18n.tr(.v6_discover_select_all), .{ .variant = .ghost, .size = 11.5 }).clicked) {
        for (d.models, 0..) |entry, i| {
            if (s.hasDraftModel(entry.id)) continue;
            if (query.len == 0 or std.ascii.findIgnoreCase(entry.id, query) != null) s.discover_selected.items[i] = true;
        }
        c.changed = true;
    }
    bar.end();
    const list_card = ui.div(c).column().wFull().grow().rounded(9).bg(c.theme.surface).border(c.theme.border).clip();
    ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 0 });
    var shown: usize = 0;
    for (d.models, 0..) |entry, i| {
        if (query.len != 0 and std.ascii.findIgnoreCase(entry.id, query) == null) continue;
        if (shown > 0) controls.divider(c, p);
        shown += 1;
        const added = s.hasDraftModel(entry.id);
        const checked = !added and s.discover_selected.items[i];
        ui.keyInt(c, i);
        const row = ui.div(c).row().control().wFull().h(38).px(10).gap(9).itemsCenter().opacity(if (added) 0.55 else 1);
        defer row.end();
        const it = c.interact(row.index, .{ .focusable = !added });
        c.addA11y(row.index, .button, entry.id, "", checked, !added);
        if (!added and (it.hovered or it.focus_visible)) _ = row.bg(p.hover);
        const box = ui.div(c).size(16, 16).rounded(4).center().bg(if (checked) c.theme.accent else c.theme.surface).border(if (checked) c.theme.accent else p.outline);
        if (checked) ui.icon(c, "checkmark", .{ .size = 10, .color = c.theme.accent_text });
        box.end();
        const id_wrap = ui.div(c).row().grow().clip();
        ui.text(c, entry.id, .{ .size = 12, .mono = true, .truncate = .middle });
        id_wrap.end();
        if (added) controls.badge(c, i18n.tr(.v6_discover_added), p.inset, p.hint, c.theme.border);
        if (!added and it.clicked) {
            s.discover_selected.items[i] = !s.discover_selected.items[i];
            c.changed = true;
        }
    }
    if (shown == 0) {
        const empty = ui.div(c).row().wFull().p(14).center();
        ui.text(c, i18n.tr(.no_matches), .{ .size = 12, .color = p.hint });
        empty.end();
    }
    ui.end(c);
    list_card.end();
    const foot = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(8);
    defer foot.end();
    ui.text(c, i18n.fmt(c, .v6_discover_selected_count, .{selected_count}), .{ .size = 11.5, .color = c.theme.muted });
    const btns = ui.div(c).row().gap(8);
    defer btns.end();
    if (ui.button(c, i18n.tr(.cancel), .{ .variant = .secondary, .size = 12 }).clicked or close_btn or (!marked and escapeKey(c)) or outside) {
        d.cancel();
        s.discover_open = false;
        c.changed = true;
        return;
    }
    if (ui.button(c, i18n.fmt(c, .v6_discover_add_btn, .{selected_count}), .{ .variant = .primary, .size = 12, .disabled = selected_count == 0 }).clicked) {
        for (d.models, 0..) |entry, i| {
            if (!s.discover_selected.items[i] or s.hasDraftModel(entry.id)) continue;
            s.appendDraftSpec(.{ .id = entry.id });
        }
        d.cancel();
        s.discover_open = false;
        s.notice = null;
        c.changed = true;
    }
}

fn escapeKey(c: *ui.Context) bool {
    return controls.escape(c);
}

fn modelList(s: *Settings, c: *ui.Context, p: Palette, running: bool) void {
    if (s.draft_models.items.len == 0) {
        const empty = card(c).py(12);
        ui.text(c, i18n.tr(.v6_need_models), .{ .size = 12, .color = p.hint });
        empty.end();
        return;
    }
    const models = card(c).gap(0).py(0);
    defer models.end();
    for (s.draft_models.items, 0..) |spec, i| {
        if (i > 0) controls.divider(c, p);
        ui.key(c, spec.id);
        const line = ui.div(c).row().wFull().py(10).gap(8).itemsCenter();
        defer line.end();
        const id_box = ui.div(c).column().grow().gap(4).clip();
        ui.text(c, spec.id, .{ .size = 12.5, .mono = true, .weight = .medium, .truncate = .middle });
        const meta = ui.div(c).row().wFull().wrapRows(4).gap(5).itemsCenter();
        const size_lbl = if (spec.max_out_k) |out_k|
            i18n.fmt(c, .v6_model_ctx_out, .{ spec.context_k, out_k })
        else
            i18n.fmt(c, .v6_model_ctx_only, .{spec.context_k});
        ui.text(c, size_lbl, .{ .size = 10.5, .mono = true, .color = p.hint });
        if (spec.tools) controls.badge(c, i18n.tr(.v6_cap_tools_short), p.inset, c.theme.muted, c.theme.border);
        if (spec.web_search) controls.badge(c, i18n.tr(.v6_cap_web_short), p.ring.alpha(0.1), p.ring, null);
        if (spec.fast) controls.badge(c, i18n.tr(.v6_fast_mode), p.warning_bg, p.warning, null);
        if (spec.thinking) controls.badge(c, i18n.tr(.v6_cap_think_short), p.inset, c.theme.muted, c.theme.border);
        meta.end();
        id_box.end();
        if (ui.button(c, i18n.tr(.edit), .{ .variant = .secondary, .size = 12, .disabled = running }).clicked) {
            s.model_editor.show(s, c, i);
        }
        if (controls.iconButton(c, p, "trash", i18n.tr(.remove), false)) {
            if (!running and s.draft_models.items.len > 1) {
                config.freeModelSpec(std.heap.c_allocator, s.draft_models.orderedRemove(i));
                s.notice = null;
                c.changed = true;
                break;
            }
        }
    }
}

fn networkPage(s: *Settings, c: *ui.Context, p: Palette) void {
    if (s.saving != null) return controls.banner(c, p, i18n.tr(.applying_network), .neutral);
    const current = s.catalog.active;
    if (s.route.draw(c, p, current.network)) {
        if (s.discovery) |d| d.cancel();
        s.notice = null;
    }
}

fn networkFooter(s: *Settings, c: *ui.Context, p: Palette, app: anytype, narrow: bool) void {
    const current = s.catalog.active;
    if (s.notice != null) controls.banner(c, p, i18n.tr(s.notice.?), if (s.failed) .danger else .success);
    controls.divider(c, p);
    const footer = ui.div(c).row().wFull().px(if (narrow) 14 else 22).py(if (narrow) 8 else 10).itemsCenter().gap(10).bg(c.theme.surface);
    defer footer.end();
    const available = current.endpoint.len > 0;
    ui.div(c).grow().end();
    const buttons = ui.div(c).row().gap(8).itemsCenter();
    if (ui.button(c, if (s.network_test) i18n.tr(.cancel_test) else i18n.tr(.test_connection), .{ .size = 12, .variant = .secondary, .disabled = !available }).clicked) {
        if (s.discovery) |d| d.cancel() else s.testRoute(app) catch |err| s.failure(err);
        c.frameIn(0.033);
    }
    if (ui.button(c, i18n.tr(.v6_apply), .{ .size = 12, .disabled = s.discovery != null or !s.dirty() }).clicked) {
        if (s.route.value()) |n| s.persist(app, null, null, false, n) catch |err| s.failure(err) else |err| s.failure(err);
        c.frameIn(0.033);
    }
    buttons.end();
}

fn testRoute(s: *Settings, app: anytype) !void {
    s.notice = null;
    s.discovery = try @import("../core/discovery.zig").start(app.allocator, app.threads.items[0].chat.io, .{
        .endpoint = s.catalog.active.endpoint,
        .protocol = s.catalog.active.protocol,
        .key = "",
        .network = try s.route.value(),
    });
    s.network_test = true;
}

pub fn languageLabel(lang: i18n.Language) []const u8 {
    return switch (lang) {
        .auto => i18n.tr(.system_language),
        .zh_cn => "简体中文",
        .en => "English",
    };
}

test "settings search accepts both locales regardless of display language" {
    try std.testing.expect(matches(.appearance, "language"));
    try std.testing.expect(matches(.appearance, "语言"));
    try std.testing.expect(matches(.endpoint, "PROVIDERS"));
    try std.testing.expect(matches(.network, "代理"));
    try std.testing.expect(!matches(.network, "language"));
}
